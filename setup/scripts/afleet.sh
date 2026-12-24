#!/usr/bin/env bash
# afleet — unified agent fleet launcher
# Wraps mclaude with project detection, pre-launch sync, and interactive project picker.
# Usage: afleet [<project>] [--list|-l] [--pick|-p] [--cwd <dir>] [--help|-h]
set -uo pipefail  # NO set -e — launcher must NEVER crash. Every section handles its own errors.

# ── Fallback launch ──────────────────────────────────────────────────────────
# A launcher af can run: executable, or a Windows .cmd — under Git Bash cc-mirror's mclaude.cmd is never
# -x (not even after chmod +x, measured 2026-12-03) yet bash runs it directly (CFG-1118).
_afleet_runnable() { [[ -n "$1" ]] && { [[ -x "$1" ]] || [[ "$1" == *.cmd && -f "$1" ]]; }; }

# If anything critical fails, launch Claude Code directly (degraded but alive).
_fallback_launch() {
    echo "" >&2
    echo "  !! AFLEET DEGRADED LAUNCH — $1" >&2
    echo "  Launching Claude Code directly (no sync, no project detection)." >&2
    echo "" >&2
    # CFG-1118: the chosen launcher first (CC_LAUNCHER, then ~/.claude/.cc-launcher), then the known places.
    local launcher="" saved=""
    [[ -f "$HOME/.claude/.cc-launcher" ]] && { read -r saved < "$HOME/.claude/.cc-launcher" 2>/dev/null || true; }
    for c in "${CC_LAUNCHER:-}" "${saved%$'\r'}" "$HOME/.local/bin/mclaude" "$HOME/.cc-mirror/bin/mclaude.cmd" "$(command -v mclaude 2>/dev/null || true)" "$(command -v claude 2>/dev/null || true)"; do
        _afleet_runnable "$c" && launcher="$c" && break
    done
    if [[ -z "$launcher" ]]; then
        echo "  FATAL: Neither mclaude nor claude found." >&2; exit 1
    fi
    cd "$HOME" 2>/dev/null || true
    exec "$launcher"
}

# ── Config ───────────────────────────────────────────────────────────────────
# Detect config repo using shared library (skipped if CONFIG_REPO already set)
if [[ -z "${CONFIG_REPO:-}" ]]; then
    _LIB_DETECT=""
    for _p in "$HOME/.claude/hooks/lib-detect-repo.sh" "$(dirname "${BASH_SOURCE[0]}")/../../global/hooks/lib-detect-repo.sh"; do
        [[ -f "$_p" ]] && _LIB_DETECT="$_p" && break
    done
    if [[ -n "$_LIB_DETECT" ]]; then
        source "$_LIB_DETECT"
        # PERSONAL_CONFIG_REPO: the user's personal config repo (cfg-agent-fleet), not the template
        CONFIG_REPO="$(_detect_config_repo)"
    else
        # Fallback: inline detection if shared lib not found
        CONFIG_REPO=""
        for d in "$HOME/cfg-agent-fleet" "$HOME/agent-fleet"; do
            [[ -f "$d/sync.sh" ]] && CONFIG_REPO="$d" && break
        done
    fi
fi
if [[ -z "$CONFIG_REPO" ]]; then
    echo "ERROR: Cannot find config repo (cfg-agent-fleet or agent-fleet)" >&2
    exit 1
fi

REGISTRY="$CONFIG_REPO/registry.md"
DASHBOARD_CACHE="$CONFIG_REPO/cross-project/dashboard-cache.md"
INBOX_FILE="$CONFIG_REPO/cross-project/inbox.md"
SYNC_SCRIPT="$CONFIG_REPO/setup/scripts/git-sync-check.sh"
DRY_RUN="${AFLEET_DRY_RUN:-0}"

# ── Pre-picker: pull config repo so registry.md is current ──────────────────
# Must happen BEFORE parse_registry / picker — otherwise new projects added on
# other machines won't appear. Timeout prevents network hangs from blocking launch.
# `_timeout` is the portable one from lib-portable.sh: macOS has no GNU `timeout`, and
# a bare `timeout … || true` there exited 127 silently, so the sync never ran (GH#5).
for _p in "$CONFIG_REPO/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/lib-portable.sh"; do
    [[ -f "$_p" ]] && bash -n "$_p" 2>/dev/null && source "$_p" && break
done
# Library missing: keep the old behaviour rather than drop the bound altogether.
type _timeout &>/dev/null || _timeout() { timeout "$@"; }
type _python3 &>/dev/null || _python3() { python3 "$@"; }   # lib-portable resolves past the Store stub on Git Bash (CFG-1087)

# ── Portable readlink -f (needed before any library is sourced) ───────────────
_readlink_f() { readlink -f "$1" 2>/dev/null && return; local t="$1"; [ "${t#/}" = "$t" ] && t="$PWD/$t"; while [ -L "$t" ]; do local l; l=$(readlink "$t") || break; [ "${l#/}" = "$l" ] && l="$(dirname "$t")/$l"; t="$l"; done; local d; d=$(cd "$(dirname "$t")" 2>/dev/null && pwd -P) || return 1; echo "$d/$(basename "$t")"; }

# `afleet transfer` shows no picker and runs from inside live sessions: it must not pull
# (and on divergence rebase/stash) the config repo as a side effect (CFG-427). Nor do the
# recovery subcommands and --list, which show no picker either (CFG-977).
#
# CFG-977: never while another live session holds the config repo — its working tree is
# that session's in-progress work, which the pull stashes and pops and can auto-deploy
# (CFG-208). That auto-deploy is off in any case: the launcher deploys after the picker.
# The verdict comes from afleet-cfg-held.sh, RUN as its own process so a broken copy —
# even one that exits at its top — cannot take the launcher down; no usable answer ⇒ a
# lock file alone means held (fail closed).
_AFLEET_HELD_MOD="$(dirname "$(_readlink_f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/afleet-cfg-held.sh"
AFLEET_CFG_HELD_WHY="" AFLEET_CFG_HELD_FIX="" AFLEET_CFG_PULL_SKIPPED="" AFLEET_LAUNCH_DEPLOY_NOTE="" _AFLEET_CFG_VERDICT=""
_afleet_cfg_held() {   # <repo> — rc 0 held (AFLEET_CFG_HELD_WHY, _FIX: reason, remedy), 1 free
    local out rest
    out=$(bash "$_AFLEET_HELD_MOD" held "$1" 2>/dev/null) || true
    case "$out" in
        free) AFLEET_CFG_HELD_WHY="" AFLEET_CFG_HELD_FIX=""; return 1 ;;
        held$'\t'?*) rest="${out#held$'\t'}"; AFLEET_CFG_HELD_WHY="${rest%%$'\t'*}"
                     AFLEET_CFG_HELD_FIX="${rest#*$'\t'}"
                     [[ "$AFLEET_CFG_HELD_FIX" == "$rest" ]] && AFLEET_CFG_HELD_FIX=""
                     return 0 ;;
    esac
    AFLEET_CFG_HELD_WHY="possibly held (afleet-cfg-held.sh unusable, and a session lock is present)"
    AFLEET_CFG_HELD_FIX="If no session is live there: rm -f $1/.claude/.session-lock"
    [[ -f "$1/.claude/.session-lock" ]]
}
_afleet_cfg_defer() {   # <repo> <project> — one audit line, and the console note
    AFLEET_LAUNCH_DEPLOY_NOTE=$(bash "$_AFLEET_HELD_MOD" defer "$1" "$2" "$AFLEET_CFG_HELD_WHY" \
        "$AFLEET_CFG_HELD_FIX" "$AFLEET_CFG_PULL_SKIPPED" 2>/dev/null) || true
    [[ "$AFLEET_LAUNCH_DEPLOY_NOTE" == *"working tree"* ]] \
        || AFLEET_LAUNCH_DEPLOY_NOTE="  ⚠ $(basename "$1") is $AFLEET_CFG_HELD_WHY — not deploying its working tree. $AFLEET_CFG_HELD_FIX"
}
_PRE_PICKER_TIMEOUT="${AFLEET_PRE_PICKER_TIMEOUT:-10}"
_afleet_pre_picker=1
for _a in "$@"; do
    case "$_a" in transfer|doctor|recover|rollback|safe-mode|safemode|ide|--list|-l) _afleet_pre_picker=0 ;; esac
done
if [[ "$_afleet_pre_picker" == 1 && -f "$SYNC_SCRIPT" && -d "$CONFIG_REPO/.git" ]]; then
    if _afleet_cfg_held "$CONFIG_REPO"; then
        _AFLEET_CFG_VERDICT=held AFLEET_CFG_PULL_SKIPPED=1
    else
        _AFLEET_CFG_VERDICT=free
        GIT_SYNC_NO_DEPLOY="afleet deploys after the picker" \
            _timeout "$_PRE_PICKER_TIMEOUT" bash "$SYNC_SCRIPT" --pull "$CONFIG_REPO" >/dev/null 2>&1 || true
    fi
fi

