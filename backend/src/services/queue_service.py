"""Logika antrean: penerbitan tiket, transisi status, posisi, dan progres jadwal."""
import hashlib
import logging
import uuid

from authorization import token as tok
from repositories import keys
from schemas.validators import mask_phone
from utils.config import Config
from utils.errors import (DuplicateActiveTicket, Conflict, Forbidden, IdempotencyInProgress,
                          IdempotencyKeyReuse, InvalidTransition, NotFound, Unauthorized)
from utils.timeutil import end_of_day_epoch, epoch, iso_wib, utc_now, wib_date, wib_time

log = logging.getLogger("medicacareku")

# aksi -> (status asal, status tujuan, field waktu)
ACTIONS = {
    "check-in": (("BOOKED",), "CHECKED_IN", "checkedInAt"),
    "call": (("CHECKED_IN", "SKIPPED"), "CALLED", "calledAt"),
    "start": (("CALLED",), "IN_SERVICE", "startedAt"),
    "skip": (("CALLED",), "SKIPPED", "skippedAt"),
    "complete": (("IN_SERVICE",), "COMPLETED", "completedAt"),
    "cancel": (("BOOKED", "CHECKED_IN"), "CANCELLED", "cancelledAt"),
}
RELEASE_LOCK_ON = ("COMPLETED", "CANCELLED")


