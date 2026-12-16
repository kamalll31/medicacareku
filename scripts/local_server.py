"""Emulator API lokal: menjalankan handler Lambda dengan repository in-memory.

Untuk pengembangan dan menguji scripts/smoke_test.py tanpa AWS. BUKAN pengganti
pengujian terhadap API Gateway/DynamoDB sungguhan.

  python scripts/local_server.py [port]
Admin HTTP : Authorization: Bearer local-admin
Admin WS   : ws://127.0.0.1:<port>?jwt=local-admin[&scheduleId=SCH-...]
Pasien WS  : ws://127.0.0.1:<port>?ticket=<ticketToken>
Perubahan tabel tiket diteruskan ke broadcaster seperti DynamoDB Streams (asinkron, dibatch).
"""
import base64
import hashlib
import importlib
import json
import os
import queue
import re
import struct
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "backend", "src"))
os.environ.setdefault("TICKET_HMAC_KEY", "kunci-lokal-bukan-untuk-produksi")

os.environ.setdefault("COGNITO_ISSUER", "https://cognito-idp.local/pool")
os.environ.setdefault("COGNITO_CLIENT_ID", "local-client")

from authorization import jwt_rs256  # noqa: E402
from handlers import deps, ws_authorizer, ws_connection  # noqa: E402
from repositories.memory import MemoryRepository  # noqa: E402
from utils.errors import Unauthorized  # noqa: E402

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

CORS_HEADERS = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, POST, PATCH, DELETE, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Ticket-Token, Idempotency-Key",
}


def _verify_local(token, **kw):  # pengganti verifikasi RS256: hanya token "local-admin"
    if token == "local-admin":
        return {"sub": "local-admin", "cognito:groups": "[admin]"}
    raise Unauthorized("Token tidak valid")


jwt_rs256.verify_access_token = _verify_local


def to_av(v):
    if isinstance(v, bool):
        return {"BOOL": v}
    if v is None:
        return {"NULL": True}
    if isinstance(v, (int, float)):
        return {"N": str(v)}
    if isinstance(v, str):
        return {"S": v}
    if isinstance(v, list):
        return {"L": [to_av(x) for x in v]}
    return {"M": {k: to_av(x) for k, x in v.items()}}


STREAM = queue.Queue()


class StreamingRepo(MemoryRepository):
    """Meniru DynamoDB Streams pada tabel Queues: setiap tulis tiket menghasilkan record."""

    def put_ticket(self, t):
        super().put_ticket(t)
        new = self.get_ticket(t["queueId"])
        STREAM.put({"eventName": "INSERT", "dynamodb": {
            "ApproximateCreationDateTime": time.time(), "NewImage": {k: to_av(v) for k, v in new.items()}}})

    def transition(self, ticket, allowed_from, to_status, fields, history_entry):
        old = self.get_ticket(ticket["queueId"])
        new = super().transition(ticket, allowed_from, to_status, fields, history_entry)
        STREAM.put({"eventName": "MODIFY", "dynamodb": {
            "ApproximateCreationDateTime": time.time(),
            "OldImage": {k: to_av(v) for k, v in old.items()}, "NewImage": {k: to_av(v) for k, v in new.items()}}})
        return new


CONNS = {}  # connectionId -> (socket, lock)


def ws_frame(opcode, payload=b""):
    n = len(payload)
    head = bytes([0x80 | opcode])
    head += bytes([n]) if n < 126 else bytes([126]) + struct.pack(">H", n)
    return head + payload


def ws_sender(connection_id, data):
    entry = CONNS.get(connection_id)
    if not entry:
        return "GONE"
    sock, lock = entry
    try:
        with lock:
            sock.sendall(ws_frame(1, data))
        return "OK"
    except OSError:
        return "GONE"


def stream_worker():
    while True:
        batch = [STREAM.get()]
        time.sleep(0.02)  # jendela batching kecil, seperti Lambda event source mapping
        while len(batch) < 25 and not STREAM.empty():
            batch.append(STREAM.get())
        try:
            deps.broadcaster().handle_records(batch)
        except Exception as e:  # noqa: BLE001
            print("broadcaster error:", e)


deps.configure(repo=StreamingRepo(), sender=ws_sender)
threading.Thread(target=stream_worker, daemon=True).start()

