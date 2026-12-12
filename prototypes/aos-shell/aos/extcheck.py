"""AFOS's browser extensions as they ship against the copies the browser loads (CFG-1443; the user: "in the future, when afos
has update, indicate also if the browser extension was included in the update and which browser extension").

- line(): ONE line for the restart step (tools/serve.sh restart, which `afos restart` runs): each extension in extension/<name>/,
  its manifest version and whether the browser's copy is behind — "Extensions: afos-hands 0.11 -> 0.12 changed (copy and
  reload it in chrome://extensions or edge://extensions); afos-frames 0.1 unchanged". The ones to act on come first.
- notice(): what the page says while the paired browser runs an older afos-hands than ships (its hello carries its version
  since 0.12; aos/hands.py): "afos-hands 0.11 is loaded, 0.12 ships — reload it: chrome://extensions → afos-hands → Reload".

CFG-1443 reopened (the user: "and this time there was no visual indication that the extension needed updating"; the restart
line said "afos-hands 0.13 unchanged" — the copy — while Chrome still ran 0.12): the notice names the reload step and, while
the copy the browser loads from is behind too, that it must be copied first (a reload loads the folder's files); the line,
given the server's answer about the paired browser (GET /api/hands/ext, `hands`), names what ships, the copy and what the
browser RUNS — "afos-hands: ships 0.13, copy 0.13, browser runs 0.12 — reload it in chrome://extensions or edge://extensions".

The browser's copies: AFOS_EXT_LOADED_DIR/<name>, else on WSL the Windows side C:\\AFOS\\<name> (/mnt/c/AFOS), else not
known. Chrome writes its own _metadata/ into an unpacked folder, and a .gitignore is nobody's code: neither is compared.
Standard library only and no package import, so serve.sh runs it as a plain script:
python3 -I extcheck.py <shipped> [<loaded>] [--hands <the server's JSON answer>]."""
import hashlib
import json
import os
import re
import sys

SHIPPED = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "extension")
WSL_DEFAULT = "/mnt/c/AFOS"   # C:\AFOS\<name>: a Windows browser loads an unpacked extension from a Windows folder
IGNORED = ("_metadata", ".gitignore")
RELOAD = "chrome://extensions or edge://extensions"
UNREPORTED = "0.11 or older"   # afos-hands says its version in its hello since 0.12: a paired copy that does not is older
_VERSION = re.compile(r"^\d{1,9}(\.\d{1,9}){0,3}$")   # a manifest's version: one to four dot-separated integers


def valid_version(v):
    return isinstance(v, str) and bool(_VERSION.match(v))


def version_key(v):
    """A version as numbers, so 0.10 comes after 0.9; 0.11 and 0.11.0 are the same."""
    parts = [int(x) for x in v.split(".")]
    return tuple(parts + [0] * (4 - len(parts)))


def manifest_version(folder):
    """The version in <folder>/manifest.json, or None (no manifest, unreadable, or no version of the manifest's form)."""
    try:
        with open(os.path.join(folder, "manifest.json"), encoding="utf-8") as fh:
            v = json.load(fh).get("version")
    except (OSError, ValueError, AttributeError):
        return None
    return v if valid_version(v) else None


def files(folder):
    """{path relative to the folder: sha256} of the extension's own files — not Chrome's _metadata/, not a .gitignore."""
    out = {}
    for root, dirs, names in os.walk(folder):
        rel = os.path.relpath(root, folder)
        if rel == ".":
            dirs[:] = [d for d in dirs if d not in IGNORED]
            names = [n for n in names if n not in IGNORED]
        for n in names:
            with open(os.path.join(root, n), "rb") as fh:
                out[os.path.normpath(os.path.join(rel, n)).replace(os.sep, "/")] = hashlib.sha256(fh.read()).hexdigest()
    return out


def compare(name, shipped_root, loaded_root):
    """One extension: {name, shipped, loaded, state} — state unchanged | changed (another version) | differs (the same version,
    other files) | not installed (no copy there) | unchecked (no folder to look in)."""
    s = os.path.join(shipped_root, name)
    shipped = manifest_version(s) or "?"
    if loaded_root is None:
        return {"name": name, "shipped": shipped, "loaded": None, "state": "unchecked"}
    l = os.path.join(loaded_root, name)
    if not os.path.isfile(os.path.join(l, "manifest.json")):
        return {"name": name, "shipped": shipped, "loaded": None, "state": "not installed"}
    loaded = manifest_version(l) or "?"
    state = "changed" if loaded != shipped else "differs" if files(s) != files(l) else "unchanged"
    return {"name": name, "shipped": shipped, "loaded": loaded, "state": state}


def _phrase(c, loaded_root):
    n, s = c["name"], c["shipped"]
    if c["state"] == "changed":
        return f"{n} {c['loaded']} -> {s} changed (copy and reload it in {RELOAD})"
    if c["state"] == "differs":
        return f"{n} {s} same version but files differ (copy and reload)"
    if c["state"] == "not installed":
        return f"{n} {s} not installed (looked in {loaded_root})"
    return f"{n} {s} {c['state']}"


def names(shipped_root):
    """The extensions that ship: every folder with a manifest, by name."""
    try:
        return sorted(d for d in os.listdir(shipped_root) if os.path.isfile(os.path.join(shipped_root, d, "manifest.json")))
    except OSError:
        return []


