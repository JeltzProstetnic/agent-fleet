"""Recently used documents and folders as one-click links (UN-013, the DEV 2026-12-03): Windows' own Recent Items.

Opening goes to Windows' default app on the ORIGINAL path (open-file.sh stages a copy, which is wrong for a document
the user edits). Only targets currently in the list can be opened; the browser sends an id, never a path.
"""
import hashlib
import json
import ntpath
import os
import subprocess
from aos import winshare

KINDS = {
    "document": (".odt", ".docx", ".doc", ".rtf"), "sheet": (".ods", ".xlsx", ".xls", ".csv"),
    "slides": (".odp", ".pptx", ".ppt"), "pdf": (".pdf",), "text": (".md", ".txt", ".json", ".yaml", ".yml"),
    "audio": (".wav", ".mp3", ".flac", ".ogg", ".m4a"), "video": (".mp4", ".mkv", ".webm", ".mov"),
    "image": (".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg"),
}
APPS = {"document": "Writer", "sheet": "Calc", "slides": "Impress", "pdf": "PDF viewer", "text": "Notepad",
        "audio": "Player", "video": "Player", "image": "Viewer", "folder": "Explorer", "file": "default app"}
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# Where the fleet's sessions put what they open for their own work (open-file.sh stages into cc-open, audio checks
# into cc-audio): not the user's recent documents (UN-059). An entry IS shown when open-file.sh logged it via
# --ordered, meaning the user asked for that file — matched by the win path in ordered-opens.jsonl.
AGENT_DIRS = ("c:\\temp\\cc-",)


def _load_ordered_wins(log_path):
    """Read the ordered-opens log and return a set of normalised Windows paths (lowercase, forward slashes)."""
    wins = set()
    try:
        with open(log_path, encoding="utf-8") as fh:
            for line in fh:
                try:
                    d = json.loads(line)
                    w = d.get("win", "")
                    if w:
                        wins.add(w.lower().replace("\\", "/"))
                except (ValueError, KeyError, AttributeError):
                    pass
    except OSError:
        pass
    return wins


def _normalise_target(target):
    return target.lower().replace("\\", "/")


def agent_work(target, ordered_wins=()):
    t = target.lower()
    if not any(t.startswith(d) for d in AGENT_DIRS):
        return False
    # The user ordered this file opened — it counts as a recent document (UN-059).
    return _normalise_target(target) not in ordered_wins


def item_id(target):
    return "doc:" + hashlib.sha1(target.lower().encode()).hexdigest()[:12]


def classify(target, folder):
    if folder:
        return "folder"
    ext = os.path.splitext(target)[1].lower()
    return next((k for k, exts in KINDS.items() if ext in exts), "file")


def parse(text):
    try:
        data = json.loads(text or "")
    except ValueError:
        return []
    if isinstance(data, dict):
        data = [data]
    out = []
    for d in data if isinstance(data, list) else []:
        t = d.get("target") if isinstance(d, dict) else None
        if not t:
            continue
        kind = classify(t, bool(d.get("folder")))
        out.append({"id": item_id(t), "target": t, "name": ntpath.basename(t.rstrip("\\")) or t,
                    "kind": kind, "app": APPS[kind], "when": d.get("when", "")})
    return out


def _powershell_list(limit=60):
    from aos.apps import decode   # UTF-8, a stray Windows-1252 line falls back (the apps list fell over on one, 2026-12-03)
    script = winshare.prefer(decode(subprocess.run(["wslpath", "-w", os.path.join(HERE, "tools", "recent.ps1")],
                                   capture_output=True).stdout).strip())
    r = subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-Limit", str(limit)],
                       capture_output=True, timeout=40, cwd="/mnt/c")
    return parse(decode(r.stdout).replace("\r", ""))


def _run(argv):
    try:
        subprocess.Popen(argv, cwd="/mnt/c", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
        return True
    except OSError:
        return False


class Recent:
    def __init__(self, lister=_powershell_list, runner=_run, ordered_log=None):
        self.lister, self.runner = lister, runner
        self._ordered_log = ordered_log or os.path.join(HERE, "state", "ordered-opens.jsonl")

    def list(self):
        try:
            ordered, seen, out = _load_ordered_wins(self._ordered_log), set(), []
            for i in self.lister():   # Windows' list is newest first; a second shortcut to the same item is dropped (UN-059)
                if not agent_work(i["target"], ordered) and i["id"] not in seen:
                    seen.add(i["id"])
                    out.append(i)
            return out
        except (OSError, subprocess.SubprocessError):
            return []

    def open(self, ident, extra=()):
        """extra: pinned documents that left Windows' list; they came from it, so they are still the user's own."""
        hit = next((i for i in [*self.list(), *extra] if i["id"] == ident), None)
        if not hit:
            return False
        t = hit["target"]
        if t.startswith("\\\\"):   # a WSL or network path: Start-Process on UNC leaves zombies (wsl-known-issues)
            return self.runner(["explorer.exe", t])
        return self.runner(["powershell.exe", "-NoProfile", "-Command", "Start-Process -FilePath '" + t.replace("'", "''") + "'"])
