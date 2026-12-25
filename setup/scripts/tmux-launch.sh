#!/usr/bin/env bash
# tmux-launch.sh — Launch a tmux session with automatic GPI registration.
# Replaces raw `tmux new-session -d` for long-running ops.
#
# Usage: tmux-launch.sh <session-name> "<gpi-label>" [--log <path>] [--mem <SIZE>|none] [--service]
#                       [--resource RES[=AMOUNT] [--expect DUR] [--force] [--wait-max DUR]
#                        [--on-release CMD]] "<command>"
#
# CFG-1437 (the user's decision 2026-12-11, Q-1437-EXIT "Separate exit file, drop the 30 s rule"): with --log the pane writes
# <log>.exit (atomically, one line) once the job really ended, after the log's `EXIT_CODE: <rc>` line:
#   exit <rc>              the command ended with <rc> (128+N: it died of signal N — 137 is the memory cap's kill)
#   exit <rc> after <SIG>  the same, but the pane shell got SIG while the job ran (HUP: tmux kill-session or
#                          kill-server, TERM, INT). tmux hangs up only the pane shell and drops the session at once;
#                          the kernel hangs up the job's process group when that shell (the session leader) exits.
#                          So the pane runs the job in the background and waits: its trap forwards SIG (HUP: + CONT,
#                          as the kernel does) to the job's process group — the job ends as it did before exit files
#                          — and the shell writes the EXIT_CODE line and the file once the job has ended, then exits.
#                          (CFG-1463: a trap that only noted the signal kept the leader alive, the job never got the
#                          hang-up, and kill-session stopped nothing — that "the job runs on" came from the trap.)
#   died at launch         the session and its pane were gone a second after the start, nothing written
# No file and the pane shell gone: it was SIGKILLed, or the machine went down. A launch clears an earlier run's
# file first, and only the newest launch on a log may write it or the log's EXIT_CODE line (launch_id in
# <log>.meta). The pane shell's pid and start time go into the record, so a waiter can tell it is alive after its
# session is gone. A relaunch under the same name ends the old job (relaunch_end_old, below).
# Wait for jobs with `afx await-jobs <name>…` (await-jobs.sh, Q-1437-NAME), which reads only this file.
#
# CFG-1122: --on-release CMD is handed to lease-run, which runs it after the job and BEFORE the
# release — e.g. ComfyUI's POST /free or `lms unload`, so the card is empty when the lease ends.
#
# CFG-996 slice 1: --resource runs the job under an AFD lease (e.g. gpu:wsl-4090=8192, MiB). One
# claim from here (5 s): a 401, an unknown name or an amount above capacity is refused (exit 2)
# before any session is touched; otherwise it prints granted / queued #N / AFD unreachable (then
# warn-and-run) and the pane runs setup/scripts/lease-run.sh around the job, outside its memory
# scope, so the pane waits its turn, renews, and releases when the job ends.
#
# CFG-741: every job runs in its own user cgroup (systemd-run --user --scope) with
# MemoryMax and MemorySwapMax=0, so a runaway is OOM-killed instead of freezing the box
# (2026-10-07: an uncapped fan-out filled 48 GB + 16 GB swap, WSL hung ~40 min).
# Default cap: MemAvailable at launch minus 4 GiB, at most 75% of MemTotal, at least 1 GiB.
# --mem 16G sets it, --mem none opts out. No working user systemd -> runs uncapped + warning.
#
# CFG-1007: every session starts with AFLEET_PROJECT = the CALLER's (fallback: basename of the
# caller's cwd). A pane otherwise inherits the tmux SERVER's value — whichever project started the
# server — and jobs and GPU leases were filed under that project (measured: proj-stale for proj-a).
#
# Q-CFG-IDLE (the owner 2026-12-25): with --log the .meta also names the Claude Code SESSION the launch came from —
# claude_pid, session_id and session_project — read from the nearest claude above this shell (comm or argv0 claude /
# claude.exe, as open-file.sh and remote-session-lib.sh find it) and its own session record (<its CLAUDE_CONFIG_DIR, else
# ours>/sessions/<pid>.json; the project is the record's cwd, a `.claude/worktrees/…` checkout as its project). The care
# watch (lib-care-idle.sh) wakes that session when the job ends while it sits idle: the night of 2026-12-25 a session
# ended its turn waiting on gate jobs whose EXIT_CODE went to a log nobody read. A launch from a plain shell, or in a
# container where the claude is not in /proc, records no session lines. Tests: TMUX_LAUNCH_PROC, TMUX_LAUNCH_START_PID,
# TMUX_LAUNCH_CC_DIR (test-tmux-launch-session.sh).
#
# Example:
#   tmux-launch.sh chaos-scan "Scanning _chaos" --log /tmp/scan.log "bash scan.sh"

