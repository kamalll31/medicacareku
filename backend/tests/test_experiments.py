"""Tes fungsi murni perangkat eksperimen: parser REPORT, statistik, model biaya, pemilihan dimensi."""
import os
import sys
import unittest

import tests  # noqa: F401

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "experiments"))
import collect_metrics as cm  # noqa: E402
import compare as cmp  # noqa: E402
import common as c  # noqa: E402
import cost_model as cost  # noqa: E402
import e3_realtime as e3  # noqa: E402
import e5_coldstart as e5  # noqa: E402
import fetch_prices as fp  # noqa: E402
import summarize_e5 as s5  # noqa: E402
import lambda_config as lc  # noqa: E402

# HARGA SINTETIS khusus tes (bukan harga AWS) agar hasil mudah dihitung manual
PRICES = {
    "captured_at": "tes",
    "lambda": {"per_million_requests": 0.20, "per_gb_second": {"x86_64": 0.00002, "arm64": 0.000016}},
    "apigw_http": {"per_million_requests": 1.00},
    "apigw_websocket": {"per_million_messages": 1.00, "per_million_connection_minutes": 0.25},
    "dynamodb_on_demand": {"per_million_rru": 0.125, "per_million_wru": 0.625},
    "cloudwatch_logs": {"per_gb_ingested": 0.50},
    "always_on_reference": {"monthly_usd": 20.0},
}


def metrics(arch="x86_64"):
    return {"totals": {"lambda_invocations": 2_000_000, "http_api_requests": 1_000_000, "ws_messages": 500_000,
                       "ddb_rru": 3_000_000, "ddb_wru": 1_000_000, "log_ingest_bytes": 1024 ** 3},
            "lambda_reports": {"QueuesFn": {"invocations": 100, "billedMsSum": 3_600_000, "initMsSum": 1_000_000,
                                            "memory_mb": 1024, "architectures": [arch]},
                               "IdleFn": {"invocations": 0, "billedMsSum": None, "memory_mb": 128, "architectures": ["x86_64"]}}}


class StatsTests(unittest.TestCase):
    def test_nearest_rank(self):
        v = list(range(1, 11))
        self.assertEqual((c.percentile(v, 50), c.percentile(v, 95), c.percentile(v, 99), c.percentile(v, 100)), (5, 10, 10, 10))
        self.assertIsNone(c.percentile([], 50))

    def test_stats(self):
        s = c.stats([10.04, 20.0, 30.0])
        self.assertEqual((s["n"], s["min"], s["p50"], s["max"], s["mean"]), (3, 10.0, 20.0, 30.0, 20.0))
        self.assertEqual(c.stats([]), {"n": 0})


class ReportParserTests(unittest.TestCase):
    def test_cold_dan_warm(self):
        cold = e5.parse_report("REPORT RequestId: a-1\tDuration: 12.34 ms\tBilled Duration: 13 ms\tMemory Size: 512 MB\t"
                               "Max Memory Used: 88 MB\tInit Duration: 301.55 ms\n")
        self.assertEqual((cold["duration_ms"], cold["billed_ms"], cold["memory_mb"], cold["max_used_mb"], cold["init_ms"]),
                         (12.34, 13, 512, 88, 301.55))
        warm = e5.parse_report("REPORT RequestId: b-2\tDuration: 2.5 ms\tBilled Duration: 3 ms\tMemory Size: 128 MB\tMax Memory Used: 70 MB\n")
        self.assertIsNone(warm["init_ms"])
        self.assertIsNone(e5.parse_report("START RequestId: x Version: $LATEST"))


