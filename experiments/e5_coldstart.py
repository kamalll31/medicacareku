"""E5: pengukuran cold start (bagian 18.5). Butuh AWS CLI terkonfigurasi (aws lambda / aws logs).

  python experiments/e5_coldstart.py --stack medicacareku-dev --region ap-southeast-2 --api <ApiUrl> \
         --admin-token <token> --label m512-x86_64 --samples 30

Per sampel: (1) ubah satu environment variable fungsi (COLDSTART_NONCE) -> execution environment lama dibuang,
(2) kirim SATU request ke fungsi itu, (3) ambil baris REPORT dari CloudWatch Logs (Init Duration, Duration,
Billed Duration, Max Memory Used), (4) kirim beberapa request warm sebagai pembanding.
Fungsi yang diuji: public-catalog (GET /doctors; ringan) dan queues (GET /queues/{id}; memuat kunci token dari SSM
+ DynamoDB). Jalankan untuk TIAP konfigurasi memory/arsitektur yang ter-deploy (--label menandai konfigurasi).
Satu sampel butuh ~10-20 detik; 30 sampel x 2 fungsi ~ 10-15 menit.
"""
import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402

REPORT_RE = re.compile(
    r"REPORT RequestId:\s*(?P<id>\S+)\s+Duration:\s*(?P<dur>[\d.]+) ms\s+Billed Duration:\s*(?P<billed>\d+) ms\s+"
    r"Memory Size:\s*(?P<mem>\d+) MB\s+Max Memory Used:\s*(?P<used>\d+) MB(?:\s+Init Duration:\s*(?P<init>[\d.]+) ms)?")


def parse_report(message):
    m = REPORT_RE.search(message)
    if not m:
        return None
    g = m.groupdict()
    return {"request_id": g["id"], "duration_ms": float(g["dur"]), "billed_ms": int(g["billed"]),
            "memory_mb": int(g["mem"]), "max_used_mb": int(g["used"]),
            "init_ms": float(g["init"]) if g["init"] else None}


class Aws:
    def __init__(self, exe, region):
        self.exe, self.region = exe, region

    def run(self, *args, expect_json=True):
        cmd = [self.exe, *args, "--region", self.region] + (["--output", "json"] if expect_json else [])
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"aws {' '.join(args[:3])} gagal: {r.stderr.strip()[:300]}")
        return json.loads(r.stdout) if expect_json and r.stdout.strip() else {}


def force_cold(aws, fn):
    cfg = aws.run("lambda", "get-function-configuration", "--function-name", fn)
    env = (cfg.get("Environment") or {}).get("Variables", {})
    env["COLDSTART_NONCE"] = str(time.time_ns())   # ubah env var -> execution environment baru pada invokasi berikutnya
    aws.run("lambda", "update-function-configuration", "--function-name", fn,
            "--environment", json.dumps({"Variables": env}))
    aws.run("lambda", "wait", "function-updated", "--function-name", fn, expect_json=False)
    return cfg


