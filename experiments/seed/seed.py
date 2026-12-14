"""Seed dataset sintetis yang konsisten antar-run (bagian 18.3 dokumen).

  python experiments/seed/seed.py --api <ApiUrl> --admin-token <token>

Membuat 6 dokter (2 per kategori), jadwal 3 hari ke depan per dokter (kuota 200), dan satu jadwal berkuota
kecil (20) untuk verifikasi bahwa kuota tidak terlampaui. Beban k6 memakai jadwal terpisah (kuota besar) yang
dibuat per-run oleh run_k6.py agar counter selalu mulai dari nol. Hasil ditulis ke experiments/seed/seed.json.
Idempoten kasar: bila sudah ada >= 6 dokter, dokter tidak dibuat lagi (kecuali --force).
"""
import argparse
import json
import sys
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import common as c  # noqa: E402

DOCTORS = [("UMUM", "dr. Sintetis Umum A"), ("UMUM", "dr. Sintetis Umum B"),
           ("GIGI", "drg. Sintetis Gigi A"), ("GIGI", "drg. Sintetis Gigi B"),
           ("KULIT", "dr. Sintetis Kulit A"), ("KULIT", "dr. Sintetis Kulit B")]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", required=True)
    ap.add_argument("--admin-token")
    ap.add_argument("--region", default="ap-southeast-2")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--out", default=str(Path(__file__).with_name("seed.json")))
    a = ap.parse_args()
    token = c.admin_token(a)
    adm = {"authorization": "Bearer " + token}

    s, b = c.call_retry(a.api, "GET", "/doctors")
    existing = b["items"] if s == 200 else []
    doctors = existing
    if len(existing) < len(DOCTORS) or a.force:
        doctors = []
        for cat, name in DOCTORS:
            s, b = c.call_retry(a.api, "POST", "/admin/doctors", {"name": name, "serviceCategory": cat}, adm)
            if s != 201:
                sys.exit(f"Gagal membuat dokter {name}: {s} {b}")
            doctors.append(b)
    schedules = []
    base_day = datetime.now(c.WIB).date()
    for d in doctors:
        for i in (1, 2, 3):
            body = {"doctorId": d["doctorId"], "serviceDate": (base_day + timedelta(days=i)).isoformat(),
                    "startTime": "08:00", "endTime": "16:00", "quota": 200}
            s, b = c.call_retry(a.api, "POST", "/admin/schedules", body, adm)
            if s != 201:
                sys.exit(f"Gagal membuat jadwal: {s} {b}")
            schedules.append(b["scheduleId"])
    small = c.create_schedule(a.api, token, quota=20, doctor_id=doctors[0]["doctorId"])
    out = {"doctors": [d["doctorId"] for d in doctors], "schedules": schedules, "quota_test": small}
    Path(a.out).write_text(json.dumps(out, indent=2))
    print(f"seed selesai: {len(doctors)} dokter, {len(schedules)} jadwal katalog, jadwal kuota-20 = {small['scheduleId']}")
    print(f"ditulis ke {a.out}")


if __name__ == "__main__":
    main()
