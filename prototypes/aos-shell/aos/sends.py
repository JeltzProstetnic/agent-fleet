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

    def of(self, project):
        """For the view: the late sends of `project` — typing, or settled within KEEP seconds — oldest first."""
        with self._lock:
            cut = self._now() - KEEP
            for k in [k for k, e in self._by.items() if e["state"] != "typing" and e["at"] < cut]:
                del self._by[k]
            return [{"id": e["id"], "state": e["state"], "why": e["why"], "detail": e["detail"]}
                    for e in self._by.values() if e["project"] == project and e["late"]]
