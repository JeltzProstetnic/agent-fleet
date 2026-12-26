"""CFG-1768 — Claude Code's auto-mode classifier refused a call (the user 2026-12-25 16:3x: "more refusals in a project despite
my explicit orders. afos commands must be on same level as direct console commands"). Part B: what AFOS shows of it.

  1. the in-turn indicator — `bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…]` above the input
     box while the turn runs (a REAL capture: setup/tests/fixtures/cfg1768/autodeny-turn.txt) — is read off the BUSY session's screen
     by the driver's read-only probe (`remote-session-nudge.sh <pid> --probe`, its `deny <json>` line) on a background thread, and
     rides on the session's live row and its fleet-state entry (`deny`, the tab's hover `why`); an idle session carries none;
  2. the end-of-turn approval prompt (COMPOSED, fixtures/cfg1768/README.md) read by the driver's `dialog` as `auto-deny` is the
     session's card: what was refused, the classifier's reason, the console's own options — a click presses that option in the
     pane through the driver's answer-dialog (the screen path, a labelled last resort), as the Workflow dialog's card does;
  3. fail safe: a dialog the driver cannot name (a bare selector, no answer-dialog route) is the "answer it in its console" card
     — never a button that would press a wrong key.
Against the server with the fake driver and fake sessions of test_dialog_round's shell; nothing reaches a real session."""
import json
import stat

import server
from aos import turn
from test_dialog_round import _calls, _get, _post, shell  # noqa: F401 — the fixture
from test_mailbox_server import PROBE_STUB, _deny_probes, _idle, _probes
from test_send_timeout import _until
from test_turn import LIB as TURN_LIB, MID_TOOL, write_rows

DENY = {"kind": "autodeny", "where": "turn", "tool": "bash", "reason": "Destructive or Unwanted Act…", "detail": None, "what": None,
        "line": "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…"}
LABEL = DENY["line"]
REPORT = ("pid 15 shows the auto-mode refusal prompt (Claude Code asks whether the call its classifier refused may run, CFG-1768) — 3 options, the cursor on 1:\n"
          "  1. Yes\n  2. Yes, and don't ask again for commands like this in /tmp/proj\n  3. No\n"
          "  the refusal: Bash — Destructive or Unwanted Action\n  the call: rm -rf build/\n"
          "answer with: remote-session.sh 15 answer-dialog auto-deny <one number> (the user's pick only — in a care shift or by the user's explicit order)\n")
SELECTOR = ("pid 15 shows a Claude Code selector (an option list waiting for a key) — 2 options, the cursor on 1:\n  1. Yes\n  2. No\n"
            "answer-dialog does not answer this dialog (unnamed selector)\n")


def _probe(sh, word):
    probe = sh["tmp"] / "probe.sh"
    probe.write_text(PROBE_STUB)
    probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
    (sh["tmp"] / "probe.word").write_text(word)
    (sh["tmp"] / "probes").unlink(missing_ok=True)
    sh["app"].turn_lib = turn.load_lib(str(TURN_LIB))
    sh["app"].turn_probe = turn.TurnProbe(str(probe))


def _live_deny(base):
    return (_get(base + "/api/session/waity")["live"] or {}).get("deny")


