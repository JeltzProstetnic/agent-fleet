"""CFG-1342 (Q-1342-RELOAD, the DEV: "Show a Reload button") in a real headless Chrome against a test server, offline: the page
knows its build; when the poll reports another one the notice "AFOS was updated — Reload" appears once in the header next
to "AFOS alpha 0.1" (Q-1342-POS, the DEV: "In the header"), covering nothing and without taking the chat box's focus or text;
Reload reloads. And every chat renderer
draws an entry whose role it does not know as nothing — never "undefined" (an old page printed that for each new entry)."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import build

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture(scope="module")
def tmp(tmp_path_factory):
    return tmp_path_factory.mktemp("build")


@pytest.fixture(scope="module")
def base(tmp):
    tmp_path = tmp
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")   # no fleet session is ever asked
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


@pytest.fixture(scope="module")
def run(base, tmp):   # one Chrome run, read by the three tests below
    shot = os.environ.get("AOS_BUILD_SHOT") or str(tmp / "build-notice.png")
    r = subprocess.run(["node", os.path.join(HERE, "buildnote.check.mjs"), base, shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:3000], f"\nscreenshot: {shot}")
    assert out["errors"] == [], out["errors"]
    return out


def test_the_page_knows_its_build_and_shows_the_reload_notice_once_without_taking_focus(run):
    b = run["before"]
    assert b["meta"] == build.build_id(server.HERE) and b["polled"] == b["meta"] and b["hidden"] is True, b
    s = run["shown"]
    assert s["visible"] is True, s
    assert s["text"] == "AFOS was updated — Reload" and s["buttons"] == 1 and s["button"] == "Reload", s
    assert s["focus"] == "chat-in" and s["typed"] == "hello world", f"the notice took the focus or the typing: {s}"
    # Q-1342-POS (the DEV: "In the header"): next to "AFOS alpha 0.1", in the header's own row, covering nothing
    assert s["inHeader"] is True and s["position"] == "static", s
    assert s["brandRight"] <= s["rect"][0] <= s["brandRight"] + 30, f"not right of the brand: {s}"
    assert s["overlaps"] == [] and s["topmost"] is True, s
    assert s["border"] == s["toastBorder"], f"not the notices' look: {s['border']} vs {s['toastBorder']}"
    a = run["again"]
    assert a["visible"] is True and a["sameButton"] is True and a["buttons"] == 1, a
    assert a["toastLifted"] is False and a["toastBottomGap"] == 62, f"the notice spot moved for the header notice: {a}"


def test_cfg1443_an_older_afos_hands_is_named_once_in_the_notice_spot(run):
    """CFG-1443 (the user: "... indicate also if the browser extension was included in the update and which browser
    extension"): while the browser runs an older afos-hands than ships, the poll's notice goes to the notice spot above the
    taskbar — the existing one, without taking the focus — once, not again on every poll."""
    h = run["hands"]
    assert h["first"] == {"text": "afos-hands 0.11 is loaded, 0.12 ships — reload the extension", "hidden": False,
                          "focus": "chat-in"}, h
    assert h["again"] == "zz-marker", f"said again on the next polls: {h}"


def test_reload_reloads_the_page(run):
    assert run["after"] == {"reloaded": True, "hidden": True}, run["after"]


def test_every_chat_renderer_draws_an_unknown_role_as_nothing_never_undefined(run):
    p, s, c = run["render"]["persona"], run["render"]["session"], run["render"]["console"]
    for name, v in (("persona", p), ("session", s), ("console", c)):
        assert "undefined" not in v["text"] and "null" not in v["text"], f"{name}: {v['text']!r}"
    # a persona's chat: user, assistant, the answered round as its summary, the note, the empty assistant and user lines
    assert p["ans"] == 1 and "Q-1342-RELOAD" in p["ansText"] and "Show a Reload button" in p["ansText"], p
    assert p["kids"] == 6, p
    assert "zz-unknown-zz" not in p["text"], p
    # a session's chat: user, assistant, the summary, the empty assistant and user lines (a note is not a session's kind)
    assert s["ans"] == 1 and s["kids"] == 5 and "zz-unknown-zz" not in s["text"] and "a shell note" not in s["text"], s
    # the console: user, assistant (empty), tool — the unknown kinds (one named like an Object method) draw nothing
    assert c["lines"] == 3 and "zz-unknown-zz" not in c["text"], c
