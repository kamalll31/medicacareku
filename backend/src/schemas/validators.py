"""Validasi input manual (tanpa Pydantic agar paket dan cold start tetap ringan)."""
import re
from datetime import datetime

from utils.errors import ValidationError

CATEGORIES = {
    "UMUM": "Dokter Umum",
    "GIGI": "Dokter Gigi",
    "KULIT": "Layanan Kulit / Skincare",
}
SCHEDULE_STATUSES = ("OPEN", "CLOSED")

_CTRL = re.compile(r"[\x00-\x1f\x7f]")
_IDEM = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
_TIME = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
_PHONE = re.compile(r"^08\d{8,12}$")


def clean_text(value, field, min_len=1, max_len=100, required=True):
    if value is None or value == "":
        if required:
            raise ValidationError(f"{field} wajib diisi")
        return None
    if not isinstance(value, str):
        raise ValidationError(f"{field} harus berupa teks")
    v = " ".join(value.split())
    if _CTRL.search(value):
        raise ValidationError(f"{field} mengandung karakter tidak valid")
    if not (min_len <= len(v) <= max_len):
        raise ValidationError(f"{field} harus {min_len}-{max_len} karakter")
    return v


def normalize_phone(value, required=True):
    if value is None or value == "":
        if required:
            raise ValidationError("Nomor telepon wajib diisi")
        return None
    if not isinstance(value, str):
        raise ValidationError("Nomor telepon harus berupa teks")
    p = re.sub(r"[\s\-().]", "", value)
    if p.startswith("+62"):
        p = "0" + p[3:]
    elif p.startswith("62"):
        p = "0" + p[2:]
    if not _PHONE.match(p):
        raise ValidationError("Format nomor telepon tidak valid (contoh: 081234567890)")
    return p


def mask_phone(phone):
    if not phone:
        return None
    return phone[:4] + "*" * max(len(phone) - 7, 2) + phone[-3:]


def idempotency_key(value):
    if not value:
        raise ValidationError("Header Idempotency-Key wajib diisi", code="IDEMPOTENCY_KEY_REQUIRED")
    if not _IDEM.match(value):
        raise ValidationError("Idempotency-Key harus 8-128 karakter [A-Za-z0-9_-]")
    return value


def date_str(value, field="tanggal"):
    try:
        datetime.strptime(str(value), "%Y-%m-%d")
    except ValueError:
        raise ValidationError(f"{field} harus berformat YYYY-MM-DD")
    return str(value)


def time_str(value, field="jam"):
    if not isinstance(value, str) or not _TIME.match(value):
        raise ValidationError(f"{field} harus berformat HH:MM")
    return value


def int_range(value, field, lo, hi):
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError(f"{field} harus berupa bilangan bulat")
    if not (lo <= value <= hi):
        raise ValidationError(f"{field} harus antara {lo} dan {hi}")
    return value


def ticket_body(body):
    return {
        "scheduleId": clean_text(body.get("scheduleId"), "scheduleId", 3, 64),
        "patientName": clean_text(body.get("patientName"), "Nama pasien", 2, 100),
        "patientPhone": normalize_phone(body.get("patientPhone")),
    }


def walkin_body(body):
    return {
        "scheduleId": clean_text(body.get("scheduleId"), "scheduleId", 3, 64),
        "patientName": clean_text(body.get("patientName"), "Nama pasien", 2, 100),
        "patientPhone": normalize_phone(body.get("patientPhone"), required=False),
    }


def doctor_body(body, partial=False):
    out = {}
    if not partial or "name" in body:
        out["name"] = clean_text(body.get("name"), "Nama dokter", 2, 100)
    if not partial or "serviceCategory" in body:
        c = body.get("serviceCategory")
        if c not in CATEGORIES:
            raise ValidationError("serviceCategory harus salah satu dari: " + ", ".join(CATEGORIES))
        out["serviceCategory"] = c
    if "description" in body:
        out["description"] = clean_text(body.get("description"), "Deskripsi", 0, 500, required=False) or ""
    if "isActive" in body:
        if not isinstance(body["isActive"], bool):
            raise ValidationError("isActive harus boolean")
        out["isActive"] = body["isActive"]
    if partial and not out:
        raise ValidationError("Tidak ada field yang diubah")
    return out


def schedule_body(body, partial=False):
    out = {}
    if not partial:
        out["doctorId"] = clean_text(body.get("doctorId"), "doctorId", 3, 64)
        out["serviceDate"] = date_str(body.get("serviceDate"), "serviceDate")
    if not partial or "startTime" in body:
        out["startTime"] = time_str(body.get("startTime"), "startTime")
    if not partial or "endTime" in body:
        out["endTime"] = time_str(body.get("endTime"), "endTime")
    if not partial or "quota" in body:
        out["quota"] = int_range(body.get("quota"), "quota", 1, 100000)
    if "avgServiceMinutes" in body:
        out["avgServiceMinutes"] = int_range(body["avgServiceMinutes"], "avgServiceMinutes", 1, 240)
    if "status" in body:
        if body["status"] not in SCHEDULE_STATUSES:
            raise ValidationError("status harus OPEN atau CLOSED")
        out["status"] = body["status"]
    if "startTime" in out and "endTime" in out and out["endTime"] <= out["startTime"]:
        raise ValidationError("endTime harus setelah startTime")
    if partial and not out:
        raise ValidationError("Tidak ada field yang diubah")
    return out
