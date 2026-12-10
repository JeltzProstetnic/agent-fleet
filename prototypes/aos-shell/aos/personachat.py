"""A persona's own chats (UN-060: "chat with a persona"; UN-098: the local Coordinator's "own chat tab"; UN-117: "that should not
prevent an additional <companion> only chat", "personas should be able to hold a persona chat or several"): the conversations the
shell keeps for a persona — the user's lines, the answers, and the shell's own notes (a brain switch, a refusal). It is "the
chat so far" a new brain is handed (Q-1244-SHOW) and the persona's session history of UN-108 ("persona sessions go to the
persona session history"): her mini project, state/persona-chats/<key>.json for her first chat and <key>~<n>.json for the
others (n = 2 … MAX_CHATS), the newest MAX entries each. Nothing here is ever typed into a session."""
import os
import re
import threading
import time

from aos.seeds import load_json, save_json

ROLES = ("user", "assistant", "note")
MAX = 200
MAX_CHATS = 9   # chats per persona: her first and up to eight more
CHAT_ID = re.compile(r"^([a-z0-9][a-z0-9-]*)(?:~([1-9][0-9]?))?$")
TITLE_MAX = 60


def split(cid):
    """(persona key, chat number) of a chat id — "companion" is the Companion's first chat, "companion~2" her second — or (None, None)."""
    m = CHAT_ID.match(cid or "") if isinstance(cid, str) else None
    if not m:
        return None, None
    n = int(m.group(2)) if m.group(2) else 1
    return (m.group(1), n) if (n == 1) == (m.group(2) is None) and n <= MAX_CHATS else (None, None)


def chat_id(key, n):
    return key if n == 1 else f"{key}~{n}"


def talked(log):
    """The lines of a chat that are its conversation (the user's and the answers), not the shell's notes."""
    return [e for e in log if e.get("role") in ("user", "assistant")]


class Chats:
    def __init__(self, folder):
        self.folder, self._lock, self.pending = folder, threading.Lock(), {}

    def _path(self, cid):
        return os.path.join(self.folder, cid + ".json")

    def log(self, cid):
        d = load_json(self._path(cid), [])
        return [e for e in d if isinstance(e, dict) and e.get("role") in ROLES and isinstance(e.get("text"), str)] \
            if isinstance(d, list) else []

    def add(self, cid, *entries):
        with self._lock:
            log = self.log(cid) + [dict(e, ts=e.get("ts") or time.time()) for e in entries]
            save_json(self._path(cid), log[-MAX:])

    def numbers(self, key):
        """The numbers of a persona's chats that exist, her first always among them."""
        try:
            names = os.listdir(self.folder)
        except OSError:
            names = []
        found = {split(f[:-5])[1] for f in names if f.endswith(".json") and split(f[:-5])[0] == key}
        return sorted(found - {None} | {1})

    def summary(self, key):
        """Every chat of a persona for her ▾: id, number, how many lines of conversation, the newest one's time, the first
        line the user wrote (what the chat is about)."""
        out = []
        for n in self.numbers(key):
            cid, talk = chat_id(key, n), talked(self.log(chat_id(key, n)))
            first = next((e["text"] for e in talk if e["role"] == "user" and e["text"].strip()), "")
            out.append({"id": cid, "n": n, "lines": len(talk), "ts": talk[-1].get("ts") if talk else None,
                        "title": " ".join(first.split())[:TITLE_MAX]})
        return out

    def new(self, key):
        """A fresh chat for a persona: one she has that holds no conversation yet, else the next number; None past
        MAX_CHATS."""
        with self._lock:
            nums = self.numbers(key)
            empty = next((n for n in nums if n > 1 and not talked(self.log(chat_id(key, n)))), None)
            if empty:
                return chat_id(key, empty)
            n = max(nums) + 1
            if n > MAX_CHATS:
                return None
            save_json(self._path(chat_id(key, n)), [])
            return chat_id(key, n)

    def busy(self, key):
        """Whether an answer is on its way in any chat of this persona."""
        return any(v for cid, v in list(self.pending.items()) if split(cid)[0] == key)
