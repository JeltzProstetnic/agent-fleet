"""tools/session_snapshot.py (CFG-1321 S1): the JSON snapshot of ONE machine's live sessions that AFOS on the other machine
reads through the forced-command dispatcher (afos-remote.sh `snapshot` / `view`). Everything AFOS computes per session today
from local files — the record's status, the open AskUserQuestion, the persona answering, the statusline numbers, confidential
or not, whether a tmux pane can be typed into — is computed HERE on the session's own machine and sent as numbers and
texts; a confidential session's text never leaves it. Hermetic: a fixture /proc, a fixture config dir, a stub fleet-session.sh
and a fake tmux — no real session, no real /proc."""
import json
import os
import stat
import subprocess
import sys

import pytest

from test_dialog_round import ROUND, write_round
from test_pstate import hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CLI = os.path.join(ROOT, "tools", "session_snapshot.py")
LIB = os.path.join(os.path.dirname(os.path.dirname(ROOT)), "setup", "scripts", "remote-session-lib.sh")
PIDS = {"waity": 14, "quiet": 15, "sealed": 16, "loose": 17}   # loose: a session outside tmux


def _exe(path, text):
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


@pytest.fixture
def box(tmp_path):
    proc, cc, fleet = tmp_path / "proc", tmp_path / "cc", tmp_path / "fleet"
    (cc / "sessions").mkdir(parents=True)
    (cc / "projects" / "-x").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_parent=sealed\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n"
        + "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in PIDS))
    for n, pid in PIDS.items():
        d = proc / str(pid)
        (d / "fd").mkdir(parents=True)
        env = f"CLAUDE_CONFIG_DIR={cc}\0" + ("" if n == "loose" else "TMUX_PANE=%3\0")
        (d / "environ").write_bytes(env.encode())
        os.symlink("/dev/pts/40", d / "fd" / "0")
        (d / "stat").write_text(f"{pid} (claude) S 1 0 0\n")
        (d / "comm").write_text("claude\n")
        os.symlink(str(tmp_path / n), d / "cwd")
        (cc / "sessions" / f"{pid}.json").write_text(json.dumps(
            {"pid": pid, "sessionId": f"s-{pid}", "cwd": str(tmp_path / n), "status": "waiting" if n in ("waity", "sealed") else "idle",
             "statusUpdatedAt": 1_700_000_000_000}))
    trs = {n: cc / "projects" / "-x" / f"s-{pid}.jsonl" for n, pid in PIDS.items()}
    write_round(trs["waity"])
    write_round(trs["sealed"])
    write(trs["quiet"], hook("Coordinator"), user("hi"), reply("**Ben** — the fix is in."))
    write(trs["loose"], hook("Coordinator"), user("hi"), reply("**Coordinator** — ok."))
    fs = _exe(tmp_path / "fs.sh", "#!/usr/bin/env bash\n[ \"$1\" = list ] || exit 2\n"
              "printf 'waity: busy, pid 14, context 30 %%\\nquiet: idle, pid 15, context 12 %%\\nsealed: waiting, pid 16, context 9 %%\\nloose: idle, pid 17\\n'\n")
    tmux = _exe(tmp_path / "tmux", "#!/usr/bin/env bash\n[ \"$1\" = display ] && echo /dev/pts/40\n")
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".context-budget-s-14.json").write_text(json.dumps({"pct": 31, "used_k": 62, "size": 200, "model": "Opus 4.6", "account": "ultra"}))
    env = dict(os.environ, RS_TMUX=str(tmux), RS_WSL="0", CONTEXT_BUDGET_DIR=str(tmp_path / ".claude"))
    for k in ("LOOP_STATUS_FILE", "CARE_FILE", "CARE_AFK_FILE", "AFD_MSG_DIR"):   # AFD_MSG_DIR: the slots are read under --home here (CFG-1511)
        env.pop(k, None)
    base = [sys.executable, CLI, "--fleet-root", str(fleet), "--proc", str(proc), "--cc", str(cc), "--home", str(tmp_path),
            "--fs", str(fs), "--lib", LIB, "--machine", "z8", "--label", "Z8"]

    def run(*args, stdin="", env_extra=None):
        r = subprocess.run(base + list(args), input=stdin, capture_output=True, text=True, timeout=60, env=dict(env, **(env_extra or {})))
        print(r.stderr[-2000:])
        return r.returncode, (json.loads(r.stdout) if r.stdout.strip() else None)
    return {"run": run, "tmp": tmp_path, "trs": trs, "fs": fs}


