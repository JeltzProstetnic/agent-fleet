"""A session's AskUserQuestion HELD for AFOS by its PreToolUse hook (afd-ask.sh, CFG-1395): the card's source and where its
answer goes — as data, never a key pressed in the session's window.

the DEV 2026-12-09, Q-ASK-CHANNEL, verbatim choice: "Yes, hand them to AFOS" — "while AFOS is running, sessions hand their
questions to AFOS directly (your answer goes back as data, like Telegram answers), instead of AFOS pressing keys in the
session's window. Your AFOS question card stays the same. No pretend key presses: long questions, several questions, free
text and decline all work."

Files, shared with global/hooks/lib-afd-askslot.sh (the hook's side), under $AFD_MSG_DIR/.ask/ (default ~/.afd-msgs/.ask/):
  .afos          the heartbeat this server touches on every page poll and on GET /api/afos-alive (at most once a second),
                 and removes on POST /api/afos-alive {"gone": true} — the page's pagehide beacon (CFG-1392). The hook reads
                 "AFOS is running" off its presence and age (AFD_AFOS_WINDOW, 150 s: a hidden page polls nothing and beats
                 once a minute) when a question comes in; DURING a hold it reads its absence only as "no viewer" (CFG-1503):
                 a reload's beacon never releases a held question — the slot stays, the next page shows the card again — and
                 only AFD_AFOS_GRACE s (600) without any page end the hold, with "ask it again" to the session.
  <sid>.json     the held question: {"pid": <hook pid>, "sid", "project", "tool_use_id", "mode": "afos"|"afk", "tool_input":
                 {"questions": [...]}} — the EXACT tool input, every option, description, preview, header, multiSelect.
  <sid>.answer   written here (atomically): {"kind": "answers", "answers": [{"picks": [1-based], "text": ""} per question],
                 "via": "afos"} | {"kind": "decline", "via": "afos"} | {"kind": "chat", "line": "…", "via": "afos"}. The hook
                 takes it within a second and maps it as Claude Code's own picker would.
The card is `kind: "ask"` with `held: true`; its answer goes into the slot. CFG-1503 (the 2026-12-13 lockout, the owner:
"AFOS answers through the question's data, never by reading or typing into the console"): the slot is the ONLY answer path — a
question no live hook holds is shown read-only as `ask-console` (server.question) and never answered from here; the keystroke
driver is never run for a question. A session on another machine (CFG-1511): this server beats THAT machine's heartbeat through
the forced-command hop (afos-remote.sh `ask.beat` / `ask.gone` → tools/askslot_cli.py there, at most every machines.BEAT_EVERY s),
its hook holds the question in its own slot, the snapshot carries it as the card (`held`, `sid`), and the card's answer goes as
`ask.answer` into that slot — the same `AskSlots.answer` run over there. Nothing is typed there either.
"""
import json
import os
import time

BEAT_EVERY = 1.0     # s between two touches of the heartbeat
TAKE_WAIT = 5.0      # s the server waits for the hook to take the answer (it polls every second)
TAKE_POLL = 0.1
# CFG-1814 (the owner 2026-12-31: "if the waiting period is normal, it should not be shown as error"): a hook that is alive and
# still holds the slot but has not taken the answer within TAKE_WAIT is a WAIT — the answer stays in the slot for its next check.
WAITING = "sent — the session takes it at its next check"


def sid_of(path):
    """The session id a transcript path names (its file name)."""
    if not path:
        return ""
    base = os.path.basename(str(path))
    return base[:-6] if base.endswith(".jsonl") else base


def _pid_alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError, TypeError):
        return False


