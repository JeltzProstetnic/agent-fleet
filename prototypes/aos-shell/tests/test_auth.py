"""aos/auth.py (CFG-1302 S4, design §4): the passkey store behind the public listener — enrolment tokens (one-time links,
10 minutes), the 2-minute single-use challenges bound to the pre-login cookie, the credentials and the session table under
state/auth/ (0600), the `__Host-afos` cookie with its flags, and the lifetimes of Q-1302-8: 30 days; a desktop session is
re-checked after 12 h idle; a phone session locks when the page goes behind another app. Plus tools/afos-enrol.py, the CLI."""
import json
import os
import stat
import subprocess
import sys

import pytest

from aos import auth

HERE = os.path.dirname(os.path.abspath(__file__))
CLI = os.path.join(os.path.dirname(HERE), "tools", "afos-enrol.py")
DAY, HOUR = 86400, 3600


class Clock:
    def __init__(self, t=1_800_000_000.0):
        self.t = float(t)

    def __call__(self):
        return self.t

    def tick(self, s):
        self.t += s


@pytest.fixture
def store(tmp_path):
    clock = Clock()
    return auth.Auth(str(tmp_path / "state"), now=clock), clock


def _mode(path):
    return stat.S_IMODE(os.stat(path).st_mode)


# ---- cookies ----------------------------------------------------------------------------------------------------------

def test_the_session_cookie_carries_the_design_s_flags():
    assert auth.set_cookie(auth.SESSION_COOKIE, "abc", auth.MAX_AGE) == "__Host-afos=abc; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=2592000"
    assert auth.set_cookie(auth.PRE_COOKIE, "p", auth.PRE_TTL) == "__Host-afos-pre=p; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=600"
    assert auth.clear_cookie(auth.SESSION_COOKIE) == "__Host-afos=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0"
    assert auth.MAX_AGE == 30 * DAY and auth.DESKTOP_IDLE == 12 * HOUR and auth.CHALLENGE_TTL == 120 and auth.ENROL_TTL == 600


def test_cookie_headers_are_read_tolerantly():
    assert auth.cookies("__Host-afos=abc; other=1") == {"__Host-afos": "abc", "other": "1"}
    assert auth.cookies("__Host-afos=abc;__Host-afos-pre=p") == {"__Host-afos": "abc", "__Host-afos-pre": "p"}
    assert auth.cookies(None) == {} and auth.cookies("") == {} and auth.cookies("junk") == {}
    assert auth.cookies("a=1; =x; b") == {"a": "1"}
    assert auth.cookies("x=" + "y" * 5000) == {}, "nothing that long is ours"


# ---- files ------------------------------------------------------------------------------------------------------------

def test_everything_under_state_auth_is_private(store):
    a, _ = store
    a.enrol_token("phone")
    a.add_credential({"id": "c1", "spki": "AA==", "alg": -7, "counter": 0}, "phone")
    a.new_session("c1", "phone")
    assert _mode(a.dir) == 0o700
    for name in ("enrol.json", "credentials.json", "sessions.json"):
        assert _mode(os.path.join(a.dir, name)) == 0o600, name
    with open(os.path.join(a.dir, "sessions.json")) as fh:
        raw = fh.read()
    assert "c1" in raw


def test_a_token_is_stored_hashed_never_in_clear(store):
    a, _ = store
    tok = a.enrol_token("x")
    with open(os.path.join(a.dir, "enrol.json")) as fh:
        assert tok not in fh.read()
    s = a.new_session("c", "phone")
    with open(os.path.join(a.dir, "sessions.json")) as fh:
        assert s not in fh.read()


# ---- enrolment tokens -------------------------------------------------------------------------------------------------

