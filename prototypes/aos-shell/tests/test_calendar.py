import sys
from aos import calendar

AGENDA = """Thu 03.12.2026
  all day      Holiday somewhere
  10:00–10:15  @infrastructure INF-1 check backups
  11:00–12:00  Project review (Room 4.12, Schaan)
  12:00–13:30  Lunch (team) (Kantine)
  13:30–15:30  Doctor [private]
Fri 04.12.2026
  (nothing)
Sat 05.12.2026
  08:30–09:00  Standup (Teams)
"""


def test_agenda_text_becomes_days_with_times_titles_places():
    days = calendar.parse_agenda(AGENDA)
    assert [d["date"] for d in days] == ["2026-12-03", "2026-12-04", "2026-12-05"]
    assert days[0]["label"] == "Thu 03.12." and days[1]["events"] == []
    ev = days[0]["events"]
    assert ev[0] == {"start": "", "end": "", "all_day": True, "title": "Holiday somewhere", "place": "", "private": False, "project": "",
                     "id": "cal:2026-12-03:all-day:holiday-somewhere", "source": "outlook"}   # UN-079: an id to include, a source to filter
    assert ev[1]["title"] == "@infrastructure INF-1 check backups" and ev[1]["project"] == "infrastructure" and ev[1]["source"] == "fleet"
    assert (ev[2]["start"], ev[2]["end"], ev[2]["title"], ev[2]["place"]) == ("11:00", "12:00", "Project review", "Room 4.12, Schaan")
    assert (ev[3]["title"], ev[3]["place"]) == ("Lunch (team)", "Kantine")       # only the last bracket is the place
    assert ev[4]["private"] is True and ev[4]["title"] == "Doctor"


def test_garbage_and_errors():
    assert calendar.parse_agenda("") == []
    assert calendar.parse_agenda("Traceback (most recent call last):\n  boom") == []


def test_agenda_runs_life_schedule_read_only_and_reports_failure():
    calls = []

    def run(argv):
        calls.append(argv)
        return 0, AGENDA, ""
    a = calendar.Agenda(runner=run, script="/x/schedule.py")
    r = a.read(days=7)
    assert calls[-1] == [sys.executable, "/x/schedule.py", "agenda", "--days", "7"]
    assert len(r["days"]) == 3 and "error" not in r
    bad = calendar.Agenda(runner=lambda argv: (1, "", "The calendar link was probably reset — get a new one"), script="/x")
    assert bad.read()["days"] == [] and "link was probably reset" in bad.read()["error"]
    missing = calendar.Agenda(runner=lambda argv: (_ for _ in ()).throw(FileNotFoundError("no python")), script="/x")
    assert missing.read()["days"] == [] and missing.read()["error"]


def test_agenda_can_start_on_a_given_day_and_refuses_anything_else():
    calls = []
    a = calendar.Agenda(runner=lambda argv: calls.append(argv) or (0, "", ""), script="/x/schedule.py")
    a.read(days=35, first="2026-11-30")
    assert calls[-1] == [sys.executable, "/x/schedule.py", "agenda", "--days", "35", "--from", "2026-11-30"]
    a.read(days=7, first="2026-11-30; rm")
    assert calls[-1] == [sys.executable, "/x/schedule.py", "agenda", "--days", "7"]
