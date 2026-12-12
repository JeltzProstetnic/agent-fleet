"""KDE Plasma (Fedora) side of the platform seam (UN-070): the same views as the Windows side, from KDE's own sources.

Start menu = the XDG .desktop entries; taskbar pins = the Plasma task manager's `launchers=`; icons = the icon theme;
recent documents = KDE's activity database (what Dolphin's "Recent Files" shows); Quick access = XDG user dirs;
tray = the StatusNotifierWatcher on the session bus, plus Network, Volume and Bluetooth opening their `kcmshell6` modules
(no overflow yet). Opening goes through `xdg-open`, apps through `kioclient exec`.
Running WINDOWS are not listed yet: Plasma 6 runs Wayland, where only a KWin script can enumerate them (a later slice);
`running` marks a pinned app whose program is running.
"""
import datetime as dt
import hashlib
import os
import re
import sqlite3
import subprocess
import urllib.parse

from aos import apps as winapps
from aos import overlay
from aos.recent import APPS, classify, item_id

FIELD_CODES = re.compile(r"\s*%[fFuUdDnNickvm]")
HOME = os.path.expanduser("~")
APP_DIRS = [os.path.join(HOME, ".local/share/applications"), os.path.join(HOME, ".local/share/flatpak/exports/share/applications"),
            "/var/lib/flatpak/exports/share/applications", "/usr/local/share/applications", "/usr/share/applications"]
ICON_ROOTS = [os.path.join(HOME, ".local/share/icons"), "/usr/share/icons/breeze", "/usr/share/icons/breeze-dark",
              "/usr/share/icons/hicolor", "/usr/share/pixmaps"]
APPLETSRC = os.path.join(HOME, ".config/plasma-org.kde.plasma.desktop-appletsrc")
ACTIVITY_DB = os.path.join(HOME, ".local/share/kactivitymanagerd/resources/database")
USER_DIRS = [("DESKTOP", "Desktop"), ("DOWNLOAD", "Downloads"), ("DOCUMENTS", "Documents"), ("PICTURES", "Pictures"),
             ("MUSIC", "Music"), ("VIDEOS", "Videos")]


def parse_desktop(text):
    entry, section = {}, None
    for line in (text or "").splitlines():
        line = line.strip()
        if line.startswith("["):
            section = line
            continue
        if section == "[Desktop Entry]" and "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            entry.setdefault(k.strip(), v.strip())
    if entry.get("Type") != "Application" or not entry.get("Name") or not entry.get("Exec"):
        return None
    if entry.get("NoDisplay", "").lower() == "true" or entry.get("Hidden", "").lower() == "true":
        return None
    return {"name": entry["Name"], "exec": FIELD_CODES.sub("", entry["Exec"]).strip(), "icon": entry.get("Icon", ""),
            "categories": [c for c in entry.get("Categories", "").split(";") if c]}


def desktop_entries(dirs):
    """{desktop id: entry + path}; the first dir that has an id wins (user before system)."""
    out = {}
    for d in dirs:
        for root, _, files in os.walk(d):
            for f in files:
                if not f.endswith(".desktop"):
                    continue
                did = os.path.relpath(os.path.join(root, f), d).replace(os.sep, "-")
                if did in out:
                    continue
                try:
                    with open(os.path.join(root, f), encoding="utf-8", errors="replace") as fh:
                        e = parse_desktop(fh.read())
                except OSError:
                    continue
                if e:
                    out[did] = dict(e, path=os.path.join(root, f))
    return out


def pinned_launchers(text):
    out = []
    for line in (text or "").splitlines():
        if not line.startswith("launchers="):
            continue
        for item in line.split("=", 1)[1].split(","):
            item = item.strip()
            ref = item[len("applications:"):] if item.startswith("applications:") else \
                urllib.parse.unquote(item[len("file://"):]) if item.startswith("file://") else ""
            if ref and ref not in out:
                out.append(ref)
    return out


