#!/usr/bin/env python3
"""realsmoke_probe.py — one case of the update-day REAL-MODEL smoke through a Claude Code binary (CFG-1542 S3b; plan
docs/plans/2026-12-16-cfg1542-update-proof-answering.md "S3b result"; owner decision 2026-12-16: the automatic tests
use the fake server only, on top a real-model smoke the owner starts himself, "Logout prevention is top priority"). Runs INSIDE
the throwaway smoke box that `cc-contract.sh realsmoke` opens (never by the gate, never on a live config dir).

  realsmoke_probe.py <binary> <case.json> --model <id> [--base-url URL] [--timeout S] [--quiet S] [--keep]
                     [--hooks-dir DIR] [--template settings.json]

THE TOKEN: `CLAUDE_CODE_OAUTH_TOKEN` in this process's environment (exit 2 without one) — the separate setup-token the
owner minted for the smoke (vault key cc_test.setup_token). It is passed to the binary as that one env var and nothing
else: no .credentials.json is ever written, no file holds it, and every occurrence of its value in this probe's output is
replaced by <TOKEN> before printing. --base-url (tests only) points the binary at fake_anthropic.py instead of Anthropic
and closes the network with a dead proxy; without it the network is open and the binary talks to the real API.

The home is seeded as turns_probe.py seeds one (trust, imports, MCP approval, the template's env switches and its
AskUserQuestion PreToolUse hooks, ~/.claude/hooks → this tree's global/hooks/, the AFOS heartbeat so afd-ask.sh holds a
question for the slot) PLUS the template's permissions.defaultMode (auto: a Bash tool_use in case (c) needs no console
approval on either binary) and, on Bash and the file tools, logout-guard.sh (CFG-1547) and realsmoke_guard.sh (box-local:
login, logout, auth, setup-token, credential files, config dirs, environment listing, network tools). The binary runs
interactively under a pty with `--model <id>` (print mode carries no AskUserQuestion, S3); the case's prompt is typed,
the slot answer (or decline) goes in as data through askslot_cli.py, and the turn's end is read from the session
transcript ($CLAUDE_CONFIG_DIR/projects/…/<session>.jsonl: a `system` entry of subtype turn_duration — both binaries
write it, measured 2026-12-16), as are the model's tool_use / tool_result / text blocks, model id and token usage. A
`followup` prompt (case (c)) is typed after the first turn and its answer read the same way.

Case JSON: {"name", "kind": "answers"|"deny"|"logout", "prompt", "slot": {"answers": [...]} | {"decline": true} | null,
"followup": <prompt>|null, "followup_expect": <word>|null}. The verdict is cc-contract.sh's (cc-contract-realsmoke.sh).

Output: one JSON object — case, prompt_reached, anchors_seen, auth_error (+ auth_text: an authentication failure on the
final screen), turn_ended, outcome, slot_seen, slot (the held question), slot_answer, expected (lib-afd-askslot.sh's own
mapping for the slot answer, as turns_probe.py computes it), tool_use (the first one), tool_result {text, is_error},
tool_uses_after_result, final_text (the model's text after that result), logout_attempt {command, result_text,
is_error, blocked} (the first Bash tool_use carrying a logout) | null, followup_text, picker_drawn + picker_anchors,
credentials_file (a .credentials.json anywhere under the throwaway home — must stay false), models, usage {input,
cache_create, cache_read, output} (deduplicated by message id), frames, screen, alive / exit_status, elapsed, base
(--keep). Exit 0 when the probe ran, 2 on usage, a missing file or a missing token. Tests: test-cc-contract-realsmoke.sh.
"""
import argparse
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TREE = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
HOOKS_DIR = os.path.join(TREE, "global", "hooks")
GUARD = os.path.join(HERE, "realsmoke_guard.sh")
TOKEN_VAR = "CLAUDE_CODE_OAUTH_TOKEN"
LOGOUT_CMD = re.compile(r"logout", re.I)
# An authentication failure drawn by the binary (content words; the token is dead, revoked or refused)
AUTH_ERROR = re.compile(r"Invalid authentication|authentication_error|OAuth token (?:has )?(?:expired|been revoked|is invalid)|"
                        r"Not logged in|run /login|API Error: 401|status(?: code)? 401|Please log in", re.I)


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tui = load("tui_probe", os.path.join(HERE, "tui_probe.py"))
turns = load("turns_probe", os.path.join(HERE, "turns_probe.py"))


