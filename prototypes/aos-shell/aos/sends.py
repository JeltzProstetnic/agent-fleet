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
(`take_next`: the oldest queued one, only while none is typing), strictly in order. A real refusal of a line refuses the ones
queued behind it (`refuse_behind`): none overtakes it, and he sends them again in his order.
"""
import threading
import time

KEEP = 1800   # s a settled late verdict stays listed for the page


class Sends:
    def __init__(self, now=time.time):
        self._now, self._lock, self._seq, self._by = now, threading.Lock(), 0, {}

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

    def queue(self, project, line):
        """A line that waits for the one typing into `project` (CFG-1457): its id, listed for the page (state `queued`)."""
        with self._lock:
            self._seq += 1
            self._by[self._seq] = {"id": self._seq, "project": project, "line": line, "state": "queued", "why": None,
                                   "detail": None, "late": True, "at": self._now()}
            return self._seq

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

    def refuse_behind(self, project, why, detail):
        """Every line still queued for `project` refused with that why — a real refusal of the line before them: none
        overtakes it. Their ids, oldest first."""
        with self._lock:
            out = []
            for e in sorted(self._by.values(), key=lambda e: e["id"]):
                if e["project"] == project and e["state"] == "queued":
                    e.update(state="refused", why=why, detail=detail, at=self._now())
                    out.append(e["id"])
            return out

    def of(self, project):
        """For the view: the late sends of `project` — queued, typing, or settled within KEEP seconds — oldest first."""
        with self._lock:
            cut = self._now() - KEEP
            for k in [k for k, e in self._by.items() if e["state"] not in ("typing", "queued") and e["at"] < cut]:
                del self._by[k]
            return [{"id": e["id"], "state": e["state"], "why": e["why"], "detail": e["detail"]}
                    for e in self._by.values() if e["project"] == project and e["late"]]
