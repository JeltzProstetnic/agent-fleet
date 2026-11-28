#!/usr/bin/env bash
# verify-tier2.sh — `afx verify-tier2`: the Tier 2 checks (full test suite + Podman E2E) as two background
# jobs, and their result (CFG-1093 P-E2E; MG Q-VT2-RUN (a), Q-VT2-SCOPE (a), 2026-11-27).
#
# Usage: verify-tier2.sh [--upgrade-path] | --status
#
#   (no option)     launch two tmux-launch.sh jobs for the repo and return at once:
#                     suite  setup/tests/run.sh
#                     e2e    sync.sh template-push --commit, then e2e-podman.sh --source <template>; a template
#                            clone (no setup/scripts/template-push.sh) skips the push and tests itself
#                   Without podman or a template checkout the E2E is unavailable: said so, not launched.
#                   Refused (3) while a job of the previous run still runs.
#   --upgrade-path  the E2E runs `--test upgrade-path`, and its pass also needs an `Upgraded:` line in the log
#                   (CFG-675 d: a green run alone does not prove the upgrade phase ran)
#   --status        one line per job: passed, FAILED (exit N), running, died, unavailable or not run, with the
#                   measured counts; then whether the repo's tree (tracked + untracked files) changed since launch
#
# Exit (launch):   0 launched · 1 a launch failed · 2 usage · 3 a job of the previous run still runs
# Exit (--status): 0 both passed on the unchanged tree · 1 a job failed or died · 3 a job still runs ·
#                  4 anything else: not run, unavailable, tree changed, files held from the template push,
#                  upgrade phase unproven
# State: $VT2_STATE/<repo-key>/ (default ${XDG_STATE_HOME:-~/.local/state}/afx-verify-tier2): run.env, one log per
# job and run (<job>-<run>.log, so an orphan of an earlier run cannot write into the current one), template-push.rc. Test overrides: VT2_LAUNCH (tmux-launch.sh), VT2_ALIVE (exit 0 when tmux session $1
# lives), VT2_SUITE, VT2_SYNC, VT2_E2E (scripts, run with bash), VT2_PODMAN (the podman looked up),
# VT2_TEMPLATE (default ~/agent-fleet).

set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SELF")"
REPO="${CONFIG_REPO:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

usage() { sed -n '5p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }
say() { printf 'verify-tier2: %s\n' "$*"; }
strip_ansi() { sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g"; }

# ── The E2E job (runs inside tmux; everything it needs comes as arguments) ───

job_e2e() {  # --repo R --state S --source D [--push] [--upgrade-path]
    local repo="" state="" source="" push=0 upgrade=0 rc=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --repo) repo="$2"; shift 2 ;;
            --state) state="$2"; shift 2 ;;
            --source) source="$2"; shift 2 ;;
            --push) push=1; shift ;;
            --upgrade-path) upgrade=1; shift ;;
            *) echo "verify-tier2 --job-e2e: unknown argument $1" >&2; return 2 ;;
        esac
    done
    if (( push )); then
        echo "── git pull --ff-only in $source"
        if ! git -C "$source" pull --ff-only < /dev/null; then
            echo "the template at $source cannot fast-forward: pull failed, so nothing was pushed and the E2E did not run"
            return 1
        fi
        echo "── sync.sh template-push --commit --template-dir $source"
        bash "${VT2_SYNC:-$repo/sync.sh}" template-push --commit --template-dir "$source" || rc=$?
        echo "$rc" > "$state/template-push.rc"
        if (( rc != 0 && rc != 3 )); then
            echo "template-push exited $rc: nothing was pushed, so the E2E did not run"
            return "$rc"
        fi
    fi
    local args=(--source "$source")
    (( upgrade )) && args+=(--test upgrade-path)
    echo "── e2e-podman.sh ${args[*]}"
    bash "${VT2_E2E:-$repo/setup/scripts/e2e-podman.sh}" "${args[@]}"
}

if [[ "${1:-}" == --job-e2e ]]; then shift; job_e2e "$@" < /dev/null; exit $?; fi

# ── State ────────────────────────────────────────────────────────────────────

NAME="$(basename "$REPO")"; NAME="${NAME//[^A-Za-z0-9_-]/-}"
KEY="$NAME-$(printf '%s' "$REPO" | cksum | awk '{print $1}')"
STATE="${VT2_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/afx-verify-tier2}/$KEY"
RUNENV="$STATE/run.env"
TEMPLATE="${VT2_TEMPLATE:-$HOME/agent-fleet}"

env_get() { [[ -f "$RUNENV" ]] && sed -n "s/^$1=//p" "$RUNENV" | tail -1; }

alive() {
    if [[ -n "${VT2_ALIVE:-}" ]]; then bash "$VT2_ALIVE" "$1"; else tmux has-session -t="$1" 2>/dev/null; fi
}

