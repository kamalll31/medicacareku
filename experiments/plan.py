"""Membuat urutan run yang DIACAK (bagian 18.8, langkah 5) agar efek waktu/drift tidak bias ke satu konfigurasi.

  python experiments/plan.py E2 --reps 3 --seed 42      # 8 konfigurasi x 3 ulangan, diacak
  python experiments/plan.py E1 --reps 3 --seed 42      # 4 level beban x 3 ulangan, diacak
Keluaran: daftar centang di layar dan experiments/results/plan-<exp>.json.
"""
import argparse
import itertools
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("exp", choices=["E1", "E2", "E3"])
ap.add_argument("--reps", type=int, default=3)
ap.add_argument("--seed", type=int, default=42)
ap.add_argument("--e2-vus", type=int, default=10, help="beban tetap untuk E2 (sama untuk SEMUA konfigurasi)")
a = ap.parse_args()

if a.exp == "E1":
    cells = [{"vus": v, "memory": 512, "arch": "x86_64"} for v in (10, 25, 50, 100)]
elif a.exp == "E2":
    cells = [{"vus": a.e2_vus, "memory": m, "arch": ar} for m, ar in itertools.product((128, 256, 512, 1024), ("x86_64", "arm64"))]
else:
    cells = [{"mode": m, "clients": n} for m, n in itertools.product(("ws", "poll5", "poll10"), (20, 50))]
rng = random.Random(a.seed)
if a.exp == "E2":
    # Ganti memory/arsitektur butuh `sam deploy` (~2-4 menit). Acak urutan KONFIGURASI, lalu jalankan ulangannya
    # berturut-turut: 8 deploy, bukan 24. Efek drift antar-waktu tetap terdistribusi acak antar-konfigurasi.
    rng.shuffle(cells)
    runs = [{**cell, "rep": r} for cell in cells for r in range(1, a.reps + 1)]
else:
    runs = [{**cell, "rep": r} for cell in cells for r in range(1, a.reps + 1)]
    rng.shuffle(runs)   # tanpa deploy ulang: acak penuh
for i, r in enumerate(runs, 1):
    r["order"] = i
c.RESULTS.mkdir(parents=True, exist_ok=True)
(c.RESULTS / f"plan-{a.exp}.json").write_text(json.dumps(runs, indent=2))
print(f"{a.exp}: {len(runs)} run (seed {a.seed}); simpan di {c.RESULTS}/plan-{a.exp}.json\n")
for r in runs:
    print("[ ] " + "  ".join(f"{k}={v}" for k, v in r.items()))
