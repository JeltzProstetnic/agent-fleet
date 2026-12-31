"""aos/officepc.py (CFG-1507 C4, the owner's Q-1507-PCFILES "write-through"): a document from his PC (C:\\…, the recent list, an
open-file.sh `win` path) edited in the embedded office on the Z8 — fetched once over the hop (`win.file read`, aos/winremote.PcLink),
kept as a 0600 copy under the state dir for CODE, and written straight back to the PC on every save (`win.file write` with the
read's stamp): a conflict on the PC is CODE's 409 (he decides), the PC off keeps the save on the Z8 as PENDING and writes it back
later (`flush`). The hop's runner is a fake; nothing here opens ssh or touches a PC."""
import base64
import json
import os
import stat

import pytest

from aos import machines, officepc, winremote, wopi
from test_winremote import CONFIG, Fake

pytestmark = pytest.mark.owner
WIN = "C:\\Users\\M\\Documents\\Angebot.docx"


class PcDisk:
    """The PC's file as the helper sees it: bytes and a stamp; answers win.file read / write like aos/winhelper._file."""

    def __init__(self, data=b"PK\x03\x04 pc bytes"):
        self.data, self.mtime, self.writes = data, 1000, []

    def stamp(self):
        return {"mtime": str(self.mtime), "size": len(self.data)}

    def change(self, data):
        self.data, self.mtime = data, self.mtime + 1

    def __call__(self, payload):
        if payload["cmd"] == "read":
            return {"ok": True, "data": base64.b64encode(self.data).decode(), "name": "Angebot.docx", **self.stamp()}
        self.writes.append(payload)
        known = payload.get("known")
        if known is not None and (str(known.get("mtime")) != str(self.mtime) or known.get("size") != len(self.data)):
            return {"ok": False, "conflict": True, "error": "changed", **self.stamp()}
        self.change(base64.b64decode(payload["data"]))
        return {"ok": True, **self.stamp()}


def _parts(tmp_path, disk=None):
    disk = disk or PcDisk()
    fake = Fake({"win.file": disk})
    now = [1000.0]
    link = winremote.PcLink(machines.Machines(CONFIG, runner=fake, now=lambda: now[0]), "wsl", now=lambda: now[0])
    pc = officepc.PcFiles(link, str(tmp_path / "state" / "office"), clock=lambda: now[0])
    host = wopi.Host(str(tmp_path / "state" / "office" / "versions"), clock=lambda: now[0], origin="http://127.0.0.1:8431")
    return pc, host, disk, fake, now


def q(tok):
    return {"access_token": tok}


def test_fetch_copies_the_pc_document_under_the_state_dir_private_and_names_it_as_on_the_pc(tmp_path):
    pc, host, disk, fake, _ = _parts(tmp_path)
    local, why = pc.fetch(WIN)
    assert why is None and os.path.isfile(local) and open(local, "rb").read() == b"PK\x03\x04 pc bytes"
    assert os.path.basename(local) == "Angebot.docx" and local.startswith(str(tmp_path / "state" / "office" / "pc") + os.sep)
    assert stat.S_IMODE(os.stat(local).st_mode) == 0o600 and stat.S_IMODE(os.stat(os.path.dirname(local)).st_mode) == 0o700
    assert fake.calls[-1][1:] == ("win.file", {"cmd": "read", "path": WIN})
    again, _ = pc.fetch(WIN)   # the same PC file again: the same copy, re-read (his latest bytes), not a second one
    assert again == local and len([c for c in fake.calls if c[1] == "win.file"]) == 2