class CostTests(unittest.TestCase):
    def test_rincian_biaya(self):
        r = cost.compute_run_cost(metrics(), PRICES, ws_minutes=2_000_000)
        p = r["components_usd"]
        self.assertAlmostEqual(p["lambda_requests"], 0.40, 6)
        self.assertAlmostEqual(p["lambda_duration"], 3600 * 0.00002, 6)      # 3600 detik x 1 GB
        self.assertAlmostEqual(p["apigw_http"], 1.00, 6)
        self.assertAlmostEqual(p["apigw_ws_messages"], 0.50, 6)
        self.assertAlmostEqual(p["apigw_ws_connection"], 0.50, 6)
        self.assertAlmostEqual(p["dynamodb_read"], 0.375, 6)
        self.assertAlmostEqual(p["dynamodb_write"], 0.625, 6)                 # tabel + GSI sudah dijumlah di totals
        self.assertAlmostEqual(p["cloudwatch_logs"], 0.50, 6)
        self.assertAlmostEqual(r["total_usd"], 0.40 + 0.072 + 1 + 0.5 + 0.5 + 0.375 + 0.625 + 0.5, 6)
        self.assertEqual(list(r["per_function"]), ["QueuesFn"])                # fungsi tanpa invokasi diabaikan

    def test_init_dan_arsitektur(self):
        base = cost.compute_run_cost(metrics(), PRICES)["components_usd"]["lambda_duration"]
        with_init = cost.compute_run_cost(metrics(), PRICES, add_init=True)["components_usd"]["lambda_duration"]
        self.assertAlmostEqual(with_init - base, 1000 * 0.00002, 6)            # +1000 detik init
        arm = cost.compute_run_cost(metrics("arm64"), PRICES)["components_usd"]["lambda_duration"]
        self.assertAlmostEqual(arm, 3600 * 0.000016, 6)

    def test_per_1000_request_sukses(self):
        k6 = {"metrics": {"http_reqs": {"values": {"count": 10000}}, "http_req_failed": {"values": {"passes": 500}}}}
        r = cost.compute_run_cost(metrics(), PRICES, k6)
        self.assertEqual(r["k6"], {"requests": 10000, "failed": 500, "successful": 9500})
        self.assertAlmostEqual(r["usd_per_1000_successful_requests"], r["total_usd"] / 9.5, 6)

    def test_tarif_kosong_ditolak(self):
        bad = {**PRICES, "apigw_http": {"per_million_requests": None}}
        with self.assertRaises(SystemExit) as cm_:
            cost.compute_run_cost(metrics(), bad)
        self.assertIn("apigw_http.per_million_requests", str(cm_.exception))

    def test_proyeksi_dan_titik_impas(self):
        r = cost.project(PRICES, 0.01, 12, 20, 4, 30, [100, 10000])
        self.assertAlmostEqual(r["http_per_ticket_usd"], 0.00012, 8)
        self.assertEqual(r["ws_messages_per_ticket"], 84)
        self.assertAlmostEqual(r["ws_per_ticket_usd"], 84 / 1e6 + 30 / 1e6 * 0.25, 8)
        self.assertAlmostEqual(r["per_ticket_usd"], 0.0002115, 8)
        self.assertAlmostEqual(r["break_even_tickets_per_day"], 20 / (30 * 0.0002115), 1)
        self.assertEqual([x["cheaper_than_always_on"] for x in r["rows"]], [True, False])


class GuardTests(unittest.TestCase):
    @staticmethod
    def jwt(exp):
        import base64
        import json
        b = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")  # noqa: E731
        return f"{b({'alg': 'RS256'})}.{b({'exp': exp})}.sig"

    def test_sisa_umur_token(self):
        import time
        self.assertAlmostEqual(c.token_minutes_left(self.jwt(time.time() + 30 * 60)), 30, delta=0.1)
        self.assertLess(c.token_minutes_left(self.jwt(time.time() - 60)), 0)
        for bad in ("local-admin", "a.b", "", None, "x.!!!.y"):
            self.assertIsNone(c.token_minutes_left(bad), bad)

    def test_parse_duration(self):
        self.assertEqual([c.parse_duration(x) for x in ("30s", "5m", "1h", "2.5m")], [30, 300, 3600, 150])
        with self.assertRaises(ValueError):
            c.parse_duration("5 menit")

    def test_konfigurasi_cocok_dan_tidak(self):
        cfgs = [{"function": "s-queues", "memory_mb": 256, "arch": "arm64", "last_update": "Successful"},
                {"function": "s-ws", "memory_mb": 256, "arch": "arm64", "last_update": None}]
        self.assertEqual(lc.mismatches(cfgs, 256, "arm64"), [])
        self.assertEqual(lc.mismatches(cfgs, None, None), [])                       # tanpa label: tidak diperiksa
        self.assertEqual(len(lc.mismatches(cfgs, 512, "arm64")), 2)                  # memory salah pada kedua fungsi
        self.assertEqual(len(lc.mismatches(cfgs, 256, "x86_64")), 2)
        cfgs[0]["last_update"] = "InProgress"
        self.assertIn("InProgress", lc.mismatches(cfgs, 256, "arm64")[0])            # update belum selesai
        self.assertEqual(lc.mismatches([], 256, "arm64"), ["tidak ada fungsi Lambda ditemukan di stack"])


