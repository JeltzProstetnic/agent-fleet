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

# The picker, the pre-flights, the pre-pull, the worktree helper and the session lock lives in afleet-pre.sh beside this file (moved at the 600-line split, CFG-171, CFG-1799); a missing or broken copy
# falls back like afleet-lib.sh does.
if [[ -f "$_AFLEET_DIR/afleet-pre.sh" ]] && bash -n "$_AFLEET_DIR/afleet-pre.sh" 2>/dev/null; then
    source "$_AFLEET_DIR/afleet-pre.sh" || _fallback_launch "afleet-pre.sh sourcing failed"
else
    _fallback_launch "afleet-pre.sh missing or has syntax errors"
fi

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

# launch_mclaude and its helpers lives in afleet-launch.sh beside this file (moved at the 600-line split, CFG-171, CFG-1799); a missing or broken copy
# falls back like afleet-lib.sh does.
if [[ -f "$_AFLEET_DIR/afleet-launch.sh" ]] && bash -n "$_AFLEET_DIR/afleet-launch.sh" 2>/dev/null; then
    source "$_AFLEET_DIR/afleet-launch.sh" || _fallback_launch "afleet-launch.sh sourcing failed"
else
    _fallback_launch "afleet-launch.sh missing or has syntax errors"
fi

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
