#!/usr/bin/env bash
# Check group 24b: the deployed MCP config holds the template's servers for this machine (CFG-1518).
#
# Runs EVERY SessionStart, ungated: setup/scripts/mcp-render.py check reads two files and the template
# (milliseconds, no network). 2026-12-13: both MCP config copies held a test fixture's single dummy
# server `x` for 14 hours — `mclaude mcp list` said "No MCP servers configured" and no session said a
# word, because nothing compared the deployed file with setup/config/mcp.json.template.
#
# Contract: FAIL lines of the renderer's check — MCP_EMPTY (0 servers), MCP_MISSING (fewer servers
# than the template expects for this machine: template minus the `exclude`/`optional` lines of
# setup/config/mcp-servers.conf and machines/<m>/mcp-servers.conf), MCP_PLACEHOLDER (a `__X__` left
# in a deployed server), MCP_INVALID, MCP_MISSING_FILE — go to WARNINGS with their measured values and
# the fix named. Extra servers (github-work, ris, a project's own) are never a warning. The machine
# comes from SCHED_MACHINE (the settings overlay env), FLEET_MACHINE, or the repo's machine map.
# No cc-mirror config dir → nothing to check. No python → silent (the renderer is python).
# Shared vars used: CONFIG_REPO, CC_MIRROR_DIR, WARNINGS

_mc_script="${CONFIG_REPO:-}/setup/scripts/mcp-render.py"
_mc_mirror="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}"
_mc_py="$(_fleet_python 2>/dev/null || true)"
if [ -f "$_mc_script" ] && [ -d "$_mc_mirror/config" ] && [ -n "$_mc_py" ]; then
    _mc_to=""
    command -v timeout >/dev/null 2>&1 && _mc_to="timeout ${MCP_CHECK_TIMEOUT:-15}"
    _mc_out=""
    # shellcheck disable=SC2086  # _mc_to and _mc_py are deliberately word-split (timeout N / py -3)
    _mc_out=$(CC_MIRROR_DIR="$_mc_mirror" $_mc_to $_mc_py -I "$_mc_script" check 2>/dev/null) || true
    _mc_fails=$(printf '%s\n' "$_mc_out" | grep '^FAIL:' | sed 's/^FAIL: //' | tr '\n' ';' | sed 's/;$//')
    if [ -z "$_mc_out" ]; then
        WARNINGS="${WARNINGS:+$WARNINGS | }MCP: the config check produced no output (crashed or timed out) — the MCP servers under $_mc_mirror/config are unverified this session. Run by hand: afx mcp-render check"
    elif [ -n "$_mc_fails" ]; then
        WARNINGS="${WARNINGS:+$WARNINGS | }MCP: the deployed MCP config does not match setup/config/mcp.json.template — $_mc_fails. Details: afx mcp-render check. Rebuild it from the template (dated backup kept beside it, extra servers kept): afx vault deploy --rebuild-mcp, then restart. A server this machine must not have: 'exclude <server>' in setup/config/machines/<machine>/mcp-servers.conf"
    fi
fi
