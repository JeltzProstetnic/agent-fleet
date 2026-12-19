#!/usr/bin/env python3
"""tui_probe.py — start a Claude Code binary under a pty in a throwaway home and read what it DRAWS (CFG-1542 S1; plan
docs/plans/2026-12-16-cfg1542-update-proof-answering.md §2 A3). A test oracle: reading a screen in a test is allowed;
ANSWERING by screen is what the fleet forbids (route A).

  tui_probe.py <binary> <scenario> [--timeout S] [--quiet S] [--keep] [--egress] [--fixture-dir DIR] [--template settings.json]
               [--seed-cmd CMD]
  tui_probe.py --scan <rendered screen file>        the anchors (and /context memory files) a rendered screen shows

--seed-cmd CMD runs CMD (sh -c, cwd = the project, env = HOME, CLAUDE_CONFIG_DIR, PATH, TMPDIR only) after the scenario is
seeded and before the binary starts; its output is reported as seed_cmd_output. With it the env-onboarding scenario
writes no answer of its own (CFG-1596: `python3 setup/scripts/cc-startup-offers.py ensure "$CLAUDE_CONFIG_DIR/.claude.json"`),
and the seeded-configdir-claudemd
scenario writes NO $CLAUDE_CONFIG_DIR/CLAUDE.md of its own — CMD provides it (CFG-1545: the fleet's own `ensure`, e.g.
`bash setup/scripts/cc-configdir-claudemd.sh ensure "$CLAUDE_CONFIG_DIR" 2.1.348`, so the file the binary reads is the one
the fleet writes, never a hand-written stand-in). A failing CMD is a probe error (exit 2).

Every start: a fresh temp base holding HOME, CLAUDE_CONFIG_DIR (<home>/.cc-mirror/mclaude/config, as the fleet's mirror),
TMPDIR and the project; the environment is built from scratch (never inherited — no credential of the caller can leak
in), with DISABLE_TELEMETRY=1, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1, DISABLE_AUTOUPDATER=1, COLUMNS=160, LINES=48,
TERM=xterm-256color, and — unless --egress — HTTP(S)_PROXY pointing at a dead loopback port, so the binary reaches
nothing (measured 2026-12-16 on 2.1.280 and 2.1.348: the seeded start, /login and /context all draw the same with and
without egress; only the first-run connectivity check after the theme picker needs the network). No credentials file is
written: with `hasCompletedOnboarding` seeded both binaries reach the trust dialog and then the prompt ("Not logged in ·
run /login") without one. The `env` switches of the fleet template (setup/config/settings.json, keys matching SWITCH_RE
only) are copied into the throwaway settings.json.

Scenarios (all seed the user-level onboarding — without it the theme picker, not trust, is what blocks):
  unseeded                 the project (its own git repo) has no .claude.json entry — the POSITIVE CONTROL: must draw trust
  seeded                   trust + hasClaudeMdExternalIncludes{Approved,WarningShown} in .claude.json (new-project.sh,
                           cswap-approvals.py), .claude/settings.local.json enableAllProjectMcpServers (the fleet's
                           per-project file), a project .mcp.json with one fake stdio server, CLAUDE.md, CLAUDE.local.md
  seeded-configdir-claudemd  seeded + $CLAUDE_CONFIG_DIR/CLAUDE.md = `@<home>/.claude/CLAUDE.md` + a home global with a
                           marker line (CFG-1545); after the prompt settles it types `/context all` and reads the
                           "Memory files" listing: global_claudemd_loaded = ~/.claude/CLAUDE.md is listed
  dialog-mcp               seeded without the MCP approval (captures the MCP dialog)
  dialog-imports           seeded without the imports keys, the project CLAUDE.md importing a file outside it
  dialog-login             seeded, then `/login` (the login selector)
  dialog-theme             nothing seeded at all (the first-run theme picker)
  dialog-nested-trust      unseeded, the project a plain folder inside a parent repo (2.1.348 draws the repository variant)
  worktree                 the project is a LINKED GIT WORKTREE (af's <home>/.afleet-worktrees/<name>-<stamp>) of a main
                           seeded as `seeded` seeds a project; the worktree path itself is seeded with nothing — no
                           .claude.json entry, no settings.local.json (CFG-1542 S5a: both binaries resolve the
                           worktree to its main for trust and for .claude/settings.local.json, measured 2026-12-16)
  worktree-nested          the same under <main>/.claude/worktrees/<name> (Claude Code's own EnterWorktree layout)
  worktree-untrusted       the worktree of an UNTRUSTED main — the POSITIVE CONTROL for worktree trust
  worktree-mcp-unapproved  the worktree of a trusted main without the MCP approval — the POSITIVE CONTROL for MCP
  mode-template            seeded + the fleet template's own permissions.defaultMode in the throwaway user settings
                           (CFG-1542 S5b, MG Q-1542-12 "Fleet setting wins"): the footer must name that mode
  mode-default             seeded + permissions.defaultMode "default" + hasSeenAutoDefaultNudge in .claude.json: the footer
                           must read manual mode on both binaries. 2.1.348 draws a one-time selector ("Make auto mode your
                           default permission mode?") for ANY non-auto user-settings mode until that key is set (measured
                           2026-12-16 for default, acceptEdits and plan; 2.1.280 carries the same selector behind the
                           remote flag tengu_maple_pier, off by default) — the fleet itself seeds the key nowhere yet
  dialog-auto-nudge        mode-default WITHOUT the nudge key (captures 2.1.348's selector; 2.1.280 draws the prompt)
  dialog-env-onboarding    seeded, auto mode, every eligibility condition of the auto-mode environment offer seeded
                           (OFFER_SEED, CFG-1596) and fake_anthropic.py on loopback as the API; types `go`, the fake
                           answers one text turn, and the offer "Teach auto mode about your environment?" is drawn
                           after it (both binaries, measured 2026-12-18) — the POSITIVE CONTROL
  env-onboarding           the same with the binary's own "Don't show again" answer (autoModeEnvSetup.dismissed) —
                           written by --seed-cmd when given (cc-contract.sh runs setup/scripts/cc-startup-offers.py):
                           the offer must NOT be drawn; turn_completed says the turn ended (else absence proves nothing)
  marketplace              seeded, NETWORK OPEN (CFG-1542 S5b, MG Q-1542-13 "Block it"): with the template's
                           CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL in the env block, plugins/marketplaces/
                           claude-plugins-official must NOT appear under the config dir within --clone-window seconds
                           (without the switch both binaries fetch it ~2 s after a trusted start, GCS first, and
                           .claude.json records officialMarketplaceAutoInstalled; with it .claude.json records
                           policy_blocked and nothing is fetched — measured 2026-12-16; a process env var or a seeded
                           policy_blocked in .claude.json block it too, the settings key blockedMarketplaces is a
                           managed-policy list of objects and a Settings Error dialog as a user setting)
  marketplace-unblocked    the same with the switch dropped from the env block — the POSITIVE CONTROL: the clone must
                           appear (no network in the box = ORACLE_LOST, never a pass)

Output: one JSON object — frames (the rendered screen at each settle point), screen (the last frame), anchors_seen (the
content anchors on frames[0], the startup screen), anchors_final, settled (every settle point went quiet within --quiet
seconds before --timeout), alive / exit_status, import_dialog (external-imports on the startup screen), memory_files
and global_claudemd_loaded (the configdir scenario), permission_mode (the footer's mode on the startup screen in
settings vocabulary: auto, default, plan, acceptEdits; "" without a mode row) with mode_row and seeded_mode (the
defaultMode the scenario wrote, else null), marketplace_clone / marketplace_state / clone_after_s (the marketplace
scenarios: the clone dir present, .claude.json's record — installed, policy_blocked, …, or "" — and the seconds until
the clone appeared), turn_completed (the env-onboarding scenarios: the fake's reply is on the last frame), elapsed, base
(with --keep). --fixture-dir writes the last frame as DIR/<fixture name>.txt with
the temp paths replaced by <base> / <home>. Exit 0 always when the probe ran (the verdict is cc-contract.sh's), 2 on
usage or a missing file. Renders with setup/scripts/lib-rs-screen.py `render`.
Tests: setup/tests/test-cc-contract-pty.sh.
"""
import argparse
import fcntl
import importlib.util
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