def test_the_in_turn_refusal_rides_on_the_busy_sessions_row_and_fleet_state_and_leaves_with_the_turn(shell, monkeypatch):
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(server, "DENY_TTL", 0.2)
    _probe(shell, "deny " + json.dumps(DENY) + "\nbusy\n")
    write_rows(shell["trs"][14], MID_TOOL)   # a turn in flight: a tool runs
    _idle(shell, status="busy")
    d = _until(lambda: _live_deny(base), 6)   # the probe runs off the request thread: the first view may not carry it yet
    assert d == dict(DENY, label=LABEL), d
    assert "14 --probe --deny" in _deny_probes(shell), _deny_probes(shell)
    assert _probes(shell) == [], "the TYPING path's probe (the workflow wait, CFG-1752) is not run for the refusal line: mid-turn its screen stays unread for that decision"
    v = _get(base + "/api/session/waity")
    assert v["live"]["status"] == "busy" and v["live"]["deny"]["label"] == LABEL, v["live"]
    fs = _until(lambda: (lambda f: f if f["sessions"]["waity"].get("deny") else None)(_get(base + "/api/fleet-state")), 6)
    s = fs["sessions"]["waity"]
    assert s["state"] == "working" and s["deny"] == dict(DENY, label=LABEL) and s["why"] == LABEL, s
    # the indicator gone (the turn goes on): the next read drops it — from the fleet state (the page's 5-s poll, whose live-states the
    # session row merges, as for the workflow wait) and then from the row
    (shell["tmp"] / "probe.word").write_text("busy\n")
    fs = _until(lambda: (lambda f: f if not f["sessions"]["waity"].get("deny") else None)(_get(base + "/api/fleet-state")), 6)
    assert fs and fs["sessions"]["waity"].get("deny") is None, fs and fs["sessions"]["waity"]
    assert fs["sessions"]["waity"]["why"] is None
    assert _until(lambda: _live_deny(base) is None, 6) is True, _live_deny(base)
    # idle: the screen is not read for the refusal at all — a refusal shown on a finished turn is Claude Code's own history
    (shell["tmp"] / "probe.word").write_text("deny " + json.dumps(DENY) + "\nidle\n")
    n = len([p for p in _deny_probes(shell) if p.startswith("14 ")])
    _idle(shell)
    app._cache.pop("deny-14", None)
    v = _get(base + "/api/session/waity")
    assert v["live"]["status"] == "idle" and not v["live"].get("deny"), v["live"]
    _get(base + "/api/fleet-state")
    assert len([p for p in _deny_probes(shell) if p.startswith("14 ")]) == n, "an idle record is never probed for it"


def test_the_approval_prompt_is_the_sessions_card_with_the_refusal_and_the_consoles_options_and_a_click_presses_that_option(shell):
    """trusty (pid 15): its record says waiting; the driver's `dialog` prints the auto-deny report (the stub reads dialog-15.txt)."""
    base = shell["base"]
    (shell["tmp"] / "dialog-15.txt").write_text(REPORT)
    shell["app"]._cache.pop("dialog-15", None)
    d = _get(base + "/api/session/trusty")["dialog"]
    print(json.dumps(d, indent=1))
    assert d["kind"] == "auto-deny" and d["shown"] == "auto-deny", d
    assert d["tool"] == "Bash" and d["reason"] == "Destructive or Unwanted Action" and d["what"] == "rm -rf build/", d
    assert [o["text"] for o in d["options"]] == ["Yes", "Yes, and don't ask again for commands like this in /tmp/proj", "No"], d["options"]
    assert [o["n"] for o in d["options"]] == [1, 2, 3]
    assert d["label"] == "trusty: auto mode blocked a call — Claude Code asks you", d["label"]
    fs = _get(base + "/api/fleet-state")["sessions"]["trusty"]
    assert fs["question"] is True and fs["state"] == "question", fs
    # a click WITHOUT the card's refusal (an older page, a stale tab): never pressed — AFOS restarts at release and the page reloads
    before = len(_calls(shell["tmp"]))
    r = _post(base + "/api/session/trusty/answer", {"picks": [3]})
    assert r["ok"] is False and r["why"] == "stale" and "reload" in r["error"], r
    assert not any(c[:2] == ["15", "answer-dialog"] for c in _calls(shell["tmp"])[before:]), "no key from a click that names no dialog"
    r = _post(base + "/api/session/trusty/answer", {"picks": [3], "expect": {"shown": d["shown"], "tool": d["tool"], "what": d["what"]}})
    assert r["ok"] is True, r
    last = _calls(shell["tmp"])[-1]
    assert last[:4] == ["15", "answer-dialog", "auto-deny", "3"], last
    assert "--last-resort" in last and "--ordered" in last and last[last.index("--ordered") + 1] == "picked 3: No", last