class QueueService:
    def __init__(self, repo, key_loader=tok.load_key, clock=utc_now, cfg=None):
        self.repo, self._key_loader, self.clock = repo, key_loader, clock
        self.cfg = cfg or Config()
        self._key = None

    @property
    def key(self):
        if self._key is None:
            self._key = self._key_loader()
        return self._key

    # ---- penerbitan tiket ---------------------------------------------
    def create_ticket(self, schedule_id, patient_name, patient_phone, idempotency_key=None,
                      source="ONLINE", actor="PATIENT"):
        """Mengembalikan (view, created). created=False bila ini replay idempotent."""
        now = self.clock()
        sched = self.repo.get_schedule(schedule_id)
        if not sched:
            raise NotFound("Jadwal tidak ditemukan", code="SCHEDULE_NOT_FOUND")
        self._check_bookable(sched, now)

        if idempotency_key:
            fp = hashlib.sha256(f"{schedule_id}|{patient_phone or ''}".encode()).hexdigest()
            state, existing = self.repo.idem_begin(
                idempotency_key, fp, epoch(now), self.cfg.idem_lock_seconds, epoch(now) + self.cfg.idem_ttl_seconds)
            if state == "DONE":
                ticket = self.repo.get_ticket(existing)
                if ticket:
                    return self._present(ticket, sched, with_token=True), False
                self.repo.idem_abort(idempotency_key)  # tiket sudah kedaluwarsa: terbitkan baru
                state, _ = self.repo.idem_begin(
                    idempotency_key, fp, epoch(now), self.cfg.idem_lock_seconds, epoch(now) + self.cfg.idem_ttl_seconds)
            if state == "IN_PROGRESS":
                raise IdempotencyInProgress("Request dengan Idempotency-Key ini sedang diproses")
            if state == "MISMATCH":
                raise IdempotencyKeyReuse("Idempotency-Key sudah dipakai untuk request yang berbeda")

        created = False
        try:
            ticket = self._issue(sched, patient_name, patient_phone, source, actor, now)
            created = True
            if idempotency_key:
                self.repo.idem_complete(idempotency_key, ticket["queueId"], epoch(now) + self.cfg.idem_ttl_seconds)
        except BaseException:
            if idempotency_key and not created:
                self.repo.idem_abort(idempotency_key)
            raise
        return self._present(ticket, sched, with_token=True), True

    def _check_bookable(self, sched, now):
        if sched.get("status") != "OPEN":
            raise Conflict("Jadwal sedang ditutup", code="SCHEDULE_CLOSED")
        today = wib_date(now)
        if sched["serviceDate"] < today:
            raise Conflict("Jadwal sudah lewat", code="SCHEDULE_PAST")
        if sched["serviceDate"] == today and wib_time(now) >= sched["endTime"]:
            raise Conflict("Jam praktik jadwal ini sudah berakhir", code="SCHEDULE_ENDED")

    def _issue(self, sched, name, phone, source, actor, now):
        sid, date = sched["scheduleId"], sched["serviceDate"]
        queue_id = "Q-" + uuid.uuid4().hex
        lock_ttl = end_of_day_epoch(date) + 86400  # kunci/counter kedaluwarsa sehari setelah jadwal
        phone_hash = None
        if phone:
            phone_hash = tok.hash_phone(self.key, phone)
            if not self.repo.acquire_phone_lock(phone_hash, sid, date, queue_id, lock_ttl):
                raise DuplicateActiveTicket("Nomor telepon ini sudah memiliki tiket aktif pada jadwal tersebut")
        try:
            number = self.repo.next_number(sid, date, int(sched["quota"]), lock_ttl)
        except BaseException:
            self._release(phone_hash, sid, date, queue_id)
            raise

        walkin = source == "WALKIN"
        stamp = iso_wib(now)
        status = "CHECKED_IN" if walkin else "BOOKED"
        ticket = {
            "queueId": queue_id, "scheduleId": sid, "doctorId": sched["doctorId"], "queueDate": date,
            "queueNumber": number, "patientName": name, "patientPhone": phone, "phoneHash": phone_hash,
            "source": source, "status": status, "bookedAt": stamp,
            "checkedInAt": stamp if walkin else None,
            "statusHistory": [{"status": status, "at": stamp, "actor": actor}],
            "ttl": end_of_day_epoch(date) + self.cfg.ticket_retention_days * 86400,
        }
        try:
            self.repo.put_ticket(ticket)
        except BaseException:
            # nomor sudah terpakai: tidak dipakai ulang (gap), dicatat sebagai metrik integritas
            log.warning('{"event":"queue_number_gap","scheduleId":"%s","number":%d}', sid, number)
            self._release(phone_hash, sid, date, queue_id)
            raise
        return ticket

    def _release(self, phone_hash, sid, date, queue_id):
        if phone_hash:
            self.repo.release_phone_lock(phone_hash, sid, date, queue_id)

    # ---- akses tiket oleh pasien (token) -------------------------------
    def _ticket_for_patient(self, queue_id, token):
        if not token:
            raise Unauthorized("Header X-Ticket-Token wajib diisi", code="TICKET_TOKEN_REQUIRED")
        if tok.queue_id_from_token(token) != queue_id:
            raise Forbidden("Token tiket tidak valid", code="TICKET_TOKEN_INVALID")
        ticket = self.repo.get_ticket(queue_id)
        if not ticket:  # sama dengan token salah: tidak membocorkan keberadaan tiket
            raise Forbidden("Token tiket tidak valid", code="TICKET_TOKEN_INVALID")
        tok.verify_ticket(self.key, token, queue_id, ticket["scheduleId"])
        return ticket

    def ticket_from_token(self, token):
        """Dipakai Lambda authorizer WebSocket: token -> tiket (atau Forbidden/Unauthorized)."""
        if not token:
            raise Unauthorized("Token tiket wajib diisi", code="TICKET_TOKEN_REQUIRED")
        return self._ticket_for_patient(tok.queue_id_from_token(token), token)

    def get_for_patient(self, queue_id, token):
        ticket = self._ticket_for_patient(queue_id, token)
        return self._present(ticket, self.repo.get_schedule(ticket["scheduleId"]), with_position=True)

    def cancel_for_patient(self, queue_id, token):
        ticket = self._ticket_for_patient(queue_id, token)
        return self._apply("cancel", ticket, "PATIENT")

    # ---- aksi admin ----------------------------------------------------
    def get_for_admin(self, queue_id):
        ticket = self.repo.get_ticket(queue_id)
        if not ticket:
            raise NotFound("Tiket tidak ditemukan", code="TICKET_NOT_FOUND")
        return self._present(ticket, self.repo.get_schedule(ticket["scheduleId"]), with_position=True, admin=True)

    def admin_action(self, queue_id, action, actor):
        ticket = self.repo.get_ticket(queue_id)
        if not ticket:
            raise NotFound("Tiket tidak ditemukan", code="TICKET_NOT_FOUND")
        return self._apply(action, ticket, actor, admin=True)

    def call_next(self, schedule_id, actor):
        if not self.repo.get_schedule(schedule_id):
            raise NotFound("Jadwal tidak ditemukan", code="SCHEDULE_NOT_FOUND")
        for _ in range(5):  # dua admin bersamaan: yang kalah mencoba tiket berikutnya
            waiting = self.repo.list_by_schedule_status(schedule_id, "CHECKED_IN", limit=1)
            if not waiting:
                raise NotFound("Tidak ada antrean yang menunggu", code="NO_WAITING")
            try:
                return self._apply("call", waiting[0], actor, admin=True)
            except InvalidTransition:
                continue
        raise Conflict("Terlalu banyak perebutan antrean, coba lagi", code="CALL_NEXT_CONTENTION")

    def _apply(self, action, ticket, actor, admin=False):
        allowed, to_status, ts_field = ACTIONS[action]
        stamp = iso_wib(self.clock())
        updated = self.repo.transition(
            ticket, allowed, to_status, {ts_field: stamp}, {"status": to_status, "at": stamp, "actor": actor})
        if to_status in RELEASE_LOCK_ON:
            self._release(updated.get("phoneHash"), updated["scheduleId"], updated["queueDate"], updated["queueId"])
        return self._present(updated, self.repo.get_schedule(updated["scheduleId"]), admin=admin)

    # ---- tampilan ------------------------------------------------------
    def _ahead(self, ticket):
        if ticket["status"] not in keys.ACTIVE:
            return 0
        return sum(self.repo.count_schedule_status(ticket["scheduleId"], s, below=ticket["queueNumber"])
                   for s in keys.ACTIVE)

    def _present(self, t, sched, with_token=False, with_position=False, admin=False):
        sched = sched or {}
        view = {
            "queueId": t["queueId"], "scheduleId": t["scheduleId"], "doctorId": t["doctorId"],
            "doctorName": sched.get("doctorName"), "serviceCategory": sched.get("serviceCategory"),
            "queueDate": t["queueDate"], "startTime": sched.get("startTime"), "endTime": sched.get("endTime"),
            "queueNumber": int(t["queueNumber"]), "status": t["status"], "source": t.get("source"),
            "patientName": t["patientName"],
            "patientPhone": t.get("patientPhone") if admin else mask_phone(t.get("patientPhone")),
            "bookedAt": t.get("bookedAt"), "checkedInAt": t.get("checkedInAt"), "calledAt": t.get("calledAt"),
            "startedAt": t.get("startedAt"), "completedAt": t.get("completedAt"), "cancelledAt": t.get("cancelledAt"),
        }
        if with_position:
            ahead = self._ahead(t)
            view["patientsAhead"] = ahead
            view["estimatedWaitMinutes"] = (
                ahead * int(sched.get("avgServiceMinutes", self.cfg.avg_service_minutes))
                if t["status"] in keys.ACTIVE else None)
        if with_token:
            view["ticketToken"] = tok.sign_ticket(self.key, t["queueId"], t["scheduleId"])
        return view

    # ---- progres jadwal & daftar admin ---------------------------------
    def progress(self, schedule_id):
        sched = self.repo.get_schedule(schedule_id)
        if not sched:
            raise NotFound("Jadwal tidak ditemukan", code="SCHEDULE_NOT_FOUND")
        current = 0
        for status in ("CALLED", "IN_SERVICE", "COMPLETED"):
            top = self.repo.list_by_schedule_status(schedule_id, status, limit=1, descending=True)
            if top:
                current = max(current, int(top[0]["queueNumber"]))
        last = self.repo.get_last_numbers([(schedule_id, sched["serviceDate"])])[(schedule_id, sched["serviceDate"])]
        return {
            "scheduleId": schedule_id, "currentNumber": current,
            "waitingCount": self.repo.count_schedule_status(schedule_id, "CHECKED_IN"),
            "lastIssuedNumber": last, "quota": int(sched["quota"]),
        }

    def list_for_admin(self, date, doctor_id=None, status=None, schedule_id=None):
        if schedule_id:   # lewat GSI jadwal+status: biaya ~ jumlah tiket jadwal itu, tidak ikut membengkak oleh data hari yang sama
            statuses = (status,) if status else keys.STATUSES
            tickets = [t for st in statuses for t in self.repo.list_by_schedule_status(schedule_id, st)]
        else:
            tickets = self.repo.list_by_date(date, status)
        if doctor_id:
            tickets = [t for t in tickets if t["doctorId"] == doctor_id]
        tickets.sort(key=lambda t: int(t["queueNumber"]))
        scheds = {}
        for t in tickets:
            if t["scheduleId"] not in scheds:
                scheds[t["scheduleId"]] = self.repo.get_schedule(t["scheduleId"])
        return [self._present(t, scheds[t["scheduleId"]], admin=True) for t in tickets]
