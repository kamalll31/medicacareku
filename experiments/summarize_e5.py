"""Ringkasan E5 (cold start) dari semua experiments/results/E5-*/e5.json. Hanya pustaka standar.

  python experiments/summarize_e5.py

Memakai angka SISI SERVER (REPORT Lambda), bukan latency ujung ke ujung (yang memuat jaringan/TLS ke Sydney):
  init     : Init Duration (impor modul)
  cold dur : Duration invokasi pertama (memuat inisialisasi lambat: klien boto3, kunci SSM)
  warm dur : Duration invokasi warm pada konfigurasi yang sama
  penalti  : cold dur - warm dur (median)  ->  biaya cold start efektif di luar Init Duration
Konfigurasi/fungsi tanpa sampel berhasil ditandai SEMUA GAGAL (mis. HTTP 500 pada tiap cold start).
Beberapa folder E5 untuk label yang sama digabung. Ditulis juga ke results/summary-E5.csv.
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


def load(root):
    merged = {}
    for f in sorted(Path(root).glob("E5-*/e5.json")):
        d = json.loads(f.read_text())
        for short, fn in d["functions"].items():
            m = merged.setdefault((d["label"], short), {"raw": [], "skipped": 0})
            m["raw"] += fn.get("raw", [])
            m["skipped"] += fn.get("skipped", 0)
    return merged


def label_key(label):
    m = re.match(r"m(\d+)-(.+)", label)
    return (int(m.group(1)), m.group(2)) if m else (0, label)


def summarize(merged):
    rows = []
    for (label, short), m in sorted(merged.items(), key=lambda kv: (label_key(kv[0][0]), kv[0][1])):
        raw = m["raw"]
        n, skipped = len(raw), m["skipped"]
        row = {"label": label, "function": short, "ok": n, "failed": skipped, "success_pct": round(100 * n / (n + skipped), 1) if n + skipped else None}
        if n == 0:
            row["note"] = "SEMUA GAGAL" if skipped else "tanpa data"
            rows.append(row)
            continue
        warm = [w for s in raw for w in (s.get("warm_duration_ms") or [])]
        cold_dur = [s["duration_ms"] for s in raw]
        row.update({
            "init_p50": c.stats([s["init_ms"] for s in raw])["p50"], "init_p95": c.stats([s["init_ms"] for s in raw])["p95"],
            "cold_dur_p50": c.stats(cold_dur)["p50"], "cold_dur_p95": c.stats(cold_dur)["p95"],
            "warm_dur_p50": c.stats(warm)["p50"] if warm else None,
            "penalty_ms": round(statistics.median(cold_dur) - statistics.median(warm), 1) if warm else None,
            "max_mem_mb": max(s["max_used_mb"] for s in raw),
            "e2e_cold_p50": c.stats([s["e2e_cold_ms"] for s in raw])["p50"],
        })
        rows.append(row)
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--results", default=str(c.RESULTS))
    a = ap.parse_args()
    rows = summarize(load(a.results))
    if not rows:
        sys.exit("tidak ada E5-*/e5.json")
    cols = ["label", "function", "ok", "failed", "success_pct", "init_p50", "init_p95", "cold_dur_p50", "cold_dur_p95",
            "warm_dur_p50", "penalty_ms", "max_mem_mb", "e2e_cold_p50", "note"]
    print("".join(f"{x:>14}" for x in cols))
    for r in rows:
        print("".join(f"{'-' if r.get(x) is None else r[x]!s:>14}" for x in cols))
    with open(Path(a.results) / "summary-E5.csv", "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
    print(f"\nCSV: {Path(a.results) / 'summary-E5.csv'}  (ms; e2e_cold termasuk jaringan; bandingkan dengan cold_dur/penalty untuk sisi server)")


if __name__ == "__main__":
    main()
