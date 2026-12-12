#!/usr/bin/env bash
# await-jobs.sh — `afx await-jobs <name>… [--timeout <sec>]`: block until tmux-launch jobs have really ended (CFG-1437)
#
# lrn 2026-12-10 F4: gate monitors reported "finished" on test output that merely CONTAINED the text EXIT_CODE,
# and one reported a result twice — every session hand-wrote its own wait loop. The user's decisions 2026-12-11: Q-1437-NAME "Own
# command afx await-jobs" (waiting left tmux-launch, so no job name is reserved) and Q-1437-EXIT "Separate exit
# file, drop the 30 s rule": tmux-launch.sh writes <log>.exit once the job really ended, and this command reads
# ONLY that file to decide a job is over — never the log, whose text a job can print itself.
#
# The exit file (tmux-launch.sh's header has the full contract): `exit <rc>`, `exit <rc> after <SIG>`,
# `died at launch`. One line per job:
#   <name>: OK (exit 0) — <suite summary>          <name>: FAILED (exit 3) — <suite summary>
#   <name>: FAILED (exit 137 = SIGKILL)            <name>: OK (exit 0; its pane got SIGHUP while it ran)
#   <name>: DIED (died at launch)                  <name>: DIED (no exit file, pane gone)
#   <name>: TIMEOUT (still running after N s)
# The summary is the suite's own count line in the log, read once the exit file says the job ended (e2e-podman
# "E2E Summary: …", run.sh / test suite "Passed: N" + "Failed: N", pytest "N passed, M failed in Xs").
# Without an exit file a job is DIED only when its pane shell — the process that writes the file — is gone (pid
# and start time from the record: a reused pid is gone too). Not tmux's session list: `tmux kill-session` drops
# the session at once, while the pane shell forwards the hang-up to its job and writes the file once the job has
# ended (CFG-1463). The pane is checked BEFORE its exit file is read: a pane gone at that moment has written
# everything it ever will.
#
# Resolving a name: the record tmux-launch.sh writes at launch ($TMUX_LAUNCH_JOBS_DIR/<name>.log-path: the log,
# its exit file, `pane <pid> <start>`). A record without the exit-file line comes from a tmux-launch older than
# exit files: refused.
#
# Exit: 0 all OK · 1 any FAILED or DIED (also when another timed out) · 2 usage, unknown job · 124 timeout.
# Env (tests): AWAIT_JOBS_POLL (5 s), TMUX_LAUNCH_JOBS_DIR.
set -uo pipefail

# Keep in step with tmux-launch.sh's record_job_log.
JOBS_DIR="${TMUX_LAUNCH_JOBS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/tmux-jobs}"
POLL="${AWAIT_JOBS_POLL:-5}"

usage() {
    cat <<'EOF'
Usage: afx await-jobs <name>… [--timeout <sec>]
  Blocks until each tmux-launch job (launched with --log) has really ended — its exit file says so — and prints
  one line per job: OK, FAILED (exit N), DIED (why) or TIMEOUT.
  Exit: 0 all OK · 1 any FAILED or DIED · 2 usage or unknown job · 124 --timeout reached.
EOF
}
die_usage() { echo "await-jobs: $1" >&2; usage >&2; exit 2; }

NAMES=() LOGS=() EXITS=() PIDS=() STARTS=() STATE=() TIMEOUT="" FAILED=0 LEFT=0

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

# resolve <i> — LOGS, EXITS, PIDS, STARTS [i] from the job's record; an error line and return 1 when there is none
resolve() {
    local i="$1" name="${NAMES[$1]}" rec="$JOBS_DIR/${NAMES[$1]}.log-path" log ex pane
    [[ -f "$rec" ]] || { echo "$name: unknown job (no record — launched without --log, or not by tmux-launch)" >&2; return 1; }
    log="$(sed -n 1p "$rec")"; ex="$(sed -n 2p "$rec")"; pane="$(sed -n 3p "$rec")"
    if [[ -z "$ex" ]]; then
        echo "$name: launched by a tmux-launch older than exit files — cannot be awaited; its log $log ends with 'EXIT_CODE: <rc>' when it is done" >&2
        return 1
    fi
    LOGS[i]="$log" EXITS[i]="$ex" PIDS[i]="" STARTS[i]="" STATE[i]=""
    [[ "$pane" =~ ^pane\ ([0-9]+)\ ?([0-9]*)$ ]] && PIDS[i]="${BASH_REMATCH[1]}" STARTS[i]="${BASH_REMATCH[2]}"
    return 0
}

# proc_alive <pid> <start> — the process runs and is the one recorded: its start time matches (a reused pid is
# another process) and it is no zombie. Without /proc (no start time to compare), kill -0.
proc_alive() {
    local pid="$1" start="$2" s
    [[ -n "$pid" ]] || return 1
    if [[ -d /proc/self ]]; then
        s="$(cat "/proc/$pid/stat" 2>/dev/null)" || return 1
        s="${s##*) }"; set -- $s
        [[ "$1" != Z && -n "$start" && "${20:-}" == "$start" ]]
    else
        kill -0 "$pid" 2>/dev/null
    fi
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

# verdict <i> <exit file line> — the job's one result line
verdict() {
    local i="$1" line="$2" rc sig note="" s
    if [[ "$line" =~ ^exit\ ([0-9]+)(\ after\ (HUP|TERM|INT))?$ ]]; then
        rc="${BASH_REMATCH[1]}"
        [[ -n "${BASH_REMATCH[3]}" ]] && note="; its pane got SIG${BASH_REMATCH[3]} while it ran"
        s="$(summary "${LOGS[i]}")"
        if (( rc == 0 )); then
            echo "${NAMES[i]}: OK (exit 0$note)${s:+ — $s}"
        else
            FAILED=1
            sig=""; (( rc > 128 )) && sig="$(kill -l "$((rc - 128))" 2>/dev/null)" && sig=" = SIG${sig#SIG}"
            echo "${NAMES[i]}: FAILED (exit $rc$sig$note)${s:+ — $s}"
        fi
        STATE[i]=done
    elif [[ "$line" == "died at launch" ]]; then
        verdict_died "$i" "died at launch"
    else
        verdict_died "$i" "unreadable exit file: $line"
    fi
}
verdict_died() { echo "${NAMES[$1]}: DIED ($2)"; FAILED=1; STATE[$1]=done; }

# check_job <i> — report job i if its exit file is there, or its pane is gone without one. The pane is checked
# first: gone then, it had written everything it ever will.
check_job() {
    local i="$1" alive=0
    proc_alive "${PIDS[i]}" "${STARTS[i]}" && alive=1
    if [[ -f "${EXITS[i]}" ]]; then
        verdict "$i" "$(head -n 1 "${EXITS[i]}" 2>/dev/null)"
    elif (( ! alive )); then
        verdict_died "$i" "no exit file, pane gone"
    fi
    return 0
}

# poll — one pass over the jobs still waiting; LEFT = how many still wait
poll() {
    local i
    LEFT=0
    for i in "${!NAMES[@]}"; do
        [[ -n "${STATE[i]}" ]] && continue
        check_job "$i"
        [[ -n "${STATE[i]}" ]] || LEFT=$((LEFT + 1))
    done
}

main() {
    local i bad=0 start=$SECONDS
    parse_args "$@"
    for i in "${!NAMES[@]}"; do resolve "$i" || bad=1; done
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