# Exit code tmux-launch.sh appended to a job's log: its LAST non-empty line, never an EXIT_CODE line the job
# printed itself ("" while it runs or when it died).
log_rc() { [[ -f "$1" ]] && awk 'NF { l = $0 } END { if (l ~ /^EXIT_CODE: -?[0-9]+$/) print $2 }' "$1"; }

# State the session protocol and other sessions rewrite all day; no test reads it from the repo (checked
# 2026-11-28; cross-project/contacts.md IS read, so it stays in), so an edit to it never makes a run stale.
SESSION_STATE=(session-context.md session-history.md next-session-task.md backlog.md docs/session-log.md
    cross-project/dashboard-cache.md cross-project/inbox)

# Tree fingerprint "<short HEAD> <tree>": a tree object of every tracked and untracked (not ignored) file
# but SESSION_STATE, built in a copy of the index so the repo's own index is never written. `git add -A` does
# write blobs and the tree into the object store; nothing references them, so a `git gc` two weeks on may prune
# them, and changed_files then lists nothing (the staleness verdict itself does not need them).
fingerprint() {
    local head idx tree
    head="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null)" || { echo "no-git -"; return; }
    idx="$(mktemp)"
    cp "$(git -C "$REPO" rev-parse --path-format=absolute --git-path index)" "$idx" 2>/dev/null \
        || GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree HEAD
    tree="$(export GIT_INDEX_FILE="$idx"; git -C "$REPO" add -A >/dev/null 2>&1 \
        && git -C "$REPO" rm -rq --cached --ignore-unmatch -- "${SESSION_STATE[@]}" >/dev/null 2>&1 \
        && git -C "$REPO" write-tree)"
    rm -f "$idx"
    echo "$head ${tree:--}"
}

short_fp() { local h t; read -r h t <<<"$1"; echo "$h ${t:0:12}"; }

# ── Launch ───────────────────────────────────────────────────────────────────

# A job of the previous run that has no exit code yet and whose session lives.
running_job() {
    local job s
    for job in suite e2e; do
        s="$(env_get "${job}_session")"
        [[ -n "$s" && "$(env_get "${job}_launch")" == ok ]] || continue
        [[ -z "$(log_rc "$(env_get "${job}_log")")" ]] && alive "$s" && { echo "$job ($s)"; return 0; }
    done
    return 1
}

launch_job() {  # <job> <label> <command> — 0 when tmux-launch.sh started it
    local s="vt2-$1-$KEY" log="$STATE/$1-$RUN.log"
    printf '%s_session=%s\n%s_log=%s\n' "$1" "$s" "$1" "$log" >> "$RUNENV"
    if bash "${VT2_LAUNCH:-$SCRIPT_DIR/tmux-launch.sh}" "$s" "$2" --log "$log" "$3"; then
        echo "${1}_launch=ok" >> "$RUNENV"; say "launched $1 → $s (log $log)"; return 0
    fi
    echo "${1}_launch=failed" >> "$RUNENV"; say "FAILED to launch $1"; return 1
}

# Where the E2E's source comes from: sets E2E_SOURCE, E2E_PUSH, and E2E_WHY ("" when the E2E can run here).
e2e_plan() {
    E2E_PUSH=0 E2E_SOURCE="$REPO" E2E_WHY=""
    command -v "${VT2_PODMAN:-podman}" >/dev/null 2>&1 || { E2E_WHY="podman not found"; return; }
    if [[ -f "$REPO/setup/scripts/template-push.sh" ]]; then
        E2E_PUSH=1 E2E_SOURCE="$TEMPLATE"
        git -C "$TEMPLATE" rev-parse --git-dir >/dev/null 2>&1 || E2E_WHY="no template checkout at $TEMPLATE"
    fi
}

launch() {  # [--upgrade-path]
    local upgrade=0 r rc=0 cmd
    while [[ $# -gt 0 ]]; do
        case "$1" in --upgrade-path) upgrade=1; shift ;; *) usage ;; esac
    done
    mkdir -p "$STATE"
    if r="$(running_job)"; then
        say "refused — $r from the previous run is still running; read it with: afx verify-tier2 --status"
        exit 3
    fi
    rm -f "$STATE"/suite*.log* "$STATE"/e2e*.log* "$STATE/template-push.rc"
    RUN="$(date +%s)-$$"
    printf 'launched_at=%s\nfingerprint=%s\nupgrade_path=%s\n' "${RUN%-*}" "$(fingerprint)" "$upgrade" > "$RUNENV"
    cmd="$(printf 'cd %q && bash %q < /dev/null' "$REPO" "${VT2_SUITE:-$REPO/setup/tests/run.sh}")"
    launch_job suite "Tier 2: test suite ($NAME)" "$cmd" || rc=1
    e2e_plan
    if [[ -n "$E2E_WHY" ]]; then
        printf 'e2e_unavailable=%s\n' "$E2E_WHY" >> "$RUNENV"
        say "e2e unavailable — $E2E_WHY; not launched"
    else
        cmd="$(printf 'bash %q --job-e2e --repo %q --state %q --source %q' "$SELF" "$REPO" "$STATE" "$E2E_SOURCE")"
        (( E2E_PUSH )) && cmd+=" --push"
        (( upgrade )) && cmd+=" --upgrade-path"
        launch_job e2e "Tier 2: E2E ($NAME)" "$cmd" || rc=1
    fi
    say "tree at launch: $(short_fp "$(env_get fingerprint)")"
    say "read the result with: afx verify-tier2 --status"
    return "$rc"
}

