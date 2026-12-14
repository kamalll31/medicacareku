"""Pembungkus run k6: satu perintah = satu run yang terdokumentasi (bagian 18.8).

Langkah: token admin -> jadwal baru (counter bersih) -> k6 -> verifikasi integritas -> run.json.
Jendela waktu run (started_at/ended_at) dipakai collect_metrics.py untuk mengambil metrik CloudWatch.

  python experiments/run_k6.py --exp E1 --script full-journey --vus 25 --rep 1 \
      --api <ApiUrl> --admin-token <token> --memory 512 --arch x86_64 --lambda-quota 10 \
      --stack medicacareku-dev --collect
  python experiments/run_k6.py ... --dry-run          # hanya cetak perintah
"""
import argparse
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402
from lambda_config import fetch_lambda_configs, mismatches  # noqa: E402
from verify_integrity import verify  # noqa: E402

SCRIPTS = ("full-journey", "queue-registration", "queue-read", "smoke")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--exp", required=True, help="E1 | E2 | adhoc")
    ap.add_argument("--script", default="full-journey", choices=SCRIPTS)
    ap.add_argument("--api", required=True)
    ap.add_argument("--admin-token")
    ap.add_argument("--region", default="ap-southeast-2")
    ap.add_argument("--mode", default="vus", choices=["vus", "arrival"])
    ap.add_argument("--vus", type=int, default=10)
    ap.add_argument("--rate-steps", default="5,10,20,40", help="mode arrival: req/detik per tahap")
    ap.add_argument("--step-duration", default="60s")
    ap.add_argument("--pre-vus", default="50")
    ap.add_argument("--max-vus", default="300")
    ap.add_argument("--ramp", default="30s")
    ap.add_argument("--steady", default="5m")
    ap.add_argument("--think-min", default="1")
    ap.add_argument("--think-max", default="3")
    ap.add_argument("--mix", default="catalog:50,progress:20,book:20,view:5,admin:5")
    ap.add_argument("--quota", type=int, default=100000, help="kuota jadwal uji (besar agar tidak 409)")
    ap.add_argument("--service-date", default="auto",
                    help="tanggal jadwal uji; 'auto' = tanggal unik per run (mencegah data menumpuk antar-run), atau YYYY-MM-DD")
    ap.add_argument("--memory", help="LambdaMemory yang sedang ter-deploy (dicatat)")
    ap.add_argument("--arch", help="LambdaArchitecture yang sedang ter-deploy (dicatat)")
    ap.add_argument("--lambda-quota", help="kuota concurrency Lambda terapan (dicatat)")
    ap.add_argument("--rep", type=int, default=1)
    ap.add_argument("--k6", default="k6", help="path biner k6")
    ap.add_argument("--stack", help="nama stack CloudFormation (untuk --collect dan verifikasi konfigurasi)")
    ap.add_argument("--aws", default="aws", help="path AWS CLI (untuk verifikasi konfigurasi Lambda)")
    ap.add_argument("--no-verify-config", action="store_true",
                    help="lewati pemeriksaan bahwa --memory/--arch sama dengan konfigurasi Lambda yang ter-deploy")
    ap.add_argument("--collect", action="store_true", help="ambil metrik CloudWatch setelah run")
    ap.add_argument("--collect-wait", type=int, default=150, help="detik menunggu metrik/log tersedia")
    ap.add_argument("--refresh-wait", type=int, default=240,
                    help="bila metrik tampak tidak lengkap setelah --collect: tunggu sekian detik lalu ambil ulang (--refresh) sekali")
    ap.add_argument("--skip-integrity", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    load = f"{a.vus}vu" if a.mode == "vus" else "rate" + a.rate_steps.replace(",", "-")
    run_id = (f"{a.exp}-{a.script}-{load}-m{a.memory or 'x'}-{a.arch or 'x'}-r{a.rep}-"
              f"{datetime.now(timezone.utc).strftime('%m%d%H%M%S')}")
    rdir = c.results_dir(run_id) if not a.dry_run else c.RESULTS / run_id
    token = "<token>" if a.dry_run else c.admin_token(a)
    lambda_cfg = None
    if not a.dry_run:
        # (1) token harus cukup lama untuk seluruh run (token Cognito berlaku 60 menit)
        left = c.token_minutes_left(token)
        secs = (a.rate_steps.count(",") + 1) * (5 + c.parse_duration(a.step_duration)) if a.mode == "arrival" \
            else 2 * c.parse_duration(a.ramp) + c.parse_duration(a.steady)
        need = (secs + 120) / 60
        if left is not None and left < need + 3:
            sys.exit(f"Token admin hanya berlaku ~{left:.0f} menit lagi; run butuh ~{need:.0f} menit + margin 3 menit. Ambil token baru, atau set "
                     "CLIENT_ID/ADMIN_USER/ADMIN_PASSWORD agar setiap run mengambil token segar otomatis.")
        # (2) label --memory/--arch harus sama dengan yang sungguh ter-deploy
        if a.stack and (a.memory or a.arch) and not a.no_verify_config:
            try:
                lambda_cfg = fetch_lambda_configs(a.aws, a.region, a.stack)
            except (RuntimeError, OSError) as e:
                print(f"PERINGATAN: konfigurasi Lambda tidak dapat diverifikasi ({e}). Pastikan label benar secara manual.")
            else:
                bad = mismatches(lambda_cfg, a.memory, a.arch)
                if bad:
                    sys.exit("Konfigurasi ter-deploy TIDAK cocok dengan label run:\n  " + "\n  ".join(bad)
                             + "\nSelesaikan `sam deploy` dulu (atau perbaiki --memory/--arch), lalu ulangi.")
                print(f"Konfigurasi terverifikasi: {len(lambda_cfg)} fungsi, memory={a.memory or '-'} arch={a.arch or '-'}")
    sched = {"scheduleId": "<dibuat saat run>", "doctorId": "", "serviceDate": ""}
    if not a.dry_run:
        date = c.unique_service_date(run_id) if a.service_date == "auto" else a.service_date
        sched = c.create_schedule(a.api, token, quota=a.quota, date=date)

    env = {
        "API_URL": a.api, "ADMIN_TOKEN": token, "SCHEDULE_ID": sched["scheduleId"], "DOCTOR_ID": sched["doctorId"],
        "SERVICE_DATE": sched["serviceDate"], "RUN_ID": run_id, "EXPERIMENT": a.exp, "MODE": a.mode, "VUS": a.vus,
        "RATE_STEPS": a.rate_steps, "STEP_DURATION": a.step_duration, "PRE_VUS": a.pre_vus, "MAX_VUS": a.max_vus,
        "RAMP": a.ramp, "STEADY": a.steady, "THINK_MIN": a.think_min, "THINK_MAX": a.think_max, "MIX": a.mix,
        "LAMBDA_MEMORY": a.memory or "", "LAMBDA_ARCH": a.arch or "", "LAMBDA_QUOTA": a.lambda_quota or "",
        "SUMMARY_PATH": str(rdir / "k6-summary.json"),
    }
    script = c.ROOT / "performance-tests" / "k6" / f"{a.script}.js"
    cmd = [a.k6, "run"] + [x for k, v in env.items() if v != "" for x in ("-e", f"{k}={v}")] + [str(script)]
    shown = [("ADMIN_TOKEN=***" if x.startswith("ADMIN_TOKEN=") else x) for x in cmd]
    print("Perintah:", " ".join(shown))
    if a.dry_run:
        return

    try:
        k6v = subprocess.run([a.k6, "version"], capture_output=True, text=True).stdout.strip()
    except FileNotFoundError:
        sys.exit(f"k6 tidak ditemukan ({a.k6}). Pasang k6 atau beri --k6 <path>.")
    t_start = time.time()
    with open(rdir / "k6.log", "w", encoding="utf-8") as log:
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        for line in proc.stdout:
            sys.stdout.write(line)
            log.write(line)
        code = proc.wait()
    t_end = time.time()

    integrity = {}
    if not a.skip_integrity and a.script != "smoke":
        integrity = verify(a.api, token, sched["scheduleId"], sched["doctorId"], sched["serviceDate"], a.quota)
        (rdir / "integrity.json").write_text(json.dumps(integrity, indent=2))
        print("\nIntegritas:", json.dumps(integrity))
    try:
        commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], capture_output=True, text=True, cwd=c.ROOT).stdout.strip()
    except OSError:
        commit = ""
    run = {
        "run_id": run_id, "experiment": a.exp, "script": a.script, "mode": a.mode, "vus": a.vus, "rate_steps": a.rate_steps,
        "memory": a.memory, "arch": a.arch, "lambda_quota": a.lambda_quota, "rep": a.rep, "quota": a.quota,
        "mix": a.mix, "think": [a.think_min, a.think_max], "ramp": a.ramp, "steady": a.steady, "api": a.api,
        "schedule": sched, "region": a.region, "stack": a.stack, "lambda_config": lambda_cfg, "k6_version": k6v, "k6_exit_code": code,
        "git_commit": commit or None, "started_at": c.iso(t_start), "ended_at": c.iso(t_end),
        "started_epoch": int(t_start), "ended_epoch": int(t_end), "duration_s": round(t_end - t_start, 1),
        "integrity_ok": integrity.get("ok") if integrity else None,
    }
    (rdir / "run.json").write_text(json.dumps(run, indent=2))
    print(f"\nrun.json -> {rdir / 'run.json'}  (exit k6 = {code})")
    if a.collect:
        if not a.stack:
            sys.exit("--collect butuh --stack")
        print(f"Menunggu {a.collect_wait} s agar metrik CloudWatch dan log tersedia ...")
        time.sleep(a.collect_wait)
        collect = [sys.executable, str(Path(__file__).with_name("collect_metrics.py")), "--run-dir", str(rdir),
                   "--region", a.region, "--aws", a.aws]
        subprocess.run(collect + ["--stack", a.stack], check=False)
        if c.metrics_incomplete(rdir):   # biasanya run pertama pada stack baru: indeks metrik CloudWatch belum terbentuk
            print(f"\nPERINGATAN: metrik API Gateway < 90% dari request k6 (belum terindeks?). Menunggu {a.refresh_wait} s lalu --refresh ...")
            time.sleep(a.refresh_wait)
            subprocess.run(collect + ["--refresh"], check=False)
            if c.metrics_incomplete(rdir):
                print("PERINGATAN: metrik TETAP tidak lengkap; run ini tidak valid untuk analisis biaya. Coba collect_metrics.py --refresh lagi nanti.")
    else:
        print(f"Metrik CloudWatch: python experiments/collect_metrics.py --run-dir {rdir} --stack <stack> --region {a.region}")
    sys.exit(0 if code in (0, 99) else code)


if __name__ == "__main__":
    main()
