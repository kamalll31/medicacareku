"""Smoke test real-time (WebSocket) terhadap stack yang sudah dideploy. Hanya pustaka standar.

  python scripts/ws_smoke_test.py --api <ApiUrl> --ws <WebSocketUrl> --admin-token <ACCESS_TOKEN>

Skenario: dua pasien dan satu admin terhubung; admin check-in, call-next, start, complete, walk-in.
Memeriksa siapa menerima pesan apa, penolakan koneksi tidak sah, dan tidak adanya data pribadi di pesan.

Pengukuran: setiap klien punya thread pembaca yang MENCAP waktu saat pesan benar-benar tiba (_rx). Pemeriksaan
tidak bergantung pada urutan pesan dan tidak membuang pesan. Latency = _rx - waktu aksi admin dikirim
(satu mesin, satu jam). "lag server" = emittedAt - changedAt dari isi pesan (resolusi changedAt ~1 detik).
"""
import argparse
import json
import statistics
import sys
import threading
import time
import uuid
from datetime import datetime, timedelta

import smoke_test as st
from wsclient import WsClient, WsClosed, WsHandshakeError

LATENCIES = []


class Listener(threading.Thread):
    def __init__(self, url, name):
        super().__init__(daemon=True)
        self.client = WsClient(url, timeout=15).connect()
        self.name, self.inbox, self.lock, self.stop_flag = name, [], threading.Lock(), False
        self.start()

    def run(self):
        while not self.stop_flag:
            try:
                raw = self.client.recv(0.3)
            except (WsClosed, OSError):
                return
            if raw is None:
                continue
            m = json.loads(raw)
            m["_rx"] = time.time()  # waktu tiba yang sebenarnya, bukan waktu dibaca pemeriksa
            with self.lock:
                self.inbox.append(m)

    def wait_for(self, pred, since, timeout):
        end = time.time() + timeout
        while True:
            with self.lock:
                hit = next((m for m in self.inbox if m["_rx"] >= since and pred(m)), None)
            if hit or time.time() >= end:
                return hit
            time.sleep(0.02)

    def messages(self, since=0.0):
        with self.lock:
            return [m for m in self.inbox if m["_rx"] >= since]

    def brief(self, since=0.0):
        return [(m["event"], m.get("status"), m.get("currentNumber")) for m in self.messages(since)]

    def close(self):
        self.stop_flag = True
        self.join(2)
        self.client.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", required=True)
    ap.add_argument("--ws", required=True, help="wss://<id>.execute-api.<region>.amazonaws.com/<stage>")
    ap.add_argument("--admin-token", required=True)
    ap.add_argument("--timeout", type=float, default=15.0, help="batas tunggu per pesan (detik)")
    a = ap.parse_args()
    base, ws, T = a.api.rstrip("/"), a.ws.rstrip("/"), a.timeout
    adm = {"authorization": "Bearer " + a.admin_token}
    check = st.check

    # ---- data uji ----------------------------------------------------------------
    s, b = st.call_retry(base, "POST", "/admin/doctors", {"name": "dr. WS Test", "serviceCategory": "UMUM"}, adm)
    check("admin membuat dokter", s == 201, (s, b))
    if s != 201:
        sys.exit("Tidak bisa lanjut: cek token admin dan group 'admin'.")
    tomorrow = (datetime.now(st.WIB) + timedelta(days=1)).strftime("%Y-%m-%d")
    s, b = st.call_retry(base, "POST", "/admin/schedules", {"doctorId": b["doctorId"], "serviceDate": tomorrow,
                                                           "startTime": "09:00", "endTime": "15:00", "quota": 20}, adm)
    sid = b["scheduleId"]
    names, phones, tickets = ["Pasien WS Satu", "Pasien WS Dua"], [st.rand_phone(), st.rand_phone()], []
    for n, p in zip(names, phones):
        s, t = st.call_retry(base, "POST", "/queues", {"scheduleId": sid, "patientName": n, "patientPhone": p},
                             {"idempotency-key": "ws-" + uuid.uuid4().hex})
        check(f"tiket {n}", s == 201, (s, t))
        tickets.append(t)
    A, B = tickets

    # ---- koneksi tidak sah harus ditolak ---------------------------------------
    for label, qs in (("tanpa kredensial", ""), ("token tiket salah", "?ticket=Q-x.salah"),
                      ("jwt palsu", "?jwt=aaa.bbb.ccc"),
                      ("dua kredensial sekaligus", f"?ticket={A['ticketToken']}&jwt=aaa.bbb.ccc")):
        try:
            WsClient(ws + qs, timeout=15).connect().close()
            check(f"koneksi {label} ditolak", False, "koneksi diterima")
        except WsHandshakeError as e:
            check(f"koneksi {label} ditolak (401/403)", e.status in (401, 403), e.status)

    # ---- koneksi sah ----------------------------------------------------------------
    try:
        ca = Listener(f"{ws}?ticket={A['ticketToken']}", "A")
        cb = Listener(f"{ws}?ticket={B['ticketToken']}", "B")
        cm = Listener(f"{ws}?jwt={a.admin_token}&scheduleId={sid}", "ADM")
    except WsHandshakeError as e:
        check("koneksi sah diterima", False, e)
        sys.exit("Koneksi sah ditolak: cek authorizer, izin Lambda, dan COGNITO_* env.")
    check("pasien A, pasien B, dan admin terhubung", True)

    def act(path, body=None):
        t0 = time.time()
        s, r = st.call_retry(base, "POST", path, body, adm)
        return t0, s, r

    def got(listener, pred, t0, label):
        m = listener.wait_for(pred, t0, T)
        if m:
            LATENCIES.append((label, int((m["_rx"] - t0) * 1000)))
        return m

    is_upd = lambda q, status=None: (lambda m: m["event"] == "queue.updated" and m["queueId"] == q  # noqa: E731
                                     and (status is None or m["status"] == status))
    is_prog = lambda cur=None: (lambda m: m["event"] == "schedule.progress"  # noqa: E731
                                and (cur is None or m["currentNumber"] == cur))

    # ---- check-in A ------------------------------------------------------------------
    t0, s, _ = act(f"/admin/queues/{A['queueId']}/check-in")
    check("admin check-in A", s == 200, s)
    m = got(ca, is_upd(A["queueId"], "CHECKED_IN"), t0, "A queue.updated")
    check("A menerima queue.updated CHECKED_IN", bool(m), ca.brief(t0))
    m = got(ca, is_prog(), t0, "A schedule.progress")
    check("A menerima schedule.progress", bool(m), ca.brief(t0))
    m = got(cb, is_prog(), t0, "B schedule.progress")
    check("B menerima schedule.progress (jadwal sama)", bool(m), cb.brief(t0))
    m = got(cm, is_upd(A["queueId"]), t0, "ADM queue.updated")
    check("admin menerima queue.updated", bool(m), cm.brief(t0))
    time.sleep(2)  # beri waktu bila ada pengiriman keliru
    check("B TIDAK menerima queue.updated milik A", not cb.wait_for(is_upd(A["queueId"]), t0, 0))

    t0, s, _ = act(f"/admin/queues/{B['queueId']}/check-in")
    check("admin check-in B", s == 200, s)
    check("B menerima queue.updated miliknya", bool(got(cb, is_upd(B["queueId"], "CHECKED_IN"), t0, "B queue.updated")), cb.brief(t0))

    # ---- call-next: A dipanggil ------------------------------------------------------
    t0, s, b = act(f"/admin/schedules/{sid}/call-next")
    check("call-next memanggil A", s == 200 and b["queueId"] == A["queueId"], (s, b))
    m = got(ca, is_upd(A["queueId"], "CALLED"), t0, "A CALLED")
    check("A menerima pesan dipanggil", bool(m) and "dipanggil" in m.get("message", ""), ca.brief(t0))
    m = got(cb, is_prog(A["queueNumber"]), t0, "B progress")
    check("B melihat nomor yang sedang dipanggil", bool(m), cb.brief(t0))
    check("progress waitingCount mencerminkan B yang menunggu", bool(m) and m["waitingCount"] == 1, m)

    # ---- selesaikan, lalu walk-in ----------------------------------------------------
    seqs = []
    for action, want in (("start", "IN_SERVICE"), ("complete", "COMPLETED")):
        t0, s, _ = act(f"/admin/queues/{A['queueId']}/{action}")
        m = got(ca, is_upd(A["queueId"], want), t0, f"A {want}")
        check(f"A menerima status {want}", s == 200 and bool(m), (s, ca.brief(t0)))
    seqs = [m["seq"] for m in ca.messages() if m["event"] == "queue.updated"]
    check("seq pesan queue.updated naik monotonik (urutan terjaga)", seqs == sorted(seqs) and len(set(seqs)) == len(seqs), seqs)
    t0, s, w = act("/admin/queues/walk-in", {"scheduleId": sid, "patientName": "Walk In WS"})
    m = cm.wait_for(lambda m: m["event"] == "queue.created" and m["queueId"] == w.get("queueId"), t0, T)
    check("admin menerima queue.created untuk walk-in", s == 201 and bool(m), (s, cm.brief(t0)))

    # ---- privasi -----------------------------------------------------------------------
    blob = json.dumps([m for c in (ca, cb, cm) for m in c.messages()])
    leaked = [x for x in names + phones + ["Walk In WS", "patientName", "patientPhone"] if x in blob]
    check("tidak ada nama/telepon pasien di pesan WebSocket", not leaked, leaked)

    lag = [m["emittedAt"] - m["changedAt"] for c in (ca, cb, cm) for m in c.messages()
           if "changedAt" in m and "emittedAt" in m]
    for c in (ca, cb, cm):
        c.close()
    if LATENCIES:
        print("\nLatency aksi admin -> pesan TIBA di klien (ms):")
        for name, ms in LATENCIES:
            print(f"  {name:<22}{ms:>7}")
        vals = [ms for _, ms in LATENCIES]
        print(f"  median={int(statistics.median(vals))}  maks={max(vals)}")
    if lag:
        print(f"\nLag server (emittedAt - changedAt; resolusi ~1 s): median={int(statistics.median(lag))} ms, maks={max(lag)} ms")
    passed = sum(st.results)
    print(f"\n{passed}/{len(st.results)} pemeriksaan lulus")
    sys.exit(0 if passed == len(st.results) else 1)


if __name__ == "__main__":
    main()
