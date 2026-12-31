#!/usr/bin/python3
"""askslot_cli.py — the ask slot of THIS machine's sessions for AFOS on ANOTHER machine (CFG-1511).

Run by afos-remote.sh for the `ask.beat`, `ask.gone` and `ask.answer` verbs (the forced command of AFOS's dedicated key, never
with a shell in between), the checked body on stdin. Each verb is the LOCAL mechanism of aos/askslot.py run where the session
and its hook are: afd-ask.sh (global/hooks) holds a question for AFOS while $AFD_MSG_DIR/.ask/.afos is young — so AFOS over
there beats it here through the hop (--beat, as its own page's polls beat its own file), forwards its page's pagehide beacon
(--gone), and writes the card's answer into the hook's slot as data (--answer: {"sid", "id", "answers" | "decline" | "chat"} on
stdin), checked against the slot's questions exactly as the local card's answer is (AskSlots.check), the id compared, the hook's
take awaited. Nothing is ever typed into a session.

Output: one JSON object. --beat {"ok": true, "beat": true}; --gone {"ok": true, "gone": <removed?>}; --answer {"ok": true} or
{"ok": false, "why": console | changed | pending | invalid | slot, "error"} — the card's own refusals (exit 0: the answer is the
JSON) — or {"ok": false, "error"} with exit 2 for a body that is not the shape above (the dispatcher refused it before; this is
the second check). --permission (CFG-1542 S4, the `perm.answer` verb): the permission card's answer for a tool permission request
afd-permission.sh holds here — {"sid", "id", "permission": {"allow": true, "always"?: bool} | {"deny": true, "text"?: "…"}} on
stdin, checked against the slot (aos/permslot.PermSlots), the same answers. Knobs (tests): --dir (the slot dir), --wait (seconds
to wait for the hook's take). Tests: tests/test_askslot_cli.py
"""
import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
from aos import askslot, permslot  # noqa: E402

SID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")     # a Claude Code session id (a uuid), or a test's plain name
QID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")    # a tool_use id, or the hold's own held-<sid>
CONSOLE_ONLY = ("this question is not held for AFOS on its machine: it is Claude Code's own picker in the session's console — "
                "answer it there (nothing is typed from here)")
CHANGED = "the question changed or was answered in its console — nothing sent"


def ask_dir(home=None):
    """$AFD_MSG_DIR/.ask (the hooks' own override), else ~/.afd-msgs/.ask — the dir afd-ask.sh writes its slots to."""
    d = os.environ.get("AFD_MSG_DIR")
    return os.path.join(d, ".ask") if d else os.path.join(home or os.path.expanduser("~"), ".afd-msgs", ".ask")


def read_body():
    try:
        d = json.loads(sys.stdin.read() or "")
    except ValueError:
        return None
    return d if isinstance(d, dict) else None


def shape(d):
    """Why the body is refused (exit 2), or None: a plain sid and id, exactly one of answers (a list of {picks, text}), decline
    (true) or chat (a string), nothing else. The slot's own rules (AskSlots.check) come after, as the card's `invalid`."""
    if d is None:
        return "the body must be one JSON object"
    sid, qid = d.get("sid"), d.get("id")
    if not isinstance(sid, str) or not SID.fullmatch(sid) or ".." in sid:
        return "sid must be a plain session id (letters, digits, . _ -)"
    if not isinstance(qid, str) or not QID.fullmatch(qid):
        return "id must be a plain question id"
    ways = [k for k in ("answers", "decline", "chat") if k in d]
    if len(ways) != 1 or set(d) != {"sid", "id", ways[0]}:
        return "exactly one of answers, decline or chat, and nothing else"
    if "decline" in d and d["decline"] is not True:
        return "decline must be true"
    if "chat" in d and not isinstance(d["chat"], str):
        return "chat must be a string"
    if "answers" in d and (not isinstance(d["answers"], list) or not all(isinstance(a, dict) for a in d["answers"])):
        return "answers must be a list of {picks, text}"
    return None


