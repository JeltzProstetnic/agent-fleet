"""WebAuthn (passkeys) in the stdlib server (CFG-1302 S4, design §4 "Passkey (WebAuthn) in the stdlib server").

No CBOR: at registration the page sends `getPublicKey()` (the key as SubjectPublicKeyInfo DER) and `getAuthenticatorData()`,
so the server reads the key type from the SPKI's AlgorithmIdentifier (a minimal DER walk to its structural position — never
a scan for OID bytes, which an RSA modulus can happen to contain; review 2026-12-18 #7) and the credential id from the
authenticator data's length field. A login is checked in the design's order — the rpIdHash, the user-present and user-verified
flags, the single-use challenge (the caller's `take_challenge` consumes it: the store binds it to the pre-login cookie and lets
it live 2 minutes), the origin, the type — then the signature over authData ‖ SHA-256(clientDataJSON). ES256, EdDSA and RS256.
The signature counter: a synced passkey reports 0 forever and is not counted; once a credential has counted, every assertion
must count higher — a 0 then is the clone signal too (review #8).

The signature check uses `cryptography` where it imports (Ubuntu's python3-cryptography on the Z8) and `openssl pkeyutl -verify`
otherwise — the test box has none, so the fallback is the path its tests prove. Every refusal is a `Refused` with one short
reason that is safe to show; nothing here raises anything else for a bad input."""
import base64
import binascii
import hashlib
import hmac
import json
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass

ES256, EDDSA, RS256 = -7, -8, -257
ALGS = {ES256: "ES256", EDDSA: "EdDSA", RS256: "RS256"}
UP, UV, AT, ED = 0x01, 0x04, 0x40, 0x80
SPKI_MAX = 2048                          # bytes: RSA-4096 is 550; anything larger is not a key we take
RSA_MIN_BITS = 2048                      # an RSA passkey's smallest modulus at registration (INF-259 M3(a) #8)
# the AlgorithmIdentifier's whole content, as DER puts it: id-ecPublicKey with prime256v1 as its parameters; id-Ed25519 with
# none; rsaEncryption with NULL parameters (the one form every encoder writes)
_ALG_IDS = {b"\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07": ES256,
            b"\x06\x03\x2b\x65\x70": EDDSA,
            b"\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01\x05\x00": RS256}
_OPENSSL_TIMEOUT = 20


class Refused(Exception):
    """Why a registration or an assertion is refused: one short reason, safe to show the page."""


def have_cryptography():
    try:
        import cryptography  # noqa: F401
        return True
    except ImportError:
        return False


def default_backend():
    return "cryptography" if have_cryptography() else "openssl"


