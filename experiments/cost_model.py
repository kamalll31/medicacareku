"""Model biaya (bagian 18.7) dan proyeksi RQ4. Hanya pustaka standar.

  python experiments/cost_model.py run --run-dir experiments/results/<run-id> [--add-init] [--ws-minutes X]
  python experiments/cost_model.py project --cost-per-1000 0.0123 --requests-per-ticket 12 --ws-clients 20 \
        --tickets-per-day 100 1000 10000

`run` menghitung biaya satu run dari metrics.json (collect_metrics.py) dan k6-summary.json (bila ada) memakai
experiments/prices.json. `project` memproyeksikan biaya bulanan per skala klinik dan titik impas terhadap server
selalu aktif (always_on_reference) -- itu MODEL ANALITIK, bukan deployment.
Asumsi yang wajib ditulis di laporan: jumlah request per tiket, klien terhubung saat event, menit koneksi per tiket.
"""
import argparse
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def need(prices, *path):
    v = prices
    for p in path:
        v = v.get(p) if isinstance(v, dict) else None
    if v is None:
        raise SystemExit("Tarif belum diisi di prices.json: " + ".".join(path))
    return float(v)


def compute_run_cost(metrics, prices, k6=None, ws_minutes=0.0, add_init=False):
    t, rep = metrics["totals"], metrics["lambda_reports"]
    per_fn = {}
    for lid, r in rep.items():
        if not r.get("invocations"):
            continue
        ms = (r.get("billedMsSum") or 0) + ((r.get("initMsSum") or 0) if add_init else 0)
        arch = (r.get("architectures") or ["x86_64"])[0]
        g = ms / 1000 * (r["memory_mb"] / 1024)
        per_fn[lid] = {"gb_seconds": round(g, 4), "arch": arch, "usd": g * need(prices, "lambda", "per_gb_second", arch)}
    lam_req = t["lambda_invocations"] / 1e6 * need(prices, "lambda", "per_million_requests")
    lam_dur = sum(x["usd"] for x in per_fn.values())
    parts = {
        "lambda_requests": lam_req, "lambda_duration": lam_dur,
        "apigw_http": t["http_api_requests"] / 1e6 * need(prices, "apigw_http", "per_million_requests"),
        "apigw_ws_messages": t["ws_messages"] / 1e6 * need(prices, "apigw_websocket", "per_million_messages") if t["ws_messages"] else 0.0,
        "apigw_ws_connection": ws_minutes / 1e6 * need(prices, "apigw_websocket", "per_million_connection_minutes") if ws_minutes else 0.0,
        "dynamodb_read": t["ddb_rru"] / 1e6 * need(prices, "dynamodb_on_demand", "per_million_rru"),
        "dynamodb_write": t["ddb_wru"] / 1e6 * need(prices, "dynamodb_on_demand", "per_million_wru"),
        "cloudwatch_logs": t["log_ingest_bytes"] / 1024 ** 3 * need(prices, "cloudwatch_logs", "per_gb_ingested"),
    }
    total = sum(parts.values())
    out = {"components_usd": {k: round(v, 8) for k, v in parts.items()}, "total_usd": round(total, 8),
           "lambda_gb_seconds": round(sum(x["gb_seconds"] for x in per_fn.values()), 4), "per_function": per_fn,
           "assumptions": {"add_init_ms_to_billed": add_init, "ws_connection_minutes": ws_minutes,
                           "pricing": "harga daftar; tanpa free tier/kredit", "prices_captured_at": prices.get("captured_at")}}
    if k6:
        reqs = k6["metrics"]["http_reqs"]["values"]["count"]
        failed = k6["metrics"].get("http_req_failed", {}).get("values", {}).get("passes", 0)   # k6: passes = jumlah yang gagal
        ok = reqs - failed
        out["k6"] = {"requests": reqs, "failed": failed, "successful": ok}
        if ok > 0:
            out["usd_per_1000_successful_requests"] = round(total / (ok / 1000), 8)
    return out


GROUPS = {"lambda_duration": ("lambda_duration",), "lambda_requests": ("lambda_requests",),
          "apigw": ("apigw_http", "apigw_ws_messages", "apigw_ws_connection"), "dynamodb": ("dynamodb_read", "dynamodb_write"),
          "logs": ("cloudwatch_logs",)}


def cost_for_dir(d, prices, add_init=False, ws_minutes=None):
    d = Path(d)
    metrics = json.loads((d / "metrics.json").read_text())
    k6 = json.loads((d / "k6-summary.json").read_text()) if (d / "k6-summary.json").exists() else None
    if ws_minutes is None:
        ws_minutes = json.loads((d / "e3.json").read_text())["counts"]["connection_minutes"] if (d / "e3.json").exists() else 0.0
    res = compute_run_cost(metrics, prices, k6, ws_minutes, add_init)
    tot = res["total_usd"] or 1e-12
    res["share_pct"] = {g: round(100 * sum(res["components_usd"][c] for c in cs) / tot, 1) for g, cs in GROUPS.items()}
    (d / "cost.json").write_text(json.dumps(res, indent=2))
    return res


