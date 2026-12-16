#!/usr/bin/env bash
# Check group 24c: CFG-1545 — the config-dir CLAUDE.md import on Claude Code >= 2.1.347.
#
# With CLAUDE_CONFIG_DIR set, Claude Code >= 2.1.347 reads $CLAUDE_CONFIG_DIR/CLAUDE.md and no longer
# ~/.claude/CLAUDE.md or ~/.claude/rules — every global rule is gone from the session, and the TUI says
# so only in a footer line. Measured fix (CFG-1542 S1): $CLAUDE_CONFIG_DIR/CLAUDE.md = `@~/.claude/CLAUDE.md`.
# cc-configdir-claudemd.sh check decides — OK / MISSING / NOT_NEEDED (config dir IS ~/.claude, as on a
# machine whose config dir is a symlink to it; or a version below 2.1.347, where nothing may be written).
# MISSING goes to WARNINGS with the measured state and the fix (afx cc-configdir-claudemd ensure …).
# The installed version is read as cc-install-invariants.sh reads it (`installed-version`); when none is
# determinable, check 24's UNKNOWN already says so — not repeated here. Filesystem only, milliseconds.
# Shared vars used: CONFIG_REPO, CC_MIRROR_DIR, CLAUDE_CONFIG_DIR, WARNINGS

_cdc_script="${CONFIG_REPO:-}/setup/scripts/cc-configdir-claudemd.sh"
_cdc_mirror="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}"
if [ -f "$_cdc_script" ] && [ -d "$_cdc_mirror" ]; then
    _cdc_cfg="${CLAUDE_CONFIG_DIR:-$_cdc_mirror/config}"
    _cdc_to=""
    command -v timeout >/dev/null 2>&1 && _cdc_to="timeout ${CC_INSTALL_CHECK_TIMEOUT:-20}"
    _cdc_ver=""
    _cdc_ver=$($_cdc_to bash "$_cdc_script" installed-version "$_cdc_mirror" 2>/dev/null) || _cdc_ver=""
    if [ -n "$_cdc_ver" ]; then
        _cdc_out=""
        if ! _cdc_out=$($_cdc_to bash "$_cdc_script" check "$_cdc_cfg" "$_cdc_ver" 2>&1); then
            WARNINGS="${WARNINGS:+$WARNINGS | }CC_CONFIGDIR_CLAUDEMD: ${_cdc_out:-check produced no output (crashed or timed out) for $_cdc_cfg at $_cdc_ver} — THIS session runs without the global CLAUDE.md and ~/.claude/rules; after the fix, end and restart the session."
        fi
    fi
fi