def test_the_snapshot_carries_every_session_with_what_afos_computes_locally_today(box):
    rc, j = box["run"]("--snapshot", stdin=json.dumps({"names": {"coordinator": "coordinator", "companion": "companion", "ben": "coder"}}))
    assert rc == 0, j
    print(json.dumps(j, indent=1)[:6000])
    assert j["v"] == 1 and j["machine"] == "z8" and j["label"] == "Z8" and isinstance(j["at"], (int, float)) and j["errors"] == []
    by = {s["project"]: s for s in j["sessions"]}
    assert list(by) == ["loose", "quiet", "sealed", "waity"], "sorted by project"
    w = by["waity"]
    assert w["pid"] == 14 and w["sid"] == "14:s-14" and w["context"] == 30
    assert w["status"] == "waiting", "the record's status NOW wins over the list's (busy): the list is what fleet-session saw"
    # CFG-1511: no hook holds it — Claude Code's own picker is up in that console: shown read-only over there, as locally (CFG-1503)
    assert w["question"] is True and w["dialog"]["kind"] == "ask-console" and w["dialog"]["id"] == ROUND["id"] and len(w["dialog"]["questions"]) == 4
    assert w["dialog"]["label"] == "waity asks in its console" and "held" not in w["dialog"] and "sid" not in w["dialog"]
    assert w["statusline"]["context"] == {"pct": 31, "used_k": 62, "size": 200, "used_tokens": None} and w["statusline"]["model"] == "Opus 4.6"
    assert w["ctx"]["pct"] == 31 and w["ctx"]["band"]
    assert w["confidential"] is False and w["drivable"] is True and w["persona"] is None   # no bold name in that transcript
    assert w["idle_s"] is None, "waiting, not idle"
    q = by["quiet"]
    assert q["status"] == "idle" and q["question"] is False and q["dialog"] is None and q["persona"] == "coder", "the name the user gave (Ben → coder)"
    assert isinstance(q["idle_s"], int) and q["idle_s"] > 0
    assert q["statusline"]["context"]["pct"] == 12 and q["statusline"]["model"] is None, "no sidecar: the list's figure"
    s = by["sealed"]
    assert s["confidential"] is True and s["dialog"] is None and s["question"] is True, "a confidential session: its flags, never its text"
    assert s["persona"] is None and s["statusline"]["context"]["pct"] == 9, "numbers only"
    l = by["loose"]
    assert l["drivable"] is False, "no tmux pane: AFOS shows it read-only (Q-1321-7)"
    assert l["context"] is None, "no context in the list (no sidecar yet) still lists the session"
    assert "Q-LAYOUT" not in json.dumps(s) and "Q-LAYOUT" in json.dumps(w), "no transcript text of the confidential session anywhere in its entry"


def hold(box, sid, ask, pid=None, project="waity"):
    """The hook's slot for a session here (afd-ask.sh's shape), the holder this test unless `pid` says otherwise."""
    d = box["tmp"] / ".afd-msgs" / ".ask"
    d.mkdir(parents=True, exist_ok=True)
    (d / f"{sid}.json").write_text(json.dumps({"pid": pid or os.getpid(), "sid": sid, "project": project, "cwd": "/w", "tool_use_id": ask["id"], "mode": "afos",
                                               "q": "", "at": 1, "tool_input": {"questions": ask["questions"]}}) + "\n")