set -euo pipefail

if [[ $# -lt 3 ]]; then
    echo "Usage: tmux-launch.sh <session-name> <gpi-label> [--log <path>] [--mem <SIZE>|none] [--service] <command>" >&2
    exit 1
fi

SESSION="$1"
LABEL="$2"
shift 2

# CFG-742: tmux forbids '.' and ':' in session names — the launch then reads as
# "session died immediately" with no hint why (seen 2026-10-07 with a name like "job-0.4").
if [[ "$SESSION" == *[.:]* ]]; then
    echo "tmux-launch: session name '$SESSION' may not contain '.' or ':' (tmux rejects them) — use e.g. '${SESSION//[.:]/-}'" >&2
    exit 2
fi

LOG_PATH=""
MEM=""
RESOURCE="" EXPECT="" FORCE="" WAIT_MAX="" ON_RELEASE="" SERVICE=""
while [[ $# -gt 1 ]]; do
    case "$1" in
        --log) LOG_PATH="$2"; shift 2 ;;
        # CFG-1100: a long-lived service (SearXNG, a dev server): registered as one, so the
        # statusline never shows it as a job.
        --service) SERVICE=1; shift ;;
        --mem) MEM="$2"; shift 2 ;;
        --resource) RESOURCE="$2"; shift 2 ;;
        --expect) EXPECT="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        --wait-max) WAIT_MAX="$2"; shift 2 ;;
        --on-release) ON_RELEASE="$2"; shift 2 ;;
        *) break ;;
    esac
done

COMMAND="${1:-}"
if [[ -z "$COMMAND" ]]; then
    echo "Usage: tmux-launch.sh <session-name> <gpi-label> [--log <path>] [--mem <SIZE>|none] [--service] <command>" >&2
    exit 1
fi
if [[ -n "$MEM" && "$MEM" != none && ! "$MEM" =~ ^[0-9]+[KMGT]?$ ]]; then
    echo "tmux-launch: --mem '$MEM' is not a size (e.g. 512M, 16G) or 'none'" >&2
    exit 2
fi

# CFG-1007: resolved HERE, from the caller — the same rule afd-res-lib applies — because the
# pane's own AFLEET_PROJECT would be the tmux server's.
PROJECT="${AFLEET_PROJECT:-$(basename "$PWD")}"

# ── CFG-996: one foreground claim (design §8 S1) ── the pane does the waiting.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RES_STATUS="" CLAIM_JSON="" RES_DIR="" RELEASE_ON_EXIT=0
if [[ -z "$RESOURCE" && -n "$EXPECT$FORCE$WAIT_MAX$ON_RELEASE" ]]; then
    echo "tmux-launch: --expect/--force/--wait-max/--on-release need --resource" >&2; exit 2
