#!/usr/bin/env bash
# loop-check.sh — the EVIDENCE for the is-this-stuck judgement before a looping session's next restart (CFG-1257).
#
# The owner: "every turn should get a short is this stuck analysis before being allowed the next loop by the caretaker
# session or by itself if looping without caretaker" and "no stupid automatism there … this needs intelligence".
# So this script only GATHERS and prints evidence; it prints NO verdict and ends nothing. The model — the
# caretaker during an active care shift, else the looping session itself — reasons over it and records its
# judgement with `loop.sh verdict continue|end "<reasoning>"` and in the handover.
#
#   loop-check.sh                    the loop of the session running it (the nearest claude ancestor)
#   loop-check.sh --pid <claude pid> another session's loop (the caretaker, before a cls-restart)
#   loop-check.sh --cwd <dir>        where the project lives, when the state's cwd is not reachable here
# Evidence printed: the loop (round, restarts, limits, items, last verdict); this round (age, commits since its
# start, uncommitted and unpushed changes); backlog status changes since the round's start; the handover's next
# task now against the previous rounds'; tool errors in the transcript since the round's start; rounds in a row
# without a new commit; and the one pattern the owner named — two restarts in a row with no new commit and the same
# next task — stated as evidence, never as a verdict.
# Exit: 0 printed; 1 no active loop for that pid; 4 lib-loop.sh missing or bash < 4.2.
# Env: LOOP_LIB (default the DEPLOYED ~/.claude/hooks/lib-loop.sh), lib-loop.sh's / lib-care.sh's knobs.
# Tests: setup/tests/test-loop-check.sh

set -u
PID="" CWD_ARG=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --pid) PID="${2:-}"; shift ;;
        --cwd) CWD_ARG="${2:-}"; shift ;;
        -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
        *) echo "loop-check: unknown argument '$1'" >&2; exit 2 ;;
    esac
    shift
done

LOOP_LIB="${LOOP_LIB:-$HOME/.claude/hooks/lib-loop.sh}"
if ! (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) || ! source "$LOOP_LIB" 2>/dev/null; then
    echo "LOOP_CHECK_BROKEN: lib-loop.sh not loaded from $LOOP_LIB (missing, or bash ${BASH_VERSION} is older than 4.2)." >&2
    exit 4
fi
loop_paths
if [[ -z "$PID" ]]; then care_my_pid; PID="$CARE_MY_PID"; fi
[[ "$PID" =~ ^[0-9]+$ ]] || { echo "loop-check: no Claude Code process among the callers and no --pid; nothing to check." >&2; exit 1; }
loop_read "$PID" && [[ "$LOOP_STATE" == active ]] || { echo "LOOP_CHECK: no active loop for pid $PID (${LOOP_STATE:-no state})."; exit 1; }
CWD="${CWD_ARG:-$LOOP_CWD}"
printf -v NOW '%(%s)T' -1
ROUNDS="$LOOP_D/$PID.rounds"

ago() { local s=$(( NOW - $1 )); (( s < 0 )) && s=0; printf '%dh %02dm' $(( s / 3600 )) $(( s % 3600 / 60 )); }
git_ok() { git -C "$CWD" rev-parse --git-dir >/dev/null 2>&1; }

# ── the loop ────────────────────────────────────────────────────────────────────
LOOP_BACKLOG="$CWD/backlog.md"; loop_items_state "$LOOP_ITEMS"
echo "LOOP_CHECK (evidence only — you judge; the owner: no automatism, this needs intelligence): $LOOP_PROJECT, pid $PID"
echo "  loop: round $LOOP_ROUND, restarts $LOOP_RESTARTS of ${LOOP_MAX/-/unlimited}, since $(_loop_hhmm "$LOOP_ARMED") ($(ago "$LOOP_ARMED") ago), until ${LOOP_UNTIL/-/-}${LOOP_UNTIL:+ }$([[ "$LOOP_UNTIL" != - ]] && _loop_hhmm "$LOOP_UNTIL"), items: ${LOOP_ITEMS_TEXT:-none}, work: $LOOP_WORK, threshold $LOOP_THRESHOLD %, last verdict: ${LOOP_VERDICT:--}"

