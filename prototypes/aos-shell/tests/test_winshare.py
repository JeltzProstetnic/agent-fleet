"""aos/winshare.py: Windows paths into WSL go out as \\\\wsl$\\ once \\\\wsl.localhost\\ is known to be unreachable.

Live 2026-12-19 21:4x: after WSL had been restarted from an elevated script, Windows processes of the user could not see
\\\\wsl.localhost\\Ubuntu\\... while \\\\wsl$\\Ubuntu\\... worked; every AFOS helper (dock owner, content measurer, office,
apps, recent) failed with "does not exist", so docked windows sat ~25 px off, fell behind AFOS, and sessions did not start.
"""
import subprocess

import pytest

from aos import winshare

LH = "\\\\wsl.localhost\\Ubuntu\\home\\u\\tools\\x.ps1"
DS = "\\\\wsl$\\Ubuntu\\home\\u\\tools\\x.ps1"


@pytest.fixture(autouse=True)
def fresh():
    winshare.reset()
    yield
    winshare.reset()


def test_paths_stay_as_wslpath_gives_them_until_the_share_is_known_broken():
    assert winshare.prefer(LH) == LH
    assert winshare.prefer("C:\\x.ps1") == "C:\\x.ps1"
    winshare.use_dollar("test")
    assert winshare.prefer(LH) == DS
    assert winshare.prefer("C:\\x.ps1") == "C:\\x.ps1"   # only the WSL share is rewritten
    assert winshare.state()["dollar"] is True and winshare.state()["why"] == "test"


def test_alt_and_the_missing_file_signature():
    assert winshare.alt(LH) == DS
    assert winshare.alt(DS) is None and winshare.alt("C:\\x") is None
    assert winshare.missing("The argument '" + LH + "' to the -File parameter does not exist. Provide the path")
    assert winshare.missing("Cannot find path '" + LH + "' because it does not exist.")
    assert not winshare.missing("boom") and not winshare.missing("") and not winshare.missing(None)


def test_winpath_converts_with_wslpath_and_applies_the_learned_share():
    calls = []

    def run(argv, **kw):
        calls.append(argv)

        class R:
            stdout = LH + "\n"
        return R()
    assert winshare.winpath("/home/u/tools/x.ps1", run=run) == LH
    winshare.use_dollar("test")
    assert winshare.winpath("/home/u/tools/x.ps1", run=run) == DS
    assert calls[0] == ["wslpath", "-w", "/home/u/tools/x.ps1"]


def test_the_probe_switches_to_wsl_dollar_only_when_localhost_fails_and_dollar_works():
    def ps(results):
        seen = []

        def runner(argv, cwd, timeout):
            seen.append(argv[-1])
            assert cwd == "/mnt/c"
            return 0, results.pop(0), ""
        return runner, seen
    r, seen = ps(["False\r\n", "True\r\n"])
    assert winshare.probe(LH, runner=r) is True and winshare.state()["dollar"] is True
    assert LH in seen[0] and DS in seen[1], seen
    winshare.reset()
    r, _ = ps(["True\r\n"])
    assert winshare.probe(LH, runner=r) is False and winshare.state()["dollar"] is False   # localhost fine: nothing changes
    winshare.reset()
    r, _ = ps(["False\r\n", "False\r\n"])
    assert winshare.probe(LH, runner=r) is False and winshare.state()["dollar"] is False   # both dead: not a share-name problem
    assert winshare.probe("C:\\x.ps1", runner=r) is False   # not a WSL share path: no probe at all

    def broken(argv, cwd, timeout):
        raise OSError("no powershell")
    winshare.reset()
    assert winshare.probe(LH, runner=broken) is False and winshare.state()["dollar"] is False


def test_apps_recent_and_office_hand_powershell_the_learned_share(monkeypatch):
    from aos import apps, office, recent
    seen = []

    class R:
        def __init__(self, out):
            self.stdout, self.stderr, self.returncode = out, b"" if isinstance(out, bytes) else "", 0

    def fake_run(argv, **kw):
        if argv[0] == "wslpath":
            p = "\\\\wsl.localhost\\Ubuntu" + argv[-1].replace("/", "\\")
            return R(p.encode() if not kw.get("text") else p)
        seen.append(argv[argv.index("-File") + 1])
        return R(b"[]" if not kw.get("text") else "[]")
    monkeypatch.setattr(subprocess, "run", fake_run)
    winshare.use_dollar("test")
    for f in (apps._powershell_list, recent._powershell_list):
        try:
            f()
        except Exception:   # the fake output may not parse as a list; only the path handed to PowerShell matters
            pass
    assert seen and all(p.startswith("\\\\wsl$\\Ubuntu\\") for p in seen), seen
    assert office._winpath("/home/u/tools/office.ps1") == "\\\\wsl$\\Ubuntu\\home\\u\\tools\\office.ps1"


def test_the_live_windows_helpers_start_the_share_probe_in_the_background(monkeypatch):
    import threading
    import server
    called = threading.Event()
    got = {}

    def fake_probe(path, runner):
        got["path"] = path
        called.set()
        return False
    monkeypatch.setattr(server.winshare, "probe", fake_probe)
    monkeypatch.setattr(server.dock, "_winpath", lambda p: "\\\\wsl.localhost\\Ubuntu" + p.replace("/", "\\"))
    h = server.window_helpers(True)
    assert h["owner"] is not None and called.wait(5), got
    assert got["path"].endswith("tools\\afos-content.ps1"), got
    assert server.window_helpers(False) == {"owner": None, "measurer": None, "driver": None}