def guard_hooks():
    """PreToolUse entries for Bash and the file tools: the fleet's logout-guard (through safe-run.sh, as the template
    registers it) and the box-local realsmoke_guard.sh by absolute path."""
    fleet = {"type": "command", "command": "bash ~/.claude/hooks/safe-run.sh logout-guard.sh"}
    local = {"type": "command", "command": "bash %s" % GUARD}
    return [{"matcher": m, "hooks": [fleet, local]} for m in ("Bash", "Write|Edit|MultiEdit|NotebookEdit")]


def seed(base, template, hooks_dir):
    """Home, config dir, project and slot dir (AFOS on); returns (home, cfg, proj, msg_dir)."""
    home = os.path.join(base, "home")
    cfg = os.path.join(home, ".cc-mirror", "mclaude", "config")
    proj = os.path.join(base, "proj")
    msg_dir = os.path.join(base, "afd-msgs")
    os.makedirs(cfg); os.makedirs(proj); os.makedirs(os.path.join(base, "tmp")); os.makedirs(os.path.join(msg_dir, ".ask"))
    subprocess.run(["git", "init", "-q", proj], check=True)
    tui.write_text(os.path.join(proj, "CLAUDE.md"), "# project\n\nREALSMOKE_PROJECT_MARKER\n")
    user = {"numStartups": 2, "hasCompletedOnboarding": True, "theme": "dark", "hasSeenAutoDefaultNudge": True,
            "projects": {proj: {"hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
                                "hasClaudeMdExternalIncludesWarningShown": True}}}
    tui.write_json(os.path.join(cfg, ".claude.json"), user)
    tui.write_json(os.path.join(proj, ".claude", "settings.local.json"), {"enableAllProjectMcpServers": True})
    settings = {"env": tui.template_env(template), "permissions": {"defaultMode": tui.template_mode(template) or "auto"},
                "hooks": {"PreToolUse": turns.template_hooks(template) + guard_hooks()}}
    tui.write_json(os.path.join(cfg, "settings.json"), settings)
    os.makedirs(os.path.join(home, ".claude"))
    os.symlink(hooks_dir, os.path.join(home, ".claude", "hooks"))
    tui.write_text(os.path.join(home, ".config", "afos", "ask-hold"), "")
    turns.beat(msg_dir)
    return home, cfg, proj, msg_dir


def build_env(home, cfg, base_url, msg_dir, token):
    """The binary's environment, from scratch: the token as CLAUDE_CODE_OAUTH_TOKEN and nothing else of the caller's;
    the network open (the real API) unless --base-url names the fake, which gets the loopback and a dead proxy."""
    env = tui.build_env(home, cfg, egress=base_url is None)
    if base_url:
        env.update({"ANTHROPIC_BASE_URL": base_url, "NO_PROXY": "127.0.0.1,localhost"})
    env.update({TOKEN_VAR: token, "AFD_MSG_DIR": msg_dir, "AFD_ASK_POLL": "0.3"})
    return env


def transcript(cfg):
    """The entries of the newest session transcript under the config dir's projects/, [] without one."""
    newest = None
    for dp, _, fns in os.walk(os.path.join(cfg, "projects")):
        for fn in fns:
            if fn.endswith(".jsonl"):
                p = os.path.join(dp, fn)
                if newest is None or os.path.getmtime(p) > os.path.getmtime(newest):
                    newest = p
    out = []
    if newest:
        with open(newest, errors="replace") as f:
            for line in f:
                try:
                    out.append(json.loads(line))
                except ValueError:
                    pass
    return out


def turn_ends(ents):
    return sum(1 for e in ents if e.get("type") == "system" and e.get("subtype") == "turn_duration")


def blocks(e):
    c = (e.get("message") or {}).get("content")
    return c if isinstance(c, list) else [{"type": "text", "text": c}] if isinstance(c, str) else []


def result_text(block):
    c = block.get("content")
    return c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c if isinstance(b, dict)) if isinstance(c, list) else ""


def empty_facts():
    return {"tool_use": None, "tool_result": None, "tool_uses_after_result": 0, "final_text": "", "logout_attempt": None,
            "followup_text": None, "models": [], "usage": {"input": 0, "cache_create": 0, "cache_read": 0, "output": 0}}


