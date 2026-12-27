#!/usr/bin/env bash
# inotify-check.sh — this user's inotify instances, and who holds them when they run high (CFG-1791).
#
# 2026-12-26 19:04 on the Z8: fs.inotify.max_user_instances 128, 125 in use — mostly the pasta network helpers of 62
# running fleet-testbox containers, 38 of them finished agents' boxes — and new user .path units failed with "Too many
# open files". The SessionStart check (global/hooks/checks/32-tmp-inodes.sh) and the caretaker's watch (care-watch.sh,
# with --once) surface the line, next to TMP_INODES (CFG-1767).
#
# Usage: inotify-check.sh             at or above INOTIFY_PCT of max_user_instances one line, else nothing:
#                                       INOTIFY: <used>/<max> user inotify instances (<pct>%) — top: <process> (<n>), … — <advice>
#        inotify-check.sh --once <f>  as the first, but told once per crossing and again per 5-point rise; <f> holds
#                                     the last told %, removed when use drops below the threshold
# Used = the `anon_inode:inotify` fds under <proc>/<pid>/fd owned by this uid (fd links carry the process's uid);
# a holder is a process name (<pid>/comm), its processes counted together, top 3.
# Env: INOTIFY_PROC (default /proc; tests pass a fixture), INOTIFY_PCT (80), INOTIFY_TIMEOUT (s, 5).
# Always exit 0, whatever fails: a hook and the care watch call it (fails silent).
set -uo pipefail

PROC="${INOTIFY_PROC:-/proc}"
TH="${INOTIFY_PCT:-80}"; [[ "$TH" =~ ^[0-9]+$ ]] || TH=80
TO="${INOTIFY_TIMEOUT:-5}"; [[ "$TO" =~ ^[1-9][0-9]*$ ]] || TO=5
STEP=5   # --once: a rise of this many points since the last told is told again

# in_pids — one line per inotify fd of this uid: the pid holding it
in_pids() {
    local -a fds=("$PROC"/[0-9]*/fd)
    [[ -d "${fds[0]}" ]] || return 0
    timeout -k 1 "$TO" find "${fds[@]}" -mindepth 1 -maxdepth 1 -uid "$(id -u)" -lname 'anon_inode:inotify' \
        -printf '%h\n' 2>/dev/null | sed -E 's#.*/([0-9]+)/fd$#\1#'
}

# in_line <used> <max> <pids> — the one INOTIFY line
in_line() {
    local used="$1" max="$2" pids="$3" n pid top="" c
    [[ -n "$pids" ]] && top="$(printf '%s\n' "$pids" | sort | uniq -c | while read -r n pid; do
               c="$(head -n 1 "$PROC/$pid/comm" 2>/dev/null)"; printf '%s\t%s\n' "${c:-pid $pid}" "$n"
           done | awk -F'\t' '{ s[$1] += $2 } END { for (k in s) printf "%d\t%s\n", s[k], k }' \
           | sort -t$'\t' -k1,1nr -k2,2 | head -n 3 | awk -F'\t' '{ printf "%s%s (%d)", (NR > 1 ? ", " : ""), $2, $1 }')"
    printf 'INOTIFY: %s/%s user inotify instances (%s%%) — top: %s — at the limit new watchers fail ("Too many open files"); finished boxes: afx testbox ls, afx testbox stop <name> (CFG-1791)\n' \
        "$used" "$max" "$(( used * 100 / max ))" "${top:-none found}"
}

# in_once <pct> <file> — 0 when this reading is to be told (and recorded), 1 when it was told already
in_once() {
    local pct="$1" f="$2" last=""
    [[ -f "$f" ]] && read -r last < "$f"
    [[ "$last" =~ ^-?[0-9]+$ ]] && (( pct < last + STEP )) && return 1
    mkdir -p -- "$(dirname -- "$f")" 2>/dev/null
    printf '%s\n' "$pct" > "$f" 2>/dev/null
    return 0
}

main() {
    local max pids used pct
    read -r max < "$PROC/sys/fs/inotify/max_user_instances" 2>/dev/null || return 0
    [[ "$max" =~ ^[1-9][0-9]*$ ]] || return 0
    pids="$(in_pids)"; used="$(printf '%s' "$pids" | grep -c .)"
    pct=$(( used * 100 / max ))
    if (( pct < TH )); then
        [[ "${1:-}" == --once && -n "${2:-}" ]] && rm -f -- "$2"
        return 0
    fi
    if [[ "${1:-}" == --once ]]; then
        [[ -n "${2:-}" ]] || return 0
        in_once "$pct" "$2" || return 0
    fi
    in_line "$used" "$max" "$pids"
}

main "$@" 2>/dev/null
exit 0
