#!/usr/bin/env bash
# lib-project-push.sh — push a PROJECT repo's SessionEnd rotation commit (CFG-1446).
#
# Sourced by config-auto-sync.sh (Phase 2). Phase 2 commits "Auto-sync: session rotation"
# in the project the session ran in, and for its whole life it never pushed that commit
# ("Does NOT push (avoids dual-remote/auth issues)"): every clean end/cls left the project
# one ahead of its remote until somebody pushed by hand (measured 7 times 2026-12-11..18).
#
# The push runs DETACHED (setsid, its own session and process group): the hook shares a
# 60 s SessionEnd cap with the config repo's lock wait, commit and push, and Claude Code
# kills the hook at that cap — a slow or dead project remote must cost the hook nothing.
# The detached push is bounded by CFG_ROTATION_PUSH_TIMEOUT (default 60 s), never prompts
# (GIT_TERMINAL_PROMPT=0, ssh BatchMode), logs every attempt to <git-dir>/rotation-push.log,
# and a failure also goes to the config repo's drift log (.sync-warnings.log), which the
# next SessionStart surfaces. The repo's own pre-push hooks still run.
#
# Target: a dual-remote project (.push-filter.conf private_remote=…) pushes ONLY its
# private remote — never the public one, even when the branch tracks it (same rule as
# git-sync-check.sh) — and nothing at all when that remote does not exist. Otherwise the
# branch's upstream, else origin. Detached HEAD or no remote: nothing.

# project_push_target <repo> → "<remote> <branch>" (rc 0), or a reason (rc 1)
project_push_target() {
    local repo="$1" branch remote="" dest conf="$1/.push-filter.conf"
    branch="$(git -C "$repo" symbolic-ref --short -q HEAD 2>/dev/null)" \
        || { echo "detached HEAD"; return 1; }
    dest="$branch"
    if [ -f "$conf" ]; then
        remote="$(grep '^private_remote=' "$conf" 2>/dev/null | head -1 | cut -d= -f2 | xargs)"
    fi
    if [ -n "$remote" ]; then
        git -C "$repo" remote get-url "$remote" >/dev/null 2>&1 \
            || { echo "dual-remote: private remote '$remote' not configured"; return 1; }
    else
        remote="$(git -C "$repo" config "branch.$branch.remote" 2>/dev/null)"
        local merge; merge="$(git -C "$repo" config "branch.$branch.merge" 2>/dev/null)"
        [ -n "$remote" ] && [ "$remote" != "." ] && [ -n "$merge" ] && dest="${merge#refs/heads/}"
        if [ -z "$remote" ] || [ "$remote" = "." ]; then
            remote=origin; dest="$branch"
        fi
        git -C "$repo" remote get-url "$remote" >/dev/null 2>&1 \
            || { echo "no upstream and no origin remote"; return 1; }
    fi
    echo "$remote $dest"
}

_project_push_stamp() { date -u +'%Y-%m-%d %H:%M:%S UTC'; }

# project_push_run <repo> <drift-log> — the bounded push itself (synchronous); git's rc
project_push_run() {
    local repo="$1" drift="$2" log target remote dest secs rc=0 err ssh_cmd
    log="$(git -C "$repo" rev-parse --absolute-git-dir 2>/dev/null)/rotation-push.log" || return 1
    if ! target="$(project_push_target "$repo")"; then
        echo "$(_project_push_stamp) skipped: $target" >> "$log"
        return 0
    fi
    remote="${target%% *}"; dest="${target#* }"
    secs="${CFG_ROTATION_PUSH_TIMEOUT:-60}"
    ssh_cmd="${GIT_SSH_COMMAND:-}"
    if [ -z "$ssh_cmd" ] && [ -z "$(git -C "$repo" config core.sshCommand 2>/dev/null)" ]; then
        ssh_cmd="ssh -o BatchMode=yes -o ConnectTimeout=15"
    fi
    echo "$(_project_push_stamp) start: $remote HEAD:$dest (bound ${secs}s)" >> "$log"
    err="$(export GIT_TERMINAL_PROMPT=0
        [ -n "$ssh_cmd" ] && export GIT_SSH_COMMAND="$ssh_cmd"
        _project_push_timeout "$secs" git -C "$repo" push "$remote" "HEAD:refs/heads/$dest" 2>&1 </dev/null)" || rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "$(_project_push_stamp) pushed: $remote HEAD:$dest" >> "$log"
        return 0
    fi
    [ "$rc" -eq 124 ] && err="timed out after ${secs}s; ${err}"
    err="$(printf '%s' "$err" | tr '\n' ' ' | cut -c1-400)"
    echo "$(_project_push_stamp) FAILED rc=$rc: $remote HEAD:$dest: $err" >> "$log"
    [ -n "$drift" ] && printf '%s ROTATION_PUSH_FAILED: %s → %s/%s (rc %d): %s — the session rotation commit is still local; push it by hand (git -C %s push %s HEAD:%s)\n' \
        "$(_project_push_stamp)" "$repo" "$remote" "$dest" "$rc" "$err" "$repo" "$remote" "$dest" >> "$drift" 2>/dev/null
    return "$rc"
}

# GNU timeout, else lib-portable's _timeout, else unbounded (never fails the push for lack of one)
_project_push_timeout() {
    local secs="$1"; shift
    if command -v timeout >/dev/null 2>&1; then timeout -k 5 "$secs" "$@"
    elif declare -F _timeout >/dev/null 2>&1; then _timeout "$secs" "$@"
    else "$@"; fi
}

# project_push_detached <repo> <drift-log> — start project_push_run in its own session; returns at once
project_push_detached() {
    local fns
    fns="$(declare -f project_push_target _project_push_stamp project_push_run _project_push_timeout _timeout 2>/dev/null)"
    if command -v setsid >/dev/null 2>&1; then
        setsid bash -c "$fns"$'\n''project_push_run "$1" "$2"' _ "$1" "$2" </dev/null >/dev/null 2>&1 &
    else
        nohup bash -c "$fns"$'\n''project_push_run "$1" "$2"' _ "$1" "$2" </dev/null >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
    return 0
}
