#!/usr/bin/env bash
# care-ledger.sh — `afx care ledger add|done|list`: the caretaker's ledger of conditional orders (CFG-1467).
#
# The owner 2026-12-12: "keep a caretaking ledger that tracks caretaking jobs, like a scratchpad that you check with a
# timer to make sure you can follow caretaking long term, since it usually spans multiple sessions". The ledger is
# the `## Ledger` section of the care pending file — the newest docs/pending-care-*.md with `Action: present` in
# the caretaker's project (the registry row of the project named in ~/.afd-care; with care off, the git repo the
# command runs in; CARE_LEDGER_DIR / CARE_LEDGER_FILE override) — so it lives where §Prepare 4 of
# session-care.md already keeps the shift's orders, and spans sessions with the file. care.sh hands
# `care ledger …` here, so the command is `afx care ledger …`:
#   add "<trigger>" "<action>" "<the owner's words>"   a new item L-<n> (an undated `at HH:MM` gets today's date
#                                                       while still ahead, else tomorrow's)
#                                                       → CARE_LEDGER_ADDED L-<n> (<kind>) <file> — trigger: …
#   done <id> [note]                                    strike it: `~~L-<n>~~ done HH:MM (note)`
#                                                       → CARE_LEDGER_DONE L-<n> <file>
#   list                                                `# <file>`, then one line per item:
#                                                       L-<n> open <kind> | done HH:MM · trigger: … · action: …
# The grammar of machine-checkable triggers is in lib-care-ledger.sh's header; a free-text trigger (kind text) is
# accepted and listed, never fired. The watch (care-watch.sh) prints CARE_LEDGER_DUE <id> <trigger> once when a
# trigger holds and CARE_LEDGER_OPEN <n> <ids> every 30 min while items are open; the SessionStart check
# (06e-care-ledger.sh) shows the caretaker its open items. The file is a tracked repository file: commit it as
# the pending file is committed. Nothing here arms, ends or reads care state beyond the caretaker's project name.
# Exit: 0 done; 2 usage; 3 no ledger file (write the care pending file first, §Prepare 4) or <id> not an open
# item; 1 the file could not be written; 4 the libs are missing or bash is older than 4.2.
# Env: CARE_LIB (default the DEPLOYED ~/.claude/hooks/lib-care.sh, as care.sh; lib-care-ledger.sh is read beside
# it), CARE_LEDGER_FILE, CARE_LEDGER_DIR, CARE_NOW (tests: the clock), lib-care.sh's CARE_FILE, CARE_REGISTRY.
# Tests: setup/tests/test-care-ledger.sh

usage() {
    cat >&2 <<'EOF'
usage: afx care ledger add "<trigger>" "<action>" "<the owner's words>"   — a new item L-<n>
       afx care ledger done <L-n> [note]                                  — strike it as done
       afx care ledger list                                               — every item with state and kind
triggers the watch fires: at HH:MM [YYYY-MM-DD] · [<account>] 7d >= N % · [<account>] 5h >= N % ·
job <tmux-launch name> done · 5h reset · 7d reset [<account>]; anything else is listed only
EOF
    exit 2
}

load_libs() {
    CARE_LIB="${CARE_LIB:-$HOME/.claude/hooks/lib-care.sh}"
    if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) \
       && source "$CARE_LIB" 2>/dev/null && source "$(dirname "$CARE_LIB")/lib-care-ledger.sh" 2>/dev/null; then
        return 0
    fi
    echo "CARE_LEDGER_BROKEN: lib-care.sh + lib-care-ledger.sh not loaded from $(dirname "$CARE_LIB") (missing, or bash ${BASH_VERSION} is older than 4.2); nothing changed." >&2
    exit 4
}

# the_file — FILE = the ledger file: CARE_LEDGER_FILE, else the caretaker project's (CARE_LEDGER_DIR, its registry
# row), else — care off, or a project the registry does not know — the git repo this command runs in; exit 3
# saying what is missing
the_file() {
    local d
    care_paths; care_read || true
    d=$(care_ledger_dir) || d=$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null) || d="$PWD"
    FILE=$(care_ledger_file "$d") && return 0
    if [[ -n "${CARE_LEDGER_FILE:-}" ]]; then
        echo "care-ledger: CARE_LEDGER_FILE=$CARE_LEDGER_FILE does not exist; nothing changed." >&2
    else
        echo "care-ledger: no docs/pending-care-*.md with Action: present in $d — write the care pending file first (session-care.md §Prepare 4), or set CARE_LEDGER_FILE; nothing changed." >&2
    fi
    exit 3
}

the_clock() { NOW="${CARE_NOW:-}"; [[ "$NOW" =~ ^[0-9]+$ ]] || printf -v NOW '%(%s)T' -1; }

cmd_add() {
    local trig id note=""
    trig=$(care_ledger_normalise "$1" "$NOW")
    LEDGER_NOW="$NOW" care_ledger_trigger_kind "$trig"
    [[ "$LT_KIND" == text ]] && note=" — free text: listed by the watch, never fired"
    [[ "$LT_KIND" == at && -z "$LT_EPOCH" ]] && note=" — WARNING: date cannot read this time, the watch will not fire it"
    id=$(care_ledger_add "$FILE" "$trig" "$2" "$3") || { echo "care-ledger: $FILE could not be written; nothing changed." >&2; exit 1; }
    echo "CARE_LEDGER_ADDED $id ($LT_KIND) $FILE — trigger: $trig$note"
}

cmd_done() {
    local rc=0
    care_ledger_done "$FILE" "$1" "${2:-}" "$NOW" || rc=$?
    case "$rc" in
        0) echo "CARE_LEDGER_DONE $1 $FILE" ;;
        3) echo "care-ledger: $1 is not an open item of $FILE (afx care ledger list shows them); nothing changed." >&2; exit 3 ;;
        *) echo "care-ledger: $FILE could not be written; nothing changed." >&2; exit 1 ;;
    esac
}

cmd_list() {
    local i st
    care_ledger_scan "$FILE" || { echo "care-ledger: $FILE cannot be read." >&2; exit 1; }
    echo "# $FILE"
    (( LEDGER_N )) || { echo "(no ledger items — afx care ledger add \"<trigger>\" \"<action>\" \"<the owner's words>\")"; return 0; }
    for (( i = 0; i < LEDGER_N; i++ )); do
        if [[ "${LEDGER_STATE[i]}" == done ]]; then
            st="done${LEDGER_DONE[i]:+ ${LEDGER_DONE[i]}}"
        else
            LEDGER_NOW="$NOW" care_ledger_trigger_kind "${LEDGER_TRIGGER[i]}"
            st="open $LT_KIND"
        fi
        echo "${LEDGER_ID[i]} $st · trigger: ${LEDGER_TRIGGER[i]} · action: ${LEDGER_ACTION[i]}"
    done
}

main() {
    local sub="${1-}"
    shift || true
    case "$sub" in
        add)  (( $# == 3 )) && [[ -n "$1" && -n "$2" && -n "$3" ]] || usage ;;
        done) (( $# >= 1 && $# <= 2 )) && [[ "$1" =~ ^L-[0-9]+$ ]] || usage ;;
        list) (( $# == 0 )) || usage ;;
        *)    usage ;;
    esac
    load_libs
    the_file
    the_clock
    "cmd_$sub" "$@"
}

main "$@"
exit 0
