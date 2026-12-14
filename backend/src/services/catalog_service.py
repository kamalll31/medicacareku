"""Dokter dan jadwal (publik: baca; admin: kelola)."""
import uuid

from schemas.validators import CATEGORIES
from utils.config import Config
from utils.errors import Conflict, NotFound, ValidationError
from utils.timeutil import iso_wib, utc_now, wib_date


class CatalogService:
    def __init__(self, repo, clock=utc_now, cfg=None):
        self.repo, self.clock, self.cfg = repo, clock, cfg or Config()

    # ---- dokter --------------------------------------------------------
    @staticmethod
    def _doctor_view(d):
        return {**{k: d.get(k) for k in ("doctorId", "name", "serviceCategory", "description", "isActive")},
                "serviceCategoryLabel": CATEGORIES.get(d["serviceCategory"])}

    def list_doctors(self, category=None):
        if category and category not in CATEGORIES:
            raise ValidationError("Kategori tidak dikenal")
        return [self._doctor_view(d) for d in self.repo.list_doctors(category)]

    def get_doctor(self, doctor_id):
        d = self.repo.get_doctor(doctor_id)
        if not d:
            raise NotFound("Dokter tidak ditemukan", code="DOCTOR_NOT_FOUND")
        return self._doctor_view(d)

    def create_doctor(self, data):
        d = {"doctorId": "DOC-" + uuid.uuid4().hex[:16], "description": "", "isActive": True,
             "createdAt": iso_wib(self.clock()), **data}
        self.repo.put_doctor(d)
        return self._doctor_view(d)

    def update_doctor(self, doctor_id, data):
        d = self.repo.update_doctor(doctor_id, data)
        if not d:
            raise NotFound("Dokter tidak ditemukan", code="DOCTOR_NOT_FOUND")
        return self._doctor_view(d)

    def deactivate_doctor(self, doctor_id):
        return self.update_doctor(doctor_id, {"isActive": False})

    # ---- jadwal --------------------------------------------------------
    def _schedule_views(self, items):
        pairs = [(s["scheduleId"], s["serviceDate"]) for s in items]
        issued = self.repo.get_last_numbers(pairs) if pairs else {}
        out = []
        for s in items:
            n = issued.get((s["scheduleId"], s["serviceDate"]), 0)
            out.append({**{k: s.get(k) for k in ("scheduleId", "doctorId", "doctorName", "serviceCategory",
                                                 "serviceDate", "startTime", "endTime", "status",
                                                 "quota", "avgServiceMinutes")},
                        "issuedCount": n, "remainingQuota": max(int(s["quota"]) - n, 0)})
        return out

    def list_schedules(self, date=None, doctor_id=None):
        today = wib_date(self.clock())
        if doctor_id:
            items = self.repo.list_schedules(date=date, doctor_id=doctor_id, from_date=None if date else today)
        else:
            items = self.repo.list_schedules(date=date or today)
        return self._schedule_views(items)

    def create_schedule(self, data):
        doctor = self.repo.get_doctor(data["doctorId"])
        if not doctor or not doctor.get("isActive", True):
            raise NotFound("Dokter tidak ditemukan atau tidak aktif", code="DOCTOR_NOT_FOUND")
        if data["serviceDate"] < wib_date(self.clock()):
            raise Conflict("Tanggal jadwal sudah lewat", code="SCHEDULE_PAST")
        s = {"scheduleId": "SCH-" + uuid.uuid4().hex[:16], "status": "OPEN",
             "avgServiceMinutes": self.cfg.avg_service_minutes,
             "doctorName": doctor["name"], "serviceCategory": doctor["serviceCategory"],
             "createdAt": iso_wib(self.clock()), **data}
        self.repo.put_schedule(s)
        return self._schedule_views([s])[0]

    def update_schedule(self, schedule_id, data):
        cur = self.repo.get_schedule(schedule_id)
        if not cur:
            raise NotFound("Jadwal tidak ditemukan", code="SCHEDULE_NOT_FOUND")
        start, end = data.get("startTime", cur["startTime"]), data.get("endTime", cur["endTime"])
        if end <= start:
            raise ValidationError("endTime harus setelah startTime")
        s = self.repo.update_schedule(schedule_id, data)
        return self._schedule_views([s])[0]