def answer(asks, d):
    """The card's answer into the slot: the slot must be live (else `console`), the id the round's (else `changed`), the body the
    slot's rules (AskSlots.answer: `invalid`, `pending`, `slot`, `waiting` — CFG-1814, sent, not yet taken by the live hook)."""
    slot = asks.held(d["sid"])
    if slot is None:
        return {"ok": False, "why": "console", "error": CONSOLE_ONLY}
    if d["id"] not in (slot.get("tool_use_id"), "held-" + d["sid"]):
        return {"ok": False, "why": "changed", "error": CHANGED}
    ok, why, err = asks.answer(d["sid"], slot, {k: d[k] for k in ("answers", "decline", "chat") if k in d})
    return {"ok": True} if ok else {"ok": False, "why": why, "error": err}


PERM_GONE = "this permission request is no longer held for AFOS on its machine — it was answered in its console or ended; nothing sent"


def perm_shape(d):
    """Why a --permission body is refused (exit 2), or None: a plain sid and id, and permission = {allow: true [, always: bool]} |
    {deny: true [, text: str]}, nothing else."""
    if d is None:
        return "the body must be one JSON object"
    sid, qid, p = d.get("sid"), d.get("id"), d.get("permission")
    if not isinstance(sid, str) or not SID.fullmatch(sid) or ".." in sid:
        return "sid must be a plain session id (letters, digits, . _ -)"
    if not isinstance(qid, str) or not QID.fullmatch(qid):
        return "id must be a plain request id"
    if set(d) != {"sid", "id", "permission"} or not isinstance(p, dict):
        return "exactly sid, id and permission, the last an object"
    if p.get("allow") is True and set(p) <= {"allow", "always"} and isinstance(p.get("always", False), bool):
        return None
    if p.get("deny") is True and set(p) <= {"deny", "text"} and isinstance(p.get("text", ""), str):
        return None
    return "permission must be {allow: true [, always: bool]} or {deny: true [, text: string]}"


def permission(perms, d):
    """The permission card's answer into afd-permission.sh's slot (CFG-1542 S4): the slot must be live and the id this request's
    (else `changed`), the body the slot's rules (PermSlots.answer: `invalid`, `pending`, `slot`)."""
    slot = perms.held(d["sid"])
    if slot is None:
        return {"ok": False, "why": "changed", "error": PERM_GONE}
    if d["id"] != permslot.PermSlots.card_id(slot):
        return {"ok": False, "why": "changed", "error": "the permission request changed — nothing sent"}
    ok, why, err = perms.answer(d["sid"], slot, {"permission": d["permission"]})
    return {"ok": True} if ok else {"ok": False, "why": why, "error": err}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--beat", action="store_true", help="touch the heartbeat the hooks here read as 'AFOS is running'")
    g.add_argument("--gone", action="store_true", help="the page's pagehide beacon: remove the heartbeat")
    g.add_argument("--answer", action="store_true", help="the card's answer for a held question, as JSON on stdin")
    g.add_argument("--permission", action="store_true", help="the permission card's answer for a held tool permission request, as JSON on stdin (CFG-1542 S4)")
    ap.add_argument("--dir", default=None, help="the slot dir (default $AFD_MSG_DIR/.ask, else ~/.afd-msgs/.ask)")
    ap.add_argument("--wait", type=float, default=None, help="seconds to wait for the hook's take (tests)")
    a = ap.parse_args(argv)
    asks = askslot.AskSlots(a.dir or ask_dir())
    if a.wait is not None:
        askslot.TAKE_WAIT = a.wait
    if a.beat:
        beat = asks.beat()
        out = {"ok": True, "beat": True} if beat else {"ok": False, "beat": False, "error": f"the heartbeat could not be written at {asks.path}"}
    elif a.gone:
        out = {"ok": True, "gone": asks.gone()}
    elif a.permission:
        d = read_body()
        why = perm_shape(d)
        if why:
            print(json.dumps({"ok": False, "error": why}))
            return 2
        out = permission(permslot.PermSlots(asks.path), d)
    else:
        d = read_body()
        why = shape(d)
        if why:
            print(json.dumps({"ok": False, "error": why}))
            return 2
        out = answer(asks, d)
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
