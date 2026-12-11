"""AFOS's browser extensions as they ship against the copies the browser loads (CFG-1443; the user: "in the future, when afos
has update, indicate also if the browser extension was included in the update and which browser extension").

- line(): ONE line for the restart step (tools/serve.sh restart, which `afos restart` runs): each extension in extension/<name>/,
  its manifest version and whether the browser's copy is behind — "Extensions: afos-hands 0.11 -> 0.12 changed (copy and
  reload it in chrome://extensions or edge://extensions); afos-frames 0.1 unchanged". The ones to act on come first.
- notice(): what the page says while the paired browser runs an older afos-hands than ships (its hello carries its version
  since 0.12; aos/hands.py): "afos-hands 0.11 is loaded, 0.12 ships — reload the extension".

The browser's copies: AFOS_EXT_LOADED_DIR/<name>, else on WSL the Windows side C:\\AFOS\\<name> (/mnt/c/AFOS), else not
known. Chrome writes its own _metadata/ into an unpacked folder, and a .gitignore is nobody's code: neither is compared.
Standard library only and no package import, so serve.sh runs it as a plain script: python3 -I extcheck.py <shipped> [<loaded>]."""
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


def line(shipped_root=SHIPPED, loaded_root=None):
    """The restart step's one line; the extensions to act on first, each group by name."""
    found = [compare(n, shipped_root, loaded_root) for n in names(shipped_root)]
    if not found:
        return "Extensions: none ship"
    if loaded_root is None:
        return ("Extensions: " + ", ".join(f"{c['name']} {c['shipped']}" for c in found) +
                " — the browser's copies not checked (set AFOS_EXT_LOADED_DIR)")
    found.sort(key=lambda c: (c["state"] == "unchanged", c["name"]))
    return "Extensions: " + "; ".join(_phrase(c, loaded_root) for c in found)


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


def notice(loaded, shipped, name="afos-hands"):
    """The page's notice while the browser runs an older afos-hands than ships, else None. loaded None: a paired copy that
    did not say its version — one from before its hello carried it."""
    if not valid_version(shipped):
        return None
    if loaded is not None and (not valid_version(loaded) or version_key(loaded) >= version_key(shipped)):
        return None
    return f"{name} {loaded or UNREPORTED} is loaded, {shipped} ships — reload the extension"


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    print(line(argv[0] if argv else SHIPPED, argv[1] if len(argv) > 1 else loaded_root()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
