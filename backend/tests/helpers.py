import json
from datetime import datetime, timedelta, timezone

from repositories.memory import MemoryRepository
from services.catalog_service import CatalogService
from services.queue_service import QueueService
from utils.config import Config

KEY = b"test-key-not-for-production"


class FakeClock:
    def __init__(self, iso="2026-12-01T03:00:00+00:00"):  # 10:00 WIB
        self.now = datetime.fromisoformat(iso)

    def __call__(self):
        return self.now

    def advance(self, **kw):
        self.now += timedelta(**kw)


def make_env(iso="2026-12-01T03:00:00+00:00", quota=5, date="2026-12-01"):
    clock = FakeClock(iso)
    repo = MemoryRepository()
    cfg = Config(avg_service_minutes=10, ticket_retention_days=90)
    catalog = CatalogService(repo, clock=clock, cfg=cfg)
    queues = QueueService(repo, key_loader=lambda: KEY, clock=clock, cfg=cfg)
    doctor = catalog.create_doctor({"name": "dr. Sintetis", "serviceCategory": "UMUM"})
    sched = catalog.create_schedule({"doctorId": doctor["doctorId"], "serviceDate": date,
                                     "startTime": "09:00", "endTime": "15:00", "quota": quota})
    return repo, clock, catalog, queues, doctor, sched


def event(route_key, body=None, headers=None, path=None, query=None, groups=None, sub="u-1"):
    claims = {"sub": sub}
    if groups is not None:
        claims["cognito:groups"] = groups
    return {
        "routeKey": route_key, "headers": headers or {}, "pathParameters": path or {},
        "queryStringParameters": query or {}, "body": json.dumps(body) if body is not None else None,
        "requestContext": {"requestId": "req-1", "authorizer": {"jwt": {"claims": claims}}},
    }
