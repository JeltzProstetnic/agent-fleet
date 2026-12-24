"""The Windows taskbar, Start menu and browser favourites for the taskbar mirror (UN-062, UN-063).

Like recent.py: the browser sends an id, never a path or a command; only what the lister returned can be launched,
and a running window is only brought to the front by its process id.
"""
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import tempfile
from aos import winshare

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WIN_ICON_DIR = "C:\\temp\\aos\\icons"
EMPTY = {"pinned": [], "start": [], "running": [], "favourites": [], "tray": [], "overflow": [], "system": []}
# The shell's own tray icons, right of the programs' (Windows 11 draws them itself; they are never in NotifyIconSettings):
# (kind, name, Windows settings page, KDE settings module). A left click opens Quick Settings, as the real taskbar does.
SYSTEM = [("network", "Network", "ms-settings:network-status", "kcm_networkmanagement"),
          ("volume", "Volume", "ms-settings:sound", "kcm_pulseaudio"),
          ("bluetooth", "Bluetooth", "ms-settings:bluetooth", "kcm_bluetooth")]
QUICK_SETTINGS = "ms-actioncenter:controlcenter/"
SHELL_HOSTS = {"explorer.exe"}   # its tray icons (USB eject, Bluetooth, print queue) are the shell's, see tray_split
VERSION = re.compile(r"\d+(?:[._]\d+)*")
# CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our duplicated taskbar should also launch the windows in
# the primary chat widget"): the apps that open DOCKED in the chat instead of as a loose window — Chrome (the docked browser,
# aos/dock.py) and the LibreOffice apps (aos/office.py: the module, "start" = the Start Center, soffice.exe itself)
CHROME = {"chrome.exe"}
OFFICE = {"swriter.exe": "writer", "scalc.exe": "calc", "simpress.exe": "impress", "sdraw.exe": "draw", "soffice.exe": "start", "soffice.bin": "start"}
STARTUP_URLS = 4   # Chrome's session.restore_on_startup: "Open a specific page or set of pages"; 1 = continue where you left off, 5 = the new-tab page


def _h(s):
    return hashlib.sha1(s.lower().encode()).hexdigest()[:12]


def parse(text):
    try:
        data = json.loads(text or "")
    except ValueError:
        return []
    out = []
    for d in [data] if isinstance(data, dict) else data if isinstance(data, list) else []:
        if not isinstance(d, dict) or (not d.get("name") and d.get("group") not in ("tray", "proc")):
            continue
        g = d.get("group")
        if g in ("pinned", "start") and d.get("lnk"):
            out.append({"id": "app:" + _h(g + d["lnk"]), "group": g, "name": d["name"], "lnk": d["lnk"],
                        "target": d.get("target") or "", "folder": d.get("folder") or "", "icon": d.get("icon") or ""})
        elif g == "tray" and d.get("exe"):   # the notification area: every icon Windows has seen (UN-066), see tray_split
            out.append({"id": "tray:" + _h("|".join([d["exe"], d.get("name") or "", str(d.get("key") or "")])), "group": g,
                        "name": d.get("name") or "", "exe": d["exe"], "promoted": bool(d.get("promoted")),
                        "icon": d.get("icon") or "", "target": ""})
        elif g == "proc" and d.get("exe"):   # the path of a program that runs now
            out.append({"id": "", "group": g, "exe": d["exe"]})
        elif g == "net":   # the connected network's profile name, for the Network icon's tooltip
            out.append({"id": "", "group": g, "name": d["name"]})
        elif g == "running" and isinstance(d.get("pid"), int):
            out.append({"id": f"win:{d['pid']}", "group": g, "name": d["name"], "pid": d["pid"], "title": d.get("title") or "",
                        "target": d.get("target") or "", "icon": d.get("icon") or ""})
    return out


def _base(path):
    return path.replace("/", "\\").rsplit("\\", 1)[-1].lower()


def kind(target):
    """What a taskbar entry's program means in AFOS (CFG-1469): ("chrome", None), ("office", <module>) — writer, calc, impress, draw,
    "start" for the Start Center — or None for every other program (it starts as before)."""
    base = _base(target or "") if isinstance(target, str) else ""
    if base in CHROME:
        return ("chrome", None)
    if base in OFFICE:
        return ("office", OFFICE[base])
    return None


