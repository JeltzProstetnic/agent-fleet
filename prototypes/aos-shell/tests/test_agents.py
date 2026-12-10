"""A session's background work (CFG-1270, UN-118: the DEV "the background agents are not visible from the chat window";
Q-PRIO-1269-1271: a session's subagents and its tmux jobs), read from FIXTURE files in the formats Claude Code and the fleet
write them — measured on WSL 2026-12-04:
  <config>/projects/<cwd>/<sid>.jsonl                          the session: the Agent call, its async_launched result, and a
                                                               user entry holding <task-notification> … <status>completed …
  <config>/projects/<cwd>/<sid>/subagents/agent-<id>.meta.json {agentType, description, toolUseId[, parentAgentId]}
  <config>/projects/<cwd>/<sid>/subagents/agent-<id>.jsonl     the agent's own transcript
  ~/.claude/.gpi-state.json + tmux's AFLEET_PROJECT (tmux-launch.sh, CFG-1007) + the job log's `EXIT_CODE: <rc>`
Never a live transcript, never the real tmux server."""
import json
import os
import subprocess

import pytest

from aos import agents
from aos import nightcare as nc

T0 = 1_796_000_000          # an epoch near the measured ones
ISO = lambda t: __import__("datetime").datetime.fromtimestamp(t, __import__("datetime").timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")   # noqa: E731


def line(obj):
    return json.dumps(obj, separators=(",", ":")) + "\n"   # compact, as Claude Code writes its transcripts


def agent_call(tid, desc, kind, t):
    return line({"type": "assistant", "timestamp": ISO(t), "message": {"role": "assistant", "content": [
        {"type": "tool_use", "id": tid, "name": "Agent", "input": {"description": desc, "subagent_type": kind, "prompt": "secret brief"}}]}})


def launched(tid, aid, t, model="claude-fable-5-1"):
    return line({"type": "user", "timestamp": ISO(t), "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": tid, "content": [{"type": "text", "text": "Async agent launched successfully."}]}]},
        "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": aid, "resolvedModel": model}})


def notice(aid, tid, status, t, ms=1000, note=""):
    text = (f"<task-notification>\n<task-id>{aid}</task-id>\n<tool-use-id>{tid}</tool-use-id>\n<output-file>/tmp/claude-1000/x/tasks/{aid}.output</output-file>\n"
            f"<status>{status}</status>\n<summary>Agent \"x\" finished</summary>\n{note}<result>done</result>\n"
            f"<usage><subagent_tokens>9</subagent_tokens><tool_uses>3</tool_uses><duration_ms>{ms}</duration_ms></usage>\n</task-notification>")
    return line({"type": "user", "timestamp": ISO(t), "message": {"role": "user", "content": text}})


def queued(aid, tid, status, t):
    """the same notice as a queue-operation entry (how a nested agent's end reached the session's transcript, measured)"""
    return line({"type": "queue-operation", "operation": "enqueue", "timestamp": ISO(t),
                 "content": f"<task-notification>\n<task-id>{aid}</task-id>\n<tool-use-id>{tid}</tool-use-id>\n<status>{status}</status>\n</task-notification>"})


def tool_step(cmd, t):
    return line({"type": "assistant", "timestamp": ISO(t), "message": {"role": "assistant", "content": [
        {"type": "tool_use", "id": "t", "name": "Bash", "input": {"command": cmd}}]}})


