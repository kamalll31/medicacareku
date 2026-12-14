"""Repository in-memory: implementasi referensi dengan semantik yang sama seperti DynamoDB.

Dipakai untuk unit test dan pengembangan lokal. Operasi atomik dijaga satu lock,
meniru conditional write DynamoDB. TIDAK menggantikan integration test terhadap
DynamoDB sungguhan.
"""
import copy
import threading

from repositories import keys
from utils.errors import Conflict, InvalidTransition, QuotaFull


class MemoryRepository:
    def __init__(self):
        self._lock = threading.RLock()
        self.doctors, self.schedules, self.tickets, self.control = {}, {}, {}, {}
        self.connections = {}
        self.fail_next_put_ticket = False  # injeksi kegagalan untuk pengujian

    # ---- katalog -------------------------------------------------------
    def put_doctor(self, d):
        with self._lock:
            self.doctors[d["doctorId"]] = copy.deepcopy(d)

    def get_doctor(self, doctor_id):
        with self._lock:
            return copy.deepcopy(self.doctors.get(doctor_id))

    def update_doctor(self, doctor_id, fields):
        with self._lock:
            if doctor_id not in self.doctors:
                return None
            self.doctors[doctor_id].update(fields)
            return copy.deepcopy(self.doctors[doctor_id])

    def list_doctors(self, category=None, active_only=True):
        with self._lock:
            out = [d for d in self.doctors.values()
                   if (not category or d["serviceCategory"] == category)
                   and (not active_only or d.get("isActive", True))]
            return copy.deepcopy(sorted(out, key=lambda d: (d["serviceCategory"], d["name"])))

    def put_schedule(self, s):
        with self._lock:
            self.schedules[s["scheduleId"]] = copy.deepcopy(s)

    def get_schedule(self, schedule_id):
        with self._lock:
            return copy.deepcopy(self.schedules.get(schedule_id))

    def update_schedule(self, schedule_id, fields):
        with self._lock:
            if schedule_id not in self.schedules:
                return None
            self.schedules[schedule_id].update(fields)
            return copy.deepcopy(self.schedules[schedule_id])

    def list_schedules(self, date=None, doctor_id=None, from_date=None):
        with self._lock:
            out = []
            for s in self.schedules.values():
                if doctor_id and s["doctorId"] != doctor_id:
                    continue
                if date and s["serviceDate"] != date:
                    continue
                if from_date and not date and s["serviceDate"] < from_date:
                    continue
                out.append(s)
            return copy.deepcopy(sorted(out, key=lambda s: (s["serviceDate"], s["startTime"])))

    def get_last_numbers(self, pairs):
        with self._lock:
            return {(sid, d): int(self.control.get(f"COUNTER#{sid}#{d}", {}).get("lastNumber", 0))
                    for sid, d in pairs}

    # ---- kontrol: counter, kunci telepon, idempotency ------------------
    def next_number(self, schedule_id, date, quota, ttl):
        with self._lock:
            item = self.control.setdefault(f"COUNTER#{schedule_id}#{date}", {"lastNumber": 0, "ttl": ttl})
            if item["lastNumber"] >= quota:
                raise QuotaFull("Kuota jadwal sudah penuh")
            item["lastNumber"] += 1
            return item["lastNumber"]

    def acquire_phone_lock(self, phone_hash, schedule_id, date, queue_id, ttl):
        with self._lock:
            pk = f"PHONE#{phone_hash}#{schedule_id}#{date}"
            if pk in self.control:
                return False
            self.control[pk] = {"queueId": queue_id, "ttl": ttl}
            return True

    def release_phone_lock(self, phone_hash, schedule_id, date, queue_id):
        with self._lock:
            pk = f"PHONE#{phone_hash}#{schedule_id}#{date}"
            if self.control.get(pk, {}).get("queueId") == queue_id:
                del self.control[pk]

    def idem_begin(self, key, fingerprint, now, lock_seconds, ttl):
        with self._lock:
            pk = f"IDEM#{key}"
            item = self.control.get(pk)
            if item is None:
                self.control[pk] = {"idemState": "IN_PROGRESS", "fingerprint": fingerprint,
                                    "lockedUntil": now + lock_seconds, "ttl": ttl}
                return "NEW", None
            if item["fingerprint"] != fingerprint:
                return "MISMATCH", None
            if item["idemState"] == "COMPLETED":
                return "DONE", item["queueId"]
            if item["lockedUntil"] < now:  # pemilik sebelumnya diduga mati: ambil alih
                item["lockedUntil"] = now + lock_seconds
                return "NEW", None
            return "IN_PROGRESS", None

    def idem_complete(self, key, queue_id, ttl):
        with self._lock:
            item = self.control[f"IDEM#{key}"]
            item.update({"idemState": "COMPLETED", "queueId": queue_id, "ttl": ttl})

    def idem_abort(self, key):
        with self._lock:
            self.control.pop(f"IDEM#{key}", None)

    # ---- tiket ---------------------------------------------------------
    def put_ticket(self, t):
        with self._lock:
            if self.fail_next_put_ticket:
                self.fail_next_put_ticket = False
                raise RuntimeError("kegagalan tulis (simulasi)")
            if t["queueId"] in self.tickets:
                raise Conflict("Tiket sudah ada")
            self.tickets[t["queueId"]] = copy.deepcopy(keys.apply({k: v for k, v in t.items() if v is not None}))

    def get_ticket(self, queue_id):
        with self._lock:
            return copy.deepcopy(self.tickets.get(queue_id))

    def transition(self, ticket, allowed_from, to_status, fields, history_entry):
        with self._lock:
            cur = self.tickets.get(ticket["queueId"])
            if cur is None or cur["status"] not in allowed_from:
                raise InvalidTransition("Transisi status tidak valid untuk status saat ini")
            cur.update(fields)
            cur["status"] = to_status
            cur.setdefault("statusHistory", []).append(history_entry)
            keys.apply(cur)
            return copy.deepcopy(cur)

    def list_by_schedule_status(self, schedule_id, status, limit=None, descending=False):
        with self._lock:
            key = keys.schedule_status(schedule_id, status)
            out = sorted((t for t in self.tickets.values() if t["scheduleStatus"] == key),
                         key=lambda t: t["queueNumber"], reverse=descending)
            return copy.deepcopy(out[:limit] if limit else out)

    def count_schedule_status(self, schedule_id, status, below=None):
        with self._lock:
            key = keys.schedule_status(schedule_id, status)
            return sum(1 for t in self.tickets.values()
                       if t["scheduleStatus"] == key and (below is None or t["queueNumber"] < below))

    def list_by_date(self, date, status=None):
        with self._lock:
            out = [t for t in self.tickets.values()
                   if t["queueDate"] == date and (status is None or t["status"] == status)]
            return copy.deepcopy(sorted(out, key=lambda t: t["queueNumber"]))

    # ---- koneksi WebSocket ---------------------------------------------
    def put_connection(self, item):
        with self._lock:
            self.connections[item["connectionId"]] = copy.deepcopy(item)

    def delete_connection(self, connection_id):
        with self._lock:
            self.connections.pop(connection_id, None)

    def list_connections(self, schedule_id):
        with self._lock:
            return copy.deepcopy([c for c in self.connections.values() if c["scheduleId"] == schedule_id])
