"""Dependency versions in Settings (CFG-1286 slice 1, UN-121 — Q-DEPS-LIST, Q-DEPS-DOTS): the fleet-critical set — Claude
Code, claude-swap, cc-mirror, tweakcc, the MCP servers the fleet runs, Node.js, Python — each with its installed version,
the latest one and a dot: green up to date; yellow a newer version out, review pending (naming the scheduled review when a
docs/pending-*.md at stage=scheduled names it); red below the fleet's last-known-good, or the check failed; grey not on this
machine. The Settings item shows the worst one (worst()). Slice 2 adds an Update button per row.

Installed versions come from disk — the mirror's package.json, the uv tool's dist-info, cc-update.sh's cc-mirror pin, the
npx and uv caches — and `node` / `python3 --version`. The live .mcp.json is read for its server NAMES only: it holds tokens.
The latest versions come from the daily SessionStart check where it left one (check 4.6 keeps no cache of its own: its line
survives only in a spilled payload, ~/.claude/logs/session-start-payload-*.txt), the rest from the registries at most once
a day, cached in the shell's state dir (deps-latest.json). The runner and the JSON fetcher are injected: tests stay offline.
"""
import glob
import json
import os
import re
import ssl
import subprocess
import time
import urllib.request
from datetime import date

DAY = 86400
# (id, label, registry, package, words a scheduled review names it by)
TOOLS = (("claude-code", "Claude Code", "npm", "@anthropic-ai/claude-code", ("claude code", "claude-code")),
         ("claude-swap", "claude-swap", "pypi", "claude-swap", ("claude-swap", "cswap")),
         ("cc-mirror", "cc-mirror", "npm", "cc-mirror", ("cc-mirror",)),
         ("tweakcc", "tweakcc", "npm", "tweakcc", ("tweakcc",)))
# (id, label, binaries asked for --version, apt package, endoflife.date product, version parts of its release line, words)
RUNTIMES = (("node", "Node.js", ("node",), "nodejs", "nodejs", 1, ("node.js", "nodejs")),
            ("python", "Python", ("/usr/bin/python3", "python3"), "python3", "python", 2, ("python",)))
# the package each MCP server name of the fleet runs (setup/config/mcp.json.template, reference/mcp-catalog.md); a name not
# here runs from a local path or a git checkout (serena, linkedin, pst-search): no version to compare
MCP_PACKAGES = {
    "github": ("npm", "@modelcontextprotocol/server-github"),
    "context7": ("npm", "@upstash/context7-mcp"), "twitter": ("npm", "@enescinar/twitter-mcp"),
    "playwright": ("npm", "@playwright/mcp"), "hostinger-mcp": ("npm", "hostinger-api-mcp"), "ris": ("npm", "ris-mcp-ts"),
    "memory": ("npm", "@modelcontextprotocol/server-memory"), "postgres": ("npm", "@modelcontextprotocol/server-postgres"),
    "jira": ("npm", "mcp-atlassian"), "google-workspace": ("pypi", "workspace-mcp"), "diagram": ("pypi", "mcp-mermaid-image-gen"),
}
_VER = re.compile(r"(\d+)\.(\d+)(?:\.(\d+))?")


def semver(text):
    m = _VER.search(str(text or ""))
    return tuple(int(x or 0) for x in m.groups()) if m else None


def plain(text):
    """"v22.22.0" → "22.22.0", "3.12.3-0ubuntu2.1" → "3.12.3"; None when there is no version in it."""
    m = _VER.search(str(text or ""))
    return m.group(0) if m else None


def is_older(a, b):
    sa, sb = semver(a), semver(b)
    return bool(sa and sb and sa < sb)


def apt_policy(text):
    """(installed, candidate) from `apt-cache policy <pkg>`, upstream versions only; None for "(none)"."""
    got = dict(re.findall(r"^\s*(Installed|Candidate):\s*(\S+)", text or "", re.M))
    norm = lambda v: None if not v or v == "(none)" else plain(v)   # noqa: E731
    return norm(got.get("Installed")), norm(got.get("Candidate"))


def run(argv, timeout=15):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def fetch_json(url, timeout=10):
    ctx = ssl.create_default_context()
    extra = os.environ.get("NODE_EXTRA_CA_CERTS")   # a TLS-inspecting proxy's CA (a corporate notebook's Zscaler), as npm gets it
    if extra and os.path.isfile(extra):
        ctx.load_verify_locations(extra)
    req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "afos-deps/0.1"})
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as r:
            return json.loads(r.read())
    except (OSError, ValueError):
        return None


