import json
import unittest

import tests  # noqa: F401
from handlers import admin_master, admin_queues, dashboard, deps, public_catalog, queues
from tests.helpers import KEY, event, make_env


def body(resp):
    return json.loads(resp["body"]) if resp["body"] else None


class HandlerTests(unittest.TestCase):
    def setUp(self):
        self.repo, self.clock, self.catalog, self.q, self.doctor, self.sched = make_env(quota=5)
        deps.configure(repo=self.repo, key_loader=lambda: KEY, clock=self.clock)
        self.sid = self.sched["scheduleId"]

    def tearDown(self):
        deps.configure()

    def post_ticket(self, n=1, key=None):
        return queues.handler(event("POST /queues",
                                    {"scheduleId": self.sid, "patientName": "Budi", "patientPhone": f"0812{n:08d}"},
                                    headers={"Idempotency-Key": key or f"idem-key-{n:04d}"}), None)

    def test_health_dan_route_tidak_dikenal(self):
        self.assertEqual(public_catalog.handler(event("GET /health"), None)["statusCode"], 200)
        r = public_catalog.handler(event("GET /nope"), None)
        self.assertEqual((r["statusCode"], body(r)["error"]["code"]), (404, "ROUTE_NOT_FOUND"))

    def test_buat_tiket_201_lalu_replay_200(self):
        r = self.post_ticket(1)
        self.assertEqual(r["statusCode"], 201)
        r2 = self.post_ticket(1)
        self.assertEqual(r2["statusCode"], 200)
        self.assertEqual(body(r)["queueId"], body(r2)["queueId"])

    def test_idempotency_key_wajib_dan_validasi(self):
        r = queues.handler(event("POST /queues", {"scheduleId": self.sid, "patientName": "B", "patientPhone": "081200000001"}), None)
        self.assertEqual((r["statusCode"], body(r)["error"]["code"]), (400, "VALIDATION_ERROR"))
        r = queues.handler(event("POST /queues", {"scheduleId": self.sid, "patientName": "Budi", "patientPhone": "123"},
                                 headers={"idempotency-key": "idem-key-0001"}), None)
        self.assertEqual(r["statusCode"], 400)
        r = queues.handler({**event("POST /queues"), "body": "bukan json"}, None)
        self.assertEqual(r["statusCode"], 400)

    def test_format_telepon_berbeda_dianggap_sama(self):
        self.assertEqual(self.post_ticket(1)["statusCode"], 201)
        r = queues.handler(event("POST /queues", {"scheduleId": self.sid, "patientName": "Budi", "patientPhone": "+62 812-0000-0001"},
                                 headers={"Idempotency-Key": "idem-key-beda1"}), None)
        self.assertEqual((r["statusCode"], body(r)["error"]["code"]), (409, "DUPLICATE_ACTIVE_TICKET"))

    def test_get_tiket_dengan_token_dan_tanpa_token(self):
        created = body(self.post_ticket(1))
        path = {"queueId": created["queueId"]}
        ok = queues.handler(event("GET /queues/{queueId}", path=path,
                                  headers={"X-Ticket-Token": created["ticketToken"]}), None)
        self.assertEqual(ok["statusCode"], 200)
        self.assertIn("patientsAhead", body(ok))
        self.assertEqual(queues.handler(event("GET /queues/{queueId}", path=path), None)["statusCode"], 401)
        bad = queues.handler(event("GET /queues/{queueId}", path=path,
                                   headers={"x-ticket-token": created["queueId"] + ".salah"}), None)
        self.assertEqual(bad["statusCode"], 403)

    def test_endpoint_admin_menolak_non_admin(self):
        for groups in (None, "[]", "[staff]", "[administrator]"):
            r = admin_queues.handler(event("GET /admin/queues", groups=groups), None)
            self.assertEqual(r["statusCode"], 403, groups)
        for rk, h in (("POST /admin/doctors", admin_master.handler), ("GET /admin/dashboard", dashboard.handler)):
            self.assertEqual(h(event(rk, {"name": "x"}, groups="[staff]"), None)["statusCode"], 403)

    def test_alur_admin_lewat_handler(self):
        t = body(self.post_ticket(1))
        qid = t["queueId"]
        for act in ("check-in",):
            r = admin_queues.handler(event(f"POST /admin/queues/{{queueId}}/{act}", path={"queueId": qid}, groups="[admin]"), None)
            self.assertEqual(body(r)["status"], "CHECKED_IN")
        r = admin_queues.handler(event("POST /admin/schedules/{scheduleId}/call-next", path={"scheduleId": self.sid}, groups="[admin]"), None)
        self.assertEqual(body(r)["status"], "CALLED")
        r = admin_queues.handler(event("POST /admin/queues/{queueId}/complete", path={"queueId": qid}, groups="[admin]"), None)
        self.assertEqual((r["statusCode"], body(r)["error"]["code"]), (409, "INVALID_TRANSITION"))
        d = dashboard.handler(event("GET /admin/dashboard", query={"date": "2026-12-01"}, groups="[admin]"), None)
        self.assertEqual(body(d)["totalCheckedIn"], 1)

    def test_daftar_admin_dengan_scheduleid(self):
        self.post_ticket(1); self.post_ticket(2)
        r = admin_queues.handler(event("GET /admin/queues", query={"scheduleId": self.sid}, groups="[admin]"), None)
        self.assertEqual(r["statusCode"], 200)
        self.assertEqual(sorted(i["queueNumber"] for i in body(r)["items"]), [1, 2])
        bad = admin_queues.handler(event("GET /admin/queues", query={"scheduleId": "x"}, groups="[admin]"), None)
        self.assertEqual(bad["statusCode"], 400)

    def test_admin_membuat_dokter_dan_jadwal(self):
        r = admin_master.handler(event("POST /admin/doctors", {"name": "dr. Baru", "serviceCategory": "GIGI"}, groups="[admin]"), None)
        self.assertEqual(r["statusCode"], 201)
        did = body(r)["doctorId"]
        r = admin_master.handler(event("POST /admin/schedules", {
            "doctorId": did, "serviceDate": "2026-12-05", "startTime": "08:00", "endTime": "12:00", "quota": 30}, groups="[admin]"), None)
        self.assertEqual((r["statusCode"], body(r)["remainingQuota"]), (201, 30))
        r = public_catalog.handler(event("GET /schedules", query={"doctorId": did}), None)
        self.assertEqual(len(body(r)["items"]), 1)
        r = public_catalog.handler(event("GET /doctors", query={"category": "GIGI"}), None)
        self.assertEqual([d["name"] for d in body(r)["items"]], ["dr. Baru"])
        r = admin_master.handler(event("DELETE /admin/doctors/{doctorId}", path={"doctorId": did}, groups="[admin]"), None)
        self.assertFalse(body(r)["isActive"])
        r = public_catalog.handler(event("GET /doctors", query={"category": "GIGI"}), None)
        self.assertEqual(body(r)["items"], [])

    def test_kuota_penuh_409(self):
        for n in range(1, 6):
            self.assertEqual(self.post_ticket(n)["statusCode"], 201)
        r = self.post_ticket(6)
        self.assertEqual((r["statusCode"], body(r)["error"]["code"]), (409, "QUOTA_FULL"))
        p = public_catalog.handler(event("GET /schedules/{scheduleId}/progress", path={"scheduleId": self.sid}), None)
        self.assertEqual(body(p)["lastIssuedNumber"], 5)


if __name__ == "__main__":
    unittest.main()