def _icon_index(roots):
    idx = {}
    for r in roots:
        for root, _, files in os.walk(r):
            big = any(s in root for s in ("48", "64", "scalable", "256"))
            for f in files:
                stem, ext = os.path.splitext(f)
                if ext in (".png", ".svg") and (stem not in idx or (big and not idx[stem][1])):
                    idx[stem] = (os.path.join(root, f), big)
    return {k: v[0] for k, v in idx.items()}


def find_icon(name, roots, _cache={}):
    if not name or ".." in name:
        return None
    if os.path.isabs(name):
        return name if os.path.isfile(name) else None
    key = tuple(roots)
    if key not in _cache:
        _cache[key] = _icon_index(roots)
    return _cache[key].get(name)


def _running_programs():
    out = set()
    for pid in os.listdir("/proc"):
        if pid.isdigit():
            try:
                out.add(os.path.basename(os.readlink(f"/proc/{pid}/exe")))
            except OSError:
                pass
    return out


def _program(exec_line):
    parts = [p for p in exec_line.split() if "=" not in p and p != "env"]
    if parts[:2] == ["flatpak", "run"]:
        parts = [p for p in parts[2:] if not p.startswith("-")]
    return os.path.basename(parts[0]) if parts else ""


def _query(args):
    """One read-only qdbus6 call on the session bus; '' when it fails (no Plasma, no item)."""
    try:
        return subprocess.run(["qdbus6", *args], capture_output=True, text=True, timeout=4).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def _run(argv):
    try:
        subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


class KdeApps:
    def __init__(self, app_dirs=None, appletsrc_text=None, icon_roots=None, runner=_run, running=_running_programs,
                 bookmark_file=os.path.join(HOME, ".config/google-chrome/Default/Bookmarks"),
                 favicon_file=os.path.join(HOME, ".config/google-chrome/Default/Favicons"), query=_query):
        self.app_dirs, self.icon_roots = app_dirs or APP_DIRS, icon_roots or ICON_ROOTS
        self.appletsrc_text, self.runner, self.running = appletsrc_text, runner, running
        self.bookmark_file, self.favicon_file, self.query = bookmark_file, favicon_file, query
        self._items, self._favicons, self._tray = {}, {}, {}

    def view(self):
        apps = desktop_entries(self.app_dirs)
        text = self.appletsrc_text
        if text is None:
            try:
                with open(APPLETSRC, encoding="utf-8") as fh:
                    text = fh.read()
            except OSError:
                text = ""
        try:
            run = self.running()
        except OSError:
            run = set()
        self._items = {}
        v = {"pinned": [], "start": [], "running": [], "favourites": [], "tray": [], "overflow": [], "system": winapps.system_view()}

        def add(group, did, e):
            i = "app:" + hashlib.sha1((group + e["path"]).encode()).hexdigest()[:12]
            self._items[i] = e
            v[group].append({"id": i, "name": e["name"], "icon": bool(find_icon(e["icon"], self.icon_roots)),
                             "folder": (e["categories"] or [""])[0], "running": _program(e["exec"]) in run, "win": None})
        for ref in pinned_launchers(text):
            e = apps.get(ref) or next((dict(x, path=p) for p, x in [(ref, parse_desktop(_read(ref)))] if x), None)
            if e:
                add("pinned", ref, e)
        for did, e in sorted(apps.items(), key=lambda kv: kv[1]["name"].lower()):
            add("start", did, e)
        try:
            with open(self.bookmark_file or "", encoding="utf-8") as fh:
                favs = winapps.bookmarks(fh.read())
        except OSError:
            favs = []
        icons = winapps.favicons(self.favicon_file or "", [f["url"] for f in favs])
        self._favicons = {f["id"]: icons[f["url"]] for f in favs if f["url"] in icons}
        v["favourites"] = [dict(f, icon=f["id"] in self._favicons) for f in favs]
        self._tray = {}
        for svc, path in tray_items(self.query(["org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
                                                "org.kde.StatusNotifierWatcher.RegisteredStatusNotifierItems"])):
            prop = lambda name: self.query([svc, path, "org.freedesktop.DBus.Properties.Get", "org.kde.StatusNotifierItem", name]).strip()  # noqa: E731
            i = "tray:" + hashlib.sha1((svc + path).encode()).hexdigest()[:12]
            icon = prop("IconName")
            self._tray[i] = (svc, path, icon)
            v["tray"].append({"id": i, "name": prop("Title") or svc, "icon": bool(find_icon(icon, self.icon_roots))})
        return v

    def kind(self, ident):
        """aos/apps.Apps.kind for Plasma: None — no chat dock here (CFG-1469 is the Windows shell's); every app starts as before."""
        return None

    def launch(self, ident):
        sys_hit = winapps.system_target(ident)
        if sys_hit:   # Network, Volume, Bluetooth: Plasma's own settings module, on a left and a right click alike
            return self.runner(["kcmshell6", sys_hit[0][3]])
        if ident in self._tray:   # the item's own Activate: what a left click on Plasma's tray does
            svc, path, _ = self._tray[ident]
            return self.runner(["qdbus6", svc, path, "org.kde.StatusNotifierItem.Activate", "0", "0"])
        e = self._items.get(ident)
        return self.runner(["kioclient", "exec", e["path"]]) if e else False

    def icon(self, ident):
        if ident in self._favicons:
            return self._favicons[ident]
        e = self._items.get(ident)
        p = find_icon(e["icon"], self.icon_roots) if e else None
        if not p:
            return None
        with open(p, "rb") as fh:
            return fh.read()


