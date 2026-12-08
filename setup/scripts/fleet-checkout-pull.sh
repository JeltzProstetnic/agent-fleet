#!/usr/bin/env bash
# fleet-checkout-pull.sh — safe fast-forward-only pull for unattended fleet machines (CFG-1359).
# Run by the fleet-checkout-pull.timer every 15 min on headless boxes (Z8, NUC) so fixes
# reach the jobs that need them without waiting for an interactive session.
#
# Safety: never merges, rebases, or resets. Skips (exit 0) on any state that is not a clean
# main branch behind origin. git replaces changed files by new inode, so a running bash script
# keeps executing from its old copy — the new version takes effect on next invocation.
#
#   fleet-checkout-pull.sh [--repo <path>] [--notify]
#
# --repo <path>   repo to pull (default $HOME/cfg-agent-fleet)
# --notify        on a skip persisting 24 h, send one Telegram line via afd
set -uo pipefail

REPO="${HOME}/cfg-agent-fleet"
NOTIFY=0
FETCH_TIMEOUT=30

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) REPO="$2"; shift 2 ;;
        --notify) NOTIFY=1; shift ;;
        *) echo "fleet-checkout-pull: unknown option: $1" >&2; exit 2 ;;
    esac
done

log() { echo "fleet-checkout-pull: $*"; }

# ── State management for --notify ────────────────────────────────────────────

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/fleet-checkout-pull"
STATE_FILE="$STATE_DIR/state"
# Injectable clock for testing
now() { echo "${FLEET_PULL_NOW:-$(date +%s)}"; }

# Record the first skip timestamp; read it back.
record_skip() {
    mkdir -p "$STATE_DIR"
    if [ ! -f "$STATE_FILE" ] || ! grep -q "^first_skip=" "$STATE_FILE" 2>/dev/null; then
        echo "first_skip=$(now)" > "$STATE_FILE"
        echo "notified=0" >> "$STATE_FILE"
    fi
}

clear_skip_state() {
    rm -f "$STATE_FILE"
}

maybe_notify() {
    [[ "$NOTIFY" -eq 1 ]] || return 0
    record_skip
    local first_skip notified
    first_skip=$(grep "^first_skip=" "$STATE_FILE" | cut -d= -f2)
    notified=$(grep "^notified=" "$STATE_FILE" | cut -d= -f2)
    local elapsed=$(( $(now) - first_skip ))
    # 24 h = 86400 s
    if [[ "$elapsed" -ge 86400 ]] && [[ "$notified" -eq 0 ]]; then
        local afd_bin="${AFD_BIN:-$HOME/.local/bin/afd}"
        if [[ -x "$afd_bin" ]]; then
            "$afd_bin" notify all "fleet-checkout-pull: $REPO has not pulled for ${elapsed}s — skipping (dirty/ahead/branch)" --channel telegram || true
        fi
        # Mark notified so we send at most one line per 24 h
        sed -i 's/^notified=0/notified=1/' "$STATE_FILE"
    fi
}

# ── Pre-flight checks ────────────────────────────────────────────────────────

if [ ! -d "$REPO/.git" ]; then
    log "skip: $REPO is not a git repository"
    exit 0
fi

# Fetch with a timeout — an offline machine is not an error
if ! timeout "$FETCH_TIMEOUT" git -C "$REPO" fetch origin 2>&1; then
    log "fetch failed for $REPO — offline or origin unreachable; will retry next run"
    exit 0
fi

# Detached HEAD?
branch=$(git -C "$REPO" symbolic-ref --short HEAD 2>/dev/null) || {
    log "skip: HEAD is detached in $REPO"
    maybe_notify
    exit 0
}

# Not on main?
if [[ "$branch" != "main" ]]; then
    log "skip: $REPO is on branch '$branch', not main"
    maybe_notify
    exit 0
fi

# Merge or rebase in progress?
git_dir=$(git -C "$REPO" rev-parse --git-dir 2>/dev/null)
# Make git_dir absolute if relative
[[ "$git_dir" = /* ]] || git_dir="$REPO/$git_dir"
if [ -f "$git_dir/MERGE_HEAD" ] || [ -d "$git_dir/rebase-merge" ] || [ -d "$git_dir/rebase-apply" ]; then
    log "skip: merge or rebase in progress in $REPO"
    maybe_notify
    exit 0
fi

# Working tree dirty (tracked changes or staged changes)?
if ! git -C "$REPO" diff --quiet 2>/dev/null || ! git -C "$REPO" diff --cached --quiet 2>/dev/null; then
    log "skip: working tree is dirty in $REPO"
    maybe_notify
    exit 0
fi

# Ahead of origin? (local commits not on origin/main)
ahead=$(git -C "$REPO" rev-list --count origin/main..HEAD 2>/dev/null) || ahead=0
if [[ "$ahead" -gt 0 ]]; then
    log "skip: $REPO is $ahead commit(s) ahead of origin/main"
    maybe_notify
    exit 0
fi

# ── Fast-forward ─────────────────────────────────────────────────────────────

behind=$(git -C "$REPO" rev-list --count HEAD..origin/main 2>/dev/null) || behind=0
if [[ "$behind" -eq 0 ]]; then
    log "up to date ($REPO)"
    clear_skip_state
    exit 0
fi

old=$(git -C "$REPO" rev-parse --short HEAD)

if ! git -C "$REPO" merge --ff-only origin/main 2>&1; then
    log "ERROR: ff-only merge failed in $REPO (unexpected after checks passed)"
    exit 1
fi

new=$(git -C "$REPO" rev-parse --short HEAD)
log "fast-forwarded $REPO: $old → $new ($behind commit(s))"
clear_skip_state
exit 0