fi
if [[ -n "$RESOURCE" ]]; then
    RES_NAME="${RESOURCE%%=*}" RES_AMOUNT=""
    [[ "$RESOURCE" == *=* ]] && RES_AMOUNT="${RESOURCE#*=}"
    if [[ -z "$RES_NAME" || ( -n "$RES_AMOUNT" && ! "$RES_AMOUNT" =~ ^[0-9]+$ ) ]]; then
        echo "tmux-launch: --resource '$RESOURCE' is not RES[=AMOUNT] (e.g. gpu:wsl-4090=8192)" >&2; exit 2
    fi
    _res_lib="${AFD_RES_LIB:-$SCRIPT_DIR/../../afd/lib/afd-res-lib.sh}"
    [[ -f "$_res_lib" ]] || _res_lib="$HOME/.local/lib/afd-res-lib.sh"
    # shellcheck source=/dev/null
    source "$_res_lib" || { echo "tmux-launch: cannot load $_res_lib" >&2; exit 2; }
    _dur() { case "$1" in *d) echo $(( ${1%d} * 86400 ));; *h) echo $(( ${1%h} * 3600 ));; *m) echo $(( ${1%m} * 60 ));;
             *s) echo "${1%s}";; *) [[ "$1" =~ ^[0-9]+$ ]] && echo "$1" || return 1;; esac; }
    _claim=("$RES_NAME"); [[ -n "$RES_AMOUNT" ]] && _claim+=("$RES_AMOUNT")
    _claim+=(--job "$SESSION" --project "$PROJECT")
    if [[ -n "$EXPECT" ]]; then _s=$(_dur "$EXPECT") || { echo "tmux-launch: bad --expect '$EXPECT'" >&2; exit 2; }; _claim+=(--expect "$_s"); fi
    [[ -n "$FORCE" ]] && _claim+=(--force --reason "tmux-launch --force")
    _rc=0; CLAIM_JSON=$(afd_res_claim "${_claim[@]}" 2>/dev/null) || _rc=$?
    case $_rc in
        0)  RES_STATUS=", granted $RES_NAME${RES_AMOUNT:+ ($RES_AMOUNT)}" ;;
        10) RES_STATUS=", queued #$(_afd_res_field "$CLAIM_JSON" "d.get('position')") for $RES_NAME (the pane waits its turn)" ;;
        20) CLAIM_JSON=""; RES_STATUS=", AFD unreachable — no lease on $RES_NAME"
            echo "WARNING: tmux-launch: AFD unreachable — '$SESSION' starts without a lease on $RES_NAME (it registers once AFD answers)" >&2 ;;
        30) echo "tmux-launch: AFD rejected the token (401) — '$SESSION' not launched; fix ~/.afd-env" >&2; exit 2 ;;
        40) echo "tmux-launch: unknown resource '$RES_NAME' (a typo?) — not launched; 'afd res status' lists them" >&2; exit 2 ;;
        41) echo "tmux-launch: $RES_AMOUNT exceeds the capacity of $RES_NAME — not launched; --force starts it anyway" >&2; exit 2 ;;
        *)  echo "tmux-launch: claim on $RES_NAME failed (code $_rc) — not launched" >&2; exit 2 ;;
    esac
    if [[ -n "$CLAIM_JSON" ]]; then
        RELEASE_ON_EXIT=1   # until the pane is verified alive, the claim is ours to release
        trap '[[ $RELEASE_ON_EXIT == 1 ]] && afd_res_release "$(_afd_res_field "$CLAIM_JSON" "d[\"id\"]")" "$(_afd_res_field "$CLAIM_JSON" "d[\"secret\"]")" >/dev/null 2>&1' EXIT
    fi
fi

# default_mem_cap — MemAvailable - 4 GiB, capped at 75% of MemTotal, floor 1 GiB, in MiB
default_mem_cap() {
    local mi="${TMUX_LAUNCH_MEMINFO:-/proc/meminfo}" total avail cap ceil
    total=$(awk '/^MemTotal:/ {print $2}' "$mi" 2>/dev/null)
    avail=$(awk '/^MemAvailable:/ {print $2}' "$mi" 2>/dev/null)
    [[ -n "$total" && -n "$avail" ]] || return 1
    cap=$(( avail - 4194304 )); ceil=$(( total * 3 / 4 ))
    (( cap > ceil )) && cap=$ceil
    (( cap < 1048576 )) && cap=1048576
    echo "$(( cap / 1024 ))M"
}

