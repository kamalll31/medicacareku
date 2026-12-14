import unittest
from datetime import datetime, timezone

import tests  # noqa: F401  (menambah src ke sys.path)
from authorization import token as tok
from authorization.admin import parse_groups
from schemas import validators as v
from utils.errors import Forbidden, ValidationError
from utils.timeutil import end_of_day_epoch, wib_date

KEY = b"k"


class TimeTests(unittest.TestCase):
    def test_tanggal_wib_bukan_utc(self):
        # 17:30 UTC tanggal 1 = 00:30 WIB tanggal 2
        dt = datetime(2026, 12, 1, 17, 30, tzinfo=timezone.utc)
        self.assertEqual(wib_date(dt), "2026-12-02")
        # 16:59 UTC masih tanggal 1 WIB (23:59)
        self.assertEqual(wib_date(datetime(2026, 12, 1, 16, 59, tzinfo=timezone.utc)), "2026-12-01")

    def test_end_of_day_epoch(self):
        # 2026-12-02 00:00 WIB = 2026-12-01 17:00 UTC
        self.assertEqual(end_of_day_epoch("2026-12-01"),
                         int(datetime(2026, 12, 1, 17, 0, tzinfo=timezone.utc).timestamp()))


class TokenTests(unittest.TestCase):
    def test_sign_verify(self):
        t = tok.sign_ticket(KEY, "Q-1", "SCH-1")
        tok.verify_ticket(KEY, t, "Q-1", "SCH-1")
        self.assertEqual(tok.queue_id_from_token(t), "Q-1")

    def test_tampered_or_wrong_schedule(self):
        t = tok.sign_ticket(KEY, "Q-1", "SCH-1")
        with self.assertRaises(Forbidden):
            tok.verify_ticket(KEY, t, "Q-1", "SCH-2")
        with self.assertRaises(Forbidden):
            tok.verify_ticket(KEY, t[:-2] + "xx", "Q-1", "SCH-1")
        with self.assertRaises(Forbidden):
            tok.verify_ticket(b"lain", t, "Q-1", "SCH-1")

    def test_malformed(self):
        for bad in ("", "abc", "a.b.c", None):
            with self.assertRaises(Forbidden):
                tok.queue_id_from_token(bad)

    def test_phone_hash_stabil_dan_berkunci(self):
        self.assertEqual(tok.hash_phone(KEY, "081234567890"), tok.hash_phone(KEY, "081234567890"))
        self.assertNotEqual(tok.hash_phone(KEY, "081234567890"), tok.hash_phone(b"x", "081234567890"))


class ValidatorTests(unittest.TestCase):
    def test_phone(self):
        for raw in ("081234567890", "+62 812-3456-7890", "6281234567890"):
            self.assertEqual(v.normalize_phone(raw), "081234567890")
        for bad in ("12345", "0212345678", "08abc", "", None):
            with self.assertRaises(ValidationError):
                v.normalize_phone(bad)
        self.assertIsNone(v.normalize_phone(None, required=False))

    def test_mask(self):
        self.assertEqual(v.mask_phone("081234567890"), "0812*****890")

    def test_name(self):
        self.assertEqual(v.clean_text("  Budi   Santoso ", "n", 2, 100), "Budi Santoso")
        with self.assertRaises(ValidationError):
            v.clean_text("a\x00b", "n", 1, 10)
        with self.assertRaises(ValidationError):
            v.clean_text("x" * 101, "n", 1, 100)

    def test_idempotency_key(self):
        self.assertEqual(v.idempotency_key("abcdefgh-1234"), "abcdefgh-1234")
        for bad in (None, "", "pendek", "ada spasi di sini", "x" * 200):
            with self.assertRaises(ValidationError):
                v.idempotency_key(bad)

    def test_schedule_body(self):
        ok = {"doctorId": "DOC-1", "serviceDate": "2026-12-03", "startTime": "09:00", "endTime": "12:00", "quota": 20}
        self.assertEqual(v.schedule_body(ok)["quota"], 20)
        for patch in ({"endTime": "08:00"}, {"quota": 0}, {"quota": True}, {"serviceDate": "2026-13-40"},
                      {"startTime": "9:00"}):
            with self.assertRaises(ValidationError):
                v.schedule_body({**ok, **patch})


class GroupTests(unittest.TestCase):
    def test_parse_groups(self):
        self.assertEqual(parse_groups("[admin]"), ["admin"])
        self.assertEqual(parse_groups("[admin other]"), ["admin", "other"])
        self.assertEqual(parse_groups("admin,other"), ["admin", "other"])
        self.assertEqual(parse_groups(["admin"]), ["admin"])
        self.assertEqual(parse_groups(None), [])
        self.assertNotIn("admin", parse_groups("[administrator]"))


if __name__ == "__main__":
    unittest.main()
