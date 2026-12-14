"""Pemeriksa konsistensi dan ringkasan lintas-run (E1/E2). Hanya pustaka standar.

  python experiments/compare.py E2 --plan experiments/results/plan-E2.json
  python experiments/compare.py E1

1) PEMERIKSAAN: variabel yang harus dikontrol (VU, ramp, steady, bauran, kuota, ...) identik di semua run; durasi run
   sebanding; integritas ok; label konfigurasi terverifikasi; tak ada throttle/error tersembunyi; metrics.json ada.
2) KEMAJUAN: ulangan per konfigurasi vs rencana (blok belum lengkap = jangan pindah blok) dan keberadaan E5.
3) RINGKASAN per konfigurasi (median antar-ulangan). Hasil juga ditulis ke results/summary-<exp>.csv.
Jalankan setelah SETIAP blok, sebelum men-deploy konfigurasi berikutnya.
"""
import argparse
import csv
import json
import re
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402

CONTROLLED = {
    "E1": ["script", "mode", "ramp", "steady", "think", "mix", "quota", "region", "memory", "arch", "lambda_quota"],
    "E2": ["script", "mode", "vus", "ramp", "steady", "think", "mix", "quota", "region", "lambda_quota"],
}
SERVER_FNS = {"QueuesFn": "Q", "PublicCatalogFn": "PC", "AdminQueuesFn": "AQ"}


def load_runs(root, exp):
    runs = []
    for d in sorted(Path(root).glob(f"{exp}-*")):
        rj = d / "run.json"
        if not rj.exists():
            continue
        run = json.loads(rj.read_text())
        for k_ in ("memory", "vus", "rep"):   # --memory dst. tersimpan sebagai string; plan.py menulis angka
            if isinstance(run.get(k_), str) and run[k_].isdigit():
                run[k_] = int(run[k_])
        run["_dir"] = d
        for name in ("k6-summary", "integrity", "metrics", "cost"):
            f = d / f"{name}.json"
            run["_" + name.replace("-", "_")] = json.loads(f.read_text()) if f.exists() else None
        log = d / "k6.log"
        m_ = re.search(r"LAST_ISSUED=(\d+)", log.read_text(encoding="utf-8", errors="replace")) if log.exists() else None
        run["_last_issued"] = int(m_.group(1)) if m_ else None
        if run.get("script") == "smoke":
            continue
        runs.append(run)
    return runs


def sig(x, n=6):
    """Bulatkan ke n angka signifikan (round(x, 3) membuat biaya ~0.0002 tampil 0.0)."""
    return None if x is None else float(f"{x:.{n}g}")


def spearman(a, b):
    def rank(v):
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        for pos, i in enumerate(order):
            r[i] = float(pos)
        return r
    ra, rb = rank(a), rank(b)
    n = len(a)
    ma, mb = sum(ra) / n, sum(rb) / n
    den = (sum((x - ma) ** 2 for x in ra) * sum((y - mb) ** 2 for y in rb)) ** 0.5
    return sum((x - ma) * (y - mb) for x, y in zip(ra, rb)) / den if den else 0.0


def cfg(run):
    return (run.get("memory"), run.get("arch"))


