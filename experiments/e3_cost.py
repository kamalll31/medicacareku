#!/usr/bin/env python3
"""Hitung biaya E3 (WebSocket vs Polling) per pasien-jam dari e3.json + prices.json."""
import argparse
import csv
import json
import math
import statistics
from collections import defaultdict
from pathlib import Path

WS_UNIT_BYTES = 32 * 1024  # Aturan billing AWS API Gateway WebSocket (kelipatan 32 KB)


def dig(obj, candidates):
    """Cari nilai pertama yang cocok dari daftar nama field (top-level atau nested 1 level)."""
    for key in candidates:
        if key in obj and obj[key] is not None:
            return obj[key]
    for sub in obj.values():
        if isinstance(sub, dict):
            for key in candidates:
                if key in sub and sub[key] is not None:
                    return sub[key]
    return None


def inspect_sample(files):
    sample = json.loads(files[0].read_text(encoding="utf-8"))
    print(f"Total file e3.json ditemukan: {len(files)}")
    print(f"Contoh: {files[0]}")
    print("Top-level keys:", list(sample.keys()))
    for k, v in sample.items():
        if isinstance(v, dict):
            print(f"  {k} (dict keys): {list(v.keys())[:25]}")
        elif isinstance(v, list):
            preview = f"len={len(v)}, elem_type={type(v[0]).__name__}" if v else "len=0"
            if v and isinstance(v[0], dict):
                preview += f", elem_keys={list(v[0].keys())[:15]}"
            print(f"  {k} (list): {preview}")
        else:
            print(f"  {k}: {v!r}")


def _extract_duration_s(data):
    """Ambil duration_s dari field eksplisit atau window.end_epoch - start_epoch."""
    duration_s = dig(data, ["duration_s", "duration_sec", "duration_seconds", "elapsed_s"])
    if duration_s:
        return float(duration_s)

    window = data.get("window") or {}
    start = window.get("start_epoch")
    end = window.get("end_epoch")
    if start is not None and end is not None:
        return float(end - start)

    return 0.0


def extract_run(path: Path, prices: dict, e1_usd_per_1k: float) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))

    mode = str(dig(data, ["mode", "transport", "protocol"]) or "").lower()
    clients = int(dig(data, ["clients", "num_clients", "n_clients", "vu"]) or 0)
    duration_s = _extract_duration_s(data)

    if not mode or not clients or not duration_s:
        raise ValueError(
            f"{path.name}: field wajib kurang (mode={mode!r}, clients={clients}, duration_s={duration_s}). "
            "Jalankan dengan --inspect untuk memetakan nama key sebenarnya."
        )

    patient_hours = clients * (duration_s / 3600.0)
    counts = data.get("counts") or {}

    # HTTP requests: poll modes -> counts.http_requests; ws mode -> 0 (tidak ada HTTP polling)
    http_req = float(counts.get("http_requests") or 0)

    # WS messages: counts.messages_received (ws mode)
    ws_msg_raw = float(counts.get("messages_received") or 0)

    ws_sizes = dig(data, ["ws_message_sizes", "message_bytes_list"])
    if isinstance(ws_sizes, list) and ws_sizes:
        ws_msg_raw = float(len(ws_sizes))
        ws_msg_billable = float(sum(math.ceil(max(b, 1) / WS_UNIT_BYTES) for b in ws_sizes))
        size_source = "exact_bytes"
    else:
        total_bytes = dig(data, ["ws_total_bytes", "bytes_received"])
        if total_bytes and ws_msg_raw > 0:
            avg_units = max(1, math.ceil((float(total_bytes) / ws_msg_raw) / WS_UNIT_BYTES))
            ws_msg_billable = ws_msg_raw * avg_units
            size_source = "avg_bytes"
        else:
            ws_msg_billable = ws_msg_raw  # asumsi <= 32 KB per pesan
            size_source = "assume_<=32KB"

    # WS connection minutes: counts.connection_minutes; fallback clients × duration_s / 60
    ws_conn_min = counts.get("connection_minutes")
    if ws_conn_min is None:
        ws_conn_min = dig(data, ["ws_connection_minutes"])
    if ws_conn_min is None:
        ws_conn_min = (clients * (duration_s / 60.0)) if mode == "ws" else 0.0
    ws_conn_min = float(ws_conn_min or 0)

    # Ambil field error/throttle untuk investigasi (non_200, throttled) — opsional, kalau ada
    non_200 = int(counts.get("non_200") or 0)
    throttled = int(counts.get("throttled") or 0)
    admin_failures = int(counts.get("admin_failures") or 0)

    p_http = prices["apigw_http"]["per_million_requests"] / 1e6
    p_msg = prices["apigw_websocket"]["per_million_messages"] / 1e6
    p_min = prices["apigw_websocket"]["per_million_connection_minutes"] / 1e6

    if mode == "ws":
        apigw_usd = ws_msg_billable * p_msg + ws_conn_min * p_min
        # full_est: APIGW WS + (optional) HTTP req jika ada (biasanya 0 untuk ws)
        full_est_usd = apigw_usd + http_req * (e1_usd_per_1k / 1000.0)
    else:
        apigw_usd = http_req * p_http
        full_est_usd = http_req * (e1_usd_per_1k / 1000.0)

    return {
        "run_id": path.parent.name if path.name == "e3.json" else path.stem,
        "mode": mode,
        "clients": clients,
        "duration_s": round(duration_s, 2),
        "patient_hours": round(patient_hours, 6),
        "http_req": round(http_req, 1),
        "ws_msg_raw": round(ws_msg_raw, 1),
        "ws_msg_billable_32kb": round(ws_msg_billable, 1),
        "ws_conn_min": round(ws_conn_min, 3),
        "apigw_usd": round(apigw_usd, 8),
        "apigw_usd_per_ph": round(apigw_usd / patient_hours, 8),
        "full_est_usd_per_ph": round(full_est_usd / patient_hours, 8),
        "non_200": non_200,
        "throttled": throttled,
        "admin_failures": admin_failures,
        "data_source": size_source if mode == "ws" else "http_count",
    }


