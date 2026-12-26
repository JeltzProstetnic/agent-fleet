#!/usr/bin/python3
"""session_snapshot.py — this machine's live Claude Code sessions as ONE JSON document for AFOS on another machine (CFG-1321 S1).

Run by afos-remote.sh for the `snapshot` and `view` verbs (never with a shell in between). Everything AFOS computes per
session from local files today — the record's status now, the open AskUserQuestion, the persona answering, the statusline's
numbers, the context ring, whether the project is confidential here, whether a tmux pane can be typed into — is computed on
the session's own machine and sent as numbers and texts (design §3, snapshot v1). A confidential session's text never leaves
its machine: its flags and numbers go, its dialog and messages do not. Times go as ages or epochs of THIS machine's clock.

A session's `dialog` (CFG-1511): the question its hook HOLDS for AFOS (afd-ask.sh's slot in $AFD_MSG_DIR/.ask — AFOS over there
beats this machine's heartbeat through the hop, so a question asked here is held) goes as the card AFOS draws locally —
`kind: ask`, the exact tool input, `held: true`, and `sid`, the session id the `ask.answer` verb names; the transcript's open
round that no hook holds goes read-only (`kind: ask-console`: Claude Code's own picker is up in this console, never typed into
from there — as locally since CFG-1503). A held question makes the session wait, as live_now reads it there.

  --snapshot                        {v, machine, label, host, rev, at, sessions: [...], night: {care, dnd, afk, tasks}, errors: [],
                                     probe: {ok, s[, why]}} — CFG-1766: probe.ok false = the list failed, NOT "no session here"
  --view <project> [--pid N] --kind chat|console
                                    {project, pid, kind, confidential, messages, size}; exit 1 + {"error"} when no such session
stdin (optional): {"names": {lower-case persona name: persona key}} — the names the user gave his personas, for the
persona scan (AFOS sends its own; a bad entry is dropped). Knobs for tests: --fleet-root, --proc, --cc, --home, --fs
(fleet-session.sh), --lib (remote-session-lib.sh: rs_tmux_pane / rs_is_wsl decide `drivable`), --ask-dir (the hooks' slots,
default $AFD_MSG_DIR/.ask, else <home>/.afd-msgs/.ask), --machine, --label; the lib's RS_TMUX / RS_WSL env.
Tests: tests/test_session_snapshot.py
"""
import argparse
import json
import os
import re
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
from aos import askslot, autocls, constatus, nightcare, permslot, probe, pstate, sources, transcript, turn  # noqa: E402
from aos.dialog import _question as question_of, ask_open, ask_pending  # noqa: E402
from aos.fleet import worktree_note, worktree_shown  # noqa: E402

_LIST = re.compile(r"^([^:\s]+): (\w+), pid (\d+)(?:, context (\d+) %)?")   # fleet-session.sh list; context only with a sidecar
_NAME_K, _NAME_V = re.compile(r"^[a-z0-9][a-z0-9 _.-]{0,39}$"), re.compile(r"^[a-z][a-z0-9_-]{0,39}$")
DEFAULT_NAMES = {"coordinator": "coordinator", "companion": "companion"}   # {a persona's name, lower case: its key}
V = 1


def parse_list(text):
    out = {}
    for line in (text or "").splitlines():
        m = _LIST.match(line.strip())
        if m:
            wt = worktree_note(line)   # CFG-1531: the session runs in a worktree of its project
            out[m.group(1)] = {"status": m.group(2), "pid": int(m.group(3)), "context": int(m.group(4)) if m.group(4) else None,
                               **({"worktree": wt} if wt else {})}
    return out


def names_from_stdin():
    """The persona names AFOS sent, each checked again (the dispatcher checked them too); the defaults otherwise."""
    if sys.stdin.isatty():
        return dict(DEFAULT_NAMES)
    try:
        d = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return dict(DEFAULT_NAMES)
    n = d.get("names") if isinstance(d, dict) else None
    out = dict(DEFAULT_NAMES)
    for k, v in (n or {}).items() if isinstance(n, dict) else []:
        if isinstance(k, str) and isinstance(v, str) and _NAME_K.fullmatch(k) and _NAME_V.fullmatch(v):
            out[k] = v
    return out