REPORT2 = REPORT.replace("rm -rf build/", "git push --force").replace("Destructive or Unwanted Action", "Irreversible Action")


def test_a_click_for_the_card_drawn_from_one_refusal_never_presses_the_next_refusals_dialog(shell):
    """F4 (the review): two refusals in a row look alike but for the call. The card carries the refusal's tool and call; the click
    sends them back (`expect`) and the driver's answer is refused as "changed" when the dialog on screen is another — no key."""
    from aos.dialog import parse_dialog, same_dialog
    base = shell["base"]
    (shell["tmp"] / "dialog-15.txt").write_text(REPORT)
    shell["app"]._cache.pop("dialog-15", None)
    card1 = _get(base + "/api/session/trusty")["dialog"]
    assert card1["tool"] == "Bash" and card1["what"] == "rm -rf build/", card1
    expect1 = {"shown": card1["shown"], "tool": card1["tool"], "what": card1["what"]}
    # the first prompt was answered in the console; the second refusal's prompt is up when his click for card 1 arrives
    (shell["tmp"] / "dialog-15.txt").write_text(REPORT2)
    shell["app"]._cache.pop("dialog-15", None)
    before = len(_calls(shell["tmp"]))
    r = _post(base + "/api/session/trusty/answer", {"picks": [1], "expect": expect1})
    print("a click for card 1 while dialog 2 is shown:", r)
    assert r["ok"] is False and r["why"] == "changed", r
    assert not any(c[:2] == ["15", "answer-dialog"] for c in _calls(shell["tmp"])[before:]), "no key into a dialog the card was not drawn from"
    card2 = _get(base + "/api/session/trusty")["dialog"]
    assert card2["what"] == "git push --force" and card2["reason"] == "Irreversible Action", card2
    r = _post(base + "/api/session/trusty/answer", {"picks": [3], "expect": {"shown": card2["shown"], "tool": card2["tool"], "what": card2["what"]}})
    assert r["ok"] is True, r
    assert _calls(shell["tmp"])[-1][:4] == ["15", "answer-dialog", "auto-deny", "3"], _calls(shell["tmp"])[-1]
    # the rule itself: the same name, tool and call (whitespace folded, the tool's case not); an auto-deny click without expectations is
    # never the same dialog (a stale page must not press an unchecked prompt); Claude Code's own one-per-session dialogs need none
    from test_dialog import TRUST
    d1, d2 = parse_dialog(REPORT), parse_dialog(REPORT2)
    assert same_dialog(d1, expect1) and not same_dialog(d2, expect1) and same_dialog(d2, {"shown": "auto-deny", "tool": "bash", "what": " git  push --force "})
    assert not same_dialog(d2, None) and not same_dialog(d2, {}) and not same_dialog(None, expect1)
    assert same_dialog(parse_dialog(TRUST), None) and same_dialog(parse_dialog(TRUST), {})
    assert not same_dialog(d1, {"shown": "permission", "tool": "Bash", "what": "rm -rf build/"})


def test_a_dialog_the_driver_cannot_name_is_the_console_card_and_a_click_presses_nothing(shell):
    base = shell["base"]
    (shell["tmp"] / "dialog-15.txt").write_text(SELECTOR)
    shell["app"]._cache.pop("dialog-15", None)
    d = _get(base + "/api/session/trusty")["dialog"]
    assert d["kind"] == "console-only" and d["options"] == [] and "trusty" in d["label"], d
    before = len(_calls(shell["tmp"]))
    r = _post(base + "/api/session/trusty/answer", {"picks": [1]})
    assert r["ok"] is False, r
    assert not any(c[:2] == ["15", "answer-dialog"] for c in _calls(shell["tmp"])[before:]), "no key into a dialog AFOS cannot name"
