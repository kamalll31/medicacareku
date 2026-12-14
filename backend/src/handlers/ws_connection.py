"""Route $connect / $disconnect / $default WebSocket (satu fungsi, dispatch lewat routeKey)."""
import json
import logging
import time

from handlers import deps

logger = logging.getLogger("medicacareku")
CONNECTION_TTL_SECONDS = 3 * 3600  # koneksi WebSocket maksimal 2 jam; sisakan margin


def handler(event, context):
    rc = event.get("requestContext") or {}
    route, cid = rc.get("routeKey"), rc.get("connectionId")
    repo = deps.repo()
    if route == "$connect":
        a = rc.get("authorizer") or {}
        item = {"connectionId": cid, "role": a.get("role", "patient"), "scheduleId": a["scheduleId"],
                "connectedAt": int(time.time()), "ttl": int(time.time()) + CONNECTION_TTL_SECONDS}
        if a.get("queueId"):
            item["queueId"] = a["queueId"]
        repo.put_connection(item)
        logger.info(json.dumps({"event": "ws_connect", "role": item["role"], "connectionId": cid}))
    elif route == "$disconnect":
        repo.delete_connection(cid)
        logger.info(json.dumps({"event": "ws_disconnect", "connectionId": cid}))
    # $default: pesan klien (mis. ping) diabaikan; tetap dihitung sebagai pesan oleh API Gateway
    return {"statusCode": 200}