def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def _json_version(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return plain(json.load(fh).get("version"))
    except (OSError, ValueError, AttributeError):
        return None


def _newest(versions):
    vs = [v for v in versions if semver(v)]
    return max(vs, key=semver) if vs else None


def _dist(pattern, norm):
    return [os.path.basename(p)[len(norm) + 1:-len(".dist-info")] for p in glob.glob(pattern)]


# ---- installed: from disk, and `--version` for the runtimes ----
def npm_installed(home, pkg):
    """The newest copy npx's cache or a global npm install holds — what `npx -y <pkg>` runs."""
    paths = glob.glob(os.path.join(home, ".npm", "_npx", "*", "node_modules", pkg, "package.json"))
    paths.append(os.path.join(home, ".npm-global", "lib", "node_modules", pkg, "package.json"))
    return _newest(_json_version(p) for p in paths)


def pypi_installed(home, pkg, tool_only=False):
    """The newest copy a uv tool holds — and, unless tool_only, uvx's cache or the user site (what `uvx <pkg>` runs)."""
    norm = re.sub(r"[-.]+", "_", pkg).lower()
    site = os.path.join("lib", "python3*", "site-packages", f"{norm}-*.dist-info")
    pats = [os.path.join(home, ".local", "share", "uv", "tools", pkg, site)]
    if not tool_only:
        pats += [os.path.join(home, ".cache", "uv", "archive-v0", "*", site),
                 os.path.join(home, ".local", "lib", "python3*", "site-packages", f"{norm}-*.dist-info")]
    return _newest(v for pat in pats for v in _dist(pat, norm))


def _snapshot_version(home):
    """Claude Code's last-known-good: the snapshot cc-install-invariants.sh keeps (check 24)."""
    text = _read(os.path.join(home, ".cache", "cfg-agent-fleet", "cc-install.snapshot"))
    return next((plain(l.split("=", 1)[1]) for l in text.splitlines() if l.startswith("version=")), None)


def tool_installed(home, fleet_root):
    """{id: (installed, last-known-good, present)} for Claude Code, claude-swap, cc-mirror and tweakcc."""
    mirror = os.path.join(home, ".cc-mirror", "mclaude")
    cc = _json_version(os.path.join(mirror, "npm", "node_modules", "@anthropic-ai", "claude-code", "package.json"))
    if not cc:   # a native install: variant.json's x.y.z
        m = re.search(r'"(?:npmVersion|nativeVersion|claudeOrig)":\s*"[^"]*?(\d+\.\d+\.\d+)', _read(os.path.join(mirror, "variant.json")))
        cc = m.group(1) if m else None
    swap = os.path.join(home, ".local", "share", "uv", "tools", "claude-swap")
    pin = re.search(r'specifier\s*=\s*"==\s*([\d.]+)"', _read(os.path.join(swap, "uv-receipt.toml")))
    # the fleet runs cc-mirror through npx, pinned in cc-update.sh: the pin is the version this machine uses
    mpin = re.search(r'^CC_MIRROR_PIN="([\d.]+)"', _read(os.path.join(fleet_root, "setup", "scripts", "cc-update.sh")), re.M)
    has_mirror = os.path.isdir(os.path.join(home, ".cc-mirror"))
    return {"claude-code": (cc, _snapshot_version(home), os.path.isdir(mirror)),
            "claude-swap": (pypi_installed(home, "claude-swap", tool_only=True), pin.group(1) if pin else None, os.path.isdir(swap)),
            "cc-mirror": (mpin.group(1) if mpin and has_mirror else None, None, has_mirror),
            "tweakcc": (npm_installed(home, "tweakcc"), None, False)}


def runtime_installed(runner, bins):
    return next((v for v in (plain(runner([b, "--version"], timeout=5)) for b in bins) if v), None)


def mcp_names(path):
    """The server names in the live .mcp.json — nothing else leaves this function: the file holds tokens."""
    try:
        with open(path, encoding="utf-8") as fh:
            servers = json.load(fh).get("mcpServers")
    except (OSError, ValueError, AttributeError):
        return []
    return sorted(servers) if isinstance(servers, dict) else []


# ---- latest: the SessionStart check's word where it left one, else the registries once a day ----
HOOK_LINE = re.compile(r"Claude Code update available: \S+ → (\d+\.\d+\.\d+)")


def hook_latest(logs_dir, now):
    """Claude Code's latest version as the daily SessionStart check (4.6) reported it within the last day."""
    best = None
    for p in glob.glob(os.path.join(logs_dir, "session-start-payload-*.txt")):
        try:
            mt = os.path.getmtime(p)
        except OSError:
            continue
        m = HOOK_LINE.search(_read(p)) if now - mt <= DAY else None
        if m and (best is None or mt > best[0]):
            best = (mt, m.group(1))
    return {"claude-code": best[1]} if best else {}


def fetch_one(key, runner, get_json):
    """npm:<pkg> → `npm view`; pypi:<pkg> → PyPI's JSON; rt:<apt>:<product>:<line> → apt's candidate when apt installed
    it, else endoflife.date's latest release of that line (NVM, dnf)."""
    kind, _, rest = key.partition(":")
    try:
        if kind == "npm":
            return plain(runner(["npm", "view", rest, "version"], timeout=15))
        if kind == "pypi":
            return plain(((get_json(f"https://pypi.org/pypi/{rest}/json") or {}).get("info") or {}).get("version"))
        if kind == "rt":
            apt, product, line = rest.split(":")
            inst, cand = apt_policy(runner(["apt-cache", "policy", apt], timeout=10))
            return cand if inst else plain((get_json(f"https://endoflife.date/api/{product}/{line}.json") or {}).get("latest"))
    except (OSError, ValueError, AttributeError, TypeError):
        return None
    return None


def latest(path, keys, now, runner, get_json):
    """{key: version | None}: the registries asked at most once a day (a key new since then at once). A round where every
    lookup failed is not kept, so a network blip does not paint the day red."""
    try:
        with open(path, encoding="utf-8") as fh:
            cache = json.load(fh)
    except (OSError, ValueError):
        cache = {}
    fresh = bool(cache.get("at")) and now - cache["at"] < DAY
    got = dict(cache.get("latest") or {})
    want = [k for k in keys if not fresh or k not in got]
    if not want:
        return got
    new = {k: fetch_one(k, runner, get_json) for k in want}
    got.update(new)
    if any(v is not None for v in new.values()):
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump({"at": cache["at"] if fresh else now, "latest": got}, fh)
        os.replace(tmp, path)
    return got


# ---- a review the user scheduled (docs/pending-*.md, stage=scheduled) ----
WORK = re.compile(r"<!--\s*Work:(.*?)-->")


def scheduled_reviews(fleet_root):
    """Each pending file at stage=scheduled: its date (the next step's, else the file name's), what tracks it, and the words
    of its title and next step — the only parts that name what it reviews (its body mentions other tools in passing)."""
    out = []
    for p in sorted(glob.glob(os.path.join(fleet_root, "docs", "pending-*.md"))):
        text = _read(p)
        m = WORK.search(text[:3000])
        work = dict(kv.strip().partition("=")[::2] for kv in m.group(1).split(";") if "=" in kv) if m else {}
        if work.get("stage", "").strip() != "scheduled":
            continue
        nxt = work.get("next", "")
        d = re.search(r"\d{4}-\d{2}-\d{2}", nxt) or re.search(r"\d{4}-\d{2}-\d{2}", os.path.basename(p))
        if not d:
            continue
        title = next((l[2:] for l in text.splitlines() if l.startswith("# ")), "")
        items = re.search(r"Tracked-by:\s*(.*?)\s*-->", text)
        out.append({"date": d.group(0), "dow": date.fromisoformat(d.group(0)).strftime("%a"),
                    "items": items.group(1) if items else "", "file": os.path.relpath(p, fleet_root), "words": f"{title} {nxt}".lower()})
    return out


# ---- the rows and their dots ----
def judge(label, installed, newest, lkg, present, review=None):
    """(state, why): the dot and its tooltip (Q-DEPS-DOTS)."""
    if not installed and not present:
        return "grey", f"{label}: not on this machine"
    if lkg and installed and is_older(installed, lkg):
        return "red", f"{label} {installed} is below the fleet's last-known-good {lkg}"
    if not installed or not newest:
        return "red", f"{label}: the version check failed — " + ("installed version unknown" if not installed else "latest unknown")
    if is_older(installed, newest):
        when = ""
        if review:
            when = f"; review scheduled {review['dow']} {review['date']} ({', '.join(x for x in (review['items'], review['file']) if x)})"
        return "yellow", f"{label}: {newest} is out (installed {installed}) — review pending{when}"
    return "green", f"{label} {installed} — up to date"


def _specs(home, fleet_root, runner, mcp_path):
    tools = tool_installed(home, fleet_root)
    out = [{"id": i, "label": label, "group": "tools", "key": f"{reg}:{pkg}", "package": pkg, "words": words,
            "installed": tools[i][0], "lkg": tools[i][1], "present": tools[i][2]} for i, label, reg, pkg, words in TOOLS]
    for i, label, bins, apt, product, parts, words in RUNTIMES:
        v = runtime_installed(runner, bins)
        line = ".".join(map(str, semver(v)[:parts])) if v else None
        out.append({"id": i, "label": label, "group": "runtimes", "key": f"rt:{apt}:{product}:{line}" if v else None,
                    "package": apt, "words": words, "installed": v, "lkg": None, "present": bool(v)})
    for name in mcp_names(mcp_path):
        # a second account's server ("github-<org>") runs the same package as the first
        reg, pkg = MCP_PACKAGES.get(name) or MCP_PACKAGES.get(name.split("-")[0], (None, None))
        v = (npm_installed if reg == "npm" else pypi_installed)(home, pkg) if reg else None
        out.append({"id": f"mcp:{name}", "label": name, "group": "mcp", "key": f"{reg}:{pkg}" if reg else None, "package": pkg,
                    "words": (name,), "installed": v, "lkg": None, "present": bool(v), "untracked": not reg})
    return out


def _row(s, got, hook, reviews):
    base = {k: s[k] for k in ("id", "label", "group", "package", "installed")}
    if s.get("untracked"):
        return dict(base, latest=None, source=None, review=None, state="untracked",
                    why=f"{s['label']}: runs from a local path or a git checkout — no version to compare")
    newest = hook.get(s["id"]) or (got.get(s["key"]) if s["key"] else None)
    hit = next((r for r in reviews if any(w in r["words"] for w in s["words"])), None)
    review = {k: hit[k] for k in ("date", "dow", "items", "file")} if hit else None
    state, why = judge(s["label"], s["installed"], newest, s["lkg"], s["present"], review)
    return dict(base, latest=newest, state=state, why=why, review=review if state == "yellow" else None,
                source="SessionStart check" if s["id"] in hook else "registry" if newest else None)


def read(home, fleet_root, state_dir, runner=None, get_json=None, now=None, mcp_path=None, logs_dir=None):
    """The Settings rows: {"rows": [...], "checked": ts}. Slow (registries once a day, the caches' globs): the server runs
    it off the request thread."""
    runner, get_json, now = runner or run, get_json or fetch_json, now or time.time()
    specs = _specs(home, fleet_root, runner, mcp_path or os.path.join(home, ".cc-mirror", "mclaude", "config", ".mcp.json"))
    hook = hook_latest(logs_dir or os.path.join(home, ".claude", "logs"), now)
    keys = [s["key"] for s in specs if s["key"] and s["id"] not in hook and (s["installed"] or s["present"])]
    got = latest(os.path.join(state_dir, "deps-latest.json"), list(dict.fromkeys(keys)), now, runner, get_json)
    reviews = scheduled_reviews(fleet_root)
    return {"rows": [_row(s, got, hook, reviews) for s in specs], "checked": now}


def worst(view):
    """The Settings item's dot (Q-DEPS-DOTS): red over yellow; grey (absent) and untracked rows do not light it, and
    neither do MCP servers — fleet tools and runtimes only (Q-1286-DOTSCOPE, the DEV 2026-12-04); the list keeps their dots."""
    bad = [r for r in ((view or {}).get("rows") or []) if r.get("state") in ("red", "yellow") and r.get("group") != "mcp"]
    if not bad:
        return None
    say = lambda r: r["why"] if r["state"] == "red" else f"{r['label']} {r['installed']} → {r['latest']}"   # noqa: E731
    return {"state": "red" if any(r["state"] == "red" for r in bad) else "yellow",
            "title": "Versions: " + "; ".join(say(r) for r in bad) + " — Settings lists each one"}
