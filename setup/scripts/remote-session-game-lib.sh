#!/usr/bin/env bash
# remote-session-game-lib.sh — is a game or VR running on the Windows host? (CFG-1398; sourced by remote-session-launch.sh)
#
# A Windows Terminal tab always takes the foreground: a session started while a fullscreen game ran threw the game out of
# its mode and kept the focus. So a start or relaunch the caller did not mark --headless or --window goes headless BY
# ITSELF while one of RS_GAME_NAMES runs (game_check, called by launch_mode). The check is PowerShell Get-Process from a
# /mnt/c cwd under a short timeout (RS_GAME_TIMEOUT, 6 s) — never `cmd.exe /c tasklist`, which is blind to some processes
# through WSL interop. A check that fails or times out goes headless only when the last check that worked, within
# RS_GAME_RECENT s (1800), saw a game (its answer is kept in RS_GAME_STATE); else the window opens as before. Either way
# the output says which happened. Off WSL nothing is checked. Needs rs_is_wsl (remote-session-lib.sh).
# Test seams (never set in production): RS_GAME_PROBE — a command run as `$RS_GAME_PROBE <name…>` instead of PowerShell
# (exit 0 + the running names on stdout, with or without .exe; anything else = the check failed); RS_GAME_PS — the
# powershell.exe to run; RS_GAMES — a space-separated list replacing RS_GAME_NAMES.

# The games and VR that must keep the screen, as Windows process names — add one here.
RS_GAME_NAMES=(X4.exe vrserver.exe StarCitizen.exe)   # X4: Foundations, SteamVR, Star Citizen

# game_names — the names checked, one per line: RS_GAMES else RS_GAME_NAMES; a name outside [A-Za-z0-9_.-] is dropped
# (each one goes into a PowerShell command line), and nothing is globbed
game_names() {
    local n a; read -r -a a <<< "${RS_GAMES:-${RS_GAME_NAMES[*]}}"
    for n in ${a[@]+"${a[@]}"}; do [[ "$n" =~ ^[A-Za-z0-9_.-]+$ ]] && echo "$n"; done
    return 0
}

# game_ps_script <stem…> — the PowerShell the real check runs: the running ones of <stem…> (names without .exe), then the
# line probe-ok, the proof that it ran to its end
game_ps_script() {
    local IFS=,
    # shellcheck disable=SC2016  # $_ is PowerShell's
    printf '@(Get-Process -Name %s -ErrorAction SilentlyContinue | ForEach-Object { $_.ProcessName }) | Sort-Object -Unique; %s; exit 0' "$*" "'probe-ok'"
}

# game_probe <name…> — rc 0 and GAME_SEEN = the running ones among <name…> (as given, space-separated); rc 1 and GAME_WHY
# when the check did not work (not reachable, timed out, failed, cut short)
game_probe() {
    local t="${RS_GAME_TIMEOUT:-6}" out rc n k ps cwd=/mnt/c stems=() seen=" "
    GAME_SEEN="" GAME_WHY=""
    if [[ -n "${RS_GAME_PROBE:-}" ]]; then
        # shellcheck disable=SC2086  # RS_GAME_PROBE is a command line (tests)
        out=$(timeout -k 1 "$t" $RS_GAME_PROBE "$@" </dev/null 2>/dev/null); rc=$?
    else
        for n in "$@"; do stems+=("${n%.[eE][xX][eE]}"); done
        ps="${RS_GAME_PS:-$(command -v powershell.exe 2>/dev/null)}"
        [[ -n "$ps" ]] || ps=/mnt/c/WINDOWS/System32/WindowsPowerShell/v1.0/powershell.exe
        [[ -x "$ps" ]] || { GAME_WHY="powershell.exe is not reachable"; return 1; }
        [[ -d "$cwd" ]] || cwd=/
        out=$(env -C "$cwd" timeout -k 1 "$t" "$ps" -NoProfile -NonInteractive -Command "$(game_ps_script "${stems[@]}")" </dev/null 2>/dev/null); rc=$?
        out="${out//$'\r'/}"
        if (( rc == 0 )) && [[ "$(grep -v '^[[:space:]]*$' <<< "$out" | tail -1)" != probe-ok ]]; then
            GAME_WHY="PowerShell did not run to its end"; return 1
        fi
    fi
    (( rc == 124 || rc == 137 )) && { GAME_WHY="it timed out after $t s"; return 1; }
    (( rc == 0 )) || { GAME_WHY="it ended with exit $rc"; return 1; }
    while IFS= read -r k; do k="${k//[[:space:]]/}"; k="${k,,}"; seen+="${k%.exe} "; done <<< "${out//$'\r'/}"
    for n in "$@"; do k="${n,,}"; [[ "$seen" == *" ${k%.exe} "* ]] && GAME_SEEN+="${GAME_SEEN:+ }$n"; done
    return 0
}

