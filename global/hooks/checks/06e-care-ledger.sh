#!/usr/bin/env bash
# Check group 6e: the caretaker's ledger of conditional orders (CFG-1467)
# Checks: 6e.1
# Shared vars used: PROJECT_DIR, IDENTITY_MSG
#
# The owner 2026-12-12: conditional orders ("start the alpha session once back on the main account", "pause at 97 %") held only in the
# caretaker's context were applied late or wrong, and caretaking spans sessions (a cls under care restarts the
# caretaker, CFG-1330). When THIS project is the caretaker (~/.afd-care's project field, armed or active), one
# line names every open item of the ledger — the `## Ledger` section of the newest docs/pending-care-*.md with
# Action: present (lib-care-ledger.sh) — so a caretaker that restarted or lost the thread reads its orders
# before its first turn. Identity part of the payload (never spilled), capped: the ids always, each trigger and
# action shortened, the item text cut at 400 chars. 0 LLM tokens; silent for every other session and when
# nothing is open. The watch's CARE_LEDGER_DUE / CARE_LEDGER_OPEN lines and `afx care ledger` are the running
# counterpart (session-care.md §Run).

_cl_care="${CARE_FILE:-$HOME/.afd-care}"
_cl_lib="$(dirname "${BASH_SOURCE[0]}")/../lib-care-ledger.sh"
_cl_state="" _cl_project=""
if [ -f "$_cl_care" ] && [ -f "$_cl_lib" ]; then
    read -r _cl_state _ _ _cl_project _ < "$_cl_care" 2>/dev/null || _cl_state=""
    _cl_me=$(basename "$PROJECT_DIR" | tr '[:upper:]' '[:lower:]')
    _cl_project=$(printf '%s' "$_cl_project" | tr '[:upper:]' '[:lower:]')
    if { [ "$_cl_state" = armed ] || [ "$_cl_state" = active ]; } && [ -n "$_cl_me" ] && [ "$_cl_project" = "$_cl_me" ]; then
        # shellcheck source=../lib-care-ledger.sh
        source "$_cl_lib" 2>/dev/null || true
        _cl_file=""
        if type care_ledger_scan >/dev/null 2>&1 && _cl_file=$(CARE_LEDGER_DIR="$PROJECT_DIR" care_ledger_file) \
           && care_ledger_scan "$_cl_file"; then
            _cl_n=0 _cl_ids="" _cl_items=""
            for (( _cl_i = 0; _cl_i < LEDGER_N; _cl_i++ )); do
                [ "${LEDGER_STATE[_cl_i]}" = open ] || continue
                _cl_n=$((_cl_n + 1))
                _cl_ids="${_cl_ids:+$_cl_ids }${LEDGER_ID[_cl_i]}"
                _cl_t="${LEDGER_TRIGGER[_cl_i]}"; [ ${#_cl_t} -gt 40 ] && _cl_t="${_cl_t:0:39}…"
                _cl_a="${LEDGER_ACTION[_cl_i]}"; [ ${#_cl_a} -gt 60 ] && _cl_a="${_cl_a:0:59}…"
                _cl_items="${_cl_items:+$_cl_items; }${LEDGER_ID[_cl_i]}: $_cl_t → $_cl_a"
            done
            [ ${#_cl_items} -gt 400 ] && _cl_items="${_cl_items:0:399}… (ids: $_cl_ids)"
            if [ "$_cl_n" -gt 0 ]; then
                IDENTITY_MSG="${IDENTITY_MSG:+$IDENTITY_MSG | }CARE_LEDGER_OPEN: $_cl_n open in docs/$(basename "$_cl_file") — $_cl_items — you are the caretaker: check each now (afx care ledger list | done <id> | add)."
            fi
        fi
    fi
fi
