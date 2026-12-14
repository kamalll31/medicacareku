"""Mengubah perubahan tabel Queues (DynamoDB Streams) menjadi pesan WebSocket.

Aturan privasi: pesan TIDAK memuat nama atau nomor telepon pasien.
"""
import json
import logging
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

from utils.ddb_json import from_image
from utils.errors import NotFound

log = logging.getLogger("medicacareku")
ALL_SCHEDULES = "ALL"

STATUS_MESSAGES = {
    "BOOKED": "Tiket terdaftar",
    "CHECKED_IN": "Check-in berhasil. Mohon menunggu panggilan",
    "CALLED": "Nomor antrean Anda sedang dipanggil",
    "IN_SERVICE": "Pelayanan sedang berlangsung",
    "COMPLETED": "Pelayanan selesai",
    "SKIPPED": "Anda terlewat saat dipanggil. Silakan hubungi petugas",
    "CANCELLED": "Tiket dibatalkan",
}


def _now_ms():
    return int(time.time() * 1000)


class Broadcaster:
    def __init__(self, repo, queue_service, sender, now_ms=_now_ms, max_workers=8):
        self.repo, self.queues, self.sender = repo, queue_service, sender
        self.now_ms, self.max_workers = now_ms, max_workers

    # ---- koneksi -------------------------------------------------------
    def _connections(self, cache, schedule_id):
        if schedule_id not in cache:
            cache[schedule_id] = (self.repo.list_connections(schedule_id)
                                  + self.repo.list_connections(ALL_SCHEDULES))  # admin "semua jadwal"
        return cache[schedule_id]

    # ---- utama ---------------------------------------------------------
    def handle_records(self, records):
        cache, deliveries, progress_schedules = {}, [], []
        n_records, lags = 0, []
        for rec in records:
            if rec.get("eventName") not in ("INSERT", "MODIFY"):
                continue  # REMOVE (TTL) tidak diumumkan
            d = rec.get("dynamodb") or {}
            new, old = from_image(d.get("NewImage")), from_image(d.get("OldImage"))
            if not new or "queueId" not in new:
                continue
            sid = new["scheduleId"]
            changed_at = d.get("ApproximateCreationDateTime")
            if changed_at is not None:
                lags.append(self.now_ms() - int(float(changed_at) * 1000))
            conns = self._connections(cache, sid)
            admins = [c for c in conns if c["role"] == "admin"]

            if rec["eventName"] == "INSERT":
                n_records += 1
                deliveries += [(c, self._queue_event("queue.created", new, changed_at)) for c in admins]
                if new["status"] == "CHECKED_IN" and sid not in progress_schedules:  # walk-in
                    progress_schedules.append(sid)
            elif old and old.get("status") != new.get("status"):
                n_records += 1
                owners = [c for c in conns if c["role"] == "patient" and c.get("queueId") == new["queueId"]]
                payload = self._queue_event("queue.updated", new, changed_at)
                deliveries += [(c, payload) for c in admins + owners]
                if sid not in progress_schedules:
                    progress_schedules.append(sid)

        for sid in progress_schedules:
            try:
                p = self.queues.progress(sid)
            except NotFound:
                continue
            payload = {"event": "schedule.progress", "scheduleId": sid, "currentNumber": p["currentNumber"],
                       "waitingCount": p["waitingCount"]}
            deliveries += [(c, payload) for c in self._connections(cache, sid)]

        stats = self._send_all(deliveries)
        stats["records"] = n_records
        if lags:  # keterlambatan stream -> broadcaster (resolusi ApproximateCreationDateTime ~1 detik)
            stats["lagMs"] = max(lags)
        log.info(json.dumps({"event": "broadcast", **stats}))
        return stats

    # ---- pesan ---------------------------------------------------------
    def _queue_event(self, name, t, changed_at):
        history = t.get("statusHistory") or [{}]
        msg = {"event": name, "queueId": t["queueId"], "scheduleId": t["scheduleId"],
               "queueNumber": int(t["queueNumber"]), "status": t["status"],
               "seq": len(t.get("statusHistory") or []),  # naik monotonik per tiket: klien membuang pesan basi
               "updatedAt": history[-1].get("at")}
        if name == "queue.updated":
            msg["message"] = STATUS_MESSAGES.get(t["status"], "")
        if changed_at is not None:
            msg["changedAt"] = int(float(changed_at) * 1000)  # waktu perubahan tercatat di stream
        return msg

    def _send_all(self, deliveries):
        """Urutan terjamin PER KONEKSI (pesan ke satu koneksi dikirim berurutan); antar-koneksi paralel.

        Mengirim paralel ke koneksi yang sama dapat membalik urutan (mis. IN_SERVICE tiba sebelum CALLED).
        emittedAt dicap saat tepat sebelum dikirim.
        """
        seen, by_conn = set(), {}
        for conn, payload in deliveries:  # satu koneksi tidak menerima pesan identik dua kali
            key = (conn["connectionId"], json.dumps(payload, sort_keys=True))
            if key not in seen:
                seen.add(key)
                by_conn.setdefault(conn["connectionId"], []).append(payload)

        def send_group(item):
            cid, payloads = item
            out = []
            for payload in payloads:
                data = json.dumps({**payload, "emittedAt": self.now_ms()}).encode("utf-8")
                r = self.sender(cid, data)
                out.append((cid, r))
                if r == "GONE":
                    break  # koneksi sudah tidak ada: sisa pesannya percuma
            return out

        groups = list(by_conn.items())
        if len(groups) > 1 and self.max_workers > 1:
            with ThreadPoolExecutor(self.max_workers) as ex:
                results = [r for grp in ex.map(send_group, groups) for r in grp]
        else:
            results = [r for g in groups for r in send_group(g)]
        gone = {cid for cid, r in results if r == "GONE"}
        for cid in gone:
            self.repo.delete_connection(cid)
        codes = Counter(r.split(":", 1)[1] if ":" in r else "unknown" for _, r in results if r.startswith("ERROR"))
        return {"messages": len(results), "gone": len(gone), "errors": sum(codes.values()),
                **({"errorCodes": dict(codes)} if codes else {})}
