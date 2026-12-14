"""Pemeriksaan statis template.yaml tanpa AWS (butuh: pip install pyyaml).

Memeriksa: sintaks YAML, semua Ref/GetAtt/Sub merujuk resource atau parameter yang ada,
dan setiap route di kode handler punya event di template (dan sebaliknya).
"""
import importlib
import os
import re
import sys
from unittest import mock

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "backend", "src"))
sys.modules.setdefault("boto3", mock.MagicMock())


class Loader(yaml.SafeLoader):
    pass


def _multi(loader, suffix, node):
    if isinstance(node, yaml.ScalarNode):
        return {suffix: loader.construct_scalar(node)}
    if isinstance(node, yaml.SequenceNode):
        return {suffix: loader.construct_sequence(node)}
    return {suffix: loader.construct_mapping(node)}


Loader.add_multi_constructor("!", _multi)
t = yaml.load(open(os.path.join(ROOT, "infrastructure", "template.yaml")), Loader=Loader)
res, params = t["Resources"], t.get("Parameters", {})
known = set(res) | set(params) | {"AWS::StackName", "AWS::Region", "AWS::AccountId", "AWS::Partition", "AWS::NoValue"}
problems = []


def walk(o):
    if isinstance(o, dict):
        for k, v in o.items():
            if k == "Ref" and v not in known:
                problems.append(f"Ref tidak dikenal: {v}")
            if k == "GetAtt":
                name = (v if isinstance(v, str) else v[0]).split(".")[0]
                if name not in res:
                    problems.append(f"GetAtt tidak dikenal: {v}")
            if k == "Sub":
                s = v if isinstance(v, str) else v[0]
                for ref in re.findall(r"\$\{([A-Za-z0-9:.]+)\}", s):
                    if ref.split(".")[0] not in known:
                        problems.append(f"Sub tidak dikenal: {ref}")
            walk(v)
    elif isinstance(o, list):
        for i in o:
            walk(i)


walk(t)
for name, r in res.items():
    d = r.get("DependsOn")
    for dep in ([d] if isinstance(d, str) else d or []):
        if dep not in res:
            problems.append(f"DependsOn tidak dikenal pada {name}: {dep}")

tmpl = set()
for r in res.values():
    if r["Type"] == "AWS::Serverless::Function":
        mod = r["Properties"]["Handler"].rsplit(".", 1)[0]
        for ev in (r["Properties"].get("Events") or {}).values():
            if ev["Type"] == "HttpApi":
                p = ev["Properties"]
                tmpl.add((mod, f"{p['Method']} {p['Path']}"))
code = set()
for m in ["public_catalog", "queues", "admin_queues", "admin_master", "dashboard"]:
    mod = importlib.import_module("handlers." + m)
    table = next(c.cell_contents for c in mod.handler.__closure__ if isinstance(c.cell_contents, dict))
    code |= {("handlers." + m, rk) for rk in table}
for x in sorted(code - tmpl):
    problems.append(f"route di kode tanpa event template: {x}")
for x in sorted(tmpl - code):
    problems.append(f"event template tanpa route di kode: {x}")
for name, r in res.items():  # setiap Handler harus bisa diimpor
    if r["Type"] == "AWS::Serverless::Function":
        modname, fn = r["Properties"]["Handler"].rsplit(".", 1)
        if not hasattr(importlib.import_module(modname), fn):
            problems.append(f"handler tidak ditemukan: {r['Properties']['Handler']}")

# --- deteksi dependensi melingkar (Ref/GetAtt/Sub/DependsOn antar-resource) -----------------
def deps_of(o, acc):
    if isinstance(o, dict):
        for k, v in o.items():
            if k == "Ref" and v in res:
                acc.add(v)
            elif k == "GetAtt":
                acc.add((v if isinstance(v, str) else v[0]).split(".")[0])
            elif k == "Sub":
                for ref in re.findall(r"\$\{([A-Za-z0-9:.]+)\}", v if isinstance(v, str) else v[0]):
                    acc.add(ref.split(".")[0])
            else:
                deps_of(v, acc)
    elif isinstance(o, list):
        for i in o:
            deps_of(i, acc)
    return acc


graph = {}
for name, r in res.items():
    d = deps_of(r, set()) & set(res)
    dd = r.get("DependsOn")
    d |= set([dd] if isinstance(dd, str) else dd or [])
    if r["Type"] == "AWS::Serverless::Function":  # Globals.Function.Environment berlaku untuk semua fungsi
        d |= deps_of(t.get("Globals", {}), set()) & set(res)
    graph[name] = d - {name}
state = {}


def dfs(n, path):
    state[n] = 1
    for m in graph[n]:
        if state.get(m) == 1:
            problems.append("dependensi melingkar: " + " -> ".join(path + [n, m]))
        elif m not in state:
            dfs(m, path + [n])
    state[n] = 2


for n in graph:
    if n not in state:
        dfs(n, [])

kinds = {}
for r in res.values():
    kinds[r["Type"]] = kinds.get(r["Type"], 0) + 1
print(f"{len(res)} resource: {kinds}")
print("MASALAH:" if problems else "OK: tidak ada masalah.")
for p in problems:
    print(" -", p)
sys.exit(1 if problems else 0)
