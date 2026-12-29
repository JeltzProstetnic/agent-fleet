#!/usr/bin/env bash
# afleet-launch.sh — afleet's launch: launch_mclaude and its helpers (dry-run lock release, CC args, IDE note, launcher), moved unchanged out of afleet.sh at its 600-line split (CFG-171,
# CFG-1799, 2026-12-28). Sourced by afleet.sh after afleet-lib.sh (missing or broken: afleet falls back to the degraded
# launch); the functions read afleet's globals at call time, as before. Tests: setup/tests/test-afleet*.sh.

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
