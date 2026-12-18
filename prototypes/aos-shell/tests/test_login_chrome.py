"""CFG-1302 S4: the login and enrol page in a real headless Chrome at a phone's size, with Chromium's virtual authenticator
(tests/login.check.mjs) — the real navigator.credentials.create() and .get(), so the bodies login.js and pubauth.js post are a
real browser's getPublicKey(), getAuthenticatorData(), clientDataJSON and signature. They are then run through
aos/webauthn.py's verifier here, with the page's own origin (http://localhost:<port>, a secure context) and RP ID "localhost":
a real registration and a real assertion are accepted, the counter rule holds. The layout: the one button thumb-sized and
inside the 412 px screen, nothing overflowing, the enrol page naming its mode and refusing a link without a token.

The server is test_qpin_chrome.py's offline plain listener (its /auth routes do not exist there: the check answers them). Skipped
without node and the full Chrome, as every *_chrome.py test (CFG-1412: Chrome tests may flake under load)."""
import base64
import hashlib
import json
import os
import shutil
import subprocess

import pytest

from aos import webauthn
from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
TOKEN = "testtoken0123456789abcdefABCDEF"


def _run(desk):
    r = subprocess.run(["node", os.path.join(HERE, "login.check.mjs"), desk["base"].replace("127.0.0.1", "localhost"), TOKEN],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps({k: v for k, v in out.items() if k != "posted"}, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    return out


def _taker(expected):
    seen = []

    def take(ch):
        ok = ch == expected and ch not in seen
        seen.append(ch)
        return ok
    return take


def test_a_real_browser_enrols_and_logs_in_and_the_verifier_accepts_what_it_sent(desk):  # noqa: F811
    out = _run(desk)
    origin = out["origin"]
    assert origin.startswith("http://localhost:")
    # the page: the phone layout, one thumb-sized button inside the screen
    for name in ("enrol", "login", "noToken"):
        lay = out[name]
        assert lay["vw"] == 412 and lay["docOverflowX"] <= 0, (name, lay)
        go = lay["go"]
        assert go["shown"] and go["h"] >= 44 and go["l"] >= 0 and go["r"] <= 412, (name, go)
    assert out["enrol"]["go"]["text"] == "Add this device" and out["enrol"]["go"]["disabled"] is False
    assert out["login"]["go"]["text"] == "Sign in with your passkey"
    assert out["noToken"]["go"]["disabled"] is True and "no token" in out["noToken"]["why"]["text"]
    assert out["afterEnrol"] == "/" and out["afterLogin"] == "/", "after each the page opens AFOS"
    assert [c["flow"] for c in out["posted"]["challenges"]] == ["register", "login"] and out["posted"]["challenges"][0]["token"] == TOKEN
    # the registration a real Chromium made, through the server's verifier
    reg = out["posted"]["register"]
    assert reg["token"] == TOKEN and reg["kind"] == "phone" and reg["alg"] == -7, reg
    rec = webauthn.check_registration(reg, _taker(out["C1"]), origin, "localhost")
    assert rec["id"] == reg["id"] and rec["alg"] == webauthn.ES256
    spki = base64.b64decode(rec["spki"])
    assert webauthn.key_alg(spki) == webauthn.ES256 and len(spki) == 91, "a P-256 SubjectPublicKeyInfo from getPublicKey()"
    ad = webauthn.parse_auth_data(webauthn.unb64u(reg["authData"]))
    assert ad.rp_id_hash == hashlib.sha256(b"localhost").digest() and ad.up and ad.uv and ad.at and ad.cred_id == webauthn.unb64u(reg["id"])
    # the assertion, through the verifier with that record
    log = out["posted"]["login"]
    assert log["id"] == reg["id"] and log["kind"] == "phone"
    counter = webauthn.check_assertion(rec, log, _taker(out["C2"]), origin, "localhost")
    assert counter >= 1, "Chromium's virtual authenticator counts"
    with pytest.raises(webauthn.Refused, match="challenge"):
        webauthn.check_assertion(rec, log, _taker("other"), origin, "localhost")
    with pytest.raises(webauthn.Refused, match="origin"):
        webauthn.check_assertion(rec, log, _taker(out["C2"]), "https://afos.example.org", "localhost")
    with pytest.raises(webauthn.Refused, match="relying party"):
        webauthn.check_assertion(rec, log, _taker(out["C2"]), origin, "afos.example.org")
    cd = json.loads(webauthn.unb64u(log["clientDataJSON"]))
    assert cd["type"] == "webauthn.get" and cd["origin"] == origin and cd["challenge"] == out["C2"]
