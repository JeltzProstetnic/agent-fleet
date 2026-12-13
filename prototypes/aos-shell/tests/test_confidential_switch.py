"""CFG-1339 on the server. The DEV 2026-12-08, seeing "<a work project> is confidential: status only — busy, 30 % context":
"LOL WTF … i should be able to see <it> just like other <work> sessions". The rule he approved the same day (global/CLAUDE.md,
the corporate content boundary): work content may be handled and SHOWN on the user's machines by the coordinator — cfg's
session and AFOS — and must never leave them except by the listed routes. So the fleet's confidential family
(fleet-session-confidential.conf) is split by ONE switch (aos/confidential.py) into two named sets: what AFOS hides on the
user's own screen (nothing now) and what stays out of every path whose output can leave his machines (the whole family, as
before).

A fixture work family — work and its child safety — with invented content: a transcript, an open AskUserQuestion, a
backlog, a handover with a parked decision, a tmux job. No real session, file or service of the user's is touched: the driver
is a stub that logs its argv, everything lives under tmp_path."""
import ast
import json
import os
import stat
import threading
import time
import urllib.request

import pytest

import server
from aos import brains, confidential
from test_dialog_round import write_round

HERE = os.path.dirname(os.path.abspath(__file__))
SHELL = os.path.dirname(HERE)
FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send|start) echo ok ;;
  [0-9]*) echo ok ;;
  *) exit 2 ;;