def startup(text):
    """What Chrome's own "On startup" setting opens (Q-1469-CHROME), from its Preferences file: {"urls": [...]} for "Open a specific
    page or set of pages" with web addresses, else {"blank": True} — the new-tab page, which is also what Chrome itself opens in a new
    window while it already runs ("Continue where you left off" restores only at Chrome's own start)."""
    try:
        s = json.loads(text or "").get("session") or {}
    except (ValueError, AttributeError):
        return {"blank": True}
    urls = [u for u in (s.get("startup_urls") or []) if isinstance(u, str) and u.startswith(("https://", "http://"))] \
        if s.get("restore_on_startup") == STARTUP_URLS and isinstance(s.get("startup_urls"), list) else []
    return {"urls": urls} if urls else {"blank": True}


def _running_path(exe, procs):
    """Where the program of a tray entry runs now, else ''. A full path must match, with version numbers folded (WhatsApp
    moves to a new WindowsApps\\…_2.2645.100.0_… folder each update): python.exe of ANOTHER program is not this one. A
    path still under a known-folder GUID (apps.ps1 could not resolve it) is matched by its file name."""
    if not re.match(r"^[a-z]:\\", exe.lower()):
        return next((p for p in procs if _base(p) == _base(exe)), "")
    key = VERSION.sub("#", exe.lower().replace("/", "\\"))
    return next((p for p in procs if VERSION.sub("#", p.lower().replace("/", "\\")) == key), "")


def tray_split(items):
    """(bar, overflow): one tray icon per running program, like the Windows 11 notification area. Windows keeps an entry
    per (program, first tooltip), so one program can have several; the kept one is the promoted one, then the one with a
    snapshot, then one with a tooltip. Promoted icons sit on the bar, the others behind "^". explorer.exe is left out:
    its icons (USB eject, Bluetooth, print queue) belong to the shell, which always runs, so which of them shows cannot
    be read here; Bluetooth is a system entry instead. Each kept entry carries the path its program runs from now."""
    procs = [i["exe"] for i in items if i["group"] == "proc"]
    best = {}
    for n, i in enumerate(x for x in items if x["group"] == "tray"):
        real = "" if _base(i["exe"]) in SHELL_HOSTS else _running_path(i["exe"], procs)
        rank = (not i["promoted"], not i["icon"], not i["name"], n)
        if real and (real.lower() not in best or rank < best[real.lower()][0]):
            best[real.lower()] = (rank, dict(i, exe=real))
    kept = [x for _, x in sorted(best.values(), key=lambda r: r[0][3])]
    return [x for x in kept if x["promoted"]], [x for x in kept if not x["promoted"]]


def system_view(network=""):
    """Network, Volume, Bluetooth for the tray; a left click is the id, a right click the `settings` id."""
    nm = {"network": f"Network: {network}" if network and network.lower() != "network" else "Network"}
    return [{"id": "sys:" + k, "kind": k, "name": nm.get(k, name), "settings": f"sys:{k}:settings"} for k, name, _, _ in SYSTEM]


def system_target(ident):
    """'sys:<kind>' or 'sys:<kind>:settings' -> (the SYSTEM row, settings?), else None."""
    kind, _, page = (ident or "")[4:].partition(":") if (ident or "").startswith("sys:") else ("", "", "")
    row = next((r for r in SYSTEM if r[0] == kind), None)
    return (row, page == "settings") if row and page in ("", "settings") else None


def bookmarks(text):
    """The bookmark bar of a Chrome/Edge Bookmarks file, folders flattened into a label; web links only."""
    try:
        bar = json.loads(text or "")["roots"]["bookmark_bar"]
    except (ValueError, KeyError, TypeError):
        return []
    out = []

    def walk(node, folder):
        for c in node.get("children", []):
            if c.get("type") == "folder":
                walk(c, f"{folder} / {c.get('name', '')}" if folder else c.get("name", ""))
            elif c.get("type") == "url" and str(c.get("url", "")).startswith(("https://", "http://")):
                out.append({"id": "fav:" + _h(c["url"]), "name": c.get("name") or c["url"], "url": c["url"], "folder": folder})
    walk(bar, "")
    return out


