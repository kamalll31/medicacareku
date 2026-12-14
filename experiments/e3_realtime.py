"""E3 (RQ3): pembaruan real-time lewat WebSocket vs polling HTTP. Hanya pustaka standar.

  python experiments/e3_realtime.py --mode ws     --clients 20 --api <ApiUrl> --ws <WebSocketUrl> --admin-token <token>
  python experiments/e3_realtime.py --mode poll5  --clients 20 --api <ApiUrl> --admin-token <token>
  python experiments/e3_realtime.py --mode poll10 --clients 50 --api <ApiUrl> --admin-token <token>

Skenario: N pasien (tiket CHECKED_IN) terhubung/polling. Admin menjalankan `--cycles` siklus; tiap siklus pada pasien
berikutnya: call-next -> (gap) -> start -> (gap) -> complete -> (gap). Semua jam di satu mesin, jadi selisih waktu valid.

Diukur (milidetik, dari saat aksi admin dikirim sampai klien MENGETAHUI perubahan):
  progress_call : klien mana pun melihat nomor yang dipanggil (schedule.progress / poll progress)
  owner_ticket  : pemilik tiket melihat status tiketnya berubah (CALLED / IN_SERVICE / COMPLETED)
"Mengetahui" = pesan/respons pertama dengan keadaan >= keadaan baru (urutan status), sehingga polling yang melewati
keadaan antara tetap dihitung. Yang tak teramati sampai akhir dihitung `missed`.
Polling meniru aplikasi biasa: tiap tick 2 request per klien (progress jadwal + tiket sendiri).
Juga dicatat: jumlah request/pesan dan menit koneksi untuk model biaya (bagian 18.7).
"""
import argparse
import csv
import json
import random
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common as c  # noqa: E402
from wsclient import WsClient, WsClosed  # noqa: E402

RANK = {"BOOKED": 0, "CHECKED_IN": 1, "CALLED": 2, "IN_SERVICE": 3, "COMPLETED": 4}
AFTER = {"call-next": "CALLED", "start": "IN_SERVICE", "complete": "COMPLETED"}


class WsListener(threading.Thread):
    def __init__(self, url):
        super().__init__(daemon=True)
        self.client = WsClient(url, timeout=15).connect()
        self.t_open, self.t_close = time.time(), None
        self.inbox, self.lock, self.stop_flag = [], threading.Lock(), False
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
            m["_rx"] = time.time()
            with self.lock:
                self.inbox.append(m)

    def close(self):
        self.stop_flag = True
        self.join(2)
        self.t_close = time.time()
        self.client.close()


class Poller(threading.Thread):
    def __init__(self, api, sid, ticket, interval, offset):
        super().__init__(daemon=True)
        self.api, self.sid, self.ticket, self.interval, self.offset = api, sid, ticket, interval, offset
        self.records, self.requests, self.errors, self.throttled = [], 0, 0, 0
        self.stop_flag = False
        self.t_open = time.time()
        self.start()

    def _get(self, path, headers=None):
        s, b = c.call(self.api, "GET", path, headers=headers, timeout=20)
        self.requests += 1
        if s in (429, 503):
            self.throttled += 1
        if s != 200:
            self.errors += 1
        return s, b, time.time()

    def run(self):
        time.sleep(self.offset)
        nxt = time.time()
        while not self.stop_flag:
            s, b, rx = self._get(f"/schedules/{self.sid}/progress")
            if s == 200:
                self.records.append({"kind": "progress", "_rx": rx, "current": b["currentNumber"]})
            s, b, rx = self._get(f"/queues/{self.ticket['queueId']}", {"x-ticket-token": self.ticket["ticketToken"]})
            if s == 200:
                self.records.append({"kind": "ticket", "_rx": rx, "status": b["status"]})
            nxt += self.interval
            while not self.stop_flag and time.time() < nxt:
                time.sleep(min(0.1, max(0.0, nxt - time.time())))

    def close(self):
        self.stop_flag = True
        self.join(3)


