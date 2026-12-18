"""aos/webauthn.py (CFG-1302 S4, design §4 "Passkey (WebAuthn) in the stdlib server"): the verifier, against fixtures signed
by test keys made in the test (tests/webauthn_fixture.py) — ES256, EdDSA and RS256. Registration takes the page's
getPublicKey() SPKI and getAuthenticatorData(); a login is checked in the design's order — rpIdHash, the UP and UV flags, the
single-use challenge, the origin, the type, then the signature over authData ‖ SHA-256(clientDataJSON); the counter counts
only when it is non-zero. The signature check runs on `cryptography` where it imports and on `openssl pkeyutl -verify`
otherwise — the test box has no `cryptography`, so the fallback is what is proven here; the other path runs where it can."""
import base64
import hashlib
import secrets

import pytest

from aos import webauthn
from webauthn_fixture import ALGS, ORIGIN, RP_ID, UP, UV, Authenticator, b64u

HAVE_CRYPTO = webauthn.have_cryptography()
BACKENDS = ["openssl"] + (["cryptography"] if HAVE_CRYPTO else [])


@pytest.fixture(scope="module", params=list(ALGS))
def authn(request, tmp_path_factory):
    return Authenticator(request.param, str(tmp_path_factory.mktemp("keys")))


def _challenge():
    return b64u(secrets.token_bytes(32))


def _taker(expected):
    """The store's single-use challenge: the first take of the expected one is True, every other take False."""
    seen = []

    def take(ch):
        ok = ch == expected and ch not in seen
        seen.append(ch)
        return ok
    return take


# ---- the signature check itself ---------------------------------------------------------------------------------------

@pytest.mark.parametrize("backend", BACKENDS)
def test_a_signature_over_the_message_verifies_and_a_changed_byte_does_not(authn, backend):
    msg = b"authData" + hashlib.sha256(b"clientDataJSON").digest()
    sig = authn.sign(msg)
    assert webauthn.verify_signature(authn.spki, ALGS[authn.alg], msg, sig, backend=backend) is True
    assert webauthn.verify_signature(authn.spki, ALGS[authn.alg], msg + b"x", sig, backend=backend) is False
    bad = bytearray(sig)
    bad[-1] ^= 0x01
    assert webauthn.verify_signature(authn.spki, ALGS[authn.alg], msg, bytes(bad), backend=backend) is False
    assert webauthn.verify_signature(authn.spki, ALGS[authn.alg], msg, b"", backend=backend) is False
    other = Authenticator(authn.alg, authn.dir)
    assert webauthn.verify_signature(other.spki, ALGS[authn.alg], msg, sig, backend=backend) is False, "another key of the same type"


def test_the_backend_follows_what_is_installed():
    assert webauthn.default_backend() == ("cryptography" if HAVE_CRYPTO else "openssl")
    if not HAVE_CRYPTO:
        print("cryptography is not importable here: the openssl pkeyutl fallback is the path proven in this box")


@pytest.mark.skipif(HAVE_CRYPTO, reason="the fallback is forced only where cryptography is absent anyway")
def test_without_cryptography_the_fallback_is_the_default_and_a_forced_cryptography_backend_is_refused(authn):
    msg = b"m"
    with pytest.raises(webauthn.Refused):
        webauthn.verify_signature(authn.spki, ALGS[authn.alg], msg, authn.sign(msg), backend="cryptography")


def test_the_key_type_is_read_from_the_spki_and_must_match_the_algorithm(authn):
    assert webauthn.key_alg(authn.spki) == ALGS[authn.alg]
    other = [a for a in ALGS if a != authn.alg][0]
    assert webauthn.key_alg(Authenticator(other, authn.dir).spki) != ALGS[authn.alg]
    with pytest.raises(webauthn.Refused):
        webauthn.key_alg(b"\x30\x03\x02\x01\x01")
    with pytest.raises(webauthn.Refused):
        webauthn.key_alg(b"")


