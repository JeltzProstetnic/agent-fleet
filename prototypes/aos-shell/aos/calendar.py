"""What's next, led by the calendar (UN-054): the user's Outlook appointments and the fleet calendar, through life's own
`schedule.py agenda` (read-only, nothing stored — the DEV Q-AOS-OUTLOOK "yes, screen only").

schedule.py already merges the Outlook ICS feed with the fleet calendar's ICS feed, so no Google login is needed here.
Its text output is a contract the voice assistant also reads (schedule.py header): parse it, never change it.
"""
import os
import re
import subprocess
import sys

from aos import overlay
from aos.sources import slug

# The agenda script (`<script> agenda --days N [--from YYYY-MM-DD]`): an installation's own (its overlay's
# "calendar_script", a path under the home); none in the public AFOS until the ICS reader comes (S4).
SCRIPT = ""
NO_CALENDAR = "no calendar is connected yet"


def own_script():
    s = overlay.get("calendar_script", "")
    return os.path.expanduser(s) if isinstance(s, str) and s else SCRIPT
DAY = re.compile(r"^(\w{2,3}) (\d{2})\.(\d{2})\.(\d{4})$")
EVENT = re.compile(r"^  (all day|(\d{2}:\d{2})–(\d{2}:\d{2}))\s+(.*?)(?: \[private\])?$")


def parse_agenda(text):
    days, cur = [], None
    for line in (text or "").splitlines():
        m = DAY.match(line)
        if m:
            wd, d, mo, y = m.groups()
            cur = {"date": f"{y}-{mo}-{d}", "label": f"{wd} {d}.{mo}.", "events": []}
            days.append(cur)
            continue
        e = EVENT.match(line)
        if not cur or not e or line.strip() == "(nothing)":
            continue
        text_ = e.group(4).strip()
        title, place = text_, ""
        pm = re.match(r"^(.*) \(([^()]*)\)$", text_)
        if pm:
            title, place = pm.group(1).strip(), pm.group(2).strip()
        proj = re.match(r"^@([a-z0-9][a-z0-9._-]*)\b", title, re.I)
        # UN-079: an id a desktop can include by shift-click, and the source a desktop filters by — schedule.py's text
        # names no source, so a fleet-calendar title ("@project …", knowledge/fleet-calendar.md) is what tells them apart
        cur["events"].append({"start": e.group(2) or "", "end": e.group(3) or "", "all_day": e.group(1) == "all day",
                              "title": title, "place": place, "private": line.rstrip().endswith("[private]"),
                              "project": proj.group(1) if proj else "",
                              "id": f"cal:{cur['date']}:{e.group(2) or 'all-day'}:{slug(title)}",
                              "source": "fleet" if proj else "outlook"})
    return days


def _run(argv):
    r = subprocess.run(argv, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stdout, r.stderr


class Agenda:
    def __init__(self, runner=_run, script=None):
        """script: the agenda script, default the overlay's; a runner of one's own (a test's fake) always gets asked."""
        self.runner = runner
        self.script = script if script is not None else (own_script() or ("agenda.py" if runner is not _run else ""))

    def read(self, days=7, first=None):
        if not self.script:
            return {"days": [], "error": NO_CALENDAR}
        # the server's own interpreter, never PATH's python3: schedule.py needs icalendar from /usr/bin/python3's user site
        # (the DEV 2026-12-05: "No module named 'icalendar'" after a restart from a shell with miniconda 3.13 first on PATH)
        argv = [sys.executable, self.script, "agenda", "--days", str(days)]
        if first and re.fullmatch(r"\d{4}-\d{2}-\d{2}", first):   # the month tab starts on this week's Monday
            argv += ["--from", first]
        try:
            rc, out, err = self.runner(argv)
        except (OSError, subprocess.SubprocessError) as e:
            return {"days": [], "error": f"the calendar could not be read: {e}"}
        if rc:
            return {"days": [], "error": (err or out).strip().splitlines()[-1] if (err or out).strip() else "the calendar could not be read"}
        return {"days": parse_agenda(out)}
