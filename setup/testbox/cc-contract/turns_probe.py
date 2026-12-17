#!/usr/bin/env python3
"""turns_probe.py — one scripted model turn through a REAL Claude Code binary, the fleet's AskUserQuestion hold slot and
back (CFG-1542 S3; plan docs/plans/2026-12-16-cfg1542-update-proof-answering.md §2(b)). No model: fake_anthropic.py
on loopback plays the assistant turns; the binary runs interactively under a pty (tui_probe.py's Session — `claude -p`
carries no AskUserQuestion on 2.1.280 or 2.1.348, measured 2026-12-16: the tool is absent from the tools list in print
mode, SDK-host protocol included) in a throwaway home whose settings.json registers the template's PreToolUse hooks for
AskUserQuestion exactly as setup/config/settings.json does (`bash ~/.claude/hooks/safe-run.sh afd-ask.sh`), with
~/.claude/hooks a symlink to this tree's global/hooks/. The answer goes into the slot as DATA through the AFOS code
(prototypes/aos-shell/tools/askslot_cli.py → aos/askslot.py AskSlots.answer), never a key press. A test oracle: it reads
the screen to see whether Claude Code drew its own picker; it never answers by screen.

  turns_probe.py <binary> <scenario.json> [--timeout S] [--quiet S] [--keep] [--hooks-dir DIR] [--template settings.json]

Scenario JSON: {"name", "prompt": <typed at the prompt>, "afos": true|false (the AFOS heartbeat + the ask-hold switch:
true = the hook holds the question for AFOS), "slot": {"answers": [{"picks": [...], "text": ""} per question]} |
{"decline": true} | {"chat": "..."} | null (written into the slot once it appears; null = nobody answers), "turns":
[fake_anthropic.py turns], "expect": {"picker": bool, "tool_result": "answers"|"deny"|"none"} (read by cc-contract.sh
turns, not here)}. CFG-1542 S4 — a PERMISSION scenario: "event": "PermissionRequest" installs the template's PermissionRequest
hooks (afd-permission.sh) instead of the AskUserQuestion ones, "main_tool": "Bash" tells the fake's main loop, "settings"
puts the binary in `default` mode (measured 2026-12-17: both binaries draw their own console dialog WHILE the hook holds, so
`expect.picker` is true for a held permission — the dialog is the "picker" here, anchored on "Do you want to proceed?"), the
slot is <sid>.perm.json, "slot": {"permission": {"allow": true [, "always": true]} | {"deny": true, "text": "…"}} is written
through askslot_cli.py --permission, and "expect.tool_result" is "allow" (the tool ran: a tool_result that is no error) or
"deny" (is_error with the hook's message).

Env of the binary, built from scratch (no credential of the caller can leak in): ANTHROPIC_BASE_URL = the fake,
ANTHROPIC_AUTH_TOKEN=fake, no ANTHROPIC_API_KEY (as setup/scripts/afleet-local-model.sh), HTTP(S)_PROXY a dead loopback
port with NO_PROXY=127.0.0.1,localhost — the binary reaches the fake and nothing else (both binaries honour NO_PROXY),
AFD_MSG_DIR under the temp base (the slot dir), DISABLE_TELEMETRY, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC,
DISABLE_AUTOUPDATER, plus the template's env switches.

Output: one JSON object — prompt_reached, slot_seen, slot (the held question as the hook published it), slot_answer (the
askslot_cli result), main_requests / side_requests / other_paths (what the binary sent the fake), tool_use_id,
tool_result {text, is_error} from the request after the tool_use (null when none came), expected (what
lib-afd-askslot.sh produces for the slot answer: {"kind": "answers", "answers": {q: a}} | {"kind": "deny", "reason"} |
{"kind": "none"}, computed with the lib itself), picker_drawn + picker_anchors (Claude Code's own picker on any frame
after the prompt), frames, screen, alive / exit_status, elapsed, base (--keep). Exit 0 when the probe ran (the verdict is
cc-contract.sh's), 2 on usage, a missing file or a fake that did not start. Tests: setup/tests/test-cc-contract-turns.sh.
"""
import argparse
import importlib.util
import json
import os
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TREE = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
HOOKS_DIR = os.path.join(TREE, "global", "hooks")
ASKSLOT_CLI = os.path.join(TREE, "prototypes", "aos-shell", "tools", "askslot_cli.py")
SLOT_LIB = os.path.join(HOOKS_DIR, "lib-afd-askslot.sh")
PERM_LIB = os.path.join(HOOKS_DIR, "lib-afd-permslot.sh")
# Claude Code's own AskUserQuestion picker, content words only (never a key hint): 2.1.280 draws "Type something." /
# "Type something" (multiSelect) and a "Chat about this" option; 2.1.348 draws "Type something else" (its __other__ row).
# A permission scenario's "picker" is the console permission dialog (both binaries draw it while the hook holds, S4).
PICKER = (("type-something", re.compile(r"Type something")), ("chat-about", re.compile(r"Chat about this")),
          ("proceed", re.compile(r"Do you want to proceed\?")))