def fetch_reports(aws, fn, since_ms, want_init, timeout=90):
    """Poll CloudWatch Logs sampai REPORT (dengan Init Duration bila want_init) muncul."""
    end = time.time() + timeout
    while time.time() < end:
        ev = aws.run("logs", "filter-log-events", "--log-group-name", f"/aws/lambda/{fn}",
                     "--start-time", str(since_ms), "--filter-pattern", "REPORT").get("events", [])
        reps = [r for r in (parse_report(e["message"]) for e in ev) if r]
        if (any(r["init_ms"] is not None for r in reps) if want_init else reps):
            return reps
        time.sleep(3)
    return []


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stack", required=True)
    ap.add_argument("--region", default="ap-southeast-2")
    ap.add_argument("--api", required=True)
    ap.add_argument("--admin-token")
    ap.add_argument("--label", required=True, help="mis. m512-x86_64")
    ap.add_argument("--functions", default="public-catalog,queues")
    ap.add_argument("--samples", type=int, default=30)
    ap.add_argument("--warm-requests", type=int, default=3)
    ap.add_argument("--aws", default="aws")
    ap.add_argument("--rep", type=int, default=1)
    a = ap.parse_args()
    aws = Aws(a.aws, a.region)
    token = c.admin_token(a)
    sched = c.create_schedule(a.api, token, quota=1000)
    ticket = c.book(a.api, sched["scheduleId"])
    triggers = {
        "public-catalog": lambda: c.call(a.api, "GET", "/doctors"),
        "queues": lambda: c.call(a.api, "GET", f"/queues/{ticket['queueId']}", headers={"x-ticket-token": ticket["ticketToken"]}),
    }
    run_id = f"E5-{a.label}-r{a.rep}-{time.strftime('%m%d%H%M%S')}"
    rdir = c.results_dir(run_id)
    t_all0, out = time.time(), {}
    for short in a.functions.split(","):
        fn = f"{a.stack}-{short}"
        samples, skipped = [], 0
        for i in range(a.samples):
            cfg = force_cold(aws, fn)
            since = int(time.time() * 1000) - 2000
            t0 = time.time()
            status, _ = triggers[short]()
            e2e_cold = (time.time() - t0) * 1000
            warm = []
            for _ in range(a.warm_requests):
                t1 = time.time()
                triggers[short]()
                warm.append((time.time() - t1) * 1000)
            reps = fetch_reports(aws, fn, since, want_init=True)
            cold = [r for r in reps if r["init_ms"] is not None]
            if status != 200 or not cold:
                skipped += 1
                print(f"  [{short}] sampel {i + 1}: dilewati (HTTP {status}, REPORT cold {'ada' if cold else 'tidak ada'})")
                continue
            r = cold[-1]
            warm_reps = [x["duration_ms"] for x in reps if x["init_ms"] is None]
            samples.append({**r, "e2e_cold_ms": round(e2e_cold, 1), "e2e_warm_ms": [round(w, 1) for w in warm],
                            "warm_duration_ms": warm_reps, "memory_config_mb": cfg.get("MemorySize"),
                            "architectures": cfg.get("Architectures"), "code_size": cfg.get("CodeSize")})
            print(f"  [{short}] {i + 1}/{a.samples} init={r['init_ms']:.0f}ms dur={r['duration_ms']:.1f}ms "
                  f"billed={r['billed_ms']}ms e2e={e2e_cold:.0f}ms warm_e2e~{sorted(warm)[len(warm) // 2]:.0f}ms")
        warm_all = [w for s in samples for w in s["e2e_warm_ms"]]
        out[short] = {
            "function": fn, "samples": len(samples), "skipped": skipped,
            "init_ms": c.stats([s["init_ms"] for s in samples]), "duration_ms_cold": c.stats([s["duration_ms"] for s in samples]),
            "billed_ms_cold": c.stats([s["billed_ms"] for s in samples]), "e2e_cold_ms": c.stats([s["e2e_cold_ms"] for s in samples]),
            "e2e_warm_ms": c.stats(warm_all), "max_used_mb": c.stats([s["max_used_mb"] for s in samples]),
            "raw": samples,
        }
    (rdir / "e5.json").write_text(json.dumps({"run_id": run_id, "label": a.label, "stack": a.stack, "region": a.region,
                                              "functions": out}, indent=2))
    (rdir / "run.json").write_text(json.dumps({"run_id": run_id, "experiment": "E5", "label": a.label, "stack": a.stack,
        "region": a.region, "rep": a.rep, "started_epoch": int(t_all0), "ended_epoch": int(time.time())}, indent=2))
    print("\nRingkasan (ms):")
    for short, v in out.items():
        print(f"  {short:<15} sampel={v['samples']} (dilewati {v['skipped']})  init p50={v['init_ms'].get('p50')} "
              f"p95={v['init_ms'].get('p95')}  e2e cold p50={v['e2e_cold_ms'].get('p50')}  e2e warm p50={v['e2e_warm_ms'].get('p50')}")
    print(f"-> {rdir}")


if __name__ == "__main__":
    main()