# ── this round ─────────────────────────────────────────────────────────────────
echo "  this round ($LOOP_ROUND) started $(_loop_hhmm "$LOOP_ROUND_START") ($(ago "$LOOP_ROUND_START") ago):"
if git_ok; then
    HEAD_NOW=$(git -C "$CWD" rev-parse HEAD 2>/dev/null || echo -)
    if [[ "$LOOP_ROUND_HEAD" != - && "$HEAD_NOW" != - ]]; then
        COMMITS=$(git -C "$CWD" log --oneline "$LOOP_ROUND_HEAD..HEAD" 2>/dev/null)
        N_COMMITS=$(grep -c . <<< "${COMMITS:-}")
        echo "    commits since the round started: $N_COMMITS"
        [[ -z "$COMMITS" ]] || sed -n '1,6p' <<< "$COMMITS" | sed 's/^/      /'
    else
        N_COMMITS=0; echo "    commits since the round started: unknown (no commit at the round's start, or none now)"
    fi
    N_DIRTY=$(git -C "$CWD" status --porcelain 2>/dev/null | grep -c .)
    echo "    uncommitted changes: $N_DIRTY path(s)"
    if git -C "$CWD" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1; then
        echo "    unpushed commits: $(git -C "$CWD" log --oneline '@{u}..HEAD' 2>/dev/null | grep -c .)"
    else echo "    unpushed commits: no upstream configured"; fi
    # backlog status changes since the round's start (committed and uncommitted alike, against that commit)
    BL=""; [[ "$LOOP_ROUND_HEAD" != - && -f "$CWD/backlog.md" ]] && BL=$(git -C "$CWD" diff "$LOOP_ROUND_HEAD" -- backlog.md 2>/dev/null | grep -E '^[+-][[:space:]]*- \[' | cut -c1-140)
    if [[ -n "$BL" ]]; then echo "    backlog lines changed this round ($(grep -c . <<< "$BL")):"; sed -n '1,8p' <<< "$BL" | sed 's/^/      /'
    else echo "    backlog lines changed this round: none"; fi
else
    N_COMMITS=0; echo "    $CWD is no git repository: no commit evidence"
fi

# ── the handover's next task, now and in the previous rounds ───────────────────
NEXT_NOW=$(_loop_next_task "$CWD")
LIVE=$(sed -n '/^## Next Session Task/,/^## /p' "$CWD/session-context.md" 2>/dev/null | sed -n 's/^[-* ]*description:[[:space:]]*//p' | head -1)
echo "  handover next task now: ${NEXT_NOW} (next-session-task.md)${LIVE:+; session-context.md says: $LIVE}"
SAME=0 PREV=""
if [[ -f "$ROUNDS" ]]; then
    echo "  previous rounds (round, started, next task at its start):"
    while IFS=$'\t' read -r r sid start head next; do
        [[ "$sid" == verdict ]] && { echo "    round $r verdict: $start — $head"; continue; }
        [[ "$r" =~ ^[0-9]+$ ]] || continue
        echo "    round $r: $(_loop_hhmm "$start"), next task: ${next:--}"
        PREV="$next"
    done < "$ROUNDS"
    # how many of the latest rounds (newest first) opened with the same next task as the current one
    while IFS=$'\t' read -r r sid start head next; do
        [[ "$r" =~ ^[0-9]+$ ]] || continue
        [[ "$next" == "$NEXT_NOW" && "$NEXT_NOW" != - ]] && SAME=$(( SAME + 1 )) || break
    done < <(grep -vP '\tverdict\t' "$ROUNDS" 2>/dev/null | tac)
fi
echo "  rounds that opened with the same next task as now (newest first, in a row): $SAME"

# ── errors in the transcript since the round's start ───────────────────────────
if [[ -n "$LOOP_TRANSCRIPT" && "$LOOP_TRANSCRIPT" != - && -f "$LOOP_TRANSCRIPT" ]]; then
    OFF="${LOOP_ROUND_OFFSET:-0}"; [[ "$OFF" =~ ^[0-9]+$ ]] || OFF=0
    N_ERR=$(tail -c +"$(( OFF + 1 ))" "$LOOP_TRANSCRIPT" 2>/dev/null | grep -c '"is_error":[[:space:]]*true')
    N_BLOCK=$(tail -c +"$(( OFF + 1 ))" "$LOOP_TRANSCRIPT" 2>/dev/null | grep -cE 'BLOCKED:|RISK_GATE|Permission denied|FAILED')
    echo "  tool errors in the transcript this round: $N_ERR (is_error); blocked/failed mentions: $N_BLOCK"
else
    echo "  tool errors this round: unknown (no transcript recorded)"
fi

# ── rounds in a row without a new commit (the current one included) ────────────
NOCOMMIT=0
if git_ok && [[ -f "$ROUNDS" ]]; then
    LAST_HEAD="${HEAD_NOW:--}"
    while IFS=$'\t' read -r r sid start head next; do
        [[ "$r" =~ ^[0-9]+$ ]] || continue
        [[ "$head" == "$LAST_HEAD" && "$head" != - ]] && NOCOMMIT=$(( NOCOMMIT + 1 )) || break
        LAST_HEAD="$head"
    done < <(grep -vP '\tverdict\t' "$ROUNDS" 2>/dev/null | tac)
fi
echo "  rounds in a row with no new commit (this one included): $NOCOMMIT"
PATTERN=no; (( NOCOMMIT >= 2 && SAME >= 2 )) && PATTERN=yes
echo "  pattern 'two restarts in a row, no new commit, same next task': $PATTERN — evidence for your judgement, not a verdict (the owner, Q-LOOP-STALL2); a research or reading round legitimately commits nothing."
echo "  JUDGE now — continue / change approach / end — and record it: loop.sh verdict continue|end \"<your reasoning>\" (the reasoning goes into the handover and, under care, to the caretaker)."
exit 0
