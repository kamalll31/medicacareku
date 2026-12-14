"""Mengambil metrik CloudWatch + statistik REPORT Lambda (Logs Insights) untuk satu run (bagian 18.6 dokumen).

  python experiments/collect_metrics.py --run-dir experiments/results/<run-id> --stack medicacareku-dev --region ap-southeast-2

Membaca run.json (started_epoch/ended_epoch) dan menulis metrics.json di folder yang sama. Jalankan 2-3 menit SETELAH
run selesai (metrik CloudWatch tertunda; REPORT log perlu beberapa detik). Butuh AWS CLI dengan izin
cloudformation:DescribeStackResources, cloudwatch:ListMetrics/GetMetricData, logs:StartQuery/GetQueryResults,
lambda:GetFunctionConfiguration.

Catatan membaca hasil:
- Sum/Maximum agregat valid. Average dan persentil CloudWatch dilaporkan per MENIT (median dan puncak antar-menit);
  distribusi eksak: latency ujung ke ujung dari k6, dan durasi Lambda dari Logs Insights (lambda_reports).
- DynamoDB: konsumsi tabel DAN tiap GSI dilaporkan terpisah; keduanya ikut ditagih (totals.ddb_*).
"""
import argparse
import json
import math
import statistics
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402

LAMBDA_STATS = [("Invocations", "Sum"), ("Errors", "Sum"), ("Throttles", "Sum"), ("ConcurrentExecutions", "Maximum"),
                ("Duration", "Average"), ("Duration", "p95"), ("Duration", "p99"), ("Duration", "Maximum"),
                ("IteratorAge", "Maximum"), ("IteratorAge", "Average")]
APIGW_STATS = [("Count", "Sum"), ("4xx", "Sum"), ("5xx", "Sum"), ("Latency", "Average"), ("Latency", "p95"), ("Latency", "p99"),
               ("IntegrationLatency", "Average"), ("IntegrationLatency", "p95"), ("IntegrationLatency", "p99"),
               ("ConnectCount", "Sum"), ("MessageCount", "Sum"), ("ClientError", "Sum"), ("ExecutionError", "Sum"),
               ("IntegrationError", "Sum")]
DDB_STATS = [("ConsumedReadCapacityUnits", "Sum"), ("ConsumedWriteCapacityUnits", "Sum"), ("ThrottledRequests", "Sum"),
             ("ReadThrottleEvents", "Sum"), ("WriteThrottleEvents", "Sum"), ("SystemErrors", "Sum"), ("UserErrors", "Sum")]
LOGS_STATS = [("IncomingBytes", "Sum")]
ACCOUNT_STATS = [("ConcurrentExecutions", "Maximum"), ("UnreservedConcurrentExecutions", "Maximum")]

INSIGHTS = ('fields @duration, @billedDuration, @maxMemoryUsed, @initDuration | filter @type = "REPORT" | stats '
            "count(*) as invocations, count(@initDuration) as coldStarts, avg(@duration) as avgDurationMs, "
            "pct(@duration, 50) as p50DurationMs, pct(@duration, 95) as p95DurationMs, pct(@duration, 99) as p99DurationMs, "
            "max(@duration) as maxDurationMs, sum(@billedDuration) as billedMsSum, avg(@initDuration) as avgInitMs, "
            "pct(@initDuration, 95) as p95InitMs, sum(@initDuration) as initMsSum, max(@maxMemoryUsed) / 1024 / 1024 as maxMemoryMB")


class Aws:
    def __init__(self, exe, region):
        self.exe, self.region = exe, region

    def run(self, *args):
        r = subprocess.run([self.exe, *args, "--region", self.region, "--output", "json"], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"aws {' '.join(args[:3])} gagal: {r.stderr.strip()[:300]}")
        return json.loads(r.stdout) if r.stdout.strip() else {}


def metric_sets(aws, ns, dim, value):
    """{metricName: [dimensi-list, ...]} untuk metrik yang punya data dengan dimensi tsb."""
    out = {}
    for m in aws.run("cloudwatch", "list-metrics", "--namespace", ns, "--dimensions", f"Name={dim},Value={value}").get("Metrics", []):
        out.setdefault(m["MetricName"], []).append(m["Dimensions"])
    return out


