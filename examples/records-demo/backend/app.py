"""The demo's two small backends, one image: the records API and a token issuer.

    python app.py records   # GET /record/<id> and /record?id=<id>: one record (data.json)
    python app.py issuer    # OpenID discovery + JWKS, and a token per demo user in /tokens

The issuer stands in for your identity provider: at start it makes an RSA key (kept in /tokens), and
signs a token for each user in data.json (RS256, valid for a year), so the plugin verifies real
signatures. Demo only.
"""

import base64
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

DATA = json.loads((Path(__file__).parent / "data.json").read_text())
TOKENS = Path("/tokens")
ISSUER = "http://issuer:8080"
AUDIENCE = "records-api"


def b64(n: int) -> str:
    return base64.urlsafe_b64encode(n.to_bytes((n.bit_length() + 7) // 8, "big")).decode().rstrip("=")


def issuer_setup() -> dict:
    import jwt
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    pem = TOKENS / "issuer-key.pem"
    if not pem.exists():
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        pem.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                          serialization.NoEncryption()))
    key = serialization.load_pem_private_key(pem.read_bytes(), password=None)
    numbers = key.public_key().public_numbers()
    jwk = {"kty": "RSA", "use": "sig", "alg": "RS256", "kid": "demo", "n": b64(numbers.n), "e": b64(numbers.e)}
    now = int(time.time())
    for user, claims in DATA["users"].items():
        token = jwt.encode({"iss": ISSUER, "aud": AUDIENCE, "sub": user, "iat": now, "exp": now + 365 * 86400, **claims},
                           key, algorithm="RS256", headers={"kid": "demo"})
        (TOKENS / f"{user.lower()}.jwt").write_text(token)
    return {"/.well-known/openid-configuration": {"issuer": ISSUER, "jwks_uri": f"{ISSUER}/jwks.json"},
            "/jwks.json": {"keys": [jwk]}}


def serve(routes) -> None:
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802 (http.server's name)
            body = routes(urlparse(self.path))
            out = json.dumps(body if body is not None else {"error": "not found"}).encode()
            self.send_response(200 if body is not None else 404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        def log_message(self, *args):
            pass

    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()  # noqa: S104 (inside the demo's network)


def record(url):
    rid = url.path.removeprefix("/record").strip("/") or (parse_qs(url.query).get("id") or [""])[0]
    return DATA["records"].get(rid) if url.path.startswith("/record") else None


if __name__ == "__main__":
    if sys.argv[1:] == ["issuer"]:
        docs = issuer_setup()
        print(f"issuer: tokens for {', '.join(DATA['users'])} in /tokens", flush=True)
        serve(lambda url: docs.get(url.path))
    else:
        serve(record)
