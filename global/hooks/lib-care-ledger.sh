#!/usr/bin/env bash
# lib-care-ledger.sh — the caretaker's ledger of conditional orders (CFG-1467).
#
# The owner 2026-12-12: "keep a caretaking ledger that tracks caretaking jobs, like a scratchpad that you check with a
# timer to make sure you can follow caretaking long term, since it usually spans multiple sessions … that can be
# combined with timers that check on other sessions and token limits like the 5h limit". Conditional orders
# ("start the alpha session once back on the main account", "pause at 97 %") held only in the caretaker's context were applied late or
# wrong. The ledger is the `## Ledger` section of the care pending file (session-care.md §Prepare 4): readable
# markdown, one item per line —
#   - L-<n> · trigger: <trigger> · action: <action> · order: <the owner's words>
#   - ~~L-<n>~~ done HH:MM[ (note)] · trigger: … · action: … · order: …          a struck id = done
# (the hand-kept form `- ~~L-<n> · trigger: …~~ done HH:MM (…) · action: …` reads as done too).
# Machine-checkable triggers, any case, spaces free — everything else is free text: listed, never fired:
#   at HH:MM [YYYY-MM-DD]     the clock; undated = the clock's day (care-ledger.sh dates it when adding)
#   [<account>] 7d >= N %     that account's 7-day usage (status.json alias or number); none = the watched account
#   [<account>] 5h >= N %     its 5-hour usage (cswap writes one for the active account only)
#   job <name> done           the tmux-launch job's record ($CARE_JOBS_DIR/<name>.log-path, CFG-1437): <log>.exit
#                             exists, or the log has its own `^EXIT_CODE:` line (text inside a line is not it)
#   5h reset                  the poll CARE_5H_RESET fires;  7d reset [<account>]  the poll CARE_7D_RESET fires (for it)
# Sourced by setup/scripts/care-watch.sh (beside lib-care.sh, CARE_LEDGER_DUE / CARE_LEDGER_OPEN),
# setup/scripts/care-ledger.sh (`afx care ledger add|done|list`) and checks/06e-care-ledger.sh (the startup line).
# The care file's header carries `<!-- Machine: <hostname> -->` (CFG-1742): care_ledger_file prefers the
# newest file tagged for this machine, falls back to untagged with a stderr note.
# Pure bash, plus `date -d` for `at` and awk to rewrite the file. Knobs: CARE_LEDGER_FILE (the file outright),
# CARE_LEDGER_DIR (the caretaker project's dir). care_ledger_due reads the globals its caller sets: LEDGER_NOW
# (epoch), LEDGER_ACCT_DEFAULT (the watched account), LEDGER_ACCTS ("<account> <7d pct> <5h pct|->" per line),
# LEDGER_5H_FIRED (non-empty on the poll CARE_5H_RESET fires), LEDGER_7D_FIRED (the accounts CARE_7D_RESET names
# this poll), LEDGER_JOBS_DIR. Tests: setup/tests/test-care-ledger.sh (with care-watch's and the check's suites).

_LT_RE_ITEM='^- (~~)?L-([0-9]+)'
_LT_RE_DONE='~~ done ([0-9]{1,2}:[0-9x]{2})'
_LT_RE_AT='^at ([0-9]{1,2}:[0-9]{2})( ([0-9]{4}-[0-9]{2}-[0-9]{2}))?$'
_LT_RE_PCT='^(([a-z0-9_-]+) )?(7d|5h) ?>= ?([0-9]{1,3}) ?%?$'
_LT_RE_JOB='^job ([^ ]+) done$'
_LT_RE_7DRESET='^7d reset( ([a-z0-9_-]+))?$'
_LT_RE_DATE='[0-9]{4}-[0-9]{2}-[0-9]{2}'
_LT_RE_PRESENT='^[[:space:]]*(<!--[[:space:]]*)?Action:[[:space:]]*present'
_LT_RE_MACHINE='^<!--[[:space:]]*Machine:[[:space:]]*([^[:space:]-][^>]*[^[:space:]])[[:space:]]*-->'

