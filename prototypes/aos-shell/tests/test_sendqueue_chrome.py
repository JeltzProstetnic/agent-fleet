"""The send queue in a real headless Chrome, offline — the chat line as MAIL (CFG-1705, the owner's Q-1705-REDESIGN; before:
CFG-1457's typing queue). The user 2026-12-11, verbatim: "oh and wait until thit shows in the console then send this one - thats
not the level of automation i would have expected in 2026"; "i should not need to press sdend again for something easily
automatable and predictable"; "it is a common use case to type two lines in short succession, cant be so hard, thats what i
ordered the queue for". A test server whose stub driver's `nudge` plays the woken session: the REAL hook (global/hooks/
afos-lines.sh) drains the session's outbox — no real session anywhere. Two lines 1 s apart, the first 2,000 characters: both
are in the session's outbox in order, both leave the queue by themselves once delivered, no "send again" ever shows
(tests/sendqueue.check.mjs). Three lines to a session at a question wait with the reason on the tab and go in by themselves,
in order, right after the answer — never typed into the question (tests/sendhold.check.mjs)."""
import json
import os
import shutil
import stat
import subprocess
import threading

import pytest

import server
from test_dialog_round import ROUND, write_round
from test_mailbox_server import HOOK, NUDGE_CASE, arrived_texts

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")

# the stub driver: `nudge <project> --ordered … --line <text>` types his line as the free session's prompt (CFG-1768: the stub plays the
# console, his user row lands in the transcript); the bare word is the woken session's prompt hook (NUDGE_CASE)


def _in_order(got, expected):
    """CFG-1768: `got` (one channel's lines, the [AFOS view: …] tail cut) is a subsequence of `expected`, in its order."""
    idx = [expected.index(g.split(" [AFOS view: ")[0]) for g in got]
    return idx == sorted(idx) and len(set(idx)) == len(idx)


def _all_arrived(tmp, sid, expected):
    typed, delivered = arrived_texts(tmp, sid)
    print("typed as prompts:", [t[:30] for t in typed], "| delivered by the hook:", [d[:30] for d in delivered])
    both = sorted(x.split(" [AFOS view: ")[0] for x in typed + delivered)
    assert both == sorted(expected), (typed, delivered)
    assert _in_order(typed, expected) and _in_order(delivered, expected), "each channel keeps his order"
    assert all(" [AFOS view: " in x for x in typed + delivered), "each with its [AFOS view: …] line (CFG-1441)"
    return typed, delivered
STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
""" + NUDGE_CASE + """  send) echo "typed $3" >> "$STUB/typed"; echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    monkeypatch.setenv("HOOK_PATH", str(HOOK))
    fs = tmp_path / "fs.sh"
    fs.write_text(STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nslowpoke: idle, pid 21, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| slowpoke | P1 | — | `~/s` | x | w | code | active | n |\n")
    for d in ("c", "s"):
        (tmp_path / d).mkdir()
    tr = tmp_path / "slowpoke.jsonl"
    tr.write_text("\n".join(json.dumps(r) for r in [
        {"type": "user", "message": {"content": "hello"}},
        {"type": "assistant", "message": {"content": [{"type": "text", "text": "on it"}]}}]) + "\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": {11: "cfg-agent-fleet", 21: "slowpoke"}.get(pid, f"s-{pid}")}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 21 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "tr": tr, "app": app}
    httpd.shutdown()


LONG = ("a long line to the session, typed in pieces. " * 50)[:1999] + "."   # 2,000 characters


def _typed(desk):
    p = desk["tmp"] / "typed"
    return p.read_text().splitlines() if p.exists() else []


def test_two_lines_in_short_succession_go_in_by_themselves_in_order(desk):
    shot = os.environ.get("CFG1457_SHOT") or str(desk["tmp"] / "sendqueue.png")
    r = subprocess.run(["node", os.path.join(HERE, "sendqueue.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:5000])
    assert out["errors"] == [], out["errors"]
    assert out["everAgain"] is False, f"a 'send again' showed: {out['trace']}"
    assert not any(s.startswith("not ") or "refused" in s or "wait until" in s or "could not" in s for v in out["labels"].values() for s in v), out["labels"]
    assert out["emptyAt"] is not None and out["emptyAt"] < 15000, f"the queue did not empty by itself: {out['trace']}"
    typed, _ = _all_arrived(desk["tmp"], "slowpoke", [LONG, "and the second line"])
    assert len(typed) == 2, "a free session: both lines typed as its prompts, in order (CFG-1768), nothing left for the hook"
    assert _typed(desk) == [], "the send verb (the clear-and-confirm ritual) was never used — the lines went through nudge --line"
    assert out["inputAfter"] == ""


def test_lines_to_a_session_at_a_question_wait_and_go_in_by_themselves_right_after_the_answer(desk):
    """Behaviour 3 (the owner, Q-1705-QUESTION "Hold it") in the page: three lines to a session at Claude Code's own picker
    wait in its outbox — the tab says 'waiting — at a question (its console)' on each, no button — and once the question is
    answered (the transcript shows its result) they go in by themselves, in order, with no "send again"."""
    write_round(desk["tr"], ask=ROUND)   # slowpoke at a four-question round
    write_round(desk["tmp"] / "slowpoke.answered.jsonl", ask=ROUND, answered=True)   # what node copies over it: he answered
    desk["app"]._cache.pop("sessions", None)
    shot = os.environ.get("CFG1457_HOLD_SHOT") or str(desk["tmp"] / "sendhold.png")
    r = subprocess.run(["node", os.path.join(HERE, "sendhold.check.mjs"), desk["base"], str(desk["tmp"]), shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:5000])
    assert out["errors"] == [], out["errors"]
    w = out["waiting"]
    assert [x["text"][:16] for x in w] == ["a long line to t", "and the second l", "a third one"], w
    assert all(x["state"] == "waiting — at a question (its console)" and not x["again"] and not x["x"] for x in w), w
    assert out["outboxBefore"] and len(out["outboxBefore"]) == 3 and all(f.endswith(".json") for f in out["outboxBefore"]), \
        ("nothing went in while the question was open", out["outboxBefore"])
    assert out["after"] == [] and out["emptyMs"] is not None and out["emptyMs"] < 20000, f"the queue did not empty by itself: {out['after']}"
    print(f"answer → all three delivered and the queue empty: {out['emptyMs']} ms")
    # once answered, the oldest line is typed as the free session's prompt by the poll and the rest typed or drained by the hook
    # (whichever looks first — the fake session is "idle" throughout) — every line in, each channel in his order (CFG-1768)
    _all_arrived(desk["tmp"], "slowpoke", [LONG, "and the second line", "a third one"])
    sends = [p for p in out["posts"] if p["url"].endswith("/send")]
    print("posts:", sends)
    assert [p["text"] for p in sends] == ["a long line to t", "and the second l", "a third one"] and all(p["again"] is None for p in sends), sends
    assert all(p["send"] for p in sends), "every POST carries the page's send id (CFG-1705 S1)"
    assert _typed(desk) == [], "nothing typed into the question, ever (the send verb unused)"
    assert (desk["tmp"] / "nudges").exists(), "the driver ran once it had answered — never while the question stood"