KEYS = {"down": "\x1b[B", "up": "\x1b[A", "space": " ", "enter": "\r", "tab": "\t", "esc": "\x1b"}   # press_keys (captures)


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tui = load("tui_probe", os.path.join(HERE, "tui_probe.py"))
fake = load("fake_anthropic", os.path.join(HERE, "fake_anthropic.py"))


def template_hooks(path, matcher="AskUserQuestion", event="PreToolUse"):
    """The template's `event` entries whose matcher is exactly `matcher` (None: every entry), verbatim (command, timeout)."""
    try:
        with open(path) as f:
            hooks = json.load(f).get("hooks", {}).get(event, [])
    except (OSError, ValueError):
        return []
    return [e for e in hooks if isinstance(e, dict) and (matcher is None or e.get("matcher") == matcher)]


def is_permission(scenario):
    return scenario.get("event") == "PermissionRequest"


def seed(base, scenario, template, hooks_dir):
    """Home, config dir, project and slot dir for the scenario; returns (home, cfg, proj, msg_dir)."""
    home = os.path.join(base, "home")
    cfg = os.path.join(home, ".cc-mirror", "mclaude", "config")
    proj = os.path.join(base, "proj")
    msg_dir = os.path.join(base, "afd-msgs")
    os.makedirs(cfg); os.makedirs(proj); os.makedirs(os.path.join(base, "tmp")); os.makedirs(os.path.join(msg_dir, ".ask"))
    subprocess.run(["git", "init", "-q", proj], check=True)
    tui.write_text(os.path.join(proj, "CLAUDE.md"), "# project\n\nTURNS_PROBE_PROJECT_MARKER\n")
    user = {"numStartups": 2, "hasCompletedOnboarding": True, "theme": "dark",
            "projects": {proj: {"hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
                                "hasClaudeMdExternalIncludesWarningShown": True}}}
    user.update(scenario.get("claude_json") or {})   # S6 captures: e.g. hasSeenAutoDefaultNudge for a non-auto mode
    tui.write_json(os.path.join(cfg, ".claude.json"), user)
    tui.write_json(os.path.join(proj, ".claude", "settings.local.json"), {"enableAllProjectMcpServers": True})
    if is_permission(scenario):   # S4: the template's PermissionRequest hooks (afd-permission.sh), verbatim
        settings = {"env": tui.template_env(template), "hooks": {"PermissionRequest": template_hooks(template, None, "PermissionRequest")}}
    else:
        settings = {"env": tui.template_env(template), "hooks": {"PreToolUse": template_hooks(template)}}
    settings.update(scenario.get("settings") or {})   # S6 captures: e.g. permissions.defaultMode for a permission prompt
    tui.write_json(os.path.join(cfg, "settings.json"), settings)
    os.makedirs(os.path.join(home, ".claude"))
    os.symlink(hooks_dir, os.path.join(home, ".claude", "hooks"))
    if scenario.get("afos"):
        tui.write_text(os.path.join(home, ".config", "afos", "ask-hold" if not is_permission(scenario) else "perm-hold"), "")   # the hold switches (default OFF)
        beat(msg_dir)
    return home, cfg, proj, msg_dir


def beat(msg_dir):
    """The AFOS heartbeat (aos/askslot.py AskSlots.beat): touch .ask/.afos."""
    f = os.path.join(msg_dir, ".ask", ".afos")
    with open(f, "a"):
        pass
    os.utime(f, None)