def test_an_enrolment_token_is_one_device_within_ten_minutes(store):
    a, clock = store
    tok = a.enrol_token("phone")
    assert len(tok) >= 32 and a.enrol_valid(tok) and not a.enrol_valid(tok + "x") and not a.enrol_valid("")
    clock.tick(auth.ENROL_TTL - 1)
    assert a.enrol_valid(tok)
    assert a.enrol_consume(tok) is True
    assert a.enrol_consume(tok) is False and not a.enrol_valid(tok), "one use"
    late = a.enrol_token("late")
    clock.tick(auth.ENROL_TTL + 1)
    assert not a.enrol_valid(late) and a.enrol_consume(late) is False
    assert a.enrol_tokens() == [], "expired and used ones are pruned"


def test_the_cli_s_process_and_the_server_share_the_tokens_through_the_file(tmp_path):
    clock = Clock()
    cli_side = auth.Auth(str(tmp_path / "state"), now=clock)
    server_side = auth.Auth(str(tmp_path / "state"), now=clock)
    tok = cli_side.enrol_token("deck")
    assert server_side.enrol_valid(tok) and server_side.enrol_consume(tok)
    assert not cli_side.enrol_valid(tok)


# ---- challenges -------------------------------------------------------------------------------------------------------

def test_a_challenge_is_single_use_two_minutes_and_bound_to_the_pre_login_cookie(store):
    a, clock = store
    ch = a.challenge("login", "pre-cookie-1")
    assert len(ch) >= 43 and ch != a.challenge("login", "pre-cookie-1"), "32 random bytes, base64url, never the same"
    assert a.take_challenge(ch, "login", "pre-cookie-2") is False, "another pre-login cookie: not its challenge (and it stays)"
    assert a.take_challenge(ch, "register", "pre-cookie-1") is False, "the other flow"
    assert a.take_challenge(ch, "login", "pre-cookie-1") is True
    assert a.take_challenge(ch, "login", "pre-cookie-1") is False, "single use"
    ch = a.challenge("login", "p")
    clock.tick(auth.CHALLENGE_TTL + 1)
    assert a.take_challenge(ch, "login", "p") is False, "two minutes"
    assert a.take_challenge("", "login", "p") is False and a.take_challenge(None, "login", "p") is False


def test_a_cookie_keeps_only_its_last_few_challenges(store):
    a, _ = store
    chs = [a.challenge("login", "p", "203.0.113.5") for _ in range(auth.PER_COOKIE + 1)]
    assert a.take_challenge(chs[0], "login", "p") is False, "its own oldest went when the fifth came"
    assert all(a.take_challenge(c, "login", "p") for c in chs[1:]), "the last PER_COOKIE are all live"
    assert auth.PER_COOKIE == 4


def test_a_flood_from_elsewhere_does_not_invalidate_a_victim_s_challenge(store):
    """Review 2026-12-18 #2: 64 anonymous POST /auth/challenge pushed the oldest challenge out of the table — the victim's
    fresh one, mid-login. Other cookies and other addresses can no longer touch it, however many they send."""
    a, _ = store
    victim = a.challenge("login", "victim-cookie", "203.0.113.5")
    # INF-259 M3(a) #3: the bucket is the address's /24 (IPv4) or /64 (IPv6), so one network fills only its own bucket
    flood = [a.challenge("login", f"cookie-{i}", f"198.51.100.{i % 250}") for i in range(3 * auth.MAX_CHALLENGES)]
    flood += [a.challenge("login", f"cookie6-{i}", f"2001:db8:1:2:{i:x}::1") for i in range(3 * auth.MAX_CHALLENGES)]
    assert sum(1 for c in flood if c) == 2 * auth.PER_IP, "one /24 and one /64: their buckets, nothing more"
    assert a.take_challenge(victim, "login", "victim-cookie") is True, "… and the victim's challenge is still there"


