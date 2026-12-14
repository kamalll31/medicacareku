"""Mengambil access token admin dari Cognito (USER_PASSWORD_AUTH) tanpa AWS SDK.

  python scripts/get_admin_token.py --region ap-southeast-2 --client-id <UserPoolClientId> \
         --username admin@contoh.com --password '...'
Cetak access token ke stdout.
"""
import argparse
import json
import sys
import urllib.error
import urllib.request

ap = argparse.ArgumentParser()
ap.add_argument("--region", default="ap-southeast-2")
ap.add_argument("--client-id", required=True)
ap.add_argument("--username", required=True)
ap.add_argument("--password", required=True)
a = ap.parse_args()

req = urllib.request.Request(
    f"https://cognito-idp.{a.region}.amazonaws.com/",
    data=json.dumps({"AuthFlow": "USER_PASSWORD_AUTH", "ClientId": a.client_id,
                     "AuthParameters": {"USERNAME": a.username, "PASSWORD": a.password}}).encode(),
    headers={"Content-Type": "application/x-amz-json-1.1",
             "X-Amz-Target": "AWSCognitoIdentityProviderService.InitiateAuth"})
try:
    with urllib.request.urlopen(req, timeout=30) as r:
        body = json.loads(r.read())
except urllib.error.HTTPError as e:
    sys.exit("Gagal login: " + e.read().decode())
if "AuthenticationResult" not in body:
    sys.exit("Login butuh langkah tambahan: " + json.dumps(body.get("ChallengeName")) +
             " (set password permanen dengan admin-set-user-password --permanent)")
print(body["AuthenticationResult"]["AccessToken"])