# CFG-1437: the record `afx await-jobs <session>` resolves the session by — the absolute log, its exit file and
# `pane <pid> <start>` (the pane shell's pid and start time, when it could be read) — so it still finds them after
# the session and its GPI op are gone. Dropped with the old session and written right after the launch (a session
# that dies at once still resolves); a launch without --log leaves none, so a wait never reads an earlier run's
# files. Best-effort. Keep the format in step with await-jobs.sh.
JOBS_DIR="${TMUX_LAUNCH_JOBS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/tmux-jobs}"
record_job_log() {   # <session> <absolute log path>
    { mkdir -p "$JOBS_DIR" && { printf '%s\n%s\n' "$2" "$2.exit"
      [[ -n "$PANE_PID" ]] && printf 'pane %s %s\n' "$PANE_PID" "$PANE_START"; true; } > "$JOBS_DIR/$1.log-path"; } 2>/dev/null || true
}
ABS_LOG=""
if [[ -n "$LOG_PATH" ]]; then
    ABS_LOG="$LOG_PATH"; [[ "$ABS_LOG" == /* ]] || ABS_LOG="$PWD/$ABS_LOG"
fi
LAUNCH_ID="$(date +%s%N 2>/dev/null || date +%s)-$$"
PANE_PID="" PANE_START=""

# proc_start <pid> — its start time in clock ticks (/proc/<pid>/stat field 22; the name in field 2 may hold
# spaces); empty when unknown. pane_alive — the recorded pane shell still runs (same pid AND start: no reuse).
proc_start() { local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 0; s=${s##*) }; set -- $s; echo "${20:-}"; }
pane_alive() {
    [[ -n "$PANE_PID" ]] || return 1
    if [[ -d /proc/self ]]; then [[ -n "$PANE_START" && "$(proc_start "$PANE_PID")" == "$PANE_START" ]]
    else kill -0 "$PANE_PID" 2>/dev/null; fi
}

# exit_file_prelude <absolute log> <launch id> — pane code run before the job. _tlx <rc> appends the log's
# EXIT_CODE line and writes <log>.exit atomically, and only while <log>.meta still names this launch (a relaunch on
# the same log supersedes the old pane; a job that ignores the hang-up ends after the new launch cleared the log).
# _tlh <SIG> (the HUP/TERM/INT traps): note the first signal, ignore the rest in this shell, forward it to the
# process group — the job, tee, the wrapper around the job (which survives it) — HUP with CONT as the kernel does.
# The traps run at once because the pane WAITS for the job in the background (bash defers a trap until a
# foreground command returns); the shell then writes the file when the job has ended.
exit_file_prelude() {
    local l x m; l=$(printf '%q' "$1"); x=$(printf '%q' "$1.exit"); m=$(printf '%q' "$1.meta")
    printf '_tlx() { grep -qxF "launch_id: %s" %s 2>/dev/null || return 0; echo "EXIT_CODE: $1" >> %s; ' "$2" "$m" "$l"
    printf 'printf "%%s\\n" "exit $1${_tls:+ after $_tls}" > %s.tmp && mv -f %s.tmp %s; }; ' "$x" "$x" "$x"
    printf '_tls=""; _tlh() { [ -n "$_tls" ] && return 0; _tls=$1; trap "" HUP TERM INT; kill -s "$1" 0 2>/dev/null; '
    printf '[ "$1" = HUP ] && kill -s CONT 0 2>/dev/null; return 0; }; '
    printf 'trap "_tlh HUP" HUP; trap "_tlh TERM" TERM; trap "_tlh INT" INT; '
}

# relaunch_end_old — a relaunch ends the old job, not just its session (CFG-1463). kill-session hangs up the old
# pane, which forwards the hang-up to its job; a pane whose trap only noted it (tmux-launch from CFG-1437 to
# CFG-1463) kept its job alive, so the old pane's process group gets HUP + CONT here as well — what the kernel sends
# when a pane shell dies. Then up to TMUX_LAUNCH_RELAUNCH_WAIT s (default 5) for the old pane to write its last lines
# and go, before this launch clears and reuses the log. A job that ignores the hang-up runs on, as it always did.
relaunch_end_old() {
    local p panes=() pid start i left
    # `<name>:` — measured on tmux 3.4: `list-panes -t=<name>` for a session that does not exist answers with ANOTHER
    # session's panes (a prefix-sharing sibling's: this launch would hang up a stranger's job); `-t=<name>:` fails.
    while read -r p; do
        [[ "$p" =~ ^[0-9]+$ ]] && panes+=("$p $(proc_start "$p")")
    done < <(tmux list-panes -s -t="$SESSION:" -F '#{pane_pid}' 2>/dev/null || true)
    # `-t=` forces EXACT match. Plain `-t` falls back to PREFIX match, so launching
    # "job" while "job2" runs would kill "job2" (measured WSL 2026-09-17). CFG-616 family.
    tmux kill-session -t="$SESSION" 2>/dev/null || true
    [[ ${#panes[@]} -gt 0 ]] || return 0
    _same_proc() {   # <pid> <start> — still that process, and no zombie
        local s
        [[ -n "$2" ]] || { kill -0 "$1" 2>/dev/null; return; }
        s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
        s=${s##*) }; set -- "$2" $s
        [[ "$2" != Z && "${21:-}" == "$1" ]]
    }
    local wait_s="${TMUX_LAUNCH_RELAUNCH_WAIT:-5}"; [[ "$wait_s" =~ ^[0-9]+$ ]] || wait_s=5
    for p in "${panes[@]}"; do
        read -r pid start <<< "$p"
        _same_proc "$pid" "$start" || continue
        kill -s HUP -- "-$pid" 2>/dev/null || true
        kill -s CONT -- "-$pid" 2>/dev/null || true
    done
    for (( i = 0; i < wait_s * 5; i++ )); do
        left=0
        for p in "${panes[@]}"; do read -r pid start <<< "$p"; _same_proc "$pid" "$start" && left=1; done
        (( left )) || return 0
        sleep 0.2
    done
    return 0
}

relaunch_end_old
rm -f "$JOBS_DIR/$SESSION.log-path" 2>/dev/null || true

# Pre-create log file with header (before tmux starts)
#
# CFG-659: the command text MUST NOT go into the log. Callers are told to append
# a completion sentinel to this same log (`echo 'RSYNC DONE' >> $log`), so a
# header echoing the command verbatim put the sentinel in the log at launch —
# `grep -c 'RSYNC DONE'` then returned 1 from the first second and reported a
# still-running job as complete. The sentinel matched the line that ANNOUNCED
# the sentinel. Same defect class as the CFG-597 pgrep self-match and the
# CFG-616 `tmux -t` prefix match: a check that matches its own invocation.
# The command goes to a `<log>.meta` sidecar; the log only points at it.
precreate_log() {
    local log="$1" session="$2" cmd="$3"
    mkdir -p "$(dirname "$log")"
    rm -f "${log}.exit" "${log}.exit.tmp"   # CFG-1437: an earlier run's exit file never answers for this one
    {
        echo "=== tmux-launch ==="
        echo "Session: $session"
        echo "Started: $(date -Iseconds)"
        echo "Command logged to: ${log}.meta"
        echo "==================="
        echo ""
    } > "$log"
    {
        echo "session: $session"
        echo "started: $(date -Iseconds)"
        echo "launch_id: $LAUNCH_ID"
        echo "command: $cmd"
        echo "caller: $(caller_chain)"
        launcher_session   # Q-CFG-IDLE: the Claude Code session this launch came from, when there is one (an if: set -e is on)
        if [[ -n "$LAUNCH_SID" ]]; then printf 'claude_pid: %s\nsession_id: %s\nsession_project: %s\n' "$LAUNCH_CPID" "$LAUNCH_SID" "$LAUNCH_SPROJECT"; fi
    } > "${log}.meta"
}

# Q-CFG-IDLE: LAUNCH_CPID / LAUNCH_SID / LAUNCH_SPROJECT = the Claude Code session above this shell — the nearest ancestor whose
# comm or argv0 is claude / claude.exe (open-file.sh _afos_project's walk), its session record read from its own CLAUDE_CONFIG_DIR
# (/proc/<pid>/environ, readable: same user), else ours; empty when no claude is above us or it has no record. The project is the
# record's cwd, a `.claude/worktrees/…` checkout as its project (fleet-session.sh fs_label). Nothing is signalled or typed.
launcher_session() {
    local proc="${TMUX_LAUNCH_PROC:-/proc}" p="${TMUX_LAUNCH_START_PID:-$$}" i s comm a0 kv cfg="" rec out
    LAUNCH_CPID="" LAUNCH_SID="" LAUNCH_SPROJECT=""
    for i in $(seq 1 32); do   # every read tolerates a pid that vanished mid-walk: set -e is on, and a launch must never fail here
        [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 )) || return 0
        comm=$(cat "$proc/$p/comm" 2>/dev/null || true); a0=""; { IFS= read -r -d '' a0 < "$proc/$p/cmdline"; } 2>/dev/null || true; a0="${a0##*/}"
        case "$comm" in claude|claude.exe) break ;; esac
        case "$a0" in claude|claude.exe) break ;; esac
        s=$(cat "$proc/$p/stat" 2>/dev/null) || return 0; s="${s##*) }"; set -- $s; p="${2:-}"
    done
    (( i < 32 )) || return 0
    if [[ -r "$proc/$p/environ" ]]; then
        while IFS= read -r -d '' kv; do [[ "$kv" == CLAUDE_CONFIG_DIR=* ]] && { cfg="${kv#*=}"; break; }; done < "$proc/$p/environ" || true
    fi
    rec="${cfg:-${TMUX_LAUNCH_CC_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}}/sessions/$p.json"
    out=$(python3 -I -c 'import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print(d.get("sessionId", "")); print(d.get("cwd", ""))
except Exception:
    pass' "$rec" 2>/dev/null) || return 0
    LAUNCH_SID="${out%%$'\n'*}"; [[ -n "$LAUNCH_SID" && "$out" == *$'\n'* ]] || { LAUNCH_SID=""; return 0; }
    LAUNCH_CPID="$p"; LAUNCH_SPROJECT="${out#*$'\n'}"; LAUNCH_SPROJECT="${LAUNCH_SPROJECT%%/.claude/worktrees/*}"; LAUNCH_SPROJECT="${LAUNCH_SPROJECT##*/}"
    return 0
}