def product(usage, tiers, unit="Requests"):
    """Bentuk produk seperti keluaran Price List API (tiers: [(beginRange, harga USD)])."""
    dims = {f"d{i}": {"unit": unit, "beginRange": str(b), "endRange": "Inf", "description": f"{usage} tier {i}",
                      "pricePerUnit": {"USD": str(p)}} for i, (b, p) in enumerate(tiers)}
    return {"product": {"attributes": {"usagetype": usage, "location": "Asia Pacific (Sydney)"}},
            "terms": {"OnDemand": {"t1": {"priceDimensions": dims}}}}


class PriceFetchTests(unittest.TestCase):
    def test_tier_pertama_berharga_dan_pengali(self):
        data = {"AWSLambda": [product("APS2-Request", [(0, 0.0000002)]),
                              product("APS2-Lambda-GB-Second", [(0, 0), (400000, 0.00002), (6e9, 0.000015)], "Lambda-GB-Second"),
                              product("APS2-Lambda-GB-Second-ARM", [(0, 0.000016)], "Lambda-GB-Second")]}
        values, prov, unresolved = fp.resolve(data, [r for r in fp.RULES if r[1] == "AWSLambda"])
        self.assertAlmostEqual(values[("lambda", "per_million_requests")], 0.2, 9)           # 2e-7 per request x 1e6
        self.assertAlmostEqual(values[("lambda", "per_gb_second", "x86_64")], 0.00002, 12)   # tier gratis (harga 0) dilewati
        self.assertAlmostEqual(values[("lambda", "per_gb_second", "arm64")], 0.000016, 12)
        self.assertEqual(unresolved, [])
        self.assertEqual(prov["lambda.per_gb_second.x86_64"]["tier_begin"], "400000")

    def test_ambigu_dan_kosong_tidak_ditebak(self):
        data = {"AmazonApiGateway": [product("APS2-ApiGatewayHttpRequest", [(0, 0.00000125)]),
                                     product("APS2-ApiGatewayHttpRequest", [(0, 0.00000100)]),   # harga berbeda, usagetype sama
                                     product("APS2-ApiGatewayMessage", [(0, 0.000001)])]}
        rules = [r for r in fp.RULES if r[1] == "AmazonApiGateway"]
        values, _, unresolved = fp.resolve(data, rules)
        paths = [u[0] for u in unresolved]
        self.assertIn(("apigw_http", "per_million_requests"), paths)               # ambigu -> kosong
        self.assertIn(("apigw_websocket", "per_million_connection_minutes"), paths)  # tak ada -> kosong
        self.assertNotIn(("apigw_http", "per_million_requests"), values)
        self.assertAlmostEqual(values[("apigw_websocket", "per_million_messages")], 1.0, 9)

    def test_usagetype_mirip_tidak_ikut_(self):
        data = {"AWSLambda": [product("APS2-Request", [(0, 0.0000002)]), product("APS2-Request-ARM", [(0, 0.00000017)])]}
        values, _, _ = fp.resolve(data, [fp.RULES[0]])
        self.assertAlmostEqual(values[("lambda", "per_million_requests")], 0.2, 9)   # varian -ARM tidak tercampur

    def test_apply_menjaga_isi_lain(self):
        prices = {"always_on_reference": {"monthly_usd": 12.5}, "lambda": {"per_gb_second": {}}}
        out = fp.apply(prices, {("lambda", "per_gb_second", "arm64"): 0.000016}, {"x": 1})
        self.assertEqual(out["always_on_reference"]["monthly_usd"], 12.5)
        self.assertEqual(out["lambda"]["per_gb_second"]["arm64"], 0.000016)
        self.assertTrue(out["captured_at"])


