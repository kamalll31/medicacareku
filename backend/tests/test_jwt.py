import base64
import json
import time
import unittest

import tests  # noqa: F401
from authorization import jwt_rs256 as j
from utils.errors import Unauthorized

try:
    import jwt as pyjwt
    from cryptography.hazmat.primitives.asymmetric import rsa
    HAVE = True
except Exception:  # noqa: BLE001
    HAVE = False

ISS = "https://cognito-idp.ap-southeast-2.amazonaws.com/ap-southeast-2_TEST"
CID = "client-123"


def b64(n: int) -> str:
    return base64.urlsafe_b64encode(n.to_bytes((n.bit_length() + 7) // 8, "big")).decode().rstrip("=")


@unittest.skipUnless(HAVE, "butuh PyJWT + cryptography (hanya untuk pengujian)")
class JwtTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        cls.other = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        pub = cls.key.public_key().public_numbers()
        cls.jwk = {"kty": "RSA", "kid": "kid-1", "alg": "RS256", "use": "sig", "n": b64(pub.n), "e": b64(pub.e)}

    def token(self, key=None, kid="kid-1", **over):
        claims = {"iss": ISS, "token_use": "access", "client_id": CID, "sub": "u-1",
                  "exp": int(time.time()) + 600, "cognito:groups": ["admin"], **over}
        claims = {k: v for k, v in claims.items() if v is not None}
        return pyjwt.encode(claims, key or self.key, algorithm="RS256", headers={"kid": kid})

    def verify(self, tok, keys=None, **kw):
        calls = []

        def loader(issuer, force=False):
            calls.append(force)
            return keys if keys is not None else [self.jwk]
        out = j.verify_access_token(tok, issuer=ISS, client_id=CID, jwks_loader=loader, **kw)
        return out, calls

    def test_token_valid(self):
        claims, _ = self.verify(self.token())
        self.assertEqual(claims["sub"], "u-1")

    def test_ditolak(self):
        cases = {
            "tanda tangan kunci lain": self.token(key=self.other),
            "issuer salah": self.token(iss="https://evil.example.com"),
            "client_id salah": self.token(client_id="lain"),
            "id token": self.token(token_use="id"),
            "kedaluwarsa": self.token(exp=int(time.time()) - 5),
            "tanpa exp": self.token(exp=None),
        }
        for name, tok in cases.items():
            with self.subTest(name), self.assertRaises(Unauthorized):
                self.verify(tok)

    def test_payload_dimodifikasi(self):
        h, p, s = self.token().split(".")
        forged = json.loads(base64.urlsafe_b64decode(p + "=="))
        forged["cognito:groups"] = ["admin", "root"]
        p2 = base64.urlsafe_b64encode(json.dumps(forged).encode()).decode().rstrip("=")
        with self.assertRaises(Unauthorized):
            self.verify(f"{h}.{p2}.{s}")

    def test_alg_none_dan_hs256_ditolak(self):
        h = base64.urlsafe_b64encode(json.dumps({"alg": "none", "kid": "kid-1"}).encode()).decode().rstrip("=")
        p = base64.urlsafe_b64encode(json.dumps({"iss": ISS, "exp": int(time.time()) + 99}).encode()).decode().rstrip("=")
        for tok in (f"{h}.{p}.", f"{h}.{p}.abc"):
            with self.assertRaises(Unauthorized):
                self.verify(tok)
        hs = pyjwt.encode({"iss": ISS, "token_use": "access", "client_id": CID, "exp": int(time.time()) + 99},
                          "secret-secret-secret-secret-1234", algorithm="HS256", headers={"kid": "kid-1"})
        with self.assertRaises(Unauthorized):
            self.verify(hs)

    def test_kid_tak_dikenal_memuat_ulang_jwks_sekali(self):
        calls = []

        def loader(issuer, force=False):
            calls.append(force)
            return [self.jwk] if force else []   # cache lama belum punya kunci baru
        claims = j.verify_access_token(self.token(), issuer=ISS, client_id=CID, jwks_loader=loader)
        self.assertEqual(calls, [False, True])
        self.assertEqual(claims["sub"], "u-1")
        with self.assertRaises(Unauthorized):
            j.verify_access_token(self.token(kid="tidak-ada"), issuer=ISS, client_id=CID, jwks_loader=loader)

    def test_sampah(self):
        for tok in ("", "a.b", "a.b.c.d", None, 123, "x" * 5000, "!!!.!!!.!!!"):
            with self.subTest(tok=str(tok)[:10]), self.assertRaises(Unauthorized):
                self.verify(tok)

    def test_jaringan_jwks_gagal_ditolak(self):
        def boom(issuer, force=False):
            raise OSError("jaringan mati")
        with self.assertRaises(Unauthorized):
            j.verify_access_token(self.token(), issuer=ISS, client_id=CID, jwks_loader=boom)


if __name__ == "__main__":
    unittest.main()
