#!/usr/bin/env bash
# afleet-pre.sh — afleet's picker, pre-flights, repo pre-pull, worktree helper and session-lock acquisition, moved unchanged out of afleet.sh at its 600-line split (CFG-171,
# CFG-1799, 2026-12-28). Sourced by afleet.sh after afleet-lib.sh (missing or broken: afleet falls back to the degraded
# launch); the functions read afleet's globals at call time, as before. Tests: setup/tests/test-afleet*.sh.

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