# game_state — the file that keeps the last check that worked: "<epoch> <running names…>"
game_state() { echo "${RS_GAME_STATE:-$HOME/.local/state/remote-session/game-check}"; }

# game_recent — after a failed check: GAME_SEEN = the names the last check that worked saw running, GAME_AGO its age in
# minutes; rc 1 when there is none within RS_GAME_RECENT s, or it saw no game
game_recent() {
    local e names now
    { read -r e names < "$(game_state)"; } 2>/dev/null || return 1
    [[ "$e" =~ ^[0-9]+$ && -n "$names" ]] || return 1
    now=$(date +%s); (( now - e <= ${RS_GAME_RECENT:-1800} )) || return 1
    GAME_SEEN="$names" GAME_AGO=$(( (now - e) / 60 ))
}

# game_say <names> — "X4.exe" / "X4.exe and vrserver.exe" / "a, b and c"
game_say() {
    local a s; read -r -a a <<< "$1"
    (( ${#a[@]} > 1 )) || { echo "${a[0]}"; return; }
    s=$(printf '%s, ' "${a[@]:0:${#a[@]}-1}"); echo "${s%, } and ${a[-1]}"
}

# game_check — HEADLESS=1 and GAME_REASON ("X4.exe is running", or the failed check and what a recent one saw) when a game
# or VR runs; GAME_FAILED (a window as before, said) when the check failed and nothing recent saw one; neither when none
# runs. Off WSL without an injected probe: nothing at all.
game_check() {
    local names=() verb=is
    GAME_REASON="" GAME_FAILED=""
    [[ -n "${RS_GAME_PROBE:-}" ]] || rs_is_wsl || return 0
    mapfile -t names < <(game_names); (( ${#names[@]} )) || return 0
    if game_probe "${names[@]}"; then
        { mkdir -p "$(dirname "$(game_state)")" && printf '%s %s\n' "$(date +%s)" "$GAME_SEEN" > "$(game_state)"; } 2>/dev/null
        [[ -n "$GAME_SEEN" ]] || return 0
        [[ "$GAME_SEEN" == *" "* ]] && verb=are
        GAME_REASON="$(game_say "$GAME_SEEN") $verb running"
    elif game_recent; then
        GAME_REASON="the game check failed ($GAME_WHY), and the last check, $GAME_AGO min ago, saw $(game_say "$GAME_SEEN") running"
    else
        GAME_FAILED="the game check failed ($GAME_WHY) and no check in the last $(( ${RS_GAME_RECENT:-1800} / 60 )) min saw a game"
        return 0
    fi
    HEADLESS=1
}

# game_note_in <a start/relaunch line of remote-session.sh> — its game note ("<reason>: started headless — attach with:
# tmux attach -t=<name>", or "<failed check>: opened a window as before"), for a caller's own line; nothing when none
game_note_in() {
    local re='\(af --hotswap; ([^;]*(started headless — attach with: tmux attach -t=[A-Za-z0-9_-]+|opened a window as before))'
    [[ "$1" =~ $re ]] && echo "${BASH_REMATCH[1]}"
    return 0
}