# care_ledger_dir — CARE_LEDGER_DIR; else the registry row of the caretaker project (CARE_PROJECT, read from the
# care state when lib-care.sh is loaded). 1 when neither names an existing directory: with care off, or a
# project the registry does not know, there is no caretaker's ledger — never the working directory, which for
# the watch or a test is whatever repo it happens to run in (care-ledger.sh adds its own working-repo fallback).
care_ledger_dir() {
    local d=""
    if [[ -n "${CARE_LEDGER_DIR:-}" ]]; then echo "$CARE_LEDGER_DIR"; return 0; fi
    if [[ -z "${CARE_PROJECT:-}" ]] && declare -F care_read >/dev/null; then care_paths; care_read || true; fi
    if [[ -n "${CARE_PROJECT:-}" ]] && declare -F care_registry_rows >/dev/null; then
        d=$(care_registry_rows | awk -F'|' -v w="${CARE_PROJECT,,}" 'tolower($1) == w { print $2; exit }')
        [[ -n "$d" && -d "$d" ]] && { echo "$d"; return 0; }
    fi
    return 1
}

# _care_ledger_present <file> — its header (first 5 lines) says Action: present
_care_ledger_present() {
    local l n=0
    while IFS= read -r l || [[ -n "$l" ]]; do
        (( n++ < 5 )) || break
        [[ "$l" =~ $_LT_RE_PRESENT ]] && return 0
    done < "$1"
    return 1
}

# _care_ledger_machine_tag <file> — prints the Machine tag from the header (first 5 lines), empty if none
_care_ledger_machine_tag() {
    local l n=0
    while IFS= read -r l || [[ -n "$l" ]]; do
        (( n++ < 5 )) || break
        [[ "$l" =~ $_LT_RE_MACHINE ]] && { echo "${BASH_REMATCH[1]}"; return 0; }
    done < "$1"
    echo ""
}

# _care_ledger_state_dir — the care state dir (same default as care_paths in lib-care.sh)
_care_ledger_state_dir() { echo "${CARE_STATE_DIR:-$HOME/.afd-care.d}"; }

