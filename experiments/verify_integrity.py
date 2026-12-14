"""Verifikasi integritas data pasca-run (bagian 18.8, langkah 7): nomor ganda, kuota terlampaui, jumlah gap.

  python experiments/verify_integrity.py --api <ApiUrl> --admin-token <token> --schedule-id SCH-.. \
         --doctor-id DOC-.. --date YYYY-MM-DD [--quota 100000]

Membaca GET /admin/queues (satu respons; batas payload Lambda ~6 MB, cukup untuk beberapa ribu tiket).
Operasi ini menghabiskan RCU DynamoDB, jadi jalankan SETELAH jendela metrik run selesai.
Exit code 0 hanya bila tidak ada nomor ganda dan kuota tidak terlampaui.
"""
import argparse
import json
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402


def verify(api, token, schedule_id, doctor_id, date, quota=None):
    adm = {"authorization": "Bearer " + token}
    s, b = c.call_retry(api, "GET", f"/admin/queues?scheduleId={schedule_id}", headers=adm, attempts=4)
    if s != 200:
        return {"ok": False, "error": f"GET /admin/queues -> {s} {str(b)[:200]} (timeout fungsi atau payload > ~6 MB; "
                                      "integritas TIDAK terverifikasi, bukan terbukti valid)"}
    items = [i for i in b["items"] if i["scheduleId"] == schedule_id]
    numbers = [i["queueNumber"] for i in items]
    s2, p = c.call_retry(api, "GET", f"/schedules/{schedule_id}/progress")
    last = p["lastIssuedNumber"] if s2 == 200 else None
    dup = len(numbers) - len(set(numbers))
    out = {
        "tickets": len(items), "duplicate_numbers": dup, "last_issued": last,
        "gaps": (last - len(set(numbers))) if last is not None else None,   # nomor terbit tanpa tiket (kegagalan tulis)
        "over_quota": bool(quota is not None and last is not None and last > quota),
        "max_number": max(numbers) if numbers else 0, "by_status": dict(Counter(i["status"] for i in items)),
    }
    out["ok"] = dup == 0 and not out["over_quota"]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", required=True)
    ap.add_argument("--admin-token")
    ap.add_argument("--schedule-id", required=True)
    ap.add_argument("--doctor-id", required=True)
    ap.add_argument("--date", required=True)
    ap.add_argument("--quota", type=int)
    ap.add_argument("--region", default="ap-southeast-2")
    a = ap.parse_args()
    r = verify(a.api, c.admin_token(a), a.schedule_id, a.doctor_id, a.date, a.quota)
    print(json.dumps(r, indent=2))
    sys.exit(0 if r["ok"] else 1)


if __name__ == "__main__":
    main()
