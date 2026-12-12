"""The chat sends whose driver outlives their request (CFG-1379).

Live 2026-12-08 23:30:52 → 23:31:21: the user's 1.9 KB pytest paste went to the Coordinator through fleet-session.sh; the driver
typed it, pressed Enter and kept reading the transcript for its line while AFOS's 30-s wait ran out — AFOS logged
`refused, why: other`, the page offered "send again", and the paste went in a second time ("ok what i tried to send didnt
get sent"). A timeout is unknown, never refused. Every send is opened here before its driver runs; one that is answered
within the wait is settled and forgotten at once. One that is not is marked `late`: the request answers `why: "timeout"`
with its id, the view's `sends` lists it as `typing` until the driver's verdict arrives (fleet.FleetClient's `late`), then
as `delivered` or `refused` with the driver's why and detail — kept KEEP seconds so the page, polling every 4 s, picks it
up. While a send is still typing into a project, `busy` names it: a second line typed into the same input box would clear
the first (remote-session-submit-lib.sh's rs_clear_input) and the first's give-up would clear the second.

CFG-1457 part 1 (the user 2026-12-11: "oh and wait until thit shows in the console then send this one - thats not the level of
automation i would have expected in 2026"; "it is a common use case to type two lines in short succession, cant be so hard,
thats what i ordered the queue for"): a line sent while another is typing into the same project is no longer refused — it is
`queued` here (listed for the page like a late send) and the server sends it itself once the line before it has its verdict
(`take_next`: the oldest queued one, only while none is typing), strictly in order.

CFG-1457 hold (decided on the user's "i should not need to press send again for something easily automatable and predictable"):
a real refusal of a line (the session waits at a question, or is not running) HOLDS the lines queued behind it (`hold_behind`:
state `held`, that line their `blocker`) — none overtakes it, none is refused with it. A line sent while lines are held is held
behind them (`hold`). They go back into the queue, in order (`release`), once the refused line went in (his "send again") or he
dropped it; the server then sends them itself as any queued line.

CFG-1471 (the user 2026-12-12: "can message queue be stopped from sending text while a question is waiting so we dont kill question
dialogs all the time, and only send the text right after"): a line sent while the session waits at a question or dialog is held FOR
THE QUESTION (`hold_question`: state `held`, `hold: "question"`, the blocker QUESTION — no send to wait for), and so is every queued
line whose turn comes while a question is up (`hold_queued`); the server releases them (`release`) once the session no longer waits.
"""
import threading
import time

KEEP = 1800   # s a settled late verdict stays listed for the page
QUESTION = "question"   # the blocker of lines held for a waiting question (CFG-1471): not a send id