# CFG-1757: who started this launch — this shell's pid, then each parent up to pid 1 as "pid:command", joined by
# " < ", each command cut to 120 characters. A job that comes back after a kill names its source in its .meta.
caller_chain() {
    local p=$$ out="" n=0 c
    while [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 && n < 12 )); do
        c=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-120)
        out+="${out:+ < }$p:${c% }"
        p=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | awk '{print $2}'); n=$((n + 1))   # after "(comm) ": state ppid — a comm may hold spaces
    done
    printf '%s' "${out:-unknown}"
}

if [[ -n "$LOG_PATH" ]]; then
    precreate_log "$ABS_LOG" "$SESSION" "$COMMAND"
fi

# Wrap the job in a memory-capped user scope (CFG-741). The systemd-run path is resolved
# HERE and embedded: the pane runs in the tmux server's environment, not ours.
MEM_STATUS=""
if [[ "$MEM" != none ]]; then
    _sdrun="${TMUX_LAUNCH_SYSTEMD_RUN:-$(command -v systemd-run 2>/dev/null || true)}"
    [[ -z "$MEM" ]] && MEM=$(default_mem_cap || true)
    _probe=(); command -v timeout >/dev/null 2>&1 && _probe=(timeout 10)
    # systemd-run succeeding is not enough: without a delegated memory controller the
    # user manager accepts MemoryMax and silently does not enforce it.
    _uid=$(id -u)
    _ctl="${TMUX_LAUNCH_CGROUP_CONTROLLERS:-/sys/fs/cgroup/user.slice/user-$_uid.slice/user@$_uid.service/cgroup.controllers}"
    _delegated=1
    [[ -r "$_ctl" ]] && ! grep -qw memory "$_ctl" && _delegated=0
    if [[ -n "$MEM" && -n "$_sdrun" && $_delegated -eq 1 ]] && "${_probe[@]}" "$_sdrun" --user --scope -q -p MemoryMax=1G -- true >/dev/null 2>&1; then
        COMMAND="$_sdrun --user --scope -q -p MemoryMax=$MEM -p MemorySwapMax=0 -- bash -c $(printf '%q' "$COMMAND")"
        MEM_STATUS=", memory cap $MEM"
        [[ -n "$LOG_PATH" ]] && echo "memory_cap: $MEM" >> "${LOG_PATH}.meta"
    else
        _why="no working 'systemd-run --user'"; [[ $_delegated -eq 0 ]] && _why="memory controller not delegated to the user manager ($_ctl)"
        echo "WARNING: tmux-launch: $_why — '$SESSION' runs uncapped (a runaway can exhaust memory)" >&2
        MEM_STATUS=", uncapped"
        [[ -n "$LOG_PATH" ]] && echo "memory_cap: none ($_why)" >> "${LOG_PATH}.meta"
    fi