def _spki(argv_gen, workdir):
    import os
    import subprocess
    key = os.path.join(workdir, "k.pem")
    subprocess.run(argv_gen + ["-out", key], check=True, capture_output=True)
    return subprocess.run(["openssl", "pkey", "-in", key, "-pubout", "-outform", "DER"], check=True, capture_output=True).stdout


def test_the_key_type_is_read_at_its_structural_position_not_by_scanning(tmp_path):
    """Review 2026-12-18 #7: the OID was found by a substring scan of the first 48 bytes, so an RSA key whose modulus began
    with 06 03 2b 65 70 was taken for Ed25519. The AlgorithmIdentifier is parsed where DER puts it, and nothing else counts."""
    rsa = Authenticator("RS256", str(tmp_path)).spki
    # 30 82 01 22 | 30 0d 06 09 <rsaEncryption> 05 00 | 03 82 01 0f 00 30 82 01 0a 02 82 01 01 00 <modulus>: the modulus starts at byte 33
    assert rsa[:4] == b"\x30\x82\x01\x22" and rsa[4:19] == b"\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01\x05\x00" and rsa[19:33].startswith(b"\x03\x82\x01\x0f\x00")
    doctored = bytearray(rsa)
    doctored[33:38] = b"\x06\x03\x2b\x65\x70"   # the Ed25519 OID's bytes, inside the modulus
    assert webauthn.key_alg(bytes(doctored)) == webauthn.RS256
    assert webauthn.key_alg(Authenticator("ES256", str(tmp_path)).spki) == webauthn.ES256
    assert webauthn.key_alg(Authenticator("EdDSA", str(tmp_path)).spki) == webauthn.EDDSA
    p384 = _spki(["openssl", "ecparam", "-genkey", "-name", "secp384r1", "-noout"], str(tmp_path))
    with pytest.raises(webauthn.Refused):
        webauthn.key_alg(p384), "id-ecPublicKey with another curve is not ES256"
    ed448 = _spki(["openssl", "genpkey", "-algorithm", "ed448"], str(tmp_path))
    with pytest.raises(webauthn.Refused):
        webauthn.key_alg(ed448)
    # the Ed25519 OID in the key bits of an Ed448 SPKI, not in the AlgorithmIdentifier: still not Ed25519
    bogus = bytearray(ed448)
    bogus[12:17] = b"\x06\x03\x2b\x65\x70"
    with pytest.raises(webauthn.Refused):
        webauthn.key_alg(bytes(bogus))
    ec = Authenticator("ES256", str(tmp_path)).spki
    for broken in (ec[:-1], ec + b"\x00", b"\x30\x82\xff\xff" + ec[4:], ec[:2] + b"\x31" + ec[3:], ec[:4] + b"\x30\x80" + ec[6:]):
        with pytest.raises(webauthn.Refused):
            webauthn.key_alg(broken)


def test_a_signature_with_the_wrong_algorithm_for_the_key_is_refused_not_an_error(authn):
    msg = b"m"
    sig = authn.sign(msg)
    for alg in ALGS.values():
        if alg != ALGS[authn.alg]:
            assert webauthn.verify_signature(authn.spki, alg, msg, sig) is False
    assert webauthn.verify_signature(authn.spki, -35, msg, sig) is False, "an algorithm the server does not offer"


# ---- authenticator data and client data -------------------------------------------------------------------------------

def test_authenticator_data_is_read_without_cbor(authn):
    ad = webauthn.parse_auth_data(authn.auth_data(counter=7))
    assert ad.rp_id_hash == hashlib.sha256(RP_ID.encode()).digest() and ad.up and ad.uv and ad.counter == 7 and ad.cred_id is None
    reg = webauthn.parse_auth_data(authn.auth_data(attested=True))
    assert reg.cred_id == authn.cred_id and reg.at
    assert not webauthn.parse_auth_data(authn.auth_data(flags=UP)).uv
    for raw in (b"", b"\x00" * 36, hashlib.sha256(b"x").digest() + bytes([UP | UV | 0x40]) + b"\x00" * 4 + b"\x00" * 10):
        with pytest.raises(webauthn.Refused):
            webauthn.parse_auth_data(raw)