class AskSlots:
    SUFFIX = ""   # the slot files: <sid><SUFFIX>.json / .answer — a permission slot (aos/permslot.py, CFG-1542 S4) has its own

    def __init__(self, path, pid_alive=None, sleep=time.sleep, now=time.monotonic):
        self.path = path
        self.pid_alive = pid_alive or _pid_alive
        self.sleep, self.now = sleep, now
        self._beat_at = 0.0

    def slot_path(self, sid):
        return os.path.join(self.path, sid + self.SUFFIX + ".json")

    def answer_path(self, sid):
        return os.path.join(self.path, sid + self.SUFFIX + ".answer")

    # ---- the heartbeat ----
    def beat(self):
        """A page polled: touch .afos, at most every BEAT_EVERY s. Never raises — a shell that cannot write it merely
        keeps the keystroke path (the hook sees no AFOS)."""
        t = self.now()
        if t - self._beat_at < BEAT_EVERY:
            return False
        self._beat_at = t
        try:
            os.makedirs(self.path, exist_ok=True)
            f = os.path.join(self.path, ".afos")
            with open(f, "a"):
                pass
            os.utime(f, None)
            return True
        except OSError:
            return False

    def gone(self):
        """The page's pagehide beacon (CFG-1392): the heartbeat goes at once — "no viewer". A hook holding a question keeps
        holding it (CFG-1503: never a release to the built-in box, which Claude Code's paused UI would not draw) and ends the
        hold with "ask it again" only after its grace without any page. The next poll of any still-open page beats it back."""
        self._beat_at = 0.0
        try:
            os.remove(os.path.join(self.path, ".afos"))
            return True
        except OSError:
            return False

    # ---- the held question ----
    def held(self, sid):
        """The slot of `sid` while its hook is alive, else None. A dead hook's leftover (SIGKILL skips its trap) is removed."""
        if not sid:
            return None
        p = self.slot_path(sid)
        try:
            with open(p, encoding="utf-8") as fh:
                slot = json.load(fh)
        except (OSError, ValueError):
            return None
        if not isinstance(slot, dict) or not self.pid_alive(slot.get("pid")):
            for f in (p, self.answer_path(sid)):
                try:
                    os.remove(f)
                except OSError:
                    pass
            return None
        return slot

    @staticmethod
    def card(slot, project, question_of):
        """The question card from the slot — the same shape the transcript path builds (`question_of` is dialog._question),
        its id the tool_use id the transcript shows too, plus `held: true`."""
        qs = [question_of(q) for q in ((slot.get("tool_input") or {}).get("questions") or [])]
        if not qs or not all(qs):
            return None
        return {"kind": "ask", "id": slot.get("tool_use_id") or ("held-" + str(slot.get("sid", ""))), "questions": qs,
                "label": f"{project} asks", "held": True}

    # ---- the answer ----
    @staticmethod
    def check(slot, body):
        """The answer record for `body` (the card's POST: answers / decline / chat) against the slot's questions, or
        ValueError saying what is wrong. The same rules the hook applies, so nothing is written that it would drop."""
        qs = (slot.get("tool_input") or {}).get("questions") or []
        if isinstance(body.get("answers"), list):   # a body with answers is answered — never declined or chatted about (CFG-1365)
            answers = body["answers"]
            if len(answers) != len(qs):
                raise ValueError(f"every question needs an answer or a blank: {len(qs)} asked, {len(answers)} given")
            out, any_answer = [], False
            for i, (q, a) in enumerate(zip(qs, answers), 1):
                a = a if isinstance(a, dict) else {}
                picks = sorted({int(p) for p in (a.get("picks") or []) if str(p).isdigit()})
                text = str(a.get("text") or "").strip()
                n = len(q.get("options") or [])
                if any(p < 1 or p > n for p in picks):
                    raise ValueError(f"question {i}: a pick is not one of its {n} options")
                if not q.get("multiSelect"):
                    if text:
                        picks = []   # the console does the same: text on "Type something" replaces the pick
                    if len(picks) > 1:
                        raise ValueError(f"question {i} takes one pick")
                any_answer = any_answer or bool(picks or text)
                out.append({"picks": picks, "text": text})
            if not any_answer:
                raise ValueError("at least one question needs a pick or a text — Decline is the way to answer none")
            return {"kind": "answers", "answers": out}
        if body.get("decline"):
            return {"kind": "decline"}
        if "chat" in body:
            line = " ".join(str(body.get("chat") or "").split())
            if not line:
                raise ValueError("say what you want to chat about — the line goes to the session with the dismissed round")
            return {"kind": "chat", "line": line}
        raise ValueError("an answer needs answers, decline or chat")

    def answer(self, sid, slot, body):
        """Write the card's answer into the slot and wait for the hook to take it: (ok, why, error). `changed` when the
        slot went meanwhile (answered at the console, on Telegram, or released); `pending` when an earlier answer is still
        on its way; `invalid` with the reason when the body does not fit; `slot` when it could not be written; `waiting`
        (CFG-1814, not an error) when the live hook has not taken it within TAKE_WAIT — it stays for the hook's next check."""
        try:
            rec = self.check(slot, body)
        except ValueError as e:
            return False, "invalid", str(e)
        p = self.answer_path(sid)
        if os.path.exists(p):
            return False, "pending", "an answer to this question is already on its way to the session"
        if self.held(sid) is None:
            return False, "changed", "the question changed or was answered in its console — nothing sent"
        rec.update(via="afos", at=int(time.time()))
        tmp = os.path.join(self.path, f".{sid}{self.SUFFIX}.answer.tmp.{os.getpid()}")
        try:
            with open(tmp, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(rec) + "\n")
            os.replace(tmp, p)
        except OSError as e:
            return False, "slot", f"the answer could not be written for the session: {e}"
        end = self.now() + TAKE_WAIT
        while self.now() < end:
            if not os.path.exists(p):
                return True, "", ""
            if self.held(sid) is None:   # the hook went without taking it: the answer is nobody's
                try:
                    os.remove(p)
                except OSError:
                    pass
                return False, "changed", "the question changed or was answered in its console — nothing sent"
            self.sleep(TAKE_POLL)
        return False, "waiting", WAITING
