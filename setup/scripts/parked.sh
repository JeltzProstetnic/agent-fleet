#!/usr/bin/env bash
# parked.sh — `afx parked ask-now | status` (CFG-1430, the owner 2026-12-11, Q-1430-C1): the parked decisions' one command
# for a session (the pattern of loop.sh / care.sh).
#
# When DND ends while AFK stays on, lib-parked.sh sends ONE Telegram line listing the open parked decisions per project
# and asks the user to reply in their own words ("i am talking to an llm, right? so why can i not just answer in plain
# text???"). The Reply reaches the session that sent the line as a Telegram message with a PARKED_REPLY hint; that
# session reads the user's words and, when they mean "ask them now", runs
#   parked.sh ask-now   stamp the user's return as ask-now (lib-parked.sh parked_user_back): every project holding open
#                       parked decisions gets USER_BACK on its next turn (afd-idle-wake.sh wakes idle ones) and asks them
#                       one by one — with AFK on, the AFK relay takes each AskUserQuestion to Telegram. The one return
#                       USER_BACK delivers while AFK is on. Words meaning "wait": run nothing; afk off asks them.
#   parked.sh status    the open parked decisions per project (every git repo under AFD_PROJECT_ROOTS, as the notice
#                       counts them); exit 1 when none is open.
# Exit: 0 done; 1 status: nothing open; 2 bad words; 4 lib-parked.sh missing (redeploy with sync.sh deploy).
# Env: PARKED_LIB (default the DEPLOYED ~/.claude/hooks/lib-parked.sh; tests point it at the repo's), plus lib-parked.sh's
# knobs (LOOP_STATE_DIR, AFD_PROJECT_ROOTS, CARE_LOG). Tests: setup/tests/test-parked-cmd.sh
set -uo pipefail

LIB="${PARKED_LIB:-$HOME/.claude/hooks/lib-parked.sh}"

usage() {
    cat >&2 <<'EOF'
Usage: parked.sh ask-now | status
  ask-now  the user's Telegram reply to the DND-end line means "ask them now": stamp the user's return, so every project
           holding open parked decisions gets USER_BACK on its next turn (idle sessions are woken) and asks them —
           with AFK on, the relay takes each AskUserQuestion to Telegram
  status   the open parked decisions per project (git repos under AFD_PROJECT_ROOTS); exit 1 when none
EOF
}

VERB="${1-}"
case "$VERB" in
    ask-now|status) ;;
    *) usage; exit 2 ;;
esac

if ! [[ -f "$LIB" ]] || ! source "$LIB" 2>/dev/null || ! declare -F parked_user_back >/dev/null || ! declare -F parked_fleet_open >/dev/null; then
    echo "parked.sh: lib-parked.sh is missing or too old ($LIB) — redeploy: sync.sh deploy from the config repo" >&2
    exit 4
fi

case "$VERB" in
    status)
        if parked_fleet_open; then echo "open parked decisions: $PARKED_FLEET"; exit 0; fi
        echo "open parked decisions: none"; exit 1 ;;
    ask-now)
        parked_user_back ask-now
        parked_fleet_open || true
        if [[ -f "$HOME/.afd-afk" ]]; then where="AFK is on: the relay takes each AskUserQuestion to Telegram"
        else where="AFK is off: the sessions ask at their consoles"; fi
        echo "PARKED_ASK_NOW: the user's return is stamped (ask-now). Open parked decisions: ${PARKED_FLEET:-none}. Every project holding them gets USER_BACK on its next turn (idle sessions are woken) and asks them one by one — $where. Tell the user so on Telegram: afd notify all \"[<project>] asking the open parked decisions now\" --channel telegram"
        exit 0 ;;
esac
