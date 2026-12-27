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
import time
import json
import os
import subprocess
from datetime import datetime, timezone

PROBE_TIMEOUT = 8   # s: the driver's resolve, the dialog guard, one pane read and one transcript read — it never waits
_LIBS = {}
TAIL = 262144   # bytes of a transcript's tail read by prompt_since (lib-rs-turn.py's RS_TURN_TAIL)
# Claude Code's own bookkeeping of a slash command typed at the console (lib-rs-turn.py LOCAL_COMMAND): no turn, no prompt
_LOCAL_COMMAND = ("<local-command-", "<command-name>", "<command-message>", "<command-args>")


def _epoch(ts):
    try:
        return datetime.fromisoformat(str(ts).replace("Z", "+00:00")).astimezone(timezone.utc).timestamp()
    except (ValueError, TypeError, AttributeError):
        return None


def prompt_since(path, since, tail=TAIL):
    """CFG-1765: did a PROMPT reach the session after `since` (epoch seconds)? True for a `user` row timestamped after it whose
    content is not a tool result — his line, the wake word, a harness notice (the UserPromptSubmit hook runs on those too,
    CFG-911) — and not a slash command's local-command bookkeeping. False without a transcript, when it cannot be read, or when
    no such row is in its tail. The question server._wake_due asks about a wake whose verdict never came in time: a prompt since
    it means the word (or his own line) went in and the hook had its step; none means the wake was lost."""
    if not path or since is None:
        return False
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as fh:
            fh.seek(max(0, size - tail))
            lines = fh.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return False
    if size > tail and lines:
        lines = lines[1:]
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if not isinstance(e, dict) or e.get("type") != "user":
            continue
        at = _epoch(e.get("timestamp"))
        if at is None or at <= float(since):
            continue
        content = (e.get("message") or {}).get("content") if isinstance(e.get("message"), dict) else None
        if isinstance(content, list):
            if any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                continue
            text = " ".join(str(b.get("text") or "") for b in content if isinstance(b, dict) and b.get("type") == "text")
        else:
            text = content if isinstance(content, str) else ""
        if e.get("isMeta") and text.lstrip().startswith(_LOCAL_COMMAND):
            continue
        return True
    return False


def _json(text):
    try:
        return json.loads(text)
    except ValueError:
        return None


def deny_label(deny):
    """CFG-1768: the words AFOS shows for an auto-mode refusal — Claude Code's own console row when the screen gave it (`line`),
    else composed from the tool and the reason in the console's shape; None for anything that is not an autodeny record."""
    if not isinstance(deny, dict) or deny.get("kind") != "autodeny":
        return None
    if deny.get("line"):
        return str(deny["line"])
    return f"{deny.get('tool') or 'a tool'} blocked by auto mode · /permissions · Auto mode: [{deny.get('reason') or 'no reason shown'}]"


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

    def read_all(self, pid):
        """{"status", "wait", "deny"}: the status word — idle | shell | workflow | agent-wait | busy | waiting | none, the LAST line;
        None when the script is missing, fails or does not answer in time — and the lines before it, each its own: for workflow and
        agent-wait the `wait <json>` (CFG-1756: lib-rs-screen.py's name, phase, runtime; CFG-1775: {"kind": "agents", "count", …}),
        for any status the `deny <json>` (CFG-1768: the auto-mode classifier's refusal on the screen, lib-rs-screen.py autodeny —
        kind "autodeny", else None)."""
        none = {"status": None, "wait": None, "deny": None}
        if not self.script or not os.path.isfile(self.script):
            return none
        try:
            r = subprocess.run(["bash", self.script, str(pid), "--probe"], capture_output=True, text=True, timeout=self.timeout)
        except (OSError, subprocess.TimeoutExpired):
            return none
        lines = [x.strip() for x in r.stdout.strip().splitlines()]
        if r.returncode != 0 or not lines or not lines[-1]:
            return none
        status, wait, deny = lines[-1], None, None
        kind = {"workflow": "workflow", "agent-wait": "agents"}.get(status)   # the wait line's kind for that status, else no wait
        for x in lines[:-1]:
            if kind and x.startswith("wait "):
                got = _json(x[5:])
                wait = got if isinstance(got, dict) and got.get("kind") == kind else None
            elif x.startswith("deny "):
                got = _json(x[5:])
                deny = got if isinstance(got, dict) and got.get("kind") == "autodeny" else None
        return {"status": status, "wait": wait, "deny": deny}

    def read(self, pid):
        """(status, wait) — read_all's first two, the shape every caller before CFG-1768 reads."""
        r = self.read_all(pid)
        return r["status"], r["wait"]

    def deny(self, pid):
        """CFG-1768: the auto-mode classifier's refusal on a BUSY session's screen, by the driver's LIGHT read (`<pid> --probe --deny`:
        the record and the pane once — no dialog guard, no transcript, no typing decision, so a turn in flight is never judged by
        it): the `deny <json>` record (kind "autodeny"), else None — none shown, an idle record, the script missing or late."""
        if not self.script or not os.path.isfile(self.script):
            return None
        try:
            r = subprocess.run(["bash", self.script, str(pid), "--probe", "--deny"], capture_output=True, text=True, timeout=self.timeout)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode != 0:
            return None
        for x in r.stdout.strip().splitlines():
            if x.strip().startswith("deny "):
                got = _json(x.strip()[5:])
                return got if isinstance(got, dict) and got.get("kind") == "autodeny" else None
        return None

    def status(self, pid):
        """idle | shell | workflow | agent-wait | busy | waiting | none — or None when the script is missing, fails or does not answer in time."""
        return self.read(pid)[0]