def test_a_full_table_evicts_the_oldest_instead_of_refusing_everybody(store):
    """INF-259 M3(a) #3: a flood from many networks (an IPv6 /48 holds 65536 /64s) filled the table and then every login got
    429. Now the table makes room — a challenge that is not its cookie's newest first, else the globally oldest — so a login
    always gets a challenge."""
    a, _ = store
    for i in range(auth.MAX_CHALLENGES + 50):
        a.challenge("login", f"cookie-{i}", f"2001:db8:{i // 65536:x}:{i % 65536:x}::1")
    late = a.challenge("login", "late-victim", "203.0.113.5")
    assert late is not None, "the table was full: room was made, no 429 for a newcomer"
    assert a.take_challenge(late, "login", "late-victim") is True
    assert len(a._challenges) <= auth.MAX_CHALLENGES


def test_one_address_is_refused_beyond_its_bucket_and_nobody_else_loses_anything(store):
    a, clock = store
    victim = a.challenge("login", "victim", "203.0.113.5")
    flood = [a.challenge("login", f"c{i}", "198.51.100.9") for i in range(auth.PER_IP + 5)]
    assert all(flood[:auth.PER_IP]) and not any(flood[auth.PER_IP:]), "PER_IP outstanding per client address, then None"
    assert a.challenge("login", "c-other", "198.51.100.10") is None, "the same /24 is the same bucket (INF-259 M3(a) #3)"
    assert a.challenge("login", "c-other", "198.51.101.10") is not None, "another network is not affected"
    assert a.take_challenge(victim, "login", "victim") is True
    assert all(a.take_challenge(c, "login", f"c{i}") for i, c in enumerate(flood[:auth.PER_IP])), "nothing of the flood's own was dropped either"
    for c in [a.challenge("login", f"d{i}", "198.51.100.9") for i in range(auth.PER_IP)]:
        assert c
    assert a.challenge("login", "late", "198.51.100.9") is None
    clock.tick(auth.CHALLENGE_TTL + 1)
    assert a.challenge("login", "late", "198.51.100.9") is not None, "expiry frees the bucket"
    assert a.challenge("login", "no-ip", None) and a.challenge("login", "no-ip-2", "unknown"), "PROXY UNKNOWN shares one bucket"


def test_the_global_cap_never_drops_a_cookie_s_newest_challenge(store, monkeypatch):
    monkeypatch.setattr(auth, "MAX_CHALLENGES", 8)
    monkeypatch.setattr(auth, "PER_IP", 100)
    a, _ = store
    victim = a.challenge("login", "victim", "ip-v")
    doubled = [a.challenge("register", "double", "ip-d") for _ in range(2)]
    assert all(a.challenge("login", f"c{i}", f"ip{i}") for i in range(5)), "the table is full now: 1 + 2 + 5"
    late = a.challenge("login", "late", "ip-l")
    assert late is not None, "room was made …"
    assert a.take_challenge(doubled[0], "register", "double") is False and a.take_challenge(doubled[1], "register", "double") is True, \
        "… by dropping the one challenge that was not its cookie's newest, first"
    assert a.challenge("login", "refill", "ip-r") is not None
    # INF-259 M3(a) #3: full again and every cookie has exactly one — the globally oldest goes, never a refusal for all
    later = a.challenge("login", "later", "ip-l2")
    assert later is not None and a.take_challenge(victim, "login", "victim") is False, "the oldest (the victim's) made room"
    assert a.take_challenge(late, "login", "late") is True and a.take_challenge(later, "login", "later") is True


# ---- credentials ------------------------------------------------------------------------------------------------------

