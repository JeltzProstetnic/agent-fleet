#!/usr/bin/env bash
# session-worktree-lib.sh — which project a session's working directory belongs to when it runs in a worktree (CFG-1531).
#
# Live 2026-12-14: a session ran Claude Code's EnterWorktree, its cwd became <project>/.claude/worktrees/<name>, and the
# layers that map a session to its project by its cwd lost it — remote-session's rs_resolve refused two AFOS lines with
# "no live claude session has project …" while the session ran. sw_info maps the cwd back by FILE READS only (it runs for
# every session on every AFOS poll), never a git process:
#   <p>/.claude/worktrees/<name>[/…]    → <p>  (Claude Code's own worktrees; the project need not be the repo's root)
#   a linked git worktree anywhere (af's ~/.afleet-worktrees/…, `git worktree add`): its .git FILE reads
#   `gitdir: <main>/.git/worktrees/<id>` → <main>, plus the subdir the cwd is in (a project nested in that repo)
#   anything else (a main checkout, a submodule, no repo, a dir not readable here) → the cwd unchanged, no worktree
# Sourced by remote-session-lib.sh, so fleet-session.sh and remote-session.sh have it too.

# sw_info <cwd> — SW_ROOT (the project dir), SW_NAME (the worktree's dir name; empty when none), SW_BRANCH (its branch from
# its HEAD; empty when detached or not readable)
sw_info() {
    local cwd="${1%/}" d rel=""
    SW_ROOT="$cwd" SW_NAME="" SW_BRANCH=""
    [[ "$cwd" == /* ]] || return 0
    if [[ "$cwd" == */.claude/worktrees/?* ]]; then
        d="${cwd#*/.claude/worktrees/}"
        SW_ROOT="${cwd%%/.claude/worktrees/*}" SW_NAME="${d%%/*}"
        _sw_gitfile "$SW_ROOT/.claude/worktrees/$SW_NAME" || true   # the branch, when its .git file is readable here
        return 0
    fi
    d="$cwd"
    while [[ -n "$d" ]]; do
        [[ -e "$d/.git" ]] && break
        rel="/${d##*/}$rel" d="${d%/*}"
    done
    [[ -n "$d" && -f "$d/.git" ]] && _sw_gitfile "$d" || return 0
    SW_ROOT="$_SW_MAIN$rel" SW_NAME="${d##*/}"
}

# sw_root <cwd> — SW_ROOT alone, on stdout
sw_root() { sw_info "$1"; printf '%s\n' "$SW_ROOT"; }

# sw_list_note <cwd> — fleet-session.sh list's note for a session in a worktree: ", worktree <name>[ on <branch>]"; else nothing
sw_list_note() {
    sw_info "$1"
    [[ -n "$SW_NAME" ]] && printf ', worktree %s%s' "$SW_NAME" "${SW_BRANCH:+ on $SW_BRANCH}"
    return 0
}

# _sw_gitfile <dir> — 0 when <dir>/.git is a linked worktree's FILE: _SW_MAIN = its main checkout, SW_BRANCH = its branch
_sw_gitfile() {
    local line="" g
    _SW_MAIN=""
    [[ -f "$1/.git" ]] || return 1
    IFS= read -r line < "$1/.git" 2>/dev/null || [[ -n "$line" ]] || return 1
    [[ "$line" == "gitdir: "* ]] || return 1
    g="${line#gitdir: }" g="${g%/}"
    [[ "$g" == /* ]] || g="$1/$g"
    [[ "$g" =~ ^(.*)/\.git/worktrees/[^/]+$ ]] || return 1   # a submodule's is …/.git/modules/<name>: not a worktree
    _SW_MAIN=$(_sw_norm "${BASH_REMATCH[1]}")
    line=""
    IFS= read -r line < "$g/HEAD" 2>/dev/null
    [[ "$line" == "ref: refs/heads/"* ]] && SW_BRANCH="${line#ref: refs/heads/}"
    return 0
}

# _sw_norm <abs path> — the path with its . and .. parts resolved, textually (no filesystem call)
_sw_norm() {
    local part out=() parts
    IFS=/ read -ra parts <<< "$1"
    for part in "${parts[@]}"; do
        case "$part" in
            ''|.) ;;
            ..) (( ${#out[@]} )) && unset 'out[${#out[@]}-1]' ;;
            *) out+=("$part") ;;
        esac
    done
    local IFS=/
    printf '/%s\n' "${out[*]}"
}
