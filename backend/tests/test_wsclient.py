import base64
import hashlib
import os
import re
import socket
import struct
import sys
import threading
import unittest

import tests  # noqa: F401

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
from wsclient import GUID, WsClient, WsClosed, WsHandshakeError  # noqa: E402


def serve(handler):
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)

    def run():
        conn, _ = srv.accept()
        try:
            handler(conn)
        finally:
            conn.close()
            srv.close()

    threading.Thread(target=run, daemon=True).start()
    return srv.getsockname()[1]


def read_request(conn):
    data = b""
    while b"\r\n\r\n" not in data:
        data += conn.recv(1024)
    return data.decode()


def accept(conn):
    req = read_request(conn)
    key = re.search(r"Sec-WebSocket-Key: (.+)\r\n", req).group(1).strip()
    acc = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
    conn.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                  f"Sec-WebSocket-Accept: {acc}\r\n\r\n").encode())
    return req


def frame(op, payload=b"", fin=True):
    n = len(payload)
    head = bytes([(0x80 if fin else 0) | op])
    head += bytes([n]) if n < 126 else bytes([126]) + struct.pack(">H", n)
    return head + payload


def read_masked(conn):
    def exact(n):
        d = b""
        while len(d) < n:
            d += conn.recv(n - len(d))
        return d
    b0, b1 = exact(2)
    n = b1 & 0x7F
    assert b1 & 0x80, "frame klien harus bermask"
    mask = exact(4)
    p = exact(n)
    return b0 & 0x0F, bytes(b ^ mask[i % 4] for i, b in enumerate(p))


class WsClientTests(unittest.TestCase):
    def test_handshake_ping_fragmen_echo_close(self):
        got = {}

        def srv(conn):
            got["req"] = accept(conn)
            conn.sendall(frame(1, b'{"event":"hello"}'))
            conn.sendall(frame(9, b"p"))                       # ping -> klien harus pong
            got["pong"] = read_masked(conn)
            conn.sendall(frame(1, b"hel", fin=False) + frame(0, b"lo"))  # pesan terfragmentasi
            got["echo_in"] = read_masked(conn)
            conn.sendall(frame(1, got["echo_in"][1] * 2))
            conn.sendall(frame(8, b""))

        port = serve(srv)
        c = WsClient(f"ws://127.0.0.1:{port}/dev?ticket=abc&x=1", timeout=3).connect()
        self.assertEqual(c.recv(2), '{"event":"hello"}')
        self.assertIn("GET /dev?ticket=abc&x=1 HTTP/1.1", got["req"])  # server sudah menyimpan request
        self.assertEqual(c.recv(2), "hello")  # server baru mengirim "hello" setelah menerima pong
        self.assertEqual(got["pong"], (0xA, b"p"))
        c.send_text("ké")
        self.assertEqual(c.recv(2), "kéké")  # echo diterima setelah server menyimpan frame klien
        self.assertEqual(got["echo_in"], (1, "ké".encode()))
        with self.assertRaises(WsClosed):
            c.recv(2)

    def test_timeout_mengembalikan_none(self):
        def srv(conn):
            accept(conn)
            threading.Event().wait(1.0)
        port = serve(srv)
        c = WsClient(f"ws://127.0.0.1:{port}/", timeout=3).connect()
        self.assertIsNone(c.recv(0.2))
        c.close()

    def test_handshake_ditolak(self):
        def srv(conn):
            read_request(conn)
            body = b'{"message":"Forbidden"}'
            conn.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: %d\r\n\r\n" % len(body) + body)
        port = serve(srv)
        with self.assertRaises(WsHandshakeError) as cm:
            WsClient(f"ws://127.0.0.1:{port}/", timeout=3).connect()
        self.assertEqual(cm.exception.status, 403)
        self.assertIn("Forbidden", cm.exception.body)

    def test_accept_salah_ditolak(self):
        def srv(conn):
            read_request(conn)
            conn.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                         b"Sec-WebSocket-Accept: salah\r\n\r\n")
        port = serve(srv)
        with self.assertRaises(WsHandshakeError):
            WsClient(f"ws://127.0.0.1:{port}/", timeout=3).connect()


if __name__ == "__main__":
    unittest.main()
