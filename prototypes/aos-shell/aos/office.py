"""LibreOffice docked like the browser (CFG-1348). The DEV, 2026-12-07: "also make my libreoffice integrate the same way as chrome
does now, whenever i open a office document from the documents widget".

An office document opened from the Documents widget opens in his Windows LibreOffice — his normal profile, his file (he edits
there) — and its window is docked like the browser (aos/dock.py): a button in the chat's tab row, the window placed exactly
over the chat area between the tab row and the input, owned by AFOS (above it, never above other apps), its minimize/restore
animation off, hidden on a tab switch, following moves; closing the window — or the document, which leaves LibreOffice's Start
Center in it — removes its button (a window he still has is let go: unowned, where it is); several documents, several buttons.

LibreOffice is no Chrome window, so Windows does the window work: a persistent helper (tools/office-dock.ps1, one JSON line in,
one out, compiled once) finds a window by its title ("<file> - LibreOffice Writer"), owns it, measures the AFOS page's own window
and the LibreOffice window's frame, places it with SetWindowPos (no activation, asynchronous: a busy LibreOffice cannot stall
AFOS), hides it, asks it to close (WM_CLOSE: LibreOffice asks about unsaved changes itself). Where: the AFOS page's own window
(physical px) + the slot × devicePixelRatio (CSS px → physical px, exactly: the page zoom × the monitor's scale), the window's
invisible frame added around. Every placement is one "office-geom" line of numbers in the hands log. Only the live Windows
shell has a driver; a test copy never starts LibreOffice.

CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our duplicated taskbar should also launch the windows in
the primary chat widget"; "plus must have a menu item 'office document' with calc and writer etc as submenu entries"): a NEW blank
document of a kind — Writer, Calc, Impress, Draw, or the Start Center — started with soffice.exe's own switch (`new`), its window found
by the module in its title ("Untitled 1 - LibreOffice Writer" in any UI language's words before the dash) among the windows that were
not there before the start, so his own older windows are never adopted. Every document has a `place` — the chat, or the chat widget
whose "+" opened it (aos/chatwidgets.py) — and a `module`; a window saved under a name keeps its button and takes the name."""
import json
import math
import subprocess
import threading
import time

from . import winshare
from .version import TITLE

OFFICE_EXT = (".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp", ".odg", ".doc", ".xls", ".ppt", ".rtf", ".csv")   # .odg: Draw (CFG-1469's "+" › Office document has it)
# CFG-1507 C3 (the owner's Q-1507-RETIRE "Yes to both"): AFOS never opens his desktop LibreOffice for a document any more — documents
# open in the embedded office (aos/officedocs.py, /api/office-doc). This module stays for the windows it still has; its open and
# new answer this (server.DESKTOP_DOCK routes away from them)
RETIRED = "desktop LibreOffice is retired here: documents open in the embedded office (/api/office-doc)"
SOFFICE = "/mnt/c/Program Files/LibreOffice/program/soffice.exe"
OWNER = TITLE
FIND_TRIES, FIND_EVERY, REFRESH_S = 120, 0.25, 2.0   # LibreOffice gets 30 s to show a window; its windows are checked every 2 s
RECT = ("left", "top", "width", "height")
CHAT = "chat"   # the main chat as a document's place (aos/dock.py CHAT)
# the LibreOffice apps (CFG-1469): the module → what its window title ends with, and soffice.exe's switch for a new blank document
MODULES = {"writer": "LibreOffice Writer", "calc": "LibreOffice Calc", "impress": "LibreOffice Impress", "draw": "LibreOffice Draw",
           "start": "LibreOffice"}
SWITCH = {"writer": "--writer", "calc": "--calc", "impress": "--impress", "draw": "--draw", "start": None}


def is_office(name):
    return isinstance(name, str) and name.lower().endswith(OFFICE_EXT)


def module_of(title):
    """The LibreOffice app a window title names: "<doc> - LibreOffice Writer" → "writer"; the bare "LibreOffice" (the Start Center) →
    "start"; anything else None."""
    if not isinstance(title, str):
        return None
    for m, suffix in MODULES.items():
        if m != "start" and title.endswith(" - " + suffix):
            return m
    return "start" if title == MODULES["start"] else None