def check_runs(runs, exp, plan=None, root=None):
    """-> daftar (tingkat, pesan); tingkat: 'GAGAL' | 'PERINGATAN' | 'info'."""
    out = []
    if not runs:
        return [("GAGAL", f"tidak ada run {exp} dengan run.json")]
    for field in CONTROLLED.get(exp, []):
        vals = {}
        for r in runs:
            vals.setdefault(json.dumps(r.get(field), sort_keys=True), []).append(r["run_id"])
        if len(vals) > 1:
            detail = "; ".join(f"{k} -> {len(v)} run" for k, v in vals.items())
            out.append(("GAGAL", f"variabel terkontrol '{field}' TIDAK identik: {detail}"))
    durs = [r["duration_s"] for r in runs if r.get("duration_s")]
    if len(durs) > 1:
        med = statistics.median(durs)
        for r in runs:
            if r.get("duration_s") and abs(r["duration_s"] - med) / med > 0.15:
                out.append(("PERINGATAN", f"durasi {r['run_id']} = {r['duration_s']} s menyimpang >15% dari median {med:.0f} s"))
    for r in runs:
        rid = r["run_id"]
        if r.get("k6_exit_code") not in (0, 99):
            out.append(("GAGAL", f"{rid}: k6 exit code {r.get('k6_exit_code')}"))
        if r.get("integrity_ok") is not True:
            out.append(("GAGAL", f"{rid}: integritas tidak ok ({(r.get('_integrity') or {}).get('error', r.get('integrity_ok'))})"))
            booked = (((r.get("_k6_summary") or {}).get("metrics") or {}).get("tickets_booked") or {}).get("values", {}).get("count")
            li = r.get("_last_issued")
            if booked is not None and li is not None:   # konsistensi jumlah: 201 yang diterima k6 vs counter atomik server
                same = int(booked) == int(li)
                out.append(("info" if same else "GAGAL",
                            f"{rid}: integritas PARSIAL (k6.log): tickets_booked={int(booked)} vs LAST_ISSUED={li} -> "
                            + ("KONSISTEN (tidak ada nomor hilang); nomor ganda tetap tidak terverifikasi" if same else "TIDAK konsisten")))
        if exp == "E2" and not r.get("lambda_config"):
            out.append(("PERINGATAN", f"{rid}: konfigurasi Lambda tidak terverifikasi (label --memory/--arch belum dicocokkan dengan AWS)"))
        m = r.get("_metrics")
        if not m:
            out.append(("PERINGATAN", f"{rid}: metrics.json tidak ada (jalankan collect_metrics.py)"))
            continue
        t = m["totals"]
        k6reqs = ((((r.get("_k6_summary") or {}).get("metrics") or {}).get("http_reqs") or {}).get("values") or {}).get("count")
        if k6reqs and t.get("http_api_requests") is not None and t["http_api_requests"] < 0.9 * k6reqs:
            out.append(("GAGAL", f"{rid}: metrik CloudWatch TIDAK LENGKAP (API Gateway Count={t['http_api_requests']:.0f} vs k6 {k6reqs}); "
                                 "biaya dan RRU tidak valid -> jalankan collect_metrics.py --refresh --run-dir ..."))
        if t.get("lambda_throttles"):
            out.append(("PERINGATAN", f"{rid}: {t['lambda_throttles']:.0f} throttle Lambda (perbandingan antar-konfigurasi tidak sah bila hanya sebagian)"))
        if t.get("lambda_errors"):
            out.append(("PERINGATAN", f"{rid}: {t['lambda_errors']:.0f} error Lambda (lihat error_samples di metrics.json)"))
        for lid, rep in m["lambda_reports"].items():   # label vs kenyataan pada saat pengumpulan metrik
            if r.get("memory") and rep.get("memory_mb") and int(rep["memory_mb"]) != int(r["memory"]):
                out.append(("GAGAL", f"{rid}: {lid} memory {rep['memory_mb']} MB != label {r['memory']} MB"))
    pts = []
    for r in runs:
        m_ = r.get("_metrics")
        k_ = ((((r.get("_k6_summary") or {}).get("metrics") or {}).get("http_reqs") or {}).get("values") or {}).get("count")
        if m_ and k_ and m_["totals"].get("ddb_rru") and m_["totals"].get("http_api_requests", 0) >= 0.9 * k_ and r.get("started_epoch"):
            pts.append((r["started_epoch"], m_["totals"]["ddb_rru"] / k_))
    if len(pts) >= 6:
        pts.sort()
        vals = [v for _, v in pts]
        rho, ratio = spearman(list(range(len(vals))), vals), max(vals) / min(vals)
        if abs(rho) >= 0.8 and ratio >= 1.5:
            out.append(("PERINGATAN", f"RRU DynamoDB per request berkorelasi dengan URUTAN WAKTU (Spearman={rho:.2f}, rasio maks/min {ratio:.1f}x) padahal "
                                      "workload sama: data menumpuk antar-run (daftar jadwal/tiket pada tanggal yang sama). Biaya total dan latency "
                                      "katalog TIDAK dapat dibandingkan antar-konfigurasi; pakai biaya khusus Lambda (kolom lam_ex_admin) dan jalur "
                                      "QueuesFn. Perbaikan: run_k6.py v0.6 memakai tanggal unik per run."))
    ws = sorted((r["_metrics"]["window"]["start_epoch"], r["_metrics"]["window"]["end_epoch"], r["run_id"])
                for r in runs if r.get("_metrics") and r["_metrics"].get("window"))
    for (s1, e1, id1), (s2, e2, id2) in zip(ws, ws[1:]):
        if s2 < e1:
            out.append(("PERINGATAN", f"jendela metrik {id1} dan {id2} TUMPANG TINDIH {e1 - s2:.0f} s: invokasi/biaya dapat tercampur "
                                      "(beri jeda >= collect-wait antar-run, atau ulangi pengumpulan dengan --pad-after lebih kecil)"))
    if plan:
        want = {}
        for p in plan:
            want.setdefault((p["memory"], p["arch"]) if exp == "E2" else (p["vus"],), set()).add(p["rep"])
        have = {}
        for r in runs:
            k = cfg(r) if exp == "E2" else (r.get("vus"),)
            have.setdefault(k, set()).add(r.get("rep"))
        for k, reps in want.items():
            missing = sorted(reps - have.get(k, set()))
            if missing and have.get(k):
                out.append(("PERINGATAN", f"blok {k} BELUM LENGKAP: ulangan yang belum ada {missing}"))
    if exp == "E2" and root:
        for k in sorted({cfg(r) for r in runs}, key=str):
            label = f"m{k[0]}-{k[1]}"
            if not list(Path(root).glob(f"E5-{label}-r*/e5.json")):
                out.append(("PERINGATAN", f"E5 untuk {label} belum ada"))
    if not any(lv in ("GAGAL", "PERINGATAN") for lv, _ in out):
        out.append(("info", "semua pemeriksaan lolos"))
    return out