def b64u(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def unb64u(text, what="field"):
    """base64url (padding optional) → bytes; Refused for anything else."""
    if not isinstance(text, str) or len(text) > 65536:
        raise Refused(f"malformed {what}")
    try:
        return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
    except (binascii.Error, ValueError) as e:
        raise Refused(f"malformed {what}") from e


def _tlv(data, pos):
    """One DER element at `pos`: (tag, start of its content, end of its content). Refused for a truncated element or a length
    DER does not write (indefinite, or more than two length bytes — no key here is that long)."""
    if pos + 2 > len(data):
        raise Refused("unsupported key type")
    tag, first, pos = data[pos], data[pos + 1], pos + 2
    if first < 0x80:
        n = first
    else:
        k = first & 0x7F
        if k == 0 or k > 2 or pos + k > len(data):
            raise Refused("unsupported key type")
        n, pos = int.from_bytes(data[pos:pos + k], "big"), pos + k
    if pos + n > len(data):
        raise Refused("unsupported key type")
    return tag, pos, pos + n


def key_alg(spki):
    """The COSE algorithm a SubjectPublicKeyInfo's key type implies (ES256 for a P-256 key, EdDSA for Ed25519, RS256 for
    RSA), read from the AlgorithmIdentifier at its place in the DER — SEQUENCE { SEQUENCE { OID, parameters } BIT STRING } —
    with a minimal walk, no ASN.1 library. Refused for any other key or any other shape."""
    if not isinstance(spki, (bytes, bytearray)) or not 40 <= len(spki) <= SPKI_MAX:
        raise Refused("unsupported key type")
    spki = bytes(spki)
    tag, start, end = _tlv(spki, 0)
    if tag != 0x30 or end != len(spki):
        raise Refused("unsupported key type")
    tag, alg_start, alg_end = _tlv(spki, start)
    if tag != 0x30:
        raise Refused("unsupported key type")
    tag, _, key_end = _tlv(spki, alg_end)
    if tag != 0x03 or key_end != end:
        raise Refused("unsupported key type")
    alg = _ALG_IDS.get(spki[alg_start:alg_end])
    if alg is None:
        raise Refused("unsupported key type")
    return alg


def rsa_bits(spki):
    """The modulus size of an RSA SubjectPublicKeyInfo — BIT STRING { 0 unused bits, RSAPublicKey SEQUENCE { INTEGER n,
    INTEGER e } } — by the same minimal DER walk; Refused for any other shape."""
    spki = bytes(spki)
    _, start, end = _tlv(spki, 0)
    _, _, alg_end = _tlv(spki, start)
    tag, bits_start, bits_end = _tlv(spki, alg_end)
    if tag != 0x03 or bits_start >= bits_end or spki[bits_start] != 0:
        raise Refused("unsupported key type")
    tag, seq_start, _ = _tlv(spki, bits_start + 1)
    if tag != 0x30:
        raise Refused("unsupported key type")
    tag, n_start, n_end = _tlv(spki, seq_start)
    if tag != 0x02:
        raise Refused("unsupported key type")
    return int.from_bytes(spki[n_start:n_end], "big").bit_length()


@dataclass(frozen=True)
class AuthData:
    raw: bytes
    rp_id_hash: bytes
    flags: int
    counter: int
    cred_id: bytes | None   # from the attested credential data (registration), else None

    @property
    def up(self):
        return bool(self.flags & UP)

    @property
    def uv(self):
        return bool(self.flags & UV)

    @property
    def at(self):
        return bool(self.flags & AT)


def parse_auth_data(raw):
    """rpIdHash (32) ‖ flags (1) ‖ signCount (4) ‖ [aaguid (16) ‖ credIdLen (2) ‖ credId ‖ COSE key] ‖ [extensions]. The COSE
    key and the extensions are not parsed."""
    if not isinstance(raw, (bytes, bytearray)) or len(raw) < 37:
        raise Refused("malformed authenticator data")
    raw = bytes(raw)
    flags, counter, cred_id = raw[32], int.from_bytes(raw[33:37], "big"), None
    if flags & AT:
        if len(raw) < 55:
            raise Refused("malformed authenticator data")
        n = int.from_bytes(raw[53:55], "big")
        if n < 1 or n > 1023 or len(raw) < 55 + n:
            raise Refused("malformed authenticator data")
        cred_id = raw[55:55 + n]
    return AuthData(raw, raw[:32], flags, counter, cred_id)


def parse_client_data(raw):
    """The clientDataJSON as a dict with `type`, `challenge` and `origin` strings."""
    try:
        d = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError, AttributeError, RecursionError) as e:
        raise Refused("malformed client data") from e
    if not isinstance(d, dict) or not all(isinstance(d.get(k), str) for k in ("type", "challenge", "origin")):
        raise Refused("malformed client data")
    return d


def _fields(body, names):
    if not isinstance(body, dict):
        raise Refused("malformed request")
    return [unb64u(body.get(n), n) for n in names]


def _check_rp_and_flags(ad, rp_id):
    if not hmac.compare_digest(ad.rp_id_hash, hashlib.sha256(rp_id.encode()).digest()):
        raise Refused("wrong relying party")
    if not ad.up:
        raise Refused("no user presence")
    if not ad.uv:
        raise Refused("no user verification")


def _check_client(cd, take_challenge, origin, typ):
    if not take_challenge(cd["challenge"]):
        raise Refused("challenge unknown, used or expired")
    # crossOrigin / topOrigin: the ceremony ran in a frame another site embedded — the origin field alone would match (INF-259 M3)
    if cd["origin"] != origin or cd.get("crossOrigin") not in (None, False) or cd.get("topOrigin") not in (None, origin):
        raise Refused("wrong origin")
    if cd["type"] != typ:
        raise Refused("wrong type")


def check_registration(body, take_challenge, origin, rp_id):
    """The page's registration ({id, spki, alg, authData, clientDataJSON}) → the credential record to store
    ({id, spki, alg, counter}); Refused with the reason otherwise."""
    ad_raw, cd_raw, cred_id = _fields(body, ("authData", "clientDataJSON", "id"))
    ad = parse_auth_data(ad_raw)
    _check_rp_and_flags(ad, rp_id)
    if not ad.at or ad.cred_id is None or not hmac.compare_digest(ad.cred_id, cred_id) or not cred_id:
        raise Refused("credential id and attested data disagree")
    _check_client(parse_client_data(cd_raw), take_challenge, origin, "webauthn.create")
    try:
        spki = base64.b64decode(body.get("spki") or "", validate=True)
    except (binascii.Error, ValueError, TypeError) as e:
        raise Refused("malformed spki") from e
    alg = key_alg(spki)
    if body.get("alg") not in (None, alg):
        raise Refused("key type and algorithm disagree")
    if alg == RS256 and rsa_bits(spki) < RSA_MIN_BITS:   # INF-259 M3(a) #8
        raise Refused("RSA key too small")
    return {"id": b64u(cred_id), "spki": base64.b64encode(spki).decode(), "alg": alg, "counter": ad.counter}