# _care_ledger_record [path] — read or write the recorded ledger file path in CARE_STATE_DIR/ledger-file.
# No arg: prints the recorded path (empty + rc 1 when none). One arg: writes it.
_care_ledger_record() {
    local sd; sd=$(_care_ledger_state_dir)
    if (( $# )); then
        [[ -d "$sd" ]] && printf '%s\n' "$1" > "$sd/ledger-file" 2>/dev/null
        return 0
    fi
    local p=""
    [[ -f "$sd/ledger-file" ]] && { read -r p < "$sd/ledger-file"; } 2>/dev/null
    [[ -n "$p" ]] && { echo "$p"; return 0; }
    return 1
}

# care_ledger_file [dir] — CARE_LEDGER_FILE when set (1 when it does not exist); else a recorded path
# from CARE_STATE_DIR/ledger-file when the file still has Action: present (CFG-1742); else the newest by
# name (C collation) docs/pending-care-*.md of <dir> (default care_ledger_dir) whose header says Action:
# present — a demoted file is a finished shift. When files carry a Machine tag, the newest tagged for this
# hostname wins; an untagged file is a fallback only when no tagged file exists, with a note on stderr.
# A fresh pick is recorded so every later call in the shift returns the same file. 1 when there is none.
care_ledger_file() {
    local LC_ALL=C d f tag best_own="" best_untagged="" this_host rec=""
    this_host=$(hostname)
    if [[ -n "${CARE_LEDGER_FILE:-}" ]]; then
        [[ -f "$CARE_LEDGER_FILE" ]] || return 1
        echo "$CARE_LEDGER_FILE"; return 0
    fi
    # check the recorded path from a previous pick in this shift
    rec=$(_care_ledger_record) && [[ -f "$rec" ]] && _care_ledger_present "$rec" && {
        echo "$rec"; return 0
    }
    d="${1:-}"
    [[ -n "$d" ]] || d=$(care_ledger_dir) || return 1
    for f in "$d"/docs/pending-care-*.md; do
        [[ -f "$f" ]] && _care_ledger_present "$f" || continue
        tag=$(_care_ledger_machine_tag "$f")
        if [[ "$tag" == "$this_host" ]]; then
            best_own="$f"
        elif [[ -z "$tag" ]]; then
            best_untagged="$f"
        fi
    done
    if [[ -n "$best_own" ]]; then
        _care_ledger_record "$best_own"
        echo "$best_own"; return 0
    fi
    if [[ -n "$best_untagged" ]]; then
        echo "care-ledger: using untagged file $best_untagged (no file tagged for $this_host)" >&2
        _care_ledger_record "$best_untagged"
        echo "$best_untagged"; return 0
    fi
    return 1
}

# _care_ledger_field <line> <name> — the text after "<name>:" up to the next " · ", a struck tail cut, trimmed
_care_ledger_field() {
    local t="$1"
    [[ "$t" == *"$2:"* ]] || { echo ""; return 0; }
    t="${t#*"$2:"}"; t="${t%% · *}"; t="${t%%~~*}"
    t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
    echo "$t"
}

# care_ledger_scan <file> — LEDGER_N items: LEDGER_ID[i] LEDGER_STATE[i] (open|done) LEDGER_DONE[i] (HH:MM, or "")
# LEDGER_TRIGGER[i] LEDGER_ACTION[i] LEDGER_LINE[i]; LEDGER_HEADING (the `## Ledger` line, 0 = none), LEDGER_LAST
# (the section's last non-blank line), LEDGER_FIRST_H2 (the file's first `## ` line, 0 = none), LEDGER_MAX (the
# highest n, struck items included). 1 when the file cannot be read.
care_ledger_scan() {
    local line ln=0 n=0 in=0 num struck
    LEDGER_N=0 LEDGER_ID=() LEDGER_STATE=() LEDGER_DONE=() LEDGER_TRIGGER=() LEDGER_ACTION=() LEDGER_LINE=()
    LEDGER_HEADING=0 LEDGER_LAST=0 LEDGER_FIRST_H2=0 LEDGER_MAX=0
    [[ -f "$1" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        ln=$(( ln + 1 ))
        if [[ "$line" == "## "* ]]; then
            (( LEDGER_FIRST_H2 )) || LEDGER_FIRST_H2=$ln
            if [[ "$line" == "## Ledger"* ]]; then in=1 LEDGER_HEADING=$ln LEDGER_LAST=$ln; else in=0; fi
            continue
        fi
        (( in )) || continue
        [[ -n "${line//[[:space:]]/}" ]] && LEDGER_LAST=$ln
        [[ "$line" =~ $_LT_RE_ITEM ]] || continue
        struck="${BASH_REMATCH[1]}"; num=$(( 10#${BASH_REMATCH[2]} ))
        LEDGER_ID[n]="L-$num" LEDGER_LINE[n]=$ln LEDGER_DONE[n]="" LEDGER_STATE[n]=open
        (( num > LEDGER_MAX )) && LEDGER_MAX=$num
        if [[ -n "$struck" ]]; then
            LEDGER_STATE[n]=done
            [[ "$line" =~ $_LT_RE_DONE ]] && LEDGER_DONE[n]="${BASH_REMATCH[1]}"
        fi
        LEDGER_TRIGGER[n]=$(_care_ledger_field "$line" trigger)
        LEDGER_ACTION[n]=$(_care_ledger_field "$line" action)
        n=$(( n + 1 ))
    done < "$1"
    LEDGER_N=$n
    return 0
}

# care_ledger_open_ids <file> — the open ids in file order, "L-4 L-5"
care_ledger_open_ids() {
    local i out=""
    care_ledger_scan "$1" || return 1
    for (( i = 0; i < LEDGER_N; i++ )); do
        [[ "${LEDGER_STATE[i]}" == open ]] && out="${out:+$out }${LEDGER_ID[i]}"
    done
    echo "$out"
}

# care_ledger_add <file> <trigger> <action> <words> — appends the item after the section's last line (the section
# is created before the file's first `## ` heading, else at its end) and prints the new id; 1 when unwritable
care_ledger_add() {
    local item id tmp="$1.tmp.$$"
    care_ledger_scan "$1" || return 1
    id="L-$(( LEDGER_MAX + 1 ))"
    item="- $id · trigger: ${2//$'\n'/ } · action: ${3//$'\n'/ } · order: ${4//$'\n'/ }"
    if (( LEDGER_HEADING )); then
        LEDGER_ITEM="$item" awk -v at="$LEDGER_LAST" '{ print } NR == at { print ENVIRON["LEDGER_ITEM"] }' "$1" > "$tmp"
    else
        LEDGER_ITEM="$item" awk -v at="$LEDGER_FIRST_H2" '
            at && NR == at { print "## Ledger — conditional orders"; print ENVIRON["LEDGER_ITEM"]; print "" }
            { print }
            END { if (!at) { print ""; print "## Ledger — conditional orders"; print ENVIRON["LEDGER_ITEM"] } }' "$1" > "$tmp"
    fi || { rm -f "$tmp" 2>/dev/null; return 1; }
    mv -f "$tmp" "$1" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
    echo "$id"
}

# care_ledger_done <file> <id> [note] [epoch] — strikes the open item as `~~L-<n>~~ done HH:MM[ (note)]`, the
# rest of its line kept; 3 when <id> is not an open item, 1 when unwritable
care_ledger_done() {
    local i at="" hhmm now="${4:-}" tmp="$1.tmp.$$"
    care_ledger_scan "$1" || return 1
    for (( i = 0; i < LEDGER_N; i++ )); do
        [[ "${LEDGER_ID[i]}" == "$2" && "${LEDGER_STATE[i]}" == open ]] && { at=${LEDGER_LINE[i]}; break; }
    done
    [[ -n "$at" ]] || return 3
    [[ "$now" =~ ^[0-9]+$ ]] || printf -v now '%(%s)T' -1
    printf -v hhmm '%(%H:%M)T' "$now"
    LEDGER_HEAD="- ~~$2~~ done $hhmm${3:+ (${3//$'\n'/ })}" LEDGER_CUT=$(( ${#2} + 2 )) \
        awk -v at="$at" 'NR == at { $0 = ENVIRON["LEDGER_HEAD"] substr($0, ENVIRON["LEDGER_CUT"] + 1) } { print }' "$1" > "$tmp" \
        && mv -f "$tmp" "$1" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

# care_ledger_trigger_kind <trigger> — LT_KIND = at | 7d | 5h | job | 5h-reset | 7d-reset | text, with LT_TIME
# LT_DATE LT_EPOCH (at: the date defaults to LEDGER_NOW's day; LT_EPOCH "" when date cannot read it), LT_ACCT
# LT_PCT (7d / 5h / 7d-reset) and LT_NAME (job)
care_ledger_trigger_kind() {
    local t="${1-}" now
    LT_KIND=text LT_ACCT="" LT_PCT="" LT_NAME="" LT_TIME="" LT_DATE="" LT_EPOCH=""
    t="${t,,}"; t="${t//≥/>=}"; t="${t//[[:space:]]/ }"
    while [[ "$t" == *"  "* ]]; do t="${t//  / }"; done
    t="${t# }"; t="${t% }"
    if [[ "$t" =~ $_LT_RE_AT ]]; then
        LT_KIND=at LT_TIME="${BASH_REMATCH[1]}" LT_DATE="${BASH_REMATCH[3]}"
        if [[ -z "$LT_DATE" ]]; then
            now="${LEDGER_NOW:-}"; [[ "$now" =~ ^[0-9]+$ ]] || printf -v now '%(%s)T' -1
            LT_DATE=$(date -d "@$now" +%F 2>/dev/null)
        fi
        LT_EPOCH=$(date -d "$LT_DATE $LT_TIME" +%s 2>/dev/null) || LT_EPOCH=""
    elif [[ "$t" =~ $_LT_RE_PCT ]]; then
        LT_KIND="${BASH_REMATCH[3]}" LT_ACCT="${BASH_REMATCH[2]}" LT_PCT="${BASH_REMATCH[4]}"
    elif [[ "$t" =~ $_LT_RE_JOB ]]; then
        LT_KIND=job LT_NAME="${BASH_REMATCH[1]}"
    elif [[ "$t" == "5h reset" ]]; then
        LT_KIND=5h-reset
    elif [[ "$t" =~ $_LT_RE_7DRESET ]]; then
        LT_KIND=7d-reset LT_ACCT="${BASH_REMATCH[2]}"
    fi
    return 0
}

# care_ledger_normalise <trigger> [epoch] — an undated `at HH:MM` gets the clock's date while the time is still
# ahead that day, else the next day's; anything else comes back as given
care_ledger_normalise() {
    local now="${2:-}" today e
    [[ "$now" =~ ^[0-9]+$ ]] || printf -v now '%(%s)T' -1
    LEDGER_NOW="$now" care_ledger_trigger_kind "$1"
    if [[ "$LT_KIND" == at && -n "$LT_TIME" ]] && ! [[ "$1" =~ $_LT_RE_DATE ]]; then
        today=$(date -d "@$now" +%F 2>/dev/null) || { echo "$1"; return 0; }
        e=$(date -d "$today $LT_TIME" +%s 2>/dev/null) || { echo "$1"; return 0; }
        (( e > now )) || today=$(date -d "$today +1 day" +%F 2>/dev/null) || { echo "$1"; return 0; }
        echo "at $LT_TIME $today"; return 0
    fi
    echo "$1"
}

# care_ledger_due <trigger> — 0 when the trigger holds now, by the LEDGER_* globals (header); free text never does
care_ledger_due() {
    local who a p7 p5 rec log=""
    care_ledger_trigger_kind "$1"
    case "$LT_KIND" in
        at) [[ "$LT_EPOCH" =~ ^[0-9]+$ && "${LEDGER_NOW:-}" =~ ^[0-9]+$ ]] && (( LEDGER_NOW >= LT_EPOCH )) ;;
        7d|5h)
            who="${LT_ACCT:-${LEDGER_ACCT_DEFAULT:-}}"; who="${who,,}"
            [[ -n "$who" ]] || return 1
            while read -r a p7 p5 _; do
                [[ "${a,,}" == "$who" ]] || continue
                [[ "$LT_KIND" == 7d ]] && p5="$p7"
                p5="${p5%%.*}"
                [[ "$p5" =~ ^[0-9]+$ ]] && (( p5 >= LT_PCT )) && return 0
            done <<< "${LEDGER_ACCTS:-}"
            return 1 ;;
        job)
            rec="${LEDGER_JOBS_DIR:-}/$LT_NAME.log-path"
            { read -r log < "$rec"; } 2>/dev/null && [[ -n "$log" ]] || return 1
            [[ -f "$log.exit" ]] && return 0
            grep -q '^EXIT_CODE:' "$log" 2>/dev/null ;;
        5h-reset) [[ -n "${LEDGER_5H_FIRED:-}" ]] ;;
        7d-reset) [[ -n "${LEDGER_7D_FIRED:-}" ]] && { [[ -z "$LT_ACCT" || " ${LEDGER_7D_FIRED,,} " == *" $LT_ACCT "* ]]; } ;;
        *) return 1 ;;
    esac
}