def first_seen(records, since, pred):
    for m in sorted(records, key=lambda x: x["_rx"]):
        if m["_rx"] >= since and pred(m):
            return m["_rx"]
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", required=True, choices=["ws", "poll5", "poll10", "poll"])
    ap.add_argument("--poll-interval", type=float, help="hanya untuk --mode poll (uji lokal)")
    ap.add_argument("--clients", type=int, default=20)
    ap.add_argument("--cycles", type=int, default=20)
    ap.add_argument("--gap", type=float, default=10.0, help="jeda antar aksi admin (detik)")
    ap.add_argument("--api", required=True)
    ap.add_argument("--ws")
    ap.add_argument("--admin-token")
    ap.add_argument("--region", default="ap-southeast-2")
    ap.add_argument("--stack")
    ap.add_argument("--rep", type=int, default=1)
    a = ap.parse_args()
    if a.mode == "ws" and not a.ws:
        sys.exit("--mode ws butuh --ws <WebSocketUrl>")
    if a.cycles > a.clients:
        sys.exit("--cycles tidak boleh melebihi --clients (satu pasien per siklus)")
    interval = {"poll5": 5.0, "poll10": 10.0}.get(a.mode, a.poll_interval or 5.0)
    token = c.admin_token(a)
    adm = {"authorization": "Bearer " + token}
    run_id = f"E3-{a.mode}-{a.clients}c-r{a.rep}-{time.strftime('%m%d%H%M%S')}"
    rdir = c.results_dir(run_id)

    sched = c.create_schedule(a.api, token, quota=1000)
    sid = sched["scheduleId"]
    print(f"[{run_id}] jadwal {sid}; memesan {a.clients} tiket ...")
    tickets = [c.book(a.api, sid, name=f"Pasien E3 {i}") for i in range(a.clients)]
    for t in tickets:   # check-in berurutan: call-next akan memanggil tickets[0], [1], ...
        s, _ = c.call_retry(a.api, "POST", f"/admin/queues/{t['queueId']}/check-in", headers=adm)
        if s != 200:
            sys.exit(f"check-in awal gagal: {s}")
    time.sleep(2)   # biarkan event setup selesai sebelum klien terhubung

    t_win0 = time.time()
    if a.mode == "ws":
        clients = [WsListener(f"{a.ws.rstrip('/')}?ticket={t['ticketToken']}") for t in tickets]
    else:
        clients = [Poller(a.api, sid, t, interval, random.uniform(0, interval)) for t in tickets]
    print(f"{len(clients)} klien aktif ({a.mode}); menjalankan {a.cycles} siklus, gap {a.gap}s ...")
    time.sleep(1.0)

    events = []
    for k in range(a.cycles):
        owner = tickets[k]
        for action in ("call-next", "start", "complete"):
            path = f"/admin/schedules/{sid}/call-next" if action == "call-next" else f"/admin/queues/{owner['queueId']}/{action}"
            t = time.time()
            s, b = c.call_retry(a.api, "POST", path, headers=adm)
            ok = s == 200 and (action != "call-next" or b.get("queueId") == owner["queueId"])
            events.append({"k": k, "action": action, "t": t, "t_ack": time.time(), "http": s, "ok": ok,
                           "number": owner["queueNumber"], "status_after": AFTER[action]})
            time.sleep(a.gap)
    time.sleep(max(5.0, 2 * interval) if a.mode != "ws" else 5.0)   # tunggu pesan/poll terakhir
    t_win1 = time.time()
    for cl in clients:
        cl.close()

    # ---- analisis -----------------------------------------------------------------
    prog, own, missed_prog, missed_own, rows = [], [], 0, 0, []
    for i, e in enumerate(events):
        if not e["ok"]:
            continue
        need = RANK[e["status_after"]]
        for ci, cl in enumerate(clients):
            recs = cl.inbox if a.mode == "ws" else cl.records
            if e["action"] == "call-next":   # progres jadwal terlihat oleh semua klien
                if a.mode == "ws":
                    rx = first_seen(recs, e["t"], lambda m: m["event"] == "schedule.progress" and m["currentNumber"] >= e["number"])
                else:
                    rx = first_seen(recs, e["t"], lambda m: m["kind"] == "progress" and m["current"] >= e["number"])
                if rx is None:
                    missed_prog += 1
                else:
                    prog.append((rx - e["t"]) * 1000)
                    rows.append(["progress_call", i, e["action"], ci, round((rx - e["t"]) * 1000, 1)])
            if ci == e["k"]:                 # pemilik tiket melihat status tiketnya
                if a.mode == "ws":
                    rx = first_seen(recs, e["t"], lambda m: m["event"] == "queue.updated" and m["queueId"] == tickets[ci]["queueId"]
                                    and RANK.get(m["status"], -1) >= need)
                else:
                    rx = first_seen(recs, e["t"], lambda m: m["kind"] == "ticket" and RANK.get(m["status"], -1) >= need)
                if rx is None:
                    missed_own += 1
                else:
                    own.append((rx - e["t"]) * 1000)
                    rows.append(["owner_ticket", i, e["action"], ci, round((rx - e["t"]) * 1000, 1)])

    counts = {"admin_actions": len(events), "admin_failures": sum(1 for e in events if not e["ok"]),
              # menit koneksi WebSocket (ditagih per menit); polling tidak memegang koneksi
              "connection_minutes": round(sum((x.t_close or t_win1) - x.t_open for x in clients) / 60, 3)
              if a.mode == "ws" else 0.0}
    if a.mode == "ws":
        msgs = sum(len(x.inbox) for x in clients)
        counts.update({"messages_received": msgs, "messages_per_client": round(msgs / len(clients), 1)})
    else:
        req = sum(x.requests for x in clients)
        counts.update({"http_requests": req, "non_200": sum(x.errors for x in clients),
                       "throttled": sum(x.throttled for x in clients),
                       "requests_per_client_per_min": round(req / len(clients) / max((t_win1 - t_win0) / 60, 1e-9), 2)})
    result = {
        "run_id": run_id, "mode": a.mode, "clients": a.clients, "cycles": a.cycles, "gap_s": a.gap,
        "poll_interval_s": None if a.mode == "ws" else interval, "schedule": sched,
        "latency_ms": {"progress_call": c.stats(prog), "owner_ticket": c.stats(own)},
        "missed": {"progress_call": missed_prog, "owner_ticket": missed_own}, "counts": counts,
        "window": {"start_epoch": int(t_win0), "end_epoch": int(t_win1)},
    }
    (rdir / "e3.json").write_text(json.dumps(result, indent=2))
    with open(rdir / "e3_latencies.csv", "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["kind", "event_idx", "action", "client", "latency_ms"])
        w.writerows(rows)
    (rdir / "run.json").write_text(json.dumps({
        "run_id": run_id, "experiment": "E3", "mode": a.mode, "clients": a.clients, "rep": a.rep, "api": a.api,
        "schedule": sched, "region": a.region, "stack": a.stack, "started_epoch": int(t_win0), "ended_epoch": int(t_win1),
        "started_at": c.iso(t_win0), "ended_at": c.iso(t_win1)}, indent=2))
    print(json.dumps({k: result[k] for k in ("latency_ms", "missed", "counts")}, indent=2))
    print(f"-> {rdir}")


if __name__ == "__main__":
    main()