def check_assertion(cred, body, take_challenge, origin, rp_id, backend=None):
    """The page's assertion ({id, authData, clientDataJSON, signature}) against the stored credential (None = unknown id) →
    the counter to store; Refused with the design's reason otherwise. The checks run in the design's order."""
    ad_raw, cd_raw, sig = _fields(body, ("authData", "clientDataJSON", "signature"))
    if not cred:
        raise Refused("unknown credential")
    ad = parse_auth_data(ad_raw)
    _check_rp_and_flags(ad, rp_id)
    _check_client(parse_client_data(cd_raw), take_challenge, origin, "webauthn.get")
    try:
        spki = base64.b64decode(cred["spki"], validate=True)
    except (binascii.Error, ValueError, TypeError, KeyError) as e:
        raise Refused("stored credential unreadable") from e
    if not verify_signature(spki, cred.get("alg"), ad.raw + hashlib.sha256(cd_raw).digest(), sig, backend):
        raise Refused("bad signature")
    stored = int(cred.get("counter") or 0)
    if (ad.counter or stored) and ad.counter <= stored:   # 0 = 0 only for a synced passkey that never counted
        raise Refused("counter went backwards (a cloned authenticator?)")
    return ad.counter


def verify_signature(spki, alg, message, signature, backend=None):
    """True when `signature` is `alg`'s signature of `message` under the SPKI key; False for a wrong key type, a wrong
    algorithm, a broken signature. Refused only for a forced backend that is not available."""
    backend = backend or default_backend()
    try:
        if key_alg(spki) != alg:
            return False
    except Refused:
        return False
    if not isinstance(signature, (bytes, bytearray)) or not signature or len(signature) > 4096:
        return False
    if backend == "cryptography":
        if not have_cryptography():
            raise Refused("cryptography is not installed here")
        return _verify_cryptography(spki, alg, bytes(message), bytes(signature))
    if backend == "openssl":
        return _verify_openssl(spki, alg, bytes(message), bytes(signature))
    raise Refused(f"unknown backend {backend!r}")


def _verify_cryptography(spki, alg, message, signature):
    from cryptography.exceptions import InvalidSignature, UnsupportedAlgorithm
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec, ed25519, padding, rsa
    from cryptography.hazmat.primitives.serialization import load_der_public_key
    try:
        key = load_der_public_key(bytes(spki))
        if alg == ES256 and isinstance(key, ec.EllipticCurvePublicKey) and isinstance(key.curve, ec.SECP256R1):
            key.verify(signature, message, ec.ECDSA(hashes.SHA256()))
        elif alg == EDDSA and isinstance(key, ed25519.Ed25519PublicKey):
            key.verify(signature, message)
        elif alg == RS256 and isinstance(key, rsa.RSAPublicKey):
            key.verify(signature, message, padding.PKCS1v15(), hashes.SHA256())
        else:
            return False
        return True
    except (InvalidSignature, UnsupportedAlgorithm, ValueError, TypeError):
        return False


def _verify_openssl(spki, alg, message, signature):
    """`openssl pkeyutl -verify -rawin [-digest sha256]` over files in a private temp dir: exit 0 is the only yes."""
    exe = shutil.which("openssl")
    if not exe:
        raise Refused("neither cryptography nor openssl is available here")
    d = tempfile.mkdtemp(prefix="afos-webauthn-")
    try:
        paths = {}
        for name, data in (("spki", spki), ("msg", message), ("sig", signature)):
            paths[name] = os.path.join(d, name)
            with open(paths[name], "wb") as fh:
                fh.write(data)
        argv = [exe, "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", paths["spki"], "-rawin",
                "-in", paths["msg"], "-sigfile", paths["sig"]]
        if alg != EDDSA:
            argv += ["-digest", "sha256"]
        try:
            r = subprocess.run(argv, capture_output=True, timeout=_OPENSSL_TIMEOUT)
        except (OSError, subprocess.SubprocessError):
            return False
        return r.returncode == 0 and b"Verified Successfully" in r.stdout
    finally:
        shutil.rmtree(d, ignore_errors=True)
