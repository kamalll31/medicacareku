#!/usr/bin/env python3
"""Pengganti `k6` HANYA untuk menguji pembungkus (run_k6.py) tanpa k6: meneruskan ke harness dry-run Node."""
import os
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
args = sys.argv[1:]
if args and args[0] == "version":
    print("k6 stub (dry-run shim, bukan k6 sungguhan)")
    sys.exit(0)
env, script, i = [], None, 1
while i < len(args):
    if args[i] == "-e":
        env += ["--env", args[i + 1]]
        i += 2
    else:
        script = args[i]
        i += 1
vus = os.environ.get("STUB_VUS", "3")
iters = os.environ.get("STUB_ITERS", "20")
sys.exit(subprocess.call(["node", os.path.join(here, "dryrun.mjs"), script, "--vus", vus, "--iters", iters] + env))