def test_client_data_must_be_a_json_object_with_the_three_strings():
    cd = webauthn.parse_client_data(Authenticator.client_data("webauthn.get", "abc"))
    assert (cd["type"], cd["challenge"], cd["origin"]) == ("webauthn.get", "abc", ORIGIN)
    for raw in (b"", b"[]", b"null", b"{", b'{"type": 1, "challenge": "a", "origin": "o"}', b'{"type": "webauthn.get"}', "{\"type\": \"☃\"}".encode("utf-16")):
        with pytest.raises(webauthn.Refused):
            webauthn.parse_client_data(raw)


# ---- registration -----------------------------------------------------------------------------------------------------

def test_a_registration_gives_a_credential_record(authn):
    ch = _challenge()
    rec = webauthn.check_registration(authn.register(ch), _taker(ch), ORIGIN, RP_ID)
    assert rec["id"] == authn.id and rec["alg"] == ALGS[authn.alg] and rec["counter"] == 0
    assert base64.b64decode(rec["spki"]) == authn.spki


@pytest.mark.parametrize("what", ["rp", "origin", "type", "challenge", "uv", "up", "cred-id", "alg", "spki", "no-at"])
def test_a_bad_registration_is_refused(authn, what):
    ch = _challenge()
    body, take = authn.register(ch), _taker(ch)
    if what == "rp":
        body = authn.register(ch, rp_id="evil.example.org")
    elif what == "origin":
        body = authn.register(ch, origin="https://evil.example.org")
    elif what == "type":
        body = authn.register(ch, typ="webauthn.get")
    elif what == "challenge":
        body = authn.register(_challenge())
    elif what == "uv":
        body = authn.register(ch, flags=UP)
    elif what == "up":
        body = authn.register(ch, flags=UV)
    elif what == "cred-id":
        body["id"] = b64u(secrets.token_bytes(16))
    elif what == "alg":
        body["alg"] = [a for a in ALGS.values() if a != ALGS[authn.alg]][0]
    elif what == "spki":
        body["spki"] = base64.b64encode(b"\x30\x03\x02\x01\x01").decode()
    elif what == "no-at":
        body["authData"] = b64u(authn.auth_data(attested=False))
    with pytest.raises(webauthn.Refused):
        webauthn.check_registration(body, take, ORIGIN, RP_ID)


# ---- login ------------------------------------------------------------------------------------------------------------

def _cred(authn, counter=0):
    return {"id": authn.id, "spki": base64.b64encode(authn.spki).decode(), "alg": ALGS[authn.alg], "counter": counter}


@pytest.mark.parametrize("backend", BACKENDS)
def test_a_valid_assertion_is_accepted_for_each_algorithm(authn, backend):
    ch = _challenge()
    assert webauthn.check_assertion(_cred(authn), authn.assertion(ch), _taker(ch), ORIGIN, RP_ID, backend=backend) == 0


@pytest.mark.parametrize("what", ["rp", "uv", "up", "challenge", "reused", "origin", "type", "signature", "other-key", "unknown"])
def test_a_bad_assertion_is_refused_with_the_design_s_reason(authn, what):
    ch = _challenge()
    cred, take, body = _cred(authn), _taker(ch), authn.assertion(ch)
    if what == "rp":
        body = authn.assertion(ch, rp_id="evil.example.org")
    elif what == "uv":
        body = authn.assertion(ch, flags=UP)
    elif what == "up":
        body = authn.assertion(ch, flags=UV)
    elif what == "challenge":
        body = authn.assertion(_challenge())
    elif what == "reused":
        assert webauthn.check_assertion(cred, body, take, ORIGIN, RP_ID) == 0
    elif what == "origin":
        body = authn.assertion(ch, origin="https://afos.example.org:8443")
    elif what == "type":
        body = authn.assertion(ch, typ="webauthn.create")
    elif what == "signature":
        body = authn.assertion(ch, signature=b"\x30\x06\x02\x01\x01\x02\x01\x01")
    elif what == "other-key":
        body = Authenticator(authn.alg, authn.dir).assertion(ch)
        body["id"] = authn.id
    elif what == "unknown":
        cred = None
    with pytest.raises(webauthn.Refused) as e:
        webauthn.check_assertion(cred, body, take, ORIGIN, RP_ID)
    print(what, "→", e.value)
    expect = {"rp": "relying party", "uv": "user verification", "up": "user presence", "challenge": "challenge", "reused": "challenge",
              "origin": "origin", "type": "type", "signature": "signature", "other-key": "signature", "unknown": "unknown credential"}[what]
    assert expect in str(e.value)


