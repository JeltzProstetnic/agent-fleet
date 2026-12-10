"""Folders as an Explorer tree (UN-058): Quick access, This PC, Network, Linux; folders first, then files.

The browser never sends a path: every node gets an opaque id when the server lists it, and only listed ids can be
expanded or opened. Opening mirrors Explorer — a folder in Explorer, a file in its default app.
"""
import hashlib
import os
import subprocess

from aos import overlay
from aos.recent import APPS, classify

SKIP = {"desktop.ini", "thumbs.db", "$recycle.bin", "system volume information", "ntuser.dat", "ntuser.ini"}
LIMIT = 600


def win_path(p, distro=None):
    parts = p.split("/")
    if len(parts) >= 3 and parts[1] == "mnt" and len(parts[2]) == 1:
        return parts[2].upper() + ":\\" + "\\".join(parts[3:])
    if p == "/mnt/nas" or p.startswith("/mnt/nas/"):
        return "\\\\MYCLOUDEX2ULTRA\\Public" + p[len("/mnt/nas"):].replace("/", "\\")
    return "\\\\wsl.localhost\\" + (distro or os.environ.get("WSL_DISTRO_NAME", "Ubuntu")) + p.replace("/", "\\")


def _run(argv):
    try:
        subprocess.Popen(argv, cwd="/mnt/c", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


class Tree:
    def __init__(self, roots, runner=_run, opener=None):
        """roots: [(group, label, path)] in display order; the ones that do not exist are left out.
        opener(path, is_dir): the platform's way to open (KDE: xdg-open); without one, the Windows way below."""
        self.runner, self.opener = runner, opener
        self._roots = [(g, n, p) for g, n, p in roots if os.path.isdir(p)]
        self._nodes = {}                     # id -> (path, is_dir); filled by listing, never by the browser

    def _id(self, path, is_dir):
        i = "fs:" + hashlib.sha1(path.encode()).hexdigest()[:16]
        self._nodes[i] = (path, is_dir)
        return i

    def roots(self):
        return [{"id": self._id(p, True), "group": g, "name": n} for g, n, p in self._roots]

    def children(self, ident):
        node = self._nodes.get(ident)
        if not node or not node[1]:
            return None
        dirs, files = [], []
        try:
            with os.scandir(node[0]) as it:
                for e in it:
                    if e.name.startswith(".") or e.name.lower() in SKIP:
                        continue
                    try:
                        is_dir = e.is_dir()
                    except OSError:
                        continue
                    (dirs if is_dir else files).append(e)
                    if len(dirs) + len(files) >= LIMIT:
                        break
        except OSError:
            return {"dirs": [], "files": [], "error": "cannot be read"}
        dirs.sort(key=lambda e: e.name.lower())
        files.sort(key=lambda e: e.name.lower())
        out_f = []
        for e in files:
            kind = classify(e.name, False)
            out_f.append({"id": self._id(e.path, False), "name": e.name, "kind": kind, "app": APPS[kind]})
        return {"dirs": [{"id": self._id(e.path, True), "name": e.name} for e in dirs], "files": out_f}

    def path_of(self, ident):
        """(path, is_dir) of a node this tree listed, else None — a file dragged from the tree into a chat or a basket
        (CFG-1265, CFG-1273) is attached by its id, never by a path the page sends."""
        return self._nodes.get(ident) if isinstance(ident, str) else None

    def open(self, ident):
        node = self._nodes.get(ident)
        if not node:
            return False
        if self.opener:
            return self.opener(node[0], node[1])
        w = win_path(node[0])
        if node[1] or w.startswith("\\\\"):    # folders, and files on WSL or network paths (Start-Process on UNC leaves zombies)
            return self.runner(["explorer.exe", w])
        return self.runner(["powershell.exe", "-NoProfile", "-Command", "Start-Process -FilePath '" + w.replace("'", "''") + "'"])


def windows_profile():
    """The Windows user folder as WSL sees it: the overlay's ("host" windows_profile), else %USERPROFILE% through
    wslpath, else /mnt/c/Users/<the Linux user's name>."""
    h = overlay.get("host", {})
    p = h.get("windows_profile") if isinstance(h, dict) else None
    if p:
        return p
    try:
        win = subprocess.run(["cmd.exe", "/c", "echo %USERPROFILE%"], capture_output=True, text=True, timeout=5,
                             cwd="/mnt/c").stdout.strip()
        out = subprocess.run(["wslpath", "-u", win], capture_output=True, text=True, timeout=5).stdout.strip()
        if out and os.path.isdir(out):
            return out
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    return os.path.join("/mnt/c/Users", os.environ.get("USER") or "user")


def windows_roots(profile=None, home=None):
    """The folder tree's roots on WSL: Quick access under the Windows profile, the C: drive (and the overlay's other
    drives and network shares), the Linux home."""
    profile = profile or windows_profile()
    q = [("Quick access", n, os.path.join(profile, n)) for n in ("Desktop", "Downloads", "Documents", "Pictures", "Music", "Videos", "OneDrive")]
    h = overlay.get("host", {})
    drives = (h.get("windows_drives") if isinstance(h, dict) else None) or [("This PC", "Local Disk (C:)", "/mnt/c")]
    return q + [tuple(d) for d in drives] + [("Linux", "Home", home or os.path.expanduser("~"))]
