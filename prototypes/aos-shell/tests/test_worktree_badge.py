"""CFG-1531 (live 2026-12-14 14:31, the user: "message queue wont queue the message i sent … not delivered — is the session
running? send again"; 18:30: "afos should indicate if a session is i a worktree somehow"): a session ran Claude Code's
EnterWorktree and its cwd became <project>/.claude/worktrees/<name>. fleet-session.sh list labels such a session by its project
and notes `, worktree <name>[ on <branch>]`; AFOS reads that note into the session's live entry, its fleet-state row and the other
machine's snapshot, so the tab and the pane show `worktree: <name>` — and a line to the project goes to that session.

Nothing here reaches a real session: the stub fleet-session.sh logs its calls and answers as scripted."""
import json
import os
import sys
import threading
import urllib.request

import pytest

import server
from aos.fleet import parse_list
from test_night_server import _exe, calls
from test_session_snapshot import box  # noqa: F401 — the snapshot's fixture /proc and config dir

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "tools"))
import session_snapshot  # noqa: E402

LIST = ("cfg-agent-fleet: idle, pid 11, context 40 %\n"
        "alpha: busy, pid 21, context 55 %, worktree slice-1 on wt/slice-1\n")
FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "the old reply" ;;
  send) echo "sent to $2 (pid 21)" ;;
  *) exit 2 ;;
esac
"""


def test_the_list_note_becomes_the_live_entrys_worktree():
    got = parse_list(LIST + "beta: idle, pid 31, context 9 %, worktree gone\n")
    print(json.dumps(got))
    assert got["alpha"] == {"status": "busy", "pid": 21, "context": 55, "worktree": {"name": "slice-1", "branch": "wt/slice-1"}}
    assert got["beta"]["worktree"] == {"name": "gone", "branch": None}
    assert "worktree" not in got["cfg-agent-fleet"], "no note: no worktree, the entry as before"


def test_the_snapshot_parser_reads_the_note_with_or_without_a_context():
    got = session_snapshot.parse_list("alpha: busy, pid 21, worktree slice-1 on wt/slice-1\nbeta: idle, pid 31, context 9 %\n")
    print(json.dumps(got))
    assert got["alpha"] == {"status": "busy", "pid": 21, "context": None, "worktree": {"name": "slice-1", "branch": "wt/slice-1"}}
    assert "worktree" not in got["beta"]


def test_the_other_machines_snapshot_carries_the_worktree(box):  # noqa: F811
    box["fs"].write_text("#!/usr/bin/env bash\n[ \"$1\" = list ] || exit 2\n"
                         "printf 'waity: busy, pid 14, context 30 %%\\nquiet: idle, pid 15, context 12 %%, worktree slice-1 on wt/slice-1\\n"
                         "sealed: waiting, pid 16, context 9 %%, worktree secret-x on secret/y\\n'\n")
    rc, j = box["run"]("--snapshot", stdin="{}")
    assert rc == 0, j
    by = {s["project"]: s for s in j["sessions"]}
    print(json.dumps({k: v.get("worktree") for k, v in by.items()}))
    assert by["quiet"]["worktree"] == {"name": "slice-1", "branch": "wt/slice-1"}
    assert by["waity"]["worktree"] is None
    assert by["sealed"]["worktree"] == {"name": None, "branch": None}, "a confidential session: that it runs in one, never the names"
    assert "secret" not in json.dumps(by["sealed"])


@pytest.fixture
def shell(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text(LIST)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Anna Muster\n\n**Anna Muster** — tester\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    for d in ("c", "alpha"):
        (tmp_path / d).mkdir()
    records = {11: {"status": "idle", "sessionId": "s-coord"}, 21: {"status": "busy", "sessionId": "s-alpha"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def test_the_fleet_state_and_the_session_view_carry_the_worktree(shell):
    fs = _get(shell["base"] + "/api/fleet-state")
    print(json.dumps({k: v.get("worktree") for k, v in fs["sessions"].items()}))
    assert fs["sessions"]["alpha"]["worktree"] == {"name": "slice-1", "branch": "wt/slice-1"}, "the tab's badge reads this"
    assert fs["sessions"]["cfg-agent-fleet"]["worktree"] is None, "no worktree: no badge"
    v = _get(shell["base"] + "/api/session/alpha")
    assert v["live"]["worktree"] == {"name": "slice-1", "branch": "wt/slice-1"}, "the pane's badge reads this"


def test_a_confidential_sessions_worktree_is_a_flag_without_its_names(shell, monkeypatch):
    app, real = shell["app"], shell["app"].fleet
    monkeypatch.setattr(app, "fleet", lambda: {**real(), "screen_hidden": {"alpha"}})
    fs = _get(shell["base"] + "/api/fleet-state")
    print(json.dumps(fs["sessions"]["alpha"]["worktree"]))
    assert fs["sessions"]["alpha"]["worktree"] == {"name": None, "branch": None}
    assert "slice-1" not in json.dumps(fs["sessions"]["alpha"])


def test_a_line_to_a_project_whose_session_runs_in_a_worktree_is_sent_to_it(shell):
    from test_mailbox_server import outbox_texts
    r = _post(shell["base"] + "/api/session/alpha/send", {"text": "hello from the tab"})
    print(json.dumps(r))
    assert r["why"] == "queued" and r["label"] == "queued — busy", r
    assert outbox_texts(shell["tmp"], "s-alpha") == ["hello from the tab"], "the line is mail in the worktree session's outbox (CFG-1705)"
    assert not calls(shell["tmp"], "send"), "nothing typed"
