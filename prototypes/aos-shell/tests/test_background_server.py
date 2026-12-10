"""CFG-1270 (UN-118) on the server: GET /api/fleet-state carries each session's background work — its subagents (from its
transcript and subagents folder) and its tmux jobs (GPI + the tmux session's AFLEET_PROJECT) — for the chat window. Everything
comes from tmp_path: a stub fleet-session.sh lists the sessions, fixture transcripts stand in for theirs, a stub table for
tmux; a session of the fleet's confidential family is shown like any other on his own screen (CFG-1339)."""
import json
import os
import stat
import threading
import urllib.request

import pytest

import server
from test_agents import ISO, T0, agent_call, launched, line, notice, tool_step

FS_STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  *) exit 2 ;;
esac
"""


def _transcript(root, name, agent_rows):
    """a session transcript with its subagents; agent_rows: (aid, type, label, tool id, start, last write, ended or None)"""
    path = root / "projects" / name / "sid.jsonl"
    sub = root / "projects" / name / "sid" / "subagents"
    sub.mkdir(parents=True)
    body = [line({"type": "user", "timestamp": ISO(T0), "message": {"role": "user", "content": "go"}})]
    for aid, kind, label, tid, start, last, ended in agent_rows:
        body += [agent_call(tid, label, kind, start), launched(tid, aid, start)]
        (sub / f"agent-{aid}.meta.json").write_text(json.dumps({"agentType": kind, "description": label, "toolUseId": tid, "spawnDepth": 1}))
        j = sub / f"agent-{aid}.jsonl"
        j.write_text(line({"type": "user", "timestamp": ISO(start + 1), "message": {"role": "user", "content": "brief"}}) + tool_step("cat private-notes.md", last))
        os.utime(j, (last, last))
        if ended:
            body.append(notice(aid, tid, "completed", ended))
    path.write_text("".join(body))
    return str(path)


@pytest.fixture
def bg(tmp_path, monkeypatch):
    for k in ("GPI_STATE", "AFD_URL", "AFD_TOKEN", "CONTEXT_BUDGET_DIR", "LOOP_STATE_DIR", "CARE_FILE", "CARE_AFK_FILE", "LOOP_STATUS_FILE"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(FS_STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nalpha: idle, pid 21, context 20 %\nsecret: busy, pid 31, context 12 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/secret\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n"
        "| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n"
        "| secret | P2 | — | `~/secret` | x | w | code | active | n |\n| lab | P1 | — | `~/lab` | x | w | code | active | n |\n")
    for d in ("c", "alpha", "secret", "lab"):
        (tmp_path / d).mkdir()
    now = int(__import__("time").time())
    cc = tmp_path / "cc"
    paths = {11: _transcript(cc, "-c", [("aaa", "fable", "CFG-1274 AFOS chat ends DND", "toolu_A", now - 600, now - 20, None),
                                        ("bbb", "general-purpose", "CFG-1267 persona own chat", "toolu_B", now - 900, now - 400, now - 390)]),
             21: _transcript(cc, "-alpha", []),
             31: _transcript(cc, "-secret", [("sss", "Explore", "a private brief about the merger", "toolu_S", now - 60, now - 5, None)])}
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "svc": {"label": "aos-shell prototype :8431", "kind": "service", "tmux_session": "svc", "started": now - 99},
        "voice": {"label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "tmux_session": "voice", "started": now - 50},
        "lane": {"label": "lab sweep", "pct": 70, "tmux_session": "lane", "started": now - 70},
        "hush": {"label": "secret merger export", "pct": 10, "tmux_session": "hush", "started": now - 30}}}))
    table = {"svc": {"project": "cfg-agent-fleet", "path": str(tmp_path / "c")}, "voice": {"project": "alpha", "path": str(tmp_path / "alpha")},
             "lane": {"project": None, "path": str(tmp_path / "lab")}, "hush": {"project": "secret", "path": str(tmp_path / "secret")}}
    records = {11: {"status": "busy", "sessionId": "s-c", "startedAt": (now - 3600) * 1000}, 21: {"status": "idle", "sessionId": "s-p"},
               31: {"status": "busy", "sessionId": "s-s", "startedAt": (now - 3600) * 1000}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)   # never the host's /proc
    monkeypatch.setattr(app, "transcript_for", lambda pid: paths.get(pid))
    monkeypatch.setattr(app, "tmux_live", lambda: set(table))
    monkeypatch.setattr(app, "tmux_projects", lambda: table)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "now": now}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def test_fleet_state_carries_each_sessions_agents_and_jobs(bg):
    s = _get(bg["base"] + "/api/fleet-state")
    print(json.dumps(s["background"], indent=1))
    b = s["background"]
    c = b["cfg-agent-fleet"]
    assert [(a["type"], a["label"], a["state"]) for a in c["agents"]] == [
        ("fable", "CFG-1274 AFOS chat ends DND", "running"), ("general-purpose", "CFG-1267 persona own chat", "done")]
    assert c["agents"][0]["step"] == "Bash(cat private-notes.md)" and c["agents"][1]["ended"] == bg["now"] - 390
    assert c["jobs"] == [], "a service is not a job (CFG-1100)"
    assert [(j["label"], j["pct"], j["state"]) for j in b["alpha"]["jobs"]] == [("Voice batch alpha", 5, "running")] and b["alpha"]["agents"] == []
    assert [j["label"] for j in b["lab"]["jobs"]] == ["lab sweep"], "a project with no live session still shows its jobs in its tab"
    assert [t["label"] for t in s["tasks"] if t["kind"] == "job"] == ["lab sweep", "secret merger export", "Voice batch alpha"], "the top line is unchanged"


def test_a_confidential_sessions_background_is_named_like_any_others(bg):
    """CFG-1339 (the DEV: "i should be able to see <a confidential project> just like other <work> sessions"): the family's
    agents and jobs carry their names on the user's screen (before: states and times only, agents.redact)."""
    s = _get(bg["base"] + "/api/fleet-state")
    sec = s["background"]["secret"]
    print(sec)
    assert [(a["type"], a["label"], a["state"]) for a in sec["agents"]] == [("Explore", "a private brief about the merger", "running")]
    assert [(j["label"], j["pct"], j["key"]) for j in sec["jobs"]] == [("secret merger export", 10, f"hush@{bg['now'] - 30}")]
