"""Token tiket (HMAC) dan hash nomor telepon. Lihat bagian 14.1 dokumen."""
import base64
import hashlib
import hmac
import os

from utils.errors import Forbidden

_KEY = None


def load_key() -> bytes:
    """Kunci HMAC dari SSM Parameter Store (SecureString), dicache per execution environment.

    TICKET_HMAC_KEY hanya untuk pengujian/lokal; jangan diset pada stack yang dideploy.
    """
    global _KEY
    if _KEY:
        return _KEY
    env = os.environ.get("TICKET_HMAC_KEY")
    if env:
        _KEY = env.encode("utf-8")
        return _KEY
    import boto3  # impor lambat agar tidak membebani jalur yang tidak membutuhkannya

    name = os.environ["TICKET_KEY_PARAM"]
    resp = boto3.client("ssm").get_parameter(Name=name, WithDecryption=True)
    _KEY = resp["Parameter"]["Value"].encode("utf-8")
    return _KEY


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def _sig(key: bytes, queue_id: str, schedule_id: str) -> str:
    msg = f"ticket:{queue_id}:{schedule_id}".encode("utf-8")
    return _b64(hmac.new(key, msg, hashlib.sha256).digest())


def sign_ticket(key: bytes, queue_id: str, schedule_id: str) -> str:
    return f"{queue_id}.{_sig(key, queue_id, schedule_id)}"


def queue_id_from_token(token: str) -> str:
    if not token or token.count(".") != 1:
        raise Forbidden("Token tiket tidak valid", code="TICKET_TOKEN_INVALID")
    return token.split(".", 1)[0]


def verify_ticket(key: bytes, token: str, queue_id: str, schedule_id: str) -> None:
    expected = sign_ticket(key, queue_id, schedule_id)
    if not hmac.compare_digest(expected.encode("ascii"), str(token).encode("ascii", "replace")):
        raise Forbidden("Token tiket tidak valid", code="TICKET_TOKEN_INVALID")


def hash_phone(key: bytes, phone: str) -> str:
    """HMAC (bukan SHA-256 polos) karena ruang nomor telepon kecil dan mudah ditebak."""
    return hmac.new(key, f"phone:{phone}".encode("utf-8"), hashlib.sha256).hexdigest()
