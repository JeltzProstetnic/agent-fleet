"""CFG-1286 slice 1 (UN-121): dependency versions in Settings with a dot each. Everything comes from a TEMP HOME and a temp
fleet root; the registries, npm, apt and `node --version` are fakes — nothing here touches the network, the user's real caches
or their live .mcp.json (which holds tokens: only its server NAMES are read)."""
import json
import os
import time

from aos import deps

NOW = 1_796_400_000.0   # 2026-12-04


def _w(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


def _home(tmp):
    """A WSL install as of 2026-12-04: CC 2.1.280 (last-known-good 2.1.280), claude-swap pinned 1.1.0, tweakcc in the npx cache,
    cc-mirror run pinned through npx, two npm MCP servers, one uvx one, one from a local path."""
    h = tmp / "home"
    cc = h / ".cc-mirror" / "mclaude"
    _w(cc / "npm" / "node_modules" / "@anthropic-ai" / "claude-code" / "package.json", json.dumps({"version": "2.1.280"}))
    _w(h / ".cache" / "cfg-agent-fleet" / "cc-install.snapshot", "version=2.1.280\nteamModeEnabled=true\nskills=a,b\n")
    tool = h / ".local" / "share" / "uv" / "tools" / "claude-swap"
    _w(tool / "uv-receipt.toml", '[tool]\nrequirements = [{ name = "claude-swap", specifier = "==1.1.0" }]\n')
    (tool / "lib" / "python3.12" / "site-packages" / "claude_swap-1.1.0.dist-info").mkdir(parents=True)
    for d, pkg, ver in (("a1", "tweakcc", "3.2.2"), ("a2", "tweakcc", "4.0.11"), ("a3", "@playwright/mcp", "0.0.86"),
                        ("a4", "@modelcontextprotocol/server-github", "2025.4.8")):
        _w(h / ".npm" / "_npx" / d / "node_modules" / pkg / "package.json", json.dumps({"version": ver}))
    for d, py, ver in (("x1", "3.13", "1.23.1"), ("x2", "3.13", "2.4.2"), ("x3", "3.12", "1.19.0")):
        (h / ".cache" / "uv" / "archive-v0" / d / "lib" / f"python{py}" / "site-packages" / f"workspace_mcp-{ver}.dist-info").mkdir(parents=True)
    _w(cc / "config" / ".mcp.json", json.dumps({"mcpServers": {
        "playwright": {"command": "npx", "args": ["-y", "@playwright/mcp"]},
        "github": {"command": "npx", "env": {"GITHUB_PERSONAL_ACCESS_TOKEN": "ghp_SECRETSECRET"}},
        "google-workspace": {"command": "uvx", "args": ["workspace-mcp"]},
        "pst-search": {"command": "/home/x/pst/run.sh", "args": ["--key", "TOPSECRETARG"]}}}))
    return h


def _fleet(tmp, stage="scheduled"):
    f = tmp / "fleet"
    _w(f / "setup" / "scripts" / "cc-update.sh", '#!/usr/bin/env bash\nCC_MIRROR_PIN="2.1.0"\n')
    _w(f / "docs" / "pending-cc-cswap-update-2026-12-09.md",
       "<!-- Action: act -->\n"
       f"<!-- Work: stage={stage}; status=open; next=Wed 2026-12-09 review the CC changelog since 2.1.334 and claude-swap 1.1.0 → latest, present to the user; approved=2026-12-04 the user -->\n"
       "<!-- Tracked-by: CFG-1280 -->\n\n# Claude Code + claude-swap updates — due Wed 2026-12-09 (Ultra's week is fresh)\n\n"
       "Never a `cc-mirror` verb; tweakcc code patches cannot apply.\n")
    _w(f / "docs" / "pending-other.md", "<!-- Action: reference -->\n# Python and Node.js notes\n")
    return f


class Fake:
    """npm view, apt-cache policy, dpkg, node/python --version, and the JSON registries — each call recorded."""
    def __init__(self, npm=None, pypi=None, eol=None, apt=None, versions=None):
        self.npm = npm if npm is not None else {"@anthropic-ai/claude-code": "2.1.336", "cc-mirror": "2.2.3", "tweakcc": "4.0.11",
                                                "@playwright/mcp": "0.0.90", "@modelcontextprotocol/server-github": "2025.4.8"}
        self.pypi = pypi if pypi is not None else {"claude-swap": "1.4.0", "workspace-mcp": "2.4.2"}
        self.eol = eol or {}
        self.apt = apt if apt is not None else {"nodejs": ("22.22.0-1nodesource1", "22.23.5-1nodesource1"),
                                                "python3": ("3.12.3-0ubuntu2.1", "3.12.3-0ubuntu2.1")}
        self.versions = versions if versions is not None else {"node": "v22.22.0\n", "/usr/bin/python3": "Python 3.12.3\n"}
        self.calls = []

    def run(self, argv, timeout=15):
        self.calls.append(tuple(argv))
        if argv[:2] == ["npm", "view"]:
            return (self.npm.get(argv[2]) or "") + "\n"
        if argv[:2] == ["apt-cache", "policy"]:
            inst, cand = self.apt.get(argv[2], ("(none)", "(none)"))
            return f"{argv[2]}:\n  Installed: {inst}\n  Candidate: {cand}\n  Version table:\n"
        if argv[1:] == ["--version"]:
            return self.versions.get(argv[0], "")
        return ""

    def get_json(self, url):
        self.calls.append(("GET", url))
        if url.startswith("https://pypi.org/pypi/"):
            v = self.pypi.get(url.split("/")[4])
            return {"info": {"version": v}} if v else None
        if url.startswith("https://endoflife.date/api/"):
            v = self.eol.get(url.rsplit("/", 2)[-2] + "/" + url.rsplit("/", 1)[-1].removesuffix(".json"))
            return {"latest": v} if v else None
        return None


def _read(tmp, fake, **kw):
    h, f = kw.pop("home", None) or _home(tmp), kw.pop("fleet", None) or _fleet(tmp)
    st = tmp / "state"
    st.mkdir(exist_ok=True)
    return deps.read(str(h), str(f), str(st), runner=fake.run, get_json=fake.get_json, now=kw.pop("now", NOW), **kw)


def _rows(view):
    return {r["id"]: r for r in view["rows"]}


def test_versions_compare_as_numbers_never_as_text():
    assert deps.semver("v22.22.0") == (22, 22, 0) and deps.semver("Python 3.12.3") == (3, 12, 3)
    assert deps.semver("3.12.3-0ubuntu2.1") == (3, 12, 3) and deps.semver("2025.4.8") == (2025, 4, 8)
    assert deps.is_older("2.1.280", "2.1.336") and not deps.is_older("2.1.336", "2.1.280")
    assert deps.is_older("1.9.0", "1.10.0") and not deps.is_older("1.1.0", "1.1.0") and not deps.is_older(None, "1.0")
    assert deps.apt_policy("nodejs:\n  Installed: 22.22.0-1nodesource1\n  Candidate: 22.23.5-1nodesource1\n") == ("22.22.0", "22.23.5")
    assert deps.apt_policy("python3:\n  Installed: (none)\n  Candidate: 3.12.3-0ubuntu2.1\n") == (None, "3.12.3")


def test_the_rows_the_dev_decided_with_installed_latest_and_a_dot_each(tmp_path):
    view = _read(tmp_path, Fake())
    r = _rows(view)
    print(json.dumps([{k: x[k] for k in ("id", "group", "installed", "latest", "state")} for x in view["rows"]], indent=0))
    assert [x["id"] for x in view["rows"]] == ["claude-code", "claude-swap", "cc-mirror", "tweakcc", "node", "python",
                                              "mcp:github", "mcp:google-workspace", "mcp:playwright", "mcp:pst-search"]
    assert [x["label"] for x in view["rows"][:6]] == ["Claude Code", "claude-swap", "cc-mirror", "tweakcc", "Node.js", "Python"]
    assert {x["group"] for x in view["rows"][:4]} == {"tools"} and {r["node"]["group"], r["python"]["group"]} == {"runtimes"}
    assert (r["claude-code"]["installed"], r["claude-code"]["latest"], r["claude-code"]["state"]) == ("2.1.280", "2.1.336", "yellow")
    assert (r["claude-swap"]["installed"], r["claude-swap"]["latest"], r["claude-swap"]["state"]) == ("1.1.0", "1.4.0", "yellow")
    assert (r["cc-mirror"]["installed"], r["cc-mirror"]["state"]) == ("2.1.0", "yellow"), "the fleet runs cc-mirror pinned (cc-update.sh)"
    assert (r["tweakcc"]["installed"], r["tweakcc"]["state"]) == ("4.0.11", "green"), "the newest copy in the npx cache"
    assert (r["node"]["installed"], r["node"]["latest"], r["node"]["state"]) == ("22.22.0", "22.23.5", "yellow"), "apt's candidate"
    assert (r["python"]["installed"], r["python"]["latest"], r["python"]["state"]) == ("3.12.3", "3.12.3", "green")
    assert (r["mcp:playwright"]["installed"], r["mcp:playwright"]["latest"], r["mcp:playwright"]["state"]) == ("0.0.86", "0.0.90", "yellow")
    assert (r["mcp:google-workspace"]["installed"], r["mcp:google-workspace"]["state"]) == ("2.4.2", "green"), "the newest uvx copy"
    assert r["mcp:github"]["state"] == "green" and r["mcp:pst-search"]["state"] == "untracked"
    assert "local path" in r["mcp:pst-search"]["why"]
    blob = json.dumps(view)
    assert "SECRET" not in blob and "TOPSECRETARG" not in blob, "the live .mcp.json is read for its names only"


def test_yellow_names_the_latest_version_and_the_scheduled_review(tmp_path):
    r = _rows(_read(tmp_path, Fake()))
    print(r["claude-code"]["why"], "|", r["claude-swap"]["why"], "|", r["node"]["why"])
    assert "2.1.336" in r["claude-code"]["why"] and "review scheduled Wed 2026-12-09" in r["claude-code"]["why"]
    assert "CFG-1280" in r["claude-code"]["why"] and "pending-cc-cswap-update-2026-12-09.md" in r["claude-code"]["why"]
    assert "1.4.0" in r["claude-swap"]["why"] and "review scheduled Wed 2026-12-09" in r["claude-swap"]["why"]
    assert r["claude-code"]["review"] == {"date": "2026-12-09", "dow": "Wed", "items": "CFG-1280",
                                          "file": "docs/pending-cc-cswap-update-2026-12-09.md"}
    # the pending file's body mentions cc-mirror and tweakcc, but only its title and next step name what it reviews
    assert "review scheduled" not in r["cc-mirror"]["why"] and r["cc-mirror"]["review"] is None
    assert "22.23.5" in r["node"]["why"] and "review pending" in r["node"]["why"] and r["node"]["review"] is None


def test_no_scheduled_review_without_stage_scheduled(tmp_path):
    r = _rows(_read(tmp_path, Fake(), fleet=_fleet(tmp_path, stage="review")))
    assert r["claude-code"]["state"] == "yellow" and r["claude-code"]["review"] is None
    assert "review scheduled" not in r["claude-code"]["why"]


def test_red_below_the_last_known_good_or_when_the_check_failed(tmp_path):
    h = _home(tmp_path)
    _w(h / ".cache" / "cfg-agent-fleet" / "cc-install.snapshot", "version=2.1.300\n")
    r = _rows(_read(tmp_path, Fake(npm={"@anthropic-ai/claude-code": "2.1.336"}), home=h))
    print(r["claude-code"]["why"], "|", r["tweakcc"]["why"])
    assert r["claude-code"]["state"] == "red" and "below the fleet's last-known-good 2.1.300" in r["claude-code"]["why"]
    assert r["tweakcc"]["state"] == "red" and "check failed" in r["tweakcc"]["why"] and r["tweakcc"]["latest"] is None


def test_grey_when_not_on_this_machine(tmp_path):
    h = tmp_path / "bare"
    h.mkdir()
    r = _rows(_read(tmp_path, Fake(versions={}), home=h))
    print({k: (v["state"], v["why"]) for k, v in r.items()})
    assert {k: v["state"] for k, v in r.items()} == {k: "grey" for k in ("claude-code", "claude-swap", "cc-mirror", "tweakcc", "node", "python")}
    assert r["node"]["why"] == "Node.js: not on this machine"


def test_latest_comes_from_the_sessionstart_check_where_it_left_it_and_the_rest_once_a_day(tmp_path):
    h = _home(tmp_path)
    logs = h / ".claude" / "logs"
    _w(logs / "session-start-payload-notes.txt", "WARNING: x | Upstream dependency check: Claude Code update available: 2.1.280 → 2.1.334 (read changelog before updating) | y")
    os.utime(logs / "session-start-payload-notes.txt", (NOW - 3600, NOW - 3600))
    old = _w(logs / "session-start-payload-life.txt", "Upstream dependency check: Claude Code update available: 2.1.280 → 2.1.300 (read changelog)")
    os.utime(old, (NOW - 3 * 86400, NOW - 3 * 86400))
    fake = Fake()
    r = _rows(_read(tmp_path, fake, home=h))
    npm_views = [c[2] for c in fake.calls if c[:2] == ("npm", "view")]
    print("latest CC:", r["claude-code"]["latest"], r["claude-code"]["source"], "| npm view:", npm_views)
    assert r["claude-code"]["latest"] == "2.1.334" and r["claude-code"]["source"] == "SessionStart check"
    assert "@anthropic-ai/claude-code" not in npm_views, "the check had it: no second lookup"
    assert r["tweakcc"]["source"] == "registry"
    # the same day again: nothing fetched, the disk cache answers
    fake2 = Fake(npm={}, pypi={})
    r2 = _rows(_read(tmp_path, fake2, home=h, now=NOW + 3600))
    fetched = [c for c in fake2.calls if c[:2] == ("npm", "view") or c[0] == "GET"]
    print("second read, fetched:", fetched)
    assert fetched == [] and r2["tweakcc"]["latest"] == "4.0.11" and r2["claude-swap"]["latest"] == "1.4.0"
    # a day later the registries are asked again
    fake3 = Fake()
    _read(tmp_path, fake3, home=h, now=NOW + 86400 + 60)
    assert any(c[:2] == ("npm", "view") for c in fake3.calls)
    saved = json.loads((tmp_path / "state" / "deps-latest.json").read_text())
    assert saved["latest"]["npm:tweakcc"] == "4.0.11" and saved["at"] >= NOW + 86400


def test_a_fetch_where_every_lookup_failed_is_not_kept_for_the_day(tmp_path):
    h = _home(tmp_path)
    r = _rows(_read(tmp_path, Fake(npm={}, pypi={}, apt={}), home=h))
    assert r["tweakcc"]["state"] == "red"
    assert not (tmp_path / "state" / "deps-latest.json").exists() or json.loads((tmp_path / "state" / "deps-latest.json").read_text()).get("at") is None
    r2 = _rows(_read(tmp_path, Fake(), home=h, now=NOW + 600))
    print("after the network came back:", r2["tweakcc"]["state"], r2["tweakcc"]["latest"])
    assert r2["tweakcc"]["latest"] == "4.0.11" and r2["tweakcc"]["state"] == "green"


def test_runtimes_off_apt_use_the_latest_release_of_their_own_line(tmp_path):
    fake = Fake(apt={}, eol={"nodejs/22": "22.23.5", "python/3.12": "3.12.12"},
                versions={"node": "v22.22.0\n", "/usr/bin/python3": "Python 3.12.3\n"})
    r = _rows(_read(tmp_path, fake))
    print(r["node"]["latest"], r["python"]["latest"])
    assert (r["node"]["latest"], r["node"]["state"]) == ("22.23.5", "yellow")
    assert (r["python"]["latest"], r["python"]["state"]) == ("3.12.12", "yellow")


def test_the_settings_item_gets_the_worst_dot(tmp_path):
    view = _read(tmp_path, Fake())
    w = deps.worst(view)
    print(w)
    assert w["state"] == "yellow" and "Claude Code 2.1.280 → 2.1.336" in w["title"] and "claude-swap 1.1.0 → 1.4.0" in w["title"]
    view["rows"][3] = dict(view["rows"][3], state="red", why="tweakcc: the version check failed — latest unknown")
    assert deps.worst(view)["state"] == "red"
    calm = {"rows": [dict(x, state="green") for x in view["rows"][:4]] + [dict(view["rows"][-1], state="untracked"),
                                                                        dict(view["rows"][0], state="grey")]}
    assert deps.worst(calm) is None, "grey (absent) and untracked rows do not light the Settings item"
    assert deps.worst(None) is None


def test_mcp_rows_stay_in_the_list_and_do_not_light_the_settings_item():
    """Q-1286-DOTSCOPE (the DEV 2026-12-04): only fleet tools and runtimes light the top-row dot; an MCP server's newer
    version shows yellow in the list only — red or yellow, it never reaches the Settings item."""
    row = lambda i, g, st: {"id": i, "label": i, "group": g, "state": st, "installed": "1", "latest": "2", "why": f"{i} failed"}
    only_mcp = {"rows": [row("context7", "mcp", "yellow"), row("ris", "mcp", "red"), row("cc", "tools", "green")]}
    assert deps.worst(only_mcp) is None
    mixed = {"rows": [row("ris", "mcp", "red"), row("node", "runtimes", "yellow")]}
    w = deps.worst(mixed)
    assert w["state"] == "yellow" and "node" in w["title"] and "ris" not in w["title"]
