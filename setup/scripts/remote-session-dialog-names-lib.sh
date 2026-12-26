#!/usr/bin/env bash
# remote-session-dialog-names-lib.sh — the NAMES of Claude Code's dialogs as the driver reports and answers them (split out of
# remote-session-dialog-lib.sh at the 600-line line, CFG-1768): which names answer-dialog takes (RS_ANSWER_LABELS), which of them
# Claude Code draws numbered (RS_NUMBERED_LABELS — a permission prompt is numbered too and is NOT one), how a report words each
# name (dialog_label), and the auto-mode refusal's own report lines (_rs_autodeny_lines). Sourced by remote-session-dialog-lib.sh
# before anything else there; pure functions over lib-rs-screen.py's names (`dialog`, `autodeny`). Tested in
# setup/tests/test-remote-session-dialog-names-lib.sh. Overridable: RS_SCREEN_PY (the lib's path).

RS_SCREEN_PY="${RS_SCREEN_PY:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-rs-screen.py}"
# CFG-1768: `auto-deny` — the approval prompt for a call Claude Code's auto-mode classifier refused (COMPOSED shape, fixtures/cfg1768/
# README.md): a NUMBERED single-choice picker answered like the others, the cursor moved one verified key at a time, Enter once.
RS_ANSWER_LABELS="folder-trust mcp-server external-imports auto-deny"
RS_NUMBERED_LABELS="auto-deny"   # the answerable dialogs whose options Claude Code numbers

# dialog_label <name> — how a report names a Claude Code dialog (rs_screen_dialog's names)
dialog_label() {
    case "$1" in
        folder-trust)     echo "the folder-trust dialog (\"Is this a project you created or one you trust?\")" ;;
        external-imports) echo "the external-imports dialog (\"Allow external CLAUDE.md file imports?\")" ;;
        mcp-server)       echo "the MCP-server approval dialog (\"New MCP server found in this project\")" ;;
        permission)       echo "a tool permission prompt (\"Do you want to proceed?\" — held for AFOS by its hook while AFOS is open, CFG-1542 S4; else answered at its console)" ;;
        auto-deny)        echo "the auto-mode refusal prompt (Claude Code asks whether the call its classifier refused may run, CFG-1768)" ;;
        auto-nudge)       echo "the auto-mode default nudge (\"Make auto mode your default permission mode?\", Claude Code 2.1.348)" ;;
        login)            echo "the /login selector (\"Select login method\" — the user logs in at the console)" ;;
        theme)            echo "the first-run theme picker" ;;
        usage-limit)      echo "the usage-limit menu (typing allowed with a Telegram warning, Q-1542-6)" ;;
        ask)              echo "an AskUserQuestion or another picker (not an approval dialog)" ;;
        *)                echo "a Claude Code selector (an option list waiting for a key)" ;;
    esac
}

# _rs_autodeny_lines <pid> — CFG-1768: what the auto-mode classifier refused and why, as the report names it for the AFOS card
# (`  the refusal: Bash — Destructive or Unwanted Action`, `  the call: rm -rf build/`), from lib-rs-screen.py autodeny over the
# session's screen (rs_screen_text, remote-session-lib.sh); nothing when the screen cannot say (the card then names the dialog
# without them). Always 0.
_rs_autodeny_lines() {
    local js; js=$(rs_screen_text "$1" 2>/dev/null | python3 -I "$RS_SCREEN_PY" autodeny 2>/dev/null) || return 0
    python3 -I -c '
import json, sys
d = json.loads(sys.argv[1])
if d.get("tool") or d.get("reason"):
    print("  the refusal: %s — %s" % (d.get("tool") or "?", d.get("reason") or "(reason not readable)"))
if d.get("what"):
    print("  the call: %s" % d["what"])' "$js" 2>/dev/null
    return 0
}