def test_fetch_refuses_what_is_not_a_pc_office_document_and_says_pc_off(tmp_path):
    pc, host, disk, fake, _ = _parts(tmp_path)
    for bad in ("C:\\Users\\M\\tool.exe", "\\\\host\\share\\x.docx", "/home/x/a.docx", "", None, "C:\\Users\\M\\..\\x.docx"):
        local, why = pc.fetch(bad)
        assert local is None and why, bad
    assert not [c for c in fake.calls if c[1] == "win.file"], "none asked the PC"
    fake.down = True
    local, why = pc.fetch(WIN)
    assert local is None and "PC off" in why
    fake.down = False
    bad = Fake({"win.file": lambda p: {"ok": False, "error": "no such document"}})
    link = winremote.PcLink(machines.Machines(CONFIG, runner=bad), "wsl")
    local, why = officepc.PcFiles(link, str(tmp_path / "s2")).fetch(WIN)
    assert local is None and why == "no such document"
    huge = Fake({"win.file": lambda p: {"ok": True, "data": base64.b64encode(b"x" * 10).decode(), "mtime": "1", "size": 10, "name": "x.docx"}})
    pcf = officepc.PcFiles(winremote.PcLink(machines.Machines(CONFIG, runner=huge), "wsl"), str(tmp_path / "s3"))
    pcf.max_bytes = 5
    assert pcf.fetch(WIN)[0] is None


def test_a_save_in_the_editor_is_written_straight_back_to_the_pc_with_the_reads_stamp(tmp_path):
    pc, host, disk, fake, _ = _parts(tmp_path)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    info = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": info["LastModifiedTime"]}, b"PK\x03\x04 edited")
    assert st == 200
    assert disk.data == b"PK\x03\x04 edited", "the PC has the bytes"
    assert disk.writes[-1]["known"] == {"mtime": "1000", "size": 13} and disk.writes[-1]["path"] == WIN
    assert open(local, "rb").read() == b"PK\x03\x04 edited", "and so does the Z8 copy (CODE reads it back from here)"
    assert host.view()[0]["remote"] is True and host.view()[0]["pending"] is False
    # the next save (CODE sends the LastModifiedTime it got back) carries the NEW stamp the PC answered with
    st, _, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": body["LastModifiedTime"]}, b"PK\x03\x04 edited more")
    assert st == 200 and disk.writes[-1]["known"] == {"mtime": "1001", "size": 11} and disk.data == b"PK\x03\x04 edited more"
    # a save WITHOUT CODE's stamp on an ordinary record is its overwrite retry: no `known`
    st, _, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 forced")
    assert st == 200 and "known" not in disk.writes[-1] and disk.data == b"PK\x03\x04 forced"


def test_a_document_changed_on_the_pc_meanwhile_is_a_conflict_and_his_overwrite_wins(tmp_path):
    pc, host, disk, fake, _ = _parts(tmp_path)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    info = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]
    disk.change(b"PK\x03\x04 word wrote this")   # his desktop Word saved it meanwhile
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": info["LastModifiedTime"]}, b"PK\x03\x04 mine")
    assert st == 409 and body["COOLStatusCode"] == 1010
    assert disk.data == b"PK\x03\x04 word wrote this" and open(local, "rb").read() == b"PK\x03\x04 pc bytes", "nothing overwritten anywhere"
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 mine")   # CODE asked him; he chose overwrite
    assert st == 200 and disk.data == b"PK\x03\x04 mine" and "known" not in disk.writes[-1]
    assert open(local, "rb").read() == b"PK\x03\x04 mine"


def test_the_pc_off_keeps_the_save_on_the_z8_as_pending_and_flush_writes_it_back_later(tmp_path):
    pc, host, disk, fake, now = _parts(tmp_path)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    fake.down = True
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 saved while off")
    assert st == 200 and open(local, "rb").read() == b"PK\x03\x04 saved while off", "the Z8 keeps it: CODE sees a saved document"
    assert disk.data == b"PK\x03\x04 pc bytes" and host.view()[0]["pending"] is True
    j = json.load(open(os.path.join(pc.dir, "pending.json")))
    assert set(j) == {rec["id"]} and j[rec["id"]]["win"] == WIN and j[rec["id"]]["local"] == local, "the journal names the PC path (it is the Z8's own state, not the page's)"
    assert pc.pending() == [{"id": rec["id"], "name": "Angebot.docx", "since": 1000.0, "conflict": False}]
    r = pc.flush()   # the PC still off: nothing written, still pending
    assert r == {"written": [], "conflicts": [], "waiting": [rec["id"]]} and host.view()[0]["pending"] is True
    fake.down = False
    now[0] += winremote.OFF_RETRY_S + 1
    r = pc.flush()
    assert r["written"] == [rec["id"]] and disk.data == b"PK\x03\x04 saved while off" and disk.writes[-1]["known"] == {"mtime": "1000", "size": 13}
    assert host.view()[0]["pending"] is False and pc.pending() == [] and json.load(open(os.path.join(pc.dir, "pending.json"))) == {}