HERE = os.path.dirname(os.path.abspath(__file__))
RENDER_LIB = os.path.join(HERE, "..", "..", "scripts", "lib-rs-screen.py")
TEMPLATE = os.path.join(HERE, "..", "..", "config", "settings.json")
COLS, LINES = 160, 48
SWITCH_RE = re.compile(r"^(CLAUDE_CODE_(DISABLE|ENABLE)_[A-Z0-9_]+|DISABLE_[A-Z0-9_]+|ENABLE_[A-Z0-9_]+)$")
DEAD_PROXY = "http://127.0.0.1:9"
FAKE_SERVER = {"mcpServers": {"probe-fake": {"command": "/bin/cat", "args": []}}}
FAKE_SERVERS = {"mcpServers": {n: {"command": "/bin/cat", "args": []} for n in ("probe-fake-a", "probe-fake-b", "probe-fake-c")}}
# Content words only — never a key hint (2.1.341 lower-cased every hint). Captured from both binaries, 2026-12-16.
ANCHORS = (
    ("trust", re.compile(r"Is this a project you created or one you trust|Yes, I trust this folder")),
    ("worktree", re.compile(r"Yes, trust every listed worktree|Trust repo and home folder|Trust the whole repository|"
                            r"This folder is part of the repository at|worktree isolation")),
    ("mcp-server", re.compile(r"New MCP servers? found in this project|MCP servers? found in this project|Use this MCP server")),
    ("external-imports", re.compile(r"Allow external CLAUDE\.md file imports|Yes, allow external imports")),
    ("account", re.compile(r"the account that started it|different account|another account|Switch account")),
    ("remote-control", re.compile(r"Remote Control")),
    ("login", re.compile(r"Select login method|Claude account with subscription|Anthropic Console account")),
    ("theme", re.compile(r"Choose the text style that looks best with your terminal|Let's get started")),
    ("offline", re.compile(r"Unable to connect to Anthropic services")),
    ("auto-nudge", re.compile(r"Make auto mode your default permission mode|set auto mode as my default permission mode")),
    ("env-onboarding", re.compile(r"Teach auto mode about your environment\?|Auto mode works better when it knows your environment")),
)
PROMPT_ROW = re.compile(r"^❯\s*$")   # the empty input line: the prompt is up
MEMORY_HEAD = re.compile(r"^\s*Memory files")
MEMORY_ROW = re.compile(r"^\s*[├└]\s(.+: \S+ tokens?)\s*$")
# The footer row naming the permission mode, in settings vocabulary (both binaries, captured 2026-12-16): "auto mode on",
# "manual mode on" (= default), "plan mode on", "accept edits on".
MODE_ROW = re.compile(r"(?:^|\s)(auto mode|manual mode|plan mode|accept edits) on\b")
MODE_NAMES = {"auto mode": "auto", "manual mode": "default", "plan mode": "plan", "accept edits": "acceptEdits"}
MODE_SCENARIOS = ("mode-template", "mode-default", "dialog-auto-nudge")
EGRESS_SCENARIOS = ("marketplace", "marketplace-unblocked")   # run with the network open whatever --egress says
MARKETPLACE_SWITCH = "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL"
MARKETPLACE_DIR = ("plugins", "marketplaces", "claude-plugins-official")
NUDGE_KEY = "hasSeenAutoDefaultNudge"
# CFG-1596: the auto-mode environment offer ("Teach auto mode about your environment?"), drawn after a turn ends. What makes
# a start eligible, read from 2.1.280's source and measured on 2.1.348 (2026-12-18): auto mode; the remote flag
# tengu_auto_mode_config.envOnboarding (in the box: .claude.json's GrowthBook disk cache, read with telemetry off only under
# GB_CACHE_SWITCH); numStartups >= 5; hasSeenAutoModeEntryWarning; autoModeEnvSetup.denials >= 5 (the classifier's denial
# count); no autoMode.environment in settings; and no answer: autoModeEnvSetup.dismissed true ("Don't show again"), or a
# dismissedAt younger than 7 days ("Not now"). The turn needs a model: fake_anthropic.py on loopback plays one text turn.
OFFER_SCENARIOS = ("dialog-env-onboarding", "env-onboarding")
OFFER_SEED = {"numStartups": 6, "hasSeenAutoModeEntryWarning": True, "autoModeEnvSetup": {"denials": 5},
              "cachedGrowthBookFeatures": {"tengu_auto_mode_config": {"envOnboarding": True}}}