def pick_apigw(dimsets):
    """Hindari hitung ganda: pilih set dimensi tingkat-stage (ApiId+Stage) tanpa Route; kalau tak ada, ApiId saja."""
    names = lambda d: {x["Name"] for x in d}  # noqa: E731
    for want in ({"ApiId", "Stage"}, {"ApiId"}):
        for d in dimsets:
            if names(d) == want:
                return [d]
    return dimsets[:1]


def build_queries(aws, resources):
    """Daftar kueri: (label, ns, metric, stat, dims)."""
    qs = []
    for label, fn in resources["functions"].items():
        sets = metric_sets(aws, "AWS/Lambda", "FunctionName", fn)
        for metric, stat in LAMBDA_STATS:
            for d in sets.get(metric, []):
                if len(d) == 1:
                    qs.append((f"lambda:{label}", "AWS/Lambda", metric, stat, d))
    for label, t in resources["tables"].items():
        sets = metric_sets(aws, "AWS/DynamoDB", "TableName", t)
        for metric, stat in DDB_STATS:
            for d in sets.get(metric, []):
                gsi = next((x["Value"] for x in d if x["Name"] == "GlobalSecondaryIndexName"), None)
                if len(d) in (1, 2):
                    qs.append((f"ddb:{label}" + (f"#{gsi}" if gsi else ""), "AWS/DynamoDB", metric, stat, d))
    for label, api in resources["apis"].items():
        sets = metric_sets(aws, "AWS/ApiGateway", "ApiId", api)
        for metric, stat in APIGW_STATS:
            if metric in sets:
                for d in pick_apigw(sets[metric]):
                    qs.append((f"apigw:{label}", "AWS/ApiGateway", metric, stat, d))
    for label, lg in resources["log_groups"].items():
        sets = metric_sets(aws, "AWS/Logs", "LogGroupName", lg)
        for metric, stat in LOGS_STATS:
            for d in sets.get(metric, []):
                qs.append((f"logs:{label}", "AWS/Logs", metric, stat, d))
    for metric, stat in ACCOUNT_STATS:
        qs.append(("account", "AWS/Lambda", metric, stat, []))
    return qs


def fetch(aws, qs, start, end, period=60, chunk=100):
    results = {}
    for i in range(0, len(qs), chunk):
        part = qs[i:i + chunk]
        body = [{"Id": f"q{j}", "MetricStat": {"Metric": {"Namespace": ns, "MetricName": m, "Dimensions": d},
                                               "Period": period, "Stat": stat}, "ReturnData": True}
                for j, (_, ns, m, stat, d) in enumerate(part)]
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump(body, fh)
        try:
            resp = aws.run("cloudwatch", "get-metric-data", "--metric-data-queries", "file://" + Path(fh.name).resolve().as_posix(),
                           "--start-time", c.iso(start), "--end-time", c.iso(end), "--scan-by", "TimestampAscending")
        finally:
            Path(fh.name).unlink(missing_ok=True)
        for r in resp.get("MetricDataResults", []):
            results[(i, int(r["Id"][1:]))] = r
    out = []
    for i in range(0, len(qs), chunk):
        for j, q in enumerate(qs[i:i + chunk]):
            r = results.get((i, j), {})
            out.append((q, r.get("Timestamps", []), r.get("Values", [])))
    return out


def summarize(stat, values):
    if not values:
        return {"points": 0}
    if stat == "Sum":
        return {"points": len(values), "sum": round(sum(values), 3)}
    if stat == "Maximum":
        return {"points": len(values), "max": max(values)}
    return {"points": len(values), "median_of_minutes": round(statistics.median(values), 3), "peak_minute": round(max(values), 3)}


def run_query(aws, log_group, start, end, query, timeout=90):
    """Jalankan satu kueri Logs Insights; kembalikan (status, baris) dengan baris = list[list[{field,value}]]."""
    qid = aws.run("logs", "start-query", "--log-group-name", log_group, "--start-time", str(int(start)),
                  "--end-time", str(int(end)), "--query-string", query)["queryId"]
    t_end = time.time() + timeout
    while time.time() < t_end:
        r = aws.run("logs", "get-query-results", "--query-id", qid)
        if r.get("status") in ("Complete", "Failed", "Cancelled", "Timeout"):
            return r.get("status"), r.get("results") or []
        time.sleep(2)
    return "Timeout", []


