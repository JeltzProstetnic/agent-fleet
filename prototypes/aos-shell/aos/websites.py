"""Website widgets (UN-094, CFG-1230). The DEV ~22:2x: "i need embedded websites asap, i need an additional widget for home
assistant"; Q-WEB-WIDGET "Many, each with its own address": a Website widget kind in the picker, placeable several times,
each with its own address bar and remembered URL (back, reload, open in browser); Home Assistant is one of them, preset.

- What is typed: an address gets a scheme (http for IPs, localhost and hosts with a port, https otherwise); anything else
  searches Google on google.at (Q-1230 3/4). The start page and the search URL are one stored setting (state/web.json).
- Each widget (web-<n>) lives in its desktop's learned.json under __web__: its address, its preset, its own way back (the
  addresses it showed before, newest last — back goes back in THIS widget only), and the address Chrome already opened by
  itself (Q-1230 7: at most once per address entered or picked). Places and shapes are layout like any widget's.
- Can it show inside AFOS? Without the AFOS frames extension (CFG-1229) a site's X-Frame-Options / CSP frame-ancestors
  decide; the server reads them, with the page's title and icon for the widget's header — kept in memory only, never
  stored or logged (UN-110: website widgets are logged, never actively read).
- Opening in Chrome is the platform's own way (Windows: chrome.exe, the browser AFOS runs in, not Edge; KDE and other
  XDG desktops: xdg-open) — a host action, refused on test copies.
"""
import base64
import html
import ipaddress
import re
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request

from aos import overlay

DEFAULTS ={"start": "https://www.google.com/", "search": "https://www.google.com/search?q={q}"}   # Q-1327-17: neutral
PRESETS = {"ha": {"name": "Home Assistant", "url": ""}}   # Q-1230 6; its address is the installation's (overlay "web" ha_url)
PICKS = {"web": None, "web:ha": "ha"}   # the picker's two entries → the preset they start on


def own(key, default=None):
    """The overlay's "web" part: its start page, search and Home Assistant address (Q-1327-17: HA shows once its URL is set)."""
    w = overlay.get("web", {})
    v = w.get(key) if isinstance(w, dict) else None
    return default if v in (None, "") else v


def defaults():
    return {"start": own("start", DEFAULTS["start"]), "search": own("search", DEFAULTS["search"])}


def presets():
    """The presets whose address is known: Home Assistant only once its URL is set."""
    ha = own("ha_url", PRESETS["ha"]["url"])
    return {"ha": dict(PRESETS["ha"], url=ha)} if ha else {}
MAX_WEB, BACK_MAX = 12, 20
WEB_ID = re.compile(r"^web-\d+$")
HOWS = ("picked", "preset", "typed", "searched", "back", "reload", "browser", "auto-browser")   # UN-110: how an address opened
PAGE_MAX, ICON_MAX, TIMEOUT, TTL = 512 * 1024, 100 * 1024, 4, 600
UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36")
IMAGE_MAGIC = ((b"\x89PNG\r\n\x1a\n", "image/png"), (b"\x00\x00\x01\x00", "image/x-icon"), (b"GIF8", "image/gif"),
               (b"\xff\xd8\xff", "image/jpeg"))


def is_web_id(k):
    return isinstance(k, str) and bool(WEB_ID.match(k))


def valid_url(u):
    """Only plain http(s) with a host ever reaches a frame, a fetch or Chrome."""
    if not isinstance(u, str) or len(u) > 2048 or any(c.isspace() or ord(c) < 32 for c in u):
        return False
    p = urllib.parse.urlsplit(u)
    return p.scheme in ("http", "https") and bool(p.hostname)


def settings(raw):
    """The start page and the search URL ({q} = the words), each part valid or the default (state/web.json)."""
    raw = raw if isinstance(raw, dict) else {}
    out = defaults()
    if valid_url(raw.get("start")):
        out["start"] = raw["start"]
    s = raw.get("search")
    if isinstance(s, str) and "{q}" in s and valid_url(s.replace("{q}", "x")):
        out["search"] = s
    return out


def search_url(words, s=None):
    return (s or defaults())["search"].replace("{q}", urllib.parse.quote_plus(words.strip()))