def test_a_question_the_hook_holds_here_goes_in_the_snapshot_as_the_held_card_with_its_sid(box):
    """CFG-1511: AFOS on the other machine beats this machine's heartbeat over the hop, so afd-ask.sh HOLDS a question asked here;
    the snapshot carries that slot as the card — the exact tool input, `held`, the session id the answer verb names — and the
    session counts as waiting even while its record says busy and its transcript shows no open tool_use yet."""
    held_round = {"id": "toolu_held", "questions": [{"question": "Which way?", "header": "Way", "multiSelect": False,
                                                      "options": [{"label": "Left", "description": "a"}, {"label": "Right", "description": "b"}]}]}
    hold(box, "s-15", held_round, project="quiet")   # quiet: the record says idle, no question in its transcript — the hold alone makes it wait
    hold(box, "s-16", held_round, project="sealed")   # sealed: confidential — its flags, never its text
    hold(box, "s-17", held_round, pid=4000000, project="loose")   # a dead hook's leftover: no hold
    rc, j = box["run"]("--snapshot")
    assert rc == 0, j
    by = {s["project"]: s for s in j["sessions"]}
    q = by["quiet"]
    assert q["status"] == "waiting" and q["question"] is True, "a held question is a question, as live_now reads it locally"
    assert q["dialog"]["kind"] == "ask" and q["dialog"]["held"] is True and q["dialog"]["sid"] == "s-15" and q["dialog"]["id"] == "toolu_held"
    assert q["dialog"]["label"] == "quiet asks" and q["dialog"]["questions"][0]["options"][1]["label"] == "Right" and q["dialog"]["questions"][0]["header"] == "Way"
    s = by["sealed"]
    assert s["question"] is True and s["dialog"] is None and "Which way" not in json.dumps(s), "confidential: held counts, the text stays here"
    l = by["loose"]
    assert l["dialog"] is None and l["question"] is False and l["status"] == "idle", "a dead hook's slot holds nothing"
    assert not (box["tmp"] / ".afd-msgs" / ".ask" / "s-17.json").exists(), "… and is removed, as the local reader removes it"
    w = by["waity"]
    assert w["dialog"]["kind"] == "ask-console" and "held" not in w["dialog"], "the open round no hook holds stays read-only"


def test_a_permission_request_the_hook_holds_here_goes_in_the_snapshot_as_the_card_with_its_sid(box):
    """CFG-1542 S4: afd-permission.sh holds a tool permission request as <sid>.perm.json; the snapshot carries it as the permission
    card (`held`, the session id perm.answer names), and the session counts as waiting while its record says idle."""
    ask = box["tmp"] / ".afd-msgs" / ".ask"
    ask.mkdir(parents=True, exist_ok=True)
    slot = {"pid": os.getpid(), "kind": "permission", "sid": "s-15", "project": "quiet", "cwd": "/q", "prompt_id": "p7", "tool_use_id": "",
            "mode": "afos", "q": "", "at": 1, "tool_name": "Bash", "tool_input": {"command": "echo PROBE > probe.txt", "description": "Write the probe marker"},
            "permission_suggestions": [{"type": "addDirectories", "directories": ["/q"], "destination": "session"}], "permission_mode": "default"}
    (ask / "s-15.perm.json").write_text(json.dumps(slot) + "\n")
    (ask / "s-17.perm.json").write_text(json.dumps(dict(slot, sid="s-17", pid=4000000)) + "\n")   # a dead hook's leftover
    rc, j = box["run"]("--snapshot")
    assert rc == 0, j
    by = {s["project"]: s for s in j["sessions"]}
    q = by["quiet"]
    assert q["status"] == "waiting" and q["question"] is True, "a held permission is a question, as live_now reads it locally"
    d = q["dialog"]
    assert d["kind"] == "permission" and d["held"] is True and d["sid"] == "s-15" and d["id"] == "perm-s-15-p7", d
    assert d["tool"] == "Bash" and d["what"] == "echo PROBE > probe.txt" and d["description"] == "Write the probe marker"
    assert d["always"] == "access to /q for this session" and d["label"] == "quiet asks permission"
    assert by["loose"]["dialog"] is None and by["loose"]["question"] is False and not (ask / "s-17.perm.json").exists(), "a dead hook's slot holds nothing and is removed"


def test_on_wsl_every_session_is_drivable_through_the_pty_injector(box):
    rc, j = box["run"]("--snapshot", env_extra={"RS_WSL": "1"})
    assert rc == 0
    assert all(s["drivable"] for s in j["sessions"]), {s["project"]: s["drivable"] for s in j["sessions"]}


def test_a_view_is_the_transcript_as_chat_or_console_and_a_confidential_one_is_empty(box):
    rc, j = box["run"]("--view", "waity", "--pid", "14", "--kind", "chat")
    assert rc == 0, j
    assert j["project"] == "waity" and j["pid"] == 14 and j["kind"] == "chat" and j["confidential"] is False
    assert any(m.get("role") == "user" and "build it" in json.dumps(m) for m in j["messages"]), j["messages"][:3]
    assert isinstance(j["size"], int) and j["size"] > 0
    rc, c = box["run"]("--view", "waity", "--kind", "console")
    assert rc == 0 and c["kind"] == "console" and c["messages"], "found by project when no pid is given"
    rc, s = box["run"]("--view", "sealed", "--kind", "chat")
    assert rc == 0 and s["confidential"] is True and s["messages"] == [], "a confidential session's text never leaves its machine"
    rc, n = box["run"]("--view", "nobody", "--kind", "chat")
    assert rc == 1 and "no live session" in n["error"]
    rc, n = box["run"]("--view", "waity", "--pid", "99", "--kind", "chat")
    assert rc == 1, "a pid that is not that project's session: refused, nothing read"