def list_sessions(fs):
    """({project: {status, pid, context}}, error | None) from fleet-session.sh list."""
    try:
        r = subprocess.run(["bash", fs, "list"], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        return {}, f"fleet-session.sh list could not run: {e}"
    if r.returncode != 0:
        return {}, f"fleet-session.sh list exited {r.returncode}: {(r.stderr or r.stdout).strip()[-200:]}"
    return parse_list(r.stdout), None


def drivable(lib, proc, pid):
    """True when remote-session.sh can type into the session from here: on WSL (the pty injector), else only through a tmux
    pane that provably drives it (rs_tmux_pane) — Q-1321-7: a Z8 session outside tmux is read-only."""
    if not os.path.isfile(lib):
        return False
    try:
        r = subprocess.run(["bash", "-c", 'source "$1" >/dev/null 2>&1 || exit 1; rs_is_wsl && exit 0; rs_tmux_pane "$2" >/dev/null', "_", lib, str(pid)],
                           capture_output=True, text=True, timeout=10, env=dict(os.environ, RS_PROC=proc))
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def confidential_set(fleet_root, home):
    def read(rel):
        try:
            with open(os.path.join(fleet_root, rel), encoding="utf-8") as fh:
                return fh.read()
        except OSError:
            return ""
    projects = sources.load_projects(read("registry.md"), home)
    return sources.confidential_projects(read("setup/config/fleet-session-confidential.conf"), projects, home)


def git_rev(fleet_root):
    try:
        r = subprocess.run(["git", "-C", fleet_root, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, timeout=5)
        return r.stdout.strip() or None
    except (OSError, subprocess.TimeoutExpired):
        return None


def ask_dir(home):
    """$AFD_MSG_DIR/.ask (the hooks' own override), else <home>/.afd-msgs/.ask — where afd-ask.sh holds questions (CFG-1511)."""
    d = os.environ.get("AFD_MSG_DIR")
    return os.path.join(d, ".ask") if d else os.path.join(home, ".afd-msgs", ".ask")


def dialog_of(project, held, sid, path, perm=None):
    """The card AFOS over there draws (CFG-1511): the question the hook HOLDS here — the slot's exact tool input, `held`, and the
    session id its answer names (ask.answer) — or the tool permission request afd-permission.sh holds (CFG-1542 S4; its answer
    names the sid too, perm.answer) — else the transcript's open round read-only (`ask-console`: Claude Code's own picker is up in
    this console and is never typed into from there, as locally since CFG-1503), else None."""
    if held:
        card = askslot.AskSlots.card(held, project, question_of)
        if card:
            return dict(card, sid=sid)
    if perm:
        return dict(permslot.PermSlots.card(perm, project), sid=sid)
    ask = ask_open(path) if path else None
    if ask:
        return {"kind": "ask-console", "id": ask["id"], "questions": ask["questions"], "label": f"{project} asks in its console"}
    return None


def _turn(a):
    """CFG-1752: the fleet's transcript rule and the driver's probe on THIS machine — where the session's transcript and screen are
    (aos/turn.py): a record that says busy while only a Workflow runs goes over the hop as "shell", as AFOS reads it locally."""
    if not hasattr(a, "turn_lib"):
        a.turn_lib = turn.load_lib(os.path.join(a.fleet_root, "setup", "scripts", "lib-rs-turn.py"))
        a.turn_probe = turn.TurnProbe(os.path.join(a.fleet_root, "setup", "scripts", "remote-session-nudge.sh"))
    return a.turn_lib, a.turn_probe


def session_entry(a, project, lv, conf, names, paths, now, care=None, marks=None):
    pid = lv["pid"]
    rec = transcript.session_record(pid, a.proc, a.cc) or {}
    path = transcript.session_file(pid, a.proc, a.cc)
    status, wait = turn.effective_wait(rec.get("status") or lv["status"], pid, path, *_turn(a))   # CFG-1752: a workflow wait reads as "shell" here too
    confidential = project in conf
    sid = rec.get("sessionId")
    held = a.asks.held(sid) if sid else None   # its hook holds a question for AFOS (CFG-1511): a question too, as live_now reads it
    perm = a.perms.held(sid) if sid else None   # or a tool permission request (CFG-1542 S4)
    asking = bool(held) or bool(perm) or (bool(path) and ask_pending(path))
    if status != "waiting" and asking:
        status = "waiting"
    question = status == "waiting" or asking
    wait = None if question else turn.wait_shown(wait, confidential)   # CFG-1756: the label's name, phase and runtime, over the hop too
    dialog =dialog_of(project, held, sid, path, perm) if question and not confidential else None
    sc = pstate.scan(path, names) if path and not confidential else {"persona": None, "asked_at": None}
    live = {"status": status, "pid": pid, "context": lv["context"]}
    return {"project": project, "pid": pid, "sid": f"{pid}:{sid or ''}", "status": status, "wait": wait, "context": lv["context"],
            "question": question, "asked_at": sc["asked_at"], "persona": sc["persona"], "idle_s": autocls.idle_seconds(rec, now),
            "confidential": confidential, "drivable": drivable(a.lib, a.proc, pid), "dialog": dialog,
            "statusline": {**constatus.line(project, live, constatus.read_sidecar(paths["sidecars"], sid), nightcare.read_json(paths["cswap"])),
                           **(marks or {})},
            "ctx": nightcare.ring(lv["context"], nightcare.read_sidecar(paths["sidecars"], sid)),
            "size": os.path.getsize(path) if path and os.path.exists(path) else None,
            "worktree": worktree_shown(lv.get("worktree"), confidential),   # CFG-1531: a confidential one's names never leave
            # CFG-1654: whether this machine's care shift watches it, and whether it is that shift's caretaker
            "care": nightcare.covers(care, project), "caretaker": bool(care) and care.get("project") == project}


def probed(fs):
    """(listed, err, probe): list_sessions with its outcome as aos/probe.py reads it (CFG-1766) — {"ok", "s"} and, failed, a short
    "why" — so AFOS over there keeps this machine's last sessions on a failed list instead of drawing every one as gone."""
    t0 = time.monotonic()
    listed, err = list_sessions(fs)
    secs = round(time.monotonic() - t0, 1)
    if not err:
        return listed, None, {"ok": True, "s": secs}
    return listed, err, {"ok": False, "s": secs, "why": probe.why_of(*_rc_err(err), secs)}


def _rc_err(err):
    """(rc, stderr) back out of list_sessions' message, for probe.why_of: an exit with its last line, else a run that did not answer."""
    m = re.match(r"^fleet-session\.sh list exited (-?\d+): (.*)$", err, re.S)
    if m:
        return int(m.group(1)), m.group(2)
    return None, "no answer within" if "timed out" in err else err


def snapshot(a, names):
    now = time.time()
    listed, err, probe_v = probed(a.fs)
    conf, paths = confidential_set(a.fleet_root, a.home), nightcare.paths(a.home, os.environ)
    sessions, errors = [], [err] if err else []
    # CFG-1654: care, DND and AFK live in this machine's files; AFOS elsewhere shows them from here
    tm = nightcare.tmux_sessions()
    night = {"care": nightcare.read_care(paths["care"]), "dnd": nightcare.read_flag(paths["dnd"]), "afk": nightcare.read_flag(paths["afk"]),
             "tasks": nightcare.gpi_jobs(nightcare.read_json(paths["gpi"]), now, tm)}   # this machine's GPI jobs, as its statusline shows them
    marks = constatus.marks(a.home, now, tm, os.environ)   # the statusline's marks here: persona, [AFK], cswap's pending switch, the GPI job
    for project in sorted(listed):
        try:
            sessions.append(session_entry(a, project, listed[project], conf, names, paths, now, night["care"], marks))
        except Exception as e:  # noqa: BLE001 — one unreadable session must not hide the others
            errors.append(f"{project}: {type(e).__name__}: {e}"[:200])
    return {"v": V, "machine": a.machine, "label": a.label, "host": socket.gethostname(), "rev": git_rev(a.fleet_root), "at": now,
            "sessions": sessions, "night": night, "errors": errors, "probe": probe_v}


def view(a):
    listed, err = list_sessions(a.fs)
    lv = listed.get(a.view)
    if not lv or (a.pid is not None and lv["pid"] != a.pid):
        return {"error": err or f"no live session for '{a.view}'" + (f" with pid {a.pid}" if a.pid is not None else "")}, 1
    pid = lv["pid"]
    rec = transcript.session_record(pid, a.proc, a.cc) or {}
    path = transcript.session_file(pid, a.proc, a.cc)
    confidential = a.view in confidential_set(a.fleet_root, a.home)
    out = {"project": a.view, "pid": pid, "kind": a.kind, "confidential": confidential, "messages": [],
           "size": os.path.getsize(path) if path and os.path.exists(path) else None}
    if path and not confidential:
        status = turn.effective(rec.get("status") or lv["status"], pid, path, *_turn(a))   # CFG-1752: no working dots while only a Workflow runs
        out["messages"] = transcript.console_view(path) if a.kind == "console" else transcript.conversation(path, limit=60, busy=status == "busy")
    return out, 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--snapshot", action="store_true")
    g.add_argument("--view", metavar="PROJECT")
    ap.add_argument("--pid", type=int)
    ap.add_argument("--kind", choices=("chat", "console"), default="chat")
    ap.add_argument("--fleet-root", default=os.environ.get("AOS_FLEET_ROOT") or os.path.dirname(os.path.dirname(ROOT)))
    ap.add_argument("--proc", default="/proc")
    ap.add_argument("--cc", default=transcript.DEFAULT_CC)
    ap.add_argument("--home", default=os.path.expanduser("~"))
    ap.add_argument("--fs", help="fleet-session.sh (default <fleet-root>/setup/scripts/fleet-session.sh)")
    ap.add_argument("--lib", help="remote-session-lib.sh (default beside fleet-session.sh)")
    ap.add_argument("--ask-dir", help="the hooks' ask slots (default $AFD_MSG_DIR/.ask, else <home>/.afd-msgs/.ask)")
    ap.add_argument("--machine", default=socket.gethostname().split(".")[0].lower())
    ap.add_argument("--label", default=None)
    a = ap.parse_args(argv)
    a.fs = a.fs or os.path.join(a.fleet_root, "setup", "scripts", "fleet-session.sh")
    a.lib = a.lib or os.path.join(os.path.dirname(a.fs), "remote-session-lib.sh")
    a.asks = askslot.AskSlots(a.ask_dir or ask_dir(a.home))
    a.perms = permslot.PermSlots(a.asks.path)
    a.label = a.label or a.machine.upper()
    if a.snapshot:
        out, rc = snapshot(a, names_from_stdin()), 0
    else:
        out, rc = view(a)
    print(json.dumps(out))
    return rc


if __name__ == "__main__":
    sys.exit(main())
