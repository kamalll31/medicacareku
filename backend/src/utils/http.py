"""Adapter event API Gateway HTTP API (payload v2) <-> aplikasi."""
import base64
import json
import logging
import time
from decimal import Decimal

from utils.errors import AppError, NotFound, ValidationError

logger = logging.getLogger("medicacareku")
logger.setLevel(logging.INFO)

MAX_BODY_BYTES = 16 * 1024


def _default(o):
    if isinstance(o, Decimal):
        return int(o) if o == o.to_integral_value() else float(o)
    if isinstance(o, set):
        return sorted(o)
    raise TypeError(f"Tidak dapat diserialisasi: {type(o)}")


def response(status, body=None):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": "" if body is None else json.dumps(body, default=_default, ensure_ascii=False),
    }


class Request:
    def __init__(self, event):
        self.event = event
        rc = event.get("requestContext") or {}
        self.route_key = event.get("routeKey", "")
        self.path_params = event.get("pathParameters") or {}
        self.query = event.get("queryStringParameters") or {}
        self.headers = {str(k).lower(): v for k, v in (event.get("headers") or {}).items()}
        self.claims = (((rc.get("authorizer") or {}).get("jwt")) or {}).get("claims") or {}
        self.request_id = rc.get("requestId", "")

    def json(self):
        raw = self.event.get("body")
        if not raw:
            raise ValidationError("Body JSON wajib diisi")
        if self.event.get("isBase64Encoded"):
            raw = base64.b64decode(raw).decode("utf-8", "replace")
        if len(raw.encode("utf-8")) > MAX_BODY_BYTES:
            raise ValidationError("Body terlalu besar")
        try:
            data = json.loads(raw)
        except ValueError:
            raise ValidationError("Body bukan JSON yang valid")
        if not isinstance(data, dict):
            raise ValidationError("Body harus berupa objek JSON")
        return data


def make_handler(routes):
    """routes: dict routeKey -> fungsi(Request) -> body | (status, body)."""

    def handler(event, context):
        started = time.time()
        status = 500
        try:
            req = Request(event)
            fn = routes.get(req.route_key)
            if fn is None:
                raise NotFound("Route tidak ditemukan", code="ROUTE_NOT_FOUND")
            result = fn(req)
            status, body = result if isinstance(result, tuple) else (200, result)
            return response(status, body)
        except AppError as e:
            status = e.status
            err = {"code": e.code, "message": e.message}
            if e.details:
                err["details"] = e.details
            return response(status, {"error": err})
        except Exception:  # noqa: BLE001
            logger.exception("unhandled_error")
            status = 500
            return response(500, {"error": {"code": "INTERNAL_ERROR", "message": "Terjadi kesalahan server"}})
        finally:
            # Log terstruktur tanpa PII, token, atau query string.
            logger.info(json.dumps({
                "route": event.get("routeKey"),
                "status": status,
                "ms": int((time.time() - started) * 1000),
                "requestId": (event.get("requestContext") or {}).get("requestId"),
            }))

    return handler