ROUTES = []  # (method, regex, route_key, handler)
for name in ("public_catalog", "queues", "admin_queues", "admin_master", "dashboard"):
    mod = importlib.import_module("handlers." + name)
    table = next(c.cell_contents for c in mod.handler.__closure__ if isinstance(c.cell_contents, dict))
    for rk in table:
        method, path = rk.split(" ", 1)
        rx = re.compile("^" + re.sub(r"\{(\w+)\}", r"(?P<\1>[^/]+)", path) + "$")
        ROUTES.append((method, rx, rk, mod.handler, path.count("{")))
# route statis (walk-in) harus menang atas rute berparameter
ROUTES.sort(key=lambda r: r[4])


def read_exact(rfile, n):
    data = b""
    while len(data) < n:
        chunk = rfile.read(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


class Handler(BaseHTTPRequestHandler):
    def _serve(self):
        u = urlsplit(self.path)
        length = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(length).decode() if length else None
        auth = self.headers.get("authorization", "")
        for method, rx, rk, fn, _ in ROUTES:
            m = rx.match(u.path)
            if method == self.command and m:
                is_admin_route = "/admin/" in rk
                if is_admin_route and not auth.startswith("Bearer "):
                    return self._send(401, {"message": "Unauthorized"})
                claims = {"sub": "local-admin", "cognito:groups": "[admin]"} if auth == "Bearer local-admin" else {"sub": "x"}
                event = {
                    "routeKey": rk, "pathParameters": m.groupdict() or None,
                    "queryStringParameters": dict(parse_qsl(u.query)) or None,
                    "headers": {k.lower(): v for k, v in self.headers.items()}, "body": raw,
                    "requestContext": {"requestId": "local", "authorizer": {"jwt": {"claims": claims}} if is_admin_route else {}},
                }
                resp = fn(event, None)
                return self._send(resp["statusCode"], json.loads(resp["body"]) if resp["body"] else None)
        self._send(404, {"message": "Not Found"})

    def _send(self, status, body):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        for k, v in CORS_HEADERS.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def do_OPTIONS(self):
        self.send_response(204)
        for k, v in CORS_HEADERS.items():
            self.send_header(k, v)
        self.send_header("Access-Control-Max-Age", "86400")
        self.end_headers()

    def do_GET(self):
        if self.headers.get("upgrade", "").lower() == "websocket":
            return self._websocket()
        return self._serve()

    do_POST = do_PATCH = do_DELETE = _serve

    def _websocket(self):
        qs = dict(parse_qsl(urlsplit(self.path).query))
        decision = ws_authorizer.handler({"queryStringParameters": qs, "methodArn": "arn:local"}, None)
        if decision["policyDocument"]["Statement"][0]["Effect"] != "Allow":
            return self._send(403, {"message": "Forbidden"})
        cid = uuid.uuid4().hex[:12]
        ws_connection.handler({"requestContext": {"routeKey": "$connect", "connectionId": cid,
                                                   "authorizer": decision["context"]}}, None)
        accept = base64.b64encode(hashlib.sha1((self.headers["sec-websocket-key"] + GUID).encode()).digest()).decode()
        self.wfile.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        self.wfile.flush()
        CONNS[cid] = (self.connection, threading.Lock())
        try:
            while True:
                b0, b1 = read_exact(self.rfile, 2)
                n = b1 & 0x7F
                if n == 126:
                    n = struct.unpack(">H", read_exact(self.rfile, 2))[0]
                mask = read_exact(self.rfile, 4)
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(read_exact(self.rfile, n)))
                op = b0 & 0x0F
                if op == 8:
                    break
                if op == 9:
                    with CONNS[cid][1]:
                        self.connection.sendall(ws_frame(10, payload))
                elif op == 1:
                    ws_connection.handler({"requestContext": {"routeKey": "$default", "connectionId": cid}}, None)
        except (EOFError, OSError):
            pass
        finally:
            CONNS.pop(cid, None)
            ws_connection.handler({"requestContext": {"routeKey": "$disconnect", "connectionId": cid}}, None)
            self.close_connection = True

    def log_message(self, *a):
        pass

    def finish(self):
        try:
            super().finish()
        except OSError:
            pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    print(f"Emulator lokal di http://127.0.0.1:{port}  (admin: Authorization: Bearer local-admin)")
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()