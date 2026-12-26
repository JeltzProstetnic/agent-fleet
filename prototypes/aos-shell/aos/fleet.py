"""The shell's intelligence: the agent fleet's Coordinator session, reached through fleet-session.sh.

The same interface the voice assistant uses (CFG-1130). Today that session is Claude Code on Anthropic models; the
seam is this one client, so a different harness or provider replaces it here (UN-039). The user's chat line is passed
as --ordered: it is the user's own per-message order for the typing gate (CFG-1028), and the gate logs it.
"""
import os
import re
import subprocess
import threading


_LIST = re.compile(r"^([^:\s]+): (\w+), pid (\d+), context (\d+) %")
# CFG-1531 (the user 2026-12-14: "afos should indicate if a session is i a worktree somehow"): fleet-session.sh list notes a
# session that runs in a worktree — `, worktree <name>[ on <branch>]` (session-worktree-lib.sh sw_list_note) — and labels it by
# its project all the same
_WORKTREE = re.compile(r", worktree (\S+)(?: on (\S+))?\s*$")


def worktree_note(line):
    """{name, branch|None} of the worktree a list line notes, else None."""
    m = _WORKTREE.search((line or "").strip())
    return {"name": m.group(1), "branch": m.group(2)} if m else None


def worktree_shown(wt, confidential):
    """What the page gets of a session's worktree: a confidential session's says THAT it runs in one, never its names."""
    return {"name": None, "branch": None} if wt and confidential else wt


# How fleet-session.sh says why a line was not typed (it passes remote-session's last message and exit code through,
# fleet-session.sh pass_through). A dialog: remote-session-submit-lib.sh "refused: pid N shows a dialog (…)" /
# "showed a dialog (…) once its input line was cleared" (exit 3) and "a dialog came up after the text was typed"
# (exit 4). Not running: remote-session-lib.sh "no live claude session has project '…'" (exit 2). CFG-1218.
_AT_DIALOG = re.compile(r"\b(shows|showed) a dialog\b|\ba dialog came up\b")
_NOT_RUNNING = re.compile(r"\bno live (claude )?session\b")
# CFG-1379: the driver outlived this client's wait (live 2026-12-08 23:30:52 → 23:31:21: a 1.9 KB paste, in the session as a
# queued prompt, was reported "refused, why: other" and typed a second time). Not a refusal — the verdict comes late.
TIMEOUT_MSG = "no confirmation within {s} s — the driver is still at work; its console (or its late verdict) decides"
_TIMED_OUT = re.compile(r"^no confirmation within ")
# CFG-1547 (the owner 2026-12-16: "Logout prevention is top priority to me obviously"): `/logout` can revoke the stored
# refresh token, revokes MCP logins on Claude Code 2.1.347+, and inside a container that mounts .credentials.json signs
# out the host. Only the user, at the session's own console, logs it out — a chat line that is /logout, or a slash prefix
# of it the command menu would complete on Enter (/l … /logou), is refused HERE and never reaches the typing path; the
# same rule as remote-session-gate-lib.sh rs_logout_line and tty-inject.py (which refuse it too, should a line get past).
_LOGOUT_LINE = re.compile(r"^/(l|lo|log|logo|logou|logout)(\s|$)", re.IGNORECASE)
_LOGOUT_REFUSED = re.compile(r"/logout\b.*\bconsole\b")   # how remote-session words its own refusal of such a line
LOGOUT_MSG = ("'/logout' (or a slash prefix Claude Code's command menu completes to it) is never typed into a session — "
              "only the user, at its own console, logs it out (CFG-1547); nothing sent")


def logout_line(line):
    """CFG-1547: is this a /logout line, or a slash prefix Claude Code's command menu would complete to it? Refused everywhere —
    typed (deliver) or as mail (server.send_line, CFG-1705): no form of it reaches a session."""
    return bool(_LOGOUT_LINE.match(" ".join(str(line or "").split())))


def refusal(rc, err):
    """Why fleet-session.sh did not take a line: "dialog" (the session waits at a question or a prompt), "not-running",
    "logout" (a /logout line, refused by the typing path itself — CFG-1547), "timeout" (the driver has not answered yet —
    unknown, never refused: CFG-1379), or "other"."""
    if rc is None and _TIMED_OUT.match(err or ""):
        return "timeout"
    if rc != 0 and _AT_DIALOG.search(err or ""):
        return "dialog"
    if rc != 0 and _LOGOUT_REFUSED.search(err or ""):
        return "logout"
    if rc == 2 and _NOT_RUNNING.search(err or ""):
        return "not-running"
    return "other"


def parse_list(text):
    out = {}
    for line in (text or "").splitlines():
        m = _LIST.match(line.strip())
        if m:
            wt = worktree_note(line)
            out[m.group(1)] = {"status": m.group(2), "pid": int(m.group(3)), "context": int(m.group(4)), **({"worktree": wt} if wt else {})}
    return out


def is_busy(text, project):
    if text is None:
        return True
    return bool(re.match(rf"^{re.escape(project)}: (still )?busy\b", text.strip()))


