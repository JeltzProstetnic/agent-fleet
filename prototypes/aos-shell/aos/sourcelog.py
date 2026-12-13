"""Where every open and signal came from (CFG-1478). The user 2026-12-12, verbatim: "a <project> tab was opened for no apparent
reason (test leak? agent abusing live system?)"; "all i did was switching between desktops. maybe other desktops somehow leaked
state into this deskop". The Coordinator found the open in the Mixed desktop's events.jsonl and could not prove which page sent
it: no request log existed, and the Deck's page comes through an ssh tunnel that ends on loopback like the PC's own.

    state/sources.jsonl     one line per open, signal and desktop verb: {ts, path, page, desk_page, desk_server, peer, ua, …}
    state/sources.jsonl.1   the previous lines — rotated at CAP bytes, never a third file

page: the per-page id the page sends (X-AFOS-Page, a fresh one per page load); desk_page: the desktop that page believed it was
on (X-AFOS-Desk); desk_server: the server's desktop when the request came; peer and ua: the KIND of client only — loopback, lan,
other; windows, linux (the Deck's desktop browser), steam, headless (a test), python, node, curl … — never an address or a user
agent string. Of the request only the fields events.jsonl already holds (an item, an id, an op, a tab list): no words, no paths."""
import ipaddress
import json
import os
import re
import threading
import time

FILE = "sources.jsonl"
PAGE_HEADER, DESK_HEADER = "X-AFOS-Page", "X-AFOS-Desk"
CAP = 256 * 1024        # bytes per file: ~1000 lines; with the rotated one at most twice that
TOKEN = re.compile(r"^[A-Za-z0-9_-]{1,40}$")
FIELDS = ("item", "op", "id", "tabs", "active", "answer", "project", "place", "kind")
TEXT_MAX, LIST_MAX = 120, 30
# the requests recorded: always, or only with one of these ops (a docked window's geometry is no open)
ALWAYS = ("/api/signal", "/api/open", "/api/answer", "/api/launch", "/api/fs-open", "/api/open-url", "/api/web")
BY_OP = {"/api/dock": ("open",), "/api/office": ("open", "new"), "/api/opens": ("request", "take"), "/api/chatw": ("tabs",)}
UA_KINDS = (("HeadlessChrome", "headless"), ("Valve Steam", "steam"), ("Android", "phone"), ("iPhone", "phone"), ("iPad", "phone"),
            ("Windows", "windows"), ("Macintosh", "mac"), ("X11", "linux"), ("Linux", "linux"), ("python", "python"),
            ("curl/", "curl"))


def token(v):
    """A page id or a desktop id as sent: a short plain token, else None."""
    return v if isinstance(v, str) and TOKEN.match(v) else None


def ua_class(ua):
    if not isinstance(ua, str) or not ua.strip():
        return "none"
    if ua.strip() == "node" or ua.startswith("node-fetch") or ua.startswith("undici"):
        return "node"
    low = ua.lower()
    return next((kind for key, kind in UA_KINDS if key.lower() in low), "other")


def peer_class(addr):
    if not isinstance(addr, str):
        return "none"
    try:
        ip = ipaddress.ip_address(addr)
    except ValueError:
        return "other"
    ip = getattr(ip, "ipv4_mapped", None) or ip
    return "loopback" if ip.is_loopback else "lan" if ip.is_private else "other"


def recorded(path, body):
    if path in ALWAYS or path.startswith("/api/desktops/"):
        return True
    ops = BY_OP.get(path)
    return bool(ops) and isinstance(body, dict) and body.get("op") in ops


def _short(v):
    if isinstance(v, str):
        return v[:TEXT_MAX]
    if isinstance(v, list):
        return [x[:TEXT_MAX] for x in v[:LIST_MAX] if isinstance(x, str)]
    return v if isinstance(v, (int, float, bool)) else None


def entry(path, body, headers, peer, server_desk):
    """The line for one request: its source, then the named fields of its body that are set."""
    e = {"ts": time.time(), "path": path, "page": token(headers.get(PAGE_HEADER)), "desk_page": token(headers.get(DESK_HEADER)),
         "desk_server": server_desk, "peer": peer_class(peer), "ua": ua_class(headers.get("User-Agent"))}
    for k in FIELDS if isinstance(body, dict) else ():
        v = _short(body.get(k))
        if v is not None:
            e[k] = v
    return e


class Log:
    """state/sources.jsonl, bounded: past CAP bytes it becomes sources.jsonl.1 (the older one goes). Never raises — a log that
    cannot be written must not break the click it records."""

    def __init__(self, state_dir, cap=CAP):
        self.path, self.cap, self.lock = os.path.join(state_dir, FILE), cap, threading.Lock()

    def write(self, e):
        line = json.dumps(e, ensure_ascii=False) + "\n"
        with self.lock:
            try:
                if os.path.exists(self.path) and os.path.getsize(self.path) + len(line) > self.cap:
                    os.replace(self.path, self.path + ".1")
                with open(self.path, "a", encoding="utf-8") as fh:
                    fh.write(line)
            except OSError:
                pass
