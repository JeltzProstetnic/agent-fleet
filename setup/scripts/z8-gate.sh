#!/usr/bin/env bash
# z8-gate.sh — run a test gate (run.sh, AFOS pytest, Podman E2E) on a remote build host (the "gate host", named after
# the first fleet's Z8 server); the log and EXIT_CODE stay local
#
# Usage: z8-gate.sh <tree> <suite> [--log <local-log>] [--host <ssh-host>] [-- <extra suite args>…]
#   <tree>   a local checkout or linked worktree (the config repo, or the template for E2E)
#   <suite>  runsh  bash setup/tests/run.sh [extra]
#            afos   python3 -I -m pytest prototypes/aos-shell/tests [extra]
#            e2e    bash setup/scripts/e2e-podman.sh --source <the synced tree> [extra]  (e.g. -- --test afos)
#   --log    default /tmp/z8-gate-<tree basename>-<suite>.log
#   --host   ssh host; else $Z8_GATE_HOST, else this machine's setting — env.Z8_GATE_HOST in its settings overlay
#            setup/config/machines/<machine>/settings.json (the machine from machine-map.conf or FLEET_MACHINE), read
#            from the file, so a tmux server or shell started before the setting existed still finds it. NO default:
#            with no host anywhere the gate refuses in one line (exit 2) and contacts nothing — it never guesses.
# Env: Z8_GATE_REMOTE_BASE  remote parent dir (default ~/z8-gate); the tree lands in <base>/<tree basename>-<suite>
#
# CFG-1424 (lrn F2, owner 2026-12-10): the PC kept running long gates while the 80-core Z8 idled. This runs the gate
# there and writes what a local tmux-launch job writes: the output streamed into a LOCAL log whose anchored last line
# is `EXIT_CODE: <rc>` (rc = the remote suite's exit code; 255 when ssh, rsync or the remote git setup fails, after a
# `z8-gate: …` line saying which). Foreground on purpose — launch it with tmux-launch, giving tmux-launch NO log or a
# different one (the same file would get two writers and two EXIT_CODE lines; that is refused with exit 2):
#   afx tmux-launch gate-runsh "gate run.sh" --log /tmp/gate-runsh.tmux.log "afx z8-gate <repo> runsh"
#   then wait for ^EXIT_CODE: in /tmp/z8-gate-<repo basename>-runsh.log
#
# What reaches the Z8: the working tree as git sees it — tracked and untracked-not-ignored files, uncommitted edits
# included, never git-ignored ones (plaintext secrets, state, tmp/) — plus the git HISTORY, because suites read it
# (run.sh: `git show <sha>:…` in test-deploy-cfg838, clones of the tree in test-project-conformance; e2e-podman.sh
# packs the tree with git ls-files). Only objects/, refs/, packed-refs and info/exclude of the git dir are copied —
# never .git/config (its remote URL can carry a token), hooks, index, logs or other worktrees' admin dirs. The Z8
# then sets HEAD to the local HEAD (and branch) and rebuilds the index from it, so `git status` there shows the same
# uncommitted edits. node_modules never travels (a worktree's is a symlink to this machine, and native modules are
# per Node ABI): for runsh the Z8 runs `npm ci` in afd/server once per package-lock.json + node version. node is not
# on a non-interactive ssh PATH where it comes from nvm (the Z8, measured 2026-12-10), so every suite runs with the
# newest ~/.nvm/versions/node/*/bin (version-sorted) first on PATH; PATH stays as it is where no nvm dir exists.
set -uo pipefail

SUITES="runsh afos e2e"
HOST="" LOG="" LOG_GIVEN="" TREE="" SUITE="" NAME="" RDIR="" MACHINE=""
EXTRA=() POS=()
SSH_OPTS=(-o BatchMode=yes -o ServerAliveInterval=60)
TMPF=""

