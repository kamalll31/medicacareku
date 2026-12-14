"""Smoke test + uji concurrency terhadap API yang sudah dideploy (hanya pustaka standar).

  python scripts/smoke_test.py --api https://xxxx.execute-api.ap-southeast-2.amazonaws.com/dev \
         --admin-token <ACCESS_TOKEN>        # dari scripts/get_admin_token.py

Membuat data uji sintetis (dokter + jadwal besok). Aman dijalankan berulang.
Exit code 0 bila semua pemeriksaan lulus.
"""
import argparse
import json
import random
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

WIB = timezone(timedelta(hours=7))
results = []


def call(base, method, path, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    h = {"content-type": "application/json", **(headers or {})}
    req = urllib.request.Request(base + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw) if raw else None
        except ValueError:
            return e.code, {"raw": raw}


THROTTLE_CODES = (429, 503)  # HTTP API melaporkan throttle Lambda sebagai 503, throttle API Gateway sebagai 429
_throttled = 0
_lock = threading.Lock()


def call_retry(base, method, path, body=None, headers=None, attempts=6):
    """Ulangi respons throttle (429/503) dengan exponential backoff + jitter.

    Aman untuk POST /queues karena memakai Idempotency-Key yang sama: request yang
    ditolak sebelum menjalankan kode tidak punya efek, dan yang sempat jalan akan
    di-replay (200) alih-alih membuat tiket kedua.
    """
    global _throttled
    for i in range(attempts):
        status, resp = call(base, method, path, body, headers)
        if status not in THROTTLE_CODES:
            return status, resp
        with _lock:
            _throttled += 1
        time.sleep(min(0.2 * (2 ** i), 3) * (0.5 + random.random()))
    return status, resp


def check(name, cond, detail=""):
    results.append(cond)
    print(("PASS  " if cond else "FAIL  ") + name + (f"   [{detail}]" if detail and not cond else ""))


def code_of(body):
    return (body or {}).get("error", {}).get("code")


def rand_phone():
    return "08" + "".join(random.choice("0123456789") for _ in range(10))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", required=True)
    ap.add_argument("--admin-token", required=True)
    ap.add_argument("--quota", type=int, default=5)
    ap.add_argument("--parallel", type=int, default=12)
    a = ap.parse_args()
    base = a.api.rstrip("/")
    adm = {"authorization": "Bearer " + a.admin_token}

    s, b = call_retry(base, "GET", "/health")
    check("health 200", s == 200, s)

    s, b = call_retry(base, "GET", "/admin/queues")
    check("endpoint admin tanpa token ditolak (401/403)", s in (401, 403), s)

    s, b = call_retry(base, "POST", "/admin/doctors", {"name": "dr. Smoke Test", "serviceCategory": "UMUM"}, adm)
    check("admin membuat dokter", s == 201, (s, b))
    if s != 201:
        sys.exit("Tidak bisa lanjut tanpa dokter (cek token admin dan group 'admin').")
    doctor = b["doctorId"]
    tomorrow = (datetime.now(WIB) + timedelta(days=1)).strftime("%Y-%m-%d")
    sched_body = {"doctorId": doctor, "serviceDate": tomorrow, "startTime": "09:00", "endTime": "15:00"}
    s, b = call_retry(base, "POST", "/admin/schedules", {**sched_body, "quota": a.quota}, adm)
    check("admin membuat jadwal berkuota kecil", s == 201, (s, b))
    sid = b["scheduleId"]
    s, b2 = call_retry(base, "POST", "/admin/schedules", {**sched_body, "quota": 50}, adm)
    sid_big = b2["scheduleId"]

    s, b = call_retry(base, "GET", f"/schedules?doctorId={doctor}")
    check("jadwal publik terlihat dengan sisa kuota", s == 200 and len(b["items"]) == 2, (s, b))

    # --- concurrency: nomor unik, kuota tidak terlampaui -----------------
    def book(i):
        body = {"scheduleId": sid, "patientName": f"Pasien {i}", "patientPhone": rand_phone()}
        key = "smoke-" + uuid.uuid4().hex
        st, bd = call_retry(base, "POST", "/queues", body, {"idempotency-key": key})
        return st, bd, body, key

    with ThreadPoolExecutor(a.parallel) as ex:
        out = list(ex.map(book, range(a.parallel)))
    if _throttled:
        print(f"INFO  {_throttled} respons throttle (429/503) diterima lalu diulang dengan Idempotency-Key sama. "
              "Kemungkinan kuota concurrency Lambda < jumlah request paralel; cek metrik Throttles.")
    still = [o[0] for o in out if o[0] in THROTTLE_CODES]
    check("tidak ada request yang tetap throttle setelah retry", not still,
          f"{len(still)} request masih {set(still)}: naikkan kuota concurrency atau kurangi --parallel")
    ok = [o for o in out if o[0] == 201]
    full = [o for o in out if o[0] == 409 and code_of(o[1]) == "QUOTA_FULL"]
    numbers = sorted(o[1]["queueNumber"] for o in ok)
    check(f"{a.parallel} request bersamaan: tepat {a.quota} sukses", len(ok) == a.quota, [o[0] for o in out])
    check("sisanya ditolak QUOTA_FULL", len(full) == a.parallel - a.quota, [o[0] for o in out])
    check("nomor unik 1..kuota tanpa duplikat", numbers == list(range(1, a.quota + 1)), numbers)

    # --- idempotency & duplikat telepon -----------------------------------
    st, first, body, key = ok[0]
    s, again = call_retry(base, "POST", "/queues", body, {"idempotency-key": key})
    check("replay idempotent: 200 + tiket sama", s == 200 and again["queueId"] == first["queueId"], (s, again))

    ph = rand_phone()
    s1, t1 = call_retry(base, "POST", "/queues", {"scheduleId": sid_big, "patientName": "Dup", "patientPhone": ph},
                  {"idempotency-key": "smoke-" + uuid.uuid4().hex})
    s2, t2 = call_retry(base, "POST", "/queues", {"scheduleId": sid_big, "patientName": "Dup", "patientPhone": ph},
                  {"idempotency-key": "smoke-" + uuid.uuid4().hex})
    check("telepon sama: tiket kedua ditolak", s1 == 201 and s2 == 409 and code_of(t2) == "DUPLICATE_ACTIVE_TICKET", (s1, s2, t2))

    s, b = call_retry(base, "POST", "/queues", {"scheduleId": sid_big, "patientName": "X", "patientPhone": rand_phone()})
    check("tanpa Idempotency-Key ditolak 400", s == 400, (s, b))

    # --- akses tiket oleh pasien -------------------------------------------
    byn = {o[1]["queueNumber"]: o[1] for o in ok}
    t_a, t_b = byn[1], byn[2]
    s, b = call_retry(base, "GET", f"/queues/{t_a['queueId']}", headers={"x-ticket-token": t_a["ticketToken"]})
    check("pasien melihat tiket sendiri", s == 200 and b["status"] == "BOOKED" and "patientsAhead" in b, (s, b))
    s, b = call_retry(base, "GET", f"/queues/{t_a['queueId']}")
    check("tanpa token ditolak 401", s == 401, s)
    s, b = call_retry(base, "GET", f"/queues/{t_a['queueId']}", headers={"x-ticket-token": t_b["ticketToken"]})
    check("token tiket lain ditolak 403", s == 403, s)

    # --- alur admin ------------------------------------------------------------
    for t in (t_a, t_b):
        s, b = call_retry(base, "POST", f"/admin/queues/{t['queueId']}/check-in", headers=adm)
        check(f"check-in nomor {t['queueNumber']}", s == 200 and b["status"] == "CHECKED_IN", (s, b))
    s, b = call_retry(base, "POST", f"/admin/queues/{t_a['queueId']}/check-in", headers=adm)
    check("check-in ganda ditolak 409", s == 409 and code_of(b) == "INVALID_TRANSITION", (s, b))
    s, b = call_retry(base, "POST", f"/admin/schedules/{sid}/call-next", headers=adm)
    check("call-next memanggil nomor 1", s == 200 and b["queueNumber"] == 1 and b["status"] == "CALLED", (s, b))
    for act, want in (("start", "IN_SERVICE"), ("complete", "COMPLETED")):
        s, b = call_retry(base, "POST", f"/admin/queues/{t_a['queueId']}/{act}", headers=adm)
        check(f"{act} -> {want}", s == 200 and b["status"] == want, (s, b))
    s, b = call_retry(base, "POST", f"/admin/schedules/{sid}/call-next", headers=adm)
    check("call-next berikutnya memanggil nomor 2", s == 200 and b["queueNumber"] == 2, (s, b))
    s, b = call_retry(base, "GET", f"/schedules/{sid}/progress")
    check("progres: current=2, issued=kuota", s == 200 and b["currentNumber"] == 2 and b["lastIssuedNumber"] == a.quota, (s, b))

    s, b = call_retry(base, "POST", f"/queues/{t_b['queueId']}/cancel", headers={"x-ticket-token": t_b["ticketToken"]})
    check("pasien tidak bisa membatalkan tiket yang sedang dipanggil (409)", s == 409, (s, b))
    t_c = byn[3]
    s, b = call_retry(base, "POST", f"/queues/{t_c['queueId']}/cancel", headers={"x-ticket-token": t_c["ticketToken"]})
    check("pasien membatalkan tiket BOOKED", s == 200 and b["status"] == "CANCELLED", (s, b))

    s, b = call_retry(base, "POST", "/admin/queues/walk-in", {"scheduleId": sid_big, "patientName": "Walk In"}, adm)
    check("walk-in tanpa telepon langsung CHECKED_IN", s == 201 and b["status"] == "CHECKED_IN", (s, b))
    s, b = call_retry(base, "GET", f"/admin/queues?date={tomorrow}", headers=adm)
    check("daftar antrean admin", s == 200 and len(b["items"]) >= a.quota, (s, b))
    s, b = call_retry(base, "GET", f"/admin/dashboard?date={tomorrow}", headers=adm)
    check("dashboard menghitung check-in", s == 200 and b["totalCheckedIn"] >= 3, (s, b))

    passed = sum(results)
    print(f"\n{passed}/{len(results)} pemeriksaan lulus")
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
