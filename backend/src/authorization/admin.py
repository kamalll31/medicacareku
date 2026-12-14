import re

from utils.errors import Forbidden

ADMIN_GROUP = "admin"


def parse_groups(value):
    """API Gateway HTTP API menyajikan klaim array sebagai string, mis. "[admin other]"."""
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return [str(v) for v in value]
    s = str(value).strip()
    if s.startswith("[") and s.endswith("]"):
        s = s[1:-1]
    return [p for p in re.split(r"[\s,]+", s) if p]


def require_admin(req) -> str:
    """Pemeriksaan ulang di backend (defense in depth); mengembalikan actor untuk riwayat status."""
    groups = parse_groups(req.claims.get("cognito:groups"))
    if ADMIN_GROUP not in groups:
        raise Forbidden("Akses khusus admin", code="ADMIN_REQUIRED")
    return f"ADMIN:{req.claims.get('sub', 'unknown')}"
