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
import json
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

    def read(self, pid):
        """(status, wait): the status word — idle | shell | workflow | busy | waiting | none, the LAST line; None when the script
        is missing, fails or does not answer in time — and, for workflow only, the `wait <json>` line before it as a dict
        (CFG-1756: lib-rs-screen.py's name, phase, runtime), else None."""
        if not self.script or not os.path.isfile(self.script):
            return None, None
        try:
            r = subprocess.run(["bash", self.script, str(pid), "--probe"], capture_output=True, text=True, timeout=self.timeout)
        except (OSError, subprocess.TimeoutExpired):
            return None, None
        lines = [x.strip() for x in r.stdout.strip().splitlines()]
        if r.returncode != 0 or not lines or not lines[-1]:
            return None, None
        status, wait = lines[-1], None
        for x in lines[:-1]:
            if status == "workflow" and x.startswith("wait "):
                try:
                    got = json.loads(x[5:])
                except ValueError:
                    got = None
                wait = got if isinstance(got, dict) and got.get("kind") == "workflow" else None
        return status, wait

    def status(self, pid):
        """idle | shell | workflow | busy | waiting | none — or None when the script is missing, fails or does not answer in time."""
        return self.read(pid)[0]


def effective_wait(status, pid, path, lib, probe):
    """(status, wait) AFOS acts on for a session whose record says `status`: "busy" reads as "shell" only when both signals agree —
    the transcript (lib, in process) says the turn is over but for Workflow calls AND the driver's probe answers `workflow`;
    anything else, and every other status, is returned as it is. `wait` (CFG-1756) is what the screen says about the workflow
    wait — {"kind": "workflow", "name", "phase", "phases", "runtime", "tokens", "count"}, at least the kind — for a "shell" that
    is a workflow wait; None otherwise."""
    if status != "busy":
        return status, None
    if not turn_over(lib, path):
        return "busy", None
    word, wait = probe.read(pid) if probe is not None else (None, None)
    if word != "workflow":
        return "busy", None
    wait = dict(wait or {"kind": "workflow"})
    return "shell", dict(wait, label=wait_label(wait))


def wait_shown(wait, confidential):
    """The wait as the page may show it: a confidential session's workflow name never leaves its console (as its worktree's,
    CFG-1531) — the kind, phase and runtime stay, the label is made again without the name."""
    if not wait or not confidential:
        return wait
    w = {k: v for k, v in wait.items() if k not in ("name", "label")}
    return dict(w, name=None, label=wait_label(w))


NAME_MAX = 48   # characters of a workflow's name in the label; a longer one is cut with …


def wait_label(wait):
    """CFG-1756: the words AFOS shows for a workflow wait — "waiting on workflow <name> · <phase>/<n> · <runtime>", each part only
    when the screen showed it ("waiting on a workflow" when it showed none); None for no workflow wait."""
    if not isinstance(wait, dict) or wait.get("kind") != "workflow":
        return None
    name, count = wait.get("name"), wait.get("count") if isinstance(wait.get("count"), int) else 1
    if name:
        name = str(name) if len(str(name)) <= NAME_MAX else str(name)[:NAME_MAX - 1] + "…"
        parts = [f"waiting on workflow {name}" + (f" (+{count - 1} more)" if count > 1 else "")]
    else:
        parts = [f"waiting on {count} workflows" if count > 1 else "waiting on a workflow"]
    if wait.get("phase") is not None and wait.get("phases") is not None:
        parts.append(f"{wait['phase']}/{wait['phases']}")
    if wait.get("runtime"):
        parts.append(str(wait["runtime"]))
    return " · ".join(parts)


def effective(status, pid, path, lib, probe):
    """The status word alone (effective_wait's first half): "busy" reads as "shell" for a workflow wait; nothing else changes."""
    return effective_wait(status, pid, path, lib, probe)[0]