# ── Status ───────────────────────────────────────────────────────────────────

summary() {  # <job> <log> — the measured counts the job printed
    if [[ "$1" == suite ]]; then
        strip_ansi < "$2" | awk '/Test Suites: [0-9]+ total/ { t = $3 } /^ *Passed: [0-9]+/ { p = $2 }
            /^ *Failed: [0-9]+/ { f = $2 } END { if (t != "") printf "%s suites, %s passed%s", t, p + 0, (f != "" ? ", " f " failed" : "") }'
    else
        strip_ansi < "$2" | sed -n 's/^E2E Summary: //p' | tail -1
    fi
}

tail_log() { strip_ansi < "$1" | grep -av '^EXIT_CODE: ' | awk 'NF' | tail -8 | sed 's/^/      /'; }

CLASS=0  # worst class seen: 0 pass · 4 other · 3 running · 1 failed
worse() { case "$1" in 1) CLASS=1 ;; 3) [[ $CLASS == 1 ]] || CLASS=3 ;; 4) [[ $CLASS == 0 ]] && CLASS=4 ;; esac; }

job_status() {  # <job>
    local job="$1" log s rc started
    log="$(env_get "${job}_log")"
    s="$(env_get "${job}_session")"
    if [[ "$job" == e2e && -n "$(env_get e2e_unavailable)" ]]; then
        echo "  e2e: unavailable — $(env_get e2e_unavailable)"; worse 4; return
    fi
    if [[ "$(env_get "${job}_launch")" == failed ]]; then echo "  $job: FAILED to launch"; worse 1; return; fi
    rc="$(log_rc "$log")"
    if [[ "$rc" == 0 ]]; then
        echo "  $job: passed — $(summary "$job" "$log")"
    elif [[ -n "$rc" ]]; then
        echo "  $job: FAILED (exit $rc) — $(summary "$job" "$log")"; tail_log "$log"; worse 1
    elif [[ -n "$s" ]] && alive "$s"; then
        started="$(env_get launched_at)"
        echo "  $job: running ($(( ($(date +%s) - ${started:-0}) / 60 )) min) — tmux session $s"; worse 3
    else
        echo "  $job: died — no exit code in $log and session $s is gone"; [[ -f "$log" ]] && tail_log "$log"; worse 1
    fi
}

e2e_notes() {
    local log; log="$(env_get e2e_log)"
    if [[ "$(cat "$STATE/template-push.rc" 2>/dev/null)" == 3 ]]; then
        echo "  note: template-push held files (exit 3), so the E2E tested a template without them — see $log"; worse 4
    fi
    if [[ "$(env_get upgrade_path)" == 1 && "$(log_rc "$log")" == 0 ]] && ! grep -aq 'Upgraded:' "$log"; then
        echo "  note: upgrade-path E2E passed but its log has no 'Upgraded:' line (an 'already up to date' run passes too) — the upgrade phase is unproven"; worse 4
    fi
}

changed_files() {  # <then> <now> — the paths that differ (first 8), while both trees are in the object store
    local list n
    list="$(git -C "$REPO" diff-tree -r --name-only "${1#* }" "${2#* }" 2>/dev/null)" || return 0
    [[ -n "$list" ]] || return 0
    head -8 <<<"$list" | sed 's/^/      changed: /'
    n="$(wc -l <<<"$list")"
    (( n > 8 )) && echo "      … $(( n - 8 )) more"
    return 0
}

status() {
    [[ $# -eq 0 ]] || usage
    if [[ ! -f "$RUNENV" ]]; then
        say "not run for $REPO — start it with: afx verify-tier2"
        echo "  suite: not run"; echo "  e2e: not run"; exit 4
    fi
    local then now
    then="$(env_get fingerprint)"
    say "launched $(date -d "@$(env_get launched_at)" '+%Y-%m-%d %H:%M' 2>/dev/null || env_get launched_at) on $(short_fp "$then")$([[ "$(env_get upgrade_path)" == 1 ]] && echo ' (upgrade-path)')"
    job_status suite
    job_status e2e
    e2e_notes
    now="$(fingerprint)"
    if [[ "${now#* }" == "${then#* }" ]]; then
        echo "  tree: unchanged since launch"
    else
        echo "  tree: CHANGED since launch ($(short_fp "$then") → $(short_fp "$now")) — these results are not for the current tree; run afx verify-tier2 again"
        changed_files "$then" "$now"
        worse 4
    fi
    exit "$CLASS"
}

case "${1:-}" in
    --status) shift; status "$@" ;;
    -h|--help) usage ;;
    *) launch "$@"; exit $? ;;
esac
