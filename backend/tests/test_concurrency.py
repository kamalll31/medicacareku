"""Menguji logika service di bawah kontensi (repo in-memory dengan operasi atomik).

Ini memvalidasi urutan operasi, bukan semantik DynamoDB. Verifikasi pada DynamoDB
sungguhan dilakukan oleh scripts/smoke_test.py setelah deploy.
"""
import threading
import unittest

import tests  # noqa: F401
from tests.helpers import make_env
from utils.errors import QuotaFull, DuplicateActiveTicket


class ConcurrencyTests(unittest.TestCase):
    def run_threads(self, fn, n):
        results, errors = [], []
        barrier = threading.Barrier(n)

        def work(i):
            barrier.wait()
            try:
                results.append(fn(i))
            except Exception as e:  # noqa: BLE001
                errors.append(e)

        ts = [threading.Thread(target=work, args=(i,)) for i in range(n)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        return results, errors

    def test_nomor_unik_dan_kuota_tidak_terlampaui(self):
        repo, _, _, q, _, sched = make_env(quota=20)
        sid = sched["scheduleId"]
        results, errors = self.run_threads(
            lambda i: q.create_ticket(sid, f"P{i}", f"0812{i:08d}", f"idem-key-{i:04d}")[0], 60)
        numbers = sorted(v["queueNumber"] for v in results)
        self.assertEqual(numbers, list(range(1, 21)))
        self.assertEqual(len(errors), 40)
        self.assertTrue(all(isinstance(e, QuotaFull) for e in errors))
        self.assertEqual(len(repo.tickets), 20)

    def test_telepon_sama_bersamaan_hanya_satu_tiket(self):
        repo, _, _, q, _, sched = make_env(quota=50)
        sid = sched["scheduleId"]
        results, errors = self.run_threads(
            lambda i: q.create_ticket(sid, "Sama", "081200000001", f"idem-key-{i:04d}")[0], 20)
        self.assertEqual(len(results), 1)
        self.assertTrue(all(isinstance(e, DuplicateActiveTicket) for e in errors))
        self.assertEqual(repo.get_last_numbers([(sid, "2026-12-01")])[(sid, "2026-12-01")], 1)

    def test_request_ulang_bersamaan_dengan_key_sama_satu_tiket(self):
        repo, _, _, q, _, sched = make_env(quota=50)
        sid = sched["scheduleId"]
        results, errors = self.run_threads(
            lambda i: q.create_ticket(sid, "Sama", "081200000001", "idem-key-sama")[0], 20)
        self.assertEqual(len(repo.tickets), 1)
        self.assertEqual({v["queueId"] for v in results}, {next(iter(repo.tickets))})

    def test_call_next_bersamaan_tidak_memanggil_tiket_yang_sama(self):
        repo, _, _, q, _, sched = make_env(quota=50)
        sid = sched["scheduleId"]
        for i in range(10):
            v, _ = q.create_ticket(sid, f"P{i}", f"0812{i:08d}", f"idem-key-{i:04d}")
            q.admin_action(v["queueId"], "check-in", "ADMIN:a")
        results, errors = self.run_threads(lambda i: q.call_next(sid, f"ADMIN:{i}")["queueNumber"], 10)
        self.assertEqual(sorted(results), list(range(1, 11)))
        self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