def test_flush_leaves_a_conflicted_write_back_pending_and_says_so(tmp_path):
    pc, host, disk, fake, now = _parts(tmp_path)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    fake.down = True
    assert host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 off")[0] == 200
    fake.down = False
    now[0] += winremote.OFF_RETRY_S + 1
    disk.change(b"PK\x03\x04 word meanwhile")
    r = pc.flush()
    assert r == {"written": [], "conflicts": [rec["id"]], "waiting": []} and disk.data == b"PK\x03\x04 word meanwhile"
    assert host.view()[0]["pending"] is True and pc.pending()[0]["conflict"] is True, "his call: the next save in the editor goes through CODE's conflict dialog"
    assert pc.flush()["conflicts"] == [rec["id"]] and disk.data == b"PK\x03\x04 word meanwhile", "a flush is never his overwrite"
    # the editor's next save: CODE's stamp matches the Z8 copy, but the PC's file moved on — a pending copy's save is never the
    # overwrite by itself, with or without CODE's stamp: 409, CODE asks him
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 mine")
    assert st == 409 and body["COOLStatusCode"] == 1010 and disk.data == b"PK\x03\x04 word meanwhile"
    st, _, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 mine")   # his overwrite: CODE's retry
    assert st == 200 and disk.data == b"PK\x03\x04 mine" and host.view()[0]["pending"] is False and pc.pending() == []


def test_a_pc_that_refuses_the_write_is_a_failed_save_not_a_silent_loss(tmp_path):
    refusing = PcDisk()
    pc, host, disk, fake, _ = _parts(tmp_path, refusing)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    fake.answers["win.file"] = lambda p: {"ok": False, "error": "write failed: Permission denied"} if p["cmd"] == "write" else refusing(p)
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 x")
    assert st == 500 and "Permission denied" in body["error"] and open(local, "rb").read() == b"PK\x03\x04 pc bytes"


def test_the_hop_gives_a_file_write_the_time_a_put_gets():
    assert machines.hop_timeout("win.file", {"cmd": "write", "data": "x" * 40_000_000}) >= 200
    assert machines.hop_timeout("win.file", {"cmd": "read"}) == 30, "a read: the helper's own time, like the other win.* verbs"


def test_the_journal_survives_a_restart_and_a_copy_that_is_gone_is_dropped(tmp_path):
    pc, host, disk, fake, now = _parts(tmp_path)
    local, _ = pc.fetch(WIN)
    rec, _ = host.open(local, sink=pc.sink(WIN, lambda: rec["id"], host))
    fake.down = True
    assert host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 off")[0] == 200
    fake.down = False
    now[0] += winremote.OFF_RETRY_S + 1
    link = winremote.PcLink(machines.Machines(CONFIG, runner=fake, now=lambda: now[0]), "wsl", now=lambda: now[0])
    again = officepc.PcFiles(link, pc.dir, clock=lambda: now[0])   # AFOS restarted: the journal is read back
    assert [p["id"] for p in again.pending()] == [rec["id"]]
    os.unlink(local)
    assert again.flush() == {"written": [], "conflicts": [], "waiting": []} and again.pending() == [], "a copy that is gone cannot be written back: dropped"
