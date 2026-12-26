"""The one "probe ok / probe failed" distinction for AFOS's session lists (CFG-1766; the user 2026-12-25: "for a few minutes before
and a few seconds after the afos reload all sessions showed "no session" gave me a big scare").

A probe is one read of which sessions run: `fleet-session.sh list` here (server.py sessions()), another machine's snapshot over
the hop (aos/machines.py refresh), the list inside that snapshot (tools/session_snapshot.py). One that fails or is too slow says
NOTHING about the sessions: the last good answer stays on screen, every session in it marked with `mark()` — "status unknown —
probe slow (<why>)", and from STALE_LONG s on "status unknown for <how long> — probe slow (<why>)", so a kept state never lasts
silently. A session is gone only when a probe that ANSWERED does not list it (ok()). Every failure is one line in the server
log with its duration and reason — at most one per LOG_EVERY s, the next one counting those it skipped — and the first good
answer after them one more. Tests: tests/test_probe.py
"""
import time

STALE_LONG = 300   # s of failed probes after which the label says how long
LOG_EVERY = 60     # s: at most one failure line per probe in that time
WHY_MAX = 100      # chars of a reason


def why_of(rc, err, secs):
    """A short reason for a failed run: "no answer within N s" for a timeout, the runner's own words when it could not run,
    "exit N: <last stderr line>" otherwise."""
    lines = [l.strip() for l in (err or "").splitlines() if l.strip()]
    last = lines[-1] if lines else ""
    if rc is None:
        why = f"no answer within {round(secs)} s" if "within" in last or not last else last
    else:
        why = f"exit {rc}: {last}" if last else f"exit {rc}"
    return why[:WHY_MAX]


def _span(secs):
    m = int(secs // 60)
    return f"{m // 60} h {m % 60} min" if m >= 60 else f"{m} min"


def label(since, why, now):
    age = now - since
    if age >= STALE_LONG:
        return f"status unknown for {_span(age)} — probe slow ({why})"
    return f"status unknown — probe slow ({why})"


def marked(listed, mark):
    """{name: entry} with each entry's copy carrying `stale` (the mark) while a probe fails; as it is otherwise."""
    if not mark:
        return listed
    return {n: {**lv, "stale": mark} for n, lv in (listed or {}).items()}


class Probe:
    def __init__(self, name, log=None, now=time.time):
        self.name, self.now = name, now
        self.log = log or (lambda line: print(line, flush=True))
        self.last = None      # the last good answer (None before the first)
        self.since = None     # when the failing run began; None while the probe answers
        self.why, self.fails = None, 0
        self._logged, self._muted = None, 0

    @property
    def failing(self):
        return self.since is not None

    def ok(self, value, secs=None):
        """The probe answered: its answer is what runs — a session it does not list is gone."""
        if self.failing:
            took = f" ({secs:.1f} s)" if secs is not None else ""
            self.log(f"probe {self.name} answered again after {self.fails} failures over {round(self.now() - self.since)} s{took}")
        self.last, self.since, self.why, self.fails, self._logged, self._muted = value, None, None, 0, None, 0
        return value

    def failed(self, why, secs):
        """The probe failed or timed out: the last good answer (None when there never was one), logged at most once per LOG_EVERY s."""
        now = self.now()
        if self.since is None:
            self.since = now
        self.why, self.fails = str(why)[:WHY_MAX], self.fails + 1
        if self._logged is None or now - self._logged >= LOG_EVERY:
            n = len(self.last) if isinstance(self.last, (dict, list)) else 0
            more = f" ({self._muted} more failures since the last line)" if self._muted else ""
            self.log(f"probe {self.name} failed after {secs:.1f} s: {self.why} — the last {n} session(s) stay on screen, status unknown{more}")
            self._logged, self._muted = now, 0
        else:
            self._muted += 1
        return self.last

    def mark(self, now=None):
        """None while the probe answers; else {since, why, fails, label} — what each kept session carries as `stale`."""
        if not self.failing:
            return None
        return {"since": self.since, "why": self.why, "fails": self.fails, "label": label(self.since, self.why, self.now() if now is None else now)}
