"""AFOS's automatic cls (CFG-1242 S2): the rules, the flag the session's own hooks read, and the Settings behind it.

The DEV (2026-12-04 ~00:4x): automatic cls at 60 % once the session has been idle more than 15 min; at 80 % after a 10-second
countdown — shown in the tab button in the background, as an animated button in the chat in the foreground, and in the
notice spot above the taskbar, topmost (the DEV ~02:3x) — where a click postpones it to the end of the session's next turn
(Q-1242-CANCEL); at 90 % at once. Q-1242-WHO: a Settings switch, off by default; a session under an active care shift is
left to care (its own threshold), a looping session to its loop. The DEV ~23:3x: care's default restart limit is set here too.

The typing gate (CFG-1028) lets nothing type `cls` into a session on a consent given once in advance — a Settings switch is
one — so AFOS types nothing. It writes a FLAG per live session, ~/.afd-autocls.d/<claude pid> (AUTOCLS_STATE_DIR; key=value
lines, the loop's format, keyed by the claude pid because it survives cls → /clear while the session id does not), and the
session's own hooks read it (global/hooks/lib-autocls.sh): the idle waiter (Stop hook) wakes the idle session with
AUTO_CLS_DUE, the prompt hook says it in the next turn, the session runs its own full `cls`, and the shutdown-follow
watcher — a session typing into itself, not gated — types /clear and `startup`. States: countdown (AFOS's clock) → due →
woken → running (the hooks'); postponed (the click) is turned due by the waiter at the next turn's end. The settings live in
AFOS's state dir (autocls.json); care's default in ~/.afd-care-default (CARE_DEFAULT_FILE), which lib-care.sh reads before
the machine's CARE_DEFAULT_THRESHOLD. Paths follow the HOME given (tests: a temp dir).
"""
import json
import os
import re

WARN_PCT, IDLE_PCT, COUNTDOWN_PCT, IMMEDIATE_PCT = 50, 60, 80, 90   # Q-1242-CRI's bands; the DEV's numbers
IDLE_S, COUNTDOWN_S = 15 * 60, 10
RUNNING_TTL = 20 * 60          # a cls the session was told of but never ran: the flag is dropped, the rules apply again
KEYS = ("state", "sid", "pct", "reason", "at", "ends", "turn_at", "postponed", "woken_at")
INTS = {"pct", "at", "ends", "turn_at", "postponed", "woken_at"}
IN_HAND = ("due", "woken", "running")   # the session's: AFOS neither rewrites nor removes these while the sid holds
SETTINGS = {"auto_cls": False, "care_threshold": None}
_PID = re.compile(r"^\d{1,9}$")


def flag_dir(home, env=None):
    return (env or {}).get("AUTOCLS_STATE_DIR") or os.path.join(home, ".afd-autocls.d")


def care_default_path(home, env=None):
    return (env or {}).get("CARE_DEFAULT_FILE") or os.path.join(home, ".afd-care-default")


def _limit(v):
    """50–90 as an int, else None (lib-care.sh's rule; 50 since CFG-1458)."""
    s = str(v).strip() if v is not None else ""
    return int(s) if s.isdigit() and 50 <= int(s) <= 90 else None


def read_care_default(path, env=None):
    """care's bare default as the fleet resolves it: the AFOS file (CARE_DEFAULT_FILE) first, else the machine's env; None
    when neither holds 50–90 (lib-care.sh then uses 75)."""
    try:
        with open(path, encoding="utf-8") as fh:
            v = _limit(fh.readline())
    except OSError:
        v = None
    return v if v is not None else _limit((env or {}).get("CARE_DEFAULT_THRESHOLD"))


def write_care_default(path, value):
    """The number the user set (50–90), or None = no AFOS default (the file goes; the machine's env rules again)."""
    if value is None:
        try:
            os.remove(path)
        except OSError:
            pass
        return
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f"{int(value)}\n")


def load_settings(path):
    try:
        with open(path, encoding="utf-8") as fh:
            j = json.load(fh)
    except (OSError, ValueError):
        j = {}
    j = j if isinstance(j, dict) else {}
    return {"auto_cls": j.get("auto_cls") is True, "care_threshold": _limit(j.get("care_threshold"))}


def save_settings(path, body):
    """(settings, None) after a partial update, or (None, why): auto_cls a bool, care_threshold 50–90 or None/''."""
    if not isinstance(body, dict) or not body or not set(body) <= set(SETTINGS):
        return None, "a setting: auto_cls (true/false) or care_threshold (50–90, or empty)"
    cur = load_settings(path)
    if "auto_cls" in body:
        if not isinstance(body["auto_cls"], bool):
            return None, "auto_cls is on or off"
        cur["auto_cls"] = body["auto_cls"]
    if "care_threshold" in body:
        t = body["care_threshold"]
        if t in (None, ""):
            cur["care_threshold"] = None
        elif _limit(t) is None or isinstance(t, bool):
            return None, "a restart limit from 50 to 90 %"
        else:
            cur["care_threshold"] = _limit(t)
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(cur, fh)
    os.replace(tmp, path)
    return cur, None


