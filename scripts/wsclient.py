"""Klien WebSocket minimal (RFC 6455) hanya dengan pustaka standar: ws:// dan wss://."""
import base64
import hashlib
import os
import socket
import ssl
import struct
from urllib.parse import urlsplit

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


class WsHandshakeError(Exception):
    def __init__(self, status, body=""):
        super().__init__(f"handshake gagal: HTTP {status} {body[:120]}")
        self.status, self.body = status, body


class WsClosed(Exception):
    pass


class WsClient:
    def __init__(self, url, timeout=10.0):
        self.url, self.timeout = url, timeout
        self.sock, self._buf = None, b""

    def connect(self):
        u = urlsplit(self.url)
        port = u.port or (443 if u.scheme == "wss" else 80)
        raw = socket.create_connection((u.hostname, port), timeout=self.timeout)
        self.sock = ssl.create_default_context().wrap_socket(raw, server_hostname=u.hostname) if u.scheme == "wss" else raw
        self.sock.settimeout(self.timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        path = (u.path or "/") + ("?" + u.query if u.query else "")
        self.sock.sendall((f"GET {path} HTTP/1.1\r\nHost: {u.netloc}\r\nUpgrade: websocket\r\n"
                           f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = self.sock.recv(4096)
            if not chunk:
                break
            data += chunk
            if len(data) > 65536:
                break
        head, _, rest = data.partition(b"\r\n\r\n")
        lines = head.decode("latin-1").split("\r\n")
        status = int(lines[0].split()[1]) if lines and len(lines[0].split()) > 1 else 0
        headers = {l.split(":", 1)[0].strip().lower(): l.split(":", 1)[1].strip() for l in lines[1:] if ":" in l}
        if status != 101:
            self.close()
            raise WsHandshakeError(status, rest.decode("utf-8", "replace"))
        want = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
        if headers.get("sec-websocket-accept") != want:
            self.close()
            raise WsHandshakeError(101, "Sec-WebSocket-Accept tidak cocok")
        self._buf = rest
        return self

    # ---- I/O -----------------------------------------------------------
    def _read_exact(self, n):
        while len(self._buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise WsClosed("koneksi ditutup server")
            self._buf += chunk
        out, self._buf = self._buf[:n], self._buf[n:]
        return out

    def _send_frame(self, opcode, payload=b""):
        mask = os.urandom(4)
        n = len(payload)
        head = bytes([0x80 | opcode])
        if n < 126:
            head += bytes([0x80 | n])
        elif n < 65536:
            head += bytes([0x80 | 126]) + struct.pack(">H", n)
        else:
            head += bytes([0x80 | 127]) + struct.pack(">Q", n)
        self.sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def _read_frame(self, wait):
        if not self._buf:
            self.sock.settimeout(wait)
            try:
                self._buf = self.sock.recv(65536)
            except socket.timeout:
                return None
            finally:
                self.sock.settimeout(self.timeout)
            if not self._buf:
                raise WsClosed("koneksi ditutup server")
        b0, b1 = self._read_exact(2)
        n = b1 & 0x7F
        if n == 126:
            n = struct.unpack(">H", self._read_exact(2))[0]
        elif n == 127:
            n = struct.unpack(">Q", self._read_exact(8))[0]
        mask = self._read_exact(4) if b1 & 0x80 else None
        payload = self._read_exact(n)
        if mask:
            payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        return bool(b0 & 0x80), b0 & 0x0F, payload

    # ---- API -----------------------------------------------------------
    def send_text(self, text):
        self._send_frame(0x1, text.encode("utf-8"))

    def recv(self, timeout=5.0):
        """Teks pesan berikutnya, atau None bila timeout. Ping dijawab otomatis."""
        msg = bytearray()
        while True:
            frame = self._read_frame(timeout if not msg else self.timeout)
            if frame is None:
                return None
            fin, op, payload = frame
            if op == 0x9:
                self._send_frame(0xA, payload)
            elif op == 0xA:
                continue
            elif op == 0x8:
                raise WsClosed("close frame diterima")
            elif op in (0x0, 0x1):
                msg += payload
                if fin:
                    return msg.decode("utf-8")

    def close(self):
        try:
            if self.sock:
                try:
                    self._send_frame(0x8, b"")
                except OSError:
                    pass
                self.sock.close()
        finally:
            self.sock = None
