"""Kunci turunan untuk indeks tabel Queues (dipakai bersama oleh repo DynamoDB dan in-memory)."""

ACTIVE = ("BOOKED", "CHECKED_IN", "CALLED", "IN_SERVICE")
STATUSES = ("BOOKED", "CHECKED_IN", "CALLED", "IN_SERVICE", "COMPLETED", "SKIPPED", "CANCELLED")


def schedule_status(schedule_id, status):
    """HASH GSI schedule-status-index; RANGE = queueNumber."""
    return f"{schedule_id}#{status}"


def status_number(status, number):
    """RANGE GSI date-status-index; HASH = queueDate."""
    return f"{status}#{int(number):06d}"


def apply(ticket):
    ticket["scheduleStatus"] = schedule_status(ticket["scheduleId"], ticket["status"])
    ticket["statusNumber"] = status_number(ticket["status"], ticket["queueNumber"])
    return ticket