def run_row(r):
    k = (r.get("_k6_summary") or {}).get("metrics", {})
    v = lambda name, key: (k.get(name, {}).get("values", {}) or {}).get(key)  # noqa: E731
    reqs, failed = v("http_reqs", "count"), v("http_req_failed", "passes")
    row = {"memory": r.get("memory"), "arch": r.get("arch"), "vus": r.get("vus"), "rep": r.get("rep"),
           "tickets": (r.get("_integrity") or {}).get("tickets"), "requests": reqs,
           "fail_pct": round(100 * failed / reqs, 2) if reqs and failed is not None else None,
           "client_p50": v("http_req_duration", "med"), "client_p95": v("http_req_duration", "p(95)"),
           "client_p99": v("http_req_duration", "p(99)"), "book_p95": v("http_req_duration{op:book}", "p(95)"),
           "throttled": v("throttled_responses", "count")}
    m = r.get("_metrics")
    if m:
        t = m["totals"]
        row.update({"errors": t.get("lambda_errors"), "throttles": t.get("lambda_throttles"),
                    "peak_conc": t.get("lambda_peak_concurrency_account")})
        inv = cold = 0
        for lid, rep in m["lambda_reports"].items():
            inv += rep.get("invocations") or 0
            cold += rep.get("coldStarts") or 0
            if lid in SERVER_FNS and rep.get("invocations"):
                row[SERVER_FNS[lid] + "_p50"], row[SERVER_FNS[lid] + "_p95"] = rep.get("p50DurationMs"), rep.get("p95DurationMs")
        row["cold_pct"] = round(100 * cold / inv, 2) if inv else None
    c_ = r.get("_cost") or {}
    row["usd_per_1000"] = c_.get("usd_per_1000_successful_requests")
    ok = (c_.get("k6") or {}).get("successful")
    if ok and c_.get("components_usd"):
        comp = c_["components_usd"]
        row["lambda_usd_per_1000"] = (comp["lambda_requests"] + comp["lambda_duration"]) / (ok / 1000)
        # durasi Lambda tanpa AdminQueuesFn/AdminMasterFn (verifikasi dan setup, bukan beban uji)
        row["lam_ex_admin"] = sum(v["usd"] for k_, v in (c_.get("per_function") or {}).items()
                                  if k_ not in ("AdminQueuesFn", "AdminMasterFn")) / (ok / 1000)
    return row