def _host_port(text):
    """(host, has port) of an address typed without a scheme, or (None, False) when it is not one."""
    hostport = re.split(r"[/?#]", text, maxsplit=1)[0]
    if not hostport or "@" in hostport:
        return None, False
    if hostport.startswith("["):   # [::1]:8123
        m = re.fullmatch(r"\[([0-9a-fA-F:.]+)\](?::(\d{1,5}))?", hostport)
        return (m.group(1), bool(m.group(2))) if m else (None, False)
    host, _, port = hostport.partition(":")
    if port and not port.isdigit():
        return None, False
    return (host or None), bool(port)


def _ip(host):
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


def normalize(text, s=None):
    """What the user typed → (url, how): "typed" for an address, "searched" for words. Nothing typed: the start page."""
    s = s or defaults()
    t = (text or "").strip()
    if not t:
        return s["start"], "typed"
    m = re.match(r"^([A-Za-z][A-Za-z0-9+.-]*)://", t)
    if m:
        url = m.group(1).lower() + t[len(m.group(1)):]
        return (url, "typed") if valid_url(url) else (search_url(t, s), "searched")
    if any(c.isspace() for c in t):
        return search_url(t, s), "searched"
    host, port = _host_port(t)
    if host is None:
        return search_url(t, s), "searched"
    last = host.rstrip(".").rsplit(".", 1)[-1]
    if _ip(host) or host.lower() == "localhost" or port:
        scheme = "http"
    elif "." in host and len(last) >= 2 and (last.isalpha() or last.lower().startswith("xn--")):
        scheme = "https"
    else:
        return search_url(t, s), "searched"
    url = f"{scheme}://{t}"
    return (url, "typed") if valid_url(url) else (search_url(t, s), "searched")


# ---- each widget in its desktop's learned.json ----
def webs(learned):
    w = learned.get("__web__") if isinstance(learned, dict) else None
    return {k: v for k, v in w.items() if is_web_id(k) and isinstance(v, dict) and valid_url(v.get("url"))} if isinstance(w, dict) else {}


def view(learned):
    """What the page needs per widget: its address, its preset, how far back it can go, what Chrome already opened."""
    return {k: {"url": v["url"], "preset": v.get("preset") if v.get("preset") in PRESETS else None,
                "back": len(v.get("back") or []), "opened": v.get("opened")} for k, v in webs(learned).items()}


def _put(learned, wid, rec):
    return dict(learned, __web__=dict(webs(learned), **{wid: rec}))


def add(learned, preset=None, url=None, s=None):
    """(learned, id) with one more widget — on the preset, the given address, or the start page — or (learned, None) at the
    cap or for a preset whose address is not known."""
    s, known = s or defaults(), presets()
    have = webs(learned)
    if len(have) >= MAX_WEB or (preset is not None and preset not in known):
        return learned, None
    n = 1
    while f"web-{n}" in have:
        n += 1
    wid = f"web-{n}"
    start = url if valid_url(url) else known[preset]["url"] if preset else s["start"]
    return _put(learned, wid, {"url": start, "preset": preset, "back": [], "opened": None}), wid


def go(learned, wid, url):
    """The widget shows a new address; the one it showed goes on its way back. A new address may open Chrome once more."""
    w = webs(learned).get(wid)
    if not w or not valid_url(url):
        return False, learned
    back = ([*(w.get("back") or []), w["url"]] if w["url"] != url else list(w.get("back") or []))[-BACK_MAX:]
    return True, _put(learned, wid, dict(w, url=url, back=back, opened=None))


def back(learned, wid):
    w = webs(learned).get(wid)
    if not w or not w.get("back"):
        return False, learned
    return True, _put(learned, wid, dict(w, url=w["back"][-1], back=w["back"][:-1], opened=None))


def mark_opened(learned, wid, url):
    w = webs(learned).get(wid)
    return _put(learned, wid, dict(w, opened=url)) if w else learned


