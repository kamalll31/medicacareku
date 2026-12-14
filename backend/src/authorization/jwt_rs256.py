"""Verifikasi access token Cognito (RS256) hanya dengan pustaka standar.

Alasan tidak memakai PyJWT/cryptography: keduanya tidak ada di runtime Lambda; membundelnya
menambah ukuran paket, cold start, dan risiko wheel salah arsitektur (x86_64 vs arm64) —
padahal arsitektur adalah variabel eksperimen. Hanya RS256 yang diterima.
"""
import base64
import hashlib
import hmac
import json
import time
import urllib.request

from utils.errors import Unauthorized

# DigestInfo untuk SHA-256 (RFC 8017, bagian 9.2)
_SHA256_PREFIX = bytes.fromhex("3031300d060960864801650304020105000420")
MAX_TOKEN_CHARS = 4096
JWKS_TTL = 3600
_jwks_cache = {"keys": None, "at": 0.0}


def b64url_decode(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def rsa_pkcs1_sha256_verify(n: int, e: int, signing_input: bytes, signature: bytes) -> bool:
    k = (n.bit_length() + 7) // 8
    if len(signature) != k:
        return False
    s = int.from_bytes(signature, "big")
    if s >= n:
        return False
    em = pow(s, e, n).to_bytes(k, "big")
    t = _SHA256_PREFIX + hashlib.sha256(signing_input).digest()
    if k < len(t) + 11:
        return False
    expected = b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t
    return hmac.compare_digest(em, expected)


def load_jwks(issuer: str, force: bool = False) -> list:
    now = time.time()
    if not force and _jwks_cache["keys"] and now - _jwks_cache["at"] < JWKS_TTL:
        return _jwks_cache["keys"]
    with urllib.request.urlopen(issuer + "/.well-known/jwks.json", timeout=3) as r:
        keys = json.loads(r.read())["keys"]
    _jwks_cache.update(keys=keys, at=now)
    return keys


def verify_access_token(token, *, issuer, client_id, jwks_loader=load_jwks, now=None) -> dict:
    """Mengembalikan klaim bila valid; selain itu Unauthorized (tanpa detail untuk klien)."""
    bad = Unauthorized("Token tidak valid", code="TOKEN_INVALID")
    try:
        if not isinstance(token, str) or len(token) > MAX_TOKEN_CHARS:
            raise bad
        parts = token.split(".")
        if len(parts) != 3:
            raise bad
        header = json.loads(b64url_decode(parts[0]))
        claims = json.loads(b64url_decode(parts[1]))
        signature = b64url_decode(parts[2])
        if header.get("alg") != "RS256":  # tolak none/HS256 (serangan confusion)
            raise bad

        key = None
        for force in (False, True):  # kid tak dikenal: muat ulang JWKS satu kali
            key = next((k for k in jwks_loader(issuer, force) if k.get("kid") == header.get("kid")
                        and k.get("kty") == "RSA"), None)
            if key:
                break
        if not key:
            raise bad
        n = int.from_bytes(b64url_decode(key["n"]), "big")
        e = int.from_bytes(b64url_decode(key["e"]), "big")
        if not rsa_pkcs1_sha256_verify(n, e, f"{parts[0]}.{parts[1]}".encode("ascii"), signature):
            raise bad

        t = time.time() if now is None else now
        if claims.get("iss") != issuer or claims.get("token_use") != "access":
            raise bad
        if claims.get("client_id") != client_id:
            raise bad
        if not isinstance(claims.get("exp"), (int, float)) or claims["exp"] <= t:
            raise bad
        if isinstance(claims.get("nbf"), (int, float)) and claims["nbf"] > t + 5:
            raise bad
        return claims
    except Unauthorized:
        raise
    except Exception:  # noqa: BLE001  (base64/JSON/jaringan JWKS rusak -> tolak)
        raise bad