def _doc_name(title, module):
    """The document's name from its window title — what stands before " - LibreOffice …"; the Start Center is "LibreOffice"."""
    suffix = " - " + MODULES.get(module or "", "")
    return title[:-len(suffix)] if module and module != "start" and title.endswith(suffix) else title


def _num(v, lo, hi):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and lo <= v <= hi


def _rect(r, lo=-1e6):
    return {k: r[k] for k in RECT} if isinstance(r, dict) and all(_num(r.get(k), lo, 1e6) for k in RECT) else None


def frame_insets(window, frame):
    """A window's invisible frame [l, t, r, b] (physical px): its rect against DWM's visible frame of it; none unknown."""
    w, f = _rect(window), _rect(frame)
    if not w or not f:
        return [0, 0, 0, 0]
    ins = [f["left"] - w["left"], f["top"] - w["top"], w["left"] + w["width"] - f["left"] - f["width"],
           w["top"] + w["height"] - f["top"] - f["height"]]
    return ins if all(0 <= v <= 60 for v in ins) else [0, 0, 0, 0]


def target(page, slot, dpr, insets):
    """Where the LibreOffice window goes (physical px): the AFOS page's own window + the slot × devicePixelRatio, its frame around."""
    i = insets
    return {"left": round(page["left"] + slot["left"] * dpr - i[0]), "top": round(page["top"] + slot["top"] * dpr - i[1]),
            "width": round(slot["width"] * dpr + i[0] + i[2]), "height": round(slot["height"] * dpr + i[1] + i[3])}


def _name(path):
    return path.replace("/", "\\").rsplit("\\", 1)[-1]