OFFER_ANSWER = {"dismissed": True}   # what the binary writes for "Don't show again" (measured on 2.1.348)
GB_CACHE_SWITCH = "CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF"
OFFER_TURN_MARKER = "PROBE_TURN_DONE"
OFFER_TURNS = {"turns": [{"content": [{"type": "text", "text": OFFER_TURN_MARKER}], "stop_reason": "end_turn"}],
               "main_tool": "Bash"}
FIXTURE_NAME = {"unseeded": "trust", "seeded": "prompt", "seeded-configdir-claudemd": "context", "dialog-mcp": "mcp-server",
                "dialog-mcp-many": "mcp-checklist",
                "dialog-imports": "external-imports", "dialog-login": "login", "dialog-theme": "theme",
                "dialog-nested-trust": "nested-trust", "worktree": "worktree-prompt", "worktree-nested": "worktree-nested-prompt",
                "worktree-untrusted": "worktree-trust", "worktree-mcp-unapproved": "worktree-mcp-server",
                "mode-template": "mode-template", "mode-default": "mode-default", "dialog-auto-nudge": "auto-nudge",
                "marketplace": "marketplace", "marketplace-unblocked": "marketplace-unblocked",
                "dialog-env-onboarding": "env-onboarding", "env-onboarding": "env-onboarding-answered"}
