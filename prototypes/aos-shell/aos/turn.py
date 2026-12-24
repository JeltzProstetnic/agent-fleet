"""CFG-1752: a session whose record says "busy" while Claude Code only waits for a Workflow it has already handed the prompt back from.

Measured 2026-12-24 ~18:5x on Claude Code 2.1.348 (the user: "session appears idle but messages queue up"; 19:18: "chat mode
neither indicates it as expected"): while a Workflow runs the record says busy for hours, yet the turn is over, the screen shows
the empty `❯` prompt under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is taken exactly as when idle. AFOS held
every line for it as mail for the hook's next tool step — which comes when the workflow ends.

Such a session reads as "shell" (CFG-1736: the turn over, a background job running — a typed line taken, idle labels, no working
dots) when TWO signals agree, in this order:
  1. the transcript's turn is over but for the Workflow call — the fleet's setup/scripts/lib-rs-turn.py, the ONE rule, loaded here
     in process (the typing driver remote-session-nudge.sh runs the same file): the cheap first gate, read on every poll;
  2. the driver's read-only probe, `remote-session-nudge.sh <pid> --probe`, answers `workflow`: the screen shows that wait at an
     idle input box with no spinner hint — and the driver re-reads the transcript itself before it ever types the wake word.
A session mid-turn (the model answering, another tool running, a queued line about to go in) fails 1 and its screen is not even
read. No lib, no probe, no transcript, no answer in time: busy stays busy. Nothing here types or reaches a session: the probe is
a read of the pane and the files; the wake itself stays with server._wake through the driver's gate. The automatic cls
(aos/autocls.py) and the fleet's care-watch keep reading the record's raw status on purpose: to them the session is busy, so it
is never restarted or ended as idle while its workflow runs.
"""
import importlib.util
import os
import subprocess

PROBE_TIMEOUT = 8   # s: the driver's resolve, the dialog guard, one pane read and one transcript read — it never waits
_LIBS = {}


def load_lib(path):
    """The fleet's lib-rs-turn.py at `path` as a module (its `state(path) -> (over, why)`), or None when absent or not that lib.
    A loaded lib is kept per path; a missing one is looked for again next time (deployed later, AFOS still running)."""
    if path in _LIBS:
        return _LIBS[path]
    mod = None
    try:
        spec = importlib.util.spec_from_file_location("lib_rs_turn", path) if path and os.path.isfile(path) else None
        if spec is not None and spec.loader is not None:
            m = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(m)
            mod = m if callable(getattr(m, "state", None)) else None
    except Exception:  # noqa: BLE001 — a broken lib is no lib: busy stays busy
        mod = None
    if mod is not None:
        _LIBS[path] = mod
    return mod


def turn_over(lib, path):
    """Signal 1: the transcript's turn is over but for Workflow calls. False without the lib or a transcript, or when it cannot say."""
    if lib is None or not path:
        return False
    try:
        return bool(lib.state(path)[0])
    except Exception:  # noqa: BLE001
        return False


class TurnProbe:
    """Signal 2: the driver's read-only probe — `remote-session-nudge.sh <pid> --probe` prints the status the wake would act on."""

    def __init__(self, script, timeout=PROBE_TIMEOUT):
        self.script, self.timeout = script, timeout

    def status(self, pid):
        """idle | shell | workflow | busy | waiting | none — or None when the script is missing, fails or does not answer in time."""
        if not self.script or not os.path.isfile(self.script):
            return None
        try:
            r = subprocess.run(["bash", self.script, str(pid), "--probe"], capture_output=True, text=True, timeout=self.timeout)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode != 0 or not r.stdout.strip():
            return None
        return r.stdout.strip().splitlines()[-1].strip() or None


def effective(status, pid, path, lib, probe):
    """The status AFOS acts on for a session whose record says `status`: "busy" reads as "shell" only when both signals agree —
    the transcript (lib, in process) says the turn is over but for Workflow calls AND the driver's probe answers `workflow`;
    anything else, and every other status, is returned as it is."""
    if status != "busy":
        return status
    if not turn_over(lib, path):
        return "busy"
    return "shell" if probe is not None and probe.status(pid) == "workflow" else "busy"
