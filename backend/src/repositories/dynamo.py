"""Repository DynamoDB (boto3 resource). Lapisan tipis: tanpa logika bisnis.

Nama tabel diambil dari environment variable yang diset template SAM.
Catatan reserved word DynamoDB: status, name, ttl, state -> selalu lewat alias (#...).
"""
import os

import boto3
from boto3.dynamodb.conditions import Attr, Key
from botocore.exceptions import ClientError

from repositories import keys
from utils.errors import Conflict, InvalidTransition, QuotaFull

IDX_CATEGORY = "category-index"
IDX_DATE = "date-index"
IDX_DOCTOR = "doctor-index"
IDX_SCHEDULE_STATUS = "schedule-status-index"
IDX_DATE_STATUS = "date-status-index"
IDX_CONN_SCHEDULE = "schedule-index"


def _failed(e):
    return e.response.get("Error", {}).get("Code") == "ConditionalCheckFailedException"


class DynamoRepository:
    def __init__(self, resource=None):
        self.ddb = resource or boto3.resource("dynamodb")
        self.doctors = self.ddb.Table(os.environ["TABLE_DOCTORS"])
        self.schedules = self.ddb.Table(os.environ["TABLE_SCHEDULES"])
        self.queues = self.ddb.Table(os.environ["TABLE_QUEUES"])
        self.control = self.ddb.Table(os.environ["TABLE_CONTROL"])
        self.connections = self.ddb.Table(os.environ["TABLE_CONNECTIONS"]) if "TABLE_CONNECTIONS" in os.environ else None

    # ---- util ----------------------------------------------------------
    @staticmethod
    def _query(table, key_cond, index=None, flt=None, forward=True, limit=None, count=False):
        kwargs = {"KeyConditionExpression": key_cond, "ScanIndexForward": forward}
        if index:
            kwargs["IndexName"] = index
        if flt is not None:
            kwargs["FilterExpression"] = flt
        if count:
            kwargs["Select"] = "COUNT"
        total, items = 0, []
        while True:
            if limit and not count:
                kwargs["Limit"] = limit - len(items)
            resp = table.query(**kwargs)
            if count:
                total += resp["Count"]
            else:
                items.extend(resp["Items"])
                if limit and len(items) >= limit:
                    return items[:limit]
            if "LastEvaluatedKey" not in resp:
                return total if count else items
            kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]

    @staticmethod
    def _update(table, key, fields, key_attr):
        names, values, sets = {}, {}, []
        for i, (k, v) in enumerate(fields.items()):
            names[f"#f{i}"], values[f":f{i}"] = k, v
            sets.append(f"#f{i} = :f{i}")
        try:
            r = table.update_item(
                Key=key, UpdateExpression="SET " + ", ".join(sets),
                ConditionExpression=f"attribute_exists({key_attr})",
                ExpressionAttributeNames=names, ExpressionAttributeValues=values, ReturnValues="ALL_NEW")
            return r["Attributes"]
        except ClientError as e:
            if _failed(e):
                return None
            raise

    # ---- katalog -------------------------------------------------------
    def put_doctor(self, d):
        self.doctors.put_item(Item=d)

    def get_doctor(self, doctor_id):
        return self.doctors.get_item(Key={"doctorId": doctor_id}).get("Item")

    def update_doctor(self, doctor_id, fields):
        return self._update(self.doctors, {"doctorId": doctor_id}, fields, "doctorId")

    def list_doctors(self, category=None, active_only=True):
        from schemas.validators import CATEGORIES
        out = []
        flt = Attr("isActive").eq(True) if active_only else None
        for c in ([category] if category else list(CATEGORIES)):
            out += self._query(self.doctors, Key("serviceCategory").eq(c), index=IDX_CATEGORY, flt=flt)
        return out

    def put_schedule(self, s):
        self.schedules.put_item(Item=s)

    def get_schedule(self, schedule_id):
        return self.schedules.get_item(Key={"scheduleId": schedule_id}).get("Item")

    def update_schedule(self, schedule_id, fields):
        return self._update(self.schedules, {"scheduleId": schedule_id}, fields, "scheduleId")

    def list_schedules(self, date=None, doctor_id=None, from_date=None):
        if doctor_id:
            kc = Key("doctorId").eq(doctor_id)
            if date:
                kc = kc & Key("serviceDate").eq(date)
            elif from_date:
                kc = kc & Key("serviceDate").gte(from_date)
            return self._query(self.schedules, kc, index=IDX_DOCTOR)
        if date:
            return self._query(self.schedules, Key("serviceDate").eq(date), index=IDX_DATE)
        raise ValueError("date atau doctor_id wajib")

    def get_last_numbers(self, pairs):
        pairs = list(pairs)
        result = {p: 0 for p in pairs}
        name = self.control.name
        for i in range(0, len(pairs), 100):
            chunk = pairs[i:i + 100]
            req = {name: {"Keys": [{"pk": f"COUNTER#{s}#{d}"} for s, d in chunk],
                          "ProjectionExpression": "pk, lastNumber"}}
            while req:
                resp = self.ddb.batch_get_item(RequestItems=req)
                for item in resp["Responses"].get(name, []):
                    _, sid, d = item["pk"].split("#", 2)
                    result[(sid, d)] = int(item["lastNumber"])
                req = resp.get("UnprocessedKeys") or None
        return result

    # ---- kontrol -------------------------------------------------------
    def next_number(self, schedule_id, date, quota, ttl):
        """Satu UpdateItem atomik: nomor unik + pemeriksaan kuota (bagian 11.4)."""
        try:
            r = self.control.update_item(
                Key={"pk": f"COUNTER#{schedule_id}#{date}"},
                UpdateExpression="SET lastNumber = if_not_exists(lastNumber, :zero) + :one, #t = :ttl",
                ConditionExpression="attribute_not_exists(lastNumber) OR lastNumber < :quota",
                ExpressionAttributeNames={"#t": "ttl"},
                ExpressionAttributeValues={":zero": 0, ":one": 1, ":quota": quota, ":ttl": ttl},
                ReturnValues="UPDATED_NEW")
            return int(r["Attributes"]["lastNumber"])
        except ClientError as e:
            if _failed(e):
                raise QuotaFull("Kuota jadwal sudah penuh")
            raise

    def acquire_phone_lock(self, phone_hash, schedule_id, date, queue_id, ttl):
        try:
            self.control.put_item(
                Item={"pk": f"PHONE#{phone_hash}#{schedule_id}#{date}", "queueId": queue_id, "ttl": ttl},
                ConditionExpression="attribute_not_exists(pk)")
            return True
        except ClientError as e:
            if _failed(e):
                return False
            raise

    def release_phone_lock(self, phone_hash, schedule_id, date, queue_id):
        try:
            self.control.delete_item(
                Key={"pk": f"PHONE#{phone_hash}#{schedule_id}#{date}"},
                ConditionExpression="queueId = :q", ExpressionAttributeValues={":q": queue_id})
        except ClientError as e:
            if not _failed(e):
                raise

    def idem_begin(self, key, fingerprint, now, lock_seconds, ttl):
        pk = f"IDEM#{key}"
        for _ in range(2):
            try:
                self.control.put_item(
                    Item={"pk": pk, "idemState": "IN_PROGRESS", "fingerprint": fingerprint,
                          "lockedUntil": now + lock_seconds, "ttl": ttl},
                    ConditionExpression="attribute_not_exists(pk)")
                return "NEW", None
            except ClientError as e:
                if not _failed(e):
                    raise
            item = self.control.get_item(Key={"pk": pk}, ConsistentRead=True).get("Item")
            if item is None:
                continue  # terhapus (TTL/abort) di antara dua panggilan: coba lagi
            if item["fingerprint"] != fingerprint:
                return "MISMATCH", None
            if item["idemState"] == "COMPLETED":
                return "DONE", item["queueId"]
            if int(item["lockedUntil"]) < now:
                try:
                    self.control.update_item(
                        Key={"pk": pk}, UpdateExpression="SET lockedUntil = :n",
                        ConditionExpression="idemState = :ip AND lockedUntil < :now",
                        ExpressionAttributeValues={":n": now + lock_seconds, ":ip": "IN_PROGRESS", ":now": now})
                    return "NEW", None
                except ClientError as e:
                    if not _failed(e):
                        raise
            return "IN_PROGRESS", None
        return "IN_PROGRESS", None

    def idem_complete(self, key, queue_id, ttl):
        self.control.update_item(
            Key={"pk": f"IDEM#{key}"},
            UpdateExpression="SET idemState = :c, queueId = :q, #t = :ttl",
            ExpressionAttributeNames={"#t": "ttl"},
            ExpressionAttributeValues={":c": "COMPLETED", ":q": queue_id, ":ttl": ttl})

    def idem_abort(self, key):
        self.control.delete_item(Key={"pk": f"IDEM#{key}"})

    # ---- tiket ---------------------------------------------------------
    def put_ticket(self, t):
        item = keys.apply({k: v for k, v in t.items() if v is not None})
        try:
            self.queues.put_item(Item=item, ConditionExpression="attribute_not_exists(queueId)")
        except ClientError as e:
            if _failed(e):
                raise Conflict("Tiket sudah ada")
            raise

    def get_ticket(self, queue_id):
        return self.queues.get_item(Key={"queueId": queue_id}, ConsistentRead=True).get("Item")

    def transition(self, ticket, allowed_from, to_status, fields, history_entry):
        names = {"#st": "status"}
        values = {
            ":to": to_status,
            ":ss": keys.schedule_status(ticket["scheduleId"], to_status),
            ":sn": keys.status_number(to_status, ticket["queueNumber"]),
            ":h": [history_entry], ":empty": [],
        }
        sets = ["#st = :to", "scheduleStatus = :ss", "statusNumber = :sn",
                "statusHistory = list_append(if_not_exists(statusHistory, :empty), :h)"]
        for i, (k, v) in enumerate(fields.items()):
            names[f"#f{i}"], values[f":f{i}"] = k, v
            sets.append(f"#f{i} = :f{i}")
        for j, s in enumerate(allowed_from):
            values[f":a{j}"] = s
        cond = "#st IN (" + ", ".join(f":a{j}" for j in range(len(allowed_from))) + ")"
        try:
            r = self.queues.update_item(
                Key={"queueId": ticket["queueId"]}, UpdateExpression="SET " + ", ".join(sets),
                ConditionExpression=cond, ExpressionAttributeNames=names,
                ExpressionAttributeValues=values, ReturnValues="ALL_NEW")
            return r["Attributes"]
        except ClientError as e:
            if _failed(e):
                raise InvalidTransition("Transisi status tidak valid untuk status saat ini")
            raise

    def list_by_schedule_status(self, schedule_id, status, limit=None, descending=False):
        return self._query(self.queues, Key("scheduleStatus").eq(keys.schedule_status(schedule_id, status)),
                           index=IDX_SCHEDULE_STATUS, forward=not descending, limit=limit)

    def count_schedule_status(self, schedule_id, status, below=None):
        kc = Key("scheduleStatus").eq(keys.schedule_status(schedule_id, status))
        if below is not None:
            kc = kc & Key("queueNumber").lt(below)
        return self._query(self.queues, kc, index=IDX_SCHEDULE_STATUS, count=True)

    def list_by_date(self, date, status=None):
        kc = Key("queueDate").eq(date)
        if status:
            kc = kc & Key("statusNumber").begins_with(status + "#")
        return self._query(self.queues, kc, index=IDX_DATE_STATUS)

    # ---- koneksi WebSocket ---------------------------------------------
    def put_connection(self, item):
        self.connections.put_item(Item=item)

    def delete_connection(self, connection_id):
        self.connections.delete_item(Key={"connectionId": connection_id})

    def list_connections(self, schedule_id):
        return self._query(self.connections, Key("scheduleId").eq(schedule_id), index=IDX_CONN_SCHEDULE)