usage() {
    cat <<'EOF'
Usage: z8-gate.sh <tree> <suite> [--log <local-log>] [--host <ssh-host>] [-- <extra suite args>…]
  suites: runsh (setup/tests/run.sh) · afos (AFOS pytest) · e2e (e2e-podman.sh --source <synced tree>)
  host:   --host, else $Z8_GATE_HOST, else env.Z8_GATE_HOST in setup/config/machines/<machine>/settings.json; no default
  remote dir: ${Z8_GATE_REMOTE_BASE:-~/z8-gate}/<tree>-<suite>
  log:    --log, else /tmp/z8-gate-<tree>-<suite>.log — its last line is EXIT_CODE: <rc>
EOF
}

# is_tmux_log <file> — tmux-launch pre-created it, so it is tmux-launch's to write
is_tmux_log() { [[ -f "$1" ]] && [[ "$(head -n 1 "$1" 2>/dev/null)" == "=== tmux-launch ===" ]]; }

# die_usage <message> — exit 2 before anything is contacted; into the log only when one was named explicitly (so a
# waiter on it does not read a previous run's EXIT_CODE), never into tmux-launch's
die_usage() {
    echo "z8-gate: $1" >&2
    usage >&2
    if [[ -n "$LOG_GIVEN" ]] && ! is_tmux_log "$LOG"; then
        { echo "z8-gate: $1"; echo "EXIT_CODE: 2"; } > "$LOG" 2>/dev/null || true
    fi
    exit 2
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --log)  [[ $# -ge 2 ]] || die_usage "--log needs a path"; LOG="$2"; LOG_GIVEN=1; shift 2 ;;
            --host) [[ $# -ge 2 ]] || die_usage "--host needs a name"; HOST="$2"; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            --) shift; EXTRA=("$@"); break ;;
            -*) die_usage "unknown option '$1'" ;;
            *) POS+=("$1"); shift ;;
        esac
    done
    [[ ${#POS[@]} -eq 2 ]] || die_usage "need exactly <tree> and <suite> (got ${#POS[@]} argument(s))"
    TREE="${POS[0]}" SUITE="${POS[1]}"
    [[ " $SUITES " == *" $SUITE "* ]] || die_usage "unknown suite '$SUITE' (one of: $SUITES)"
    [[ -d "$TREE" ]] || die_usage "tree '$TREE' is not a directory"
    TREE="$(cd "$TREE" && pwd -P)"
}

# machine_setting — "<machine><TAB><host>": this machine's overlay name (sync-lib's detect_machine_dir: FLEET_MACHINE,
# else machine-map.conf) in the fleet repo this script lives in, and env.Z8_GATE_HOST of its settings.json; each part
# empty when there is none. Read from the file (CFG-1424 B1), not only from the environment Claude Code builds from it.
machine_setting() {
    local repo machine="" file host=""
    repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)" || repo=""
    if [[ -n "$repo" && -f "$repo/sync-lib/common.sh" ]]; then
        machine=$(SCRIPT_DIR="$repo" bash -c 'source "$SCRIPT_DIR/sync-lib/common.sh" >/dev/null 2>&1; detect_machine_dir' \
            2>/dev/null) || machine=""
    fi
    file="$repo/setup/config/machines/$machine/settings.json"
    if [[ -n "$machine" && -f "$file" ]]; then
        host=$(python3 -I -c 'import json, sys
v = (json.load(open(sys.argv[1])).get("env") or {}).get("Z8_GATE_HOST")
print(v if isinstance(v, str) else "")' "$file" 2>/dev/null) || host=""
    fi
    printf '%s\t%s\n' "$machine" "$host"
}

# refuse <line> — exit 2 with ONE line on stderr and, unless the log is tmux-launch's, the same line plus
# EXIT_CODE: 2 as the whole log (a waiter never reads an older run's code); nothing has been contacted
refuse() {
    echo "z8-gate: $1" >&2
    if ! is_tmux_log "$LOG"; then
        mkdir -p "$(dirname "$LOG")" 2>/dev/null
        { echo "z8-gate: $1"; echo "EXIT_CODE: 2"; } > "$LOG" 2>/dev/null || true
    fi
    exit 2
}

# check_host — a gate host is configured, and it is a plain ssh host ([user@]name) that ssh cannot read as an option
check_host() {
    local where="no machine overlay matches this host"
    [[ -n "$MACHINE" ]] && where="this machine's overlay is '$MACHINE'"
    [[ -n "$HOST" ]] || refuse "no gate host configured ($where) — pass --host <ssh-host>, set Z8_GATE_HOST, or set env.Z8_GATE_HOST in setup/config/machines/${MACHINE:-<machine>}/settings.json; nothing was run"
    [[ "$HOST" =~ ^[A-Za-z0-9_][A-Za-z0-9._@-]*$ ]] \
        || refuse "'$HOST' is not a valid ssh host ([user@]name of letters, digits and . _ - @; no leading '-', space or ':') — nothing was run"
}

# resolve_target — host (--host, $Z8_GATE_HOST, the machine setting; no default), scratch name, remote dir
# (home-relative unless the base is absolute), log path
resolve_target() {
    local base setting
    [[ -n "$HOST" ]] || HOST="${Z8_GATE_HOST:-}"
    if [[ -z "$HOST" ]]; then
        setting="$(machine_setting)"
        MACHINE="${setting%%$'\t'*}" HOST="${setting#*$'\t'}"
    fi
    NAME="$(basename "$TREE")-$SUITE"
    NAME="${NAME//[^A-Za-z0-9._-]/-}"
    base="${Z8_GATE_REMOTE_BASE:-z8-gate}"
    [[ "$base" == "~" ]] && base="."
    base="${base#\~/}"
    base="${base%/}"
    RDIR="$base/$NAME"
    LOG="${LOG:-/tmp/z8-gate-$NAME.log}"
}

# say <text> — one `z8-gate:` line to stdout and the log
say() { echo "z8-gate: $*" | tee -a "$LOG"; }

# finish <rc> [reason] — the reason line, then the anchored last line, then exit rc
finish() {
    local rc="$1"
    [[ -n "${2:-}" ]] && say "$2"
    echo "EXIT_CODE: $rc" >> "$LOG"
    echo "z8-gate: finished with exit code $rc — log $LOG"
    exit "$rc"
}

# init_log — refuse tmux-launch's own log (two writers), else start a fresh one with a header
init_log() {
    mkdir -p "$(dirname "$LOG")" 2>/dev/null || die_usage "cannot create the log's directory for '$LOG'"
    if is_tmux_log "$LOG"; then
        echo "z8-gate: $LOG is tmux-launch's own log — give z8-gate a different --log (or tmux-launch none)" >&2
        exit 2
    fi
    {
        echo "=== z8-gate ==="
        echo "Host: $HOST"
        echo "Tree: $TREE${SHA:+ (HEAD ${SHA:0:12}${BRANCH:+ on $BRANCH})}"
        echo "Suite: $SUITE${EXTRA[0]+ (extra: ${EXTRA[*]})}"
        echo "Remote dir: $RDIR (relative paths are under the remote home)"
        echo "Started: $(date -Iseconds)"
        echo "==============="
    } > "$LOG" || die_usage "cannot write the log '$LOG'"
    echo "z8-gate: $SUITE of $TREE on $HOST — log $LOG"
}

# git_info — SHA, BRANCH and the absolute common git dir of the tree; all empty when it is not a git tree
SHA="" BRANCH="" GITDIR=""
git_info() {
    git -C "$TREE" rev-parse --git-dir >/dev/null 2>&1 || return 0
    SHA="$(git -C "$TREE" rev-parse HEAD 2>/dev/null)" || { SHA=""; return 0; }
    BRANCH="$(git -C "$TREE" symbolic-ref -q --short HEAD 2>/dev/null || true)"
    GITDIR="$(git -C "$TREE" rev-parse --git-common-dir 2>/dev/null)"
    [[ "$GITDIR" == /* ]] || GITDIR="$TREE/$GITDIR"
}

# write_filters — two rsync merge files: what of the tree stays here, and which parts of the git dir go
write_filters() {
    TMPF="$(mktemp -d "${TMPDIR:-/tmp}/z8-gate.XXXXXX")" || finish 255 "cannot create a temp dir — suite not run"
    trap 'rm -rf "$TMPF"' EXIT
    {
        printf -- '- %s\n' /.git /tmp/ node_modules/ /.claude/worktrees/ __pycache__/ .pytest_cache/
        if [[ -n "$SHA" ]]; then
            git -C "$TREE" ls-files -z -o -i --exclude-standard --directory 2>/dev/null \
                | while IFS= read -r -d '' f; do [[ "$f" == *$'\n'* ]] || printf -- '- /%s\n' "$f"; done
        fi
    } > "$TMPF/tree.filter"
    printf -- '%s\n' '- /objects/info/alternates' '+ /objects/***' '+ /refs/***' '+ /packed-refs' \
        '+ /shallow' '+ /info/' '+ /info/exclude' '- *' > "$TMPF/git.filter"
}

# sq <word> — single-quoted for the remote POSIX shell
sq() { printf "'%s'" "${1//\'/\'\\\'\'}"; }

# run_logged <cmd…> — stream stdout+stderr into the log (and stdout); returns the command's rc
run_logged() {
    "$@" 2>&1 | tee -a "$LOG"
    return "${PIPESTATUS[0]}"
}

# sync_to_z8 — remote dir, the tree, then the git dir; any failure ends the run with 255 before the suite
sync_to_z8() {
    local rc=0 rsh="ssh ${SSH_OPTS[*]}"
    run_logged ssh -n "${SSH_OPTS[@]}" "$HOST" "mkdir -p -- $(sq "$RDIR")" || rc=$?
    [[ $rc -eq 0 ]] || finish 255 "ssh to $HOST failed (exit $rc) creating $RDIR — host unreachable? suite not run"
    run_logged rsync -a --delete -e "$rsh" "--filter=merge $TMPF/tree.filter" "$TREE/" "$HOST:$RDIR/" || rc=$?
    [[ $rc -eq 0 ]] || finish 255 "rsync of $TREE to $HOST:$RDIR failed (rsync exit $rc) — suite not run"
    say "synced the working tree to $HOST:$RDIR"
    [[ -n "$SHA" ]] || return 0
    run_logged rsync -a --delete -e "$rsh" "--filter=merge $TMPF/git.filter" "$GITDIR/" "$HOST:$RDIR/.git/" || rc=$?
    [[ $rc -eq 0 ]] || finish 255 "rsync of the git history ($GITDIR) to $HOST:$RDIR/.git failed (rsync exit $rc) — suite not run"
    say "synced the git history (HEAD ${SHA:0:12})"
}

# suite_cmd — the suite's argv, run from the synced tree's root on the Z8
suite_cmd() {
    case "$SUITE" in
        runsh) CMD=(bash setup/tests/run.sh) ;;
        afos)  CMD=(python3 -I -m pytest prototypes/aos-shell/tests) ;;   # -I: CFG-1431 (tests/conftest.py sets the path)
        e2e)   CMD=(bash setup/scripts/e2e-podman.sh --source .) ;;
    esac
    CMD+=(${EXTRA[@]+"${EXTRA[@]}"})
}

# remote_script — what the Z8 runs: $1 dir, $2 sha ('' = no git), $3 branch, $4 prep ('npm' or ''), $5… the suite.
# Setup failures exit 255 with a `z8-gate:` line; the suite is exec'd, so its rc is ssh's rc.
remote_script() {
    cat <<'EOS'
dir=$1 sha=$2 branch=$3 prep=$4; shift 4
cd -- "$dir" || { echo "z8-gate: remote dir $dir is missing on $(uname -n)"; exit 255; }
nvm_bin=$(printf '%s\n' "$HOME"/.nvm/versions/node/*/bin | sort -V | tail -n 1)
if [ -d "$nvm_bin" ]; then PATH="$nvm_bin:$PATH"; export PATH; fi
if [ -n "$sha" ]; then
    [ -f .git/config ] || git config --file .git/config core.bare false || exit 255
    printf '%s\n' "$sha" > .git/HEAD
    if [ -n "$branch" ]; then
        git update-ref "refs/heads/$branch" "$sha" && git symbolic-ref HEAD "refs/heads/$branch" \
            || { echo "z8-gate: could not point $branch at $sha on $(uname -n)"; exit 255; }
    fi
    git reset -q || { echo "z8-gate: git could not load $sha on $(uname -n) — suite not run"; exit 255; }
fi
if [ "$prep" = npm ] && [ -f afd/server/package.json ]; then
    if command -v npm >/dev/null 2>&1; then
        lock=afd/server/package-lock.json; [ -f "$lock" ] || lock=afd/server/package.json
        stamp=afd/server/node_modules/.z8-gate-stamp
        if ! { cat "$lock"; node --version 2>&1; } | cmp -s - "$stamp" 2>/dev/null; then
            echo "z8-gate: installing afd/server dependencies (npm ci)"
            if npm ci --prefix afd/server --no-audit --no-fund; then
                { cat "$lock"; node --version 2>&1; } > "$stamp"
            else echo "z8-gate: npm ci failed — run.sh will report afd-deps"; fi
        fi
    else echo "z8-gate: npm is not on PATH on $(uname -n) — run.sh will report afd-deps"; fi
fi
echo "z8-gate: on $(uname -n) in $PWD: $*"
exec "$@"
EOS
}

# run_remote — the suite over ssh, streamed into the log; ends the run with the suite's rc
run_remote() {
    local prep="" remote w rc=0
    [[ "$SUITE" == runsh ]] && prep=npm
    suite_cmd
    remote="bash -lc $(sq "$(remote_script)") z8-gate"
    for w in "$RDIR" "$SHA" "$BRANCH" "$prep" "${CMD[@]}"; do remote+=" $(sq "$w")"; done
    run_logged ssh -n "${SSH_OPTS[@]}" "$HOST" "$remote" || rc=$?
    [[ $rc -eq 255 ]] && finish 255 "ssh to $HOST ended with 255 — the connection failed, or the remote setup did (see above)"
    [[ "$SUITE" == e2e && $rc -eq 0 ]] && record_e2e_marker
    finish "$rc"
}

# record_e2e_marker — a passing E2E on the gate host counts for anti-lockout-check.sh here (owner, Q-1424-BUILDER-3):
# the same marker e2e-podman.sh writes after a local pass, with the host and the synced tree it tested
record_e2e_marker() {
    local marker="${ANTILOCKOUT_E2E_MARKER:-$HOME/.claude/.last-e2e-run}" dirty=no
    [[ -n "$(git -C "$TREE" status --porcelain 2>/dev/null)" ]] && dirty=yes
    mkdir -p "$(dirname "$marker")" 2>/dev/null || true
    printf '%s source=%s:%s head=%s dirty=%s host=%s\n' "$(date -Iseconds)" "$HOST" "$RDIR" "${SHA:0:7}" "$dirty" "$HOST" \
        > "$marker" 2>/dev/null && say "recorded the E2E pass for anti-lockout-check: $marker"
}

main() {
    parse_args "$@"
    resolve_target
    check_host
    git_info
    init_log
    write_filters
    sync_to_z8
    run_remote
}

main "$@"
