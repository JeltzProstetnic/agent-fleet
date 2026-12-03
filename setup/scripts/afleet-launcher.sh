#!/usr/bin/env bash
# afleet-launcher.sh — which Claude Code launcher af runs (CFG-1118: two launchers found → ask once,
# remember). Sourced by afleet.sh after lib-portable.sh and afleet-lib.sh — not meant to be executed.
#
# One side can hold ~/.local/bin/mclaude AND ~/.cc-mirror/bin/mclaude.cmd (Git Bash). The first
# interactive af asks once — a numbered list on the terminal — and saves the answer in
# ~/.claude/.cc-launcher (lib-portable _cc_launcher_choice_file); from then on af, hooks and every
# other caller of _cc_launcher_find run that one. `af --launcher` (--ask here) asks again.
# CC_LAUNCHER=<path> overrides the saved choice. Nobody able to answer → the first found, nothing
# saved, no failure. One launcher → nothing to ask. Needs lib-portable.sh (rc 1 without it).

# _afleet_ask_launcher — the prompt itself, on the terminal. Reads _CC_LAUNCHERS; prints the answer and
# saves it; rc 1 when nobody answered. The answers come from AFLEET_PROMPT_INPUT (the test seam, as at
# the lock prompt), else the terminal, else stdin — opened ONCE for all three tries, so a second try
# reads the next line and not the first again.
_afleet_ask_launcher() {
    local n=${#_CC_LAUNCHERS[@]} i
    echo "  $n Claude Code launchers found — which one should af run?" >&2
    for ((i = 0; i < n; i++)); do echo "    $((i + 1))) ${_CC_LAUNCHERS[$i]}" >&2; done
    if [[ -n "${AFLEET_PROMPT_INPUT:-}" ]]; then
        _afleet_ask_launcher_tries < "$AFLEET_PROMPT_INPUT"
    elif { true < /dev/tty; } 2>/dev/null; then
        _afleet_ask_launcher_tries < /dev/tty
    else
        _afleet_ask_launcher_tries
    fi
}

_afleet_ask_launcher_tries() {   # answers on stdin; three tries
    local n=${#_CC_LAUNCHERS[@]} _ans="" _tries=0 file
    file="$(_cc_launcher_choice_file)"
    while [[ $_tries -lt 3 ]]; do
        _tries=$((_tries + 1))
        printf '  Your choice [1]: ' >&2
        if ! read -r _ans; then
            echo "" >&2
            echo "  → Nobody can answer this (no interactive terminal) — running ${_CC_LAUNCHERS[0]} for now." >&2
            return 1
        fi
        _ans="${_ans%$'\r'}"; [[ -z "$_ans" ]] && _ans=1
        if [[ "$_ans" =~ ^[0-9]+$ ]] && [[ $_ans -ge 1 && $_ans -le $n ]]; then
            mkdir -p "${file%/*}" 2>/dev/null
            if printf '%s\n' "${_CC_LAUNCHERS[$((_ans - 1))]}" > "$file" 2>/dev/null; then
                echo "  → Saved to $file (change: af --launcher; override: CC_LAUNCHER=<path>)." >&2
            else
                echo "  ⚠ Could not write $file — af will ask again next time." >&2
            fi
            printf '%s\n' "${_CC_LAUNCHERS[$((_ans - 1))]}"
            return 0
        fi
        echo "  Please answer 1-$n." >&2
    done
    echo "  → No valid answer — running ${_CC_LAUNCHERS[0]} for now." >&2
    return 1
}

# afleet_choose_launcher [--ask] [variant] — prints the launcher to run; rc 1 when none is installed.
afleet_choose_launcher() {
    local ask=0; [[ "${1:-}" == --ask ]] && { ask=1; shift; }
    local variant="${1:-mclaude}"
    type _cc_launcher_scan &>/dev/null || return 1
    [[ -n "${CC_LAUNCHER:-}" && ! -f "$CC_LAUNCHER" ]] && echo "  ⚠ CC_LAUNCHER=$CC_LAUNCHER does not exist — ignored." >&2
    _cc_launcher_scan "$variant" || return 1
    if [[ ${#_CC_LAUNCHERS[@]} -gt 1 ]]; then
        if [[ -n "${CC_LAUNCHER:-}" && -f "$CC_LAUNCHER" ]]; then
            [[ $ask -eq 1 ]] && echo "  CC_LAUNCHER=$CC_LAUNCHER is set and overrides the saved choice — nothing to ask." >&2
        elif [[ $ask -eq 1 ]] || ! _cc_launcher_saved "$variant" >/dev/null; then
            _afleet_ask_launcher && return 0
        fi
    elif [[ $ask -eq 1 ]]; then
        echo "  Only one Claude Code launcher is installed (${_CC_LAUNCHERS[0]}) — nothing to choose." >&2
    fi
    _cc_launcher_find "$variant"
}
