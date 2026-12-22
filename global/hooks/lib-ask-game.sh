#!/usr/bin/env bash
# lib-ask-game.sh — CFG-1663: while a game or VR runs, one question per AskUserQuestion call (sourced by afd-ask.sh).
#
# the owner 2026-12-21 23:49 via the voice assistant: "during X4 gaming, I don't want sessions to combine several questions into one. then ask
# only one question at a time so that I can answer it via you"; scope 2026-12-22 Q-1663-SCOPE: "Only during X4/VR".
# The voice assistant relays only one-question dialogs by voice, so a bundled round strands the user. ask_game_refuse <hook input> → rc 0 and
# ASK_GAME_TEXT (the exit-2 reason) when the call carries more than one question AND a game is running; rc 1 otherwise.
# The game is seen, cheapest first: (1) localva's flag ~/.local/state/localva/game-mode holding an epoch no older than
# ASK_GAME_FRESH s (120); (2) remote-session-game-lib.sh's game_probe over its RS_GAME_NAMES (X4, SteamVR, Star Citizen;
# PowerShell, ≤ RS_GAME_TIMEOUT s, only on WSL or with its RS_GAME_PROBE seam); (3) after a failed probe, its last working
# check within RS_GAME_RECENT s. Any doubt fails OPEN: a false block costs one re-ask, a false pass only what is there today.
# Seam: ASK_GAME_LIB — the game lib (default: the fleet repo's copy; absent = no check).

# _python3 (lib-portable.sh, CFG-1087); fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

_ask_game_count() {   # the number of questions in the hook input (0 when it cannot be read)
    printf '%s' "$1" | _python3 -c 'import json,sys
try: print(len(json.load(sys.stdin).get("tool_input",{}).get("questions") or []))
except Exception: print(0)' 2>/dev/null || echo 0
}

_ask_game_lib() {
    local f
    for f in "${ASK_GAME_LIB:-}" "$HOME/cfg-agent-fleet/setup/scripts/remote-session-game-lib.sh" \
             "$HOME/agent-fleet/setup/scripts/remote-session-game-lib.sh"; do
        [[ -n "$f" ]] || continue
        [[ -r "$f" ]] && { echo "$f"; return 0; }
        [[ -n "${ASK_GAME_LIB:-}" ]] && return 1   # an explicit lib that is missing means: no check
    done
    return 1
}

# _ask_game_seen — rc 0 and ASK_GAME_SEEN = what runs ("X4.exe", "a game (localva)") when a game runs
_ask_game_seen() {
    local flag="$HOME/.local/state/localva/game-mode" e lib names=()
    ASK_GAME_SEEN=""
    { read -r e < "$flag"; } 2>/dev/null
    if [[ "${e:-}" =~ ^[0-9]+$ ]] && (( $(date +%s) - e <= ${ASK_GAME_FRESH:-120} )); then
        ASK_GAME_SEEN="a game (localva's game mode)"; return 0
    fi
    lib=$(_ask_game_lib) || return 1
    # shellcheck source=/dev/null
    ASK_GAME_SEEN=$( source "$lib" 2>/dev/null || exit 1
      if [[ -z "${RS_GAME_PROBE:-}" ]]; then grep -qi microsoft /proc/version 2>/dev/null || exit 1; fi
      mapfile -t names < <(game_names); (( ${#names[@]} )) || exit 1
      if game_probe "${names[@]}"; then
          { mkdir -p "$(dirname "$(game_state)")" && printf '%s %s\n' "$(date +%s)" "$GAME_SEEN" > "$(game_state)"; } 2>/dev/null
      else
          game_recent || exit 1
      fi
      [[ -n "$GAME_SEEN" ]] || exit 1
      game_say "$GAME_SEEN" 2>/dev/null ) || return 1
    [[ -n "$ASK_GAME_SEEN" ]]
}

ask_game_refuse() {
    local n
    ASK_GAME_TEXT=""
    n=$(_ask_game_count "$1"); [[ "$n" =~ ^[0-9]+$ ]] && (( n > 1 )) || return 1
    _ask_game_seen || return 1
    ASK_GAME_TEXT="A game is running ($ASK_GAME_SEEN): the user answers by voice through the voice assistant, which relays only one question per dialog (CFG-1663). This call carried $n questions — ask them one per AskUserQuestion call, the most important first, each standing on its own."
    return 0
}
