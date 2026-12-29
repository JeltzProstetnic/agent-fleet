#!/usr/bin/env bash
# lib-care-usage.sh — the care watch's account events (CFG-1021 / CFG-1335 / CFG-1376 / CFG-1467), moved out of
# setup/scripts/care-watch.sh unchanged at its 600-line split (CFG-171, 2026-12-28): account (the status line), seven_day_lines,
# seven_day and five_hour (CARE_7D_RESET / CARE_5H_RESET), ledger_events (CARE_LEDGER_DUE / CARE_LEDGER_OPEN). Sourced by
# care-watch.sh after its other libs; the functions read the watch's globals (STATUS, CARE_D, ACCT_PCT, LEDGER_REMIND, the
# H5_FIRED / D7_FIRED marks) and emit's S at call time, exactly as before. Tests: setup/tests/test-care-watch.sh.

# account — "OK <who> <pct> <reset> <5h pct|-> <5h reset epoch|->" | UNREADABLE | nothing (no account
# state dir: not watched). The 5-hour reset is rounded to the minute: cswap's resetsAt jitters around it.
account() {
    [[ -d "$(dirname "$STATUS")" ]] || return 0
    python3 -I - "$STATUS" "${CARE_ACCOUNT:-}" << 'PY' 2>/dev/null || echo UNREADABLE
import json, sys
from datetime import datetime
d = json.load(open(sys.argv[1]))
want, accts = sys.argv[2], d.get("accounts") or []
if want:
    a = [x for x in accts if x.get("alias") == want or str(x.get("number")) == want]
else:
    a = [x for x in accts if x.get("active")] or [x for x in accts if x.get("number") == d.get("activeAccountNumber")]
s, p5, r5 = a[0]["usage"]["sevenDay"], "-", "-"
try:
    f = a[0]["usage"].get("fiveHour") or {}
    p5 = int(float(f["pct"]))
    r5 = round(datetime.fromisoformat(f["resetsAt"].replace("Z", "+00:00")).timestamp() / 60) * 60
except Exception:
    pass
print("OK", a[0].get("alias") or a[0].get("number"), int(float(s["pct"])), s.get("resetsAt") or "-", p5, r5)
PY
}

# seven_day_lines — "7D <alias> <1: active or CARE_ACCOUNT's, else 0> <pct> <reset epoch, rounded to the minute,
# or - without a resetsAt> <5-hour pct, or ->" per account with a sevenDay pct; nothing without the state dir or
# for an unreadable file (marks still fire). seven_day times only the lines with an epoch; the ledger reads every
# account's figures from them (CFG-1467).
seven_day_lines() {
    [[ -d "$(dirname "$STATUS")" ]] || return 0
    python3 -I - "$STATUS" "${CARE_ACCOUNT:-}" << 'PY' 2>/dev/null || true
import json, sys
from datetime import datetime
d = json.load(open(sys.argv[1]))
want = sys.argv[2]
for a in d.get("accounts") or []:
    u = a.get("usage") or {}
    s = u.get("sevenDay") or {}
    try:
        p7 = int(float(s["pct"]))
    except Exception:
        continue
    try:
        e = round(datetime.fromisoformat(s["resetsAt"].replace("Z", "+00:00")).timestamp() / 60) * 60
    except Exception:
        e = "-"
    try:
        p5 = int(float((u.get("fiveHour") or {})["pct"]))
    except Exception:
        p5 = "-"
    mine = bool(a.get("active")) or (want != "" and (a.get("alias") == want or str(a.get("number")) == want))
    print("7D", a.get("alias") or a.get("number"), int(mine), p7, e, p5)
PY
}