def make_run(root, memory, arch, rep, steady="5m", duration=380.0, vus=10, integrity_ok=True, throttles=0, errors=0,
             verified=True, report_memory=None, p95=300.0, q_p50=80.0, pc_p50=35.0, window=None, mem_as_str=False,
             rru=None, http=2000, started=None, tickets_booked=None, last_issued=None):
    import json
    from pathlib import Path
    rid = f"E2-full-journey-{vus}vu-m{memory}-{arch}-r{rep}-0101000000"
    d = Path(root) / rid
    d.mkdir(parents=True)
    run = {"run_id": rid, "experiment": "E2", "script": "full-journey", "mode": "vus", "vus": vus,
           "memory": str(memory) if mem_as_str else memory, "arch": arch, "started_epoch": started, "rep": rep, "ramp": "30s", "steady": steady, "think": ["1", "3"], "mix": "m", "quota": 100000, "region": "r",
           "lambda_quota": "10", "k6_exit_code": 0, "duration_s": duration, "integrity_ok": integrity_ok,
           "lambda_config": [{"function": "f"}] if verified else None}
    (d / "run.json").write_text(json.dumps(run))
    (d / "integrity.json").write_text(json.dumps({"tickets": 300, "ok": integrity_ok}))
    (d / "k6-summary.json").write_text(json.dumps({"metrics": {
        "http_reqs": {"values": {"count": 2000}}, "http_req_failed": {"values": {"passes": 0}},
        "http_req_duration": {"values": {"med": 200.0, "p(95)": p95, "p(99)": 500.0}},
        "http_req_duration{op:book}": {"values": {"p(95)": 400.0}}, "throttled_responses": {"values": {"count": 0}},
        **({"tickets_booked": {"values": {"count": tickets_booked}}} if tickets_booked is not None else {})}}))
    if last_issued is not None:
        (d / "k6.log").write_text(f"...\nRUN_SCHEDULE_ID=SCH-abc LAST_ISSUED={last_issued}\n...", encoding="utf-8")
    rep_mem = report_memory or memory
    (d / "metrics.json").write_text(json.dumps({"totals": {"lambda_errors": errors, "lambda_throttles": throttles,
        "lambda_peak_concurrency_account": 4, "http_api_requests": http, "ddb_rru": rru}, **({"window": {"start_epoch": window[0], "end_epoch": window[1]}} if window else {}),
        "lambda_reports": {
        "QueuesFn": {"invocations": 400, "coldStarts": 1, "p50DurationMs": q_p50, "p95DurationMs": 120.0, "memory_mb": rep_mem},
        "PublicCatalogFn": {"invocations": 1600, "coldStarts": 3, "p50DurationMs": pc_p50, "p95DurationMs": 90.0, "memory_mb": rep_mem}}}))
    return d