def test_the_checks_run_in_the_design_s_order(authn):
    """A wrong rpIdHash is reported before a missing UV, that before a bad challenge, that before the origin, the type, the
    signature — and the challenge is NOT consumed by an assertion that fails before the challenge step."""
    ch = _challenge()
    take = _taker(ch)
    with pytest.raises(webauthn.Refused, match="relying party"):
        webauthn.check_assertion(_cred(authn), authn.assertion(_challenge(), rp_id="x.example", flags=0, origin="o", typ="t"), take, ORIGIN, RP_ID)
    with pytest.raises(webauthn.Refused, match="user presence"):
        webauthn.check_assertion(_cred(authn), authn.assertion(_challenge(), flags=0, origin="o", typ="t"), take, ORIGIN, RP_ID)
    with pytest.raises(webauthn.Refused, match="user verification"):
        webauthn.check_assertion(_cred(authn), authn.assertion(_challenge(), flags=UP, origin="o", typ="t"), take, ORIGIN, RP_ID)
    with pytest.raises(webauthn.Refused, match="challenge"):
        webauthn.check_assertion(_cred(authn), authn.assertion(_challenge(), origin="o", typ="t"), take, ORIGIN, RP_ID)
    with pytest.raises(webauthn.Refused, match="origin"):
        webauthn.check_assertion(_cred(authn), authn.assertion(ch, origin="o", typ="t"), take, ORIGIN, RP_ID)
    ch2 = _challenge()
    with pytest.raises(webauthn.Refused, match="type"):
        webauthn.check_assertion(_cred(authn), authn.assertion(ch2, typ="t"), _taker(ch2), ORIGIN, RP_ID)


def test_the_counter_counts_once_it_has_counted(authn):
    """A synced passkey reports 0 forever and is not counted; an authenticator that has counted must keep counting — a 0
    after a stored count is the clone signal too (review 2026-12-18 #8)."""
    cred = _cred(authn, counter=0)
    ch = _challenge()
    assert webauthn.check_assertion(cred, authn.assertion(ch, counter=0), _taker(ch), ORIGIN, RP_ID) == 0, "a synced passkey reports 0 forever"
    ch = _challenge()
    assert webauthn.check_assertion(cred, authn.assertion(ch, counter=5), _taker(ch), ORIGIN, RP_ID) == 5, "a counting authenticator starts counting"
    cred = _cred(authn, counter=5)
    ch = _challenge()
    assert webauthn.check_assertion(cred, authn.assertion(ch, counter=6), _taker(ch), ORIGIN, RP_ID) == 6
    for n in (5, 4, 1, 0):
        ch = _challenge()
        with pytest.raises(webauthn.Refused, match="counter"):
            webauthn.check_assertion(cred, authn.assertion(ch, counter=n), _taker(ch), ORIGIN, RP_ID)


def test_junk_bodies_are_refused_not_errors(authn):
    for body in (None, [], "x", {}, {"id": 1}, {"id": authn.id, "authData": "!!", "clientDataJSON": "e30", "signature": "AA"},
                 {"id": authn.id, "authData": b64u(authn.auth_data()), "clientDataJSON": "e30", "signature": "A"}):
        with pytest.raises(webauthn.Refused):
            webauthn.check_assertion(_cred(authn), body, _taker("x"), ORIGIN, RP_ID)
        with pytest.raises(webauthn.Refused):
            webauthn.check_registration(body, _taker("x"), ORIGIN, RP_ID)