def summarize(runs, exp):
    groups = {}
    for r in runs:
        key = (r.get("memory"), r.get("arch")) if exp == "E2" else (r.get("vus"),)
        groups.setdefault(key, []).append(run_row(r))
    out = []
    for key, rows in sorted(groups.items(), key=lambda kv: tuple(str(x) if not isinstance(x, int) else f"{x:08d}" for x in kv[0])):
        agg = {"config": "/".join(str(x) for x in key), "reps": len(rows)}
        for col in rows[0]:
            if col in ("memory", "arch", "vus", "rep"):
                continue
            vals = [x[col] for x in rows if x.get(col) is not None]
            agg[col] = sig(statistics.median(vals)) if vals else None
            agg[col + "_min"] = sig(min(vals)) if vals else None
            agg[col + "_max"] = sig(max(vals)) if vals else None
        out.append(agg)
    return out


def per_run_rows(runs):
    return [{"run_id": r["run_id"], "duration_s": r.get("duration_s"), **run_row(r)} for r in runs]


def arch_pairs(runs, cols=("Q_p50", "PC_p50", "client_p95")):
    """x86_64 vs arm64 pada memory yang sama. Kriteria 'terpisah' = rentang min-maks antar-ulangan tidak beririsan.
    Dengan 3 vs 3 ulangan, pemisahan murni kebetulan terjadi ~10% (2/C(6,3)) bila tak ada selisih sebenarnya: sifatnya petunjuk, bukan bukti."""
    by = {}
    for r in runs:
        by.setdefault((r.get("memory"), r.get("arch")), []).append(run_row(r))
    out = []
    for mem in sorted({m for m, _ in by if m is not None}):
        a, b = by.get((mem, "x86_64")), by.get((mem, "arm64"))
        if not a or not b:
            continue
        for col in cols:
            va = [x[col] for x in a if x.get(col) is not None]
            vb = [x[col] for x in b if x.get(col) is not None]
            if not va or not vb:
                continue
            ma, mb = statistics.median(va), statistics.median(vb)
            if max(vb) < min(va):
                verdict = "arm64 lebih rendah, rentang terpisah"
            elif max(va) < min(vb):
                verdict = "x86_64 lebih rendah, rentang terpisah"
            else:
                verdict = "rentang BERIRISAN: tidak terbedakan"
            out.append({"memory": mem, "metric": col, "x86_64": (ma, min(va), max(va)), "arm64": (mb, min(vb), max(vb)),
                        "diff_pct_arm_vs_x86": round(100 * (mb - ma) / ma, 1) if ma else None, "n": (len(va), len(vb)), "verdict": verdict})
    return out


