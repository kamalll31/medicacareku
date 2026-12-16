import json, statistics, re
from pathlib import Path

base = Path("experiments/results")
groups = {}

for d in sorted(base.glob("E3-*")):
    m = re.match(r"E3-(ws|poll5|poll10)-(\d+)c-r(\d+)-", d.name)
    if not m:
        continue
    mode = m.group(1)
    clients = int(m.group(2))
    try:
        data = json.loads((d / "e3.json").read_text())
    except Exception:
        continue
    key = (mode, clients)
    g = groups.setdefault(key, {
        "pc_p50": [], "pc_p95": [], "ot_p50": [], "ot_p95": [], "missed": 0
    })
    lat = data.get("latency_ms", {})
    pc = lat.get("progress_call", {})
    ot = lat.get("owner_ticket", {})
    if pc.get("p50") is not None: g["pc_p50"].append(pc["p50"])
    if pc.get("p95") is not None: g["pc_p95"].append(pc["p95"])
    if ot.get("p50") is not None: g["ot_p50"].append(ot["p50"])
    if ot.get("p95") is not None: g["ot_p95"].append(ot["p95"])
    missed = data.get("missed", {})
    g["missed"] += (missed.get("progress_call", 0) or 0) + (missed.get("owner_ticket", 0) or 0)

def med(xs):
    xs = [x for x in xs if x is not None]
    return round(statistics.median(xs), 1) if xs else None

print(f"{'mode':8} {'clients':>7} {'PC_p50':>9} {'PC_p95':>9} {'OT_p50':>9} {'OT_p95':>9} {'missed':>7}")
for (mode, clients), g in sorted(groups.items()):
    print(f"{mode:8} {clients:7} {med(g['pc_p50']):>9} {med(g['pc_p95']):>9} {med(g['ot_p50']):>9} {med(g['ot_p95']):>9} {g['missed']:>7}")