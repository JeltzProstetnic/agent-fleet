#!/usr/bin/env bash
# tmux-launch-wait.sh — `afx tmux-launch wait <name>… [--timeout <sec>]`: block until tmux-launch jobs end (CFG-1437)
#
# lrn 2026-12-10 F4: two gate monitors reported "finished" on test output that merely CONTAINED the text EXIT_CODE
# ("measured: EXIT_CODE: 137"), and one reported a result twice — every session hand-wrote its own wait loop and
# matched the marker as a substring. A job is finished only when its log's FINAL line is exactly `EXIT_CODE: <rc>`
# (newline-terminated), the line tmux-launch.sh appends after the command. Each job gets exactly one line:
#   <name>: pass (EXIT_CODE 0) — <suite summary>       <name>: FAIL (EXIT_CODE 3) — <suite summary>
#   <name>: DIED (no EXIT_CODE line, session gone)     <name>: TIMEOUT (still running after N s)
# The summary is the suite's own count line when the log has one (e2e-podman "E2E Summary: …", run.sh / test
# suite "Passed: N" + "Failed: N", pytest "N passed, M failed in Xs").
#
# A matching final line while the session still lives counts only once it has stayed unchanged for the grace
# (default 30 s): the pane exits right after writing it, so a live session means the job may have printed the
# line itself; the grace still ends the wait under remain-on-exit. tmux errors other than "no server" prove
# nothing, so a job is DIED only when tmux answered and its session is not among the live ones.
#
# Resolving a name: the record tmux-launch.sh writes at launch ($TMUX_LAUNCH_JOBS_DIR/<name>.log-path), else
# /tmp/<name>.log when its .meta sidecar says `session: <name>` (jobs launched before the record existed).
#
# Exit: 0 all passed · 1 any failed or died (also when another timed out) · 2 usage, unknown job · 124 timeout.
# Env (tests): TMUX_LAUNCH_WAIT_POLL (5 s), TMUX_LAUNCH_WAIT_GRACE (30 s), TMUX_LAUNCH_JOBS_DIR,
# TMUX_LAUNCH_WAIT_TMP (/tmp).
set -uo pipefail

# Keep in step with tmux-launch.sh's record_job_log.
JOBS_DIR="${TMUX_LAUNCH_JOBS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/tmux-jobs}"
FALLBACK_DIR="${TMUX_LAUNCH_WAIT_TMP:-/tmp}"
POLL="${TMUX_LAUNCH_WAIT_POLL:-5}"
GRACE="${TMUX_LAUNCH_WAIT_GRACE:-30}"

usage() {
    cat <<'EOF'
Usage: tmux-launch.sh wait <name>… [--timeout <sec>]     (afx tmux-launch wait …)
  Blocks until each tmux-launch job's log ends with its `EXIT_CODE: <rc>` line; one result line per job.
  Exit: 0 all passed · 1 any failed or died · 2 usage or unknown job · 124 --timeout reached.
EOF
}
die_usage() { echo "tmux-launch wait: $1" >&2; usage >&2; exit 2; }

NAMES=() LOGS=() STATE=() MSIZE=() MSINCE=() TIMEOUT="" FAILED=0 LEFT=0