def test_a_failing_fleet_session_gives_an_empty_snapshot_with_the_error_named(box):
    box["fs"].write_text("#!/usr/bin/env bash\necho 'fleet-session: boom' >&2; exit 4\n")
    rc, j = box["run"]("--snapshot")
    assert rc == 0 and j["sessions"] == [] and any("boom" in e for e in j["errors"]), j


def test_bad_names_on_stdin_are_ignored_not_fatal(box):
    rc, j = box["run"]("--snapshot", stdin="not json")
    assert rc == 0 and len(j["sessions"]) == 4
    by = {s["project"]: s["persona"] for s in j["sessions"]}
    assert by["loose"] == "coordinator", "no names sent: the role names still count"
    assert by["quiet"] == "coordinator", "Ben is nobody without the user's names: the hook's persona, then"
    rc, j = box["run"]("--snapshot", stdin=json.dumps({"names": {"x; id": "../etc"}}))
    assert rc == 0 and len(j["sessions"]) == 4, "the dispatcher already refused such names; the CLI drops them too"


def test_the_snapshot_carries_this_machines_care_dnd_and_afk_and_which_sessions_care_watches(box):
    """CFG-1654: AFOS on the Z8 showed 'care off' while WSL's shift was active — the shift lives in WSL's ~/.afd-care. The
    snapshot carries the machine's care line, DND and AFK as read there, and per session whether care watches it."""
    t = box["tmp"]
    (t / ".afd-care").write_text("active 1797858326 41499 quiet c5d1 50 waity loose\n")
    (t / ".afd-dnd").write_text("2026-12-21T21:00\n")
    rc, j = box["run"]("--snapshot")
    assert rc == 0, j
    n = j["night"]
    assert n["care"] == {"state": "active", "since": 1797858326, "owner": 41499, "project": "quiet", "threshold": 50,
                         "scope": ["waity", "loose"]}, n
    assert n["dnd"] == {"on": True, "since": "2026-12-21T21:00"} and n["afk"] == {"on": False, "since": None}
    by = {s["project"]: s for s in j["sessions"]}
    assert by["waity"]["care"] is True and by["loose"]["care"] is True, "in the shift's scope"
    assert by["sealed"]["care"] is False, "outside the scope"
    assert by["quiet"]["care"] is False and by["quiet"]["caretaker"] is True, "the caretaker is never watched by its own shift"
    assert by["waity"]["caretaker"] is False


def test_no_care_file_is_care_off_in_the_snapshot(box):
    rc, j = box["run"]("--snapshot")
    assert rc == 0 and j["night"]["care"] is None and j["night"]["dnd"]["on"] is False
    assert all(s["care"] is False and s["caretaker"] is False for s in j["sessions"])


def test_the_snapshot_carries_this_machines_jobs_and_the_status_line_marks(box):
    """CFG-1654 (the owner, 2026-12-21: 'jobs show zero and the rendered console also doesnt show any running jobs'): GPI's jobs live in this
    machine's ~/.claude/.gpi-state.json — the snapshot carries them, and each session's status line carries the statusline's marks
    (the GPI job, AFK) as read here."""
    import time as _t
    t = box["tmp"]
    (t / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "a": {"label": "Z8 run.sh gate", "pct": 40, "detail": "suite 7", "started": _t.time()},
        "s": {"label": "a server", "kind": "service", "started": _t.time()}}}))
    rc, j = box["run"]("--snapshot")
    assert rc == 0, j
    jobs = j["night"]["tasks"]
    assert [x["label"] for x in jobs] == ["Z8 run.sh gate"] and jobs[0]["pct"] == 40, "jobs as the statusline shows them, no service"
    q = {s["project"]: s for s in j["sessions"]}["quiet"]
    assert q["statusline"]["gpi"] and "Z8 run.sh gate" in json.dumps(q["statusline"]["gpi"]), q["statusline"]
    assert q["statusline"]["afk"] is False
