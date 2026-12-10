#!/usr/bin/env bash
# filtered-push.sh — Centralized dual-remote push: private (full) + public (filtered)
#
# Reads .push-filter.conf from the project root to determine which paths to exclude
# from the public remote. Pushes full content to the private remote, then synthesizes
# a filtered commit for the public remote.
#
# Usage:
#   bash ~/agent-fleet/setup/scripts/filtered-push.sh [--dry-run]
#
# Run from any project directory that has a .push-filter.conf file.
#
# SAFETY: This script NEVER fetches or pulls from the public remote. The public remote
# is write-only. This prevents the catastrophic bug where a filtered public state gets
# merged into the working tree (Session 120 incident: ~17K lines lost).

set -euo pipefail

# The shared egress leak gate (CFG-626), beside this script. Under set -e a
# missing library aborts before any push — fail closed.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-leak-gate.sh"

# sanitize_text — redact personal/infrastructure data from text (the commit message the
# public mirror receives; the leak gate above covers the tree, not the message).
# Redacts: email addresses (except noreply@), IPv4 addresses, DESKTOP-*/srv* hostnames,
# /home/<user>/ and /mnt/c/Users/<user>/ paths.
sanitize_text() {
    local text="$1"
    # Redact /home/<user>/ paths (but not /home/ alone)
    text=$(printf '%s' "$text" | sed -E 's|/home/[a-zA-Z0-9_.-]+/|/home/[REDACTED-USER]/|g')
    # Redact /mnt/c/Users/<user>/ paths
    text=$(printf '%s' "$text" | sed -E 's|/mnt/c/Users/[a-zA-Z0-9_.-]+/|/mnt/c/Users/[REDACTED-USER]/|g')
    # Redact DESKTOP-* hostnames
    text=$(printf '%s' "$text" | sed -E 's/DESKTOP-[A-Za-z0-9]+/[REDACTED-HOST]/g')
    # Redact srv* hostnames (srv followed by digits)
    text=$(printf '%s' "$text" | sed -E 's/\bsrv[0-9]+/[REDACTED-HOST]/g')
    # Redact IPv4 addresses
    text=$(printf '%s' "$text" | sed -E 's/[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[REDACTED-IP]/g')
    # Redact email addresses, but preserve noreply@ addresses
    # Strategy: replace noreply@ with a safe placeholder, redact all other emails, restore
    text=$(printf '%s' "$text" | sed -E 's/noreply@/__NOREPLY_AT__/g')
    text=$(printf '%s' "$text" | sed -E 's/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9._-]+\.[a-zA-Z]{2,}/[REDACTED-EMAIL]/g')
    text=$(printf '%s' "$text" | sed -E 's/__NOREPLY_AT__/noreply@/g')
    printf '%s\n' "$text"
}

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

# Find project root (walk up to find .git)
find_project_root() {
    local dir="$PWD"
    while [[ "$dir" != "/" ]]; do
        [[ -d "$dir/.git" ]] && { echo "$dir"; return; }
        dir="$(dirname "$dir")"
    done
    echo ""
}

REPO_ROOT="$(find_project_root)"
if [[ -z "$REPO_ROOT" ]]; then
    echo "ERROR: Not inside a git repository." >&2
    exit 1
fi
cd "$REPO_ROOT"

CONFIG="$REPO_ROOT/.push-filter.conf"
if [[ ! -f "$CONFIG" ]]; then
    echo "ERROR: No .push-filter.conf found in $REPO_ROOT" >&2
    echo "Create one with:" >&2
    echo "  private_remote=<name>    # remote for full content (e.g., 'private')" >&2
    echo "  public_remote=<name>     # remote for filtered content (e.g., 'origin')" >&2
    echo "  branch=<name>            # branch to push (default: main)" >&2
    echo "  exclude=<path>           # one per line, paths to exclude from public" >&2
    echo "  exclude_glob=<pattern>   # one per line, glob patterns to exclude" >&2
    echo "  leak_pattern=<regex>     # optional, one per line: extra grep -E patterns that refuse the public push" >&2
    exit 1
fi