def insights(aws, log_group, start, end, timeout=90):
    status, rows = run_query(aws, log_group, start, end, INSIGHTS, timeout)
    if status != "Complete" or not rows:
        return {"status": status, "invocations": 0}
    d = {x["field"]: x["value"] for x in rows[0] if not x["field"].startswith("@")}
    return {k: (float(v) if v not in ("", None) else None) for k, v in d.items()} | {"status": "Complete"}


# Penyebab error yang lazim: timeout, OOM (proses dibunuh), exception Python, kesalahan runtime
ERRORS_Q = ('fields @timestamp, @message | filter @message like /(?i)(task timed out|signal: killed|out of memory|'
            '\\[ERROR\\]|traceback|runtime\\.)/ | sort @timestamp asc | limit 8')


def error_samples(aws, log_group, start, end):
    status, rows = run_query(aws, log_group, start, end, ERRORS_Q)
    out = []
    for row in rows:
        d = {x["field"]: x["value"] for x in row}
        out.append({"timestamp": d.get("@timestamp"), "message": (d.get("@message") or "").strip()[:400]})
    return {"status": status, "samples": out}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--stack")
    ap.add_argument("--region", default="ap-southeast-2")
    ap.add_argument("--aws", default="aws")
    ap.add_argument("--pad-before", type=int, default=60)
    ap.add_argument("--pad-after", type=int, default=180)
    ap.add_argument("--refresh", action="store_true",
                    help="ambil ulang HANYA metrik CloudWatch memakai resource tersimpan di metrics.json (stack boleh sudah dihapus; "
                         "metrik resource terhapus masih tersedia ±15 hari). Laporan Lambda (Logs Insights) dipertahankan.")
    a = ap.parse_args()
    if not a.refresh and not a.stack:
        ap.error("--stack wajib (kecuali --refresh)")
    rdir = Path(a.run_dir)
    run = json.loads((rdir / "run.json").read_text())
    start = run["started_epoch"] - a.pad_before
    end = min(run["ended_epoch"] + a.pad_after, int(time.time()))
    aws = Aws(a.aws, a.region)

    old = json.loads((rdir / "metrics.json").read_text()) if a.refresh else None
    res = [] if a.refresh else aws.run("cloudformation", "describe-stack-resources", "--stack-name", a.stack)["StackResources"]
    resources = old["resources"] if a.refresh else {"functions": {}, "tables": {}, "apis": {}, "log_groups": {}}
    for r in res:
        t, lid, pid = r["ResourceType"], r["LogicalResourceId"], r["PhysicalResourceId"]
        if t == "AWS::Lambda::Function":
            resources["functions"][lid] = pid
        elif t == "AWS::DynamoDB::Table":
            resources["tables"][lid] = pid
        elif t == "AWS::ApiGatewayV2::Api" and lid in ("HttpApi", "WsApi"):
            resources["apis"][lid] = pid
        elif t == "AWS::Logs::LogGroup":
            resources["log_groups"][lid] = pid
    print(f"{len(resources['functions'])} fungsi, {len(resources['tables'])} tabel, {len(resources['apis'])} API; "
          f"jendela {c.iso(start)} .. {c.iso(end)}")

    qs = build_queries(aws, resources)
    data = fetch(aws, qs, start, end)
    series, summary = [], {}
    for (label, ns, metric, stat, dims), ts, vals in data:
        series.append({"label": label, "namespace": ns, "metric": metric, "stat": stat, "dimensions": dims,
                       "timestamps": ts, "values": vals})
        summary.setdefault(label, {}).setdefault(metric, {})[stat] = summarize(stat, vals)

    reports, configs = ({k: v for k, v in old["lambda_reports"].items()} if a.refresh else {}), {}
    for lid, fn in ({} if a.refresh else resources["functions"]).items():
        cfg = aws.run("lambda", "get-function-configuration", "--function-name", fn)
        configs[lid] = {"function": fn, "memory_mb": cfg.get("MemorySize"), "architectures": cfg.get("Architectures"),
                        "code_size": cfg.get("CodeSize"), "runtime": cfg.get("Runtime"), "timeout_s": cfg.get("Timeout")}
        reports[lid] = {**insights(aws, f"/aws/lambda/{fn}", start, end), **configs[lid]}
        if summary.get(f"lambda:{lid}", {}).get("Errors", {}).get("Sum", {}).get("sum", 0) > 0:
            reports[lid]["error_samples"] = error_samples(aws, f"/aws/lambda/{fn}", start, end)

    def sum_of(prefix, metric, stat="Sum", key="sum"):
        return round(sum(s.get(metric, {}).get(stat, {}).get(key, 0) for lbl, s in summary.items() if lbl.startswith(prefix)), 3)

    totals = {
        "lambda_invocations": sum_of("lambda:", "Invocations"), "lambda_errors": sum_of("lambda:", "Errors"),
        "lambda_throttles": sum_of("lambda:", "Throttles"),
        "lambda_peak_concurrency_account": summary.get("account", {}).get("ConcurrentExecutions", {}).get("Maximum", {}).get("max"),
        "http_api_requests": summary.get("apigw:HttpApi", {}).get("Count", {}).get("Sum", {}).get("sum", 0),
        "http_api_5xx": summary.get("apigw:HttpApi", {}).get("5xx", {}).get("Sum", {}).get("sum", 0),
        "http_api_4xx": summary.get("apigw:HttpApi", {}).get("4xx", {}).get("Sum", {}).get("sum", 0),
        "ws_messages": summary.get("apigw:WsApi", {}).get("MessageCount", {}).get("Sum", {}).get("sum", 0),
        "ws_connects": summary.get("apigw:WsApi", {}).get("ConnectCount", {}).get("Sum", {}).get("sum", 0),
        "ddb_rru": sum_of("ddb:", "ConsumedReadCapacityUnits"), "ddb_wru": sum_of("ddb:", "ConsumedWriteCapacityUnits"),
        "ddb_throttled": sum_of("ddb:", "ThrottledRequests"), "log_ingest_bytes": sum_of("logs:", "IncomingBytes"),
        "lambda_billed_ms": {lid: r.get("billedMsSum") for lid, r in reports.items()},
        "lambda_init_ms": {lid: r.get("initMsSum") for lid, r in reports.items()},
    }
    out = {"run_id": run.get("run_id"), "window": {"start_epoch": start, "end_epoch": end, "start": c.iso(start), "end": c.iso(end)},
           "resources": resources, "totals": totals, "summary": summary, "lambda_reports": reports, "series": series}
    (rdir / "metrics.json").write_text(json.dumps(out, indent=1, default=str))
    print(json.dumps({"totals": {k: v for k, v in totals.items() if not isinstance(v, dict)}}, indent=1))
    print("\nFungsi            mem/arch        invokasi  cold   p50    p95    p99    max   avgInit(ms)  [durasi ms, dari REPORT]")
    for lid, r in sorted(reports.items()):
        if not r.get("invocations"):
            continue
        f = lambda k: "-" if r.get(k) is None else f"{r[k]:.0f}"  # noqa: E731
        print(f"{lid:<17} {str(r.get('memory_mb')) + '/' + str((r.get('architectures') or ['?'])[0]):<14}{f('invocations'):>9}{f('coldStarts'):>6}"
              f"{f('p50DurationMs'):>7}{f('p95DurationMs'):>7}{f('p99DurationMs'):>7}{f('maxDurationMs'):>7}{f('avgInitMs'):>10}")
    for lid, r in sorted(reports.items()):
        es = r.get("error_samples")
        if es:
            print(f"\n[{lid}] contoh pesan error ({len(es['samples'])} baris; periksa timeout / 'signal: killed' = OOM / Traceback):")
            for x in es["samples"][:4]:
                print("   ", (x["timestamp"] or "")[:19], "|", x["message"][:160].replace("\n", " "))
    print(f"-> {rdir / 'metrics.json'}")


if __name__ == "__main__":
    main()