fi

# Register with GPI FIRST (the whole point of this wrapper)
# CFG-616: a failed registration must not fail the launch, but it must not be
# swallowed either — `2>/dev/null || true` plus an unconditional "GPI registered"
# reported success while the statusline never learned about the job.
# CFG-863: record the tmux session on the op, so SessionEnd (`gpi clear --dead`) and the
# statusline can tell a killed job from a quiet one without guessing from the op id.
GPI_ARGS=("$SESSION" "$LABEL" --tmux "$SESSION")
[[ -n "$LOG_PATH" ]] && GPI_ARGS+=(--log "$LOG_PATH")
[[ -n "$SERVICE" ]] && GPI_ARGS+=(--service)
GPI_STATUS="GPI registered"
if ! _gpi_err=$(gpi start "${GPI_ARGS[@]}" 2>&1 >/dev/null); then
    GPI_STATUS="GPI registration FAILED"
    echo "WARNING: $GPI_STATUS for '$SESSION': ${_gpi_err:-gpi exited non-zero}" >&2
fi

# CFG-616 (candidate fix, UNVERIFIED — the backlog item stays open): start tmux
# through setsid. The first background job of a session died a few minutes in when no
# server was running (measured on WSL 2026-09-15). setsid only changes the tmux
# CLIENT's session: tmux daemonizes its server itself, and on Linux the server already
# has ppid 1 and its own session without setsid, so this is harmless but not a proven
# cure — what reaps the job on WSL is unexplained. `setsid tmux start-server` alone
# would be a no-op anyway: with the default `exit-empty on` an empty server exits at
# once. A script's children are never process-group leaders, so setsid runs tmux in
# place (no fork) and the exit status is preserved. Where setsid does not exist
# (macOS), plain tmux is the only option.
TMUX_CMD=(tmux)
command -v setsid >/dev/null 2>&1 && TMUX_CMD=(setsid tmux)