# ── Source library (symlink-safe, with fallback) ─────────────────────────────
_AFLEET_DIR="$(dirname "$(_readlink_f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
if [[ -f "$_AFLEET_DIR/afleet-lib.sh" ]] && bash -n "$_AFLEET_DIR/afleet-lib.sh" 2>/dev/null; then
    source "$_AFLEET_DIR/afleet-lib.sh" || _fallback_launch "afleet-lib.sh sourcing failed"
    # CFG-1118: which launcher to run when two are installed (afleet_choose_launcher). Optional —
    # without it launch_mclaude walks the known places as before.
    if [[ -f "$_AFLEET_DIR/afleet-launcher.sh" ]] && bash -n "$_AFLEET_DIR/afleet-launcher.sh" 2>/dev/null; then
        source "$_AFLEET_DIR/afleet-launcher.sh" || true
    fi
else
    _fallback_launch "afleet-lib.sh missing or has syntax errors"
fi

# ── Interactive picker ───────────────────────────────────────────────────────
run_picker() {
    local show_all=0
    ensure_dashboard_cache_fresh

    while true; do
        local cache_data
        cache_data=$(parse_dashboard_cache) || return 1

        local display_list
        display_list=$(echo "$cache_data" | PICKER_SHOW_ALL="$show_all" build_display_list)

        # Clear visible screen for picker redraw (preserve scrollback)
        printf '\033[2J\033[H'
        if [[ -t 1 ]]; then
            printf '\033[38;5;220m    ▄▀█ █▀▀\033[0m   \033[38;5;245mAgent Fleet\033[0m\n'
            printf '\033[38;5;220m    █▀█ █▀\033[0m    \033[38;5;240m━━━━━━━━━━━━\033[0m\n'
            printf '\n'
        fi
        echo "$display_list" | render_picker
        printf '\n  ▸ '

        local sel
        read -r sel

        # Handle special inputs
        [[ "$sel" == "q" || "$sel" == "Q" ]] && exit 0
        [[ "$sel" == "a" || "$sel" == "A" ]] && { show_all=1; continue; }

        # '@' opens the model submenu, then returns here so the project can still be
        # picked. It is deliberately NOT a letter: nested child rows are labelled
        # a..z, so every letter is a potential project label. 'm' was tried first and
        # was already taken by pdp, which made the advertised shortcut open a project
        # instead — the guard that yielded to the real row was correct and therefore
        # the shortcut never fired at all. '@' can never be a generated label.
        if [[ "$sel" == "@" ]]; then
            run_model_picker || true
            continue
        fi

        # Empty input — use CWD project
        if [[ -z "$sel" ]]; then
            return 0
        fi

        # Resolve selection
        local result
        result=$(echo "$display_list" | resolve_selection "$sel") || {
            printf '  %bInvalid selection: %s%b\n' "$C_RED" "$sel" "$C_RST"
            sleep 1
            continue
        }

        TARGET_NAME="${result%%|*}"
        TARGET_DIR="${result#*|}"
        return 0
    done
}

# ── Model picker (CFG-510) ───────────────────────────────────────────────────
# Sets MODEL_ARG: an alias for a local model, or empty for cloud Opus.
# The menu module is sourced HERE, not at boot — a fault in it must cost the user
# a submenu, not their launcher. Same bash -n guard as every other source site.
run_model_picker() {
    local menu="$_AFLEET_DIR/afleet-model-menu.sh"
    if [[ ! -f "$menu" ]] || ! bash -n "$menu" 2>/dev/null; then
        echo "  ⚠ Model menu unavailable (afleet-model-menu.sh missing or broken)." >&2
        echo "    Use: af <project> <alias>   — aliases in setup/config/local-models.conf" >&2
        sleep 2
        return 1
    fi
    # shellcheck disable=SC1090
    source "$menu" 2>/dev/null || return 1

    # Optional: gives the menu real on-disk detection instead of "(size unknown)".
    if [[ -f "$_AFLEET_DIR/afleet-local-model.sh" ]] && bash -n "$_AFLEET_DIR/afleet-local-model.sh" 2>/dev/null; then
        # shellcheck disable=SC1090
        source "$_AFLEET_DIR/afleet-local-model.sh" 2>/dev/null || true
    fi

    local rows
    rows=$(build_model_rows) || return 1

    while true; do
        printf '\033[2J\033[H'
        if [[ -t 1 ]]; then
            printf '\033[38;5;220m    ▄▀█ █▀▀\033[0m   \033[38;5;245mModel\033[0m\n'
            printf '\033[38;5;220m    █▀█ █▀\033[0m    \033[38;5;240m━━━━━━━━━━━━\033[0m\n'
            printf '\n'
        fi
        echo "$rows" | render_model_menu
        printf '\n  ▸ '

        local sel
        read -r sel || sel=""

        [[ "$sel" == "q" || "$sel" == "Q" ]] && exit 0
        # Empty input and 0 both mean cloud Opus — the default, and the safe answer.
        if [[ -z "$sel" || "$sel" == "0" ]]; then
            MODEL_ARG=""
            return 0
        fi

        local pick
        pick=$(echo "$rows" | resolve_model_selection "$sel") || {
            printf '  %bInvalid selection: %s%b\n' "$C_RED" "$sel" "$C_RST"
            sleep 1
            continue
        }
        MODEL_ARG="$pick"
        return 0
    done
}

# ── SteamOS pre-flight ───────────────────────────────────────────────────────
# Detects SteamOS version change (after OS update) and auto-runs reprovision
# if system packages were wiped. Called before git sync and launch.
# Testable via overrides: STEAMOS_OS_RELEASE, STEAMOS_MARKER_FILE,
#   STEAMOS_CHECK_CMD (tool to verify; default: jq), STEAMOS_REPROVISION_SCRIPT
steamos_preflight() {
    local os_release="${STEAMOS_OS_RELEASE:-/etc/os-release}"
    [[ -f "$os_release" ]] && grep -qi steam "$os_release" 2>/dev/null || return 0

    local current_ver
    current_ver=$(grep "^VERSION_ID=" "$os_release" 2>/dev/null | cut -d= -f2)
    [[ -z "$current_ver" ]] && return 0

    local marker_file="${STEAMOS_MARKER_FILE:-$HOME/.steamos-provisioned-version}"
    local last_ver=""
    [[ -f "$marker_file" ]] && last_ver=$(cat "$marker_file" 2>/dev/null)

    # Already provisioned for this version
    [[ "$current_ver" == "$last_ver" ]] && return 0

    echo -e "${C_YEL}SteamOS version changed: ${last_ver:-<none>} -> ${current_ver}${C_RST}"

    local check_cmd="${STEAMOS_CHECK_CMD:-jq}"
    if ! command -v "$check_cmd" &>/dev/null; then
        echo -e "${C_BRED}System packages wiped ($check_cmd missing). Running reprovision...${C_RST}"
        local reprov="${STEAMOS_REPROVISION_SCRIPT:-$CONFIG_REPO/setup/reprovision-steamos.sh}"
        if [[ -f "$reprov" ]]; then
            bash "$reprov"
            if [[ $? -eq 0 ]]; then
                echo "$current_ver" > "$marker_file"
                echo -e "${C_CYN}Reprovision complete. Version marker updated.${C_RST}"
            else
                echo -e "${C_RED}Reprovision had errors. Will retry next launch.${C_RST}" >&2
                return 1
            fi
        else
            echo -e "${C_RED}Reprovision script not found: $reprov${C_RST}" >&2
            return 1
        fi
    else
        echo -e "${C_CYN}Packages intact. Updating version marker.${C_RST}"
        echo "$current_ver" > "$marker_file"
    fi
}

# ── Binary preflight (CFG-370) ──────────────────────────────────────────────
# Checks external binaries afleet depends on. Critical = abort. Optional = degrade.
# Testable via: AFLEET_PREFLIGHT_RESULT (receives "ok" or "missing:<list>")
afleet_check_binaries() {
    local missing_critical=() missing_optional=()
    for bin in git bash; do
        command -v "$bin" &>/dev/null || missing_critical+=("$bin")
    done
    # `timeout` is not listed: `_timeout` (lib-portable.sh) falls back to gtimeout/perl/bash.
    for bin in script node fzf; do
        command -v "$bin" &>/dev/null || missing_optional+=("$bin")
    done
    if (( ${#missing_critical[@]} )); then
        echo "  FATAL: required binaries missing: ${missing_critical[*]}" >&2
        echo "  Install them and retry." >&2
        AFLEET_PREFLIGHT_RESULT="missing:${missing_critical[*]}"
        return 1
    fi
    if (( ${#missing_optional[@]} )); then
        echo "  ⚠ Optional binaries missing: ${missing_optional[*]} (degraded mode)" >&2
        AFLEET_PREFLIGHT_RESULT="missing:${missing_optional[*]}"
        return 0
    fi
    AFLEET_PREFLIGHT_RESULT="ok"
    return 0
}

# ── Pre-pull all local repos (CFG-129) ───────────────────────────────────────
# Pulls all project repos listed in registry.md that exist locally.
# Prevents stale cross-project state (e.g., tmp/ false alarms from already-moved files).
# Non-fatal: failures are logged but don't block launch.
# Testable via: AFLEET_SYNC_LOG, AFLEET_SKIP_REPOS (pipe-separated paths), AFLEET_PULL_TIMEOUT
pre_pull_all_repos() {
    local timeout="${AFLEET_PULL_TIMEOUT:-10}"
    local skip_repos="${AFLEET_SKIP_REPOS:-}"
    local sync_log="${AFLEET_SYNC_LOG:-}"

    [[ -f "$SYNC_SCRIPT" ]] || return 0

    while IFS='|' read -r name path; do
        [[ -z "$path" ]] && continue
        [[ ! -d "$path/.git" ]] && continue

        # Skip repos already pulled by main launch
        if [[ -n "$skip_repos" ]]; then
            local skip=false
            IFS='|' read -ra skip_arr <<< "$skip_repos"
            for sp in "${skip_arr[@]}"; do
                [[ "$path" == "$sp" ]] && skip=true && break
            done
            $skip && continue
        fi

        if [[ -n "$sync_log" ]]; then
            echo "SYNC_CALLED path=$path" >> "$sync_log"
        fi

        _timeout "$timeout" bash "$SYNC_SCRIPT" --pull "$path" >/dev/null 2>&1 || true
    done < <(parse_registry)
}

# ── Worktree helper: create an isolated git worktree for follower mode ─────
# Updates global TARGET_DIR to the new worktree path so launch_mclaude cd's there.
# Also sets AFLEET_WORKTREE_MODE=1 + AFLEET_WORKTREE_MAIN + AFLEET_WORKTREE_BRANCH
# so post_session_cleanup can prompt to merge/clean up on exit.
# No trust or MCP seeding for the new path: Claude Code resolves a linked worktree to its main checkout for folder
# trust (.claude.json) and for .claude/settings.local.json — measured on 2.1.280 and 2.1.348 (CFG-1542 S5a), pinned by
# the `worktree*` scenarios of `cc-contract.sh pty`, which fail the update gate if a binary stops inheriting.
_create_worktree_and_retarget() {
    local main_dir="$1"
    local ts branch wt_root wt_path
    ts=$(date +%Y%m%d-%H%M%S)
    branch="afleet-wt-$ts"
    wt_root="$HOME/.afleet-worktrees"
    wt_path="$wt_root/${TARGET_NAME}-${ts}"

    if [[ ! -d "$main_dir/.git" && ! -f "$main_dir/.git" ]]; then
        echo "  ✖ Project is not a git repo — cannot create worktree." >&2
        return 1
    fi

    mkdir -p "$wt_root" 2>/dev/null || {
        echo "  ✖ Cannot create worktree root $wt_root" >&2
        return 1
    }

    local _err
    if ! _err=$(git -C "$main_dir" worktree add -b "$branch" "$wt_path" HEAD 2>&1); then
        echo "  ✖ git worktree add failed:" >&2
        echo "    $_err" >&2
        return 1
    fi

    TARGET_DIR="$wt_path"
    AFLEET_WORKTREE_MAIN="$main_dir"
    AFLEET_WORKTREE_BRANCH="$branch"
    export AFLEET_WORKTREE_MODE=1 AFLEET_WORKTREE_MAIN AFLEET_WORKTREE_BRANCH
    echo "  → Worktree created: $wt_path" >&2
    echo "    Branch: $branch" >&2
    echo "    Main session's lock is untouched." >&2
}

# ── Session lock acquisition (CFG-101) ──────────────────────────────────────
# Local lock (same-machine protection) + optional server lock (cross-machine).
# Server lock is best-effort — fails silently if AFD unreachable or no token.
#
# On conflict, offers two choices only:
#   w = create a git worktree and work there in follower mode
#   q = quit without launching
# No steal/force-release option — that's only possible via direct mclaude/cc
# invocation (documented escape hatch). See follower-mode.md.
#
# The wording is load-bearing, not decoration (CFG-533). The prompt used to offer
# "[w] Open in isolated git worktree (follower mode)" against "[q] Quit (default)".
# A colleague new to Claude Code met it, could not tell what either option would
# do to his work, pressed Enter, got "Session not started.", and reported the
# multi-session feature as broken. Everything here — plain-language description,
# Enter meaning the option that loses nothing, j/y accepted, '?' answered, unknown
# input named rather than silently treated as quit — exists to stop that happening
# to the next person. Keep it comprehensible to someone who does not know the word
# worktree; the term stays in the text so the experienced still find it.
# _afleet_explain_private_copy [orphan pids] [tmux holder] — with pids (CFG-1150: sessions whose terminal was closed
# but which kept running, session-orphan.sh), also offers [e] to end them and start here; with a holder
# ("<tmux session>|<socket>", CFG-1152: the session runs in tmux, e.g. started headless), offers [a] to attach to it.
_afleet_explain_private_copy() {
    if [[ -n "${1:-}" ]]; then
        cat >&2 <<EXPLAIN

  That session (pid ${1// /, }) has no terminal any more: its window or tab
  was closed, but it kept running in the background, invisible.
  [e] ends it (a clean /exit where possible) and starts your session here.
EXPLAIN
    elif [[ -n "${2:-}" ]]; then
        cat >&2 <<EXPLAIN

  That session runs in tmux session ${2%%|*} (started without a window).
  [a] attaches this terminal to it — the same session, not a second one.
EXPLAIN
    fi
    cat >&2 <<'EXPLAIN'

  You can still work here, on your own private copy of the project
  (a git worktree). Your files stay separate, the other session is
  not disturbed, and when you finish, afleet offers to merge your
  work back.

  [w] Work on a private copy   (or just press Enter)
EXPLAIN
    [[ -n "${1:-}" ]] && echo "  [e] End the session left without a terminal, and start here" >&2
    [[ -z "${1:-}" && -n "${2:-}" ]] && echo "  [a] Attach to that session (tmux session ${2%%|*})" >&2
    cat >&2 <<'EXPLAIN'
  [q] Stop, do not start a session
  [?] Explain this again
EXPLAIN
}

# _afleet_tmux_attach "<tmux session>|<socket>" — CFG-1152: show the session held in tmux in THIS terminal. Outside
# tmux: exec tmux attach (af is replaced; detaching ends it, the session keeps running). Inside a tmux client:
# switch-client. A dry run says what it would do.
_afleet_tmux_attach() {
    local name="${1%%|*}" sock="${1#*|}"
    if [[ "${DRY_RUN:-0}" == 1 ]]; then echo "  DRY_RUN: would attach to tmux session $name ($sock)" >&2; return 0; fi
    if [[ -n "${TMUX:-}" ]]; then
        tmux -S "$sock" switch-client -t="$name" 2>/dev/null && { echo "  → Switched to tmux session $name." >&2; return 0; }
        echo "  ✖ Cannot switch from this tmux client to $name — from a plain terminal: tmux -S $sock attach -t=$name" >&2
        return 0
    fi
    echo "  → Attaching to tmux session $name. Detach with Ctrl+B then D: the session keeps running, this terminal's af ends." >&2
    exec tmux -S "$sock" attach -t="$name"
}

afleet_acquire_session_lock() {
    local project_dir="$1"
    local project_name="$2"
    local lock_lib="$CONFIG_REPO/setup/scripts/session-lock.sh"
    local afd_lib="$CONFIG_REPO/afd/lib/afd-lib.sh"

    [[ -f "$lock_lib" ]] || return 0  # No lock library — skip

    source "$lock_lib" 2>/dev/null || { echo "  Warning: session-lock.sh failed to load" >&2; return 0; }
    local session_id
    session_id=$(_generate_session_id)

    # Acquire local lock. Pass afleet's own (non-CC) PID as the exclude so the
    # CFG-468 live-CC scan RUNS at pre-launch (non-empty exclude) and catches an
    # incumbent session whose lock decayed to a dead ephemeral pid — afleet is not
    # a CC process, so excluding it is harmless.
    if ! acquire_lock "$project_dir" "$session_id" "" "$$"; then
        echo "" >&2
        echo "  ⚠ Another Claude Code session is already working in this project." >&2
        lock_info "$project_dir" >&2
        # CFG-1150: the holder may be a session its closed terminal left behind (script(1) without a terminal) —
        # then the user may end it here instead of only working beside it.
        local _orphans="" _holder="" _orphan_lib="$CONFIG_REPO/setup/scripts/session-orphan.sh" _acquired=0
        if [[ -f "$_orphan_lib" ]] && source "$_orphan_lib" 2>/dev/null; then
            _orphans="$(session_orphans "$project_dir" "$$" 2>/dev/null)" || _orphans=""
            # CFG-1152: a session held in tmux (a headless start) can be attached to instead of copied
            [[ -n "$_orphans" ]] || { _holder="$(session_tmux_holder "$project_dir" "$$" 2>/dev/null)" || _holder=""; }
        fi
        _afleet_explain_private_copy "$_orphans" "$_holder"
        local _ans="" _tries=0
        while [ "$_tries" -lt 3 ]; do
            _tries=$((_tries + 1))
            printf '  Your choice [w]: ' >&2
            # Read the terminal directly; stdin may be a pipe. AFLEET_PROMPT_INPUT
            # is the test seam. Both failing means nobody can answer.
            if ! read -r _ans <"${AFLEET_PROMPT_INPUT:-/dev/tty}" 2>/dev/null && ! read -r _ans; then
                echo "" >&2
                echo "  → Nobody can answer this (no interactive terminal). Session not started." >&2
                return 1
            fi
            case "$_ans" in
                ''|w|W|j|J|y|Y)
                    _create_worktree_and_retarget "$project_dir" || return 1
                    return 0   # worktree is its own workspace — skip lock acquisition
                    ;;
                q|Q|n|N)
                    echo "  → Session not started." >&2
                    return 1
                    ;;
                e|E)
                    if [[ -z "$_orphans" ]]; then
                        echo "  '$_ans' is not one of the options." >&2
                    else
                        # shellcheck disable=SC2086  # a pid list
                        if session_end_orphans "$project_name" \
                            "e — at af's lock prompt for $project_name, the user chose to end the session left without a terminal (pid $_orphans)" \
                            $_orphans && acquire_lock "$project_dir" "$session_id" "" "$$"; then
                            echo "  → Ended. Starting your session here." >&2
                            _acquired=1; break
                        fi
                        echo "  ✖ The project is still held." >&2
                        _orphans="$(session_orphans "$project_dir" "$$" 2>/dev/null)" || _orphans=""
                    fi
                    _afleet_explain_private_copy "$_orphans" "$_holder"
                    ;;
                a|A)
                    if [[ -z "$_holder" ]]; then
                        echo "  '$_ans' is not one of the options." >&2
                        _afleet_explain_private_copy "$_orphans" "$_holder"
                    else
                        _afleet_tmux_attach "$_holder"
                        return 1   # attached elsewhere (or could not): this af starts no session of its own
                    fi
                    ;;
                '?')
                    _afleet_explain_private_copy "$_orphans" "$_holder"
                    ;;
                *)
                    echo "  '$_ans' is not one of the options." >&2
                    _afleet_explain_private_copy "$_orphans" "$_holder"
                    ;;
            esac
        done
        if (( ! _acquired )); then
            echo "  → No valid choice given. Session not started." >&2
            return 1
        fi
    fi

    # Export session ID for hooks (statusline heartbeat, SessionEnd release)
    export AFLEET_SESSION_ID="$session_id"

    # Try server lock — 409 = both-stop (CFG-101b)
    if [[ -f "$afd_lib" && -n "${AFD_TOKEN:-}" ]]; then
        source "$afd_lib" 2>/dev/null || { echo "  Warning: afd-lib.sh failed to load" >&2; return 0; }
        local _lock_rc=0
        # CFG-649: `hostname` is not guaranteed (SteamOS updates wipe inetutils),
        # and an EMPTY machine name in the mutex is a double-leader waiting to
        # happen. Inlined: afleet-lib.sh cannot reach get_hostname either.
        local _machine
        # CFG-1664 S0 (review H3): the lock's machine is the fleet id the afd client speaks as — AFD_MACHINE (the
        # environment, else ~/.afd-env, which sync.sh deploy / vault deploy write from setup/scripts/afd-machine-id.sh),
        # else the hostname as before. Never SCHED_MACHINE: that is the machine overlay's name, shared by both Decks.
        # The server maps a hostname to the id anyway (fleet_machines.aliases), so a lock taken under either routes right.
        _machine="${AFD_MACHINE:-}"
        [[ -n "$_machine" ]] || _machine=$(sed -n 's/^AFD_MACHINE=//p' "$HOME/.afd-env" 2>/dev/null | head -n 1)
        [[ -n "$_machine" ]] || _machine="$(hostname 2>/dev/null || uname -n 2>/dev/null \
            || cat /proc/sys/kernel/hostname 2>/dev/null || cat /etc/hostname 2>/dev/null \
            || echo "${HOSTNAME:-unknown}")"
        afd_lock_acquire "$project_name" "$_machine" "$session_id" "$$" 2>/tmp/.afleet-lock-msg || _lock_rc=$?
        if [[ "$_lock_rc" -eq 2 ]]; then
            echo "" >&2
            echo "  ✖ $(cat /tmp/.afleet-lock-msg 2>/dev/null)" >&2
            echo "  Both sessions should stop to avoid conflicts." >&2
            echo "  Use 'afd lock release $project_name' to force-clear if the other session is dead." >&2
            rm -f /tmp/.afleet-lock-msg
            return 1
        elif [[ "$_lock_rc" -ne 0 ]]; then
            echo "  ⚠ Server lock unavailable ($(cat /tmp/.afleet-lock-msg 2>/dev/null))" >&2
        fi
        rm -f /tmp/.afleet-lock-msg
    fi

    return 0
}

# ── resolve_project — Arg parsing + project resolution ──────────────────────
# Sets globals: CWD_OVERRIDE, SHOW_PICKER, PROJECT_ARG, MODE, PICKER_ALL,
#               TARGET_DIR, TARGET_NAME
# May exit for --help, --list, recovery subcommands, or errors.
resolve_project() {
    CWD_OVERRIDE=""
    SHOW_PICKER=false
    PROJECT_ARG=""
    MODE="launch"
    PICKER_ALL=0
    MODEL_ARG=""
    ACCOUNT_ARG=""          # claude-swap account for this terminal only (CFG-917)
    AFLEET_CONTINUE=""
    AFLEET_HOTSWAP="${AFLEET_HOTSWAP:-default}"   # CFG-922 per-session account store (in-session `swap <acct>`): 1 = asked for (--hotswap, strict), default = every launch (CFG-926a, soft), 0 = off (--no-hotswap)
    SHOW_MODEL_PICKER=false
    MCP_MODE="none"        # none | minimal | all  (CFG-506; default none by design)
    AFLEET_IDE="${AFLEET_IDE:-0}"   # CFG-991: pass --ide to the CLI; opt-in per launch, default off
    AFLEET_LAUNCHER_ASK="${AFLEET_LAUNCHER_ASK:-0}"   # CFG-1118: --launcher asks again which launcher af runs

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h)
                echo "Usage: afleet [<project>] [--list|-l] [--pick|-p] [--cwd <dir>]"
                echo ""
                echo "  afleet              Auto-detect project from CWD, or show project picker"
                echo "  afleet <project>    Open specific project by name or prefix (from registry.md)"
                echo "  afleet <proj> <model>  Run against a LOCAL model via LM Studio (e.g. af cfg gemma4)"
                echo "  afleet --models     Pick the model from a menu (cloud Opus or a local alias)"
                echo "  afleet --model <alias> Same, explicit form. Aliases: setup/config/local-models.conf"
                echo "     (local mode loads NO MCP servers by default)"
                echo "     -mcp                Load ALL MCP servers (usually too big for a local context)"
                echo "     mcp-                Load the minimal set only"
                echo "  afleet --list       Show available projects (non-interactive)"
                echo "  afleet --pick       Show interactive project picker"
                echo "  afleet --dash       Alias for --pick (backwards compat)"
                echo "  afleet --cwd <dir>  Override working directory for project detection"
                echo "  afleet --all        Include P4-P5 projects in picker"
                echo "  afleet --launcher   Ask again which Claude Code launcher af runs when more than one is installed"
                echo "                      (asked once, saved in ~/.claude/.cc-launcher; CC_LAUNCHER=<path> overrides it)"
                echo ""
                echo "IDE (CFG-991 — run af in the VS Code / JetBrains terminal, or /ide in the session):"
                echo "  afleet --ide        Also pass --ide to Claude Code (connects when exactly one IDE has the folder open)"
                echo "  afleet ide [status|lock-dirs|list|autoconnect on|off|autostart on|off [vscode|jetbrains]]"
                echo "                      What Claude Code will find; autoconnect writes the opt-in autoConnectIde"
                echo ""
                echo "Recovery:"
                echo "  afleet doctor       Health check — diagnose issues"
                echo "  afleet recover      Auto-diagnose and fix common issues"
                echo "  afleet rollback N   Roll back config repo by N commits + redeploy"
                echo "  afleet safe-mode    Launch Claude Code with minimal config"
                echo ""
                echo "Tools:"
                echo "  afleet transfer <file> <target-dir> [--replace-with-pointer]"
                echo "                      Hand a file to another project (copy + inbox item + commit)"
                exit 0 ;;
            --list|-l) MODE="list"; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            --pick|-p|--dash|-d) SHOW_PICKER=true; shift ;;
            --all) PICKER_ALL=1; shift ;;
            # Model submenu. Exact-literal patterns, so `-m` never swallows `-mcp`.
            --models|-m) SHOW_MODEL_PICKER=true; shift ;;
            --cwd) [[ $# -ge 2 ]] || { echo "Error: --cwd requires an argument" >&2; exit 1; }; CWD_OVERRIDE="$2"; shift 2 ;;
            # Recovery subcommands — delegate to afleet-recover.sh
            doctor|recover|rollback|safe-mode|safemode)
                if [[ -f "$_AFLEET_DIR/afleet-recover.sh" ]]; then
                    exec bash "$_AFLEET_DIR/afleet-recover.sh" "$@"
                else
                    echo "Recovery module not yet installed." >&2; exit 1
                fi ;;
            # Cross-project file handoff (CFG-427) — everything after the word is its own.
            transfer)
                shift
                if [[ -f "$_AFLEET_DIR/cross-project-transfer.sh" ]]; then
                    exec bash "$_AFLEET_DIR/cross-project-transfer.sh" "$@"
                else
                    echo "Transfer tool not yet installed (setup/scripts/cross-project-transfer.sh)." >&2; exit 1
                fi ;;
            --model) [[ $# -ge 2 ]] || { echo "Error: --model requires an argument" >&2; exit 1; }; MODEL_ARG="$2"; shift 2 ;;
            # claude-swap account for this terminal only (CFG-917): the per-session store pinned to it, see launch_mclaude.
            --account) [[ $# -ge 2 ]] || { echo "Error: --account requires an account (alias, number or email)" >&2; exit 1; }; ACCOUNT_ARG="$2"; shift 2 ;;
            --continue) AFLEET_CONTINUE=1; shift ;;
            --hotswap) AFLEET_HOTSWAP=1; shift ;;
            --no-hotswap) AFLEET_HOTSWAP=0; shift ;;   # CFG-926a: the default store off for this launch
            # IDE terminal mode (CFG-991): --ide is handed to the CLI; `ide …` only reports or
            # writes the opt-in, never launches — everything after the word is its own.
            --ide) AFLEET_IDE=1; shift ;;
            # Two launchers installed (CFG-1118): ask again which one af runs, and save the answer.
            --launcher) AFLEET_LAUNCHER_ASK=1; shift ;;
            ide)
                shift
                if [[ -f "$_AFLEET_DIR/afleet-ide.sh" ]]; then
                    exec bash "$_AFLEET_DIR/afleet-ide.sh" "$@"
                else
                    echo "IDE module not installed (setup/scripts/afleet-ide.sh)." >&2; exit 1
                fi ;;
            # MCP selection for local-model mode. DEFAULT IS NONE — the lean profile exists
            # because 13 servers' tool definitions do not fit a local context window.
            # Must be matched BEFORE the `-*` and `*` catch-alls below or they swallow these.
            -mcp)  MCP_MODE="all";     shift ;;
            mcp-)  MCP_MODE="minimal"; shift ;;
            -*) echo "Unknown option: $1" >&2; exit 1 ;;
            # First bare positional = project, second = local-model alias (CFG-506).
            # `af cfg-agent-fleet gemma4`. A lone token that is not a project but IS a known
            # alias is treated as the model, with the project resolved from cwd/picker.
            *)  if [[ -z "$PROJECT_ARG" ]]; then PROJECT_ARG="$1"; else MODEL_ARG="$1"; fi; shift ;;
        esac
    done

    if [[ -n "$AFLEET_CONTINUE" && -z "$ACCOUNT_ARG" ]]; then
        echo "Error: --continue is only supported together with --account <alias>" >&2; exit 1
    fi
    # CFG-1635: the account rides in the per-session store (CFG-922) and nowhere else — cswap session mode, which put
    # the session's config dir (and so its sessions/<pid>.json) into the account's claude-swap profile, is gone: such a
    # session was invisible to ListAgents / SendMessage from the mirror and the other way round. No store, no account.
    if [[ -n "$ACCOUNT_ARG" && "$AFLEET_HOTSWAP" == "0" ]]; then
        echo "Error: --account $ACCOUNT_ARG needs the hot-swap account store, which --no-hotswap / AFLEET_HOTSWAP=0 switches off — drop one of the two" >&2; exit 1
    fi

    # Lone-token disambiguation: `af gemma4` with no project.
    if [[ -n "$PROJECT_ARG" && -z "$MODEL_ARG" ]] && ! parse_registry 2>/dev/null | cut -d'|' -f1 | grep -qx "$PROJECT_ARG"; then
        if [[ -f "$CONFIG_REPO/setup/config/local-models.conf" ]] \
           && grep -vE '^\s*(#|$)' "$CONFIG_REPO/setup/config/local-models.conf" \
              | awk -F'|' '{gsub(/ /,"",$1); print $1}' | grep -qx "$PROJECT_ARG"; then
            MODEL_ARG="$PROJECT_ARG"; PROJECT_ARG=""
        fi
    fi

    # ── List mode ────────────────────────────────────────────────────────────
    if [[ "$MODE" == "list" ]]; then
        printf "%-25s %s\n" "Project" "Path"
        printf "%-25s %s\n" "-------" "----"
        parse_registry | while IFS='|' read -r name path; do
            local_exists=""
            [[ -d "$path" ]] && local_exists="*" || local_exists=" "
            printf "%-25s %s %s\n" "$name" "$path" "$local_exists"
        done
        exit 0
    fi

    # ── Binary preflight ─────────────────────────────────────────────────────
    afleet_check_binaries || _fallback_launch "missing critical binaries"

    # ── Model submenu (--models/-m) ──────────────────────────────────────────
    # FIRST, before project resolution and the project picker (owner decision 2026-08-13).
    # It used to run last, which meant `af -m` from a non-project cwd showed the
    # PROJECT picker and looked identical to a plain `af` — reported as "-m does
    # nothing". The model is the thing the flag asked for, so it is asked first.
    # A failure here leaves MODEL_ARG untouched — i.e. cloud Opus, the safe default.
    if [[ "${SHOW_MODEL_PICKER:-false}" == "true" ]]; then
        run_model_picker || true
    fi

    # ── Project resolution ───────────────────────────────────────────────────
    TARGET_DIR=""
    TARGET_NAME=""

    if [[ -n "$PROJECT_ARG" ]]; then
        # Try exact match first (case-insensitive)
        MATCH=$(parse_registry | grep -i "^${PROJECT_ARG}|" | head -1 || true)
        if [[ -z "$MATCH" ]]; then
            # Fall back to prefix match
            PREFIX_MATCHES=$(parse_registry | grep -i "^${PROJECT_ARG}" || true)
            MATCH_COUNT=$(echo "$PREFIX_MATCHES" | grep -c '.' || true)
            if [[ "$MATCH_COUNT" -eq 1 ]]; then
                MATCH="$PREFIX_MATCHES"
            elif [[ "$MATCH_COUNT" -gt 1 ]]; then
                echo "Error: prefix '$PROJECT_ARG' matches multiple projects:" >&2
                echo "$PREFIX_MATCHES" | while IFS='|' read -r name _path; do
                    echo "  - $name" >&2
                done
                exit 1
            else
                echo "Error: project '$PROJECT_ARG' not found in registry.md" >&2
                echo "Run 'afleet --list' to see available projects." >&2
                exit 1
            fi
        fi
        TARGET_NAME="${MATCH%%|*}"
        TARGET_DIR="${MATCH#*|}"
        if [[ ! -d "$TARGET_DIR" ]]; then
            echo "Error: project '$TARGET_NAME' directory does not exist: $TARGET_DIR" >&2
            exit 1
        fi
    else
        DETECT_DIR="${CWD_OVERRIDE:-$(pwd)}"
        [[ "$DETECT_DIR" == /mnt/* ]] && DETECT_DIR=""

        CHECK_DIR="${DETECT_DIR:-/}"
        while [[ "$CHECK_DIR" != "/" ]]; do
            BASENAME="$(basename "$CHECK_DIR")"
            if [[ -d "$CHECK_DIR/.claude" && -f "$CHECK_DIR/CLAUDE.md" ]]; then
                TARGET_DIR="$CHECK_DIR"
                TARGET_NAME="$BASENAME"
                break
            fi
            MATCH=$(parse_registry | grep -i "^${BASENAME}|" | head -1 || true)
            if [[ -n "$MATCH" ]]; then
                TARGET_NAME="${MATCH%%|*}"
                TARGET_DIR="${MATCH#*|}"
                break
            fi
            CHECK_DIR="$(dirname "$CHECK_DIR")"
        done

        # Fallback — show picker or auto-launch on first-run
        if [[ -z "$TARGET_DIR" ]]; then
            if [[ -d "$HOME/cfg-agent-fleet" ]]; then
                TARGET_DIR="$HOME/cfg-agent-fleet"
                TARGET_NAME="cfg-agent-fleet"
            elif [[ -d "$HOME/agent-fleet" ]]; then
                TARGET_DIR="$HOME/agent-fleet"
                TARGET_NAME="agent-fleet"
            else
                echo "Error: no project detected and no base project found" >&2
                exit 1
            fi
            # First-run: skip picker, go straight to config project
            if [[ -f "$TARGET_DIR/.setup-pending" ]]; then
                SHOW_PICKER=false
            else
                SHOW_PICKER=true
            fi
        fi
    fi

    # ── Interactive picker ───────────────────────────────────────────────────
    if $SHOW_PICKER; then
        PICKER_SHOW_ALL="$PICKER_ALL" run_picker || true
    fi
}

# ── pre_launch_sync — SteamOS preflight, git sync, Telegram, session lock ───
# Reads globals: TARGET_DIR, TARGET_NAME, CONFIG_REPO, SYNC_SCRIPT
pre_launch_sync() {
    # ── SteamOS pre-flight ───────────────────────────────────────────────────
    steamos_preflight || echo "  Warning: SteamOS preflight had issues — continuing" >&2

    # ── Git sync ─────────────────────────────────────────────────────────────
    start_spinner "Syncing repos…"

    # CFG-977: one verdict for this launch's pulls and its deploy. The pre-picker one is
    # reused when no picker ran (taken seconds ago; each probe scans the process table,
    # ~1 s); after a picker, which may have taken minutes, it is asked again.
    local _cfg_held=""
    if [[ -n "$_AFLEET_CFG_VERDICT" && "${SHOW_PICKER:-false}" != true && "${SHOW_MODEL_PICKER:-false}" != true ]]; then
        [[ "$_AFLEET_CFG_VERDICT" == held ]] && _cfg_held="config repo $AFLEET_CFG_HELD_WHY"
    elif _afleet_cfg_held "$CONFIG_REPO"; then
        _cfg_held="config repo $AFLEET_CFG_HELD_WHY"
    fi

    # Config repo already pulled pre-picker — only pull target if it's a different repo.
    # While the config repo is held no pull may auto-deploy (CFG-208): the deploy below
    # no longer runs to overwrite what such a deploy (e.g. ~/agent-fleet's) put live.
    if [[ "$TARGET_DIR" != "$CONFIG_REPO" && -f "$SYNC_SCRIPT" && -d "$TARGET_DIR/.git" ]]; then
        GIT_SYNC_NO_DEPLOY="$_cfg_held" bash "$SYNC_SCRIPT" --pull "$TARGET_DIR" >/dev/null 2>&1 || true
    fi

    # Pre-pull all other local repos (CFG-129) — prevents stale cross-project state.
    GIT_SYNC_NO_DEPLOY="$_cfg_held" AFLEET_SKIP_REPOS="$TARGET_DIR|$CONFIG_REPO" pre_pull_all_repos || true

    # Full deploy: hooks, settings, project rules, rosters, statusline, etc.
    # Replaces the old hook-only repair — sync.sh deploy is idempotent and
    # ensures settings.json env vars (CONFIG_REPO), hooks, and all config
    # are current after git pull. Suppressed output — errors still surface.
    # CFG-977 / Q-965-DEPLOY: SKIPPED while another live session holds the config
    # repo — its working tree is that session's in-progress work, deployed at its own
    # shutdown. One audit line, one console line; no HEAD-only deploy.
    if [[ -f "$CONFIG_REPO/sync.sh" ]]; then
        if [[ -n "$_cfg_held" ]]; then
            _afleet_cfg_defer "$CONFIG_REPO" "$TARGET_NAME"
        else
            bash "$CONFIG_REPO/sync.sh" deploy >/dev/null 2>&1 || true
        fi
    fi

    stop_spinner
    [[ -n "$AFLEET_LAUNCH_DEPLOY_NOTE" ]] && echo "$AFLEET_LAUNCH_DEPLOY_NOTE" >&2

    # ── Telegram-to-inbox (CFG-238) ──────────────────────────────────────────
    # Check AFD for unprocessed Telegram messages from between sessions.
    # Creates inbox entries routed by @project-name tags. 0 LLM tokens.
    type telegram_inbox_check &>/dev/null && { telegram_inbox_check || true; }

    # ── Project preflight (CFG-817) ──────────────────────────────────────────
    # A hand-made project gets its MCP choice pre-decided; other gaps only warn.
    type afleet_project_preflight &>/dev/null && afleet_project_preflight "$TARGET_DIR" "$TARGET_NAME"

    # ── Acquire session lock (CFG-101) ───────────────────────────────────────
    # Non-zero return = user chose quit OR worktree creation failed.
    # Either way we do NOT launch CC. This is deliberate — the old
    # "launching anyway" fallthrough was a bug that ignored the user's choice.
    afleet_acquire_session_lock "$TARGET_DIR" "$TARGET_NAME" || exit 0
}

# ── launch_mclaude — mclaude detection, TweakCC, banner, exec ───────────────
# Reads globals: DRY_RUN, TARGET_DIR, TARGET_NAME
# Sets globals: MCLAUDE_EXIT
# CFG-788: a dry run walks the real lock path (the lock-prompt tests depend on that) but
# must not leave the locks behind — a leaked lock blocked the next real launch with
# "another session is working here".
afleet_release_dry_run_locks() {
    # release_lock without a session id removes the lock only when its recorded PID is
    # THIS process — the dry run just wrote it, so that is the proof of ownership.
    if type release_lock &>/dev/null; then
        release_lock "$TARGET_DIR" >/dev/null 2>&1 || true
    fi
    if type afd_lock_release &>/dev/null && [[ -n "${AFD_TOKEN:-}" ]]; then
        afd_lock_release "$TARGET_NAME" >/dev/null 2>&1 || true
    fi
}

# CFG-991: the extra CLI args a launch adds — ` --ide` in IDE mode, nothing otherwise. One place,
# so the six launch lines below cannot drift apart (test-afleet.sh counts them).
_afleet_cc_extra_args() {
    [[ "${AFLEET_IDE:-0}" == 1 ]] && printf ' --ide'
    # CFG-1635: `af --account <acct> --continue` (what `swap <acct>` runs in a plain terminal) continues only a
    # conversation this directory had in the last 30 min (afleet_continue_arg, afleet-lib.sh) — an older transcript
    # would reload a stale session. Without the lib nothing is continued, and the launch says so.
    if [[ -n "${AFLEET_CONTINUE:-}" ]]; then
        local _cont=""
        if type afleet_continue_arg &>/dev/null; then
            _cont=$(afleet_continue_arg "$TARGET_DIR" "${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/config")
        else
            echo "  --continue needs afleet-lib.sh (afleet_continue_arg) — starting a fresh session." >&2
        fi
        [[ -n "$_cont" ]] && printf ' %s' "$_cont"
    fi
    return 0
}
# Before `--ide` goes to the CLI, say what it will find (advisory: the launch proceeds either way).
_afleet_ide_preflight_note() {
    [[ "${AFLEET_IDE:-0}" == 1 && -f "$_AFLEET_DIR/afleet-ide.sh" ]] || return 0
    bash "$_AFLEET_DIR/afleet-ide.sh" preflight "$TARGET_DIR" >&2 || true
}

# Sets MCLAUDE to the launcher this launch runs, "" when none (CFG-1118): afleet-lib's
# afleet_choose_launcher — CC_LAUNCHER, the choice saved in ~/.claude/.cc-launcher, or, with two
# installed and nothing saved (or --launcher), one asked for on the terminal — then the old walk of
# the known places and PATH when the lib is not loaded or its answer is not executable here.
_afleet_resolve_launcher() {
    MCLAUDE=""
    local _ask=""; [[ "${AFLEET_LAUNCHER_ASK:-0}" == 1 ]] && _ask=1
    if type afleet_choose_launcher &>/dev/null; then
        MCLAUDE="$(afleet_choose_launcher ${_ask:+--ask})" || MCLAUDE=""
    fi
    _afleet_runnable "$MCLAUDE" && return 0
    MCLAUDE=""
    local candidate
    for candidate in "${CC_LAUNCHER:-}" "$HOME/.local/bin/mclaude" "$HOME/.cc-mirror/bin/mclaude.cmd" "$(command -v mclaude 2>/dev/null || true)"; do
        _afleet_runnable "$candidate" && MCLAUDE="$candidate" && break
    done
}

launch_mclaude() {
    local _cc_extra; _cc_extra="$(_afleet_cc_extra_args)"
    _afleet_resolve_launcher   # before the dry-run report, so a dry run shows (and may ask) the launcher too
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "DRY_RUN: would cd to $TARGET_DIR and exec mclaude${ACCOUNT_ARG:+ as account $ACCOUNT_ARG}${AFLEET_CONTINUE:+ (continuing)}$([[ "$AFLEET_HOTSWAP" != 0 ]] && echo ' with a hot-swap account store')${_cc_extra:+ with$_cc_extra}${MCLAUDE:+ via $MCLAUDE}"
        afleet_release_dry_run_locks
        exit 0
    fi

    cd "$TARGET_DIR" 2>/dev/null || { echo "  Warning: cannot cd to $TARGET_DIR — using HOME" >&2; cd "$HOME"; }
    _afleet_ide_preflight_note

    if [[ -z "$MCLAUDE" ]]; then
        echo "Error: mclaude not found. Install via cc-mirror." >&2
        exit 1
    fi

    # `af --account <acct>` (CFG-917, reshaped by CFG-1635): the SAME launch as any other — the mirror is the config
    # dir, so this session records itself in the one sessions/ registry every fleet session reads (ListAgents,
    # SendMessage, the caretaker's watch and `afx care ask`) — with the per-session store pinned to <acct> before Claude Code
    # starts (cc-account-store.sh init --account: profile leased, link retargeted; the default account needs no pin).
    # Until 2026-12-21 this ran cswap session mode (CLAUDE_CONFIG_DIR = the account's claude-swap profile, its own
    # sessions/), which is why cross-account sessions could not see or message each other.
    if [[ -n "${ACCOUNT_ARG:-}" ]]; then
        if [[ -n "${MODEL_ARG:-}" ]]; then
            echo "Error: --account cannot be combined with a local model" >&2; exit 1
        fi
        export AFLEET_ACCOUNT="$ACCOUNT_ARG" AFLEET_CONTINUE="${AFLEET_CONTINUE:-}"
    fi

    # Per-session credential store (CFG-922, setup/scripts/cc-account-store.sh), on for every launch since CFG-926a
    # (the owner 2026-12-20), off with --no-hotswap / AFLEET_HOTSWAP=0: `! swap <acct>` inside this session then moves only this
    # session. Owner = this shell ($$), alive as long as the session (CC runs under script(1)); released in
    # post_session_cleanup. A default store that cannot be set up never blocks the launch (afleet_hotswap_store, rc 2) —
    # except with --account, where the store IS the account: strict, like --hotswap (resolve_project refused --no-hotswap).
    if [[ "$AFLEET_HOTSWAP" != "0" ]]; then
        local _store _hs_rc=0 _hs_mode=default
        [[ "$AFLEET_HOTSWAP" == 1 || -n "${ACCOUNT_ARG:-}" ]] && _hs_mode=explicit
        _store=$(afleet_hotswap_store "$_hs_mode" "$_AFLEET_DIR/cc-account-store.sh" "$AFLEET_SESSION_ID" $$ "$ACCOUNT_ARG") || _hs_rc=$?
        if [[ $_hs_rc -eq 0 ]]; then
            export AFLEET_ACCOUNT_STORE="$_store" CLAUDE_SECURESTORAGE_CONFIG_DIR="$_store"
        elif [[ $_hs_rc -eq 1 && -n "${ACCOUNT_ARG:-}" ]]; then
            echo "Error: --account $ACCOUNT_ARG: this session's account store could not be pinned to it (cc-account-store.sh init --account, its reason is above) — is claude-swap set up (afx cswap-setup) and the account registered (swap)?" >&2; exit 1
        elif [[ $_hs_rc -eq 1 ]]; then
            echo "Error: could not prepare the hot-swap account store (cc-account-store.sh init)" >&2; exit 1
        fi
    fi

    # ── Local model launcher (CFG-506) ───────────────────────────────────────
    # `mclaude` HARDCODES `export CLAUDE_CONFIG_DIR=…/config` on line 3 and is regenerated
    # by `cc-mirror update`, so patching it is not an option. Local mode therefore execs the
    # CC entrypoint directly via a generated shim, which also keeps every downstream
    # invocation below ($MCLAUDE under script(1)) unchanged.
    if [[ -n "${AFLEET_LOCAL_MODEL:-}" ]]; then
        local _cc_entry="" _c
        for _c in "${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/npm/node_modules/@anthropic-ai/claude-code/bin/claude" \
                  "${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe" \
                  "$(command -v claude 2>/dev/null || true)"; do
            [[ -n "$_c" && -x "$_c" ]] && _cc_entry="$_c" && break
        done
        if [[ -z "$_cc_entry" ]]; then
            echo "  Error: Claude Code entrypoint not found for local mode." >&2; exit 1
        fi
        # Refresh the lean profile from the repo at launch — idempotent, always current, and
        # avoids pointing CLAUDE_CONFIG_DIR at the git repo itself (CC writes session state
        # into that dir and would pollute the working tree).
        # Profile → config dir. The conf's 6th column picks which one (CFG-506).
        local _pdir
        case "${AFLEET_LOCAL_PROFILE:-lean}" in
            readonly) _pdir="config-readonly" ;;
            fleet)    _pdir="config-fleet" ;;
            *)        _pdir="config-local" ;;
        esac
        local _lean="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/$_pdir"
        local _leansrc="$CONFIG_REPO/setup/$_pdir"
        [[ -d "$_leansrc" ]] || { echo "  Error: lean profile source missing: $_leansrc" >&2; exit 1; }
        mkdir -p "$_lean" || { echo "  Error: cannot create $_lean" >&2; exit 1; }
        cp -f "$_leansrc/CLAUDE.md" "$_leansrc/settings.json" "$_leansrc/.mcp.json" "$_lean/" 2>/dev/null \
            || { echo "  Error: could not refresh lean profile into $_lean" >&2; exit 1; }

        # ── MCP selection (CFG-506) ──────────────────────────────────────────
        # none (default) = the zero-server .mcp.json just copied in.
        # mcp-  = minimal set.   -mcp = everything the cloud profile has.
        # Default is none because 13 servers' tool definitions do not fit a local window.
        # The readonly profile ignores the MCP flags entirely: several fleet servers can
        # write (gmail send, twitter post, github create), which is exactly what it must
        # never reach. A flag must not be able to widen a safety profile.
        local _srcmcp="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/config/.mcp.json"
        [[ "${AFLEET_LOCAL_PROFILE:-lean}" == "readonly" ]] && MCP_MODE="none"
        case "${MCP_MODE:-none}" in
            all)
                if [[ -f "$_srcmcp" ]]; then
                    cp -f "$_srcmcp" "$_lean/.mcp.json" && \
                    echo "  MCP: ALL ($(_python3 -I -c "import json;print(len(json.load(open('$_lean/.mcp.json')).get('mcpServers',{})))" 2>/dev/null || echo '?') servers) — tool definitions may not fit this context"
                else echo "  ! MCP: source .mcp.json not found, staying with none" >&2; fi ;;
            minimal)
                if [[ -f "$_srcmcp" ]]; then
                    _python3 -I - "$_srcmcp" "$_lean/.mcp.json" "${ALM_MCP_MINIMAL:-serena context7}" <<'PYMCP'
import json, sys
src, dst, keep = sys.argv[1], sys.argv[2], sys.argv[3].split()
d = json.load(open(src)); srv = d.get('mcpServers', {})
out = {k: v for k, v in srv.items() if k in keep}
json.dump({'_comment': 'minimal MCP set for local-model mode (mcp-)', 'mcpServers': out},
          open(dst, 'w'), indent=2)
print('  MCP: minimal — %s' % (', '.join(sorted(out)) or 'none matched'))
PYMCP
                else echo "  ! MCP: source .mcp.json not found, staying with none" >&2; fi ;;
            *) echo "  MCP: none (default)" ;;
        esac
        # ── The profile's MCP set must be AUTHORITATIVE ──────────────────────
        # CLAUDE_CONFIG_DIR does NOT scope MCP discovery. Hit live 2026-08-13: the
        # readonly profile declared zero servers and the session got twelve — CC
        # walked up from the project dir to ~/.mcp.json, and the project's own
        # .claude/settings.local.json carried enableAllProjectMcpServers, approving
        # them all. LM Studio built a ~4,880-rule GBNF from the tool schemas and
        # llama.cpp refused it, so every turn of that session returned a 400.
        # --strict-mcp-config makes --mcp-config the only source CC will consider,
        # which is what keeps `none` meaning none. Verified present in CC 2.1.220.
        # The two flags belong together: strict alone would mean NO servers ever and
        # would silently break the -mcp / mcp- flags instead of honouring them.
        #
        # ── --disallowedTools Workflow ───────────────────────────────────────
        # llama.cpp builds ONE GBNF grammar from every tool schema in the request.
        # Workflow's `script` field carries maxLength 524288, which emits
        # `tool-Workflow-schema-script ::= "\"" char{0,524288} "\""` and trips the
        # parser's guard: "number of repetitions exceeds sane defaults". The whole
        # grammar is then rejected, so the model refuses EVERY turn with a 400 and
        # Claude Code retries ten times — which is what the 2026-08-13 `ask` session
        # actually died of. It is a BUILT-IN tool, so it fires with zero MCP servers
        # and on any model served through llama.cpp. Verified 2026-08-14: identical
        # request, Workflow disallowed, grammar parses and the session answers.
        local _shim; _shim=$(mktemp "${TMPDIR:-/tmp}/afleet-local-XXXXXX.sh")
        cat > "$_shim" <<SHIM
#!/usr/bin/env bash
export CLAUDE_CONFIG_DIR="$_lean"
export ANTHROPIC_BASE_URL="${ANTHROPIC_BASE_URL:-}"
export ANTHROPIC_AUTH_TOKEN="${ANTHROPIC_AUTH_TOKEN:-}"
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
export AFLEET_LOCAL_MODEL="${AFLEET_LOCAL_MODEL:-}"
export AFLEET_LOCAL_CTX="${AFLEET_LOCAL_CTX:-}"
exec "$_cc_entry" --model "${AFLEET_LOCAL_MODEL:-}" \\
     --mcp-config "$_lean/.mcp.json" --strict-mcp-config \\
     --disallowedTools Workflow "\$@"
SHIM
        chmod +x "$_shim"
        MCLAUDE="$_shim"
        AFLEET_LOCAL_SHIM="$_shim"
    fi

    # ── TweakCC config repair ────────────────────────────────────────────────
    # CC updates reset tweakcc config.json to defaults. Re-apply our settings
    # so the CC built-in logo stays hidden and the AF banner is the only splash.
    # Runs every launch — idempotent, costs nothing if already correct.
    __tweakcc_cfg="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/tweakcc/config.json"
    if [[ -f "$__tweakcc_cfg" ]] && command -v node >/dev/null 2>&1; then
        node -e "
const fs = require('fs');
const f = '$__tweakcc_cfg';
const c = JSON.parse(fs.readFileSync(f, 'utf8'));
let changed = false;
if (c.settings?.misc?.hideStartupBanner !== true) { c.settings.misc.hideStartupBanner = true; changed = true; }
if (c.settings?.misc?.hideStartupClawd !== true) { c.settings.misc.hideStartupClawd = true; changed = true; }
if (changed) { fs.writeFileSync(f, JSON.stringify(c, null, 2) + '\n'); }
" 2>/dev/null || true
    fi

    # ── Banner: AF fleet banner with CC version ──────────────────────────────
    # Replaces both mclaude splash and CC built-in banner with a single clean banner.
    # CC_MIRROR_SPLASH=0 suppresses mclaude's splash; TweakCC hideStartupBanner
    # suppresses CC's built-in banner (requires cc-mirror tweak to be applied).
    # Clear screen first for clean transition from picker.
    if [[ -t 1 ]]; then
        printf '\033[2J\033[H'
        __cc_ver=""
        __cc_pkg="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/npm/node_modules/@anthropic-ai/claude-code/package.json"
        if [[ -f "$__cc_pkg" ]]; then
            __cc_ver=$(node -e "process.stdout.write(require('$__cc_pkg').version)" 2>/dev/null || true)
        fi
        printf '\n'
        printf '\033[38;5;220m    ▄▀█ █▀▀\033[0m   \033[38;5;245m%s\033[0m\n' "$TARGET_NAME"
        printf '\033[38;5;220m    █▀█ █▀\033[0m    \033[38;5;240m━━━━━━━━━━━━\033[0m\n'
        if [[ -n "$__cc_ver" ]]; then
            printf '              \033[38;5;243mClaude Code v%s\033[0m\n' "$__cc_ver"
        fi
        # A local session must be unmistakable — never let it be confused with a cloud one.
        if [[ -n "${AFLEET_LOCAL_MODEL:-}" ]]; then
            printf '              \033[38;5;208mLOCAL %s\033[0m \033[38;5;240m· %s · lean profile\033[0m\n' \
                   "$AFLEET_LOCAL_MODEL" "${AFLEET_LOCAL_MODEL_KEY:-?}"
        fi
        printf '\n'

    fi

    # First-run: write DON'T PANIC ASCII art to temp file, pass via --prompt-file or quoted arg
    INITIAL_PROMPT=""
    if [[ -f "$TARGET_DIR/.setup-pending" ]]; then
        INITIAL_PROMPT=$(cat << 'DONTPANIC'

 ██████╗   ██████╗  ███╗   ██╗ ████████╗
 ██╔══██╗ ██╔═══██╗ ████╗  ██║ ╚══██╔══╝
 ██║  ██║ ██║   ██║ ██╔██╗ ██║    ██║
 ██║  ██║ ██║   ██║ ██║╚██╗██║    ██║
 ██████╔╝ ╚██████╔╝ ██║ ╚████║    ██║
 ╚═════╝   ╚═════╝  ╚═╝  ╚═══╝    ╚═╝

 ██████╗  █████╗  ███╗   ██╗ ██╗  ██████╗
 ██╔══██╗██╔══██╗ ████╗  ██║ ██║ ██╔════╝
 ██████╔╝███████║ ██╔██╗ ██║ ██║ ██║
 ██╔═══╝ ██╔══██║ ██║╚██╗██║ ██║ ██║
 ██║     ██║  ██║ ██║ ╚████║ ██║ ╚██████╗
 ╚═╝     ╚═╝  ╚═╝ ╚═╝  ╚═══╝ ╚═╝  ╚═════╝

 Starting Agent Fleet.
DONTPANIC
)
    fi

    # ── Session terminal log ─────────────────────────────────────────────────
    # WT historySize caps at 32767 (SHORT_MAX). script(1) captures full terminal
    # output to a file. Last 3 logs per project, stored next to session-context.md.
    __afleet_logdir="$TARGET_DIR/docs/terminal-logs"
    mkdir -p "$__afleet_logdir" 2>/dev/null || true
    # Rotate: keep last 3
    ls -t "$__afleet_logdir"/session-*.log 2>/dev/null | tail -n +4 | xargs rm -f 2>/dev/null || true
    __afleet_logfile="$__afleet_logdir/session-$(date +%Y%m%d-%H%M%S).log"
    export MCLAUDE_SESSION_LOG="$__afleet_logfile"
    export AFLEET_LAUNCHED=1 AFLEET_PROJECT="$TARGET_NAME" CC_MIRROR_SPLASH=0

    # Terminal logging via script(1). GNU (util-linux) and BSD (macOS) have
    # incompatible flag sets: GNU uses -f -e -c CMD FILE, BSD uses FILE CMD ARGS.
    # Detect flavor, branch, or fall back to no-logging if script(1) is absent
    # (Fedora 42 splits it into util-linux-script).
    if command -v script &>/dev/null; then
        if script --version 2>/dev/null | grep -q util-linux; then
            # CFG-1150 (MG Q-1150-HUP "End with terminal"): util-linux script survives its terminal's hangup and
            # never passes it on, so a closed tab left the session running invisibly. A watcher beside script ends
            # the session when af's terminal goes, as a plain Claude Code would end (afleet-hangup.sh).
            if [[ -f "$_AFLEET_DIR/afleet-hangup.sh" ]] && bash -n "$_AFLEET_DIR/afleet-hangup.sh" 2>/dev/null; then
                # shellcheck disable=SC1091
                ( source "$_AFLEET_DIR/afleet-hangup.sh" && afleet_hangup_watch "$$" ) </dev/null >/dev/null 2>&1 &
            fi
            # GNU util-linux: -q quiet, -f flush, -e exit-code, -c CMD FILE
            if [[ -n "$INITIAL_PROMPT" ]]; then
                script -q -f -e -c "$MCLAUDE '${INITIAL_PROMPT//\'/\'\\\'\'}'$_cc_extra" "$__afleet_logfile"
            else
                script -q -f -e -c "$MCLAUDE$_cc_extra" "$__afleet_logfile"
            fi
            MCLAUDE_EXIT=$?
        else
            # BSD (macOS): script [-q] FILE COMMAND [ARGS...]
            # Does not propagate child exit code — capture via sidecar.
            local _exit_sidecar="$__afleet_logdir/.exit-code"
            if [[ -n "$INITIAL_PROMPT" ]]; then
                script -q "$__afleet_logfile" bash -c "$MCLAUDE '$INITIAL_PROMPT'$_cc_extra; echo \$? > '$_exit_sidecar'"
            else
                script -q "$__afleet_logfile" bash -c "$MCLAUDE$_cc_extra; echo \$? > '$_exit_sidecar'"
            fi
            MCLAUDE_EXIT=$(cat "$_exit_sidecar" 2>/dev/null || echo 1)
            rm -f "$_exit_sidecar"
        fi
    else
        echo "  ⚠ script(1) not found — terminal logging disabled (install util-linux-script)" >&2
        # $_cc_extra is unquoted on purpose: it is a word list (" --ide" or empty).
        # shellcheck disable=SC2086
        if [[ -n "$INITIAL_PROMPT" ]]; then
            "$MCLAUDE" "$INITIAL_PROMPT" $_cc_extra
        else
            "$MCLAUDE" $_cc_extra
        fi
        MCLAUDE_EXIT=$?
    fi

    # Remove the generated local-model shim (contains no secrets, but leave no litter).
    [[ -n "${AFLEET_LOCAL_SHIM:-}" ]] && rm -f "$AFLEET_LOCAL_SHIM"

    # Clear pre-launch banner from primary buffer so it doesn't linger after CC exits.
    # ONLY on clean exit — non-zero exit leaves error messages visible (CFG-370 lesson).
    [[ -t 1 && ${MCLAUDE_EXIT:-1} -eq 0 ]] && printf '\033[2J\033[H'
}

# ── post_session_cleanup — Worktree merge, drive reminder, exit ────────────
# Reads globals: MCLAUDE_EXIT, TARGET_DIR, AFLEET_WORKTREE_MODE,
#                AFLEET_WORKTREE_MAIN, AFLEET_WORKTREE_BRANCH
post_session_cleanup() {
    # CFG-922: CC has exited and this shell owns the per-session store — release it (never from
    # SessionEnd: that also fires on /clear, under a running CC).
    if [[ -n "${AFLEET_ACCOUNT_STORE:-}" ]]; then
        bash "$_AFLEET_DIR/cc-account-store.sh" release "$AFLEET_SESSION_ID" >/dev/null 2>&1 || true
    fi
    # ── Worktree cleanup ─────────────────────────────────────────────────────
    # If this session ran in an afleet-managed worktree, either auto-remove
    # (empty) or prompt to merge (has commits/changes).
    if [[ "${AFLEET_WORKTREE_MODE:-0}" == "1" && -n "${AFLEET_WORKTREE_MAIN:-}" \
          && -n "${AFLEET_WORKTREE_BRANCH:-}" && -d "$TARGET_DIR" ]]; then
        local main="$AFLEET_WORKTREE_MAIN"
        local branch="$AFLEET_WORKTREE_BRANCH"
        local main_head wt_head dirty ahead
        main_head=$(git -C "$main" rev-parse HEAD 2>/dev/null || echo "")
        wt_head=$(git -C "$TARGET_DIR" rev-parse HEAD 2>/dev/null || echo "")
        dirty=$(git -C "$TARGET_DIR" status --porcelain 2>/dev/null || echo "")
        ahead=0
        if [[ -n "$main_head" && -n "$wt_head" && "$main_head" != "$wt_head" ]]; then
            ahead=$(git -C "$TARGET_DIR" rev-list --count "$main_head..$wt_head" 2>/dev/null || echo 0)
        fi

        if [[ "$ahead" -eq 0 && -z "$dirty" ]]; then
            # Empty worktree — auto-remove silently
            git -C "$main" worktree remove --force "$TARGET_DIR" >/dev/null 2>&1 || true
            git -C "$main" branch -D "$branch" >/dev/null 2>&1 || true
            echo "  → Worktree cleaned up (no changes)." >&2
        else
            echo "" >&2
            echo "  Worktree has changes:" >&2
            [[ "$ahead" -gt 0 ]] && echo "    $ahead commit(s) ahead of main session's HEAD" >&2
            [[ -n "$dirty" ]]   && echo "    uncommitted file changes present" >&2
            echo "    Path:   $TARGET_DIR" >&2
            echo "    Branch: $branch" >&2
            printf '  Fast-forward merge into main session and delete worktree? [y/N] ' >&2
            local _ans=""
            # afleet runs under `script -c`, which consumes stdin, so the real
            # prompt must read the terminal directly. AFLEET_PROMPT_INPUT is the
            # test seam (CFG-474): without it the tests could only ever exercise
            # the no-controlling-terminal fallback, so the suite passed in CI and
            # hung forever for the human it was meant to gate.
            read -r _ans <"${AFLEET_PROMPT_INPUT:-/dev/tty}" 2>/dev/null || read -r _ans || _ans=""
            if [[ "$_ans" =~ ^[yY] ]]; then
                if [[ -n "$dirty" ]]; then
                    echo "  ✖ Uncommitted changes in worktree — commit or discard before merging." >&2
                    echo "  → Worktree preserved at $TARGET_DIR" >&2
                elif git -C "$main" merge --ff-only "$branch" >/dev/null 2>&1; then
                    git -C "$main" worktree remove --force "$TARGET_DIR" >/dev/null 2>&1 || true
                    git -C "$main" branch -D "$branch" >/dev/null 2>&1 || true
                    echo "  → Merged fast-forward and cleaned up." >&2
                else
                    echo "  ✖ Fast-forward merge failed (main branch diverged)." >&2
                    echo "  → Worktree preserved. Resolve manually:" >&2
                    echo "    git -C $main merge $branch" >&2
                fi
            else
                echo "  → Worktree preserved at $TARGET_DIR" >&2
                echo "    Clean up later: git -C $main worktree remove $TARGET_DIR" >&2
            fi
        fi
    fi

    # ── Drive unmount reminder (WSL only) ────────────────────────────────────
    # Claude Code can't unmount (no sudo), so remind the user to do it manually.
    _mounted_drives=""
    for mp in /mnt/d /mnt/wsl/data8tb; do
        mountpoint -q "$mp" 2>/dev/null && _mounted_drives="${_mounted_drives:+$_mounted_drives, }$mp"
    done
    if [[ -n "$_mounted_drives" ]]; then
        printf '\n%b  ⚠ External drives still mounted: %s%b\n' "$C_BYEL" "$_mounted_drives" "$C_RST"
        printf '%b  Eject from Windows: T7 Shield via tray icon, 8TB via "Safely Remove Hardware"%b\n\n' "$C_DIM" "$C_RST"
    fi

    exit $MCLAUDE_EXIT
}

# ── Source guard ─────────────────────────────────────────────────────────────
# When sourced for testing, only define functions — don't execute main logic
if [[ "${AFLEET_SOURCE_ONLY:-0}" == "1" ]]; then
    return 0 2>/dev/null || exit 0
fi

# ── Main execution ──────────────────────────────────────────────────────────
resolve_project "$@"
pre_launch_sync

# ── Local model mode (CFG-506) ──────────────────────────────────────────────
# A failure here ABORTS. Never fall back to the cloud model: silently spending Opus
# tokens when the user explicitly asked for a local model is the exact surprise this
# feature exists to prevent.
if [[ -n "${MODEL_ARG:-}" ]]; then
    if [[ -f "$_AFLEET_DIR/afleet-local-model.sh" ]] && bash -n "$_AFLEET_DIR/afleet-local-model.sh" 2>/dev/null; then
        # shellcheck disable=SC1090
        source "$_AFLEET_DIR/afleet-local-model.sh"
        alm_prepare "$MODEL_ARG" || { echo "  Local model setup failed — aborting (no cloud fallback)." >&2; exit 1; }
    else
        echo "  afleet-local-model.sh missing or broken — cannot run local model mode." >&2; exit 1
    fi
fi

# One braced block that ends in exit: bash reads a script one command at a time, and a session runs for hours while
# afleet.sh may be rewritten in place (a commit, an edit) — two bare lines here made the next read land mid-line in
# the new file ("line 1188: 2: command not found", 2026-11-30) and skip post_session_cleanup. bash parses the whole
# block before running it and never reads past the exit (test-afleet-tail.sh).
{ launch_mclaude; post_session_cleanup; exit; }