def favicons(db_path, urls):
    """{url: png} from Chrome's Favicons database, read from a copy (Chrome keeps the original locked)."""
    if not os.path.isfile(db_path) or not urls:
        return {}
    with tempfile.TemporaryDirectory() as d:
        copy = os.path.join(d, "Favicons")
        shutil.copyfile(db_path, copy)
        db = sqlite3.connect(copy)
        try:
            q = ",".join("?" * len(urls))
            rows = db.execute(f"SELECT m.page_url, b.image_data, b.width FROM icon_mapping m JOIN favicon_bitmaps b "
                              f"ON b.icon_id = m.icon_id WHERE m.page_url IN ({q}) AND b.width <= 64 ORDER BY b.width",
                              list(urls)).fetchall()
        except sqlite3.Error:
            rows = []
        finally:
            db.close()
    return {u: bytes(img) for u, img, _ in rows}   # ordered by width: the largest up to 64 px wins


def decode(raw):
    """PowerShell's output as text: UTF-8, and a line that is not falls back to Windows-1252 — one stray 0xe1 ('á')
    took the whole taskbar mirror down on 2026-12-03."""
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        def line(b):
            try:
                return b.decode("utf-8")
            except UnicodeDecodeError:
                return b.decode("cp1252", errors="replace")
        return "\n".join(line(b) for b in raw.split(b"\n"))


def _powershell_list():
    script = winshare.prefer(decode(subprocess.run(["wslpath", "-w", os.path.join(HERE, "tools", "apps.ps1")],
                                   capture_output=True).stdout).strip())
    r = subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script,
                        "-IconDir", WIN_ICON_DIR], capture_output=True, timeout=90, cwd="/mnt/c")
    return parse(decode(r.stdout).replace("\r", ""))