def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


class KdeRecent:
    def __init__(self, db=ACTIVITY_DB, runner=_run, agent_dirs=("/tmp/cc-",), exists=os.path.exists, is_dir=os.path.isdir):
        self.db, self.runner, self.agent_dirs, self.exists, self.is_dir = db, runner, agent_dirs, exists, is_dir

    def list(self):
        if not os.path.isfile(self.db):
            return []
        try:
            con = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
            rows = con.execute("SELECT targettedResource, MAX(lastUpdate) AS t FROM ResourceScoreCache "
                               "GROUP BY targettedResource ORDER BY t DESC LIMIT 80").fetchall()
            con.close()
        except sqlite3.Error:
            return []
        out = []
        for res, t in rows:
            path = urllib.parse.unquote(res[len("file://"):]) if res.startswith("file://") else res
            if not path.startswith("/") or any(path.startswith(d) for d in self.agent_dirs) or not self.exists(path):
                continue
            kind = classify(path, self.is_dir(path))
            out.append({"id": item_id(path), "target": path, "name": os.path.basename(path.rstrip("/")) or path,
                        "kind": kind, "app": APPS[kind],
                        "when": dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")})
        return out

    def open(self, ident, extra=()):
        hit = next((i for i in [*self.list(), *extra] if i["id"] == ident), None)
        return self.runner(["xdg-open", hit["target"]]) if hit else False


def quick_access(text, home=HOME):
    dirs = {}
    for line in (text or "").splitlines():
        m = re.match(r'^XDG_([A-Z]+)_DIR="(.*)"$', line.strip())
        if m:
            dirs[m.group(1)] = m.group(2).replace("$HOME", home)
    return [("Quick access", label, dirs[k]) for k, label in USER_DIRS if k in dirs and os.path.isdir(dirs[k])]


def kde_roots(home=HOME):
    q = quick_access(_read(os.path.join(home, ".config/user-dirs.dirs")), home)
    media = os.path.join("/run/media", os.path.basename(home))
    drives = [("This PC", d, os.path.join(media, d)) for d in (sorted(os.listdir(media)) if os.path.isdir(media) else [])]
    # an installation's network shares (its overlay's "host" network_roots: (group, label, path)), then the home
    h = overlay.get("host", {})
    net = [tuple(r) for r in (h.get("network_roots") if isinstance(h, dict) else None) or []]
    return q + [("This PC", "Root (/)", "/")] + drives + net + [("Home", "Home", home)]


def open_with_xdg(runner=_run):
    return lambda path, is_dir: runner(["xdg-open", path])


def tray_items(qdbus_out):
    out = []
    for line in (qdbus_out or "").splitlines():
        line = line.strip()
        if "/" in line:
            svc, path = line.split("/", 1)
            out.append((svc, "/" + path))
    return out