def _launch(path):
    """His LibreOffice opens his file (from a /mnt/c cwd; his normal profile: no -env:UserInstallation)."""
    try:
        subprocess.Popen([SOFFICE, path], cwd="/mnt/c", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


def _launch_new(module):
    """A new blank document of that kind in his LibreOffice (CFG-1469): soffice.exe --writer | --calc | --impress | --draw; the Start
    Center with no switch. A running LibreOffice takes the request and opens the window itself."""
    sw = SWITCH.get(module)
    try:
        subprocess.Popen([SOFFICE] + ([sw] if sw else []), cwd="/mnt/c", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


def _popen(argv, cwd):
    return subprocess.Popen(argv, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            text=True, encoding="utf-8", bufsize=1)


def _winpath(path):
    return winshare.winpath(path)   # \\wsl$ once \\wsl.localhost is known unreachable (2026-12-19)


class Driver:
    """tools/office-dock.ps1 as ONE persistent powershell.exe (from a /mnt/c cwd): a JSON line per command, a JSON line back.
    The docked browser's hide and show ride the same process (aos/dock.py, CFG-1389: server.window_helpers)."""

    def __init__(self, script, popen=_popen, winpath=_winpath):
        self.script, self.popen, self.winpath = script, popen, winpath
        self.proc, self.lock = None, threading.Lock()

    def call(self, cmd):
        with self.lock:
            try:
                if self.proc is None or self.proc.poll() is not None:
                    self.proc = self.popen(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                                            self.winpath(self.script)], "/mnt/c")
                self.proc.stdin.write(json.dumps(cmd) + "\n")
                self.proc.stdin.flush()
                line = self.proc.stdout.readline()
            except (OSError, ValueError, subprocess.SubprocessError) as e:
                self.proc = None
                return {"ok": False, "error": f"the office helper failed: {type(e).__name__}"}
        try:
            r = json.loads(line) if line else None
        except ValueError:
            r = None
        return r if isinstance(r, dict) else {"ok": False, "error": "the office helper said nothing"}


class Office:
    def __init__(self, driver, launcher=_launch, owner_title=OWNER, spawn=None, sleep=time.sleep, launcher_new=_launch_new):
        self.driver, self.launcher, self.launcher_new, self.owner_title, self.sleep = driver, launcher, launcher_new, owner_title, sleep
        self.spawn = spawn or (lambda f: threading.Thread(target=f, daemon=True).start())
        self.docs, self.next, self.lock, self.checked, self.log = {}, 1, threading.Lock(), 0.0, None

    def view(self):
        self.refresh()
        with self.lock:
            return [{"key": k, "name": d["name"], "ready": d["hwnd"] is not None, "module": d["module"], "place": d["place"]}
                    for k, d in self.docs.items()]

    def _add(self, name, path, module, place, before=()):
        with self.lock:
            key = f"lo-{self.next}"
            self.next += 1
            self.docs[key] = {"name": name, "path": path, "hwnd": None, "module": module, "place": place if isinstance(place, str) and place else CHAT,
                              "before": set(before)}
        self.spawn(lambda: self._find(key))
        return key

    def docked(self, path):
        """The key of the docked document of that path, or None (CFG-1715: a docked one stays where its button is)."""
        with self.lock:
            return next((k for k, d in self.docs.items() if d["path"] == path), None)

    def open(self, path, place=CHAT):
        """His document in his LibreOffice; its window is looked for (by its title) and adopted in the background. place (CFG-1469):
        where its button and slot are — the chat, or a chat widget."""
        if not self.driver or not is_office(path):
            return {"ok": False, "error": "not an office document"}
        with self.lock:
            same = next((k for k, d in self.docs.items() if d["path"] == path), None)
        if same:   # already docked: its button (LibreOffice would only bring the window forward)
            return {"ok": True, "key": same}
        if not self.launcher(path):
            return {"ok": False, "error": "LibreOffice could not be started"}
        return {"ok": True, "key": self._add(_name(path), path, None, place)}

    def new(self, module, place=CHAT):
        """A new blank document of that kind (CFG-1469: the taskbar's Writer, Calc, …; "+" › Office document), docked in `place`. Its
        window is the one of that module that was not there before the start; its name is the title's ("Untitled 1")."""
        if not self.driver or module not in MODULES:
            return {"ok": False, "error": "LibreOffice is docked by the Windows shell only" if not self.driver else "no such LibreOffice app"}
        before = [x.get("hwnd") for x in self._windows_of(module)]
        if not self.launcher_new(module):
            return {"ok": False, "error": "LibreOffice could not be started"}
        key = self._add(MODULES[module] if module == "start" else "Untitled", None, module, place, before)
        with self.lock:
            name = self.docs[key]["name"] if key in self.docs else None
        return {"ok": True, "key": key, "name": name}

    def _windows_of(self, module):
        r = self.driver.call({"cmd": "find", "prefix": "", "suffix": MODULES[module]})
        return [x for x in r.get("windows") or [] if isinstance(x, dict) and x.get("hwnd")]

    def view_of(self, key):
        """One docked document as view() lists it, or None."""
        return next((d for d in self.view() if d["key"] == key), None)

    def place_of(self, key):
        """Where a docked document's button and window are — the chat or a chat widget — from AFOS's own record (no helper call:
        the answer to open-file.sh, CFG-1474); None for no such document."""
        with self.lock:
            d = self.docs.get(key) if isinstance(key, str) else None
            return d["place"] if d else None

    def set_place(self, key, place):
        """A docked document's button and window move to `place` (CFG-1474: the chat widget chosen for a session's document closed
        before the page took it — the page shows it in the chat, and its button follows). True when moved."""
        if not isinstance(place, str) or not place:
            return False
        with self.lock:
            d = self.docs.get(key) if isinstance(key, str) else None
            if d:
                d["place"] = place
            return bool(d)

    def find_module(self, module):
        """The key of a docked document of that app (CFG-1469: a second taskbar click brings it forward); the Start Center counts any
        LibreOffice window. None without one."""
        with self.lock:
            return next((k for k, d in self.docs.items() if d["hwnd"] and (module == "start" or d["module"] == module)), None)

    def _find(self, key):
        with self.lock:
            d = dict(self.docs[key])
        for _ in range(FIND_TRIES):
            wins = self._windows_of(d["module"]) if d["path"] is None else \
                [x for x in (self.driver.call({"cmd": "find", "prefix": d["name"]}).get("windows") or []) if isinstance(x, dict)]
            with self.lock:
                taken = {x["hwnd"] for x in self.docs.values()} | d["before"]
            w = next((x for x in wins if x.get("hwnd") not in taken), None)
            if w:
                self.driver.call({"cmd": "adopt", "hwnd": w["hwnd"], "owner": self.owner_title})
                module = module_of(w.get("title")) or d["module"]
                with self.lock:
                    if key in self.docs:
                        self.docs[key].update(hwnd=w["hwnd"], module=module, before=set(), front=True,   # CFG-1729: in front once shown
                                              name=self.docs[key]["name"] if d["path"] else _doc_name(w.get("title") or "", module))
                return
            self.sleep(FIND_EVERY)
        with self.lock:   # no window came: no button stays
            self.docs.pop(key, None)

    def refresh(self, force=False):
        """A window he closed takes its button; one that shows something else now (the Start Center) is let go; one that shows a
        document under another name (saved as …, CFG-1469) keeps its button and takes the name."""
        if not self.driver or (not force and time.time() - self.checked < REFRESH_S):
            return
        self.checked = time.time()
        with self.lock:
            live = {k: d for k, d in self.docs.items() if d["hwnd"]}
        if not live:
            return
        titles = (self.driver.call({"cmd": "alive", "hwnds": [d["hwnd"] for d in live.values()]}).get("windows") or {})
        for k, d in live.items():
            t = titles.get(d["hwnd"], "?")
            if t is None or (isinstance(t, str) and t != "?" and not t.startswith(d["name"])):
                m = module_of(t) if isinstance(t, str) else None
                if m and m != "start":   # the same window, a document under another name
                    with self.lock:
                        if k in self.docs:
                            self.docs[k].update(name=_doc_name(t, m), module=m)
                    continue
                if t is not None:
                    self.driver.call({"cmd": "release", "hwnd": d["hwnd"]})
                with self.lock:
                    self.docs.pop(k, None)

    def op(self, body):
        """POST /api/office {op: show|hide|close, key, …} → (status, answer); open is App.office_open's (the document's id)."""
        op = body.get("op") if isinstance(body, dict) else None
        with self.lock:
            d = self.docs.get(body.get("key")) if isinstance(body, dict) and isinstance(body.get("key"), str) else None
        if op not in ("show", "hide", "close") or not d or not d["hwnd"] or not self.driver:
            return 400, {"ok": False, "error": "unknown document or action"}
        if op != "show":
            self.driver.call({"cmd": op, "hwnd": d["hwnd"]})   # close: WM_CLOSE — LibreOffice asks about unsaved changes
            return 200, {"ok": True}
        slot, inner, dpr = _rect(body.get("slot"), -2000), body.get("inner"), body.get("dpr")
        if not slot or not _num(dpr, 0.25, 10) or not isinstance(inner, dict) or not all(_num(inner.get(k), 50, 40000) for k in ("width", "height")):
            return 400, {"ok": False, "error": "the slot in CSS pixels and the devicePixelRatio, please"}
        r = self._place(d["hwnd"], slot, inner, dpr)
        with self.lock:
            front = r.get("ok") is True and d.pop("front", False)
        if front:   # CFG-1729: its first placement after it came (or after a taskbar click on its app) — never a placement that follows a move
            self.driver.call({"cmd": "front", "hwnd": d["hwnd"]})
        return 200, r

    def want_front(self, key):
        """CFG-1729: the docked document's window takes the foreground at its next placement (a taskbar click on its app brought it
        forward). True when there is such a document."""
        with self.lock:
            d = self.docs.get(key) if isinstance(key, str) else None
            if d:
                d["front"] = True
            return bool(d)

    def _place(self, hwnd, slot, inner, dpr):
        m = self.driver.call({"cmd": "measure", "hwnd": hwnd, "owner": self.owner_title, "inner": inner, "dpr": dpr})
        page = _rect(m.get("page"))
        if m.get("ok") is not True or not page:
            return {"ok": False, "error": str(m.get("error") or "the AFOS page was not found")[:200]}
        ins = frame_insets(m.get("window"), m.get("frame"))
        t = target(page, slot, dpr, ins)
        s = self.driver.call({"cmd": "setpos", "hwnd": hwnd, **t})
        if self.log:   # numbers only: no name, no path
            self.log({"kind": "office-geom", "slot": slot, "dpr": dpr, "inner": {k: inner[k] for k in ("width", "height")},
                      "page": page, "insets": ins, "target": t, **({"actual": _rect(s.get("actual"))} if _rect(s.get("actual")) else {})})
        return {"ok": True} if s.get("ok") is True else {"ok": False, "error": str(s.get("error") or "not placed")[:200]}

    def page_line(self, page):
        """The context of a chat line typed below a docked document: which document he is looking at, where it is."""
        key = page.get("doc") if isinstance(page, dict) else None
        with self.lock:
            d = self.docs.get(key) if isinstance(key, str) else None
        return f"[AFOS: he is looking at the document {d['name']} in LibreOffice ({d['path']})]" if d else None
