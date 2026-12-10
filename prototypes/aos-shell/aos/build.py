"""The served code's build id (CFG-1342, Q-1342-RELOAD — the DEV: "Show a Reload button").

An open page kept running the browser code from before a restart, and the new server's chat entries of a new kind came out
as "undefined". The server now names the code it serves: a short hash over the bytes of static/*, server.py and aos/*.py,
computed once at start (a restart is what ships code). The page is stamped with it (index.html's afos-build meta) and the
5 s fleet-state poll carries it, so a page whose build differs shows "AFOS was updated — Reload". Content, not mtimes or
git HEAD: a checkout that only touches files, or a fleet commit outside AFOS, is the same build and shows no notice."""
import hashlib
import os

PLACEHOLDER = b'<meta name="afos-build" content="">'


def served_files(root):
    """The files whose bytes make the build, relative to root, in a fixed order: every file in static/, every .py in aos/
    (not its __pycache__), and server.py."""
    out = []
    for sub, keep in (("static", lambda n: True), ("aos", lambda n: n.endswith(".py"))):
        d = os.path.join(root, sub)
        out += [f"{sub}/{n}" for n in sorted(os.listdir(d))
                if keep(n) and not n.startswith(".") and os.path.isfile(os.path.join(d, n))]
    return out + ["server.py"]


def build_id(root):
    """12 hex characters naming the code under root; "" when the tree cannot be read (the page then shows no notice)."""
    h = hashlib.sha256()
    try:
        for rel in served_files(root):
            with open(os.path.join(root, rel), "rb") as fh:
                h.update(rel.encode() + b"\0" + fh.read() + b"\0")
    except OSError:
        return ""
    return h.hexdigest()[:12]


def stamp(html, bid):
    """index.html as served: its empty afos-build meta filled with this server's build (bytes in, bytes out)."""
    if not bid:
        return html
    return html.replace(PLACEHOLDER, b'<meta name="afos-build" content="' + bid.encode() + b'">', 1)
