import os
from dataclasses import dataclass, field


def _int(name, default):
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


@dataclass
class Config:
    avg_service_minutes: int = field(default_factory=lambda: _int("AVG_SERVICE_MINUTES", 10))
    ticket_retention_days: int = field(default_factory=lambda: _int("TICKET_RETENTION_DAYS", 90))
    idem_lock_seconds: int = 30
    idem_ttl_seconds: int = 3600
