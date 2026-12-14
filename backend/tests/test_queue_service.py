import unittest

import tests  # noqa: F401
from tests.helpers import make_env
from utils.errors import (DuplicateActiveTicket, Forbidden, IdempotencyInProgress, IdempotencyKeyReuse,
                          InvalidTransition, NotFound, QuotaFull, Unauthorized, Conflict)

PH = "081234567890"


def phone(n):
    return f"0812{n:08d}"


class CreateTicketTests(unittest.TestCase):
    def setUp(self):
        self.repo, self.clock, self.catalog, self.q, self.doctor, self.sched = make_env(quota=3)
        self.sid = self.sched["scheduleId"]

    def test_nomor_berurutan_dan_status_awal(self):
        v1, c1 = self.q.create_ticket(self.sid, "A", phone(1), "idem-key-0001")
        v2, _ = self.q.create_ticket(self.sid, "B", phone(2), "idem-key-0002")
        self.assertTrue(c1)
        self.assertEqual((v1["queueNumber"], v2["queueNumber"]), (1, 2))
        self.assertEqual(v1["status"], "BOOKED")
        self.assertIn("ticketToken", v1)
        self.assertEqual(v1["patientPhone"], "0812*****001")

    def test_kuota_penuh_dan_kunci_telepon_dilepas(self):
        for i in range(3):
            self.q.create_ticket(self.sid, "P", phone(i), f"idem-key-100{i}")
        with self.assertRaises(QuotaFull):
            self.q.create_ticket(self.sid, "X", phone(99), "idem-key-1999")
        # kunci telepon untuk request yang gagal tidak boleh tertinggal (hanya 3 tiket sukses)
        self.assertEqual(sum(1 for k in self.repo.control if k.startswith("PHONE#")), 3)
        # key idempotency gagal dibatalkan sehingga request bisa diulang
        self.assertNotIn("IDEM#idem-key-1999", self.repo.control)

    def test_satu_tiket_aktif_per_telepon(self):
        self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        with self.assertRaises(DuplicateActiveTicket):
            self.q.create_ticket(self.sid, "A2", PH, "idem-key-0002")
        # nomor tidak terbuang oleh request duplikat
        v, _ = self.q.create_ticket(self.sid, "B", phone(5), "idem-key-0003")
        self.assertEqual(v["queueNumber"], 2)

    def test_idempotent_replay(self):
        v1, c1 = self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        v2, c2 = self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        self.assertTrue(c1)
        self.assertFalse(c2)
        self.assertEqual(v1["queueId"], v2["queueId"])
        self.assertEqual(v1["ticketToken"], v2["ticketToken"])
        self.assertEqual(len(self.repo.tickets), 1)

    def test_idempotency_in_progress_dan_ambil_alih(self):
        self.repo.idem_begin("idem-key-0009", self._fp(PH), 1_000_000_000, 30, 2_000_000_000)
        # jam sekarang (2026) jauh setelah lockedUntil -> diambil alih
        v, created = self.q.create_ticket(self.sid, "A", PH, "idem-key-0009")
        self.assertTrue(created)
        # masih terkunci dan belum kedaluwarsa -> sedang diproses
        from utils.timeutil import epoch
        self.repo.control["IDEM#idem-key-0010"] = {"idemState": "IN_PROGRESS", "fingerprint": self._fp(phone(2)),
                                                   "lockedUntil": epoch(self.clock()) + 20, "ttl": 0}
        with self.assertRaises(IdempotencyInProgress):
            self.q.create_ticket(self.sid, "B", phone(2), "idem-key-0010")

    def _fp(self, p):
        import hashlib
        return hashlib.sha256(f"{self.sid}|{p}".encode()).hexdigest()

    def test_key_dipakai_untuk_request_berbeda(self):
        self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        with self.assertRaises(IdempotencyKeyReuse):
            self.q.create_ticket(self.sid, "B", phone(7), "idem-key-0001")

    def test_gagal_tulis_tiket_melepas_kunci_dan_mencatat_gap(self):
        self.repo.fail_next_put_ticket = True
        with self.assertRaises(RuntimeError):
            self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        self.assertEqual(sum(1 for k in self.repo.control if k.startswith("PHONE#")), 0)
        self.assertNotIn("IDEM#idem-key-0001", self.repo.control)
        v, _ = self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")  # bisa diulang
        self.assertEqual(v["queueNumber"], 2)  # nomor 1 hilang = gap, tidak dipakai ulang

    def test_jadwal_tidak_ada_ditutup_lewat_berakhir(self):
        with self.assertRaises(NotFound):
            self.q.create_ticket("SCH-xxxx", "A", PH, "idem-key-0001")
        self.catalog.update_schedule(self.sid, {"status": "CLOSED"})
        with self.assertRaises(Conflict) as cm:
            self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        self.assertEqual(cm.exception.code, "SCHEDULE_CLOSED")
        self.catalog.update_schedule(self.sid, {"status": "OPEN"})
        self.clock.advance(hours=5, minutes=1)  # 15:01 WIB, jadwal berakhir 15:00
        with self.assertRaises(Conflict) as cm:
            self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        self.assertEqual(cm.exception.code, "SCHEDULE_ENDED")
        self.clock.advance(days=1)
        with self.assertRaises(Conflict) as cm:
            self.q.create_ticket(self.sid, "A", PH, "idem-key-0001")
        self.assertEqual(cm.exception.code, "SCHEDULE_PAST")

    def test_tanggal_operasional_wib_menjelang_tengah_malam(self):
        # 16:30 UTC 1 Des = 23:30 WIB 1 Des -> jadwal 1 Des belum "lewat" menurut tanggal, tapi jamnya berakhir
        repo, clock, catalog, q, _, sched = make_env(iso="2026-12-01T16:30:00+00:00", date="2026-12-02")
        v, _ = q.create_ticket(sched["scheduleId"], "A", PH, "idem-key-0001")  # jadwal 2 Des, hari ini 1 Des WIB
        self.assertEqual(v["queueDate"], "2026-12-02")
        # 17:30 UTC = 00:30 WIB 2 Des: jadwal 2 Des adalah hari ini dan jam 09:00-15:00 belum berakhir
        clock.advance(hours=1)
        v2, _ = q.create_ticket(sched["scheduleId"], "B", phone(2), "idem-key-0002")
        self.assertEqual(v2["queueNumber"], 2)