parse_args() {
    local n u dup uniq=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --timeout) [[ $# -ge 2 ]] || die_usage "--timeout needs seconds"; TIMEOUT="$2"; shift 2 ;;
            --timeout=*) TIMEOUT="${1#--timeout=}"; shift ;;
            --) shift; NAMES+=("$@"); break ;;
            -*) die_usage "unknown option '$1'" ;;
            *) NAMES+=("$1"); shift ;;
        esac
    done
    [[ -z "$TIMEOUT" || "$TIMEOUT" =~ ^[0-9]+$ ]] || die_usage "--timeout '$TIMEOUT' is not a whole number of seconds"
    [[ ${#NAMES[@]} -gt 0 ]] || die_usage "no job named"
    # A repeated name is one job, reported once. tmux-launch refuses '.' and ':'; '/' would leave the record dir.
    for n in "${NAMES[@]}"; do
        [[ -n "$n" && "$n" != */* && "$n" != *[.:]* ]] || die_usage "'$n' is not a tmux-launch job name"
        dup=0
        for u in ${uniq[@]+"${uniq[@]}"}; do [[ "$u" == "$n" ]] && dup=1; done
        (( dup )) || uniq+=("$n")
    done
    NAMES=("${uniq[@]}")
}

# resolve_log <name> — the log tmux-launch writes for it; an error line and return 1 when there is none
resolve_log() {
    local name="$1" rec="$JOBS_DIR/$1.log-path" log="" meta="$FALLBACK_DIR/$1.log.meta"
    if [[ -f "$rec" ]]; then
        log="$(head -n 1 "$rec")"
        [[ -f "$log" ]] || { echo "$name: unknown job (its recorded log $log is missing)" >&2; return 1; }
    elif [[ -f "$meta" && "$(head -n 1 "$meta")" == "session: $name" && -f "$FALLBACK_DIR/$name.log" ]]; then
        log="$FALLBACK_DIR/$name.log"
    else
        echo "$name: unknown job (no log recorded — launched without --log, or not by tmux-launch)" >&2; return 1
    fi
    printf '%s\n' "$log"
}

# final_rc <log> — the rc when the log's final, newline-terminated line is exactly `EXIT_CODE: <rc>`
final_rc() {
    local last
    [[ -s "$1" && -z "$(tail -c 1 "$1")" ]] || return 1   # a line still being written is no final line
    last="$(tail -n 1 "$1")"
    [[ "$last" =~ ^EXIT_CODE:\ ([0-9]+)$ ]] || return 1
    echo "${BASH_REMATCH[1]}"
}

# live_sessions — live tmux session names, one per line; return 1 when tmux cannot be asked (nothing proven)
live_sessions() {
    local out rc=0
    out="$(tmux list-sessions -F '#{session_name}' 2>&1)" || rc=$?
    if (( rc != 0 )); then
        grep -qE 'no server running|No such file or directory' <<< "$out" && return 0   # as gpi.sh reads it
        return 1
    fi
    printf '%s\n' "$out"
}

# summary <log> — the suite's own count line, when it printed a known one (empty otherwise)
summary() {
    sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$1" 2>/dev/null | awk '
        /^E2E Summary: / { e = substr($0, 14) }
        /^[[:space:]]*Passed:[[:space:]]+[0-9]+[[:space:]]*$/ { p = $2; f = 0 }
        /^[[:space:]]*Failed:[[:space:]]+[0-9]+[[:space:]]*$/ { if (p != "") f = $2 }
        /^[=[:space:]]*[0-9]+ (passed|failed|errors?|skipped|xfailed|xpassed|deselected|warnings?)/ && / in [0-9.]+s/ { py = $0 }
        END {
            if (e != "") print e
            else if (p != "") print "Passed: " p " / Failed: " f
            else if (py != "") { sub(/^[=[:space:]]+/, "", py); sub(/ in [0-9.]+s.*$/, "", py); print py }
        }'
}

# finish <i> <rc> — the job's one result line
finish() {
    local i="$1" rc="$2" verdict="pass" s
    (( rc == 0 )) || { verdict="FAIL"; FAILED=1; }
    s="$(summary "${LOGS[i]}")"
    echo "${NAMES[i]}: $verdict (EXIT_CODE $rc)${s:+ — $s}"
    STATE[i]=done
}

# check_job <i> <tmux_ok> <live> — report job i if it has finished or died
check_job() {
    local i="$1" ok="$2" live="$3" rc size alive=1
    (( ok )) && ! grep -qxF -- "${NAMES[i]}" <<< "$live" && alive=0
    if rc="$(final_rc "${LOGS[i]}")"; then
        if (( alive )); then
            size="$(wc -c < "${LOGS[i]}" | tr -d ' ')"
            if [[ "${MSIZE[i]}" != "$size" ]]; then MSIZE[i]="$size"; MSINCE[i]=$SECONDS; return 0; fi
            (( SECONDS - MSINCE[i] >= GRACE )) || return 0
        fi
        finish "$i" "$rc"; return 0
    fi
    MSIZE[i]=""
    (( alive )) && return 0
    echo "${NAMES[i]}: DIED (no EXIT_CODE line, session gone)"; STATE[i]=done; FAILED=1
}

# poll — one pass over the jobs still waiting; LEFT = how many still wait. The sessions are listed BEFORE the
# logs are read: a session gone at listing time has written everything it will ever write.
poll() {
    local live ok=1 i
    live="$(live_sessions)" || ok=0
    LEFT=0
    for i in "${!NAMES[@]}"; do
        [[ -n "${STATE[i]}" ]] && continue
        check_job "$i" "$ok" "$live"
        [[ -n "${STATE[i]}" ]] || LEFT=$((LEFT + 1))
    done
}

main() {
    local i log bad=0 start=$SECONDS
    parse_args "$@"
    for i in "${!NAMES[@]}"; do
        log="$(resolve_log "${NAMES[i]}")" || { bad=1; continue; }
        LOGS[i]="$log" STATE[i]="" MSIZE[i]="" MSINCE[i]=0
    done
    (( bad )) && exit 2
    while :; do
        poll
        (( LEFT == 0 )) && exit "$FAILED"
        if [[ -n "$TIMEOUT" ]] && (( SECONDS - start >= TIMEOUT )); then
            for i in "${!NAMES[@]}"; do
                [[ -n "${STATE[i]}" ]] || echo "${NAMES[i]}: TIMEOUT (still running after $((SECONDS - start)) s)"
            done
            (( FAILED )) && exit 1
            exit 124
        fi
        sleep "$POLL"
    done
}

main "$@"
