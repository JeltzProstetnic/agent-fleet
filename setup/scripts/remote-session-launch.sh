#!/usr/bin/env bash
# remote-session-launch.sh — how remote-session.sh opens a NEW session's terminal (sourced; moved out of
# remote-session.sh at its 600-line limit, CFG-171). Needs rs_is_wsl (remote-session-lib.sh) and printf %q.
#
# Default (WSL): a Windows Terminal tab (afleet-nav's form), started from a Windows cwd, titled <project> with the
# application's own title suppressed (the user's choice, 2026-11-14). Windows Terminal always comes to the front — no wt flag stops it
# (research 2026-11-29: PR microsoft/terminal#20734 closed unmerged, issue #20692) — which threw a game out of
# exclusive fullscreen when a voice assistant started a session in game.
# HEADLESS=1 (--headless, CFG-1151): no window at all — `af` runs in a detached tmux session `fleet-<project>` on the
# default tmux server, attachable with `tmux attach -t=fleet-<project>`; works on any Linux with tmux, not only WSL.
# RS_LAUNCH (tests) replaces the opener and receives "<dir> <af line>". Elsewhere without --headless: return 1 —
# the caller prints the af line for a human instead of guessing which terminal to open.

# headless_name <project> — the tmux session name: fleet-<project>, tmux-safe ([A-Za-z0-9_-]; '.' and ':' are
# forbidden in tmux session names and a session named with them never starts, knowledge/wsl-known-issues.md)
headless_name() { local n="fleet-$1"; printf '%s\n' "${n//[^A-Za-z0-9_-]/-}"; }

# headless_taken <project> — rc 0 when a tmux session of that name already exists (exact match: -t= never prefixes)
headless_taken() { "$RS_TMUX" has-session -t="$(headless_name "$1")" 2>/dev/null; }

# headless_pane_cmd <af line> — the pane's command: a clean login environment, as `wsl.exe -- bash -l` gives the
# window path. A tmux session otherwise inherits the SERVER's environment, and a server started from a Claude Code
# Bash call carries CLAUDECODE, CLAUDE_CODE_CHILD_SESSION (Claude Code then runs as a child session), a dead session's
# ids and token, AFLEET_* and a dead WSL_INTEROP (Fable pass 3, B1). Kept from the CALLER: a short whitelist and PATH;
# a caller without Windows dirs on PATH (an `env -i` brain) gets the server's /mnt entries, else the system ones.
# WSL_INTEROP is left unset (interop then uses init's socket). TMUX, TMUX_PANE and TERM are the pane's OWN — tmux sets
# them for this command — so they pass the env -i, expanded at run time inside the pane, never the caller's values: without
# them session_tmux_holder (af's [a] attach) and remote-session's pane path cannot find the session (CFG-1152).
headless_pane_cmd() {
    local v p="${PATH:-/usr/local/bin:/usr/bin:/bin}" win="" args=()
    for v in HOME USER LOGNAME SHELL LANG LC_ALL LC_CTYPE DISPLAY WAYLAND_DISPLAY XDG_RUNTIME_DIR PULSE_SERVER \
             WSL_DISTRO_NAME WSLENV NAME HOSTTYPE; do
        [[ -n "${!v:-}" ]] && args+=("$v=${!v}")
    done
    if rs_is_wsl && [[ ":$p:" != *":/mnt/"* ]]; then
        win=$("$RS_TMUX" show-environment -g PATH 2>/dev/null | sed -n 's/^PATH=//p' | tr ':' '\n' | grep '^/mnt/' | paste -sd: -)
        [[ -n "$win" ]] || win="/mnt/c/WINDOWS/system32:/mnt/c/WINDOWS:/mnt/c/WINDOWS/System32/WindowsPowerShell/v1.0"
        p="$p:$win"
    fi
    args+=("PATH=$p" bash -l -c "$1")
    # shellcheck disable=SC2016  # expanded by the pane's shell, not here
    printf '%s ' 'env -i ${TMUX:+"TMUX=$TMUX"} ${TMUX_PANE:+"TMUX_PANE=$TMUX_PANE"} ${TERM:+"TERM=$TERM"}'
    printf '%q ' "${args[@]}"
}

# launch_cmd <dir> <project> — AFCMD = the af line; LAUNCH = the command that opens it in <dir>
launch_cmd() {
    AFCMD="af --hotswap${ACCOUNT:+ --account $(printf %q "$ACCOUNT")} $(printf %q "$2")"
    if [[ -n "${RS_LAUNCH:-}" ]]; then LAUNCH=($RS_LAUNCH "$1" "$AFCMD")
    elif (( ${HEADLESS:-0} )); then
        LAUNCH=(setsid "$RS_TMUX" new-session -d -s "$(headless_name "$2")" -c "$1" "$(headless_pane_cmd "$AFCMD")")
    elif rs_is_wsl; then LAUNCH=(env -C /mnt/c wt.exe -w 0 nt --title "$2" --suppressApplicationTitle wsl.exe --cd "$1" -- bash -l -c "$AFCMD")
    else LAUNCH=(); return 1; fi
}

# launch_opener — the program LAUNCH runs: LAUNCH[0], past `env` and its options (-C <dir>, -u <var>, NAME=value)
# and past `setsid`
launch_opener() {
    local i=0
    if [[ "${LAUNCH[0]:-}" == env ]]; then
        i=1
        while (( i < ${#LAUNCH[@]} )); do
            case "${LAUNCH[$i]}" in -C|-u) i=$((i + 2)) ;; -*|*=*) i=$((i + 1)) ;; *) break ;; esac
        done
    fi
    [[ "${LAUNCH[$i]:-}" == setsid ]] && i=$((i + 1))
    printf '%s\n' "${LAUNCH[$i]:-}"
}

# launch_reachable — 0 when the opener resolves (on PATH, or an executable path); else 1 with RS_REASON one speakable
# line. CFG-1137: a headless caller without Windows interop (env -i: no /mnt/c dirs on PATH) used to get no answer at
# all — the opener failed and the start waited out --start-wait while the caller had already given up.
launch_reachable() {
    local op; op=$(launch_opener)
    command -v "$op" >/dev/null 2>&1 && return 0
    if (( ${HEADLESS:-0} )); then RS_REASON="cannot start a headless session: $(basename "${op:-?}") not found (install tmux)"
    else
        RS_REASON="cannot open a window: $(basename "${op:-?}") not reachable"
        [[ "$op" == *.exe ]] && RS_REASON+=" (no Windows interop here: the Windows dirs are not on PATH)"
    fi
    return 1
}