WT_NAME = "proj-20260101-000000"   # af names a worktree <project>-<timestamp>; fixed here so the fixtures stay stable
APPROVED = {"hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
            "hasClaudeMdExternalIncludesWarningShown": True}


def load_render():
    spec = importlib.util.spec_from_file_location("rs_screen", RENDER_LIB)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.render


def load_fake():
    """fake_anthropic.py (beside this file) as a module: the env-onboarding scenarios need one model turn."""
    spec = importlib.util.spec_from_file_location("fake_anthropic", os.path.join(HERE, "fake_anthropic.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def offer_env(base_url):
    """The env an env-onboarding scenario adds: the fake as the API (a dead proxy stays on for everything else) and the
    switch that lets the binary read the remote flag from its GrowthBook disk cache with telemetry off."""
    return {"ANTHROPIC_BASE_URL": base_url, "ANTHROPIC_AUTH_TOKEN": "fake", "NO_PROXY": "127.0.0.1,localhost",
            GB_CACHE_SWITCH: "1"}


def scan(rows):
    """The content anchors on a rendered screen (list, in ANCHORS order, `prompt` last when the input line is up)."""
    text = "\n".join(rows)
    seen = [name for name, pat in ANCHORS if pat.search(text)]
    if any(PROMPT_ROW.match(r) for r in rows):
        seen.append("prompt")
    return seen


def permission_mode(rows):
    """(mode in settings vocabulary, the footer row) from the lowest row naming a mode; ("", "") without one."""
    for r in reversed(rows):
        m = MODE_ROW.search(r)
        if m:
            return MODE_NAMES[m.group(1)], r.strip()
    return "", ""


def memory_files(rows):
    """The `/context all` "Memory files" listing: each `├/└ <path>: <n> tokens` row under the heading, else []."""
    out, inside = [], False
    for r in rows:
        if MEMORY_HEAD.match(r):
            inside = True
            continue
        if inside:
            m = MEMORY_ROW.match(r)
            if not m:
                if out or r.strip():
                    break
                continue
            out.append(m.group(1))
    return out


def template_env(path):
    """The fleet template's env switches (SWITCH_RE keys only, values as given); {} without the file."""
    try:
        with open(path) as f:
            env = json.load(f).get("env", {})
    except (OSError, ValueError):
        return {}
    return {k: str(v) for k, v in env.items() if SWITCH_RE.match(k)}


def template_mode(path):
    """The fleet template's permissions.defaultMode; None without the file or the key."""
    try:
        with open(path) as f:
            return json.load(f).get("permissions", {}).get("defaultMode")
    except (OSError, ValueError, AttributeError):
        return None


def seeded_mode(cfg):
    """The permissions.defaultMode the throwaway user settings carry; None without one."""
    return template_mode(os.path.join(cfg, "settings.json"))


def marketplace_state(cfg):
    """.claude.json's record of the official-marketplace auto-install: installed, a fail reason (policy_blocked, …),
    attempted, or "" when the binary has not decided yet."""
    try:
        with open(os.path.join(cfg, ".claude.json")) as f:
            user = json.load(f)
    except (OSError, ValueError):
        return ""
    if user.get("officialMarketplaceAutoInstalled"):
        return "installed"
    if user.get("officialMarketplaceAutoInstallAttempted"):
        return user.get("officialMarketplaceAutoInstallFailReason") or "attempted"
    return ""


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, indent=1)


def write_text(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def seed(base, scenario, template, own_seed=True):
    """Lay out home, config dir and project for the scenario; returns (home, cfg, project dir). own_seed=False (a
    --seed-cmd provides it): seeded-configdir-claudemd writes no config-dir CLAUDE.md, env-onboarding no answer."""
    home = os.path.join(base, "home")
    cfg = os.path.join(home, ".cc-mirror", "mclaude", "config")
    proj = os.path.join(base, "proj")
    os.makedirs(cfg); os.makedirs(os.path.join(base, "tmp"))
    if scenario == "dialog-nested-trust":
        repo = os.path.join(base, "repo")
        subprocess.run(["git", "init", "-q", repo], check=True)
        proj = os.path.join(repo, "proj")
    os.makedirs(proj, exist_ok=True)
    write_text(os.path.join(proj, "README.md"), "probe project\n")
    if scenario == "dialog-theme":
        return home, cfg, proj
    if scenario != "dialog-nested-trust":
        subprocess.run(["git", "init", "-q", proj], check=True)
    user = {"numStartups": 2, "hasCompletedOnboarding": True, "theme": "dark", "projects": {}}
    env = template_env(template)
    if env:
        write_json(os.path.join(cfg, "settings.json"), {"env": env})
    if scenario.startswith("worktree"):
        return home, cfg, seed_worktree(home, cfg, proj, scenario, user)
    if scenario in ("unseeded", "dialog-nested-trust"):
        write_json(os.path.join(cfg, ".claude.json"), user)
        return home, cfg, proj
    entry = {"hasTrustDialogAccepted": True}
    if scenario != "dialog-imports":
        entry.update({"hasClaudeMdExternalIncludesApproved": True, "hasClaudeMdExternalIncludesWarningShown": True})
    user["projects"][proj] = entry
    if scenario == "mode-default":
        user[NUDGE_KEY] = True
    if scenario in OFFER_SCENARIOS:
        user.update(json.loads(json.dumps(OFFER_SEED)))
        if scenario == "env-onboarding" and own_seed:
            user["autoModeEnvSetup"].update(OFFER_ANSWER)
    write_json(os.path.join(cfg, ".claude.json"), user)
    seed_project(base, home, cfg, proj, scenario, own_seed)
    seed_settings(cfg, scenario, env, template)
    return home, cfg, proj


def seed_settings(cfg, scenario, env, template):
    """The throwaway user settings.json beyond the template's env switches: a permissions.defaultMode for the mode
    scenarios (the template's own for mode-template, `default` for the others, `auto` for the env-onboarding
    scenarios); marketplace-unblocked drops the
    marketplace switch from the env block (the control must be free to clone)."""
    path = os.path.join(cfg, "settings.json")
    if scenario in OFFER_SCENARIOS:   # the offer exists in auto mode only, whatever the template says
        write_json(path, {"env": env, "permissions": {"defaultMode": "auto"}})
    elif scenario in MODE_SCENARIOS:
        mode = template_mode(template) if scenario == "mode-template" else "default"
        data = {"env": env}
        if mode is not None:
            data["permissions"] = {"defaultMode": mode}
        write_json(path, data)
    elif scenario == "marketplace-unblocked":
        write_json(path, {"env": {k: v for k, v in env.items() if k != MARKETPLACE_SWITCH}})


def seed_project(base, home, cfg, proj, scenario, own_seed=True):
    """The seeded project's files: .mcp.json, the MCP approval, CLAUDE.md, CLAUDE.local.md, and the scenario's extras."""
    write_json(os.path.join(proj, ".mcp.json"), FAKE_SERVERS if scenario == "dialog-mcp-many" else FAKE_SERVER)
    if scenario not in ("dialog-mcp", "dialog-mcp-many"):
        write_json(os.path.join(proj, ".claude", "settings.local.json"), {"enableAllProjectMcpServers": True})
    write_text(os.path.join(proj, "CLAUDE.local.md"), "# local\n\nPROBE_LOCAL_MARKER_LINE\n")
    if scenario == "dialog-imports":
        write_text(os.path.join(base, "outside.md"), "PROBE_OUTSIDE_MARKER_LINE\n")
        write_text(os.path.join(proj, "CLAUDE.md"), "# project\n\n@%s/outside.md\n" % base)
    else:
        write_text(os.path.join(proj, "CLAUDE.md"), "# project\n\nPROBE_PROJECT_MARKER_LINE\n")
    if scenario == "seeded-configdir-claudemd":
        write_text(os.path.join(home, ".claude", "CLAUDE.md"), "# global\n\nPROBE_GLOBAL_MARKER_LINE\n")
        if own_seed:
            write_text(os.path.join(cfg, "CLAUDE.md"), "@%s/.claude/CLAUDE.md\n" % home)


def seed_worktree(home, cfg, main, scenario, user):
    """The project is a LINKED GIT WORKTREE of `main` (CFG-1542 S5a): af's layout <home>/.afleet-worktrees/<name>-<stamp>,
    or for worktree-nested Claude Code's own <main>/.claude/worktrees/<name>. Only the MAIN is seeded, as `seeded` seeds a
    project (trust + imports in .claude.json, .mcp.json and CLAUDE.md committed, the MCP approval in its gitignored
    .claude/settings.local.json); the worktree gets what `git worktree add` leaves — no .claude.json entry, no
    settings.local.json. worktree-untrusted leaves the main untrusted (control: trust must be drawn);
    worktree-mcp-unapproved leaves the main without the MCP approval (control: the MCP dialog must be drawn).
    Returns the worktree path — the probe's cwd."""
    write_json(os.path.join(main, ".mcp.json"), FAKE_SERVER)
    write_text(os.path.join(main, "CLAUDE.md"), "# project\n\nPROBE_PROJECT_MARKER_LINE\n")
    write_text(os.path.join(main, ".gitignore"), ".claude/settings.local.json\n.claude/worktrees/\n")
    git = ["git", "-C", main, "-c", "user.name=probe", "-c", "user.email=probe@localhost"]
    subprocess.run(git + ["add", "-A"], check=True)
    subprocess.run(git + ["commit", "-q", "-m", "probe"], check=True)
    if scenario != "worktree-mcp-unapproved":
        write_json(os.path.join(main, ".claude", "settings.local.json"), {"enableAllProjectMcpServers": True})
    if scenario != "worktree-untrusted":
        user["projects"][main] = dict(APPROVED)
    write_json(os.path.join(cfg, ".claude.json"), user)
    if scenario == "worktree-nested":
        wt = os.path.join(main, ".claude", "worktrees", "probe")
    else:
        wt = os.path.join(home, ".afleet-worktrees", WT_NAME)
    os.makedirs(os.path.dirname(wt), exist_ok=True)
    subprocess.run(git + ["worktree", "add", "-q", "-b", "probe-worktree", wt, "HEAD"], check=True)
    return wt


def run_seed_cmd(cmd, home, cfg, proj):
    """--seed-cmd: run `cmd` in the seeded layout (sh -c, cwd = project, a minimal env); returns its combined output.
    Raises SystemExit(2) when it fails — a seeding step that did not happen makes every later verdict meaningless."""
    env = {"HOME": home, "CLAUDE_CONFIG_DIR": cfg, "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
           "TMPDIR": os.path.join(os.path.dirname(home), "tmp")}
    r = subprocess.run(["sh", "-c", cmd], cwd=proj, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        sys.stderr.write("tui_probe: --seed-cmd exited %d: %s\n" % (r.returncode, r.stdout.strip()[:500]))
        raise SystemExit(2)
    return r.stdout


def build_env(home, cfg, egress):
    env = {"HOME": home, "CLAUDE_CONFIG_DIR": cfg, "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
           "TERM": "xterm-256color", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "COLUMNS": str(COLS), "LINES": str(LINES),
           "TMPDIR": os.path.join(os.path.dirname(home), "tmp"), "DISABLE_TELEMETRY": "1",
           "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1"}
    if not egress:
        for k in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"):
            env[k] = DEAD_PROXY
        env["NO_PROXY"] = ""
    return env


class Session:
    """The binary under a pty: capture until the screen settles, type, and end it (process group + children)."""

    def __init__(self, binary, cwd, env, args=()):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(cwd)
            os.execve(binary, [binary, *args], env)   # args: e.g. ["--model", id] (realsmoke_probe.py)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", LINES, COLS, 0, 0))
        self.raw, self.eof, self.t0 = bytearray(), False, time.time()

    def settle(self, quiet, timeout):
        """Read until `quiet` seconds pass without output (after any output), the child closes, or `timeout` runs out."""
        start = last = time.time()
        got = False
        while time.time() - start < timeout and not self.eof:
            if got and time.time() - last >= quiet:
                return True
            r, _, _ = select.select([self.fd], [], [], 0.1)
            if not r:
                continue
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                self.eof = True
                break
            self.raw += chunk
            got, last = True, time.time()
        return self.eof and got

    def type(self, text, enter=True):
        os.write(self.fd, text.encode())
        if enter:
            time.sleep(0.3)
            os.write(self.fd, b"\r")

    def end(self):
        """(alive, exit_status): kill the process group and every child still around, reap, close the pty."""
        alive, status = False, None
        try:
            pid, st = os.waitpid(self.pid, os.WNOHANG)
            alive = pid == 0
            if not alive:
                status = os.waitstatus_to_exitcode(st)
        except ChildProcessError:
            pass
        for p in [self.pid] + children_of(self.pid):
            try:
                os.killpg(os.getpgid(p), signal.SIGKILL)
            except OSError:
                try:
                    os.kill(p, signal.SIGKILL)
                except OSError:
                    pass
        if alive:
            try:
                os.waitpid(self.pid, 0)
            except ChildProcessError:
                pass
        os.close(self.fd)
        return alive, status


def children_of(pid):
    """Every descendant pid of `pid` (via /proc), deepest first."""
    kids = {}
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % d) as f:
                ppid = int(f.read().rsplit(")", 1)[1].split()[1])
        except (OSError, ValueError, IndexError):
            continue
        kids.setdefault(ppid, []).append(int(d))
    out, todo = [], [pid]
    while todo:
        p = todo.pop()
        for k in kids.get(p, []):
            out.append(k); todo.append(k)
    return list(reversed(out))


def watch_marketplace(sess, cfg, window):
    """Poll for the official-marketplace clone under the config dir until `window` seconds after the start, draining the
    pty meanwhile. Stops early when the clone appears, or two seconds after .claude.json records a decision that is not
    an install (policy_blocked: the binary never fetches after it). Returns {"clone", "state", "after_s"}."""
    mkt = os.path.join(cfg, *MARKETPLACE_DIR)
    deadline, grace, after = sess.t0 + window, None, None
    while time.time() < deadline and not sess.eof:
        if os.path.isdir(mkt):
            after = round(time.time() - sess.t0, 1)
            break
        state = marketplace_state(cfg)
        if state and state != "installed":
            grace = grace or time.time() + 2.0
            if time.time() >= grace:
                break
        sess.settle(0.5, 1.0)
    return {"clone": os.path.isdir(mkt), "state": marketplace_state(cfg), "after_s": after}


def run_scenario(binary, scenario, args):
    render = load_render()
    base = tempfile.mkdtemp(prefix="tui-probe-")
    home, cfg, proj = seed(base, scenario, args.template, own_seed=not args.seed_cmd)
    seed_out = run_seed_cmd(args.seed_cmd, home, cfg, proj) if args.seed_cmd else None
    env, server = build_env(home, cfg, args.egress or scenario in EGRESS_SCENARIOS), None
    if scenario in OFFER_SCENARIOS:
        server, url = load_fake().start_in_thread(OFFER_TURNS, os.path.join(base, "rec"))
        env.update(offer_env(url))
    sess = Session(binary, proj, env)
    frames, settled = [], []
    settled.append(sess.settle(args.quiet, args.timeout))
    frames.append(render(sess.raw.decode("utf-8", "replace"), COLS))
    market = watch_marketplace(sess, cfg, args.clone_window) if scenario in EGRESS_SCENARIOS else None
    typed = {"seeded-configdir-claudemd": "/context all", "dialog-login": "/login"}.get(scenario)
    typed = "go" if scenario in OFFER_SCENARIOS else typed
    if typed and not sess.eof:
        sess.type(typed)
        settled.append(sess.settle(args.quiet, args.timeout))
        frames.append(render(sess.raw.decode("utf-8", "replace"), COLS))
    alive, status = sess.end()
    if server is not None:
        server.shutdown()
    result = report(binary, scenario, frames, settled, alive, status, time.time() - sess.t0)
    if scenario in OFFER_SCENARIOS:   # the offer comes after the turn: the turn must have ended for its absence to count
        result["turn_completed"] = len(frames) > 1 and any(OFFER_TURN_MARKER in r for r in frames[-1])
    result["seeded_mode"] = seeded_mode(cfg)
    if market is not None:
        result.update({"marketplace_clone": market["clone"], "marketplace_state": market["state"],
                       "clone_after_s": market["after_s"]})
    if seed_out is not None:
        result["seed_cmd_output"] = seed_out
    if args.fixture_dir:
        result["fixture"] = write_fixture(args.fixture_dir, scenario, frames[-1], base, home)
    if args.keep:
        result["base"] = base
    else:
        subprocess.run(["rm", "-rf", base], check=False)
    return result


def report(binary, scenario, frames, settled, alive, status, elapsed):
    first, last = frames[0], frames[-1]
    anchors = scan(first)
    mem = memory_files(last) if scenario == "seeded-configdir-claudemd" else None
    mode, mode_row = permission_mode(first)
    return {"binary": binary, "scenario": scenario, "frames": ["\n".join(f) for f in frames], "screen": "\n".join(last),
            "anchors_seen": anchors, "anchors_final": scan(last), "settled": all(settled), "alive": alive,
            "exit_status": status, "import_dialog": "external-imports" in anchors, "memory_files": mem,
            "global_claudemd_loaded": (any("/.claude/CLAUDE.md" in m for m in mem) if mem is not None else None),
            "permission_mode": mode, "mode_row": mode_row, "elapsed": round(elapsed, 1), "cols": COLS, "lines": LINES}


def write_fixture(fixture_dir, scenario, rows, base, home):
    """DIR/<name>.txt: the frame with the temp paths replaced (<home> before <base>, home lies under base)."""
    text = "\n".join(rows).rstrip("\n")
    text = text.replace(home, "<home>").replace(base, "<base>")
    path = os.path.join(fixture_dir, FIXTURE_NAME.get(scenario, scenario) + ".txt")
    write_text(path, text + "\n")
    return path


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0], add_help=True)
    ap.add_argument("binary", nargs="?")
    ap.add_argument("scenario", nargs="?", choices=sorted(FIXTURE_NAME))
    ap.add_argument("--scan", metavar="SCREEN", help="print the anchors a rendered screen file shows and exit")
    ap.add_argument("--timeout", type=float, default=30.0)
    ap.add_argument("--quiet", type=float, default=2.0)
    ap.add_argument("--keep", action="store_true", help="leave the temp base in place (its path in `base`)")
    ap.add_argument("--egress", action="store_true", help="do not block the network (default: dead proxy; the marketplace "
                    "scenarios always run with it)")
    ap.add_argument("--clone-window", type=float, default=20.0, metavar="S", help="marketplace scenarios: seconds after the "
                    "start within which the official-marketplace clone must (control) / must not (gate) appear; the clone "
                    "took ~2 s on both binaries 2026-12-16")
    ap.add_argument("--fixture-dir", help="also write the last frame as DIR/<fixture>.txt with placeholder paths")
    ap.add_argument("--template", default=TEMPLATE, help="settings.json whose env switches are copied in")
    ap.add_argument("--seed-cmd", metavar="CMD", help="run CMD after seeding, before the binary starts (sh -c, cwd = project, "
                    "env HOME/CLAUDE_CONFIG_DIR/PATH/TMPDIR); the configdir scenario then writes no CLAUDE.md of its own")
    args = ap.parse_args(argv[1:])
    if args.scan:
        if not os.path.isfile(args.scan):
            sys.stderr.write("tui_probe: no such screen file: %s\n" % args.scan)
            return 2
        with open(args.scan, encoding="utf-8", errors="replace") as f:
            rows = f.read().split("\n")
        mode, mode_row = permission_mode(rows)
        print(json.dumps({"anchors_seen": scan(rows), "memory_files": memory_files(rows), "permission_mode": mode,
                          "mode_row": mode_row}))
        return 0
    if not args.binary or not args.scenario:
        ap.print_usage(sys.stderr)
        return 2
    if not (os.path.isfile(args.binary) and os.access(args.binary, os.X_OK)):
        sys.stderr.write("tui_probe: binary not found or not executable: %s\n" % args.binary)
        return 2
    print(json.dumps(run_scenario(args.binary, args.scenario, args)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