def _safe_median(values):
    """Median hanya dari nilai > 0 (hindari median 0 jika ada run tanpa data)."""
    vals = [v for v in values if v is not None]
    return statistics.median(vals) if vals else 0.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results-dir", required=True, help="Folder induk berisi 21 file e3.json")
    ap.add_argument("--prices", required=True, help="Path ke prices.json")
    ap.add_argument("--out-dir", default=".", help="Folder output CSV & JSON")
    ap.add_argument("--e1-usd-per-1000", type=float, default=0.0033, help="Median E1 USD/1000 req")
    ap.add_argument("--inspect", action="store_true", help="Tampilkan struktur field e3.json saja")
    args = ap.parse_args()

    files = sorted(Path(args.results_dir).rglob("e3.json"))
    if not files:
        raise SystemExit(f"Tidak ada e3.json di {args.results_dir}")

    if args.inspect:
        inspect_sample(files)
        return

    prices = json.loads(Path(args.prices).read_text(encoding="utf-8"))
    runs = [extract_run(p, prices, args.e1_usd_per_1000) for p in files]

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)

    runs_csv = out / "runs-E3-cost.csv"
    with runs_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(runs[0].keys()))
        w.writeheader()
        w.writerows(runs)

    groups = defaultdict(list)
    for r in runs:
        groups[(r["mode"], r["clients"])].append(r)

    summary_rows = []
    for (mode, clients), items in sorted(groups.items()):
        apigw_vals = [x["apigw_usd_per_ph"] for x in items]
        full_vals = [x["full_est_usd_per_ph"] for x in items]
        summary_rows.append({
            "mode": mode,
            "clients": clients,
            "reps": len(items),
            "is_pilot": clients == 5 or len(items) == 1,
            "http_req_per_ph": round(
                statistics.median([x["http_req"] / x["patient_hours"] for x in items]), 2
            ),
            "ws_msg_per_ph": round(
                statistics.median([x["ws_msg_billable_32kb"] / x["patient_hours"] for x in items]), 2
            ),
            "ws_conn_min_per_ph": round(
                statistics.median([x["ws_conn_min"] / x["patient_hours"] for x in items]), 2
            ),
            "apigw_usd_per_ph_med": round(statistics.median(apigw_vals), 8),
            "apigw_usd_per_ph_min": round(min(apigw_vals), 8),
            "apigw_usd_per_ph_max": round(max(apigw_vals), 8),
            "full_est_usd_per_ph_med": round(statistics.median(full_vals), 8),
            "full_est_usd_per_ph_min": round(min(full_vals), 8),
            "full_est_usd_per_ph_max": round(max(full_vals), 8),
            "total_non_200": sum(x["non_200"] for x in items),
            "total_throttled": sum(x["throttled"] for x in items),
            "total_admin_failures": sum(x["admin_failures"] for x in items),
        })

    sum_csv = out / "summary-E3-cost.csv"
    with sum_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(summary_rows[0].keys()))
        w.writeheader()
        w.writerows(summary_rows)

    # Metrik turunan untuk laporan: rasio APIGW WS vs Poll5 (1 endpoint)
    ws_row = next((r for r in summary_rows if r["mode"] == "ws" and r["clients"] == 50), None)
    poll5_row = next((r for r in summary_rows if r["mode"] == "poll5" and r["clients"] == 50), None)
    poll10_row = next((r for r in summary_rows if r["mode"] == "poll10" and r["clients"] == 50), None)

    ratios = {}
    if ws_row and poll5_row and ws_row["apigw_usd_per_ph_med"] > 0:
        ratios["poll5_vs_ws_50c_apigw"] = round(
            poll5_row["apigw_usd_per_ph_med"] / ws_row["apigw_usd_per_ph_med"], 2
        )
    if ws_row and poll10_row and ws_row["apigw_usd_per_ph_med"] > 0:
        ratios["poll10_vs_ws_50c_apigw"] = round(
            poll10_row["apigw_usd_per_ph_med"] / ws_row["apigw_usd_per_ph_med"], 2
        )

    # Titik impas pesan WS per pasien-jam terhadap Poll5 (1 endpoint = 720 req/jam)
    p_http = prices["apigw_http"]["per_million_requests"] / 1e6
    p_msg = prices["apigw_websocket"]["per_million_messages"] / 1e6
    p_min = prices["apigw_websocket"]["per_million_connection_minutes"] / 1e6
    poll5_1endpoint_req_per_hour = 60 / 5 * 60  # 720 req/jam (1 endpoint, poll tiap 5s)
    ws_conn_min_per_hour = 60.0
    breakeven_msg_per_ph_apigw = (
        poll5_1endpoint_req_per_hour * p_http - ws_conn_min_per_hour * p_min
    ) / p_msg

    e1_per_req = args.e1_usd_per_1000 / 1000.0
    breakeven_msg_per_ph_full = (
        poll5_1endpoint_req_per_hour * e1_per_req - ws_conn_min_per_hour * p_min
    ) / p_msg

    (out / "e3-cost-summary.json").write_text(
        json.dumps({
            "region": prices.get("region"),
            "prices_captured_at": prices.get("captured_at"),
            "e1_usd_per_1000": args.e1_usd_per_1000,
            "note": (
                "full_est_usd_per_ph pada polling memakai E1 $0.0033/1k (mencakup Lambda + "
                "DynamoDB + Logs + API GW); pada WS memakai tarif API GW WS saja "
                "(belum memuat Lambda BroadcasterFn/DynamoDB/Logs kecuali ditambah dari CloudWatch)."
            ),
            "breakeven_ws_msg_per_patient_hour_vs_poll5_1endpoint": {
                "apigw_only": round(breakeven_msg_per_ph_apigw, 1),
                "full_stack_est": round(breakeven_msg_per_ph_full, 1),
                "assumption": "1 endpoint polling, 720 req/jam (poll tiap 5 detik)",
            },
            "ratios_50clients_apigw": ratios,
            "rows": summary_rows,
        }, indent=2),
        encoding="utf-8",
    )

    print(f"Selesai: {runs_csv}, {sum_csv}, dan e3-cost-summary.json ({len(runs)} run)")

    # Print ringkasan ke console untuk verifikasi cepat
    print("\n=== Ringkasan ===")
    for r in summary_rows:
        print(
            f"{r['mode']:8s} {r['clients']:>3d}  "
            f"apigw_ph_med={r['apigw_usd_per_ph_med']:.8f}  "
            f"full_ph_med={r['full_est_usd_per_ph_med']:.8f}  "
            f"non_200={r['total_non_200']}  throttled={r['total_throttled']}"
        )


if __name__ == "__main__":
    main()