def say(text, t):
    return line({"type": "assistant", "timestamp": ISO(t), "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}})


class Session:
    """A session's transcript and its subagents folder under tmp_path, written as Claude Code writes them."""

    def __init__(self, root):
        self.path = root / "projects" / "-home-jeltz-x" / "sid-1.jsonl"
        self.sub = root / "projects" / "-home-jeltz-x" / "sid-1" / "subagents"
        self.sub.mkdir(parents=True)
        self.path.write_text(line({"type": "user", "timestamp": ISO(T0), "message": {"role": "user", "content": "go"}}))

    def append(self, *lines):
        with open(self.path, "a") as fh:
            fh.write("".join(lines))

    def agent(self, aid, kind, desc, tid, start, last, steps=(), meta=True, parent=None):
        """meta + own transcript; its last write (mtime) at `last`"""
        if meta:
            m = {"agentType": kind, "description": desc, "toolUseId": tid, "spawnDepth": 2 if parent else 1, "requestShape": "background"}
            if parent:
                m["parentAgentId"] = parent
            (self.sub / f"agent-{aid}.meta.json").write_text(json.dumps(m))
        j = self.sub / f"agent-{aid}.jsonl"
        j.write_text(line({"type": "user", "isSidechain": True, "agentId": aid, "timestamp": ISO(start), "message": {"role": "user", "content": "brief"}})
                     + "".join(steps))
        os.utime(j, (last, last))
        return j


@pytest.fixture
def ses(tmp_path):
    return Session(tmp_path)


# ---- subagents: type, label, runtime, state ----
def test_a_running_agent_its_type_label_start_and_latest_step(ses):
    ses.append(agent_call("toolu_A", "CFG-1274 AFOS chat ends DND", "fable", T0 + 10), launched("toolu_A", "aaa", T0 + 10))
    ses.agent("aaa", "fable", "CFG-1274 AFOS chat ends DND", "toolu_A", T0 + 11, T0 + 300,
              steps=[say("reading", T0 + 20), tool_step("python3 -m pytest prototypes/aos-shell/tests -q\nsecond line", T0 + 290)])
    got = agents.agent_list(str(ses.path), agents.Notices(), T0 + 400, since=T0)
    print(json.dumps(got, indent=1))
    assert len(got) == 1
    a = got[0]
    assert (a["id"], a["type"], a["label"], a["state"], a["model"]) == ("aaa", "fable", "CFG-1274 AFOS chat ends DND", "running", "claude-fable-5-1")
    assert a["started"] == T0 + 11 and a["ended"] is None and a["last"] == T0 + 300 and a["parent"] is None
    assert a["step"] == "Bash(python3 -m pytest prototypes/aos-shell/tests -q)", "the latest tool call, its first line"
    assert "secret brief" not in json.dumps(got), "never the brief"


def test_finished_agents_completed_failed_killed_and_their_end(ses):
    for aid, tid, st in (("ok1", "toolu_1", "completed"), ("bad", "toolu_2", "failed"), ("cut", "toolu_3", "killed")):
        ses.append(agent_call(tid, aid + " job", "general-purpose", T0 + 5), launched(tid, aid, T0 + 5))
        ses.agent(aid, "general-purpose", aid + " job", tid, T0 + 6, T0 + 100)
        ses.append(notice(aid, tid, st, T0 + 102, ms=96_000))
    got = {a["id"]: a for a in agents.agent_list(str(ses.path), agents.Notices(), T0 + 200, since=T0)}
    print({k: (v["state"], v["ended"]) for k, v in got.items()})
    assert {k: v["state"] for k, v in got.items()} == {"ok1": "done", "bad": "failed", "cut": "stopped"}
    assert got["ok1"]["ended"] == T0 + 102


def test_an_interim_report_then_more_work_is_running_again(ses):
    """measured: "This agent stopped with background work of its own still running … the result below may be interim" —
    the agent wrote on after its notice, so it works again"""
    ses.append(agent_call("toolu_R", "builder", "general-purpose", T0), launched("toolu_R", "res", T0))
    ses.append(notice("res", "toolu_R", "completed", T0 + 100, note="<note>may be interim</note>\n"))
    ses.agent("res", "general-purpose", "builder", "toolu_R", T0 + 1, T0 + 900)
    a = agents.agent_list(str(ses.path), agents.Notices(), T0 + 950, since=T0)[0]
    print(a)
    assert a["state"] == "running" and a["ended"] is None


def test_an_agent_from_before_the_session_restarted_and_never_reported_has_ended(ses):
    ses.append(agent_call("toolu_O", "old", "Explore", T0), launched("toolu_O", "old", T0))
    ses.agent("old", "Explore", "old", "toolu_O", T0 + 1, T0 + 50)
    a = agents.agent_list(str(ses.path), agents.Notices(), T0 + 400, since=T0 + 300)[0]
    print(a)
    assert a["state"] == "ended", "its session's process started after its last write: no report will ever come"


def test_finished_agents_go_after_the_window_running_ones_stay(ses):
    ses.append(agent_call("toolu_D", "long done", "general-purpose", T0), launched("toolu_D", "dn", T0))
    ses.agent("dn", "general-purpose", "long done", "toolu_D", T0 + 1, T0 + 10)
    ses.append(notice("dn", "toolu_D", "completed", T0 + 11))
    ses.agent("run", "general-purpose", "still at it", "toolu_X", T0 + 1, T0 + 20)
    now = T0 + 11 + agents.FINISHED_SHOWN + 5
    got = [a["id"] for a in agents.agent_list(str(ses.path), agents.Notices(), now, since=T0)]
    print(got)
    assert got == ["run"]


def test_without_a_meta_the_type_and_label_come_from_the_sessions_agent_call(ses):
    ses.append(agent_call("toolu_M", "no meta here", "writer", T0 + 3), launched("toolu_M", "nom", T0 + 3, model="claude-opus-4-6"))
    ses.agent("nom", None, None, None, T0 + 4, T0 + 60, meta=False)
    a = agents.agent_list(str(ses.path), agents.Notices(), T0 + 70, since=T0)[0]
    print(a)
    assert (a["type"], a["label"], a["model"], a["state"]) == ("writer", "no meta here", "claude-opus-4-6", "running")


def test_a_nested_agent_ends_in_its_parent_agents_transcript(ses):
    ses.append(agent_call("toolu_P", "parent", "general-purpose", T0), launched("toolu_P", "par", T0))
    ses.agent("par", "general-purpose", "parent", "toolu_P", T0 + 1, T0 + 500,
              steps=[notice("kid", "toolu_K", "completed", T0 + 200)])
    ses.agent("kid", "Explore", "child", "toolu_K", T0 + 50, T0 + 199, parent="par")
    got = {a["id"]: a for a in agents.agent_list(str(ses.path), agents.Notices(), T0 + 510, since=T0)}
    print(got)
    assert got["kid"]["state"] == "done" and got["kid"]["parent"] == "par" and got["kid"]["ended"] == T0 + 200
    assert got["par"]["state"] == "running"


def test_a_notice_inside_a_queue_operation_counts(ses):
    ses.agent("qq", "general-purpose", "q", "toolu_Q", T0 + 1, T0 + 30)
    ses.append(queued("qq", "toolu_Q", "completed", T0 + 31))
    a = agents.agent_list(str(ses.path), agents.Notices(), T0 + 40, since=T0)[0]
    assert a["state"] == "done" and a["ended"] == T0 + 31


def test_the_order_running_first_then_newest(ses):
    ses.agent("r1", "general-purpose", "older running", "t1", T0 + 1, T0 + 90)
    ses.agent("r2", "general-purpose", "newer running", "t2", T0 + 50, T0 + 90)
    ses.agent("d1", "general-purpose", "done", "t3", T0 + 60, T0 + 70)
    ses.append(notice("d1", "t3", "completed", T0 + 71))
    got = [a["id"] for a in agents.agent_list(str(ses.path), agents.Notices(), T0 + 100, since=T0)]
    assert got == ["r2", "r1", "d1"]


def test_no_subagents_folder_or_no_transcript_is_no_agents(tmp_path):
    p = tmp_path / "s.jsonl"
    p.write_text("")
    assert agents.agent_list(str(p), agents.Notices(), T0, since=None) == []
    assert agents.agent_list(str(tmp_path / "missing.jsonl"), agents.Notices(), T0, since=None) == []


# ---- the session's transcript is read once, then only what was added ----
def test_notices_read_only_the_new_bytes_and_keep_a_half_written_line(ses):
    ses.append(agent_call("toolu_I", "incr", "general-purpose", T0), launched("toolu_I", "inc", T0))
    n = agents.Notices()
    first = n.scan(str(ses.path))
    assert "inc" not in first["ended"] and first["calls"]["toolu_I"]["agent"] == "inc"
    pos = n.position(str(ses.path))
    full = notice("inc", "toolu_I", "completed", T0 + 9)
    ses.append(full[:40])                      # Claude Code is halfway through writing the line
    assert "inc" not in n.scan(str(ses.path))["ended"]
    ses.append(full[40:])
    got = n.scan(str(ses.path))
    print(n.position(str(ses.path)) - pos, "bytes read after the first scan")
    assert got["ended"]["inc"]["status"] == "completed" and n.position(str(ses.path)) == os.path.getsize(ses.path)
    ses.path.write_text("")                    # a transcript that shrank (rewritten): read again from the start
    assert n.scan(str(ses.path))["ended"] == {}


# ---- tmux jobs: GPI's op → its tmux session → AFLEET_PROJECT ----
class FakeTmux:
    def __init__(self, sessions, env, rc=0, err=""):
        self.sessions, self.env, self.rc, self.err, self.calls = sessions, env, rc, err, []

    def __call__(self, argv, **kw):
        self.calls.append(argv[1:])
        if argv[1] == "list-sessions":
            out = "".join(f"{n}\t{c}\t{p}\n" for n, c, p in self.sessions)
            return subprocess.CompletedProcess(argv, self.rc, out if self.rc == 0 else "", self.err)
        name = argv[argv.index("-t") + 1].lstrip("=")
        v = self.env.get(name)
        return subprocess.CompletedProcess(argv, 0 if v else 1, f"AFLEET_PROJECT={v}\n" if v else "", "" if v else "unknown variable: AFLEET_PROJECT\n")


def test_tmux_projects_reads_each_sessions_pinned_project_once():
    fake = FakeTmux([("voice", "100", "/h/alpha"), ("keepalive", "50", "/h/lab")], {"voice": "alpha"})
    tp = agents.TmuxProjects(run=fake)
    t1, t2 = tp(), tp()
    print(t1, fake.calls)
    assert t1 == t2 == {"voice": {"project": "alpha", "path": "/h/alpha"}, "keepalive": {"project": None, "path": "/h/lab"}}
    assert sum(1 for c in fake.calls if c[0] == "show-environment") == 2, "a session's project is asked once"
    assert all(c[0] in ("list-sessions", "show-environment") for c in fake.calls), "read-only tmux verbs only"
    assert agents.TmuxProjects(run=FakeTmux([], {}, rc=1, err="no server running on /tmp/tmux-1000/default"))() == {}
    assert agents.TmuxProjects(run=FakeTmux([], {}, rc=1, err="something else broke"))() is None


def test_gpi_entries_pair_the_statuslines_jobs_with_their_ops():
    state = {"ops": {"svc": {"label": "a server", "kind": "service", "tmux_session": "svc", "started": T0},
                     "v": {"label": "Voice batch", "pct": 5, "tmux_session": "v", "log_path": "/tmp/v.log", "started": T0 + 1}}}
    got = nc.gpi_entries(state, T0 + 5, live={"svc", "v"})
    assert [(j["label"], op["tmux_session"]) for j, op in got] == [("Voice batch", "v")]
    assert [j for j, _ in got] == nc.gpi_jobs(state, T0 + 5, live={"svc", "v"}), "the top line's jobs, unchanged"


def test_jobs_by_project_with_progress_exit_codes_worktrees_and_leases(tmp_path):
    ok, bad = tmp_path / "ok.log", tmp_path / "bad.log"
    ok.write_text("=== tmux-launch ===\nwork\nEXIT_CODE: 0\n")
    bad.write_text("=== tmux-launch ===\nTraceback\nEXIT_CODE: 3\n")
    state = {"ops": {
        "v": {"label": "Voice batch ivy", "pct": 40, "detail": "IndexTTS-2", "tmux_session": "v", "started": T0},
        "ok": {"label": "rsync done", "tmux_session": "ok", "log_path": str(ok), "started": T0, "completed_at": T0 + 50},
        "bad": {"label": "suite", "tmux_session": "bad", "log_path": str(bad), "started": T0, "completed_at": T0 + 55},
        "wt": {"label": "built in a worktree", "tmux_session": "wt", "started": T0 + 2},
        "stray": {"label": "no tmux", "started": T0 + 3}}}
    table = {"v": {"project": "alpha", "path": "/h/alpha"}, "ok": {"project": "cfg-agent-fleet", "path": "/h/cfg"},
             "bad": {"project": "cfg-agent-fleet", "path": "/h/cfg"}, "wt": {"project": None, "path": "/h/cfg/.claude/worktrees/agent-1"}}
    projects = [{"name": "cfg-agent-fleet", "path": "/h/cfg"}, {"name": "alpha", "path": "/h/alpha"}]
    leases = [{"kind": "lease", "project": "alpha", "job": "v", "amount": 8700, "unit": "MiB", "minutes": 12, "queued": None}]
    got = agents.jobs_by_project(nc.gpi_entries(state, T0 + 60, live=set(table)), table, projects, leases)
    print(json.dumps(got, indent=1))
    assert sorted(got) == ["alpha", "cfg-agent-fleet"], "a job with no tmux session belongs to no tab"
    v = got["alpha"][0]
    assert (v["label"], v["pct"], v["detail"], v["state"], v["started"]) == ("Voice batch ivy", 40, "IndexTTS-2", "running", T0)
    assert v["gpu"] == {"amount": 8700, "unit": "MiB", "queued": None}
    c = {j["label"]: j for j in got["cfg-agent-fleet"]}
    assert (c["rsync done"]["state"], c["rsync done"]["rc"], c["rsync done"]["ended"]) == ("done", 0, T0 + 50)
    assert (c["suite"]["state"], c["suite"]["rc"]) == ("failed", 3)
    assert c["built in a worktree"]["state"] == "running", "no AFLEET_PROJECT: the start directory, worktree stripped, names it"


def test_finished_jobs_stay_for_the_window_after_gpi_dropped_them():
    f = agents.Finished()
    done = {"key": "ok@1", "label": "rsync", "state": "done", "rc": 0, "started": T0, "ended": T0 + 50}
    run = {"key": "v@2", "label": "voices", "state": "running", "started": T0}
    assert f.keep({"cfg": [done, run]}, T0 + 60) == {"cfg": [done, run]}
    later = f.keep({"cfg": [run]}, T0 + 200)          # GPI forgot it after 60 s; the tab keeps it
    print(later)
    assert later == {"cfg": [run, done]}
    assert f.keep({}, T0 + 50 + agents.FINISHED_SHOWN + 1) == {}, "gone after the window"


def test_a_confidential_sessions_background_is_states_and_times_only():
    b = {"agents": [{"id": "aaa", "type": "fable", "label": "a private brief", "model": "m", "step": "Bash(cat secret)", "state": "running",
                     "started": T0, "ended": None, "last": T0 + 5, "parent": None}],
         "jobs": [{"key": "k", "label": "private job", "detail": "x", "pct": 40, "seq": None, "state": "running", "rc": None,
                   "started": T0, "ended": None, "gpu": {"amount": 1, "unit": "MiB", "queued": None}}]}
    r = agents.redact(b)
    print(r)
    assert "private" not in json.dumps(r) and "secret" not in json.dumps(r) and "fable" not in json.dumps(r) and "aaa" not in json.dumps(r)
    assert r["agents"][0]["state"] == "running" and r["agents"][0]["started"] == T0 and r["jobs"][0]["pct"] == 40
    assert r["jobs"][0]["key"] == f"job-{T0}", "a redacted job is keyed by its start, not its place in the list (CFG-1333)"