# ---- the flag: the hooks' format (lib-autocls.sh autocls_read / autocls_write) ----
def read_flag(d, pid):
    if not _PID.match(str(pid)):
        return None
    kv = {}
    try:
        with open(os.path.join(d, str(pid)), encoding="utf-8", errors="replace") as fh:
            for line in fh:
                k, sep, v = line.rstrip("\n").partition("=")
                if sep and k in KEYS:
                    kv[k] = v
    except OSError:
        return None
    if not kv.get("state"):
        return None
    out = {}
    for k in KEYS:
        v = kv.get(k, "")
        out[k] = (int(v) if v.isdigit() else "") if k in INTS and k != "postponed" else v
    out["postponed"] = int(kv["postponed"]) if kv.get("postponed", "").isdigit() else 0
    return out


def write_flag(d, pid, flag):
    os.makedirs(d, exist_ok=True)
    tmp = os.path.join(d, f"{pid}.tmp.{os.getpid()}")
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write("".join(f"{k}={'' if flag.get(k) in (None, '') else flag[k]}\n" for k in KEYS))
    os.replace(tmp, os.path.join(d, str(pid)))


def remove_flag(d, pid):
    try:
        os.remove(os.path.join(d, str(pid)))
    except OSError:
        pass


def flag_pids(d):
    try:
        return sorted(int(n) for n in os.listdir(d) if _PID.match(n))
    except OSError:
        return []


def idle_seconds(rec, now):
    """How long the session's own record has said idle (its statusUpdatedAt, ms); None while busy, waiting or unknown."""
    at = rec.get("statusUpdatedAt") if isinstance(rec, dict) else None
    if rec.get("status") != "idle" or not isinstance(at, (int, float)):
        return None
    return max(0, int(now - at / 1000))


def _due(flag, sid, pct, now, reason):
    return {"state": "due", "sid": sid or "", "pct": pct, "reason": reason, "at": now, "ends": "", "turn_at": "",
            "postponed": (flag or {}).get("postponed") or 0, "woken_at": ""}


def decide(flag, sid, pct, status, idle_s, now, on, exempt):
    """The flag a session should carry now — None for none — from what it is doing: its context share, its record's
    status and how long it has been idle, the switch, and whether care or a loop has it. A flag of a cleared session
    (another sid) or of a cls that never came (RUNNING_TTL) is forgotten and the rules start over; a session that was told
    (woken, running) keeps its flag whatever the switch; a countdown, a postponement or an untold due goes when the switch
    is off or care or a loop has the session."""
    if flag and flag.get("sid") and sid and flag["sid"] != sid:
        flag = None
    if flag and flag["state"] in IN_HAND and now - int(flag.get("woken_at") or flag.get("at") or 0) > RUNNING_TTL:
        flag = None
    if flag and flag["state"] in ("woken", "running"):
        return flag
    if not on or exempt or pct is None:
        return None
    if flag and flag["state"] == "due":
        return flag
    if pct >= IDLE_PCT and status == "idle" and idle_s is not None and idle_s >= IDLE_S:
        return _due(flag, sid, pct, now, "idle")
    if pct >= IMMEDIATE_PCT:
        return _due(flag, sid, pct, now, "immediate")
    if pct < COUNTDOWN_PCT:
        return None
    if flag and flag["state"] == "postponed":
        return dict(flag, pct=pct)
    if flag and flag["state"] == "countdown":
        return _due(flag, sid, pct, now, "countdown") if now >= int(flag["ends"] or 0) else dict(flag, pct=pct)
    return {"state": "countdown", "sid": sid or "", "pct": pct, "reason": "", "at": now, "ends": now + COUNTDOWN_S,
            "turn_at": "", "postponed": 0, "woken_at": ""}


def postpone(flag):
    """The click (Q-1242-CANCEL): a countdown, or a due cls the session was not told of yet, moves to the end of the
    session's next turn — once. (new flag, None) or (None, why)."""
    if not flag:
        return None, "no automatic cls is pending for this session"
    if flag["state"] in ("woken", "running"):
        return None, "too late — the session was already told, its cls is running"
    if flag["state"] == "postponed":
        return None, "already postponed to the end of its next turn — once is the rule"
    return dict(flag, state="postponed", reason="", ends="", turn_at="", postponed=int(flag.get("postponed") or 0) + 1), None


def view(flag, now):
    """What the page gets for a session: the state, its reason, the context share it was decided on, how often it was
    postponed, and during a countdown the seconds left."""
    if not flag:
        return None
    v = {"state": flag["state"], "reason": flag.get("reason") or None, "pct": flag.get("pct") if flag.get("pct") != "" else None,
         "postponed": int(flag.get("postponed") or 0)}
    if flag["state"] == "countdown":
        v["ends_in"] = max(0, int(flag.get("ends") or 0) - int(now))
    return v
