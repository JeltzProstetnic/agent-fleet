#!/usr/bin/env bash
# ro-box-reap.sh — SubagentStop hook (CFG-1777): a read-only subagent (`BOX: read-only`) gets a box `ro-<agent_id>`
# with a scratch worktree $TMPDIR/fleet-ro-<agent_id> on its first Bash call (lib-agent-gate.sh agent_box /
# make_ro_box), and nothing removed either when the agent ended: on the Z8 by 2026-12-26, 26 such containers ran (the
# oldest 3 days) holding 52 staged trees, 671 MB in ~/.cache/fleet-testbox, plus 26 scratch dirs in /tmp. This hook
# removes the box (`testbox.sh rm`, which also drops its staged trees) and its scratch dir when that agent stops.
#   Only `ro-<agent_id>` of the agent in the payload is touched — never a named build box, never another agent's.
#   The agent id must be [A-Za-z0-9_-]+ (no path games). The removal runs in the background (podman rm takes seconds)
#   unless RO_REAP_SYNC=1 (tests). Always exit 0: a stop is never held up by cleanup. Runs through safe-run.sh.
#   Claude Code before 2.1.311 fired SubagentStop about twice a minute for every RUNNING subagent (upstream changelog
#   2.1.311; risk review 2026-12-26 F1) — there this hook would pull a live agent's box from under it. So the reap
#   runs only when the Claude Code that started this hook is 2.1.311 or newer (its binary's --version, read in the
#   background step; RO_REAP_CC_VERSION overrides for tests); older or unknown → nothing removed (a leak, never harm).
#   The scratch is the box's registered worktree, removed only when it is named fleet-ro-<agent_id>. The scratch
#   is a read-only agent's only writable mount: such agents return text, never files (fleet rule), so it goes too.
set -u
payload="$(cat 2>/dev/null || true)"
id="$(printf '%s' "$payload" | jq -r '.agent_id // empty' 2>/dev/null || true)"
[[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
name="ro-$id"
STATE="${TESTBOX_STATE_DIR:-$HOME/.local/state/fleet-boxes}"
[[ -f "$STATE/$name.json" ]] || exit 0
TB="${RO_REAP_TESTBOX:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts/testbox.sh}"
scratch="$(jq -r '.worktree // empty' "$STATE/$name.json" 2>/dev/null || true)"
cc_exe() {   # the claude binary among this hook's ancestors — run in the FOREGROUND: once this hook's bash exits, the
    # safe-run parent may be gone and the chain unreadable (re-review 2026-12-26). argv0 named claude (a native binary
    # under versions/<v> still runs as …/claude) or the resolved exe named claude.
    local p=$PPID exe a0
    for _ in 1 2 3 4 5 6; do
        [[ "$p" =~ ^[0-9]+$ && "$p" -gt 1 ]] || return 1
        exe="$(readlink -f "/proc/$p/exe" 2>/dev/null)"
        a0="$(tr '\0' '\n' < "/proc/$p/cmdline" 2>/dev/null | head -n 1)"
        if [[ "$(basename "$exe")" == claude || "$(basename "${a0:-x}")" == claude ]]; then echo "$exe"; return 0; fi
        p="$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null)"
    done
    return 1
}
CC_EXE="$(cc_exe || true)"
cc_new_enough() {   # 2.1.311 or newer
    local v="${RO_REAP_CC_VERSION:-}"
    if [[ -z "$v" ]]; then [[ -n "$CC_EXE" && -x "$CC_EXE" ]] || return 1
        v="$(timeout 10 "$CC_EXE" --version 2>/dev/null | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+')"; fi
    [[ "$v" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 1
    local a="${BASH_REMATCH[1]}" b="${BASH_REMATCH[2]}" c="${BASH_REMATCH[3]}"
    (( a > 2 || (a == 2 && (b > 1 || (b == 1 && c >= 311))) ))
}
reap() {
    cc_new_enough || return 0
    timeout 120 bash "$TB" rm "$name" >/dev/null 2>&1
    [[ -n "$scratch" && "$(basename "$scratch")" == "fleet-$name" && -d "$scratch" && ! -L "$scratch" && -O "$scratch" ]] \
        && rm -rf -- "$scratch"
}
if [[ -n "${RO_REAP_SYNC:-}" ]]; then reap
else ( reap ) </dev/null >/dev/null 2>&1 & disown 2>/dev/null || true; fi
exit 0