def test_credentials_are_listed_without_their_keys_and_revoking_one_drops_its_sessions(store):
    a, clock = store
    assert a.credentials() == [] and a.credential("nope") is None
    handle = a.user_handle()
    assert len(handle) >= 16 and a.user_handle() == handle, "one user handle, kept"
    rec = a.add_credential({"id": "c1", "spki": "AA==", "alg": -7, "counter": 0}, "phone")
    a.add_credential({"id": "c2", "spki": "BB==", "alg": -8, "counter": 3}, "deck")
    assert rec["label"] == "phone" and rec["created"] == clock.t
    view = a.credentials()
    assert [(v["id"], v["label"], v["alg"]) for v in view] == [("c1", "phone", "ES256"), ("c2", "deck", "EdDSA")]
    assert all("spki" not in v for v in view)
    assert a.credential("c1")["spki"] == "AA=="
    s1, s2 = a.new_session("c1", "phone"), a.new_session("c2", "desktop")
    clock.tick(10)
    a.touch_credential("c1", 4)
    assert a.credential("c1")["counter"] == 4 and a.credential("c1")["last_used"] == clock.t
    assert a.revoke("c1") is True and a.revoke("c1") is False
    assert a.credential("c1") is None and a.session(s1) is None and a.session(s2) is not None
    with pytest.raises(ValueError):
        a.add_credential({"id": "c2", "spki": "BB==", "alg": -8, "counter": 0}, "again"), "a credential id is unique"


# ---- sessions ---------------------------------------------------------------------------------------------------------

def test_a_phone_session_lasts_thirty_days_and_locks_behind_another_app(store):
    a, clock = store
    tok = a.new_session("c1", "phone", "my phone")
    assert len(tok) >= 43, "32 random bytes"
    rec = a.session(tok)
    assert rec and rec["kind"] == "phone" and rec["cred"] == "c1" and rec["locked"] is False
    for _ in range(29 * 2):   # used twice a day: 29 days
        clock.tick(12 * HOUR)
        assert a.session(tok) is not None, "a phone used within 12 h stays signed in"
    clock.tick(2 * DAY)
    assert a.session(tok) is None, "30 days"
    tok = a.new_session("c1", "phone")
    clock.tick(auth.DESKTOP_IDLE + 60)
    assert a.session(tok) is None, "INF-259 M3(a) #1: a phone idle longer than 12 h asks for the passkey again, as a desktop does"
    tok = a.new_session("c1", "phone")
    assert a.lock(tok) is True and a.session(tok) is None, "locked: the next request is refused until a fresh assertion"
    assert a.lock(tok) is True, "locking twice is fine"
    assert a.lock("nope") is False
    assert a.logout(tok) is True and a.logout(tok) is False
    assert a.session(None) is None and a.session("") is None and a.session("x" * 100) is None


def test_a_desktop_session_is_rechecked_after_twelve_idle_hours(store):
    a, clock = store
    tok = a.new_session("c1", "desktop")
    for _ in range(5):
        clock.tick(11 * HOUR)
        assert a.session(tok) is not None, "each request within 12 h keeps it alive"
    clock.tick(12 * HOUR + 1)
    assert a.session(tok) is None, "12 h idle: the passkey is asked again"
    tok = a.new_session("c1", "desktop")
    for _ in range(2):   # a hidden page's alive beat is not his activity: it reads the session but does not refresh it
        clock.tick(5 * HOUR)
        assert a.session(tok, touch=False) is not None
    clock.tick(5 * HOUR)
    assert a.session(tok) is None, "15 h of beats only: idle"
    tok = a.new_session("c1", "desktop")
    clock.tick(30 * DAY + 1)
    assert a.session(tok) is None, "and never past 30 days"
    with pytest.raises(ValueError):
        a.new_session("c1", "tablet")


def test_a_session_is_fresh_for_five_minutes_after_its_passkey_check(store):
    """Review 2026-12-18 #3: adding a passkey or a device link from a session must not outlive the passkey check that made
    it by more than FRESH seconds — a stolen or left-open session cannot become a permanent passkey."""
    a, clock = store
    tok = a.new_session("c1", "phone")
    rec = a.session(tok)
    assert rec["verified"] == clock.t and a.fresh(rec) is True
    clock.tick(auth.FRESH - 1)
    assert a.fresh(a.session(tok)) is True
    clock.tick(2)
    assert a.fresh(a.session(tok)) is False and a.session(tok) is not None, "stale for adding a passkey, valid for everything else"
    assert a.fresh(None) is False and a.fresh({"kind": "phone", "created": clock.t}) is True, "a record without the field: its creation"
    assert auth.FRESH == 300