class CompareTests(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def issues(self, plan=None):
        return cmp.check_runs(cmp.load_runs(self.root, "E2"), "E2", plan, self.root)

    def e5(self, label):
        from pathlib import Path
        d = Path(self.root) / f"E5-{label}-r1-0101"
        d.mkdir()
        (d / "e5.json").write_text("{}")

    def test_semua_konsisten(self):
        for r in (1, 2, 3):
            make_run(self.root, 256, "arm64", r)
        self.e5("m256-arm64")
        self.assertEqual(self.issues(), [("info", "semua pemeriksaan lolos")])

    def test_run_lebih_pendek_terdeteksi(self):
        make_run(self.root, 256, "arm64", 1, steady="30s", duration=95.0)    # seperti blok 1 yang dicurigai
        make_run(self.root, 512, "x86_64", 1)
        self.e5("m256-arm64"); self.e5("m512-x86_64")
        msgs = [m for lv, m in self.issues() if lv == "GAGAL"]
        self.assertTrue(any("'steady'" in m and "TIDAK identik" in m for m in msgs), msgs)
        warn = [m for lv, m in self.issues() if lv == "PERINGATAN"]
        self.assertTrue(any("menyimpang >15%" in m for m in warn), warn)

    def test_blok_belum_lengkap_dan_e5_belum_ada(self):
        make_run(self.root, 256, "arm64", 1)
        plan = [{"memory": 256, "arch": "arm64", "rep": r, "vus": 10} for r in (1, 2, 3)]
        msgs = [m for _, m in self.issues(plan)]
        self.assertTrue(any("BELUM LENGKAP" in m and "[2, 3]" in m for m in msgs), msgs)
        self.assertTrue(any("E5 untuk m256-arm64 belum ada" in m for m in msgs), msgs)

    def test_label_tak_cocok_throttle_error_integritas(self):
        make_run(self.root, 256, "arm64", 1, report_memory=512, throttles=3, errors=2, integrity_ok=False, verified=False)
        self.e5("m256-arm64")
        iss = self.issues()
        text = " | ".join(m for _, m in iss)
        self.assertIn("memory 512 MB != label 256 MB", text)
        self.assertIn("3 throttle", text)
        self.assertIn("2 error Lambda", text)
        self.assertIn("integritas tidak ok", text)
        self.assertIn("tidak terverifikasi", text)

    def test_ringkasan_median_antar_ulangan(self):
        for r, p95, q in ((1, 300.0, 80.0), (2, 500.0, 90.0), (3, 320.0, 70.0)):
            make_run(self.root, 256, "arm64", r, p95=p95, q_p50=q)
        make_run(self.root, 512, "x86_64", 1, p95=250.0)
        rows = {x["config"]: x for x in cmp.summarize(cmp.load_runs(self.root, "E2"), "E2")}
        self.assertEqual(rows["256/arm64"]["reps"], 3)
        self.assertEqual(rows["256/arm64"]["client_p95"], 320.0)         # median {300,500,320}
        self.assertEqual(rows["256/arm64"]["Q_p50"], 80.0)
        self.assertEqual(rows["512/x86_64"]["client_p95"], 250.0)
        self.assertAlmostEqual(rows["256/arm64"]["cold_pct"], 0.2, 2)    # (1+3)/(400+1600)


class AnalysisToolTests(CompareTests):
    def test_pembanding_arsitektur_terpisah_vs_beririsan(self):
        for r, (x, a) in enumerate([(48.0, 33.0), (49.0, 34.0), (47.0, 35.0)], 1):   # arm jelas lebih rendah, rentang terpisah
            make_run(self.root, 256, "x86_64", r, pc_p50=x)
            make_run(self.root, 256, "arm64", r, pc_p50=a)
        for r, (x, a) in enumerate([(14.9, 16.6), (15.5, 14.0), (14.0, 17.0)], 1):    # saling beririsan
            make_run(self.root, 512, "x86_64", r, pc_p50=x)
            make_run(self.root, 512, "arm64", r, pc_p50=a)
        res = {(p["memory"], p["metric"]): p for p in cmp.arch_pairs(cmp.load_runs(self.root, "E2"))}
        sep = res[(256, "PC_p50")]
        self.assertIn("arm64 lebih rendah, rentang terpisah", sep["verdict"])
        self.assertAlmostEqual(sep["diff_pct_arm_vs_x86"], -29.2, 1)                  # median 34 vs 48
        self.assertIn("BERIRISAN", res[(512, "PC_p50")]["verdict"])

    def test_jendela_metrik_tumpang_tindih(self):
        make_run(self.root, 256, "arm64", 1, window=(1000, 1500))
        make_run(self.root, 256, "arm64", 2, window=(1400, 1900))     # mulai sebelum jendela pertama berakhir
        make_run(self.root, 256, "arm64", 3, window=(2000, 2500))
        self.e5("m256-arm64")
        msgs = [m for _, m in self.issues() if "TUMPANG TINDIH" in m]
        self.assertEqual(len(msgs), 1)
        self.assertIn("100 s", msgs[0])

    def test_rentang_dan_baris_per_run(self):
        for r, p in enumerate((300.0, 500.0, 320.0), 1):
            make_run(self.root, 256, "arm64", r, p95=p)
        runs = cmp.load_runs(self.root, "E2")
        row = cmp.summarize(runs, "E2")[0]
        self.assertEqual((row["client_p95"], row["client_p95_min"], row["client_p95_max"]), (320.0, 300.0, 500.0))
        pr = cmp.per_run_rows(runs)
        self.assertEqual(len(pr), 3)
        self.assertEqual(pr[0]["run_id"], runs[0]["run_id"])
        fr = cmp.function_rows(runs, 256)
        self.assertEqual({x["fn"] for x in fr}, {"QueuesFn", "PublicCatalogFn"})
        self.assertEqual(cmp.function_rows(runs, 128), [])

    def test_cli_menulis_csv(self):
        import subprocess
        from pathlib import Path
        for r in (1, 2, 3):
            make_run(self.root, 256, "arm64", r)
            make_run(self.root, 256, "x86_64", r)
        self.e5("m256-arm64"); self.e5("m256-x86_64")
        out = subprocess.run([sys.executable, str(Path(cmp.__file__)), "E2", "--results", self.root, "--functions"],
                             capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stdout + out.stderr)
        self.assertIn("RENTANG", out.stdout)
        self.assertIn("x86_64 vs arm64", out.stdout)
        self.assertTrue((Path(self.root) / "summary-E2.csv").exists() and (Path(self.root) / "runs-E2.csv").exists())


class FixTests(CompareTests):
    def test_memory_string_di_run_json_cocok_dengan_plan_angka(self):
        """Regresi: run.json menyimpan --memory sebagai string, plan.py menulis angka; cek blok lengkap dulu diam-diam tak pernah menyala."""
        make_run(self.root, 256, "arm64", 1, mem_as_str=True)
        plan = [{"memory": 256, "arch": "arm64", "rep": r, "vus": 10} for r in (1, 2, 3)]
        msgs = [m for _, m in self.issues(plan)]
        self.assertTrue(any("BELUM LENGKAP" in m and "[2, 3]" in m for m in msgs), msgs)
        self.assertEqual(cmp.load_runs(self.root, "E2")[0]["memory"], 256)

    def test_metrik_cloudwatch_tidak_lengkap(self):
        make_run(self.root, 256, "arm64", 1, http=0)           # seperti 256/arm64 r1: API Gateway Count = 0 vs k6 2000
        make_run(self.root, 256, "arm64", 2)
        self.e5("m256-arm64")
        bad = [m for lv, m in self.issues() if lv == "GAGAL" and "TIDAK LENGKAP" in m]
        self.assertEqual(len(bad), 1)
        self.assertIn("--refresh", bad[0])

    def test_peringatan_akumulasi_data_menurut_urutan_waktu(self):
        for i in range(8):                                      # RRU/request naik monoton dengan waktu, workload sama
            make_run(self.root, 512, "x86_64", i + 1, rru=5000 + 1200 * i, started=1_000_000 + 1000 * i)
        self.e5("m512-x86_64")
        warn = [m for lv, m in self.issues() if lv == "PERINGATAN" and "URUTAN WAKTU" in m]
        self.assertEqual(len(warn), 1)
        self.assertIn("Spearman=1.00", warn[0])

    def test_tidak_ada_peringatan_akumulasi_bila_stabil(self):
        for i in range(8):
            make_run(self.root, 512, "x86_64", i + 1, rru=5000 + (i % 2) * 40, started=1_000_000 + 1000 * i)
        self.e5("m512-x86_64")
        self.assertFalse([m for _, m in self.issues() if "URUTAN WAKTU" in m])

    def test_pembulatan_angka_signifikan(self):
        self.assertEqual(cmp.sig(0.000187123456), 0.000187123)
        self.assertEqual(cmp.sig(0.0037123456), 0.00371235)
        self.assertEqual(cmp.sig(1286.76123), 1286.76)
        self.assertIsNone(cmp.sig(None))

    def test_biaya_khusus_lambda_tanpa_admin(self):
        import json
        d = make_run(self.root, 512, "x86_64", 1)
        (d / "cost.json").write_text(json.dumps({
            "usd_per_1000_successful_requests": 0.0037, "k6": {"successful": 2000},
            "components_usd": {"lambda_requests": 0.0004, "lambda_duration": 0.0008},
            "per_function": {"QueuesFn": {"usd": 0.0003}, "PublicCatalogFn": {"usd": 0.0002}, "AdminQueuesFn": {"usd": 0.0003}}}))
        row = cmp.summarize(cmp.load_runs(self.root, "E2"), "E2")[0]
        self.assertAlmostEqual(row["lam_ex_admin"], 0.0005 / 2, 8)             # tanpa AdminQueuesFn, per 1.000 request
        self.assertAlmostEqual(row["usd_per_1000"], 0.0037, 8)


class PartialIntegrityTests(CompareTests):
    def test_integritas_parsial_konsisten_dan_tidak(self):
        make_run(self.root, 128, "x86_64", 1, integrity_ok=False, tickets_booked=250, last_issued=250)
        make_run(self.root, 128, "x86_64", 2, integrity_ok=False, tickets_booked=250, last_issued=252)
        self.e5("m128-x86_64")
        iss = self.issues()
        par = [(lv, m) for lv, m in iss if "PARSIAL" in m]
        self.assertEqual(len(par), 2)
        self.assertEqual([lv for lv, _ in par], ["info", "GAGAL"])
        self.assertIn("KONSISTEN", par[0][1])
        self.assertIn("nomor ganda tetap tidak terverifikasi", par[0][1])
        self.assertIn("TIDAK konsisten", par[1][1])
        # kegagalan integritas penuh tetap dilaporkan (parsial bukan pengganti)
        self.assertEqual(sum(1 for lv, m in iss if lv == "GAGAL" and "integritas tidak ok" in m), 2)

    def test_tanpa_data_parsial_tidak_ada_baris_tambahan(self):
        make_run(self.root, 128, "x86_64", 1, integrity_ok=False)
        self.e5("m128-x86_64")
        self.assertFalse([m for _, m in self.issues() if "PARSIAL" in m])

    def test_metrics_incomplete(self):
        import json
        d = make_run(self.root, 256, "arm64", 1, http=0)
        self.assertTrue(c.metrics_incomplete(d))                           # Count=0 vs k6 2000
        d2 = make_run(self.root, 256, "arm64", 2, http=1900)
        self.assertFalse(c.metrics_incomplete(d2))                         # 95% >= ambang 90%
        d3 = make_run(self.root, 256, "arm64", 3, http=1700)
        self.assertTrue(c.metrics_incomplete(d3))                          # 85% < 90%
        (d3 / "metrics.json").unlink()
        self.assertFalse(c.metrics_incomplete(d3))                         # tanpa metrics.json: bukan "tidak lengkap"


class ServiceDateTests(unittest.TestCase):
    def test_tanggal_unik_deterministik_dan_di_masa_depan(self):
        import datetime
        today = datetime.date(2026, 12, 8)
        a = c.unique_service_date("E2-run-a", today)
        self.assertEqual(a, c.unique_service_date("E2-run-a", today))                 # deterministik
        dates = {c.unique_service_date(f"E2-run-{i}", today) for i in range(24)}
        self.assertGreaterEqual(len(dates), 22)                                       # praktis tak bertabrakan antar 24 run
        self.assertTrue(all(today < datetime.date.fromisoformat(x) <= today + datetime.timedelta(days=700) for x in dates))


class CostAllAndE5Tests(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def test_run_all_dan_porsi_biaya(self):
        import json
        from pathlib import Path
        for arch in ("x86_64", "arm64"):
            d = make_run(self.root, 512, arch, 1)
            m = json.loads((d / "metrics.json").read_text())
            m["totals"].update({"lambda_invocations": 2_000_000, "http_api_requests": 1_000_000, "ws_messages": 0,
                                "ddb_rru": 3_000_000, "ddb_wru": 1_000_000, "log_ingest_bytes": 1024 ** 3})
            m["lambda_reports"]["QueuesFn"].update({"billedMsSum": 3_600_000, "initMsSum": 0, "architectures": [arch], "memory_mb": 512})
            m["lambda_reports"]["PublicCatalogFn"].update({"invocations": 0})
            (d / "metrics.json").write_text(json.dumps(m))
        rows = {r["run"]: r for r in cost.run_all(self.root, "E2", PRICES)}
        x86, arm = rows["512/x86_64/r1"], rows["512/arm64/r1"]
        self.assertAlmostEqual(x86["total_usd"] - arm["total_usd"], 3600 * 0.5 * (0.00002 - 0.000016), 6)  # hanya durasi yang berbeda
        self.assertAlmostEqual(sum(x86[k] for k in ("lambda_duration_pct", "lambda_requests_pct", "apigw_pct", "dynamodb_pct", "logs_pct")), 100, delta=0.2)
        self.assertLess(x86["lambda_duration_pct"], 10)                                                      # durasi hanya porsi kecil
        self.assertTrue((Path(self.root) / next(Path(self.root).glob("E2-*")).name / "cost.json").exists())

    def test_run_all_menandai_metrik_tak_lengkap(self):
        import json
        d = make_run(self.root, 512, "x86_64", 1)
        m = json.loads((d / "metrics.json").read_text())
        m["totals"].update({"lambda_invocations": 100, "http_api_requests": 0, "ws_messages": 0, "ddb_rru": 5, "ddb_wru": 3, "log_ingest_bytes": 0})
        m["lambda_reports"]["QueuesFn"].update({"billedMsSum": 1000, "initMsSum": 0, "architectures": ["x86_64"], "memory_mb": 512})
        m["lambda_reports"]["PublicCatalogFn"].update({"invocations": 0})
        (d / "metrics.json").write_text(json.dumps(m))
        rows = cost.run_all(self.root, "E2", PRICES)
        self.assertEqual(rows[0]["suspect"], "!")

    def e5_dir(self, label, public_ok, queues_ok, rep=1):
        import json
        from pathlib import Path
        mk = lambda n, cold: [{"init_ms": 300.0 + i, "duration_ms": cold + i, "billed_ms": 100, "max_used_mb": 90, "e2e_cold_ms": 2000.0,  # noqa: E731
                               "warm_duration_ms": [10.0, 12.0, 11.0]} for i in range(n)]
        d = Path(self.root) / f"E5-{label}-r{rep}-01"
        d.mkdir()
        (d / "e5.json").write_text(json.dumps({"label": label, "functions": {
            "public-catalog": {"raw": mk(public_ok, 1000.0), "skipped": 30 - public_ok},
            "queues": {"raw": mk(queues_ok, 2000.0), "skipped": 30 - queues_ok}}}))

    def test_ringkasan_e5_gagal_total_dan_penalti(self):
        self.e5_dir("m128-x86_64", 0, 30)
        self.e5_dir("m512-arm64", 30, 30)
        rows = {(r["label"], r["function"]): r for r in s5.summarize(s5.load(self.root))}
        bad = rows[("m128-x86_64", "public-catalog")]
        self.assertEqual((bad["ok"], bad["failed"], bad["note"]), (0, 30, "SEMUA GAGAL"))
        good = rows[("m512-arm64", "queues")]
        self.assertEqual(good["success_pct"], 100.0)
        self.assertAlmostEqual(good["penalty_ms"], 2014.0 - 11.0, delta=1.0)   # median cold - median warm
        order = [(r["label"]) for r in s5.summarize(s5.load(self.root))]
        self.assertEqual(order[0], "m128-x86_64")                               # urut menurut memory

    def test_beberapa_folder_label_sama_digabung(self):
        self.e5_dir("m256-arm64", 10, 10, rep=1)
        self.e5_dir("m256-arm64", 10, 10, rep=2)
        r = next(x for x in s5.summarize(s5.load(self.root)) if x["function"] == "queues")
        self.assertEqual((r["ok"], r["failed"]), (20, 40))


class CollectorTests(unittest.TestCase):
    def test_kueri_error_memakai_satu_backslash(self):
        self.assertIn("\\[ERROR\\]", cm.ERRORS_Q)          # regex mengecualikan kurung siku
        self.assertNotIn("\\\\[", cm.ERRORS_Q)             # bukan backslash ganda


    def test_pick_apigw_hindari_hitung_ganda(self):
        api, stage, route = ({"Name": "ApiId", "Value": "x"},), {"Name": "Stage", "Value": "dev"}, {"Name": "Route", "Value": "GET /x"}
        sets = [[api[0]], [api[0], stage], [api[0], stage, route]]
        self.assertEqual(cm.pick_apigw(sets), [[api[0], stage]])
        self.assertEqual(cm.pick_apigw([[api[0]]]), [[api[0]]])

    def test_summarize(self):
        self.assertEqual(cm.summarize("Sum", [1, 2, 3])["sum"], 6)
        self.assertEqual(cm.summarize("Maximum", [1, 9, 3])["max"], 9)
        a = cm.summarize("p95", [10, 30, 20])
        self.assertEqual((a["median_of_minutes"], a["peak_minute"]), (20, 30))
        self.assertEqual(cm.summarize("Sum", []), {"points": 0})


class E3Tests(unittest.TestCase):
    def test_first_seen_memakai_waktu_tiba_dan_syarat(self):
        recs = [{"_rx": 1.0, "v": 1}, {"_rx": 5.0, "v": 2}, {"_rx": 3.0, "v": 2}]
        self.assertEqual(e3.first_seen(recs, 2.0, lambda m: m["v"] == 2), 3.0)   # terurut menurut waktu tiba
        self.assertIsNone(e3.first_seen(recs, 6.0, lambda m: True))
        self.assertEqual(e3.first_seen(recs, 0.0, lambda m: m["v"] == 2), 3.0)

    def test_urutan_status(self):
        self.assertTrue(e3.RANK["COMPLETED"] > e3.RANK["IN_SERVICE"] > e3.RANK["CALLED"] > e3.RANK["CHECKED_IN"])


if __name__ == "__main__":
    unittest.main()