HANDS = "afos-hands"   # the one extension that says its version to the server (its hello, since 0.12)


def _running(hands):
    """The server's answer about the paired browser → (paired, version), or None for an answer that says nothing usable."""
    if not isinstance(hands, dict) or not isinstance(hands.get("paired"), bool):
        return None
    if not hands["paired"]:
        return False, None
    v = hands.get("loaded")
    return True, v if valid_version(v) else None


def _browser_phrase(c, loaded_root, run):
    """afos-hands with what the browser runs: (needs action, the phrase)."""
    s = c["shipped"]
    copy = ("" if loaded_root is None else f"no copy in {loaded_root}, " if c["state"] == "not installed"
            else f"copy {c['loaded']} (files differ), " if c["state"] == "differs" else f"copy {c['loaded']}, ")
    paired, v = run
    browser = f"browser runs {v or UNREPORTED}" if paired else "browser not paired"
    if c["state"] in ("changed", "differs", "not installed"):
        return True, f"{c['name']}: ships {s}, {copy}{browser} — copy it and reload it in {RELOAD}"
    if not paired:
        return False, f"{c['name']}: ships {s}, {copy}{browser} — the version it runs is not known"
    if v is None or not valid_version(s) or version_key(v) != version_key(s):
        return True, f"{c['name']}: ships {s}, {copy}{browser} — reload it in {RELOAD}"
    return False, f"{c['name']}: ships {s}, {copy}{browser} — up to date"


def line(shipped_root=SHIPPED, loaded_root=None, hands=None):
    """The restart step's one line; the extensions to act on first, each group by name. hands: the server's answer about the
    paired browser (GET /api/hands/ext) — with it afos-hands names what the browser runs, beside the copy."""
    found = [compare(n, shipped_root, loaded_root) for n in names(shipped_root)]
    if not found:
        return "Extensions: none ship"
    run = _running(hands)
    if loaded_root is None and run is None:
        return ("Extensions: " + ", ".join(f"{c['name']} {c['shipped']}" for c in found) +
                " — the browser's copies not checked (set AFOS_EXT_LOADED_DIR)")
    parts = []
    for c in found:
        if c["name"] == HANDS and run is not None:
            parts.append((c["name"],) + _browser_phrase(c, loaded_root, run))
        elif loaded_root is None:
            parts.append((c["name"], False, f"{c['name']} {c['shipped']} — the browser's copies not checked (set AFOS_EXT_LOADED_DIR)"))
        else:
            parts.append((c["name"], c["state"] != "unchanged", _phrase(c, loaded_root)))
    parts.sort(key=lambda p: (not p[1], p[0]))
    return "Extensions: " + "; ".join(p[2] for p in parts)


def _is_wsl():
    try:
        with open("/proc/sys/kernel/osrelease", encoding="utf-8") as fh:
            return "microsoft" in fh.read().lower()
    except OSError:
        return False


def loaded_root(env=None, wsl=None):
    """Where the browser's copies are: AFOS_EXT_LOADED_DIR, else /mnt/c/AFOS on WSL, else None (not known)."""
    env = os.environ if env is None else env
    v = (env.get("AFOS_EXT_LOADED_DIR") or "").strip()
    if v:
        return v
    return WSL_DEFAULT if (_is_wsl() if wsl is None else wsl) else None


def copy_label(root, name):
    """Where the browser's copy of an extension is, as the user knows the place: a WSL drive path as its Windows path
    (/mnt/c/AFOS → C:\\AFOS\\afos-hands), anything else as it is; None while no folder is known."""
    if not root:
        return None
    m = re.match(r"^/mnt/([a-z])(/.*)?$", root.rstrip("/"))
    if m:
        rest = (m.group(2) or "").strip("/").replace("/", "\\")
        return f"{m.group(1).upper()}:\\" + (rest + "\\" if rest else "") + name
    return root.rstrip("/") + "/" + name


def notice(loaded, shipped, name="afos-hands", copy=None, where=None):
    """The page's notice while the browser runs an older afos-hands than ships, else None — with the step that brings the
    new one in: the reload, and while the copy it loads from (`copy`, at `where`) is behind as well, copying first. loaded
    None: a paired copy that did not say its version — one from before its hello carried it."""
    if not valid_version(shipped):
        return None
    if loaded is not None and (not valid_version(loaded) or version_key(loaded) >= version_key(shipped)):
        return None
    step = f"chrome://extensions → {name} → Reload"
    head = f"{name} {loaded or UNREPORTED} is loaded, {shipped} ships"
    if valid_version(copy) and version_key(copy) < version_key(shipped) and where:
        return f"{head} — its copy in {where} is {copy}: copy the new one there, then {step}"
    return f"{head} — reload it: {step}"


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    hands = None
    if "--hands" in argv:   # the server's answer about the paired browser (serve.sh: GET /api/hands/ext); unreadable: none
        i = argv.index("--hands")
        raw = argv[i + 1] if i + 1 < len(argv) else ""
        del argv[i:i + 2]
        try:
            hands = json.loads(raw)
        except ValueError:
            hands = None
    print(line(argv[0] if argv else SHIPPED, argv[1] if len(argv) > 1 else loaded_root(), hands=hands))
    return 0


if __name__ == "__main__":
    sys.exit(main())
