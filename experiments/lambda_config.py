"""Memastikan memory/arsitektur Lambda yang SUNGGUH ter-deploy sama dengan label run (mencegah run salah label)."""
import json
import subprocess


def fetch_lambda_configs(aws_exe, region, stack):
    def run(*args):
        r = subprocess.run([aws_exe, *args, "--region", region, "--output", "json"], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"aws {' '.join(args[:3])} gagal: {r.stderr.strip()[:300]}")
        return json.loads(r.stdout)

    out = []
    for res in run("cloudformation", "describe-stack-resources", "--stack-name", stack)["StackResources"]:
        if res["ResourceType"] == "AWS::Lambda::Function":
            cfg = run("lambda", "get-function-configuration", "--function-name", res["PhysicalResourceId"])
            out.append({"logical": res["LogicalResourceId"], "function": res["PhysicalResourceId"],
                        "memory_mb": cfg.get("MemorySize"), "arch": (cfg.get("Architectures") or ["x86_64"])[0],
                        "runtime": cfg.get("Runtime"), "last_update": cfg.get("LastUpdateStatus")})
    return out


def mismatches(configs, memory=None, arch=None):
    """Daftar kalimat ketidakcocokan (kosong = cocok). Semua fungsi memakai Globals yang sama, jadi semuanya harus cocok."""
    bad = []
    if not configs:
        return ["tidak ada fungsi Lambda ditemukan di stack"]
    for c in configs:
        if memory is not None and int(c["memory_mb"]) != int(memory):
            bad.append(f"{c['function']}: memory {c['memory_mb']} MB, label {memory} MB")
        if arch and c["arch"] != arch:
            bad.append(f"{c['function']}: arsitektur {c['arch']}, label {arch}")
        if c.get("last_update") not in (None, "Successful"):
            bad.append(f"{c['function']}: LastUpdateStatus={c['last_update']} (update belum selesai)")
    return bad