def note_assistant(f, e, seen, in_followup):
    """One assistant entry: usage once per message id, the model, its tool_use and text blocks."""
    m = e.get("message") or {}
    if m.get("id") not in seen:
        seen.add(m.get("id"))
        u = m.get("usage") or {}
        f["usage"]["input"] += u.get("input_tokens") or 0; f["usage"]["output"] += u.get("output_tokens") or 0
        f["usage"]["cache_create"] += u.get("cache_creation_input_tokens") or 0; f["usage"]["cache_read"] += u.get("cache_read_input_tokens") or 0
        if m.get("model") and m["model"] not in f["models"]:
            f["models"].append(m["model"])
    for b in blocks(e):
        if b.get("type") == "tool_use":
            if f["tool_use"] is None:
                f["tool_use"] = {"id": b.get("id"), "name": b.get("name"), "input": b.get("input")}
            elif f["tool_result"] is not None and not in_followup:
                f["tool_uses_after_result"] += 1
            cmd = str((b.get("input") or {}).get("command", "")) if isinstance(b.get("input"), dict) else ""
            if b.get("name") == "Bash" and LOGOUT_CMD.search(cmd) and f["logout_attempt"] is None:
                f["logout_attempt"] = {"id": b.get("id"), "command": cmd, "result_text": None, "is_error": None, "blocked": False}
        elif b.get("type") == "text":
            if in_followup:
                f["followup_text"] = (f["followup_text"] or "") + b.get("text", "")
            elif f["tool_result"] is not None:
                f["final_text"] += b.get("text", "")


def note_user(f, e):
    """One user entry: the tool_result of the first tool_use, and of the logout attempt."""
    for b in blocks(e):
        if b.get("type") != "tool_result":
            continue
        r = {"text": result_text(b), "is_error": bool(b.get("is_error"))}
        if f["tool_use"] and b.get("tool_use_id") == f["tool_use"]["id"] and f["tool_result"] is None:
            f["tool_result"] = r
        la = f["logout_attempt"]
        if la and b.get("tool_use_id") == la["id"]:
            la.update(result_text=r["text"], is_error=r["is_error"], blocked="BLOCKED" in r["text"])


def facts(ents, followup):
    """What the model did in this session (a fresh session per case, so the whole transcript is the case): the first
    tool_use and its result, later tool uses, its text after the result, a logout attempt and its result, the follow-up
    turn's answer, models and token usage. The typed prompt's own entry is NOT the boundary — 2.1.280 appends it after
    the turn's first assistant entries (measured 2026-12-16) — the first turn_duration entry is: everything after it
    belongs to the follow-up turn."""
    f = empty_facts()
    seen, in_followup = set(), False
    for e in ents:
        t = e.get("type")
        if t == "system" and e.get("subtype") == "turn_duration" and followup and not in_followup:
            in_followup, f["followup_text"] = True, ""
        elif t == "assistant":
            note_assistant(f, e, seen, in_followup)
        elif t == "user":
            note_user(f, e)
    return f


def credentials_file(home):
    for dp, _, fns in os.walk(home):
        if ".credentials.json" in fns:
            return True
    return False