esac
"""
CHAT = [{"type": "user", "message": {"content": "which solvent class goes into the SDS draft for the new primer?"}},
        {"type": "assistant", "message": {"content": [{"type": "text", "text": "**Coordinator** — class 3, unless the flash point says otherwise."}]}}]
ASK = {"id": "toolu_chem", "questions": [{"question": "Q-CHS-FLASH: take the flash point from the supplier sheet?", "header": "Flash point",
                                          "multiSelect": False, "options": [{"label": "Yes", "description": "the supplier sheet"},
                                                                            {"label": "No", "description": "measure it here"}]}]}
HANDOVER = ("<!-- Action: act -->\n<!-- Work: stage=draft; status=open; next=Check the flash points of the primer solvents -->\n"
            "# SDS draft\n\n## Parked decisions\n- Q-CHS-1: which solvent class for the primer SDS?\n")
FAMILY = {"work", "safety"}


@pytest.fixture
def shell(tmp_path, monkeypatch):
    for k in ("GPI_STATE", "AFD_URL", "AFD_TOKEN", "CONTEXT_BUDGET_DIR", "LOOP_STATE_DIR", "CARE_FILE", "CARE_AFK_FILE", "LOOP_STATUS_FILE",
              "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nsafety: busy, pid 61, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("# the fleet's family\nconfidential_parent=work\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| work | P1 | — | `~/work` | x | w | corporate | active | the company |\n"
        "| safety | P1 | work | `~/work/safety` | x | w | code | active | SDS tooling |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    chem = tmp_path / "work" / "safety"
    (chem / "docs").mkdir(parents=True)
    (tmp_path / "c").mkdir()
    (chem / "backlog.md").write_text("- [ ] [P1] `CHS-1` **Review the solvent table**\n- [x] [P2] `CHS-2` **Old thing**\n")
    (chem / "docs" / "pending-sds.md").write_text(HANDOVER)
    trs = {61: tmp_path / "safety.jsonl"}
    write_round(trs[61], ask=ASK, before=CHAT)
    now = int(time.time())
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "sds": {"label": "safety SDS export", "pct": 10, "detail": "primer batch", "tmux_session": "sds", "started": now - 30}}}))
    table = {"sds": {"project": "safety", "path": str(chem)}}
    records = {11: {"status": "idle", "sessionId": "s11"}, 61: {"status": "busy", "sessionId": "s61", "startedAt": (now - 3600) * 1000}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)   # never the host's /proc
    monkeypatch.setattr(app, "tmux_live", lambda: set(table))
    monkeypatch.setattr(app, "tmux_projects", lambda: table)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "trs": trs, "app": app, "now": now}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def _calls(tmp):
    p = tmp / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


# ---- the one switch and its two sets ----
def test_the_switch_splits_the_family_into_a_screen_set_and_an_egress_set(monkeypatch):
    s = confidential.split(FAMILY)
    assert s == {"screen": set(), "egress": FAMILY}, "on: the screen hides nothing, every outbound path keeps the family out"
    assert confidential.SHOW_ON_SCREEN is True, "CFG-1339: the user sees his work sessions like any other"
    monkeypatch.setattr(confidential, "SHOW_ON_SCREEN", False)
    assert confidential.split(FAMILY) == {"screen": FAMILY, "egress": FAMILY}, "off: the old status-only screen"
    assert confidential.split(set()) == {"screen": set(), "egress": set()}


def test_the_fleet_names_both_sets_and_has_no_unnamed_confidential_set(shell):
    fl = shell["app"].fleet()
    assert fl["screen_hidden"] == set() and fl["egress_closed"] == FAMILY, (fl["screen_hidden"], fl["egress_closed"])
    assert "confidential" not in fl, "every caller says which set it uses"


# ---- on his screen: a work session like any other ----
def test_a_work_sessions_chat_and_console_views_are_shown_in_full(shell):
    s = _get(shell["base"] + "/api/session/safety")
    assert s["confidential"] is False and s["live"]["status"] == "waiting", s["live"]
    texts = [m["text"] for m in s["messages"]]
    assert any("solvent class" in t for t in texts) and any("flash point" in t for t in texts), texts
    c = _get(shell["base"] + "/api/session/safety?view=console")
    assert c["confidential"] is False and any("solvent class" in m["text"] for m in c["messages"]), c["messages"]


def test_a_work_sessions_question_card_is_shown_from_afos(shell):
    """The work session's question is on the user's screen like any other's. CFG-1503: no hook holds it in this test, so the card
    is read-only (`ask-console`) and an answer from here is refused — never typed into the console (before: the driver's `answer`)."""
    s = _get(shell["base"] + "/api/session/safety")
    d = s["dialog"]
    assert d["kind"] == "ask-console" and d["id"] == "toolu_chem" and d["label"] == "safety asks in its console", d
    assert d["questions"][0]["question"] == ASK["questions"][0]["question"]
    fs = _get(shell["base"] + "/api/fleet-state")
    assert fs["sessions"]["safety"]["question"] is True
    q = next(x for x in fs["questions"] if x["project"] == "safety")
    assert q["kind"] == "ask-console" and "flash point" in json.dumps(q["dialog"]), "the pinned card in every tab carries the question"
    r = _post(shell["base"] + "/api/session/safety/answer", {"id": "toolu_chem", "answers": [{"picks": [1], "text": ""}]})
    assert r["ok"] is False and r["why"] == "console", r
    assert not any(c[0] == "61" for c in _calls(shell["tmp"])), _calls(shell["tmp"])


def test_a_work_projects_whats_next_board_parked_decisions_and_tile_are_shown(shell):
    st = _get(shell["base"] + "/api/state")
    nxt = [n for n in st["next"] if n["project"] == "safety"]
    assert any("flash points" in n["title"] for n in nxt), st["next"]
    assert not any("confidential" in n["title"] for n in nxt)
    tile = next(p for p in st["items"]["projects"] if p["name"] == "safety")
    assert tile["confidential"] is False and tile["type"] == "code" and tile["detail"] == "SDS tooling", tile
    b = _get(shell["base"] + "/api/board")
    assert ("safety", "CHS-1", "selected") in {(c["project"], c["id"], c["state"]) for c in b["cards"]}, b
    assert b["confidential"] == [] and "safety" in b["projects"]
    fs = _get(shell["base"] + "/api/fleet-state")
    parked = fs["sessions"]["safety"]["parked"]
    assert parked and parked[0]["id"] == "Q-CHS-1" and "solvent class" in parked[0]["text"], parked
    assert any(d["project"] == "safety" and d["id"] == "Q-CHS-1" for d in fs["parked"])


def test_a_work_sessions_background_work_and_error_dot_are_named(shell, monkeypatch):
    base, app, now = shell["base"], shell["app"], shell["now"]
    jobs = _get(base + "/api/fleet-state")["background"]["safety"]["jobs"]
    assert [(j["key"], j["label"], j["detail"], j["pct"]) for j in jobs] == [(f"sds@{now - 30}", "safety SDS export", "primer batch", 10)], jobs
    # the error dot says what failed (CFG-1344), as for any other project — the round answered first, so no question outranks it
    write_round(shell["trs"][61], ask=ASK, before=CHAT, answered=True)
    monkeypatch.setattr(app, "background", lambda *a: {"safety": {"agents": [], "jobs": [
        {"key": "sds@1", "label": "safety SDS export", "state": "failed", "rc": 1, "started": now - 60, "ended": now - 10}]}})
    app._cache.clear()
    s = _get(base + "/api/fleet-state")["sessions"]["safety"]
    assert (s["state"], s["why"]) == ("error", "safety SDS export exited 1"), s
    v = _get(base + "/api/session/safety")["live"]
    assert (v["state"], v["why"]) == ("error", "safety SDS export exited 1"), v


def test_the_switch_off_brings_the_status_only_screen_back(shell, monkeypatch):
    """One switch gates every display path: flipped off, the fixture's tab, card, board and parked list are status only again."""
    monkeypatch.setattr(confidential, "SHOW_ON_SCREEN", False)
    shell["app"]._cache.clear()
    s = _get(shell["base"] + "/api/session/safety")
    assert s["confidential"] is True and s["messages"] == [] and s["dialog"] == {"kind": "confidential"}, s
    assert "solvent" not in json.dumps(s)
    assert _get(shell["base"] + "/api/board")["confidential"] == ["safety"]
    fs = _get(shell["base"] + "/api/fleet-state")
    assert fs["sessions"]["safety"]["parked"] == [{"id": None, "text": None}]
    assert "solvent" not in json.dumps(fs) and "SDS export" not in json.dumps(fs["background"])


# ---- off his machines: the family stays out, switch or no switch ----
@pytest.mark.parametrize("opt", [{"kind": "fleet", "id": "fleet"}, {"kind": "openai", "id": "lmstudio"}, {"kind": "openai", "id": "medgemma"},
                                 {"kind": "openai", "id": "z8", "url": "http://z8:8080"}])
def test_a_brains_system_prompt_names_no_work_project(shell, opt):
    """The one AFOS path that carries project-derived text out: a persona brain's system prompt (UN-108, the project names she
    may suggest a session for). The egress set keeps the family out — the fleet's Claude, LM Studio and the Z8 alike (the Z8's
    address is whatever the user typed), as before CFG-1339."""
    names = shell["app"].prompt_projects(opt)
    assert "cfg-agent-fleet" in names and not FAMILY & set(names), names
    prompt = brains.system_prompt({"name": "Coordinator", "role": "the coordinator"}, "dry", names)
    assert prompt.endswith("The user's projects: cfg-agent-fleet.") and "safety" not in prompt, prompt[-200:]
    # (brains.TOOLS_NOTE itself quotes the desktop sentence "only work" as an example — a fixed phrase, not a project name)


@pytest.mark.parametrize("opt", [{"kind": "azure", "id": "azure"}, {"kind": "perplexity", "id": "perplexity"}])
def test_azure_and_perplexity_get_no_project_names_at_all(shell, opt):
    assert shell["app"].prompt_projects(opt) == []


def test_afos_has_no_telegram_or_afd_notify_path():
    """The inventory behind CFG-1339: nothing in aos/ or server.py sends to Telegram or `afd notify` — the AFK relay of questions
    is the fleet's, not AFOS's. A path added later must gate on fleet()["egress_closed"]; this test makes it name itself."""
    hits = []
    files = [os.path.join(SHELL, "server.py")] + [os.path.join(SHELL, "aos", f) for f in sorted(os.listdir(os.path.join(SHELL, "aos"))) if f.endswith(".py")]
    for path in files:
        with open(path, encoding="utf-8") as fh:
            tree = ast.parse(fh.read(), path)
        docs = {id(n.value) for n in ast.walk(tree) if isinstance(n, ast.Expr) and isinstance(n.value, ast.Constant) and isinstance(n.value.value, str)}
        for n in ast.walk(tree):
            if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in docs:
                low = n.value.lower()
                if "telegram" in low or low.strip() == "notify" or "afd notify" in low:
                    hits.append((os.path.relpath(path, SHELL), n.lineno, n.value[:60]))
    assert hits == [], hits
