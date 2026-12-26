#!/usr/bin/env bash
# sync-lib/deploy-offers.sh — deploy_startup_offers (CFG-1596 follow-up), sourced by sync-lib/deploy.sh.
# Claude Code 2.1.348 draws "Teach auto mode about your environment?" once auto mode has denied >= 5 actions; a fleet
# session has nobody to answer it and stops there. setup/scripts/cc-startup-offers.py writes the binary's own answer
# (autoModeEnvSetup.dismissed = true) — but only cc-update.sh and the cswap shim called it, so a machine with no update
# since the fix kept an open offer (the Z8, measured 2026-12-26 03:5x: {denials: 5}, no answer). `sync.sh deploy` runs
# on every machine at every session end, so it answers the active config dir's .claude.json here too.
#   Config dir: $CLAUDE_CONFIG_DIR, else ~/.cc-mirror/mclaude/config. No .claude.json → nothing (Claude Code makes its
#   own; the next deploy answers it). Any failure is a warning — never a failed deploy.

deploy_startup_offers() {
    local seeder="$SCRIPT_DIR/setup/scripts/cc-startup-offers.py"
    local dir="${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}" f out py
    f="$dir/.claude.json"
    [ -f "$seeder" ] && [ -f "$f" ] || return 0
    py="$(command -v python3 || command -v python || true)"
    [ -n "$py" ] || { log_warn "Startup offers: no python3 — run $seeder ensure $f by hand (CFG-1596)"; return 0; }
    if out="$("$py" -I "$seeder" ensure "$f" 2>&1)"; then
        case "$out" in DISMISSED*) log_info "Startup offers: answered the auto-mode environment offer in $f (CFG-1596)" ;; esac
    else
        log_warn "Startup offers: ${out%%$'\n'*}"
    fi
    return 0
}