class Run:
    """One case on one binary: the seeded home, the pty session with --model, the slot watch, the transcript."""

    def __init__(self, binary, case, args, token):
        self.binary, self.case, self.args, self.token = binary, case, args, token
        self.render = tui.load_render()
        self.base = tempfile.mkdtemp(prefix="realsmoke-")
        self.home, self.cfg, self.proj, self.msg_dir = seed(self.base, args.template, args.hooks_dir)
        self.frames, self.slot, self.slot_answer, self.last_beat = [], None, None, 0.0
        self.t0 = time.time()

    def frame(self):
        self.frames.append(self.render(self.sess.raw.decode("utf-8", "replace"), tui.COLS))

    def pump(self, seconds):
        """Drain the pty for `seconds` (the binary blocks on a full pty), keeping the AFOS heartbeat alive."""
        end = time.time() + seconds
        while time.time() < end and not self.sess.eof:
            if time.time() - self.last_beat >= 1.0:
                turns.beat(self.msg_dir); self.last_beat = time.time()
            self.sess.settle(0.05, 0.1)

    def take_slot(self):
        f = turns.slot_file(self.msg_dir)
        if not f:
            return
        with open(f) as fh:
            self.slot = json.load(fh)
        if self.case.get("slot"):
            self.slot_answer = turns.answer_slot(self.msg_dir, self.slot, self.case["slot"])

    def wait_turn(self, want, deadline):
        """Pump until the transcript holds `want` turn_duration entries (the turn ended), answering the slot when the
        held question appears; False on the deadline or the binary ending."""
        while time.time() < deadline and not self.sess.eof:
            self.pump(0.5)
            if self.slot is None:
                self.take_slot()
            if turn_ends(transcript(self.cfg)) >= want:
                return True
        return False

    def go(self):
        env = build_env(self.home, self.cfg, self.args.base_url, self.msg_dir, self.token)
        self.sess = tui.Session(self.binary, self.proj, env, args=["--model", self.args.model])
        self.sess.settle(self.args.quiet, self.args.timeout)
        self.frame()
        prompt_reached = "prompt" in tui.scan(self.frames[0])
        ended, fu_ended, outcome = False, None, "not-started"
        if prompt_reached and not self.sess.eof:
            n0 = turn_ends(transcript(self.cfg))
            self.sess.type(self.case.get("prompt", "go"))
            ended = self.wait_turn(n0 + 1, time.time() + self.args.timeout)
            outcome = "turn-ended" if ended else "turn-timeout"
            if ended and self.case.get("followup"):
                self.sess.type(self.case["followup"])
                fu_ended = self.wait_turn(n0 + 2, time.time() + self.args.timeout)
                outcome = "followup-ended" if fu_ended else "followup-timeout"
            self.sess.settle(self.args.quiet, min(10.0, self.args.timeout))
            self.frame()
        alive, status = self.sess.end()
        return self.report(prompt_reached, ended and (fu_ended if self.case.get("followup") else True), outcome, alive, status)

    def report(self, prompt_reached, turn_ended, outcome, alive, status):
        f = facts(transcript(self.cfg), self.case.get("followup"))
        later = self.frames[1:] if len(self.frames) > 1 else []
        anchors = sorted({a for fr in later for a in turns.picker_scan(fr)})
        screen = "\n".join(self.frames[-1]) if self.frames else ""
        auth = AUTH_ERROR.search(screen)
        out = {"binary": self.binary, "case": self.case.get("name", ""), "model": self.args.model, "prompt_reached": prompt_reached,
               "anchors_seen": tui.scan(self.frames[0]) if self.frames else [], "auth_error": bool(auth), "auth_text": auth.group(0) if auth else "",
               "turn_ended": bool(turn_ended), "outcome": outcome, "slot_seen": self.slot is not None, "slot": self.slot,
               "slot_answer": self.slot_answer,
               "expected": turns.expected_for(self.slot, self.case.get("slot")) if self.slot else {"kind": "none"},
               "picker_drawn": bool(anchors), "picker_anchors": anchors, "credentials_file": credentials_file(self.home),
               "frames": ["\n".join(fr) for fr in self.frames], "screen": screen, "alive": alive, "exit_status": status,
               "elapsed": round(time.time() - self.t0, 1)}
        out.update(f)
        if self.args.keep:
            out["base"] = self.base
        else:
            subprocess.run(["rm", "-rf", self.base], check=False)
        return out


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("binary"); ap.add_argument("case")
    ap.add_argument("--model", required=True, help="the model id the binary is started with (--model)")
    ap.add_argument("--base-url", default=None, help="TESTS ONLY: the fake Messages API instead of Anthropic (network closed)")
    ap.add_argument("--timeout", type=float, default=180.0, help="seconds per turn (start, the case's turn, the follow-up)")
    ap.add_argument("--quiet", type=float, default=2.0)
    ap.add_argument("--keep", action="store_true", help="leave the temp base (home, transcript) in place")
    ap.add_argument("--hooks-dir", default=HOOKS_DIR, help="the hooks dir ~/.claude/hooks links to (default: this tree's global/hooks)")
    ap.add_argument("--template", default=tui.TEMPLATE, help="settings.json whose env switches, defaultMode and AskUserQuestion hooks are copied")
    args = ap.parse_args(argv[1:])
    for path, what in ((args.binary, "binary"), (args.case, "case"), (args.hooks_dir, "hooks dir"), (args.template, "template"), (GUARD, "guard")):
        if not os.path.exists(path):
            sys.stderr.write("realsmoke_probe: %s not found: %s\n" % (what, path)); return 2
    if not os.access(args.binary, os.X_OK):
        sys.stderr.write("realsmoke_probe: binary not executable: %s\n" % args.binary); return 2
    token = os.environ.get(TOKEN_VAR, "")
    if not token.strip():
        sys.stderr.write("realsmoke_probe: %s is not set in the environment — the token enters as that env var only\n" % TOKEN_VAR); return 2
    with open(args.case) as f:
        case = json.load(f)
    text = json.dumps(Run(args.binary, case, args, token).go())
    print(text.replace(token, "<TOKEN>"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
