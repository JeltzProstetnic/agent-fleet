#!/usr/bin/env bash
# swap.sh — the Claude account command (2026-11-07, CFG-917 + CFG-922). Linked as ~/.local/bin/swap by sync.sh deploy.
#   swap                   dashboard (this session's account, then accounts, usage, active)
#   swap <acct>            THIS session on <acct>, nobody else. Typed via `!` inside an af session: hot-swap
#                          in place (no restart; the store symlink is retargeted, cc-account-store.sh pin).
#                          In a plain terminal: (re)starts agent fleet (af --account: an af session on the mirror
#                          config dir, visible to ListAgents like every other, with its store pinned to <acct> —
#                          CFG-1635) continuing this directory's last conversation.
#   swap <acct> --new      fresh conversation on <acct> (always a restart)
#   swap global <acct> [--force]
#                          switch the default account: every session on the default lineage moves — and
#                          sessions pinned to <acct> join it first (one token lineage per account); sessions
#                          pinned to OTHER accounts stay where they are. Refused while a cswap session-mode claude
#                          (a bare `cswap run <acct>`, or a `swap <acct>` session from before 2026-12-21) still
#                          runs on <acct>: /exit it first, or --force to switch anyway and log it out.
#   swap confirm [--force] accept the switch the timer proposed (statusline '→ <acct>?')
#   swap session <project|pid> <acct>
#                          ANOTHER running session onto <acct> in place, nobody else (cc-account-store.sh
#                          pin-pid; works from any terminal or session). Only an af --hotswap session can; for any
#                          other: remote-session.sh <project> relaunch --account <acct> (ends + restarts it)
#                          (care shift or the user's explicit order only) — CFG-1028.
# A session not started by af (plain mclaude) has no per-session store and cannot change account by
# itself: /exit first, then run swap in that terminal. Design: docs/pending-cfg917-parallel-accounts.md
# Tests: setup/tests/test-swap.sh
set -uo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
# CFG-1174 D17: Linux/WSL only for now (/proc, symlink stores, tmux); the native Windows port is CFG-1178. lib-portable.sh ships.
source "$HERE/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "swap: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
if [ -n "${SWAP_CSWAP:-}" ]; then CSWAP=("$SWAP_CSWAP"); else CSWAP=(bash "$HERE/cswap-fleet.sh"); fi
if [ -n "${SWAP_STORE:-}" ]; then STORE=("$SWAP_STORE"); else STORE=(bash "$HERE/cc-account-store.sh"); fi
AF="${SWAP_AF:-$(command -v af || echo "$HOME/.local/bin/af")}"
# <project|pid> → the target's Claude Code pid, via remote-session-lib's rs_resolve (each live session's record cwd, read
# from that session's own config dir — mirror or claude-swap profile, CFG-1032), called in the helper's own shell so its
# RS_REASON survives. A plain terminal has no CLAUDE_CONFIG_DIR; the mirror's records are listed, not ~/.claude's.
if [ -n "${SWAP_RESOLVE:-}" ]; then RESOLVE=("$SWAP_RESOLVE"); else
    RESOLVE=(bash -c 'RS_CC_DIR="${RS_CC_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}}"; source "$0" || exit 2
        rs_resolve "$1" || { echo "swap: $RS_REASON" >&2; exit 2; }' "$HERE/remote-session-lib.sh"); fi

case "${1:-}" in
    "" | list | status)
        [ -n "${AFLEET_ACCOUNT_STORE:-}" ] && "${STORE[@]}" status
        "${CSWAP[@]}" list; rc=$?
        # Sessions hot-swapped off the default account, from any terminal (cswap's own list cannot tell).
        pinned=$("${STORE[@]}" pinned --long 2>/dev/null)
        if [ -n "$pinned" ]; then
            echo; echo "Hot-swapped sessions (this machine):"
            while read -r sid acct dir; do
                [ -n "$sid" ] && echo "  ● $(basename "${dir:-?}") → $acct   (session $sid)"
            done <<< "$pinned"
        fi
        exit "$rc" ;;
    -h | --help | help) sed -n '2,23p' "$(readlink -f "$0")" | sed 's/^# \{0,1\}//'; exit 0 ;;
    session)
        case "${2:-}/${3:-}" in /* | -* | */ | */-*) echo "usage: swap session <project|pid> <account>" >&2; exit 2 ;; esac
        pid=$("${RESOLVE[@]}" "$2") || exit 2
        exec "${STORE[@]}" pin-pid "$pid" "$3" ;;
    confirm) exec "${CSWAP[@]}" confirm "${@:2}" ;;
    global)
        # An option in the account's place (`swap global --force`) would reach cswap-fleet.sh as a forced ROTATION.
        case "${2:-}" in "" | -*) echo "usage: swap global <account> [--force]" >&2; exit 2 ;; esac
        # cswap-fleet.sh is the chokepoint for every default switch: a live session-mode claude on the target
        # refuses it (--force overrides), sessions pinned to the target rejoin the default lineage first, a failed
        # switch re-pins them, nothing switches while an identity drift stands.
        exec "${CSWAP[@]}" switch "$2" "${@:3}" ;;
esac

acct="$1"; shift
if [ -n "${CLAUDECODE:-}" ]; then
    if [ -n "${AFLEET_ACCOUNT_STORE:-}" ] && [ "${1:-}" != --new ]; then exec "${STORE[@]}" pin "$acct"; fi
    echo "swap $acct: this running Claude Code session cannot change account in place${AFLEET_ACCOUNT_STORE:+ with --new}." >&2
    echo "  /exit, then in this terminal: swap $acct      (continues this conversation on $acct)" >&2
    echo "  or: swap global $acct                          (moves every default session)" >&2
    exit 3
fi
# Through af: pre-launch sync, session lock and project detection run as for any af launch.
if [ "${1:-}" = --new ]; then shift; exec "$AF" --account "$acct" "$@"; fi
exec "$AF" --account "$acct" --continue "$@"
