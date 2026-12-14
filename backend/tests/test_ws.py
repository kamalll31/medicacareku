import json
import os
import unittest

import tests  # noqa: F401
from handlers import deps, stream_broadcaster, ws_authorizer, ws_connection
from tests.helpers import KEY, make_env
from utils.ddb_json import from_image

ARN = "arn:aws:execute-api:ap-southeast-2:123456789012:abc123/dev/$connect"
PH = lambda n: f"0812{n:08d}"  # noqa: E731


def av(v):
    if isinstance(v, bool):
        return {"BOOL": v}
    if v is None:
        return {"NULL": True}
    if isinstance(v, (int, float)):
        return {"N": str(v)}
    if isinstance(v, str):
        return {"S": v}
    if isinstance(v, list):
        return {"L": [av(x) for x in v]}
    return {"M": {k: av(x) for k, x in v.items()}}


def image(item):
    return {k: av(v) for k, v in item.items()}


def record(name, old, new, ts=1796087700):
    d = {"ApproximateCreationDateTime": ts}
    if new is not None:
        d["NewImage"] = image(new)
    if old is not None:
        d["OldImage"] = image(old)
    return {"eventName": name, "dynamodb": d}


class Sender:
    def __init__(self, gone=()):
        self.sent, self.gone = [], set(gone)

    def __call__(self, cid, data):
        if cid in self.gone:
            return "GONE"
        self.sent.append((cid, json.loads(data)))
        return "OK"

    def to(self, cid):
        return [m for c, m in self.sent if c == cid]


class WsBase(unittest.TestCase):
    def setUp(self):
        self.repo, self.clock, self.catalog, self.q, self.doctor, self.sched = make_env(quota=10)
        self.sid = self.sched["scheduleId"]
        self.sender = Sender()
        deps.configure(repo=self.repo, key_loader=lambda: KEY, clock=self.clock, sender=self.sender)
        os.environ["COGNITO_ISSUER"] = "https://cognito-idp.ap-southeast-2.amazonaws.com/pool"
        os.environ["COGNITO_CLIENT_ID"] = "client-1"
        self.t1 = self.q.create_ticket(self.sid, "Rahasia Satu", PH(1), "idem-key-0001")[0]
        self.t2 = self.q.create_ticket(self.sid, "Rahasia Dua", PH(2), "idem-key-0002")[0]

    def tearDown(self):
        deps.configure()

    def connect(self, cid, role, schedule_id, queue_id=None):
        item = {"connectionId": cid, "role": role, "scheduleId": schedule_id}
        if queue_id:
            item["queueId"] = queue_id
        self.repo.put_connection(item)


class AuthorizerTests(WsBase):
    def call(self, qs):
        return ws_authorizer.handler({"queryStringParameters": qs, "methodArn": ARN}, None)

    def test_ticket_valid(self):
        r = self.call({"ticket": self.t1["ticketToken"]})
        self.assertEqual(r["policyDocument"]["Statement"][0]["Effect"], "Allow")
        self.assertEqual(r["context"], {"role": "patient", "queueId": self.t1["queueId"], "scheduleId": self.sid})
        self.assertEqual(r["policyDocument"]["Statement"][0]["Resource"], ARN)

    def test_ditolak(self):
        bad = [{}, {"ticket": ""}, {"ticket": "Q-x.salah"}, {"ticket": self.t1["queueId"]},
               {"ticket": self.t1["ticketToken"], "jwt": "a.b.c"},  # keduanya sekaligus
               {"jwt": "bukan.jwt.valid"}, {"jwt": "x"}]
        for qs in bad:
            with self.subTest(qs=qs):
                self.assertEqual(self.call(qs)["policyDocument"]["Statement"][0]["Effect"], "Deny")

    def test_admin_scope_jadwal(self):
        claims = {"sub": "u-9", "cognito:groups": "[admin]"}
        from authorization import jwt_rs256
        orig = jwt_rs256.verify_access_token
        jwt_rs256.verify_access_token = lambda tok, **kw: claims
        try:
            ctx = ws_authorizer.authenticate({"jwt": "x"})
            self.assertEqual(ctx, {"role": "admin", "scheduleId": "ALL", "sub": "u-9"})
            ctx = ws_authorizer.authenticate({"jwt": "x", "scheduleId": self.sid})
            self.assertEqual(ctx["scheduleId"], self.sid)
            from utils.errors import Forbidden
            with self.assertRaises(Forbidden):
                ws_authorizer.authenticate({"jwt": "x", "scheduleId": "' OR 1=1"})
            claims["cognito:groups"] = "[staff]"
            with self.assertRaises(Forbidden):
                ws_authorizer.authenticate({"jwt": "x"})
        finally:
            jwt_rs256.verify_access_token = orig


