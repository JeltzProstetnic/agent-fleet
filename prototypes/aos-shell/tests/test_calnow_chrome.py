"""CFG-1374 in a real headless Chrome, offline, with a fake clock, on tests/test_qpin_chrome.py's test server and a fixture
calendar (never the user's): the week starts with today and draws a line at the current time in today's column; the month
highlights today's square with a line at the time of day; both move with the clock; the next meeting is lit from exactly 30
min before its start until its planned end, blinks from 3 min before its start, and stops blinking at once when he clicks
the call link in AFOS (and, for the next meeting, when the call opens as a tab in the docked browser); after midnight both
move on by themselves. Measured by tests/calnow.check.mjs (playwright's page.clock.setFixedTime: Date is fixed, timers run).
Screenshots of the week (lit, blinking) and the month land where the caller says (CFG1374_SHOTS, default /tmp/claude-1000)."""
import datetime
import json
import os
import re
import shutil
import subprocess

import pytest

import server
from aos import calendar
from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.environ.get("CFG1374_SHOTS", "/tmp/claude-1000")
TODAY = datetime.date(2026, 12, 9)   # the fake clock's day, a Wednesday
EVENTS = {
    "2026-12-09": ["all day      Holiday somewhere", "08:00–09:00  Early sync", "10:00–11:00  Project review (Teams)",
                   "10:30–11:30  Design chat", "14:00–15:00  Vendor call (Zoom)", "16:00–16:30  @infrastructure INF-1 check backups"],
    "2026-12-10": ["09:00–10:00  Standup", "13:00–14:00  Lunch talk (Kantine)"],
    "2026-12-11": ["11:00–12:00  Customer demo"],
    "2026-12-14": ["09:00–09:30  Weekly"],
}
WD = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]


def fixture_agenda(argv):
    """schedule.py agenda's text for the days asked (--days N [--from YYYY-MM-DD]), from the fixture above."""
    n = int(argv[argv.index("--days") + 1]) if "--days" in argv else 7
    first = datetime.date.fromisoformat(argv[argv.index("--from") + 1]) if "--from" in argv else TODAY
    out = []
    for i in range(n):
        d = first + datetime.timedelta(days=i)
        out.append(f"{WD[d.weekday()]} {d:%d.%m.%Y}")
        out += [f"  {e}" for e in EVENTS.get(d.isoformat(), [])] or ["  (nothing)"]
    return 0, "\n".join(out) + "\n", ""


@pytest.fixture
def cal_desk(monkeypatch, request):
    monkeypatch.setattr(server, "Agenda", lambda *a, **k: calendar.Agenda(runner=fixture_agenda, script="/fixture/schedule.py"))
    return request.getfixturevalue("desk")


def test_the_fixture_agenda_parses_like_schedule_py():
    days = calendar.parse_agenda(fixture_agenda(["py", "s", "agenda", "--days", "8"])[1])
    assert [d["date"] for d in days][:2] == ["2026-12-09", "2026-12-10"] and len(days) == 8
    assert [e["title"] for e in days[0]["events"]][:3] == ["Holiday somewhere", "Early sync", "Project review"]
    month = calendar.parse_agenda(fixture_agenda(["py", "s", "agenda", "--days", "35", "--from", "2026-12-07"])[1])
    assert month[0]["date"] == "2026-12-07" and len(month) == 35


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_now_line_today_square_and_the_next_meeting_lit_and_blinking(cal_desk, layout):
    os.makedirs(SHOTS, exist_ok=True)
    prefix = os.path.join(SHOTS, f"cfg1374-{layout}")
    r = subprocess.run(["node", os.path.join(HERE, "calnow.check.mjs"), cal_desk["base"], layout, prefix],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    w = out["w0920"]
    # the week: today first, then the seven days after it; the line in today's column only, at 09:20 of the drawn hours
    assert w["dates"][:2] == ["2026-12-09", "2026-12-10"] and len(w["dates"]) == 8, w["dates"]
    assert w["todayCols"] == ["2026-12-09"] and w["lines"] == ["2026-12-09"], w
    h0, h1 = w["h0"], w["h1"]
    assert (h0, h1) == (8, 18), (h0, h1)
    assert abs(w["top"] - 100 * (9 * 60 + 20 - h0 * 60) / ((h1 - h0) * 60)) < 0.05, w["top"]
    assert abs(w["linePx"] - w["bodyH"] * w["top"] / 100) <= 2, w   # drawn where it says
    assert w["hours"] == str(h1 - h0), "the hour lines follow the drawn hours"
    assert w["lit"] == [] and w["blink"] == [], "40 min before the review nothing is lit yet"
    # the clock moves: the line with it; exactly 30 min before its start the review lights up as a whole, calm
    w = out["w0930"]
    assert w["top"] > out["w0920"]["top"] and w["lit"] == ["Project review"] and w["blink"] == [], w
    assert w["litStyle"]["outline"] != out["w0920"]["reviewStyle"]["outline"] or w["litStyle"]["bg"] != out["w0920"]["reviewStyle"]["bg"], w
    # 3 min before the start it blinks hard (fast, on/off)
    w = out["w0957"]
    assert w["lit"] == ["Project review"] and w["blink"] == ["Project review"], w
    assert w["anim"]["name"] == "cnblink" and float(w["anim"]["dur"].rstrip("s")) <= 0.6, w["anim"]
    # he clicks the call link in AFOS: the blinking stops at once, the highlight stays
    j = out["joinedLink"]
    assert j["blink"] == [] and j["lit"] == ["Project review"] and j["joined"] == ["Project review"] and j["ms"] < 500, j
    # overlapping: the running review stays lit, the design chat lights up 30 min ahead, and blinks 3 min ahead (not joined)
    assert out["w1000"]["lit"] == ["Project review", "Design chat"] and out["w1000"]["blink"] == [], out["w1000"]
    assert out["w1027"]["blink"] == ["Design chat"], out["w1027"]
    # the call opens as a tab in the docked browser: the design chat's blinking stops too
    assert out["joinedTab"]["blink"] == [] and "Design chat" in out["joinedTab"]["joined"], out["joinedTab"]
    # at its planned end the review is no longer lit
    assert out["w1100"]["lit"] == ["Design chat"], out["w1100"]
    # the month: today's square highlighted (and only it) with a line at the time of day, moving with the clock
    m = out["m1030"]
    assert m["today"] == ["2026-12-09"] and m["lines"] == ["2026-12-09"], m
    assert abs(m["top"] - 100 * (10 * 60 + 30) / 1440) < 0.05 and m["outline"] >= 2, m
    assert m["lineInside"] is True and m["cellsPlaced"] is True, m
    assert out["m1500"]["top"] > m["top"], out["m1500"]
    # after midnight both move on by themselves: the month's square, and the week on the page starts with the new day
    n = out["midnight"]
    assert n["monthToday"] == ["2026-12-10"] and "2026-12-09" in n["monthPast"], n
    assert n["weekFirst"] == "2026-12-11" and n["weekLines"] == ["2026-12-11"] and n["weekH0"] == 0, n
    for s in out["shots"]:
        assert os.path.getsize(s) > 5000, s
    assert all(re.search(r"cfg1374-(columns|mosaic)-(week|week-blink|month)\.png$", s) for s in out["shots"]), out["shots"]
