"""Which name Windows uses to reach this WSL distro's files: \\\\wsl.localhost\\ (wslpath -w's answer) or \\\\wsl$\\.

Live 2026-12-19 21:4x: after WSL had been restarted from an elevated script, the user's Windows processes could not see
\\\\wsl.localhost\\Ubuntu\\... while \\\\wsl$\\Ubuntu\\... worked. Every AFOS helper .ps1 failed with "does not exist" and
AFOS quietly fell back to estimates (docked windows ~25 px off, not owned, sessions not started). Once that is known — from a
helper's missing-file error or from the probe at server start — every Windows path into WSL goes out as \\\\wsl$\\.
"""
import subprocess
import threading

LOCALHOST = "\\\\wsl.localhost\\"
DOLLAR = "\\\\wsl$\\"
PROBE_TIMEOUT = 20

_lock = threading.Lock()
_state = {"dollar": False, "why": ""}


def reset():
    with _lock:
        _state.update(dollar=False, why="")


def state():
    with _lock:
        return dict(_state)


def use_dollar(why):
    with _lock:
        _state.update(dollar=True, why=str(why)[:200])


def alt(path):
    """The same path on \\\\wsl$\\, or None when it is not a \\\\wsl.localhost\\ path."""
    return DOLLAR + path[len(LOCALHOST):] if isinstance(path, str) and path.startswith(LOCALHOST) else None


def prefer(path):
    """The path to hand to Windows now: on \\\\wsl$\\ once \\\\wsl.localhost\\ is known to be unreachable."""
    with _lock:
        dollar = _state["dollar"]
    a = alt(path)
    return a if dollar and a else path


def missing(text):
    """Does a PowerShell error say the script or path is not there?"""
    t = (text or "").lower() if isinstance(text, str) or text is None else ""
    return "does not exist" in t or "cannot find path" in t


def winpath(path, run=None):
    """wslpath -w, with the learned share name applied (subprocess.run looked up per call, so a test can replace it)."""
    run = run or subprocess.run
    return prefer(run(["wslpath", "-w", path], capture_output=True, text=True, timeout=10).stdout.strip())


def _test_path(p, runner):
    rc, out, _ = runner(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", f"Test-Path -LiteralPath '{p}'"],
                        cwd="/mnt/c", timeout=PROBE_TIMEOUT)
    return rc == 0 and (out or "").strip().splitlines()[-1:] == ["True"]


def probe(path, runner):
    """At server start: if Windows cannot see `path` on \\\\wsl.localhost\\ but can on \\\\wsl$\\, use \\\\wsl$\\ from now on.
    True when it switched."""
    a = alt(path)
    if not a:
        return False
    try:
        if _test_path(path, runner) or not _test_path(a, runner):
            return False
    except (OSError, subprocess.SubprocessError):
        return False
    use_dollar("probe at start: " + LOCALHOST + " unreachable, " + DOLLAR + " reachable")
    return True
