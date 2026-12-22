"""Care, loop, AFK and DND as AFOS reads them (CFG-1259, UN-111) and the usage it shows (CFG-1269, UN-118): the fleet's own
state files, read from a temp HOME — never the user's real ~/.afd-care, ~/.afd-afk, ~/.afd-dnd, ~/.afd-loop.d, sidecars, cswap
status or GPI state — and the exact whole-message lines AFOS's controls type. Formats as the fleet writes them:
lib-care.sh care_read, lib-loop.sh loop_read, lib-dnd.sh dnd_paths, statusline-command.sh (the sidecar, CRI and GPI),
cswap-poll.sh status.json, lib-dnd.sh dnd_end_check (## Parked decisions)."""
import json
import time

import pytest

from aos import nightcare as nc


@pytest.fixture
def home(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE"):
        monkeypatch.delenv(k, raising=False)
    return tmp_path


# ---- where the state lives: HOME, and the fleet's own knobs ----
def test_paths_follow_home_and_the_fleets_own_knobs(home):
    p = nc.paths(str(home), {})
    print(p)
    assert p["care"] == str(home / ".afd-care") and p["afk"] == str(home / ".afd-afk") and p["dnd"] == str(home / ".afd-dnd")
    assert p["loops"] == str(home / ".afd-loop.d") and p["sidecars"] == str(home / ".claude")
    assert p["cswap"] == str(home / ".local/state/cswap-fleet/status.json") and p["gpi"] == str(home / ".claude/.gpi-state.json")
    q = nc.paths(str(home), {"CARE_FILE": "/x/care", "LOOP_STATE_DIR": "/x/loops", "CONTEXT_BUDGET_DIR": "/x/sc",
                             "LOOP_STATUS_FILE": "/x/st.json", "GPI_STATE": "/x/gpi.json", "CARE_AFK_FILE": "/x/afk"})
    assert (q["care"], q["loops"], q["sidecars"], q["cswap"], q["gpi"], q["afk"]) == ("/x/care", "/x/loops", "/x/sc", "/x/st.json", "/x/gpi.json", "/x/afk")


# ---- AFK and DND: a flag file that holds its switch time ----
def test_flags_read_on_and_since(home):
    assert nc.read_flag(str(home / ".afd-dnd")) == {"on": False, "since": None}
    (home / ".afd-dnd").write_text("2026-12-04T01:22:00.000Z\n")
    assert nc.read_flag(str(home / ".afd-dnd")) == {"on": True, "since": "2026-12-04T01:22:00.000Z"}


# ---- care: ~/.afd-care, one line (lib-care.sh care_read) ----
def test_care_line_as_lib_care_reads_it(home):
    f = home / ".afd-care"
    assert nc.read_care(str(f)) is None
    f.write_text("active 1796342621 3256007 cfg-agent-fleet 1abe18a0-e762 80 alpha lab\n")
    c = nc.read_care(str(f))
    print(c)
    assert c == {"state": "active", "since": 1796342621, "owner": 3256007, "project": "cfg-agent-fleet", "threshold": 80,
                 "scope": ["alpha", "lab"]}
    f.write_text("armed 1796342621 - cfg-agent-fleet sid 75\n")
    assert nc.read_care(str(f))["scope"] == [] and nc.read_care(str(f))["owner"] is None
    for bad in ("off 1 2 p s 75", "active x 2 p s 75", "active 1 2 p s", "active 1 abc p s 75", ""):
        f.write_text(bad + "\n")
        assert nc.read_care(str(f)) is None, f"malformed line read as care: {bad!r}"


def test_care_covers_its_scope_never_its_caretaker():
    c = {"state": "active", "project": "cfg-agent-fleet", "scope": ["alpha"]}
    assert nc.covers(c, "alpha") and not nc.covers(c, "lab")
    assert nc.covers(c, "work-pdp", "/home/x/work/alpha"),"the scope holds dir basenames (remote-session.sh labels)"
    every = dict(c, scope=[])
    assert nc.covers(every, "lab") and not nc.covers(every, "cfg-agent-fleet"), "the caretaker is not under its own care"
    assert not nc.covers(dict(c, state="armed"), "alpha"), "armed is not yet a shift"
    assert not nc.covers(None, "alpha")


# ---- loop: ~/.afd-loop.d/<claude pid>, key=value (lib-loop.sh) ----
LOOP = ("state=active\narmed=1796340000\npid=4242\nproject=alpha\ncwd={cwd}\nwork=items\nthreshold=80\nmax=5\n"
        "until={until}\nitems=CFG-1 CFG-2\nrestarts=2\nround=3\nround_sid=s\nround_start=1\nround_head=-\n"
        "transcript=-\nround_offset=0\ncls_sid=-\nreason=-\nverdict=-\n")


def test_loop_state_and_what_is_left(home):
    d, proj = home / ".afd-loop.d", home / "alpha"
    d.mkdir(); proj.mkdir()
    until = int(time.mktime(time.strptime("2030-01-02 06:00", "%Y-%m-%d %H:%M")))
    (d / "4242").write_text(LOOP.format(cwd=proj, until=until))
    (proj / "backlog.md").write_text("- [x] [P1] `CFG-1` done thing\n- [ ] [P2] `CFG-2` open thing\n")
    lp = nc.read_loop(str(d), 4242)
    print(lp)
    assert (lp["state"], lp["round"], lp["restarts"], lp["max"], lp["items"]) == ("active", 3, 2, 5, ["CFG-1", "CFG-2"])
    v = nc.loop_view(lp)
    print(v)
    assert v["on"] is True and v["until"] == "06:00"
    assert v["left"] == "round 3 · 3 restart(s) left of 5; until 06:00; items: CFG-1 [x], CFG-2 [ ]", v["left"]
    (d / "4242").write_text("state=active\npid=4242\nmax=-\nuntil=-\nitems=-\nrestarts=0\nround=1\n")
    assert nc.loop_view(nc.read_loop(str(d), 4242))["left"] == "round 1 · restarts unlimited — until no work is left"
    (d / "4242").write_text("state=ended\npid=4242\nreason=no work\nrestarts=4\nround=5\n")
    e = nc.loop_view(nc.read_loop(str(d), 4242))
    assert e["on"] is False and e["state"] == "ended" and "no work" in e["left"]
    assert nc.read_loop(str(d), 999) is None and nc.read_loop(str(d), "../x") is None
    (d / "77").write_text("state=weird\n")
    assert nc.read_loop(str(d), 77) is None


# ---- the context ring: the sidecar and the CRI bands of the statusline ----
def test_cri_bands_match_the_statusline():
    got = {p: nc.cri(p) for p in (0, 49, 50, 59, 60, 79, 80, 100)}
    print(got)
    assert got == {0: "green", 49: "green", 50: "yellow", 59: "yellow", 60: "orange", 79: "orange", 80: "red", 100: "red"}


def test_ring_reads_the_sessions_sidecar(home):
    sc = home / ".claude"
    sc.mkdir()
    (sc / ".context-budget-s1.json").write_text(json.dumps({"pct": 63, "remaining": 37, "size": 1000000, "used_k": 630}))
    assert nc.read_sidecar(str(sc), "s1") == {"pct": 63, "used_k": 630, "size": 1000000}
    assert nc.read_sidecar(str(sc), None) is None and nc.read_sidecar(str(sc), "../etc") is None
    r = nc.ring(40, nc.read_sidecar(str(sc), "s1"))
    assert r == {"pct": 63, "band": "orange", "used_k": 630, "size": 1000000}, "the sidecar is newer than the list's figure"
    assert nc.ring(52, None) == {"pct": 52, "band": "yellow", "used_k": None, "size": None}


# ---- the weekly window: cswap's status.json, never an e-mail address ----
STATUS = {"accounts": [
    {"number": 1, "email": "x@work.example", "alias": "ultra", "active": True, "plan": {"label": "Ultra"},
     "usage": {"sevenDay": {"pct": 90.0, "clock": "Dec 8 21:59", "countdown": "4d 18h", "expectedPct": 32.0, "aheadOfPace": True}}},
    {"number": 2, "email": "y@example.org", "alias": None, "active": False,
     "usage": {"sevenDay": {"pct": 0.0, "clock": "Dec 10 20:00", "countdown": "6d 16h"},
               "fiveHour": {"pct": 18.0, "clock": "21:59", "countdown": "3h 58m", "resetsAt": "2026-12-04T20:59:59Z"}}}]}


def test_weekly_window_of_the_active_account():
    acc = nc.accounts(STATUS)
    print(acc)
    assert acc[0] == {"alias": "ultra", "active": True, "plan": "Ultra", "pct": 90, "clock": "Dec 8 21:59", "countdown": "4d 18h",
                      "expected": 32, "ahead": True, "five": None}
    assert acc[1]["alias"] == "2" and acc[1]["expected"] is None and acc[1]["ahead"] is None
    assert "@" not in json.dumps(acc)
    assert nc.weekly(STATUS)["alias"] == "ultra"
    assert nc.weekly({}) is None and nc.accounts(None) == []


def test_an_account_with_a_5_hour_limit_carries_that_window_too():
    """CFG-1291 (the DEV 2026-12-04: "for accounts with weekly and 5h limit next to each other under User menu, and in
    details"): cswap reports fiveHour only for accounts that have one (Max), none for Ultra."""
    acc = nc.accounts(STATUS)
    assert acc[1]["five"] == {"pct": 18, "clock": "21:59", "countdown": "3h 58m"}
    assert acc[0]["five"] is None


# ---- long-running tasks: GPI as the statusline shows it (no services), GPU leases ----
def test_gpi_jobs_leave_out_services_and_the_dead():
    now = 1_000_000
    state = {"ops": {
        "aos-shell": {"label": "aos-shell prototype :8431", "kind": "service", "tmux_session": "aos-shell", "started": now - 99},
        "voice": {"label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "tmux_session": "voice", "started": now - 50},
        "lane": {"label": "ALP-2073 pass 2", "pct": None, "tmux_session": "lane", "started": now - 900},
        "gone": {"label": "dead job", "pct": 40, "tmux_session": "gone", "started": now - 600},
        "young": {"label": "just started", "tmux_session": "young", "started": now - 3},
        "old-done": {"label": "finished long ago", "pct": 100, "completed_at": now - 120, "started": now - 999},
        "seq": {"label": "sync", "pct": 50, "seq_index": 2, "seq_total": 4, "started": now - 10}}}
    jobs = nc.gpi_jobs(state, now, live={"aos-shell", "voice", "lane"})
    print(jobs)
    assert [j["label"] for j in jobs] == ["sync", "Voice batch alpha", "ALP-2073 pass 2", "just started"], "the statusline's rank: pct high first, then oldest"
    assert jobs[0]["seq"] == "2/4" and jobs[1] == {"kind": "job", "label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "seq": None, "done": False}
    assert [j["label"] for j in nc.gpi_jobs(state, now, live=None)] == ["sync", "dead job", "Voice batch alpha", "ALP-2073 pass 2", "just started"], "without tmux: nothing is hidden for it"
    assert nc.gpi_jobs({}, now) == [] and nc.gpi_jobs(None, now) == []


def test_lease_tasks_from_afds_answer():
    raw = {"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": 1_796_340_600_000,   # ms, as AFD sends them
           "active": [{"project": "alpha", "job": "voice-batch", "amount": 8700, "granted_at": 1_796_340_000_000, "secret": "s3cr3t"}],  # pragma: allowlist secret (a fake lease secret the test proves is never shown)
           "queue": [{"project": "lab", "job": "train", "amount": 12000, "position": 1}]}
    t = nc.lease_tasks(raw)
    print(t)
    assert t == [{"kind": "lease", "project": "alpha", "job": "voice-batch", "amount": 8700, "unit": "MiB", "minutes": 10, "queued": None},
                 {"kind": "lease", "project": "lab", "job": "train", "amount": 12000, "unit": "MiB", "minutes": None, "queued": 1}]
    assert "s3cr3t" not in json.dumps(t) and nc.lease_tasks(None) == []


def test_all_lease_tasks_merges_every_card_and_names_its_resource():
    # CFG-1679 (the user 2026-12-22 13:45: "the jobs top bar item now shows one job, the cru one on the 4090. still no further jobs
    # show"): Jobs read one resource only (gpu:wsl-4090); the Z8's cards' leases never showed
    wsl = {"unit": "MiB", "server_now": 1_796_340_600_000, "queue": [],
           "active": [{"project": "beta", "job": "sweep", "amount": 12000, "granted_at": 1_796_340_000_000}]}
    z0 = {"unit": "MiB", "server_now": 1_796_340_600_000, "queue": [{"project": "lab", "job": "train", "amount": 9000, "position": 1}],
          "active": [{"project": "gamma", "job": "speech", "amount": 11000, "granted_at": 1_796_340_600_000, "secret": "s"}]}  # pragma: allowlist secret (a fake lease secret the test proves is never shown)
    t = nc.all_lease_tasks({"gpu:wsl-4090": wsl, "gpu:z8-0": z0, "gpu:z8-1": None})
    print(t)
    assert [(x["resource"], x["project"], x["queued"]) for x in t] == [
        ("gpu:wsl-4090", "beta", None), ("gpu:z8-0", "gamma", None), ("gpu:z8-0", "lab", 1)]
    assert all({k: v for k, v in x.items() if k != "resource"} in nc.lease_tasks(r) for x, r in zip(t, (wsl, z0, z0)))
    assert "secret" not in json.dumps(t) and nc.all_lease_tasks({}) == [] and nc.all_lease_tasks(None) == []


# ---- parked decisions: the `## Parked decisions` block (lib-dnd.sh dnd_end_check) ----
HANDOVER = """<!-- Action: await-user-decision -->
# Handover

## Parked decisions
- Q-PA-1: ship it? options: yes (recommended), no
  more words on the next line
- **Q-PA-2** — which colour? red (recommended), blue
- none

### Q-PA-3: a sub-heading form
its options here

## Next Session Task
- Q-PA-9: not parked, another section
"""


def test_parked_decisions_one_per_item_until_the_next_heading():
    got = nc.parked(HANDOVER)
    print(got)
    assert [d["id"] for d in got] == ["Q-PA-1", "Q-PA-2", "Q-PA-3"]
    assert got[0]["text"] == "ship it? options: yes (recommended), no more words on the next line"
    assert got[1]["text"] == "which colour? red (recommended), blue" and got[2]["text"] == "a sub-heading form its options here"
    assert nc.parked("# x\n\n## Parked decisions\n- (none)\n") == [] and nc.parked("no block\n") == []
    assert nc.parked("### Parked decisions\n- a question without an id\n")[0] == {"id": None, "text": "a question without an id"}


def test_parked_in_a_project_reads_handover_files_once_each(home):
    p = home / "proj"
    (p / "docs").mkdir(parents=True)
    (p / "docs" / "pending-x.md").write_text(HANDOVER)
    (p / "session-context.md").write_text("## Parked decisions\n- Q-PA-1: ship it? (again)\n- Q-PA-4: a new one\n")
    (p / "next-session-task.md").write_text("task: true\n")
    got = nc.parked_in(str(p))
    print(got)
    assert [d["id"] for d in got] == ["Q-PA-1", "Q-PA-2", "Q-PA-3", "Q-PA-4"]
    assert nc.parked_in(str(home / "missing")) == [] and nc.parked_in("") == []


def test_parked_in_skips_settled_files_and_struck_items(home):
    """CFG-1329: AFOS listed two "parked decisions" from a pending file already `Action: reference` / `status=done`, one of
    them struck through as moot — settled files and struck items are not open decisions."""
    p = home / "proj"
    (p / "docs").mkdir(parents=True)
    (p / "docs" / "pending-ref.md").write_text("<!-- Action: reference -->\n<!-- Tracked-by: CFG-1 -->\n# Old\n\n## Parked decisions\n- Q-REF-1: settled long ago\n")
    (p / "docs" / "pending-done.md").write_text("<!-- Action: act -->\n<!-- Work: stage=care; status=done; next=none; approved=none -->\n"
                                                "# Care\n\n## Parked decisions\n- Q-DONE-1: care ended, moot\n")
    (p / "docs" / "pending-bare.md").write_text("Action: reference\n# Bare header form\n\n## Parked decisions\n- Q-BARE-1: also settled\n")
    (p / "docs" / "pending-live.md").write_text("<!-- Action: await-user-decision -->\n<!-- Work: stage=build; status=open; next=ask -->\n"
                                                "# Live\n\n## Parked decisions\n- Q-LIVE-1: still open? yes, no\n- ~~Q-LIVE-2: moot, struck through~~\n"
                                                "- **~~Q-LIVE-3~~** — struck id in bold\n- Q-LIVE-4: open too\n")
    got = nc.parked_in(str(p))
    print(got)
    assert [d["id"] for d in got] == ["Q-LIVE-1", "Q-LIVE-4"], got
    assert nc.parked("## Parked decisions\n- ~~a struck one without an id~~\n- a live one\n") == [{"id": None, "text": "a live one"}]


def test_answered_records_close_a_parked_decision(home):
    """CFG-1430: an answered parked decision never left the handover, so AFOS kept counting it (the user saw six he had
    answered). parked-answer-record.sh (PostToolUse on AskUserQuestion) leaves <loops>/parked-answered/<ID> =
    "<epoch> <project>" + the answer; AFOS counts only the IDs without such a record for this project."""
    p = home / "proj"
    (p / "docs").mkdir(parents=True)
    (p / "docs" / "pending-x.md").write_text("## Parked decisions\n- Q-PA-1: ship it?\n- Q-PA-2: which colour?\n- Q-PA-3: merge?\n")
    d = home / ".afd-loop.d" / "parked-answered"
    d.mkdir(parents=True)
    (d / "Q-PA-2").write_text("1796342621 proj\nred\n")
    (d / "Q-PA-3").write_text("1796342622 other\nno\n")    # another project's decision with the same ID
    (d / "Q-PA-4").write_text("garbage\n")                 # malformed: ignored
    (d / "not an id").write_text("1 proj\nx\n")
    got = nc.answered_ids(str(d))
    print(got)
    assert got == {"Q-PA-2": {"at": 1796342621, "project": "proj", "answer": "red"},
                   "Q-PA-3": {"at": 1796342622, "project": "other", "answer": "no"}}
    assert nc.answered_ids(str(home / "missing")) == {}
    assert [x["id"] for x in nc.parked_in(str(p), got)] == ["Q-PA-1", "Q-PA-3"], "answered here: gone; answered elsewhere: open"
    assert [x["id"] for x in nc.parked_in(str(p))] == ["Q-PA-1", "Q-PA-2", "Q-PA-3"]
    assert nc.paths(str(home), {})["answered"] == str(d)
    assert nc.paths(str(home), {"LOOP_STATE_DIR": "/x/loops"})["answered"] == "/x/loops/parked-answered"


def test_ids_are_whole_tokens_as_the_handovers_write_them(home):
    """CFG-1430 review: the IDs in this fleet's handovers are Q- plus letters, digits and hyphens — Q-1430-RULE, Q-PC-COMPUTE,
    Q-alpha-3 — so an ID is the whole token, case as written: Q-1430-RULE is not Q-1430 (a prefix collision), and a record
    named like one of them is read."""
    text = ("## Parked decisions\n- Q-1430-RULE: the rule text?\n- **Q-1430-RULE2** — a sibling\n- Q-1430: the bare one\n"
            "- Q-1430-BUILDER-1: builder\n- Q-CFG-PXLIVE: live?\n- Q-1424-ROUTE: route\n- Q-PRIO-1210: priority\n"
            "- Q-PC-COMPUTE: compute here?\n- Q-alpha-3: lower case\n- Q-BETA-5: five\n- Q-1441-BUILDER-2: two\n")
    got = nc.parked(text)
    print(got)
    assert [d["id"] for d in got] == ["Q-1430-RULE", "Q-1430-RULE2", "Q-1430", "Q-1430-BUILDER-1", "Q-CFG-PXLIVE", "Q-1424-ROUTE",
                                      "Q-PRIO-1210", "Q-PC-COMPUTE", "Q-alpha-3", "Q-BETA-5", "Q-1441-BUILDER-2"]
    assert got[0]["text"] == "the rule text?" and got[1]["text"] == "a sibling" and got[7]["text"] == "compute here?"
    d = home / ".afd-loop.d" / "parked-answered"
    d.mkdir(parents=True)
    for n in ("Q-1430", "Q-PC-COMPUTE", "Q-alpha-3", "Q-1441-BUILDER-2"):
        (d / n).write_text("1796342621 proj\nyes\n")
    assert set(nc.answered_ids(str(d))) == {"Q-1430", "Q-PC-COMPUTE", "Q-alpha-3", "Q-1441-BUILDER-2"}
    p = home / "proj"
    (p / "docs").mkdir(parents=True)
    (p / "docs" / "pending-x.md").write_text(text)
    assert [x["id"] for x in nc.parked_in(str(p), nc.answered_ids(str(d)))] == \
        ["Q-1430-RULE", "Q-1430-RULE2", "Q-1430-BUILDER-1", "Q-CFG-PXLIVE", "Q-1424-ROUTE", "Q-PRIO-1210", "Q-BETA-5"]


# ---- the exact whole-message lines AFOS types (the fleet's quick commands) ----
def test_loop_lines_for_every_mode():
    ok = {"on": {"mode": "on"}, "off": {"mode": "off"}, "count": {"mode": "count", "n": 3},
          "until": {"mode": "until", "at": "06:30"}, "items": {"mode": "items", "items": ["cfg-1259", "CFG-1269", "CFG-1259"]}}
    got = {k: nc.loop_line(b) for k, b in ok.items()}
    print(got)
    assert got == {"on": ("loop", None), "off": ("loop off", None), "count": ("loop 3", None), "until": ("loop 06:30", None),
                   "items": ("loop CFG-1259 CFG-1269", None)}
    for bad in ({"mode": "count", "n": 0}, {"mode": "count", "n": 100}, {"mode": "count", "n": "3; rm"}, {"mode": "until", "at": "24:00"},
                {"mode": "until", "at": "6:30"}, {"mode": "items", "items": []}, {"mode": "items", "items": ["CFG-1 x"]},
                {"mode": "items", "items": ["x" * 3]}, {"mode": "items", "items": "CFG-1"}, {"mode": "forever"}, {}):
        line, why = nc.loop_line(bad)
        assert line is None and why, f"{bad} gave {line!r}"


def test_care_lines():
    live = {"alpha", "lab", "cfg-agent-fleet"}
    assert nc.care_line(True, [], None, live) == ("care", None)
    assert nc.care_line(True, ["alpha", "lab"], 80, live) == ("care alpha lab 80", None)
    assert nc.care_line(True, ["alpha"], "", live) == ("care alpha", None)
    assert nc.care_line(False, ["alpha"], 80, live) == ("care off", None)
    assert nc.care_line(True, ["alpha"], 50, live) == ("care alpha 50", None), "CFG-1458: the range starts at 50"
    assert nc.care_line(True, [], "55", live) == ("care 55", None)
    for projects, t in ((["nope"], None), (["alpha; rm"], None), ([], 49), ([], 91), ([], "x")):
        line, why = nc.care_line(True, projects, t, live)
        assert line is None and why, f"{projects} {t} gave {line!r}"


def test_night_lines():
    assert nc.night_lines("on") == ["dnd", "care"], "good night: DND (AFK comes with it) and care for every live session"
    assert nc.night_lines("off") == ["dnd off", "care off"]
    assert nc.night_lines("dnd", on=True) == ["dnd"] and nc.night_lines("dnd", on=False) == ["dnd off"]
    assert nc.night_lines("bogus") is None


# ---- the user's name: the fleet's user profile, else the account ----
def test_user_name_from_the_profile():
    assert nc.user_name("# User Profile — Anna Muster\n\n**Anna Muster** — R&D …\n") == "Anna"
    assert nc.user_name("# User Profile - Ada Lovelace\n") == "Ada"
    assert nc.user_name("**Grace Hopper** — admiral\n") == "Grace"
    assert nc.user_name("") is None and nc.user_name("# Something else\n") is None
