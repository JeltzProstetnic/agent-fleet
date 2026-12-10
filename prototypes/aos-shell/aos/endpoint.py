"""The Z8's model server as the local Coordinator sees it (UN-098 "Always on, on the Z8"; CFG-1297, the DEV 2026-12-05: "i want
the strongest of our local models that can run besides <the voice assistant> and the afos voices to be loaded on the zu8 by
default and <the local coordinator> using it and <the local coordinator> should be always on. only if <a project> needs the
gpu, we remove either the llm or the voice stack or both for it, will usually happen manually by my instruction").

An OpenAI-compatible endpoint at the address the user gives (brains.Store, urls.z8 — the ▾'s Z8 URL field; infrastructure's is
http://10.0.0.207:8080/v1, one slot, Bearer key). Infrastructure serves the model and for another project's GPU job the user
frees the cards himself: nothing here starts, loads or stops anything. The key is read from its file (~/.config/z8-llm/api-key, one line,
0600; AOS_Z8_KEY_FILE / --z8-key-file) at request time and handed to the one request — never kept here, in state, in a log or
in an answer to the page. States:
  unset    no address yet                            "the Z8 is not set up …"
  off      no answer, or no model served            "the Z8's model is not loaded …" (NOT_LOADED: freed for a job, or starting)
  refused  401 / 403                                "the Z8 refused the key (…)" — the file is named, the key never
  ready    a model is served (the first listed is the one used)
status() is what his tile and his tab read on the 5-s poll: the first look at an address is now (no guess), after that the last
probe, refreshed off the request thread at most every TTL s, so a host that is down never stalls a poll — and when the model is
back the next probe sees it and he is back by himself. probe() is the answer path's fresh look before a line is sent.
"""
import os
import threading
import time
import urllib.error

from aos.model import ModelClient

TTL = 15          # s between two probes while a page polls
TIMEOUT = 3.0     # s a probe waits for the host
KEY_FILE = (".config", "z8-llm", "api-key")   # under the user's home
NOT_SET_UP = "the Z8 is not set up — give its address in his ▾ (Switch model › Z8)"
NOT_LOADED = "the Z8's model is not loaded — it was freed for another job or is starting"


def key_path(home):
    return os.path.join(home, *KEY_FILE)


def read_key(path):
    """The key file's first non-empty line, or None (no path, no file, unreadable, empty)."""
    if not path:
        return None
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.strip():
                    return line.strip()
    except (OSError, UnicodeDecodeError):
        return None
    return None


def list_models(url, key):
    """The model ids the endpoint serves; a dead host or a refusal raises, as the client does."""
    return ModelClient(url, "", timeout=TIMEOUT, key=key).list_models()


def refused_detail(path, key):
    had = f"the one in {path}" if key else f"no key in {path}"
    return f"the Z8 refused the key ({had})"


class Endpoint:
    def __init__(self, url_of, key_file, models=list_models, clock=time.time, spawn=None, ttl=TTL):
        self.url_of, self.key_file, self.models, self.clock, self.ttl = url_of, key_file, models, clock, ttl
        self.spawn = spawn or (lambda f: threading.Thread(target=f, daemon=True).start())
        self._lock = threading.Lock()
        self._url, self._at, self._last, self._probing = None, None, None, False

    @staticmethod
    def _result(state, detail="", model=None):
        return {"state": state, "detail": detail, "model": model}

    def _look(self, url):
        """One request to the address: the state it is in now. The key lives in this frame only."""
        key = read_key(self.key_file)
        try:
            found = self.models(url, key)
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                return self._result("refused", refused_detail(self.key_file, key))
            found = []
        except (urllib.error.URLError, OSError, ValueError):
            found = []
        if not found:
            return self._result("off", NOT_LOADED)
        return self._result("ready", "", found[0])

    def probe(self):
        """A fresh look now (the answer path): what the Z8 serves at this moment."""
        url = self.url_of()
        if not url:
            return self._result("unset", NOT_SET_UP)
        res = self._look(url)
        with self._lock:
            self._url, self._at, self._last = url, self.clock(), res
        return res

    def status(self):
        """The last probe for the current address; the first look at an address is now, a stale one is refreshed off the
        request thread and the last result answers meanwhile."""
        url = self.url_of()
        if not url:
            return self._result("unset", NOT_SET_UP)
        with self._lock:
            known = self._last if url == self._url else None
            at = self._at if known else None
            stale = known is None or self.clock() - at >= self.ttl
            start = stale and not self._probing
            if start:
                self._probing = True
        if not start:
            return known or self._result("off", NOT_LOADED)
        if known is None:   # a new address: looked at now, so the tile never guesses
            return self._refresh()
        self.spawn(self._refresh)
        with self._lock:   # an inline spawn (tests) has answered already; a thread has not, and the last result stands
            return self._last if self._url == url and self._at != at else known

    def _refresh(self):
        try:
            return self.probe()
        finally:
            with self._lock:
                self._probing = False
