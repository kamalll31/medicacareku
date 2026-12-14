"""Pembangunan dependensi secara lambat (sekali per execution environment)."""
from services.catalog_service import CatalogService
from services.broadcast_service import Broadcaster
from services.dashboard_service import DashboardService
from services.queue_service import QueueService

_repo = _queue = _catalog = _dashboard = _broadcaster = None
_sender_override = None


def configure(repo=None, key_loader=None, clock=None, sender=None):
    """Untuk pengujian: ganti repository/kunci/jam, lalu reset instance."""
    global _repo, _queue, _catalog, _dashboard, _broadcaster, _sender_override
    _repo = repo
    _queue = _catalog = _dashboard = _broadcaster = None
    _sender_override = sender
    kw = {}
    if key_loader:
        kw["key_loader"] = key_loader
    if clock:
        kw["clock"] = clock
    _overrides.clear()
    _overrides.update(kw)


_overrides = {}


def repo():
    global _repo
    if _repo is None:
        from repositories.dynamo import DynamoRepository  # impor lambat: boto3 tidak dibutuhkan saat pengujian
        _repo = DynamoRepository()
    return _repo


def queue_service():
    global _queue
    if _queue is None:
        _queue = QueueService(repo(), **_overrides)
    return _queue


def catalog_service():
    global _catalog
    if _catalog is None:
        _catalog = CatalogService(repo(), **({"clock": _overrides["clock"]} if "clock" in _overrides else {}))
    return _catalog


def dashboard_service():
    global _dashboard
    if _dashboard is None:
        _dashboard = DashboardService(repo())
    return _dashboard


def broadcaster():
    global _broadcaster
    if _broadcaster is None:
        sender = _sender_override
        if sender is None:
            from services.ws_sender import make_sender
            sender = make_sender()
        _broadcaster = Broadcaster(repo(), queue_service(), sender)
    return _broadcaster