class FleetClient:
    def __init__(self, script, project, timeout=30):
        self.script, self.project, self.timeout = script, project, timeout

    def _call(self, *args, late=None):
        """(exit code, stdout, stderr); exit None when the script is missing or did not answer in time. A script still
        running at the timeout is NEVER killed (CFG-1379: subprocess.run's kill took only the fleet-session shell and left
        the injector typing on, while AFOS called the line refused) — a thread reaps it and hands (rc, stdout, stderr) to
        `late` once it ends."""
        if not os.path.isfile(self.script):
            return None, "", f"{os.path.basename(self.script)} not found at {self.script}"
        try:
            # FLEET_SESSION_PEERS=off (CFG-1731): AFOS reaches the other machines through its own hop (machines.py), so the
            # script's own reach to them stays off — no ssh per list poll, no session shown twice
            proc = subprocess.Popen(["bash", self.script, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                    env={**os.environ, "FLEET_SESSION_PEERS": "off"})
        except OSError as e:
            return None, "", f"{os.path.basename(self.script)} could not run ({e})"
        try:
            out, err = proc.communicate(timeout=self.timeout)
        except subprocess.TimeoutExpired:
            threading.Thread(target=self._reap, args=(proc, late), daemon=True).start()
            return None, "", TIMEOUT_MSG.format(s=self.timeout)
        return proc.returncode, out, err

    @staticmethod
    def _reap(proc, late):
        out, err = proc.communicate()   # safe after a TimeoutExpired: it goes on reading where it stopped
        if late:
            late(proc.returncode, out, err)

    @staticmethod
    def verdict(rc, err):
        """deliver()'s answer for an exit code and stderr: ok, why ("dialog" | "not-running" | "timeout" | "other"), rc, detail."""
        if rc == 0:
            return {"ok": True, "why": None, "rc": 0, "detail": ""}
        last = next((l for l in reversed((err or "").splitlines()) if l.strip()), f"fleet-session.sh exited {rc}")
        detail = re.sub(r"^(fleet-session|remote-session): ", "", last.strip())
        return {"ok": False, "why": refusal(rc, err), "rc": rc, "detail": detail}

    def _run(self, *args):
        rc, out, _ = self._call(*args)
        return out if rc == 0 else None

    def at(self, project):
        return FleetClient(self.script, project, self.timeout)

    def sessions(self):
        return parse_list(self._run("list") or "")

    def live(self):
        return self.project in self.sessions()

    def start_verdict(self, words):
        """CFG-1623: a start's answer in deliver()'s shape. A start waits for the new session's prompt and submits startup, so it
        can outlive the wait: still at work at the timeout is ok with why "starting" (never killed, CFG-1379), not a failure;
        a refusal carries the script's last stderr line as its detail."""
        rc, _, err = self._call("start", self.project, "--ordered", words)
        if rc is None and _TIMED_OUT.match(err or ""):
            return {"ok": True, "why": "starting", "rc": None, "detail": ""}
        return self.verdict(rc, err)

    def start(self, words):
        return self.start_verdict(words)["ok"]

    def deliver(self, text, ordered=None, late=None):
        """Send one line and say what became of it: ok, and when not, why ("dialog" | "not-running" | "timeout" | "other"),
        the exit code and the script's last message line (CFG-1218: a session at a question is not "not running"). The
        order is the user's line itself, or the user's click when the shell types on his behalf (a brain switch's
        handover, Q-1244-SHOW), as start() passes it. "timeout" (CFG-1379) is unknown, not refused: the driver is still at
        work — it types, enters, reads the transcript, retries — and `late(verdict)` gets the same answer shape once it ends."""
        line = " ".join(text.split())
        # CFG-1504 (2026-12-13: "!!!!" from the AFOS chat ran as a shell command — a leading "!" is Claude Code's bash mode). The
        # owner, Q-1503-B6: "just strip the leading exclamation mark so the session can see what the user really intended".
        line = re.sub(r"^[!\s]+", "", line)
        if not line:
            return {"ok": False, "why": "empty", "rc": 0, "detail": ""}
        if _LOGOUT_LINE.match(line):   # CFG-1547: refused at the sender, never typed
            return {"ok": False, "why": "logout", "rc": 0, "detail": LOGOUT_MSG}
        done = (lambda rc, out, err: late(self.verdict(rc, err))) if late else None
        rc, _, err = self._call("send", self.project, line, "--ordered", ordered or line, late=done)
        return self.verdict(rc, err)

    def send(self, text):
        return self.deliver(text)["ok"]

    NUDGE_TIMEOUT = 8   # s: resolve, the gate, three reads and two writes — the script itself never waits (CFG-1705 S4)

    def nudge(self, ordered, late=None, line=None):
        """CFG-1705 S4: wake the IDLE session with one fixed word through `fleet-session.sh nudge` (remote-session-nudge.sh: two
        writes, no clear, no transcript confirm — the line itself waits in the session's outbox for its hook), his line as the
        gate's order. deliver()'s answer shape: a refusal's `detail` is the driver's reason (busy, a dialog, a held question, a box
        with text, no pane), given at once; a script past NUDGE_TIMEOUT answers `timeout` and is never killed (CFG-1379) — that is
        UNKNOWN, not refused: the word may be on its way in, and `late(verdict)` (CFG-1765) gets the driver's answer once it ends.
        CFG-1768 (the user: "afos commands must be on same level as direct console commands"): with `line` the driver types his
        WHOLE line as the free session's prompt (`--line`, one line) instead of the word — the same checks, the same two writes."""
        words = " ".join(str(ordered or "").split()) or "afos"
        text = " ".join(str(line or "").split())
        done = (lambda rc, out, err: late(self.verdict(rc, err))) if late else None
        timeout, self.timeout = self.timeout, self.NUDGE_TIMEOUT
        try:
            rc, _, err = self._call("nudge", self.project, "--ordered", words, *(["--line", text] if text else []), late=done)
        finally:
            self.timeout = timeout
        return self.verdict(rc, err)

    def read(self):
        out = self._run("read", self.project)
        return out.strip() if out is not None else None
