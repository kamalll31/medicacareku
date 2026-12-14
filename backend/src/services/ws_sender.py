"""Pengirim pesan ke koneksi WebSocket lewat API Gateway Management API (boto3)."""
import json
import logging
import os

log = logging.getLogger("medicacareku")


def make_sender(endpoint=None):
    """Mengembalikan fungsi send(connection_id, data) -> "OK" | "GONE" | "ERROR:<kode>"."""
    import boto3
    from botocore.exceptions import ClientError

    client = boto3.client("apigatewaymanagementapi", endpoint_url=endpoint or os.environ["WS_ENDPOINT"])

    def send(connection_id, data: bytes) -> str:
        try:
            client.post_to_connection(ConnectionId=connection_id, Data=data)
            return "OK"
        except ClientError as e:
            code = e.response.get("Error", {}).get("Code", "unknown")
            if code == "GoneException":
                return "GONE"
            log.warning(json.dumps({"event": "ws_send_error", "code": code, "connectionId": connection_id}))
            return f"ERROR:{code}"
        except Exception as e:  # noqa: BLE001
            log.warning(json.dumps({"event": "ws_send_error", "code": type(e).__name__, "connectionId": connection_id}))
            return f"ERROR:{type(e).__name__}"

    return send
