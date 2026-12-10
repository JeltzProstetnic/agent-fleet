"""Chat attachments (CFG-1265, UN-116, UN-075) — the server's half; static/attach.js and static/attach-ui.js are the page's.
the DEV 2026-12-04, Q-ATTACH-HOW: the 📎 left of the mic, drag-and-drop onto the chat and Ctrl+V; chips above the input go with
the next message; the session gets each file's PATH.

- A file AFOS listed itself — a Documents item (recent or pinned), a folder-tree file, a basket item (aos/baskets.py) —
  keeps its real path; the page sends only the id AFOS gave it ({doc}, {fs}, {basket, item}), never a path.
- Bytes a browser cannot name the origin of — a file from Explorer or the 📎 dialog, a pasted screenshot — are saved under
  state/attachments/<YYYY-MM-DD>/<8 hex>-<safe name> ({up}: that relative id): bounded (UPLOAD_MAX), a plain file name,
  never outside that folder, created new (never overwriting), readable by the owner only. Never into a repo, never to any
  cloud; nothing deletes them yet.
- A session tab and the Coordinator get the paths in their one line: "<text> [attached: `p1`, `p2`, https://…]".
- A persona on an API brain (UN-102) gets what that brain takes: text files inline within a cap, pictures as image blocks
  on Azure (Anthropic's Messages format); everything else is named in the chat as not passed (for_brain)."""
import base64
import ntpath
import os
import re
import secrets
import time
import unicodedata

from aos.recent import classify

MB = 1024 * 1024
UPLOAD_MAX = 50 * MB          # one file; a screenshot of the ultrawide is a few MB, a scan or a short recording fits
FILES_MAX = 12                # attachments on one message
NAME_MAX = 80
TEXT_MAX = 20000              # a text snippet dropped into a basket
IMAGE_MB = 5                  # Anthropic's limit for one picture
IMAGE_MAX = IMAGE_MB * MB
UP_ID = re.compile(r"^\d{4}-\d{2}-\d{2}/[0-9a-f]{8}-[^/\\\x00-\x1f]{1,%d}$" % NAME_MAX)
_BAD = re.compile(r"[^\w.()+,@-]+")
IMAGES = ((b"\x89PNG\r\n\x1a\n", "image/png"), (b"\xff\xd8\xff", "image/jpeg"), (b"GIF87a", "image/gif"), (b"GIF89a", "image/gif"))
IMAGE_KINDS = ("azure", "claude")   # the brains that take pictures: Azure's Opus, the lightweight Claude chat (CFG-1267)


def safe_name(raw):
    """A plain file name: the last part of whatever path it came with, letters, digits and . ( ) + , @ - only (one _ for
    any run of the rest), never hidden or option-like, at most NAME_MAX with its extension kept; "file" when nothing is left."""
    s = re.split(r"[\\/]", raw if isinstance(raw, str) else "")[-1]
    s = _BAD.sub("_", unicodedata.normalize("NFC", s))
    s = re.sub(r"_+", "_", s).lstrip("._-").rstrip("._ ")
    if not s:
        return "file"
    if len(s) > NAME_MAX:
        stem, ext = os.path.splitext(s)
        ext = ext if len(ext) <= 16 else ""
        s = stem[:NAME_MAX - len(ext)] + ext
    return s


def save(root, raw_name, data, cap=None, now=None):
    """The bytes as a new file under root; its id ("<day>/<8 hex>-<name>"). ValueError when over the cap."""
    if len(data) > (UPLOAD_MAX if cap is None else cap):
        raise ValueError("too large")
    day = time.strftime("%Y-%m-%d", time.localtime(now))
    folder = os.path.join(root, day)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    name = safe_name(raw_name)
    for _ in range(8):
        uid = f"{day}/{secrets.token_hex(4)}-{name}"
        path = os.path.join(root, uid)
        if not _inside(root, path):
            break
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        except FileExistsError:
            continue
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        return uid
    raise ValueError("no free name")


def _inside(root, path):
    r = os.path.realpath(root)
    return os.path.realpath(path).startswith(r + os.sep)