class Sends:
    def __init__(self, now=time.time):
        self._now, self._lock, self._seq, self._by, self._blocker = now, threading.Lock(), 0, {}, {}

    def open(self, project, line):
        """A send on its way into `project`: its id. State `typing` until settled."""
        with self._lock:
            self._seq += 1
            self._by[self._seq] = {"id": self._seq, "project": project, "line": line, "state": "typing", "why": None,
                                   "detail": None, "late": False, "at": self._now()}
            return self._seq

    def late(self, sid):
        """The request answered `timeout`: the page holds this id and will read the verdict from the view."""
        with self._lock:
            if sid in self._by:
                self._by[sid]["late"] = True

    def settle(self, sid, verdict):
        """The driver's answer (fleet.FleetClient.verdict's shape). A send that was never late is dropped — its request
        carried the answer; a late one keeps the verdict for the page. The entry, or None for an unknown id."""
        with self._lock:
            e = self._by.get(sid)
            if e is None:
                return None
            if not e["late"]:
                del self._by[sid]
                return e
            e.update(state="delivered" if verdict.get("ok") else "refused", why=None if verdict.get("ok") else verdict.get("why"),
                     detail=None if verdict.get("ok") else (verdict.get("detail") or None), at=self._now())
            return e

    def busy(self, project):
        """The id of the send still typing into `project`, else None."""
        with self._lock:
            return next((e["id"] for e in self._by.values() if e["project"] == project and e["state"] == "typing"), None)

    def queue(self, project, line, state="queued", hold=None):
        """A line that waits for the one typing into `project` (CFG-1457): its id, listed for the page (state `queued`)."""
        with self._lock:
            self._seq += 1
            self._by[self._seq] = {"id": self._seq, "project": project, "line": line, "state": state, "why": None,
                                   "detail": None, "late": True, "at": self._now(), "hold": hold}
            return self._seq

    def hold(self, project, line):
        """A line sent while lines of `project` are held: held behind them (its id)."""
        return self.queue(project, line, state="held")

    def hold_question(self, project, line):
        """A line sent while `project` waits at a question (CFG-1471): held for its answer (its id); while nothing else is waited
        for, the question is what the held lines wait for."""
        sid = self.queue(project, line, state="held", hold=QUESTION)
        with self._lock:
            self._blocker.setdefault(project, QUESTION)
        return sid

    def hold_queued(self, project):
        """A question came up while lines were queued for `project` (CFG-1471): they are held for its answer (their ids, oldest first)."""
        with self._lock:
            out = []
            for e in sorted(self._by.values(), key=lambda e: e["id"]):
                if e["project"] == project and e["state"] == "queued":
                    e.update(state="held", hold=QUESTION, at=self._now())
                    out.append(e["id"])
            if out:
                self._blocker.setdefault(project, QUESTION)
            return out

    def question_held(self, project):
        """Whether `project`'s held lines wait for a question's answer (CFG-1471), not for a refused line."""
        with self._lock:
            return self._blocker.get(project) == QUESTION

    def held(self, project):
        """Whether lines of `project` are held behind a refused one."""
        with self._lock:
            return any(e["project"] == project and e["state"] == "held" for e in self._by.values())

    def blocker(self, project):
        """The send id of the refused line the held lines of `project` wait for, else None."""
        with self._lock:
            return self._blocker.get(project)

    def hold_behind(self, project, sid):
        """A real refusal of send `sid`: every line queued for `project` is held behind it, and while any line is held, `sid` is
        the one they wait for. The ids newly held, oldest first."""
        with self._lock:
            out = []
            for e in sorted(self._by.values(), key=lambda e: e["id"]):
                if e["project"] == project and e["state"] == "queued":
                    e.update(state="held", at=self._now())
                    out.append(e["id"])
            if any(e["project"] == project and e["state"] == "held" for e in self._by.values()):
                self._blocker[project] = sid
            return out

    def release(self, project):
        """The refused line went in, or he dropped it: the held lines of `project` are queued again, in order (their ids)."""
        with self._lock:
            self._blocker.pop(project, None)
            out = []
            for e in sorted(self._by.values(), key=lambda e: e["id"]):
                if e["project"] == project and e["state"] == "held":
                    e.update(state="queued", hold=None, at=self._now())
                    out.append(e["id"])
            return out

    def waiting(self, project):
        """Whether a line of `project` waits in the queue — a new one goes behind it, never past it."""
        with self._lock:
            return any(e["project"] == project and e["state"] == "queued" for e in self._by.values())

    def take_next(self, project):
        """The oldest queued line of `project`, now typing — only while none is typing there; else None."""
        with self._lock:
            mine = [e for e in self._by.values() if e["project"] == project]
            if any(e["state"] == "typing" for e in mine):
                return None
            q = sorted((e for e in mine if e["state"] == "queued"), key=lambda e: e["id"])
            if not q:
                return None
            q[0].update(state="typing", at=self._now())
            return q[0]["id"]

    def of(self, project):
        """For the view: the late sends of `project` — queued, held, typing, or settled within KEEP seconds — oldest first."""
        with self._lock:
            cut = self._now() - KEEP
            for k in [k for k, e in self._by.items() if e["state"] not in ("typing", "queued", "held") and e["at"] < cut]:
                del self._by[k]
            return [{"id": e["id"], "state": e["state"], "why": e["why"], "detail": e["detail"], **({"hold": e["hold"]} if e.get("hold") else {})}
                    for e in self._by.values() if e["project"] == project and e["late"]]