def forget(learned, wid):
    """The widget and every trace of it: its record, column, height, weight, places in both layouts, hover panel."""
    out = {k: v for k, v in learned.items() if k != "area:" + wid}
    out["__web__"] = {k: v for k, v in webs(learned).items() if k != wid}
    for key in ("__side__", "__heights__"):
        if isinstance(out.get(key), dict):
            out[key] = {k: v for k, v in out[key].items() if k != wid}
    if isinstance(out.get("__order__"), list):
        out["__order__"] = [o for o in out["__order__"] if o != wid]
    if isinstance(out.get("__hidden__"), list):
        out["__hidden__"] = [h for h in out["__hidden__"] if h != "area:" + wid]
    m = out.get("__mosaic__")
    if isinstance(m, dict):
        out["__mosaic__"] = {"order": [o for o in m.get("order") or [] if o != wid],
                             "ratios": {k: v for k, v in (m.get("ratios") or {}).items() if k != wid},
                             "hover": {k: v for k, v in (m.get("hover") or {}).items() if k != wid}}
    return out


# ---- can it show inside AFOS? (without the AFOS frames extension) ----
def _source_ok(src, origins, site_scheme):
    """One frame-ancestors source against AFOS's origins (http://127.0.0.1:<port>, http://localhost:<port>)."""
    s = src.strip().lower()
    if s == "*":
        return True   # CSP3: any http(s) ancestor
    if s in ("'none'", "'self'") or s.startswith("'"):
        return False  # the site's own origin is never AFOS's
    m = re.fullmatch(r"(?:([a-z][a-z0-9+.-]*):)?(?://)?([^/:]*)?(?::(\d+|\*))?(?:/.*)?", s)
    if not m:
        return False
    scheme, host, port = m.group(1), m.group(2) or "", m.group(3)
    if scheme and not host:
        return scheme == "http"   # a scheme source: "http:" matches AFOS, "https:" does not
    if scheme and scheme != "http":
        return False
    if not scheme and site_scheme != "http":
        return False   # no scheme: the site's own (an https site's "127.0.0.1:8431" does not match http)
    for o in origins:
        op = urllib.parse.urlsplit(o)
        if host == op.hostname and (port == "*" or (port or "80") == str(op.port or 80)):
            return True
    return False


def frame_verdict(headers, origins, site_scheme="https"):
    """("ok" | "refused", why) from the site's response headers, as Chrome decides: an enforced CSP frame-ancestors wins
    over X-Frame-Options; XFO DENY or SAMEORIGIN refuses (AFOS is never the site's origin); values Chrome does not know
    are ignored. headers: (name, value) pairs."""
    fa = []
    for name, value in headers:
        if name.lower() == "content-security-policy":
            for policy in value.split(","):
                for d in policy.split(";"):
                    parts = d.split()
                    if parts and parts[0].lower() == "frame-ancestors":
                        fa.append(parts[1:])
    if fa:
        for srcs in fa:   # every enforced policy must allow it
            if not any(_source_ok(x, origins, site_scheme) for x in srcs):
                return "refused", "Content-Security-Policy frame-ancestors " + (" ".join(srcs) or "(empty)")
        return "ok", ""
    for name, value in headers:
        if name.lower() == "x-frame-options":
            vals = [v.strip().lower() for v in value.split(",")]
            if any(v in ("deny", "sameorigin") for v in vals):
                return "refused", "X-Frame-Options: " + value.strip().upper()
    return "ok", ""


def page_info(text, base):
    """{title, icon}: the page's <title> and its declared icon (rel icon, else apple-touch-icon, else /favicon.ico)."""
    t = re.search(r"<title[^>]*>(.*?)</title\s*>", text or "", re.I | re.S)
    title = " ".join(html.unescape(t.group(1)).split()) if t else ""
    icons = {}
    for tag in re.findall(r"<link\b[^>]*>", text or "", re.I):
        attrs = dict((k.lower(), html.unescape(v2 or v3 or v4)) for k, v2, v3, v4 in
                     re.findall(r"([\w-]+)\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))", tag))
        rel, href = attrs.get("rel", "").lower().split(), attrs.get("href")
        if not href:
            continue
        if "icon" in rel and "mask-icon" not in rel:
            icons.setdefault("icon", href)
        elif "apple-touch-icon" in rel or "apple-touch-icon-precomposed" in rel:
            icons.setdefault("touch", href)
    href = icons.get("icon") or icons.get("touch") or "/favicon.ico"
    return {"title": title[:160] or None, "icon": urllib.parse.urljoin(base, href)}