class FlowTests(unittest.TestCase):
    def setUp(self):
        self.repo, self.clock, self.catalog, self.q, self.doctor, self.sched = make_env(quota=10)
        self.sid = self.sched["scheduleId"]
        self.tix = [self.q.create_ticket(self.sid, f"P{i}", phone(i), f"idem-key-00{i:02d}")[0] for i in range(1, 4)]

    def test_alur_penuh_dan_riwayat(self):
        qid = self.tix[0]["queueId"]
        self.q.admin_action(qid, "check-in", "ADMIN:a")
        v = self.q.call_next(self.sid, "ADMIN:a")
        self.assertEqual((v["queueId"], v["status"]), (qid, "CALLED"))
        self.q.admin_action(qid, "start", "ADMIN:a")
        v = self.q.admin_action(qid, "complete", "ADMIN:a")
        self.assertEqual(v["status"], "COMPLETED")
        hist = [h["status"] for h in self.repo.tickets[qid]["statusHistory"]]
        self.assertEqual(hist, ["BOOKED", "CHECKED_IN", "CALLED", "IN_SERVICE", "COMPLETED"])
        # kunci telepon dilepas setelah selesai -> boleh ambil tiket lagi
        v2, _ = self.q.create_ticket(self.sid, "P1 lagi", phone(1), "idem-key-9001")
        self.assertEqual(v2["queueNumber"], 4)

    def test_transisi_tidak_valid_ditolak(self):
        qid = self.tix[0]["queueId"]
        for action in ("call", "start", "complete", "skip"):
            with self.assertRaises(InvalidTransition):
                self.q.admin_action(qid, action, "ADMIN:a")
        self.q.admin_action(qid, "check-in", "ADMIN:a")
        with self.assertRaises(InvalidTransition):
            self.q.admin_action(qid, "check-in", "ADMIN:a")  # double check-in

    def test_call_next_berurutan_dan_kosong(self):
        with self.assertRaises(NotFound) as cm:
            self.q.call_next(self.sid, "ADMIN:a")
        self.assertEqual(cm.exception.code, "NO_WAITING")
        for t in reversed(self.tix):  # check-in tidak berurutan
            self.q.admin_action(t["queueId"], "check-in", "ADMIN:a")
        got = [self.q.call_next(self.sid, "ADMIN:a")["queueNumber"] for _ in range(3)]
        self.assertEqual(got, [1, 2, 3])

    def test_skip_lalu_panggil_ulang(self):
        qid = self.tix[0]["queueId"]
        self.q.admin_action(qid, "check-in", "ADMIN:a")
        self.q.admin_action(qid, "call", "ADMIN:a")
        self.assertEqual(self.q.admin_action(qid, "skip", "ADMIN:a")["status"], "SKIPPED")
        self.assertEqual(self.q.admin_action(qid, "call", "ADMIN:a")["status"], "CALLED")

    def test_walk_in_langsung_checked_in_tanpa_telepon(self):
        v, _ = self.q.create_ticket(self.sid, "Walk In", None, source="WALKIN", actor="ADMIN:a")
        self.assertEqual(v["status"], "CHECKED_IN")
        self.assertIsNotNone(v["checkedInAt"])
        self.assertEqual(self.q.call_next(self.sid, "ADMIN:a")["queueId"], v["queueId"])

    def test_posisi_dan_estimasi(self):
        t3 = self.tix[2]
        v = self.q.get_for_patient(t3["queueId"], t3["ticketToken"])
        self.assertEqual(v["patientsAhead"], 2)
        self.assertEqual(v["estimatedWaitMinutes"], 20)
        self.q.admin_action(self.tix[0]["queueId"], "cancel", "ADMIN:a")
        v = self.q.get_for_patient(t3["queueId"], t3["ticketToken"])
        self.assertEqual(v["patientsAhead"], 1)

    def test_progress(self):
        for t in self.tix[:2]:
            self.q.admin_action(t["queueId"], "check-in", "ADMIN:a")
        p = self.q.progress(self.sid)
        self.assertEqual((p["currentNumber"], p["waitingCount"], p["lastIssuedNumber"]), (0, 2, 3))
        self.q.call_next(self.sid, "ADMIN:a")
        p = self.q.progress(self.sid)
        self.assertEqual((p["currentNumber"], p["waitingCount"]), (1, 1))

    def test_pasien_tidak_bisa_mengakses_tiket_lain(self):
        a, b = self.tix[0], self.tix[1]
        with self.assertRaises(Forbidden):
            self.q.get_for_patient(a["queueId"], b["ticketToken"])
        with self.assertRaises(Forbidden):
            self.q.cancel_for_patient(a["queueId"], b["ticketToken"])
        with self.assertRaises(Unauthorized):
            self.q.get_for_patient(a["queueId"], None)
        with self.assertRaises(Forbidden):  # tiket tidak ada tidak dibedakan dari token salah
            self.q.get_for_patient("Q-tidakada", "Q-tidakada.abc")

    def test_pasien_membatalkan_sendiri_hanya_sebelum_dipanggil(self):
        a = self.tix[0]
        v = self.q.cancel_for_patient(a["queueId"], a["ticketToken"])
        self.assertEqual(v["status"], "CANCELLED")
        b = self.tix[1]
        self.q.admin_action(b["queueId"], "check-in", "ADMIN:a")
        self.q.call_next(self.sid, "ADMIN:a")
        with self.assertRaises(InvalidTransition):
            self.q.cancel_for_patient(b["queueId"], b["ticketToken"])

    def test_daftar_admin_per_jadwal_tidak_ikut_jadwal_lain(self):
        other = self.catalog.create_schedule({"doctorId": self.doctor["doctorId"], "serviceDate": "2026-12-01",
                                              "startTime": "09:00", "endTime": "15:00", "quota": 5})
        self.q.create_ticket(other["scheduleId"], "Lain", phone(99), "idem-key-8888")
        self.q.admin_action(self.tix[0]["queueId"], "check-in", "ADMIN:a")
        items = self.q.list_for_admin("2026-12-01", schedule_id=self.sid)
        self.assertEqual(sorted(i["queueNumber"] for i in items), [1, 2, 3])
        self.assertTrue(all(i["scheduleId"] == self.sid for i in items))
        self.assertEqual(len(self.q.list_for_admin("2026-12-01")), 4)                    # per tanggal: semua jadwal
        only = self.q.list_for_admin("2026-12-01", status="CHECKED_IN", schedule_id=self.sid)
        self.assertEqual([i["queueNumber"] for i in only], [1])

    def test_daftar_admin_dan_dashboard(self):
        from services.dashboard_service import DashboardService
        self.q.admin_action(self.tix[0]["queueId"], "check-in", "ADMIN:a")
        self.q.admin_action(self.tix[1]["queueId"], "cancel", "ADMIN:a")
        items = self.q.list_for_admin("2026-12-01")
        self.assertEqual([i["queueNumber"] for i in items], [1, 2, 3])
        self.assertEqual(items[0]["patientPhone"], phone(1))  # admin melihat nomor lengkap
        self.assertEqual(len(self.q.list_for_admin("2026-12-01", status="CANCELLED")), 1)
        d = DashboardService(self.repo).summary("2026-12-01")
        self.assertEqual((d["totalIssued"], d["totalCheckedIn"]), (3, 1))
        self.assertEqual(d["byStatus"]["CANCELLED"], 1)
        self.assertEqual(d["byDoctor"][0]["doctorName"], "dr. Sintetis")


if __name__ == "__main__":
    unittest.main()