# Parse config
PRIVATE_REMOTE=""
PUBLIC_REMOTE=""
BRANCH="main"
EXCLUDE_PATHS=()
EXCLUDE_GLOBS=()
LEAK_PATTERNS=()

while IFS='=' read -r key value; do
    # Skip comments and blank lines
    [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
    key="$(echo "$key" | xargs)"
    value="$(echo "$value" | xargs)"
    case "$key" in
        private_remote) PRIVATE_REMOTE="$value" ;;
        public_remote)  PUBLIC_REMOTE="$value" ;;
        branch)         BRANCH="$value" ;;
        exclude)        EXCLUDE_PATHS+=("$value") ;;
        exclude_glob)   EXCLUDE_GLOBS+=("$value") ;;
        leak_pattern)   [[ -n "$value" ]] && LEAK_PATTERNS+=("$value") ;;   # an empty alternative matches every line
        *) echo "WARNING: Unknown config key '$key'" >&2 ;;
    esac
done < "$CONFIG"

# Validate
if [[ -z "$PRIVATE_REMOTE" ]]; then
    echo "ERROR: private_remote not set in .push-filter.conf" >&2
    exit 1
fi
if [[ -z "$PUBLIC_REMOTE" ]]; then
    echo "ERROR: public_remote not set in .push-filter.conf" >&2
    exit 1
fi

# Verify remotes exist
if ! git remote get-url "$PRIVATE_REMOTE" &>/dev/null; then
    echo "ERROR: Remote '$PRIVATE_REMOTE' not configured. Run: git remote add $PRIVATE_REMOTE <url>" >&2
    exit 1
fi
if ! git remote get-url "$PUBLIC_REMOTE" &>/dev/null; then
    echo "ERROR: Remote '$PUBLIC_REMOTE' not configured. Run: git remote add $PUBLIC_REMOTE <url>" >&2
    exit 1
fi
# CFG-1417: the private remote receives the full, unfiltered tree, so it is never the public
# agent-fleet template — whose own .push-filter.conf names origin, the template itself in a fresh
# clone, as private. Under set -e a missing library aborts here, before any push (fail closed).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../global/hooks/lib-template-remote.sh"
if _why=$(config_push_refusal "$REPO_ROOT" "$PRIVATE_REMOTE"); then
    echo "ERROR: $_why" >&2
    exit 1
fi

# Verify we're on the right branch
CURRENT_BRANCH="$(git symbolic-ref --short HEAD 2>/dev/null || echo "")"
if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
    echo "ERROR: Expected to be on branch '$BRANCH', but on '$CURRENT_BRANCH'" >&2
    exit 1
fi

# Check for uncommitted changes
if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "ERROR: Uncommitted changes. Commit or stash first." >&2
    exit 1
fi

echo "=== Dual-remote push: $(basename "$REPO_ROOT") ==="
echo "  Private: $PRIVATE_REMOTE ($BRANCH, full content)"
echo "  Public:  $PUBLIC_REMOTE ($BRANCH, filtered)"
echo "  Excluding: ${EXCLUDE_PATHS[*]:-none} ${EXCLUDE_GLOBS[*]:-}"
echo ""

# --- Step 1: Sync with private remote ---
echo "=== Syncing with $PRIVATE_REMOTE ==="
git fetch "$PRIVATE_REMOTE"

LOCAL=$(git rev-parse "$BRANCH")
REMOTE=$(git rev-parse "$PRIVATE_REMOTE/$BRANCH" 2>/dev/null || echo "none")

if [[ "$REMOTE" != "none" && "$LOCAL" != "$REMOTE" ]]; then
    BASE=$(git merge-base "$BRANCH" "$PRIVATE_REMOTE/$BRANCH" 2>/dev/null || echo "none")
    if [[ "$BASE" == "$LOCAL" ]]; then
        echo "Fast-forwarding to $PRIVATE_REMOTE/$BRANCH..."
        if $DRY_RUN; then
            echo "[dry-run] Would fast-forward"
        else
            git merge --ff-only "$PRIVATE_REMOTE/$BRANCH"
        fi
    elif [[ "$BASE" == "$REMOTE" ]]; then
        echo "Local is ahead of $PRIVATE_REMOTE/$BRANCH — will push."
    else
        echo "ERROR: Local and $PRIVATE_REMOTE/$BRANCH have diverged!" >&2
        echo "  Local:  $LOCAL" >&2
        echo "  Remote: $REMOTE" >&2
        echo "  Base:   $BASE" >&2
        echo "Run 'git pull --rebase $PRIVATE_REMOTE $BRANCH' to resolve, then retry." >&2
        exit 1
    fi
