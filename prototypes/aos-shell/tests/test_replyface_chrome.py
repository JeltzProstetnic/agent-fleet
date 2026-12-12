"""CFG-1456 in a real headless Chrome, offline. The user 2026-12-11, verbatim: "the chat mesages should show not the project icon but
the persona icon"; 2026-12-12: "the coordinator / <its project's> chat shows <the coordinator persona's> icon in chat view, but the other projects show the project
icon. thats wrong. it should be the persona in all session chats". A test server with the Coordinator's session, a project session
(alpha) answered first by the Coordinator, then by the companion who names herself once and answers on, and another (beta) whose
reply is the designer's. Measured by tests/replyface.check.mjs: each reply's face is the persona that wrote it — in the chat and in
a chat widget — and never the project's."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_night_server import _exe
from test_pstate import STUB, hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": 11, "alpha": 21, "beta": 31}


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: idle, pid {pid}, context 30 %\n" for n, pid in SESSIONS.items()))
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, pid in SESSIONS.items()}
    write(trs[11], hook("Coordinator"), user("plan"), reply("**Coordinator** — planned."))
    write(trs[21], hook("Coordinator"), user("hi"), reply("plain start"), user("I am tired"), reply("**Companion** — then rest."),
          user("and?"), reply("rest more"))
    write(trs[31], user("draw"), reply("**Designer** — a sketch."))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}"}
    httpd.shutdown()


def test_every_reply_wears_the_face_of_the_persona_that_wrote_it(desk):
    r = subprocess.run(["node", os.path.join(HERE, "replyface.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["coordinator"] == [["Coordinator — ", "persona:coordinator"]], out["coordinator"]   # the bold name drawn bold
    assert out["alpha"] == [["plain start", "persona:coordinator"], ["Companion — th", "persona:companion"], ["rest more", "persona:companion"]], out["alpha"]
    assert out["alphaProjectArt"] not in [f for _, f in out["alpha"]], "never the project's face"
    assert out["widget"] == [["Designer — a s", "persona:designer"]], out["widget"]