# seven_day <7D lines> — (S is emit's) remember the 7-day window of every account that is active (or
# CARE_ACCOUNT's) or at CARE_7D_PCT; at the first poll CARE_7D_GRACE s past its reset print
# CARE_7D_RESET <account> once, by the clock alone (a stale or already-refreshed file fires too) — CFG-1376.
seven_day() {
    local now l who mine pct e k kind fire=()
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    while read -r l who mine pct e _; do
        [[ "$l" == 7D && "$pct" =~ ^[0-9]+$ && "$e" =~ ^[0-9]+$ ]] || continue
        if (( (pct >= D7_PCT || mine == 1) && now < e + D7_KEEP )) && [[ -z "${S["7d done $who $e"]+x}" ]]; then
            S["7d full $who $e"]=1
        fi
    done <<< "$1"
    for k in "${!S[@]}"; do
        [[ "$k" == "7d "* ]] || continue
        read -r _ kind who e <<< "$k"
        if [[ ! "$e" =~ ^[0-9]+$ ]]; then unset 'S[$k]'
        elif [[ "$kind" == full ]] && (( now >= e + D7_GRACE )); then
            unset 'S[$k]'; S["7d done $who $e"]=1; fire+=("$who")
        elif [[ "$kind" == done ]] && (( now >= e + D7_KEEP )); then unset 'S[$k]'
        fi
    done
    (( ${#fire[@]} )) || return 0
    D7_FIRED="${fire[*]}"
    printf '%s\n' "${fire[@]}" | sort -u | sed 's/^/CARE_7D_RESET /'; return 0
}

# five_hour <account line> — (S is emit's) remember a full 5-hour window; at the first poll CARE_5H_GRACE s
# past its reset print CARE_5H_RESET once, by the clock alone (a stale or already-refreshed file fires too).
five_hour() {
    local now who p5="" r5="" k kind e fire=""
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    [[ "$1" == OK\ * ]] && read -r _ who _ _ p5 r5 _ <<< "$1"
    if [[ "$p5" =~ ^[0-9]+$ && "$r5" =~ ^[0-9]+$ ]] && (( p5 >= H5_PCT && now < r5 + H5_KEEP )) \
            && [[ -z "${S["5h done $who $r5"]+x}" ]]; then
        S["5h full $who $r5"]=1
    fi
    for k in "${!S[@]}"; do
        [[ "$k" == "5h "* ]] || continue
        read -r _ kind who e <<< "$k"
        if [[ ! "$e" =~ ^[0-9]+$ ]]; then unset 'S[$k]'
        elif [[ "$kind" == full ]] && (( now >= e + H5_GRACE )); then
            unset 'S[$k]'; S["5h done $who $e"]=1; fire=1
        elif [[ "$kind" == done ]] && (( now >= e + H5_KEEP )); then unset 'S[$k]'
        fi
    done
    [[ -n "$fire" ]] || return 0
    H5_FIRED=1
    k=$(limit_stopped)
    echo "CARE_5H_RESET${k:+ $k}"
}

# ledger_events <account line> <7D lines> — (S is emit's; CFG-1467) the ledger of the care pending file:
# CARE_LEDGER_DUE <id> <trigger> once per open item whose trigger holds (care_ledger_due, after five_hour and
# seven_day so their resets count this poll); CARE_LEDGER_OPEN <n> <ids> at the first poll with an open item and
# every LEDGER_REMIND s after; the marks of items no longer open are pruned.
ledger_events() {
    local f now i id l who p7 p5 k last="" open=" " ids="" n=0
    f=$(care_ledger_file) && care_ledger_scan "$f" || LEDGER_N=0
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    LEDGER_NOW=$now LEDGER_ACCT_DEFAULT="" LEDGER_ACCTS="" LEDGER_5H_FIRED="$H5_FIRED" LEDGER_7D_FIRED="$D7_FIRED"
    [[ "$1" == OK\ * ]] && { read -r _ who _ <<< "$1"; LEDGER_ACCT_DEFAULT="$who"; }
    while read -r l who _ p7 _ p5 _; do [[ "$l" == 7D ]] && LEDGER_ACCTS="$LEDGER_ACCTS$who $p7 ${p5:--}"$'\n'; done <<< "${2:-}"
    for (( i = 0; i < LEDGER_N; i++ )); do
        [[ "${LEDGER_STATE[i]}" == open ]] || continue
        id="${LEDGER_ID[i]}"; open="$open$id "; ids="${ids:+$ids }$id"; n=$(( n + 1 ))
        [[ -z "${S["ledger due $id"]+x}" ]] && care_ledger_due "${LEDGER_TRIGGER[i]}" \
            && { echo "CARE_LEDGER_DUE $id ${LEDGER_TRIGGER[i]}"; S["ledger due $id"]=1; }
    done
    for k in "${!S[@]}"; do
        case "$k" in
            "ledger due "*)  [[ "$open" == *" ${k#ledger due } "* ]] || unset 'S[$k]' ;;
            "ledger open "*) last="${k#ledger open }"; (( n )) || unset 'S[$k]' ;;
        esac
    done
    (( n )) || return 0
    if ! [[ "$last" =~ ^[0-9]+$ ]] || (( now - last >= LEDGER_REMIND )); then
        [[ -n "$last" ]] && unset "S[ledger open $last]"
        echo "CARE_LEDGER_OPEN $n $ids"
        S["ledger open $now"]=1
    fi
    return 0
}