# Launch tmux with exit code capture
launch_session() {
    local session="$1" command="$2" log_path="$3"
    if [[ -n "$log_path" ]]; then
        # The job runs in a background group the pane waits for, so the pane's traps run at once (CFG-1463). The group
        # passes on the job's exit code, which PIPESTATUS takes before tee masks it; it survives the forwarded signal
        # (its traps only note it; its children get the default dispositions back, and the job INT/QUIT, which bash
        # ignores in background commands) and keeps the pane's terminal as stdin (<&0: no /dev/null). The pane waits
        # again while a trapped signal interrupted wait (status > 128, group alive) — never on 127, "not a child", so
        # it cannot spin — then the EXIT_CODE line and the exit file (CFG-1437).
        "${TMUX_CMD[@]}" new-session -d -s "$session" ${SESSION_ENV[@]+"${SESSION_ENV[@]}"} \
            "$(exit_file_prelude "$ABS_LOG" "$LAUNCH_ID"){ trap : HUP TERM INT; trap - QUIT; (trap - HUP TERM INT QUIT; $command) 2>&1 | tee -a $log_path; exit \${PIPESTATUS[0]}; } <&0 & _tlp=\$!; while :; do wait \$_tlp; _rc=\$?; [ \$_rc -gt 128 ] && kill -0 \$_tlp 2>/dev/null || break; done; _tlx \$_rc$GPI_DONE"
    else
        "${TMUX_CMD[@]}" new-session -d -s "$session" ${SESSION_ENV[@]+"${SESSION_ENV[@]}"} "($command)$GPI_DONE"
    fi
}

# Mark the GPI op done when the command exits, or finished jobs linger in the statusline
# (2026-10-22: "[KC passkey suite ..." after the job had ended). gpi is resolved now, by absolute
# path, because the tmux server's PATH need not contain it.
GPI_BIN=$(command -v gpi 2>/dev/null || true)
GPI_DONE=""
[[ -n "$GPI_BIN" ]] && GPI_DONE="; $(printf '%q' "$GPI_BIN") done $(printf '%q' "$SESSION") >/dev/null 2>&1"

# CFG-996: wrap the (already scoped) job in lease-run.sh, so the wrapper stays OUTSIDE the job's
# cgroup and can release after a cgroup kill (§8 B3). The claim and the settings the pane needs
# (it inherits the tmux server's environment, not ours) go into 600-mode files in a 700 directory,
# which the pane deletes: the lease secret and the AFD token never appear on a command line.
if [[ -n "$RESOURCE" ]]; then
    RES_DIR="${XDG_RUNTIME_DIR:-/tmp}/tmux-launch"
    (umask 077; mkdir -p "$RES_DIR"); chmod 700 "$RES_DIR"
    _envf="$RES_DIR/$SESSION.env"
    (umask 077   # the umask must be set BEFORE the redirection creates the file
     { for _v in AFD_URL AFD_TOKEN AFD_RES_LIB AFD_RES_MACHINE AFD_RES_NVSMI LR_POLL_S LR_RENEW_S LR_STATE_DIR LR_NOTIFY_CMD LR_MEM_MARGIN; do
           [[ -n "${!_v:-}" ]] && printf 'export %s=%q\n' "$_v" "${!_v}"
       done
       [[ -n "$GPI_BIN" ]] && printf 'export LR_GPI_BIN=%q\n' "$GPI_BIN"
       true; } > "$_envf")
    _lr=(bash "${TMUX_LAUNCH_LEASE_RUN:-$SCRIPT_DIR/lease-run.sh}" --resource "$RESOURCE" --job "$SESSION" --project "$PROJECT")
    if [[ -n "$CLAIM_JSON" ]]; then
        (umask 077; printf '%s\n' "$CLAIM_JSON" > "$RES_DIR/$SESSION.lease")
        _lr+=(--lease-file "$RES_DIR/$SESSION.lease")
    fi
    [[ -n "$EXPECT" ]] && _lr+=(--expect "$EXPECT")
    [[ -n "$FORCE" ]] && _lr+=(--force)
    [[ -n "$WAIT_MAX" ]] && _lr+=(--wait-max "$WAIT_MAX")
    [[ -n "$ON_RELEASE" ]] && _lr+=(--on-release "$ON_RELEASE")
    [[ -n "$GPI_BIN" ]] && _lr+=(--gpi "$SESSION")
    COMMAND=". $(printf '%q' "$_envf"); rm -f $(printf '%q' "$_envf"); $(printf '%q ' "${_lr[@]}")-- bash -c $(printf '%q' "$COMMAND")"
