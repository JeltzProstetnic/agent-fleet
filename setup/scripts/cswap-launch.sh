#!/usr/bin/env bash
# cswap-launch.sh — the launcher afleet runs for `af --account <alias>` (CFG-917): Claude Code as that
# claude-swap account in this terminal only (cswap session mode via cswap-fleet.sh); every other terminal
# stays on the default account. Account from $AFLEET_ACCOUNT; AFLEET_CONTINUE=1 adds --continue
# (only for a conversation from the last 30 min). An account that IS the current default needs no special case:
# cswap's same-account fast path (session.py:789-826) says so, pops CLAUDE_CONFIG_DIR and execs claude through our
# bin/claude shim on the mirror — no second profile copy of the default's token is ever made.
# Tests: setup/tests/test-cswap-fleet.sh
[ -n "${AFLEET_ACCOUNT:-}" ] || { echo "cswap-launch.sh: AFLEET_ACCOUNT is not set" >&2; exit 2; }
# --continue only resumes a conversation you just left (newest transcript for this directory
# younger than SWAP_CONTINUE_MAX_AGE_MIN, default 30); an older one would reload a stale session.
cont=""
if [ -n "${AFLEET_CONTINUE:-}" ]; then
    tdir="${HOME}/.cc-mirror/mclaude/config/projects/${PWD//[^a-zA-Z0-9]/-}"
    if [ -n "$(find "$tdir" -maxdepth 1 -name '*.jsonl' -mmin "-${SWAP_CONTINUE_MAX_AGE_MIN:-30}" 2>/dev/null | head -1)" ]; then
        cont="--continue"
    else
        echo "  No conversation here in the last ${SWAP_CONTINUE_MAX_AGE_MIN:-30} min — starting a fresh session." >&2
    fi
fi
exec bash "$(dirname "$0")/cswap-fleet.sh" run "$AFLEET_ACCOUNT" -- $cont "$@"