def resolve(root, uid):
    """The saved file's absolute path for an id this folder holds, else None (no other folder, no link out of it)."""
    if not isinstance(uid, str) or not UP_ID.match(uid) or ".." in uid.split("/"):
        return None
    path = os.path.join(os.path.realpath(root), uid)
    return path if _inside(root, path) and os.path.isfile(path) and not os.path.islink(path) else None


def name_of(uid):
    return uid.split("/", 1)[1].split("-", 1)[1]


def kind_of(path):
    return classify(path or "", os.path.isdir(path or ""))


def session_path(target):
    """The path a fleet session (WSL) opens for a Windows path from Windows' recent list: C:\\x → /mnt/c/x, a WSL share
    (\\\\wsl.localhost\\<distro>\\…, \\\\wsl$\\…) → /…; any other share is left as it is (no guess where it is mounted)."""
    t = target or ""
    m = re.match(r"^([A-Za-z]):[\\/](.*)$", t)
    if m:
        return f"/mnt/{m.group(1).lower()}/" + m.group(2).replace("\\", "/")
    m = re.match(r"^\\\\(?:wsl\.localhost|wsl\$)\\[^\\]+\\(.*)$", t, re.I)
    if m:
        return "/" + m.group(1).replace("\\", "/")
    return t


def fmt(f):
    if f.get("url"):
        return f["url"]
    p = f["path"]
    return f'"{p}"' if "`" in p else f"`{p}`"


def session_line(text, files):
    """The one line a session tab or the Coordinator gets: the words, then every attachment's path (or link)."""
    if not files:
        return text
    tail = "[attached: " + ", ".join(fmt(f) for f in files) + "]"
    return f"{text} {tail}" if text else tail


def link_name(url):
    s = re.sub(r"^https?://(www\.)?", "", url, flags=re.I).rstrip("/")
    return s if len(s) <= 60 else s[:59] + "…"


def preview(text, n=48):
    s = " ".join(text.split())
    return s if len(s) <= n else s[:n - 1] + "…"


# ---- what a persona's API brain takes (UN-102: Azure = Anthropic Messages, LM Studio / Z8 = OpenAI-compatible) ----
def _read(path, limit):
    with open(path, "rb") as fh:
        return fh.read(limit)


def _text(data):
    if b"\x00" in data[:8192]:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as e:   # a cut in the middle of a character at the cap is still text
        return data[:e.start].decode("utf-8") if e.start >= len(data) - 3 else None


def for_brain(files, kind, cap):
    """{text: the files inline, images: Anthropic image blocks (Azure and Claude only), skipped: [(name, why)]}. Text files
    share `cap` characters, in order; a cut one says so. kind: "azure", "claude" or "openai"."""
    out, left = {"text": "", "images": [], "skipped": []}, cap
    parts = []
    for f in files:
        name = f.get("name") or "file"
        if f.get("url"):
            parts.append(f"[link {f['url']}]")
            continue
        try:
            head = _read(f["path"], max(16, left * 4 + 4))
        except (OSError, KeyError, TypeError):
            out["skipped"].append((name, "cannot be read"))
            continue
        img = next((t for m, t in IMAGES if head.startswith(m)), None) or ("image/webp" if head[:4] == b"RIFF" and head[8:12] == b"WEBP" else None)
        if img:
            if kind not in IMAGE_KINDS:
                out["skipped"].append((name, "this brain takes text only"))
            elif os.path.getsize(f["path"]) > IMAGE_MAX:
                out["skipped"].append((name, f"a picture over {IMAGE_MB} MB"))
            else:
                out["images"].append({"type": "image", "source": {"type": "base64", "media_type": img,
                                                                  "data": base64.b64encode(_read(f["path"], IMAGE_MAX)).decode()}})
            continue
        text = _text(head)
        if text is None:
            out["skipped"].append((name, "not a text file or a picture"))
            continue
        if left <= 0:
            out["skipped"].append((name, "no room left in this brain's context"))
            continue
        cut = len(text) > left
        text = text[:left]
        left -= len(text)
        label = f"[file {name}, cut at {len(text)} characters]" if cut else f"[file {name}]"
        parts.append(f"{label}\n{text}\n[end of {name}]")
    out["text"] = "\n\n".join(parts)
    return out


def drop_name(target):
    """A Windows or POSIX path's last part."""
    return ntpath.basename(target.rstrip("\\/")) or target
