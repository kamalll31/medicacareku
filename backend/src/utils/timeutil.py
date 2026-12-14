"""Waktu operasional memakai WIB (UTC+7, Indonesia tidak memakai DST).

Memakai offset tetap, bukan zoneinfo, agar tidak bergantung pada database zona
waktu di runtime Lambda. Tanggal operasional TIDAK boleh dihitung dari UTC
(bagian 7.2 dokumen).
"""
from datetime import date, datetime, timedelta, timezone

WIB = timezone(timedelta(hours=7), "WIB")


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def to_wib(dt: datetime) -> datetime:
    return dt.astimezone(WIB)


def wib_date(dt: datetime) -> str:
    return to_wib(dt).strftime("%Y-%m-%d")


def wib_time(dt: datetime) -> str:
    return to_wib(dt).strftime("%H:%M")


def iso_wib(dt: datetime) -> str:
    return to_wib(dt).isoformat(timespec="seconds")


def epoch(dt: datetime) -> int:
    return int(dt.timestamp())


def parse_date(value: str) -> date:
    return datetime.strptime(value, "%Y-%m-%d").date()


def end_of_day_epoch(date_str: str) -> int:
    """Epoch detik untuk 00:00 WIB hari berikutnya dari date_str."""
    d = parse_date(date_str) + timedelta(days=1)
    return int(datetime(d.year, d.month, d.day, tzinfo=WIB).timestamp())