def _run(argv):
    try:
        subprocess.Popen(argv, cwd="/mnt/c", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


def _tool(name):
    """A tools/ script as Windows sees it; the Linux path where wslpath is not there (a test copy: nothing runs it)."""
    path = os.path.join(HERE, "tools", name)
    try:
        return winshare.prefer(subprocess.run(["wslpath", "-w", path], capture_output=True, text=True).stdout.strip()) or path
    except (OSError, subprocess.SubprocessError):
        return path


class Apps:
    def __init__(self, lister=_powershell_list, runner=_run, icon_dir=None, bookmark_file=None, favicon_file=None, tray_script=None,
                 prefs_file=None, front_script=None):
        self.lister, self.runner, self.tray_script, self.front_script = lister, runner, tray_script, front_script
        self.icon_dir, self.bookmark_file, self.favicon_file, self.prefs_file = icon_dir, bookmark_file, favicon_file, prefs_file
        self._items, self._favs, self._favicons = [], [], {}

    def kind(self, ident):
        """CFG-1469: ("chrome", None) | ("office", module) | None for a listed id — a shortcut's target, a running window's program."""
        hit = next((i for i in self._items if i["id"] == ident), None) if ident else None
        return kind(hit.get("target")) if hit else None

    def kinds(self):
        """CFG-1729: {id: [kind, module]} for every listed Chrome or LibreOffice entry — what the PC's helper sends with the list, so
        AFOS on another machine (the Z8) docks the same entries this one would (it has the ids, never the targets)."""
        out = {}
        for i in self._items:
            k = kind(i.get("target")) if i.get("id") and i.get("group") in ("pinned", "start", "running") else None
            if k:
                out[i["id"]] = list(k)
        return out

    def startup(self):
        """Chrome's own "On startup" setting, read when asked (CFG-1469): {"urls"} or {"blank": True}."""
        try:
            with open(self.prefs_file or "", encoding="utf-8") as fh:
                return startup(fh.read())
        except OSError:
            return {"blank": True}

    def refresh(self):
        try:
            self._items = self.lister()
        except (OSError, subprocess.SubprocessError):
            self._items = []
        try:
            with open(self.bookmark_file or "", encoding="utf-8") as fh:
                self._favs = bookmarks(fh.read())
        except OSError:
            self._favs = []
        icons = favicons(self.favicon_file or "", [f["url"] for f in self._favs])
        self._favicons = {f["id"]: icons[f["url"]] for f in self._favs if f["url"] in icons}

    def view(self):
        self.refresh()
        running = {i["target"].lower(): i["id"] for i in self._items if i["group"] == "running" and i["target"]}
        pinned = {i["target"].lower() for i in self._items if i["group"] == "pinned" and i["target"]}
        v = {k: [] for k in EMPTY}
        bar, over = tray_split(self._items)
        for group, entries in (("tray", bar), ("overflow", over)):
            for i in entries:
                prog = os.path.splitext(i["exe"].split("\\")[-1])[0]
                v[group].append({"id": i["id"], "name": i["name"] or prog, "icon": bool(i["icon"]), "program": prog.lower()})
        v["system"] = system_view(next((i["name"] for i in self._items if i["group"] == "net"), ""))
        for i in self._items:
            if i["group"] in ("tray", "proc", "net"):
                continue
            x = {k: i[k] for k in ("id", "name") if k in i}
            x["icon"] = bool(i["icon"])
            if i["group"] == "running":
                x.update(title=i["title"], pinned=i["target"].lower() in pinned)
            else:
                x.update(folder=i["folder"], running=i["target"].lower() in running, win=running.get(i["target"].lower()))
            v[i["group"]].append(x)
        v["start"].sort(key=lambda x: x["name"].lower())
        v["favourites"] = [dict(f, icon=f["id"] in self._favicons) for f in self._favs]
        return v

    def launch(self, ident):
        sys_hit = system_target(ident)
        if sys_hit:   # Quick Settings, as a left click on the real Network/Volume/Bluetooth icon does; else the settings page
            (_, _, page, _), settings = sys_hit
            return self.runner(["powershell.exe", "-NoProfile", "-Command", f"Start-Process '{page if settings else QUICK_SETTINGS}'"])
        hit = next((i for i in self._items if i["id"] == ident), None) if ident else None
        if not hit:
            return False
        if hit["group"] == "tray":   # the real tray button through UI Automation, else start the program (tools/tray-click.ps1)
            hit = next((i for i in sum(tray_split(self._items), []) if i["id"] == ident), None)
            if not hit:   # its program no longer runs
                return False
            script = self.tray_script or winshare.prefer(subprocess.run(["wslpath", "-w", os.path.join(HERE, "tools", "tray-click.ps1")],
                                                         capture_output=True, text=True).stdout.strip())
            return self.runner(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script,
                                "-Tip", hit["name"], "-Exe", hit["exe"]])
        # CFG-1729 (the user 2026-12-23: "... dont come to forground at or after launch"): tools/app-front.ps1 starts the shortcut, waits
        # for the window that came for it and brings it to the foreground (Windows' foreground lock: AttachThreadInput to the
        # foreground thread, SetForegroundWindow, a minimized window restored); a running window's entry: that program's window
        front = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", self.front_script or _tool("app-front.ps1")]
        if hit["group"] == "running":
            return self.runner(front + ["-ProcessId", str(int(hit["pid"]))])
        return self.runner(front + ["-Path", hit["lnk"]] + (["-Exe", hit["target"]] if hit.get("target") else []))

    def icon(self, ident):
        if ident in self._favicons:
            return self._favicons[ident]
        hit = next((i for i in self._items if i["id"] == ident), None)
        if not hit or not hit["icon"] or not self.icon_dir or not all(c in "0123456789abcdef" for c in hit["icon"]):
            return None
        try:
            with open(os.path.join(self.icon_dir, hit["icon"] + ".png"), "rb") as fh:
                return fh.read()
        except OSError:
            return None


def windows_apps():
    """The real thing on this PC: Chrome's default profile for the favourites, icons under C:\\temp\\aos\\icons."""
    try:
        local = subprocess.run(["cmd.exe", "/c", "echo %LOCALAPPDATA%"], capture_output=True, text=True,
                               cwd="/mnt/c", timeout=20).stdout.strip()
        wsl = subprocess.run(["wslpath", "-u", local], capture_output=True, text=True).stdout.strip() if local else ""
    except (OSError, subprocess.SubprocessError):
        wsl = ""
    prof = os.path.join(wsl, "Google", "Chrome", "User Data", "Default") if wsl else ""
    return Apps(icon_dir="/mnt/c/temp/aos/icons", bookmark_file=os.path.join(prof, "Bookmarks") if prof else None,
                favicon_file=os.path.join(prof, "Favicons") if prof else None, prefs_file=os.path.join(prof, "Preferences") if prof else None)
