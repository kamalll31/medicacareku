"""Lambda authorizer WebSocket ($connect). Token lewat query string:

  pasien:  ?ticket=<token tiket>
  admin :  ?jwt=<access token Cognito>[&scheduleId=SCH-...]   (tanpa scheduleId = semua jadwal)

Query string TIDAK PERNAH dicatat ke log (berisi kredensial).
"""
import logging
import os
import re

from authorization import jwt_rs256
from authorization.admin import ADMIN_GROUP, parse_groups
from handlers import deps
from utils.errors import AppError, Forbidden

logger = logging.getLogger("medicacareku")
ALL_SCHEDULES = "ALL"
_SCHEDULE = re.compile(r"^SCH-[0-9a-f]{8,32}$")


def _policy(principal, effect, method_arn, context=None):
    return {
        "principalId": principal,
        "policyDocument": {"Version": "2012-10-17", "Statement": [
            {"Action": "execute-api:Invoke", "Effect": effect, "Resource": method_arn}]},
        "context": {k: str(v) for k, v in (context or {}).items()},
    }


def authenticate(qs, jwks_loader=jwt_rs256.load_jwks):
    ticket, jwt = qs.get("ticket"), qs.get("jwt")
    if bool(ticket) == bool(jwt):  # harus tepat salah satu
        raise Forbidden("Sertakan tepat satu dari ticket atau jwt")
    if ticket:
        t = deps.queue_service().ticket_from_token(ticket)
        return {"role": "patient", "queueId": t["queueId"], "scheduleId": t["scheduleId"]}
    claims = jwt_rs256.verify_access_token(
        jwt, issuer=os.environ["COGNITO_ISSUER"], client_id=os.environ["COGNITO_CLIENT_ID"], jwks_loader=jwks_loader)
    if ADMIN_GROUP not in parse_groups(claims.get("cognito:groups")):
        raise Forbidden("Akses khusus admin")
    schedule_id = qs.get("scheduleId") or ALL_SCHEDULES
    if schedule_id != ALL_SCHEDULES and not _SCHEDULE.match(schedule_id):
        raise Forbidden("scheduleId tidak valid")
    return {"role": "admin", "scheduleId": schedule_id, "sub": claims.get("sub", "")}


def handler(event, context):
    arn = event.get("methodArn", "*")
    try:
        ctx = authenticate(event.get("queryStringParameters") or {})
        return _policy(ctx.get("sub") or ctx["queueId"], "Allow", arn, ctx)
    except AppError:
        return _policy("anonymous", "Deny", arn)
    except Exception:  # noqa: BLE001
        logger.exception("ws_authorizer_error")  # tanpa event: berisi token
        return _policy("anonymous", "Deny", arn)