fi

# --- Step 2: Push full content to private ---
echo ""
echo "=== Pushing to $PRIVATE_REMOTE (full content) ==="
if $DRY_RUN; then
    echo "[dry-run] Would push $BRANCH to $PRIVATE_REMOTE"
else
    git push "$PRIVATE_REMOTE" "$BRANCH"
fi

# CFG-626: the shared egress leak gate over what WOULD be published. The
# exclusions decide which PATHS leave; this decides whether their CONTENT may —
# a credential value in a public-bound file refuses the whole public push,
# fail-closed, in --dry-run too, with or without exclusions configured. The
# worktree is clean and on $BRANCH (checked above), so its copies of the tree's
# regular files are the bytes the push would carry. The list is read with -z and
# quoting off: under the default core.quotePath a non-ASCII name comes back
# C-quoted, names no file on disk, and was skipped in silence while the push
# published it. Symlinks (the published bytes are the link text; following one
# scans outside the tree) and submodules (no content in this tree) are not
# scanned; every regular file is, and check_leaks refuses a listed file it
# cannot read. Vocabulary: LEAK_GATE_SECRET_PATTERNS (credential values, every
# destination) plus any non-empty leak_pattern= lines in .push-filter.conf.
# The refusal names FILES only — printing the hit lines would put the
# credential into whatever transcript ran this script.
leak_gate_public_tree() {   # <tree-ish>
    local tree="$1" list entry meta path rc=0 hits
    local patterns="$LEAK_GATE_SECRET_PATTERNS" lp
    for lp in "${LEAK_PATTERNS[@]+"${LEAK_PATTERNS[@]}"}"; do
        patterns="$patterns|$lp"
    done
    list=$(mktemp)
    if ! git -c core.quotePath=false ls-tree -r -z "$tree" > "$list"; then
        rm -f "$list"
        echo "FATAL: cannot list the tree bound for $PUBLIC_REMOTE — refusing to push (fail-closed)." >&2
        exit 1
    fi
    local -a files=()
    while IFS= read -r -d '' entry; do
        meta="${entry%%$'\t'*}"; path="${entry#*$'\t'}"
        case "${meta%% *}" in
            100644|100755) files+=("$path") ;;
        esac
    done < "$list"
    rm -f "$list"
    hits=$(check_leaks "$patterns" "${files[@]+"${files[@]}"}" 2>&1) || rc=$?
    [[ "$rc" -eq 0 ]] && return 0
    if [[ "$rc" -eq 1 ]]; then
        echo "FATAL: credential-shaped content in file(s) bound for $PUBLIC_REMOTE — refusing to push (fail-closed):" >&2
        printf '%s\n' "$hits" | leak_gate_hit_files | head -10 | sed 's/^/  /' >&2 || true
    else
        echo "FATAL: the leak gate refused to scan (rc $rc) — refusing to push to $PUBLIC_REMOTE (fail-closed):" >&2
        printf '%s\n' "$hits" | grep '^check_leaks:' | head -10 | sed 's/^/  /' >&2 || true
    fi
    echo "Remove the credential (or exclude the path) and retry." >&2
    exit 1
}

# leak_gate_message — the same vocabulary as leak_gate_public_tree, applied to the
# commit message the public mirror receives (CFG-1065: the tree was gated, the
# message went out verbatim). Refuses without echoing the matched text.
leak_gate_message() {   # <message>
    local patterns="$LEAK_GATE_SECRET_PATTERNS" lp tmp rc=0 hits
    for lp in "${LEAK_PATTERNS[@]+"${LEAK_PATTERNS[@]}"}"; do
        patterns="$patterns|$lp"
    done
    tmp=$(mktemp)
    printf '%s\n' "$1" > "$tmp"
    hits=$(check_leaks "$patterns" "$tmp" 2>&1) || rc=$?
    rm -f "$tmp"
    [[ "$rc" -eq 0 ]] && return 0
    if [[ "$rc" -eq 1 ]]; then
        echo "FATAL: the commit message bound for $PUBLIC_REMOTE matches a leak pattern — refusing to push (fail-closed)." >&2
    else
        echo "FATAL: the leak gate refused to scan the commit message (rc $rc) — refusing to push to $PUBLIC_REMOTE (fail-closed)." >&2
    fi
    echo "Reword the latest commit message (git commit --amend) and retry." >&2
    exit 1
}