def build_env(home, cfg, base_url, msg_dir):
    env = tui.build_env(home, cfg, egress=False)
    env.update({"ANTHROPIC_BASE_URL": base_url, "ANTHROPIC_AUTH_TOKEN": "fake", "NO_PROXY": "127.0.0.1,localhost",
                "AFD_MSG_DIR": msg_dir, "AFD_ASK_POLL": "0.3"})
    env.pop("ANTHROPIC_API_KEY", None)
    return env


def slot_file(msg_dir, permission=False):
    """The held question's file (<sid>.json in the slot dir) — or, for a permission scenario, <sid>.perm.json — or None."""
    d = os.path.join(msg_dir, ".ask")
    for name in sorted(os.listdir(d)):
        if name.startswith("."):
            continue
        if permission and name.endswith(".perm.json"):
            return os.path.join(d, name)
        if not permission and name.endswith(".json") and not name.endswith(".perm.json"):
            return os.path.join(d, name)
    return None


def perm_card_id(slot):
    """aos/permslot.PermSlots.card_id: the id the permission card and perm.answer name."""
    return "perm-" + str(slot.get("sid", "")) + "-" + str(slot.get("prompt_id") or slot.get("at") or "")


def answer_slot(msg_dir, slot, body, permission=False):
    """Write the scenario's answer through the AFOS code (askslot_cli.py --answer, or --permission for a permission slot);
    returns its JSON result."""
    if permission:
        payload = {"sid": slot["sid"], "id": perm_card_id(slot), "permission": body["permission"]}
        verb = "--permission"
    else:
        payload = dict(body, sid=slot["sid"], id=slot.get("tool_use_id") or "held-" + slot["sid"])
        verb = "--answer"
    r = subprocess.run([sys.executable, ASKSLOT_CLI, verb, "--dir", os.path.join(msg_dir, ".ask"), "--wait", "15"],
                       input=json.dumps(payload), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                       env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/")})
    try:
        out = json.loads(r.stdout)
    except ValueError:
        out = {"ok": False, "error": "askslot_cli printed no JSON: %s %s" % (r.stdout.strip(), r.stderr.strip())}
    out["exit"] = r.returncode
    return out


def expected_perm(slot, body):
    """What lib-afd-permslot.sh itself produces for a permission answer: {"kind": "allow"[, "updatedPermissions"]} | {"kind": "deny", "message"}."""
    p = body.get("permission") or {}
    rec = {"kind": "allow", "always": bool(p.get("always"))} if p.get("allow") else {"kind": "deny", "text": p.get("text", "")}
    rec["via"] = "afos"
    hook_input = json.dumps({"tool_name": slot.get("tool_name"), "tool_input": slot.get("tool_input") or {},
                             "permission_suggestions": slot.get("permission_suggestions") or []})
    r = subprocess.run(["bash", "-c", 'source "$1" && afd_permslot_output "$2" "$3"', "x", PERM_LIB, hook_input, json.dumps(rec)],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                       env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/")})
    try:
        dec = json.loads(r.stdout)["hookSpecificOutput"]["decision"]
    except (ValueError, KeyError):
        return {"kind": "error", "error": "the lib printed no decision: %s" % r.stderr.strip()[:300]}
    if dec.get("behavior") == "allow":
        return {"kind": "allow", "updatedPermissions": dec.get("updatedPermissions")}
    return {"kind": "deny", "reason": dec.get("message", "")}


def expected_for(slot, body, permission=False):
    """What lib-afd-askslot.sh itself produces for this answer: the hook's decision JSON, reduced."""
    if slot is None or body is None:
        return {"kind": "none"}
    if permission:
        return expected_perm(slot, body)
    rec = {"kind": "decline"} if body.get("decline") else {"kind": "chat", "line": body.get("chat", "")} if "chat" in body \
        else {"kind": "answers", "answers": body.get("answers")}
    rec["via"] = "afos"
    hook_input = json.dumps({"tool_input": slot.get("tool_input") or {}})
    r = subprocess.run(["bash", "-c", 'source "$1" && afd_askslot_output "$2" "$3"', "x", SLOT_LIB, hook_input, json.dumps(rec)],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                       env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/"), "ASK_AFK": "0"})
    try:
        hso = json.loads(r.stdout)["hookSpecificOutput"]
    except (ValueError, KeyError):
        return {"kind": "error", "error": "the lib printed no decision: %s" % r.stderr.strip()[:300]}
    if hso.get("permissionDecision") == "allow":
        return {"kind": "answers", "answers": (hso.get("updatedInput") or {}).get("answers") or {}}
    return {"kind": "deny", "reason": hso.get("permissionDecisionReason", "")}


def records(rec_dir):
    """(main bodies in order, side count, other paths) from the fake's record files."""
    main, side, other = [], 0, []
    for name in sorted(os.listdir(rec_dir)):
        with open(os.path.join(rec_dir, name)) as f:
            rec = json.load(f)
        if name.startswith("main-"):
            main.append(rec)
        elif name.startswith("side-"):
            side += 1
        else:
            other.append("%s %s" % (rec.get("method"), rec.get("path")))
    return main, side, other


def tool_result_in(body, tool_use_id):
    """The tool_result block for `tool_use_id` in a request body's messages: {text, is_error}, or None."""
    for m in reversed(body.get("messages") or []):
        content = m.get("content")
        if m.get("role") != "user" or not isinstance(content, list):
            continue
        for block in content:
            if isinstance(block, dict) and block.get("type") == "tool_result" and block.get("tool_use_id") == tool_use_id:
                c = block.get("content")
                text = c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c if isinstance(b, dict)) if isinstance(c, list) else ""
                return {"text": text, "is_error": bool(block.get("is_error"))}
    return None


def picker_scan(rows):
    text = "\n".join(rows)
    return [name for name, pat in PICKER if pat.search(text)]


class Run:
    """One scenario on one binary: the fake, the seeded home, the pty session, the slot watch."""

    def __init__(self, binary, scenario, args):
        self.binary, self.scenario, self.args = binary, scenario, args
        self.render = tui.load_render()
        self.base = tempfile.mkdtemp(prefix="turns-probe-")
        self.rec_dir = os.path.join(self.base, "rec")
        self.home, self.cfg, self.proj, self.msg_dir = seed(self.base, scenario, args.template, args.hooks_dir)
        self.server, self.base_url = fake.start_in_thread(scenario, self.rec_dir)
        self.frames, self.slot, self.slot_answer, self.last_beat = [], None, None, 0.0
        self.t0 = time.time()

    def frame(self):
        self.frames.append(self.render(self.sess.raw.decode("utf-8", "replace"), tui.COLS))

    def pump(self, seconds):
        """Drain the pty for `seconds` (the binary blocks on a full pty), keeping the AFOS heartbeat alive; notes the
        time of the last output in self.last_out."""
        end = time.time() + seconds
        while time.time() < end and not self.sess.eof:
            if self.scenario.get("afos") and time.time() - self.last_beat >= 1.0:
                beat(self.msg_dir); self.last_beat = time.time()
            r, _, _ = select.select([self.sess.fd], [], [], 0.1)
            if not r:
                continue
            try:
                chunk = os.read(self.sess.fd, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                self.sess.eof = True
                return
            self.sess.raw += chunk
            self.last_out = time.time()

    def main_count(self):
        return len([n for n in os.listdir(self.rec_dir) if n.startswith("main-")]) if os.path.isdir(self.rec_dir) else 0

    def take_slot(self):
        """Read the held question (or permission request) once it is published; answer it when the scenario says so."""
        perm = is_permission(self.scenario)
        f = slot_file(self.msg_dir, perm)
        if not f:
            return
        with open(f) as fh:
            self.slot = json.load(fh)
        if self.scenario.get("slot"):
            self.slot_answer = answer_slot(self.msg_dir, self.slot, self.scenario["slot"], perm)

    def watch(self, deadline):
        """After the prompt was typed: answer the slot when it appears; stop when the round-trip's second request came
        (a scripted answer), or — with no answer scripted — when the first main request was made and the screen has been
        quiet for --quiet seconds (the picker drawn, or a hold nobody answers)."""
        body = self.scenario.get("slot")
        typed_at = self.last_out = time.time()
        while time.time() < deadline and not self.sess.eof:
            self.pump(0.5)
            if self.slot is None:
                self.take_slot()
            if body and self.main_count() >= 2:
                return "round-trip"
            if not body and self.main_count() >= 1 and self.last_out > typed_at and time.time() - self.last_out >= self.args.quiet:
                return "settled"
        return "timeout"

    def go(self):
        env = build_env(self.home, self.cfg, self.base_url, self.msg_dir)
        self.sess = tui.Session(self.binary, self.proj, env)
        prompt_settled = self.sess.settle(self.args.quiet, self.args.timeout)
        self.frame()
        prompt_reached = "prompt" in tui.scan(self.frames[0])
        outcome = "not-started"
        if prompt_reached and not self.sess.eof:
            self.sess.type(self.scenario.get("prompt", "go"))
            outcome = self.watch(time.time() + self.args.timeout)
            self.sess.settle(self.args.quiet, min(10.0, self.args.timeout))
            self.frame()
            self.press_keys()
        alive, status = self.sess.end()
        self.server.shutdown()
        return self.report(prompt_reached, prompt_settled, outcome, alive, status)

    def press_keys(self):
        """A capture scenario's "keys" (CFG-1542 S6: fixtures of the later pages — a multiSelect's boxes, the review page):
        each KEYS name (or literal text) written to the pty after the picker settled, a frame after each. A capture tool for
        fixtures, never an answering path — the gate's scenarios carry no keys."""
        for key in self.scenario.get("keys") or []:
            if self.sess.eof:
                return
            os.write(self.sess.fd, KEYS.get(key, key).encode())
            self.sess.settle(self.args.quiet, min(10.0, self.args.timeout))
            self.frame()

    def report(self, prompt_reached, prompt_settled, outcome, alive, status):
        main, side, other = records(self.rec_dir)
        turn0 = (self.scenario.get("turns") or [{}])[0].get("content") or []
        tool_use_id = next((fake.block_id(0, i, b) for i, b in enumerate(turn0) if b.get("type") == "tool_use"), None)
        tool_result = tool_result_in(main[1]["body"], tool_use_id) if len(main) > 1 and tool_use_id else None
        later = self.frames[1:] if len(self.frames) > 1 else []
        anchors = sorted({a for fr in later for a in picker_scan(fr)})
        out = {"binary": self.binary, "scenario": self.scenario.get("name", ""), "mode": "pty", "prompt_reached": prompt_reached,
               "prompt_settled": prompt_settled, "outcome": outcome, "slot_seen": self.slot is not None, "slot": self.slot,
               "slot_answer": self.slot_answer, "main_requests": len(main), "side_requests": side, "other_paths": other,
               "main_tools": [t.get("name") for t in (main[0]["body"].get("tools") or []) if isinstance(t, dict)] if main else [],
               "tool_use_id": tool_use_id, "tool_result": tool_result,
               "expected": expected_for(self.slot, self.scenario.get("slot"), is_permission(self.scenario)) if self.slot else {"kind": "none"},
               "marker_written": os.path.exists(os.path.join(self.proj, "probe-permission.txt")),   # S4: the Bash tool_use of the permission scenarios writes it when allowed
               "picker_drawn": bool(anchors), "picker_anchors": anchors, "frames": ["\n".join(f) for f in self.frames],
               "screen": "\n".join(self.frames[-1]) if self.frames else "", "alive": alive, "exit_status": status,
               "elapsed": round(time.time() - self.t0, 1)}
        if self.args.keep:
            out["base"] = self.base
        else:
            shutil.rmtree(self.base, ignore_errors=True)
        return out


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("binary"); ap.add_argument("scenario")
    ap.add_argument("--timeout", type=float, default=90.0)
    ap.add_argument("--quiet", type=float, default=2.0)
    ap.add_argument("--keep", action="store_true", help="leave the temp base (home, records) in place")
    ap.add_argument("--hooks-dir", default=HOOKS_DIR, help="the hooks dir ~/.claude/hooks links to (default: this tree's global/hooks)")
    ap.add_argument("--template", default=tui.TEMPLATE, help="settings.json whose env switches and AskUserQuestion hooks are copied")
    args = ap.parse_args(argv[1:])
    for path, what in ((args.binary, "binary"), (args.scenario, "scenario"), (args.hooks_dir, "hooks dir"), (args.template, "template")):
        if not os.path.exists(path):
            sys.stderr.write("turns_probe: %s not found: %s\n" % (what, path)); return 2
    if not os.access(args.binary, os.X_OK):
        sys.stderr.write("turns_probe: binary not executable: %s\n" % args.binary); return 2
    with open(args.scenario) as f:
        scenario = json.load(f)
    print(json.dumps(Run(args.binary, scenario, args).go()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