fi

# CFG-1007: pin the caller's project on the session. new-session -e (tmux 3.2+) puts it in the
# SESSION environment, so later windows of the session get it too; older tmux has no such flag,
# so there the pane's command exports it — outermost, so lease-run and the job both see it.
tmux_has_session_env() {
    local v
    v=$(tmux -V 2>/dev/null) || return 1
    [[ "$v" =~ ([0-9]+)\.([0-9]+) ]] || return 0   # "tmux master": a source build, current
    (( BASH_REMATCH[1] > 3 || (BASH_REMATCH[1] == 3 && BASH_REMATCH[2] >= 2) ))
}
SESSION_ENV=()
if tmux_has_session_env; then
    SESSION_ENV=(-e "AFLEET_PROJECT=$PROJECT")
else
    COMMAND="export AFLEET_PROJECT=$(printf '%q' "$PROJECT"); $COMMAND"
fi

launch_session "$SESSION" "$COMMAND" "$LOG_PATH"
if [[ -n "$LOG_PATH" ]]; then
    PANE_PID=$(tmux list-panes -t="$SESSION:" -F '#{pane_pid}' 2>/dev/null | head -1 || true)
    [[ -n "$PANE_PID" ]] && PANE_START=$(proc_start "$PANE_PID")
    record_job_log "$SESSION" "$ABS_LOG"
fi

# Verify session survived (detect immediate death)
verify_session() {
    local session="$1" log_path="$2"
    sleep 1
    # `-t=` (exact): with plain `-t`, a prefix-sharing sibling session would answer
    # for ours and mask the death we are checking for.
    if ! tmux has-session -t="$session" 2>/dev/null; then
        local msg="ERROR: tmux session '$session' died immediately"
        [[ -n "$log_path" ]] && msg="$msg. Check $log_path"
        echo "$msg" >&2
        if [[ -n "$log_path" ]]; then
            echo "" >> "$log_path"
            echo "ERROR: Session died immediately after launch" >> "$log_path"
            # CFG-1437: session and pane gone and no exit file → the pane never ran its command
            if [[ ! -f "$ABS_LOG.exit" ]] && ! pane_alive; then
                { printf 'died at launch\n' > "$ABS_LOG.exit.tmp" && mv -f "$ABS_LOG.exit.tmp" "$ABS_LOG.exit"; } 2>/dev/null || true
            fi
        fi
        return 1
    fi
}

if ! verify_session "$SESSION" "$LOG_PATH"; then
    [[ -n "$RES_DIR" ]] && rm -f "$RES_DIR/$SESSION.lease" "$RES_DIR/$SESSION.env"
    exit 1   # the EXIT trap releases a foreground claim the dead pane never took over
fi
RELEASE_ON_EXIT=0   # the pane (lease-run) owns the lease now

# Record the launch so a later kill can PROVE ownership (CFG-694). A tmux pane is a child
# of the TMUX SERVER, not of the session that asked for it, so this is the only place the
# ownership is still known. Best-effort: a failure here must never fail a launch.
_registry="${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts/launch-registry.sh"
if [[ -f "$_registry" ]]; then
    _pane_pid=$(tmux list-panes -t="$SESSION:" -F '#{pane_pid}' 2>/dev/null | head -1)
    [[ -n "$_pane_pid" ]] && bash "$_registry" add "$_pane_pid" "tmux:$SESSION" "$COMMAND" 2>/dev/null || true
fi

echo "tmux '$SESSION' launched ($GPI_STATUS$MEM_STATUS$RES_STATUS)"
