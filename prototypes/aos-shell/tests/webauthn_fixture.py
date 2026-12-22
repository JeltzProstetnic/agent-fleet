"""A WebAuthn authenticator for tests (CFG-1302 S4): keys made with the box's openssl — ES256 (P-256), EdDSA (Ed25519),
RS256 — the authenticator data and clientDataJSON built by hand, the signature over authData ‖ SHA-256(clientDataJSON) as
a real authenticator signs. Every name is an example: the relying party `afos.example.org`, the origin `https://afos.example.org`.

Used by test_webauthn.py (the verifier alone) and test_public_listener.py (the login over the TLS listener)."""
import base64
import hashlib
import json
import os
import secrets
import struct
import subprocess
import tempfile

RP_ID = "afos.example.org"
ORIGIN = "https://afos.example.org"
ALGS = {"ES256": -7, "EdDSA": -8, "RS256": -257}
UP, UV, AT = 0x01, 0x04, 0x40
COSE_STUB = b"\xa5\x01\x02\x03\x26\x20\x01"   # the start of a COSE key: the server never parses it (design §4: no CBOR)


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _run(argv, stdin=None):
    return subprocess.run(argv, input=stdin, check=True, capture_output=True, timeout=60).stdout


class Authenticator:
    """One passkey of one algorithm; `counter` is what it will report next (0 = a synced passkey that never counts)."""

    def __init__(self, alg="ES256", workdir=None, rsa_bits=2048):
        self.alg, self.counter = alg, 0
        self.dir = workdir or tempfile.mkdtemp(prefix="afos-authn-")
        self.key = os.path.join(self.dir, f"{alg}-{secrets.token_hex(4)}.pem")
        gen = {"ES256": ["openssl", "ecparam", "-genkey", "-name", "prime256v1", "-noout", "-out", self.key],
               "EdDSA": ["openssl", "genpkey", "-algorithm", "ed25519", "-out", self.key],
               "RS256": ["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", f"rsa_keygen_bits:{int(rsa_bits)}", "-out", self.key]}[alg]
        _run(gen)
        self.spki = _run(["openssl", "pkey", "-in", self.key, "-pubout", "-outform", "DER"])
        self.cred_id = secrets.token_bytes(16)

    @property
    def id(self):
        return b64u(self.cred_id)

    def sign(self, message):
        path = os.path.join(self.dir, f"msg-{secrets.token_hex(4)}.bin")
        with open(path, "wb") as fh:
            fh.write(message)
        argv = ["openssl", "pkeyutl", "-sign", "-inkey", self.key, "-rawin", "-in", path]
        if self.alg != "EdDSA":
            argv += ["-digest", "sha256"]
        try:
            return _run(argv)
        finally:
            os.unlink(path)

    def auth_data(self, rp_id=RP_ID, flags=UP | UV, counter=None, attested=False, cred_id=None):
        n = self.counter if counter is None else counter
        d = hashlib.sha256(rp_id.encode()).digest() + bytes([flags | (AT if attested else 0)]) + struct.pack(">I", n)
        if attested:
            cid = self.cred_id if cred_id is None else cred_id
            d += bytes(16) + struct.pack(">H", len(cid)) + cid + COSE_STUB
        return d

    @staticmethod
    def client_data(typ, challenge, origin=ORIGIN, **more):
        return json.dumps({"type": typ, "challenge": challenge, "origin": origin, "crossOrigin": False, **more}).encode()

    def register(self, challenge, origin=ORIGIN, rp_id=RP_ID, flags=UP | UV, typ="webauthn.create", **over):
        """The page's POST /auth/register body for this key."""
        body = {"id": self.id, "spki": base64.b64encode(self.spki).decode(), "alg": ALGS[self.alg],
                "authData": b64u(self.auth_data(rp_id, flags, attested=True)),
                "clientDataJSON": b64u(self.client_data(typ, challenge, origin))}
        body.update(over)
        return body

    def assertion(self, challenge, origin=ORIGIN, rp_id=RP_ID, flags=UP | UV, counter=None, typ="webauthn.get", signature=None, **over):
        """The page's POST /auth/login body: a fresh signature over authData ‖ SHA-256(clientDataJSON)."""
        ad = self.auth_data(rp_id, flags, counter)
        cd = self.client_data(typ, challenge, origin)
        sig = self.sign(ad + hashlib.sha256(cd).digest()) if signature is None else signature
        body = {"id": self.id, "authData": b64u(ad), "clientDataJSON": b64u(cd), "signature": b64u(sig)}
        body.update(over)
        return body
