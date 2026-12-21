"""CFG-1654: AFOS on the Z8 showed 'care off' while the care shift on WSL was active — care, DND and AFK are files on the
machine the Coordinator runs on, and AFOS read only its own. With the Coordinator on another machine (machines.json
"coordinator"), the moon, its care switch and the tabs' care marks come from THAT machine's snapshot ("night" and each
session's care/caretaker); without the key, this machine's files as before. The fake runner stands for ssh; no ssh."""
import json

import pytest

from test_coord_remote import COORD, SNAP, _get, _shell
from test_machines import CONFIG, ran

CARE = {"state": "active", "since": 1797858326, "owner": 41499, "project": "fleet-care", "threshold": 50, "scope": []}
NIGHT = {"care": CARE, "dnd": {"on": True, "since": "2026-12-21T21:00"}, "afk": {"on": False, "since": None}}
CARETAKER = dict(COORD, project="fleet-care", pid=41499, sid="41499:s-1", care=False, caretaker=True)
SNAP_NIGHT = dict(SNAP, night=NIGHT, sessions=[dict(COORD, care=True, caretaker=False), CARETAKER])


def _with(s, snap):
    s["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    return s


@pytest.fixture
def there(tmp_path, monkeypatch):
    s = _shell(tmp_path, monkeypatch, dict(CONFIG, coordinator="z8"))
    yield s
    s["httpd"].shutdown()


@pytest.fixture
def here(tmp_path, monkeypatch):
    s = _shell(tmp_path, monkeypatch, CONFIG)
    yield s
    s["httpd"].shutdown()


def test_the_moon_shows_the_coordinator_machines_care_dnd_and_afk(there):
    _with(there, SNAP_NIGHT)
    code, fs = _get(there["base"] + "/api/fleet-state")
    assert code == 200
    assert fs["care"] == CARE, "the shift on the Coordinator's machine — not this machine's missing ~/.afd-care"
    assert fs["dnd"]["on"] is True and fs["night"] is True and fs["afk"]["on"] is False


def test_the_other_machines_tabs_carry_their_care_marks(there):
    _with(there, SNAP_NIGHT)
    _, fs = _get(there["base"] + "/api/fleet-state")
    s = fs["sessions"]
    assert s["cfg-agent-fleet@z8"]["care"] is True and s["cfg-agent-fleet@z8"]["caretaker"] is False
    assert s["fleet-care@z8"]["caretaker"] is True and s["fleet-care@z8"]["care"] is False


def test_an_old_snapshot_without_night_reads_care_off_not_an_error(there):
    _with(there, SNAP)   # a machine whose session_snapshot.py predates CFG-1654
    code, fs = _get(there["base"] + "/api/fleet-state")
    assert code == 200 and fs["care"] is None and fs["sessions"]["cfg-agent-fleet@z8"]["care"] is False


def test_without_the_key_the_moon_reads_this_machines_files_as_before(here):
    _with(here, SNAP_NIGHT)
    (here["tmp"] / ".afd-care").write_text("active 1797000000 77 lab s 60\n")
    _, fs = _get(here["base"] + "/api/fleet-state")
    assert fs["care"]["project"] == "lab" and fs["care"]["threshold"] == 60 and fs["dnd"]["on"] is False


def _sends(s, wait=10.0):
    import time
    end = time.time() + wait
    while time.time() < end:
        out = [c for c in s["fake"].calls if c[1] == "send"]
        if out:
            return out
        time.sleep(0.1)
    return []


@pytest.mark.parametrize("on,line", [(True, "afk"), (False, "afk off")])
def test_the_afk_switch_goes_to_the_coordinator_machine_as_its_quick_command(there, on, line):
    """`afd afk` writes ~/.afd-afk on the machine it runs on, and the hooks that route questions to Telegram read it on the
    Coordinator's machine — so with the Coordinator elsewhere the switch is typed there, never run here."""
    _with(there, SNAP_NIGHT)
    _get(there["base"] + "/api/fleet-state")   # the snapshot read: the coordinator there is live
    from test_coord_remote import _post
    code, r = _post(there["base"] + "/api/night", {"op": "afk", "on": on})
    assert code == 200 and r.get("ok") is True and r.get("lines") == [line], r
    sends = _sends(there)
    assert [(c[0], c[2]["project"], c[2]["text"]) for c in sends] == [("z8", "cfg-agent-fleet", line)], sends
    assert not (there["tmp"] / ".afd-afk").exists(), "nothing switched on this machine"


def test_the_top_line_lists_every_machines_jobs(there):
    job = {"kind": "job", "label": "Z8 run.sh gate", "pct": 40, "detail": None, "seq": None, "done": False}
    _with(there, dict(SNAP_NIGHT, night=dict(NIGHT, tasks=[job])))
    _, fs = _get(there["base"] + "/api/fleet-state")
    mine = [t for t in fs["tasks"] if t.get("label") == "Z8 run.sh gate"]
    assert mine == [dict(job, machine="z8")], fs["tasks"]


def test_every_machine_s_jobs_show_even_with_the_coordinator_here(here):
    job = {"kind": "job", "label": "a job there", "pct": None, "detail": None, "seq": None, "done": False}
    _with(here, dict(SNAP, night={"care": None, "dnd": {"on": False, "since": None}, "afk": {"on": False, "since": None}, "tasks": [job]}))
    _, fs = _get(here["base"] + "/api/fleet-state")
    assert [t for t in fs["tasks"] if t.get("label") == "a job there"] == [dict(job, machine="z8")]