def agents_wait(lib, path):
    """CFG-1775, the first signal: (n, since, launched) when the transcript's last turn ended into Claude Code's foreground wait for
    its background agents — lib-rs-turn.py agents_state: the turn_duration row's pendingBackgroundAgentCount, its time, the oldest
    pending launch — else (0, None, None): no lib, an older lib without it, no transcript, or one it cannot read."""
    if lib is None or not path or not callable(getattr(lib, "agents_state", None)):
        return 0, None, None
    try:
        n, since, launched = lib.agents_state(path)
    except Exception:  # noqa: BLE001
        return 0, None, None
    return (n, since, launched) if isinstance(n, int) and n > 0 else (0, None, None)


def effective_wait(status, pid, path, lib, probe):
    """(status, wait) AFOS acts on for a session whose record says `status`.
    CFG-1775 / CFG-1796: a busy or shell record whose transcript says the last turn ENDED (its turn_duration row written) with only
    background agents pending reads as "shell" — Claude Code shows "Waiting for N background agents to finish" over an empty prompt
    and takes a typed line (fleet-care 2026-12-27: the user's line to a project sat queued for it) — with `wait` {"kind": "agents", "count",
    "since", "launched", "oldest": None, "label"}; the transcript alone decides, the driver is not asked. A turn in flight beside
    the agents is no agents wait (the lib resets the count on every later row) and stays busy. Otherwise, as before: "busy" reads
    as "shell" only when both signals agree — the transcript (lib, in process) says the turn is over but for Workflow calls AND the
    driver's probe answers `workflow`; a probe answering `agent-wait` against such a transcript (the two disagree) stays "busy"
    with the agents label. Anything else, and every other status, is returned as it is. `wait` (CFG-1756) is what the screen says about
    the workflow wait — {"kind": "workflow", "name", "phase", "phases", "runtime", "tokens", "count"}, at least the kind — for a
    "shell" that is a workflow wait; None otherwise."""
    if status not in ("busy", "shell"):
        return status, None
    n, since, launched = agents_wait(lib, path)
    if n:
        wait = {"kind": "agents", "count": n, "since": since, "launched": launched, "oldest": None}
        return "shell", dict(wait, label=wait_label(wait, time.time()))
    if status != "busy" or not turn_over(lib, path):
        return status, None
    word, wait = probe.read(pid) if probe is not None else (None, None)
    if word == "agent-wait":
        wait = dict(wait or {"kind": "agents"})
        return "busy", dict(wait, label=wait_label(wait, time.time()))
    if word != "workflow":
        return "busy", None
    wait = dict(wait or {"kind": "workflow"})
    return "shell", dict(wait, label=wait_label(wait))


def wait_shown(wait, confidential):
    """The wait as the page may show it: a confidential session's workflow name never leaves its console (as its worktree's,
    CFG-1531) — the kind, phase and runtime stay, the label is made again without the name. An agents wait carries no name: whole."""
    if not wait or not confidential or wait.get("kind") == "agents":
        return wait
    w = {k: v for k, v in wait.items() if k not in ("name", "label")}
    return dict(w, name=None, label=wait_label(w))


NAME_MAX = 48   # characters of a workflow's name in the label; a longer one is cut with …


def _hm(sec):
    return f"{sec // 3600}h{sec % 3600 // 60}m" if sec >= 3600 else f"{sec // 60}m"


def _agents_label(wait, now):
    """CFG-1775: "waiting for N background agents", then how long the turn has been held ("17m", from `since` and `now`) and the
    oldest agent's runtime as the screen showed it ("oldest 14m23s") — each only when known."""
    count = wait.get("count")
    count = count if isinstance(count, int) and not isinstance(count, bool) and count > 0 else None
    parts = [f"waiting for {count} background agent{'' if count == 1 else 's'}" if count else "waiting for background agents"]
    since = wait.get("since")
    if isinstance(since, (int, float)) and not isinstance(since, bool) and now is not None and now >= since:
        parts.append(_hm(int(now - since)))
    if wait.get("oldest"):
        parts.append(f"oldest {wait['oldest']}")
    return " · ".join(parts)


def wait_label(wait, now=None):
    """CFG-1756: the words AFOS shows for a workflow wait — "waiting on workflow <name> · <phase>/<n> · <runtime>", each part only
    when the screen showed it ("waiting on a workflow" when it showed none); CFG-1775: for an agents wait, _agents_label (`now`
    gives it the time held); None for no wait."""
    if isinstance(wait, dict) and wait.get("kind") == "agents":
        return _agents_label(wait, now)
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