class ConnectionTests(WsBase):
    def test_connect_disconnect(self):
        ev = {"requestContext": {"routeKey": "$connect", "connectionId": "c1",
                                 "authorizer": {"role": "patient", "queueId": "Q-1", "scheduleId": self.sid}}}
        self.assertEqual(ws_connection.handler(ev, None)["statusCode"], 200)
        c = self.repo.connections["c1"]
        self.assertEqual((c["role"], c["queueId"], c["scheduleId"]), ("patient", "Q-1", self.sid))
        self.assertGreater(c["ttl"], c["connectedAt"])
        ws_connection.handler({"requestContext": {"routeKey": "$disconnect", "connectionId": "c1"}}, None)
        self.assertNotIn("c1", self.repo.connections)
        self.assertEqual(ws_connection.handler({"requestContext": {"routeKey": "$default", "connectionId": "c1"}}, None)["statusCode"], 200)


class BroadcasterTests(WsBase):
    def setUp(self):
        super().setUp()
        self.connect("pA", "patient", self.sid, self.t1["queueId"])
        self.connect("pB", "patient", self.sid, self.t2["queueId"])
        self.connect("adm", "admin", self.sid)
        self.connect("admAll", "admin", "ALL")
        self.connect("other", "patient", "SCH-lain", "Q-lain")

    def changes(self, action, queue_id):
        old = self.repo.get_ticket(queue_id)
        self.q.admin_action(queue_id, action, "ADMIN:a")
        return record("MODIFY", old, self.repo.get_ticket(queue_id))

    def run_batch(self, records):
        return stream_broadcaster.handler({"Records": records}, None)

    def test_perubahan_status_hanya_ke_pemilik_dan_admin(self):
        self.run_batch([self.changes("check-in", self.t1["queueId"])])
        self.assertEqual([m["event"] for m in self.sender.to("pA")], ["queue.updated", "schedule.progress"])
        self.assertEqual([m["event"] for m in self.sender.to("pB")], ["schedule.progress"])  # bukan tiketnya
        self.assertEqual({m["event"] for m in self.sender.to("adm")}, {"queue.updated", "schedule.progress"})
        self.assertEqual({m["event"] for m in self.sender.to("admAll")}, {"queue.updated", "schedule.progress"})
        self.assertEqual(self.sender.to("other"), [])  # jadwal lain tidak menerima apa pun
        upd = self.sender.to("pA")[0]
        self.assertEqual((upd["queueNumber"], upd["status"]), (1, "CHECKED_IN"))
        self.assertIn("emittedAt", upd)
        self.assertEqual(upd["changedAt"], 1796087700000)

    def test_progress_berisi_angka_terbaru(self):
        self.run_batch([self.changes("check-in", self.t1["queueId"])])
        self.sender.sent.clear()
        self.q.admin_action(self.t2["queueId"], "check-in", "ADMIN:a")
        called = self.changes("call", self.t1["queueId"])
        self.run_batch([called])
        prog = [m for m in self.sender.to("pB") if m["event"] == "schedule.progress"][0]
        self.assertEqual((prog["currentNumber"], prog["waitingCount"]), (1, 1))

    def test_batch_banyak_progress_dihitung_sekali_per_jadwal(self):
        r1 = self.changes("check-in", self.t1["queueId"])
        r2 = self.changes("check-in", self.t2["queueId"])
        stats = self.run_batch([r1, r2])
        for cid in ("pA", "pB", "adm"):
            self.assertEqual(sum(1 for m in self.sender.to(cid) if m["event"] == "schedule.progress"), 1, cid)
        self.assertEqual(stats["records"], 2)

    def test_insert_booked_hanya_ke_admin_tanpa_progress(self):
        rec = record("INSERT", None, self.repo.get_ticket(self.t1["queueId"]))
        self.run_batch([rec])
        self.assertEqual([m["event"] for m in self.sender.to("adm")], ["queue.created"])
        self.assertEqual(self.sender.to("pA") + self.sender.to("pB") + self.sender.to("other"), [])

    def test_walk_in_memicu_progress(self):
        v, _ = self.q.create_ticket(self.sid, "Walk", None, source="WALKIN", actor="ADMIN:a")
        self.run_batch([record("INSERT", None, self.repo.get_ticket(v["queueId"]))])
        self.assertEqual({m["event"] for m in self.sender.to("adm")}, {"queue.created", "schedule.progress"})
        self.assertEqual([m["event"] for m in self.sender.to("pA")], ["schedule.progress"])

    def test_remove_dan_perubahan_tanpa_status_diabaikan(self):
        t = self.repo.get_ticket(self.t1["queueId"])
        same = dict(t, patientName="Nama Lain")
        stats = self.run_batch([record("REMOVE", t, None), record("MODIFY", t, same)])
        self.assertEqual((stats["messages"], self.sender.sent), (0, []))

    def test_koneksi_gone_dihapus(self):
        self.sender.gone = {"pA"}
        stats = self.run_batch([self.changes("check-in", self.t1["queueId"])])
        self.assertNotIn("pA", self.repo.connections)
        self.assertIn("pB", self.repo.connections)
        self.assertEqual(stats["gone"], 1)  # jumlah KONEKSI yang hilang; sisa pesan ke pA tidak dikirim

    def test_tanpa_data_pribadi(self):
        self.run_batch([self.changes("check-in", self.t1["queueId"]), self.changes("check-in", self.t2["queueId"])])
        blob = json.dumps(self.sender.sent)
        for secret in ("Rahasia", PH(1), PH(2), "patientName", "patientPhone", "phoneHash"):
            self.assertNotIn(secret, blob)

    def test_urutan_per_koneksi_terjaga_walau_pengiriman_paralel(self):
        import time as _t

        class SlowFirst(Sender):  # pesan pertama tiap koneksi sengaja lambat: bila paralel, urutan akan terbalik
            def __init__(self):
                super().__init__()
                self.count = {}

            def __call__(self, cid, data):
                n = self.count[cid] = self.count.get(cid, 0) + 1
                if n == 1:
                    _t.sleep(0.05)
                return super().__call__(cid, data)

        self.sender = SlowFirst()
        deps.configure(repo=self.repo, key_loader=lambda: KEY, clock=self.clock, sender=self.sender)
        r1 = self.changes("check-in", self.t1["queueId"])
        r2 = self.changes("call", self.t1["queueId"])
        self.run_batch([r1, r2])
        got = [(m["event"], m.get("status"), m.get("seq")) for m in self.sender.to("pA")]
        self.assertEqual(got, [("queue.updated", "CHECKED_IN", 2), ("queue.updated", "CALLED", 3),
                               ("schedule.progress", None, None)])

    def test_seq_naik_monotonik_dan_emittedat_dicap_saat_kirim(self):
        self.run_batch([self.changes("check-in", self.t1["queueId"]), self.changes("call", self.t1["queueId"])])
        upd = [m for m in self.sender.to("pA") if m["event"] == "queue.updated"]
        self.assertEqual([m["seq"] for m in upd], [2, 3])
        self.assertTrue(all(isinstance(m["emittedAt"], int) for m in self.sender.to("pA")))

    def test_kode_error_pengiriman_dihitung(self):
        class Flaky(Sender):
            def __call__(self, cid, data):
                return "ERROR:LimitExceededException" if cid == "pB" else super().__call__(cid, data)
        deps.configure(repo=self.repo, key_loader=lambda: KEY, clock=self.clock, sender=Flaky())
        stats = self.run_batch([self.changes("check-in", self.t1["queueId"])])
        self.assertEqual(stats["errors"], 1)  # pB hanya menerima schedule.progress
        self.assertEqual(stats["errorCodes"], {"LimitExceededException": 1})
        self.assertIn("pB", self.repo.connections)  # error bukan GONE: koneksi dipertahankan

    def test_lag_stream_dilaporkan(self):
        from services.broadcast_service import Broadcaster
        b = Broadcaster(self.repo, deps.queue_service(), self.sender, now_ms=lambda: 1796087700000 + 700)
        stats = b.handle_records([self.changes("check-in", self.t1["queueId"])])  # changedAt = 1796087700 s
        self.assertEqual(stats["lagMs"], 700)

    def test_tanpa_koneksi_tidak_error(self):
        self.repo.connections.clear()
        stats = self.run_batch([self.changes("check-in", self.t1["queueId"])])
        self.assertEqual(stats["messages"], 0)


class DdbJsonTests(unittest.TestCase):
    def test_roundtrip(self):
        item = {"s": "x", "n": 5, "f": 1.5, "b": True, "z": None, "l": [1, "a"], "m": {"k": {"j": 2}}}
        self.assertEqual(from_image(image(item)), item)
        self.assertIsNone(from_image(None))


if __name__ == "__main__":
    unittest.main()