def function_rows(runs, memory=None):
    rows = []
    for r in runs:
        if memory is not None and str(r.get("memory")) != str(memory):
            continue
        for lid, rep in ((r.get("_metrics") or {}).get("lambda_reports") or {}).items():
            if rep.get("invocations"):
                rows.append({"run": f"{r.get('memory')}/{r.get('arch')}/r{r.get('rep')}", "fn": lid, "inv": rep.get("invocations"),
                             "cold": rep.get("coldStarts"), "p95": rep.get("p95DurationMs"), "p99": rep.get("p99DurationMs"),
                             "max": rep.get("maxDurationMs"), "maxMemMB": rep.get("maxMemoryMB"), "timeout_s": rep.get("timeout_s")})
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("exp", choices=["E1", "E2"])
    ap.add_argument("--results", default=str(c.RESULTS))
    ap.add_argument("--plan")
    ap.add_argument("--functions", nargs="?", const="all", help="tampilkan durasi/cold start/memori per fungsi per run (opsional: hanya memory ini, mis. 128)")
    a = ap.parse_args()
    runs = load_runs(a.results, a.exp)
    plan = json.loads(Path(a.plan).read_text()) if a.plan else None
    issues = check_runs(runs, a.exp, plan, a.results)
    print(f"=== PEMERIKSAAN {a.exp}: {len(runs)} run ===")
    for lv, msg in issues:
        print(f"[{lv}] {msg}")
    rows = summarize(runs, a.exp)
    if rows:
        cols = ["config", "reps", "tickets", "requests", "fail_pct", "client_p50", "client_p95", "client_p99", "Q_p50", "Q_p95",
                "PC_p50", "PC_p95", "cold_pct", "errors", "throttles", "peak_conc", "usd_per_1000", "lam_ex_admin"]
        print(f"\n=== RINGKASAN per konfigurasi (median antar-ulangan; ms kecuali dinyatakan lain) ===")
        print("".join(f"{x:>13}" for x in cols))
        for r in rows:
            print("".join(f"{'-' if r.get(x) is None else r.get(x)!s:>13}" for x in cols))
        rng = ["client_p95", "Q_p50", "PC_p50", "cold_pct", "errors"]
        print("\n=== RENTANG min..maks antar-ulangan (selisih di dalam rentang ini = tidak bermakna) ===")
        print(f"{'config':>13}" + "".join(f"{x:>22}" for x in rng))
        for r in rows:
            print(f"{r['config']:>13}" + "".join(
                f"{('-' if r.get(x + '_min') is None else str(r[x + '_min']) + '..' + str(r[x + '_max'])):>22}" for x in rng))
        fields = cols + [c_ + sfx for c_ in cols[2:] for sfx in ("_min", "_max")]
        with open(Path(a.results) / f"summary-{a.exp}.csv", "w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
            w.writeheader()
            w.writerows(rows)
        pr = per_run_rows(runs)
        with open(Path(a.results) / f"runs-{a.exp}.csv", "w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=list(pr[0]), extrasaction="ignore")
            w.writeheader()
            w.writerows(pr)
        print(f"\nCSV: {Path(a.results) / f'summary-{a.exp}.csv'} (per konfigurasi) dan runs-{a.exp}.csv ({len(pr)} baris, per run)")
        if a.exp == "E2":
            pairs = arch_pairs(runs)
            if pairs:
                print("\n=== x86_64 vs arm64 pada memory yang sama (median [min..maks]; lebih rendah = lebih baik) ===")
                for p_ in pairs:
                    f_ = lambda t: f"{t[0]:.1f} [{t[1]:.1f}..{t[2]:.1f}]"  # noqa: E731
                    print(f"  {p_['memory']:>5} MB {p_['metric']:<11} x86 {f_(p_['x86_64']):<28} arm {f_(p_['arm64']):<28} "
                          f"selisih arm {p_['diff_pct_arm_vs_x86']:+.1f}%  -> {p_['verdict']}")
                print("  (3 vs 3 ulangan: pemisahan rentang terjadi ~10% hanya karena kebetulan; perlakukan sebagai petunjuk.)")
        if a.functions:
            fr = function_rows(runs, None if a.functions == "all" else a.functions)
            print("\n=== per fungsi per run (durasi REPORT, ms) ===")
            print(f"{'run':>18}{'fungsi':>18}{'inv':>7}{'cold':>6}{'p95':>8}{'p99':>8}{'max':>8}{'maxMemMB':>10}")
            for x in fr:
                print(f"{x['run']:>18}{x['fn']:>18}{x['inv']:>7.0f}{(x['cold'] or 0):>6.0f}{(x['p95'] or 0):>8.0f}{(x['p99'] or 0):>8.0f}"
                      f"{(x['max'] or 0):>8.0f}{(x['maxMemMB'] or 0):>10.0f}")
        print("Catatan: Q_ = QueuesFn, PC_ = PublicCatalogFn (durasi Lambda dari REPORT). client_* termasuk jaringan ke Sydney.")
        print("usd_per_1000 = biaya TOTAL (termasuk DynamoDB/API Gateway); lam_ex_admin = hanya durasi Lambda tanpa verifikasi/setup, per 1.000 request.")
    sys.exit(1 if any(lv == "GAGAL" for lv, _ in issues) else 0)


if __name__ == "__main__":
    main()