def test_the_store_s_files_change_only_under_a_lock_the_cli_process_honours(tmp_path):
    """Review 2026-12-18 #4: `afos-enrol logout --all` was undone by the server's concurrent `seen` touch (two processes,
    read-modify-write, nothing between them). Every load→save runs under fcntl.flock on state/auth/.lock, so while one
    process holds it the other waits — in both directions."""
    import fcntl
    import threading
    import time as _time
    clock = Clock()
    a = auth.Auth(str(tmp_path / "state"), now=clock)
    tok = a.new_session("c1", "desktop", "pc")
    lock_path = os.path.join(a.dir, ".lock")
    assert os.path.exists(lock_path) and _mode(lock_path) == 0o600
    fd = os.open(lock_path, os.O_RDWR)
    fcntl.flock(fd, fcntl.LOCK_EX)   # this test is the server, mid read-modify-write
    p = subprocess.Popen([sys.executable, CLI, "logout", "--all"], env=dict(os.environ, AOS_STATE=str(tmp_path / "state")),
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        deadline = _time.monotonic() + 8
        while _time.monotonic() < deadline and not os.path.exists(os.path.join(a.dir, "sessions.json")):
            _time.sleep(0.05)
        _time.sleep(1.0)
        assert p.poll() is None, "the CLI waits for the lock instead of writing over the server's read"
        assert len(a.sessions()) == 1, "nothing was written meanwhile"
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
    out, err = p.communicate(timeout=30)
    assert p.returncode == 0 and "ended 1" in out and a.sessions() == [], (out, err)
    # the other direction: the CLI holds the lock, the server's touch waits
    tok = a.new_session("c1", "desktop", "pc")
    clock.tick(auth.SEEN_EVERY + 1)
    fcntl.flock(fd, fcntl.LOCK_EX)
    done = threading.Event()
    seen = {}

    def touch():
        seen["rec"] = a.session(tok)
        done.set()
    threading.Thread(target=touch, daemon=True).start()
    assert not done.wait(0.7), "the server's seen touch waits for the CLI's lock"
    fcntl.flock(fd, fcntl.LOCK_UN)
    assert done.wait(5) and seen["rec"]["seen"] == clock.t
    os.close(fd)


def test_the_seen_time_is_written_at_most_once_a_minute(store):
    a, clock = store
    tok = a.new_session("c1", "desktop")
    path = os.path.join(a.dir, "sessions.json")
    before = os.stat(path).st_mtime_ns
    clock.tick(30)
    a.session(tok)
    assert os.stat(path).st_mtime_ns == before, "30 s later: nothing written"
    clock.tick(31)
    a.session(tok)
    with open(path) as fh:
        assert list(json.load(fh)["sessions"].values())[0]["seen"] == clock.t


def test_sessions_are_listed_by_a_short_id_and_revoked_by_it(store):
    a, clock = store
    a.new_session("c1", "phone", "phone")
    t2 = a.new_session("c1", "desktop", "pc")
    views = a.sessions()
    assert len(views) == 2 and all(len(v["id"]) == 12 and "token" not in v for v in views)
    assert {v["kind"] for v in views} == {"phone", "desktop"}
    pc = [v for v in views if v["kind"] == "desktop"][0]
    assert a.revoke_session(pc["id"]) == 1 and a.session(t2) is None
    assert a.revoke_session("zz") == 0
    assert a.logout_all() == 1 and a.sessions() == []
    clock.tick(31 * DAY)
    a.new_session("c1", "phone")
    assert len(a.sessions()) == 1, "expired ones are pruned from the list"


def test_the_policy_alone(store):
    now = 1000.0
    assert auth.valid({"kind": "phone", "created": now - DAY, "seen": now - 11 * HOUR, "locked": False}, now)
    assert not auth.valid({"kind": "phone", "created": now - DAY, "seen": now - 13 * HOUR, "locked": False}, now), \
        "INF-259 M3(a) #1: a phone idles out after 12 h too"
    assert not auth.valid({"kind": "phone", "created": now - 31 * DAY, "seen": now, "locked": False}, now)
    assert not auth.valid({"kind": "phone", "created": now, "seen": now, "locked": True}, now)
    assert auth.valid({"kind": "desktop", "created": now - DAY, "seen": now - 11 * HOUR, "locked": False}, now)
    assert not auth.valid({"kind": "desktop", "created": now - DAY, "seen": now - 13 * HOUR, "locked": False}, now)
    assert not auth.valid({"kind": "desktop", "created": now + 60, "seen": now + 60, "locked": False}, now), "a record from the future is not trusted"
    assert not auth.valid({}, now) and not auth.valid(None, now)


# ---- the CLI ----------------------------------------------------------------------------------------------------------

def _cli(tmp_path, *args, origin="https://afos.example.org"):
    env = dict(os.environ, AOS_STATE=str(tmp_path / "state"))
    if origin is not None:
        env["AOS_PUBLIC_ORIGIN"] = origin
    else:
        env.pop("AOS_PUBLIC_ORIGIN", None)
    return subprocess.run([sys.executable, CLI, *args], capture_output=True, text=True, env=env, timeout=60)


def test_afos_enrol_prints_a_one_time_link_the_store_accepts(tmp_path):
    r = _cli(tmp_path, "link", "--label", "phone")
    assert r.returncode == 0, r.stderr
    url = [w for w in r.stdout.split() if w.startswith("https://")][0]
    assert url.startswith("https://afos.example.org/enrol#t=") and "10 min" in r.stdout
    tok = url.split("#t=", 1)[1]
    a = auth.Auth(str(tmp_path / "state"))
    assert a.enrol_valid(tok)
    assert _mode(os.path.join(a.dir, "enrol.json")) == 0o600
    r = _cli(tmp_path, "link", origin=None)
    assert r.returncode == 2 and "origin" in r.stderr, "no public origin: no link to print"
    r = _cli(tmp_path, "link", origin="http://afos.example.org")
    assert r.returncode == 2, "the public origin is https"
    r = _cli(tmp_path, "link", origin="https://AFOS.example.org:443")
    assert r.returncode == 0 and "https://afos.example.org/enrol#t=" in r.stdout, "the same normaliser as the server's (publicsrv.origin_of)"


def test_afos_enrol_lists_and_revokes(tmp_path):
    a = auth.Auth(str(tmp_path / "state"))
    a.add_credential({"id": "cred-one", "spki": "AA==", "alg": -7, "counter": 0}, "phone")
    a.add_credential({"id": "cred-two", "spki": "BB==", "alg": -257, "counter": 0}, "deck")
    a.new_session("cred-one", "phone", "phone")
    r = _cli(tmp_path, "list")
    assert r.returncode == 0 and "cred-one" in r.stdout and "phone" in r.stdout and "ES256" in r.stdout and "RS256" in r.stdout
    assert "AA==" not in r.stdout, "never the key"
    r = _cli(tmp_path, "revoke", "cred-one")
    assert r.returncode == 0 and a.credential("cred-one") is None and a.sessions() == []
    assert _cli(tmp_path, "revoke", "cred-one").returncode == 1
    a.new_session("cred-two", "desktop", "pc")
    r = _cli(tmp_path, "sessions")
    assert r.returncode == 0 and "desktop" in r.stdout and "pc" in r.stdout
    assert _cli(tmp_path, "logout", "--all").returncode == 0 and a.sessions() == []
    assert _cli(tmp_path, "nonsense").returncode == 2