def run_all(results, exp, prices, add_init=False):
    rows = []
    for d in sorted(Path(results).glob(f"{exp}-*")):
        if not (d / "metrics.json").exists():
            continue
        res = cost_for_dir(d, prices, add_init)
        run = json.loads((d / "run.json").read_text()) if (d / "run.json").exists() else {}
        okn = (res.get("k6") or {}).get("successful")
        m_ = json.loads((d / "metrics.json").read_text())["totals"]
        k6reqs = (res.get("k6") or {}).get("requests")
        suspect = bool(k6reqs and m_.get("http_api_requests", 0) < 0.9 * k6reqs)
        pf = res.get("per_function", {})
        rows.append({"suspect": "!" if suspect else "",
                     "lam_ex_admin": round(sum(v["usd"] for k_, v in pf.items() if k_ not in ("AdminQueuesFn", "AdminMasterFn")) / (okn / 1000), 8) if okn else None,"run": f"{run.get('memory')}/{run.get('arch')}/r{run.get('rep')}" if run.get("memory") else d.name,
                     "total_usd": res["total_usd"], "usd_per_1000": res.get("usd_per_1000_successful_requests"),
                     **{f"{k}_pct": v for k, v in res["share_pct"].items()}})
    return rows


def project(prices, cost_per_1000, requests_per_ticket, ws_clients, events_per_ticket, connected_minutes,
            tickets_per_day, days=30):
    http_ticket = requests_per_ticket * cost_per_1000 / 1000
    ws_msgs = events_per_ticket * (ws_clients + 1)   # tiap perubahan: progress ke N klien + queue.updated ke pemilik
    ws_ticket = (ws_msgs / 1e6 * need(prices, "apigw_websocket", "per_million_messages")
                 + connected_minutes / 1e6 * need(prices, "apigw_websocket", "per_million_connection_minutes"))
    per_ticket = http_ticket + ws_ticket
    always_on = need(prices, "always_on_reference", "monthly_usd")
    rows = [{"tickets_per_day": n, "monthly_usd": round(n * days * per_ticket, 4),
             "cheaper_than_always_on": n * days * per_ticket < always_on} for n in tickets_per_day]
    return {"per_ticket_usd": round(per_ticket, 8), "http_per_ticket_usd": round(http_ticket, 8), "ws_per_ticket_usd": round(ws_ticket, 8),
            "ws_messages_per_ticket": ws_msgs, "always_on_monthly_usd": always_on,
            "break_even_tickets_per_day": round(always_on / (days * per_ticket), 1) if per_ticket > 0 else None, "rows": rows,
            "note": "Model analitik. Tidak memasukkan biaya tetap serverless (mis. log, Cognito) maupun biaya operasional server selalu aktif."}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--run-dir", required=True)
    r.add_argument("--prices", default=str(HERE / "prices.json"))
    r.add_argument("--add-init", action="store_true", help="tambahkan Init Duration ke billed ms (cek dulu apakah sudah termasuk)")
    r.add_argument("--ws-minutes", type=float, help="menit koneksi WebSocket (default: dari e3.json di run-dir)")
    ra = sub.add_parser("run-all", help="hitung biaya semua run <exp>-* yang punya metrics.json")
    ra.add_argument("--exp", required=True)
    ra.add_argument("--results", default=str(HERE / "results"))
    ra.add_argument("--prices", default=str(HERE / "prices.json"))
    ra.add_argument("--add-init", action="store_true")
    p = sub.add_parser("project")
    p.add_argument("--prices", default=str(HERE / "prices.json"))
    p.add_argument("--cost-per-1000", type=float, required=True, help="USD per 1.000 request sukses (hasil `run`)")
    p.add_argument("--requests-per-ticket", type=float, required=True)
    p.add_argument("--ws-clients", type=int, default=20)
    p.add_argument("--events-per-ticket", type=int, default=4)
    p.add_argument("--connected-minutes", type=float, default=30)
    p.add_argument("--tickets-per-day", type=int, nargs="+", default=[100, 1000, 10000])
    p.add_argument("--days", type=int, default=30)
    a = ap.parse_args()
    prices = json.loads(Path(a.prices).read_text())
    if a.cmd == "run-all":
        rows = run_all(a.results, a.exp, prices, a.add_init)
        if not rows:
            sys.exit(f"tidak ada run {a.exp}-* dengan metrics.json di {a.results}")
        cols = ["suspect", "run", "total_usd", "usd_per_1000", "lam_ex_admin", "lambda_duration_pct", "lambda_requests_pct", "apigw_pct", "dynamodb_pct", "logs_pct"]
        print("".join(f"{c_:>21}" for c_ in cols))
        for r in rows:
            print("".join(f"{'-' if r.get(c_) is None else r[c_]!s:>21}" for c_ in cols))
        print("\n'!' = metrik CloudWatch tidak lengkap (API Gateway Count << k6): baris itu TIDAK valid; jalankan collect_metrics.py --refresh.")
        print("lam_ex_admin = durasi Lambda per 1.000 request tanpa verifikasi/setup (tidak terpengaruh data yang menumpuk).")
        print("USD per 1.000 request sukses; *_pct = porsi biaya. Hanya `lambda_duration` yang bergantung pada memory/arsitektur --")
        print("selisih biaya total antar-konfigurasi dibatasi oleh porsi itu. Harga daftar tanpa free tier; validasi dengan tagihan (+/-1 hari).")
        print("cost.json ditulis di tiap folder run; jalankan `compare.py` lagi untuk kolom usd_per_1000.")
    elif a.cmd == "run":
        d = Path(a.run_dir)
        res = cost_for_dir(d, prices, a.add_init, a.ws_minutes)
        print(json.dumps(res, indent=2))
    else:
        res = project(prices, a.cost_per_1000, a.requests_per_ticket, a.ws_clients, a.events_per_ticket,
                      a.connected_minutes, a.tickets_per_day, a.days)
        print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
