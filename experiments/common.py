"""Pustaka bersama skrip eksperimen (hanya pustaka standar)."""
import json
import math
import os
import random
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))   # wsclient

WIB = timezone(timedelta(hours=7))
RESULTS = ROOT / "experiments" / "results"


def call(base, method, path, body=None, headers=None, timeout=30):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base.rstrip("/") + path, data=data, method=method,
                                 headers={"content-type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, (json.loads(raw) if raw else None)
        except ValueError:
            return e.code, {"raw": raw}
    except (urllib.error.URLError, OSError) as e:
        return 0, {"error": str(e)}


def call_retry(base, method, path, body=None, headers=None, attempts=6):
    """Ulangi throttle (429/503) dengan exponential backoff + jitter (aman bila memakai Idempotency-Key)."""
    for i in range(attempts):
        status, resp = call(base, method, path, body, headers)
        if status not in (0, 429, 503):
            return status, resp
        time.sleep(min(0.2 * 2 ** i, 3) * (0.5 + random.random()))
    return status, resp


def cognito_token(region, client_id, user, password):
    req = urllib.request.Request(
        f"https://cognito-idp.{region}.amazonaws.com/",
        data=json.dumps({"AuthFlow": "USER_PASSWORD_AUTH", "ClientId": client_id,
                         "AuthParameters": {"USERNAME": user, "PASSWORD": password}}).encode(),
        headers={"Content-Type": "application/x-amz-json-1.1",
                 "X-Amz-Target": "AWSCognitoIdentityProviderService.InitiateAuth"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())["AuthenticationResult"]["AccessToken"]


def admin_token(args):
    """ADMIN_TOKEN (env/--admin-token) atau login Cognito (CLIENT_ID, ADMIN_USER, ADMIN_PASSWORD)."""
    tok = getattr(args, "admin_token", None) or os.environ.get("ADMIN_TOKEN")
    if tok:
        return tok
    env = os.environ
    if all(k in env for k in ("CLIENT_ID", "ADMIN_USER", "ADMIN_PASSWORD")):
        return cognito_token(getattr(args, "region", None) or env.get("AWS_REGION", "ap-southeast-2"),
                             env["CLIENT_ID"], env["ADMIN_USER"], env["ADMIN_PASSWORD"])
    sys.exit("Butuh --admin-token / ADMIN_TOKEN, atau CLIENT_ID + ADMIN_USER + ADMIN_PASSWORD.")


def token_minutes_left(token):
    """Sisa menit berlaku JWT (klaim exp), atau None bila bukan JWT / tak terbaca."""
    import base64
    try:
        payload = token.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        return (claims["exp"] - time.time()) / 60
    except (IndexError, KeyError, ValueError, AttributeError):
        return None


def parse_duration(text):
    """'30s' -> 30, '5m' -> 300, '1h' -> 3600 (format durasi k6 sederhana)."""
    text = str(text).strip()
    unit = {"s": 1, "m": 60, "h": 3600}.get(text[-1:])
    if unit is None:
        raise ValueError(f"durasi tidak dikenal: {text}")
    return float(text[:-1]) * unit


def tomorrow_wib():
    return (datetime.now(WIB) + timedelta(days=1)).strftime("%Y-%m-%d")


def metrics_incomplete(rdir, threshold=0.9):
    """True bila metrik API Gateway (Count) < threshold x request k6: tanda metrik CloudWatch belum terindeks/terambil lengkap."""
    try:
        m = json.loads((Path(rdir) / "metrics.json").read_text())
        k = json.loads((Path(rdir) / "k6-summary.json").read_text())
        reqs = k["metrics"]["http_reqs"]["values"]["count"]
    except (OSError, ValueError, KeyError):
        return False
    got = m["totals"].get("http_api_requests")
    return bool(reqs and got is not None and got < threshold * reqs)


def unique_service_date(run_id, today=None, span=700):
    """Tanggal jadwal unik per run (hash run_id) agar daftar jadwal/tiket pada tanggal itu TIDAK menumpuk antar-run.
    Tanpa ini, GET /schedules?date=... makin besar tiap run dan membiaskan biaya/latency berdasarkan urutan run."""
    import hashlib
    today = today or datetime.now(WIB).date()
    return (today + timedelta(days=1 + int(hashlib.sha1(run_id.encode()).hexdigest(), 16) % span)).isoformat()


def rand_phone():
    return "08" + "".join(random.choice("0123456789") for _ in range(10))


def ensure_doctor(base, token, category="UMUM", name="dr. Beban Uji"):
    adm = {"authorization": "Bearer " + token}
    s, b = call_retry(base, "GET", "/doctors")
    if s == 200 and b["items"]:
        return b["items"][0]["doctorId"]
    s, b = call_retry(base, "POST", "/admin/doctors", {"name": name, "serviceCategory": category}, adm)
    if s != 201:
        sys.exit(f"Gagal membuat dokter: {s} {b}")
    return b["doctorId"]


def create_schedule(base, token, quota=100000, doctor_id=None, date=None, start="06:00", end="23:59"):
    adm = {"authorization": "Bearer " + token}
    doctor_id = doctor_id or ensure_doctor(base, token)
    date = date or tomorrow_wib()
    s, b = call_retry(base, "POST", "/admin/schedules",
                      {"doctorId": doctor_id, "serviceDate": date, "startTime": start, "endTime": end, "quota": quota}, adm)
    if s != 201:
        sys.exit(f"Gagal membuat jadwal: {s} {b}")
    return {"scheduleId": b["scheduleId"], "doctorId": doctor_id, "serviceDate": date, "quota": quota}


def book(base, schedule_id, name="Pasien Uji", phone=None):
    import uuid
    s, b = call_retry(base, "POST", "/queues",
                      {"scheduleId": schedule_id, "patientName": name, "patientPhone": phone or rand_phone()},
                      {"idempotency-key": "exp-" + uuid.uuid4().hex})
    if s != 201:
        sys.exit(f"Gagal memesan tiket: {s} {b}")
    return b


def percentile(sorted_vals, p):
    """Nearest-rank."""
    if not sorted_vals:
        return None
    k = max(1, math.ceil(p / 100 * len(sorted_vals)))
    return sorted_vals[k - 1]


def stats(values):
    v = sorted(round(x, 1) if isinstance(x, float) else x for x in values)
    if not v:
        return {"n": 0}
    return {"n": len(v), "mean": round(sum(v) / len(v), 1), "min": v[0], "p50": percentile(v, 50),
            "p90": percentile(v, 90), "p95": percentile(v, 95), "p99": percentile(v, 99), "max": v[-1]}


def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds")


def results_dir(run_id):
    d = RESULTS / run_id
    d.mkdir(parents=True, exist_ok=True)
    return d
