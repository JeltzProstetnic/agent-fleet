# shellcheck shell=bash
# lib-afd-msg-wake.sh — part of lib-afd-msg.sh: the TELEGRAM_UNDELIVERED wake hint for another project's undelivered
# queue (CFG-776) and the live-session lookup it names (CFG-1636). Moved unchanged out of lib-afd-msg.sh at its 600-line
# split (CFG-171, CFG-1788, 2026-12-31). Sourced only by lib-afd-msg.sh, which fails closed without it; callers keep
# sourcing lib-afd-msg.sh alone.

# _python3: lib-afd-msg.sh has it from lib-portable.sh (or its Linux fallback) before it sources this part; the same fallback.
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

# afd_wake_hint <me> <session_id> — CFG-776. A session drains its queue only on its
# own next prompt, so a message filed for an IDLE session waits forever unless some
# other session wakes it (2026-10-19: the user's @aiware messages sat 10+ min). Hooks
# cannot call SendMessage, so every hook that sees the model prints this hint: one
# line naming each OTHER project whose queue has been undelivered for longer than
# AFD_WAKE_AFTER seconds (default 30), at most once per session per message id.
# Fast path: no queue files → no output, no python.
afd_wake_hint() {
    local me="$1" sid="${2:-nosession}" dir q p after now told ids new out=""
    dir=$(_afd_msg_dir)
    compgen -G "$dir/*.jsonl" >/dev/null || return 0
    after="${AFD_WAKE_AFTER:-30}"; now=$(date +%s)
    told="$dir/.told/${sid//[^A-Za-z0-9_-]/_}"
    for q in "$dir"/*.jsonl; do
        p=$(basename "$q" .jsonl)
        [[ "$p" == "$me" || ! -s "$q" ]] && continue
        (( now - $(stat -c %Y "$q" 2>/dev/null || echo "$now") >= after )) || continue
        ids=$(_python3 -I -c "
import sys, json
for l in open(sys.argv[1]):
    try: i = int(json.loads(l).get('id', 0) or 0)
    except Exception: continue
    if i > 0: print(i)   # a relay line (CFG-1809 (b): relay_q, no id) is no Telegram message of his" "$q" 2>/dev/null)
        new=""
        for id in $ids; do
            grep -qx "$p:$id" "$told" 2>/dev/null && continue
            new="$new #$id"
            mkdir -p "$dir/.told" && echo "$p:$id" >> "$told"
        done
        [[ -n "$new" ]] && out="$out @$p:$new ($(_afd_live_session "$p"));"
    done
    [[ -n "$out" ]] || return 0
    echo "TELEGRAM_UNDELIVERED (CFG-776):${out%;} — Telegram message(s) from the user are queued for another project whose session has not picked them up (it is probably idle; a session drains its queue only on its next prompt). Do not act on them. For each one named live: SendMessage to the quoted name (its current ListAgents name, resolved by pid — never search by project name): \"Telegram message(s) are queued for you; your prompt hook delivers them.\" For each with no live session, tell the user: afd notify all \"[$me] @<project> has no live session; your message waits for its next start\" --channel telegram"
}

# _afd_live_session <project> — CFG-1636: "live as pid <pid>, ListAgents name \"<name>\"" for each live pid whose Claude
# Code session record has that project as its cwd (basename, or the project above a .claude/worktrees/ path), else "no
# live session". ListAgents shows the record's auto title, never the project name, and records live in every config dir
# (the mirror, claude-swap stores), so all are read; only a record with a messagingSocketPath is a session (a claude-swap
# lease record has the af shell's pid and no socket). AFD_SESSION_DIRS (colon-separated) replaces the defaults (tests).
_afd_live_session() {
    local dirs="${AFD_SESSION_DIRS:-${CLAUDE_CONFIG_DIR:+$CLAUDE_CONFIG_DIR/sessions:}$HOME/.cc-mirror/mclaude/config/sessions:$HOME/.local/share/claude-swap/sessions/*/sessions}"
    _python3 -I -c '
import glob, json, os, re, sys
p, seen, out = sys.argv[1], set(), []
for d in sys.argv[2].split(":"):
    for f in glob.glob(os.path.join(d, "*.json")):
        try: r = json.load(open(f))
        except Exception: continue
        pid, cwd = r.get("pid"), r.get("cwd") or ""
        m = re.match(r"(.*)/\.claude/worktrees/", cwd)
        if not r.get("messagingSocketPath") or not isinstance(pid, int) or pid in seen or os.path.basename(m.group(1) if m else cwd.rstrip("/")) != p: continue
        try: os.kill(pid, 0)
        except Exception: continue
        seen.add(pid); out.append("live as pid %d, ListAgents name \"%s\"" % (pid, r.get("name") or "?"))
print("; ".join(out) or "no live session")' "$1" "$dirs" 2>/dev/null || echo "liveness unknown"
}