# --- Step 3: Build filtered tree for public ---
echo ""
echo "=== Preparing filtered push to $PUBLIC_REMOTE ==="

if [[ ${#EXCLUDE_PATHS[@]} -eq 0 && ${#EXCLUDE_GLOBS[@]} -eq 0 ]]; then
    echo "No exclusions configured — pushing full content to public too."
    leak_gate_public_tree "$BRANCH"
    if $DRY_RUN; then
        echo "[dry-run] Would push $BRANCH to $PUBLIC_REMOTE"
    else
        git push "$PUBLIC_REMOTE" "$BRANCH"
    fi
    echo "Done."
    exit 0
fi

# Create a temporary index to build a filtered tree
TEMP_INDEX=$(mktemp)
trap "rm -f '$TEMP_INDEX'" EXIT
export GIT_INDEX_FILE="$TEMP_INDEX"

# Read current branch's tree into the temp index
git read-tree "$BRANCH"

# Remove excluded paths. Mirror the glob handling below: WARN — never silently
# swallow — when an exact path matches nothing in the index. A silent no-match is the
# renamed-dir / stale-config signal that let a sensitive path slip into the public
# tree undetected (Fable R4/C7, 2026-07-05). Fail-closed hard assertion on a surviving
# excluded path is tracked separately (needs a cross-project .push-filter.conf sweep).
#
# NEVER test "any match?" with `… | grep -q .` here (CFG-901, 2026-11-04): under pipefail,
# grep -q exits on the first line, a producer with more than a pipe buffer (64 KB) of output
# dies of SIGPIPE, the pipeline returns 141 and the if-test reads "no match". That silently
# skipped `exclude=docs` (637 files) AND the survivor check below, and published a private
# docs/ tree. Capture the whole listing instead, and fail closed if git itself fails.
_index_matches() {   # <pathspec> → prints the tracked matches; exit 1 (fail-closed) if git fails
    local out
    out=$(git ls-files --cached -- "$1") || {
        echo "FATAL: git ls-files failed for exclusion '$1' — refusing to push (fail-closed)." >&2; exit 1; }
    printf '%s' "$out"
}
for path in "${EXCLUDE_PATHS[@]}"; do
    matches=$(_index_matches "$path") || exit 1   # exit inside $(…) only leaves the subshell
    if [[ -n "$matches" ]]; then
        git rm -r --cached --quiet -- "$path" 2>/dev/null || true
    else
        echo "WARNING: exclude '$path' matched no files in index (renamed dir or stale config?)" >&2
    fi
done

# Remove excluded glob patterns.
# QUOTE the pathspec. git does its own index-based pathspec globbing (matches tracked
# entries, recursively). Left UNQUOTED, the SHELL expands the glob against the WORKTREE
# first — dragging in untracked build artifacts (.aux/.log) that are not in the index;
# `git rm` is all-or-nothing across pathspecs, aborts on the untracked path, and removes
# NOTHING while the ls-files guard still sees the tracked match and stays silent. That is
# exactly how a full set of book manuscripts leaked to a public mirror (root cause
# found 2026-07-31). Quoting makes git match the index, not the disk.
for glob in "${EXCLUDE_GLOBS[@]}"; do
    matches=$(_index_matches "$glob") || exit 1
    if [[ -n "$matches" ]]; then
        git rm -r --cached --quiet -- "$glob" 2>/dev/null || true
    else
        echo "WARNING: exclude_glob '$glob' matched no files in index" >&2
    fi
done

# Write the filtered tree
TREE=$(git write-tree)

# Restore normal index
unset GIT_INDEX_FILE

# FAIL-CLOSED: assert that no excluded path or glob survived into the public tree.
# git's pathspec matching against the TREE object (not the worktree) is authoritative.
# A survivor means an exclusion silently failed — refuse to push rather than leak.
# (Closes the "hard assertion tracked separately" gap noted above; 2026-07-31.)
# Pipe-free for the same SIGPIPE reason as above (CFG-901); a git failure is itself fatal.
for pat in "${EXCLUDE_PATHS[@]}" "${EXCLUDE_GLOBS[@]}"; do
    survivors=$(git ls-tree -r --name-only "$TREE" -- "$pat") || {
        echo "FATAL: git ls-tree failed checking '$pat' — refusing to push (fail-closed)." >&2; exit 1; }
    if [[ -n "$survivors" ]]; then
        echo "FATAL: excluded pattern '$pat' survived into the filtered public tree ($(printf '%s\n' "$survivors" | wc -l | tr -d ' ') file(s)) — refusing to push (fail-closed)." >&2
        exit 1
    fi
done

# The shared leak gate (CFG-626) over the filtered tree — see leak_gate_public_tree.
leak_gate_public_tree "$TREE"

# Determine parent for the public commit (fetch only the ref, no merge)
# SAFETY: We only read the remote ref — we never merge it into our working tree.
# NOTE: We intentionally do NOT fetch from the public remote here. The comparison
# is against the last-known state. If the public remote was updated externally,
# this may create a force-push situation. This is acceptable because the public
# remote is write-only from this workflow.
PARENT_ARGS=()
if git rev-parse --verify "refs/remotes/$PUBLIC_REMOTE/$BRANCH" &>/dev/null; then
    PARENT_ARGS=(-p "$(git rev-parse "refs/remotes/$PUBLIC_REMOTE/$BRANCH")")
fi

# Check if tree differs from current public HEAD
if git rev-parse --verify "refs/remotes/$PUBLIC_REMOTE/$BRANCH" &>/dev/null; then
    CURRENT_PUBLIC_TREE=$(git rev-parse "refs/remotes/$PUBLIC_REMOTE/${BRANCH}^{tree}" 2>/dev/null || echo "none")
    if [[ "$TREE" == "$CURRENT_PUBLIC_TREE" ]]; then
        echo "Public repo already up to date."
        exit 0
    fi
fi

# Use the branch's latest commit message, sanitized for public consumption
MAIN_MSG=$(git log -1 --format=%B "$BRANCH")
MAIN_MSG=$(sanitize_text "$MAIN_MSG")
leak_gate_message "$MAIN_MSG"
COMMIT=$(echo "$MAIN_MSG" | git commit-tree "$TREE" "${PARENT_ARGS[@]}")

echo "=== Pushing to $PUBLIC_REMOTE (filtered) ==="
if $DRY_RUN; then
    echo "[dry-run] Would push filtered commit $COMMIT to $PUBLIC_REMOTE/$BRANCH"
    echo "[dry-run] Filtered tree excludes: ${EXCLUDE_PATHS[*]} ${EXCLUDE_GLOBS[*]}"
else
    # Use --force-with-lease to prevent silently overwriting external commits.
    # If someone pushed to the public remote directly, this will fail safely.
    EXPECTED_REF=$(git rev-parse "refs/remotes/$PUBLIC_REMOTE/$BRANCH" 2>/dev/null || echo "")
    if [[ -n "$EXPECTED_REF" ]]; then
        if ! git push --force-with-lease="${BRANCH}:${EXPECTED_REF}" "$PUBLIC_REMOTE" "$COMMIT:refs/heads/$BRANCH"; then
            echo "ERROR: Push rejected — $PUBLIC_REMOTE/$BRANCH has unexpected commits." >&2
            echo "Someone may have pushed to the public repo directly." >&2
            echo "Fetch the public remote and reconcile before retrying." >&2
            exit 1
        fi
    else
        # No known remote ref — first push, safe to proceed without lease
        git push "$PUBLIC_REMOTE" "$COMMIT:refs/heads/$BRANCH"
    fi
fi

echo ""
echo "Done. $PRIVATE_REMOTE: full push. $PUBLIC_REMOTE: filtered."
