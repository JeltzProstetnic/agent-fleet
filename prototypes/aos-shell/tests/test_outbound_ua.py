"""CFG-1343 part 2: AFOS names itself to every Internet API it calls. Measured 2026-12-07: api.perplexity.ai (Cloudflare in
front) answered 403 to a urllib request carrying no User-Agent of its own (urllib's default "Python-urllib/3.x") and 200 to the
same request, same key, same body, with a User-Agent set. So every client in aos/ that leaves the LAN sends AFOS's User-Agent
(the app's name only, no person, machine or address) and Accept: application/json: the Perplexity brain (an installation's
own members, the local Coordinator's research) and the AFD reads (infra._afd_get, nightcare.read_leases: the AFD over the
Internet). Loopback and LAN clients (LM Studio, the Z8, the voice assistant's shell API) stay as they are; deps.py already names itself, websites.py
sends a browser's. No real API is called: a local fake refuses as Cloudflare does; the key is a test string in a temp file."""
import getpass
import json
import os
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from aos import brains, infra, nightcare, outbound

ANSWER = {"choices": [{"message": {"content": "Zirconia is fine [1]."}}]}
LEASES = {"capacity": 18420, "used": 0, "free": 18420, "unit": "MiB", "active": [], "queue": []}


class Cloudflared:
    """A local server that refuses with 403, as Cloudflare does, a request without a User-Agent or with urllib's default one;
    any other gets `reply` as JSON. What each request carried (path, User-Agent, Accept, Authorization) is kept in `seen`."""

    def __init__(self, reply):
        self.reply, self.seen = reply, []
        fake = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _answer(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                ua = self.headers.get("User-Agent") or ""
                fake.seen.append({"path": self.path, "ua": ua, "accept": self.headers.get("Accept"),
                                  "auth": self.headers.get("Authorization")})
                blocked = not ua or ua.startswith("Python-urllib")
                b = b"<html><title>Attention Required! | Cloudflare</title></html>" if blocked else json.dumps(fake.reply).encode()
                self.send_response(403 if blocked else 200)
                self.send_header("Content-Type", "text/html" if blocked else "application/json")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

            do_GET = do_POST = _answer

        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.srv.server_address[1]}"

    def stop(self):
        self.srv.shutdown()
        self.srv.server_close()


@pytest.fixture
def cloud():
    f = Cloudflared(ANSWER)
    yield f
    f.stop()


def test_the_user_agent_names_the_app_only_and_the_headers_add_accept_json():
    ua = outbound.USER_AGENT
    assert ua == "afos/0.1 (+agent-fleet)" and not ua.startswith("Python-urllib")
    # no person, machine or address: not this user's login, host name or home, no mail address, no LAN address
    mine = {getpass.getuser().lower(), socket.gethostname().lower(), os.path.expanduser("~").lower()}
    assert not any(w in ua.lower() for w in {w for w in mine if len(w) > 2} | {"@", "desktop-", "192.168.", "10.0."})
    assert outbound.headers() == {"User-Agent": ua, "Accept": "application/json"}
    assert outbound.headers({"Authorization": "Bearer t", "Content-Type": "application/json"}) == {
        "User-Agent": ua, "Accept": "application/json", "Authorization": "Bearer t", "Content-Type": "application/json"}


def test_the_fake_refuses_urllibs_own_request_as_cloudflare_did(cloud):
    """The fake is only a proof if a plain urllib request fails against it — the measured 403."""
    import urllib.error
    import urllib.request
    with pytest.raises(urllib.error.HTTPError) as e:
        urllib.request.urlopen(urllib.request.Request(cloud.base + "/chat/completions", data=b"{}"), timeout=5)
    assert e.value.code == 403 and cloud.seen[0]["ua"].startswith("Python-urllib")


def test_the_perplexity_brain_gets_past_cloudflare_with_afos_user_agent_and_accept_json(cloud, tmp_path):
    keyfile = tmp_path / "api-key"
    keyfile.write_text("pplx-test-key\n")
    text, sources = brains.PerplexityBrain(base_url=cloud.base, key_file=str(keyfile)).chat("sys", [{"role": "user", "content": "q"}])
    print(cloud.seen)
    assert (text, sources) == ("Zirconia is fine [1].", [])
    req = cloud.seen[-1]
    assert (req["path"], req["ua"], req["accept"]) == ("/chat/completions", outbound.USER_AGENT, "application/json")
    assert req["auth"] == "Bearer pplx-test-key"


def test_the_afd_reads_send_afos_user_agent_and_accept_json_and_keep_the_token(tmp_path, monkeypatch):
    afd = Cloudflared(LEASES)
    env = tmp_path / ".afd-env"
    env.write_text(f"AFD_URL={afd.base}\nAFD_TOKEN=fixture-token\n")
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("AFD_URL", raising=False)
    try:
        got = (infra._afd_get("/api/resources/gpu%3Awsl-4090"), nightcare.read_leases(str(env)))
    finally:
        afd.stop()
    print(afd.seen)
    assert got == (LEASES, LEASES)
    assert [(s["ua"], s["accept"], s["auth"]) for s in afd.seen] == [(outbound.USER_AGENT, "application/json", "Bearer fixture-token")] * 2