def fetch(url, limit, timeout=TIMEOUT):
    """(final url, status, header pairs, body up to `limit` bytes) — GET, redirects followed; stops at </head> for pages."""
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Language": "de-AT,de;q=0.9,en;q=0.8"})
    try:
        r = urllib.request.urlopen(req, timeout=timeout)
    except urllib.error.HTTPError as e:   # a 404 or 500 page still shows in a frame: its headers decide
        r = e
    with r:
        body = b""
        while len(body) < limit:
            chunk = r.read(min(16384, limit - len(body)))
            if not chunk:
                break
            body += chunk
            if b"</head" in body[-16400:].lower():
                break
        return r.geturl(), r.status if hasattr(r, "status") else r.code, list(r.headers.items()), body


def _image(data, ctype):
    for magic, kind in IMAGE_MAGIC:
        if data.startswith(magic):
            return kind
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if (ctype or "").startswith("image/svg") or data.lstrip()[:5].lower() in (b"<svg ", b"<?xml"):
        return "image/svg+xml"
    return None


class Sites:
    """What the widget's header and the frame check need about an address, kept in memory for TTL seconds (the DEV: the
    widgets are logged, never actively read — nothing here is written anywhere)."""

    def __init__(self, ttl=TTL, clock=time.time):
        self.ttl, self.clock, self._cache = ttl, clock, {}

    def info(self, url, origins, fresh=False):
        hit = self._cache.get(url)
        if hit and not fresh and self.clock() - hit[0] < self.ttl:
            return hit[1]
        out = self._read(url, origins)
        self._cache[url] = (self.clock(), out)
        return out

    def _read(self, url, origins):
        out = {"url": url, "final": url, "title": None, "icon": None, "frame": "unreachable", "why": ""}
        if not valid_url(url):
            return dict(out, why="not an http(s) address")
        try:
            final, _, headers, body = fetch(url, PAGE_MAX)
        except (OSError, ValueError, urllib.error.URLError) as e:
            return dict(out, why=str(getattr(e, "reason", e))[:200] or type(e).__name__)
        frame, why = frame_verdict(headers, origins, urllib.parse.urlsplit(final).scheme)
        p = page_info(body.decode("utf-8", errors="replace"), final)
        return dict(out, final=final, title=p["title"], icon=self._icon(p["icon"]), frame=frame, why=why)

    @staticmethod
    def _icon(url):
        if not valid_url(url):
            return None
        try:
            _, status, headers, data = fetch(url, ICON_MAX + 1, timeout=3)
        except (OSError, ValueError, urllib.error.URLError):
            return None
        kind = _image(data, dict((k.lower(), v) for k, v in headers).get("content-type"))
        if status >= 400 or not kind or len(data) > ICON_MAX:
            return None
        return f"data:{kind};base64," + base64.b64encode(data).decode()


# ---- open in Chrome: the platform adapter (UN-070) ----
def _safe(url):
    """The address with every character that could leave a quoted argument percent-encoded."""
    return urllib.parse.quote(url, safe=":/?#[]@!$&()*+,;=%~-._")


def open_command(url, platform):
    if not valid_url(url):
        return None
    u = _safe(url)
    if platform == "windows":   # Chrome — the browser AFOS runs in, not the default browser (Edge); CFG-1444: where a
        # corporate policy removed Chrome, Edge instead of "could not be started"
        return ["powershell.exe", "-NoProfile", "-Command",
                f"try {{ Start-Process -FilePath 'chrome.exe' -ArgumentList '{u}' -ErrorAction Stop }} "
                f"catch {{ Start-Process -FilePath 'msedge.exe' -ArgumentList '{u}' }}"]
    if platform in ("kde", "linux"):
        return ["xdg-open", u]
    return None


def _run(argv):
    try:
        if argv[0].endswith(".exe"):   # wait for PowerShell, so a Chrome that cannot be started says so
            return subprocess.run(argv, cwd="/mnt/c", capture_output=True, timeout=20).returncode == 0
        subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except (OSError, subprocess.SubprocessError):
        return False


class Opener:
    def __init__(self, platform, runner=_run):
        self.platform, self.runner = platform, runner

    def open(self, url):
        argv = open_command(url, self.platform)
        return self.runner(argv) if argv else False
