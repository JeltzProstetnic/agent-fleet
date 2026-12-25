#!/usr/bin/env bash
# Tests for global/hooks/lib-care-idle.sh (Q-CFG-IDLE, 2026-12-25): the care watch's idle events and the jobs idle sessions
# wait for, called as the watch calls them — care_idle_events then care_job_events over the LIVE lines ("pid sid label
# idle-since-ms pct status turn") with emit's S marks — in a temp HOME with fixture records only. The watch-level cases are in
# test-care-watch.sh; these pin the lib's own rules: the half-hour count in the mark, an old three-field mark read as told
# once, a zero or garbage knob, the .meta reader, and the end-at-or-after-idle rule.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-care-idle.sh"
suite_header "lib-care-idle.sh (Q-CFG-IDLE)"

TI=1797000000
# run_lib <now> <live line>… — both event functions over those LIVE lines with the marks of $SEEN (one per line, as the
# watch's seen file); OUT = the events, SEEN rewritten with the marks after; CARE_JOBS_DIR and CARE_IDLE_MIN pass through
run_lib() {
    local now="$1"; shift
    SEEN="$TEST_TMPDIR/seen"; [[ -f "$SEEN" ]] || : > "$SEEN"
    export CARE_MODE_FILE="${CARE_MODE_FILE:-$TEST_TMPDIR/care.mode}"   # CFG-1761: the idle lines carry the work mode; a fixture file, never ~/.afd-care.mode
    OUT=$(LIVE_LINES="$(printf '%s\n' "$@")" CARE_NOW="$now" bash -c '
        source "$1/global/hooks/lib-care.sh" && source "$1/global/hooks/lib-care-restart.sh" && source "$1/global/hooks/lib-care-idle.sh" || exit 9
        declare -A S=(); LIVE=()
        while IFS= read -r l; do [[ -n "$l" ]] && S["$l"]=1; done < "$2"
        while IFS= read -r l; do [[ -n "$l" ]] && LIVE+=("$l"); done <<< "$LIVE_LINES"
        [[ -n "${LIMIT_LABELS:-}" ]] && limit_stopped() { printf "%s\n" $LIMIT_LABELS; }   # the watch defines it; a fixture here
        care_idle_events; care_job_events
        { (( ${#S[@]} == 0 )) || printf "%s\n" "${!S[@]}"; } > "$2"' _ "$REPO_ROOT" "$SEEN" 2>"$TEST_TMPDIR/err") || OUT="rc=$? $OUT $(cat "$TEST_TMPDIR/err")"
}
seen() { sort "$SEEN" 2>/dev/null | tr '\n' '|'; }   # "mark|mark|", "" when none
live() { echo "$1 $2 $3 $4 - ${5:-idle} -"; }   # <pid> <sid> <label> <idle since ms|->

test_period_count_in_the_mark() {
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs"; unset CARE_IDLE_MIN
    local a; a=$(live 2001 sess-a alpha "${TI}000")
    run_lib $(( TI + 31 * 60 )) "$a"
    assert_eq "CARE_IDLE_alpha_31 save+warm|idle sess-a ${TI}000 1|" "$OUT|$(seen)" "31 min: told with the work mode (the default, CFG-1761), the mark carries the half hour (1)"
    run_lib $(( TI + 45 * 60 )) "$a"
    assert_eq "|idle sess-a ${TI}000 1|" "$OUT|$(seen)" "45 min: nothing, the mark unchanged"
    printf 'burn warm 1797000000 cmd\n' > "$CARE_MODE_FILE"
    run_lib $(( TI + 62 * 60 )) "$a"
    assert_eq "CARE_IDLE_alpha_62 burn+warm|idle sess-a ${TI}000 2|" "$OUT|$(seen)" "62 min: told again with the mode now set, the mark now 2 — one mark per stretch"
    rm -f "$CARE_MODE_FILE"
    run_lib $(( TI + 62 * 60 )) "$(live 2001 sess-a alpha -)"
    assert_eq "|" "$OUT|$(seen)" "not idle any more: nothing, and the stretch's mark is pruned"
    run_lib $(( TI + 62 * 60 )) "$(live 2001 sess-a alpha "$(( TI + 7200 ))000")"
    assert_eq "|" "$OUT|$(seen)" "an idle-since in the future: nothing"
}
run_test "care_idle_events: the mark 'idle <sid> <since> <n>' counts the half hours told; pruned when the stretch ends" test_period_count_in_the_mark

test_old_three_field_mark_reads_as_told_once() {   # a seen file written before Q-CFG-IDLE: the shift runs on across a deploy
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs"; unset CARE_IDLE_MIN
    printf 'idle sess-a %s000\nctx sess-a\n' "$TI" > "$TEST_TMPDIR/seen"
    local a; a=$(live 2001 sess-a alpha "${TI}000")
    run_lib $(( TI + 45 * 60 )) "$a"
    assert_eq "|ctx sess-a|idle sess-a ${TI}000|" "$OUT|$(seen)" "45 min with an old mark: told once already — nothing, the old mark kept"
    run_lib $(( TI + 60 * 60 )) "$a"
    assert_eq "CARE_IDLE_alpha_60 save+warm|ctx sess-a|idle sess-a ${TI}000 2|" "$OUT|$(seen)" "60 min: told, the old mark replaced by the new form; other marks untouched"
}
run_test "care_idle_events: an old 'idle <sid> <since>' mark counts as told once" test_old_three_field_mark_reads_as_told_once

# risk review 2026-12-25: a session stopped by its usage limit sits idle but item 20 wakes it at the reset — told once, never
# repeated every half hour; another idle session in the same poll still repeats
test_limit_stopped_is_told_once() {
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs"; unset CARE_IDLE_MIN
    local a b; a=$(live 2001 sess-a alpha "${TI}000"); b=$(live 2002 sess-b beta "${TI}000")
    LIMIT_LABELS="alpha" run_lib $(( TI + 31 * 60 )) "$a" "$b"
    assert_eq "CARE_IDLE_alpha_31 save+warm CARE_IDLE_beta_31 save+warm" "$(echo $OUT)" "31 min: both told once, the limit-stopped one too" || return 1
    LIMIT_LABELS="alpha" run_lib $(( TI + 62 * 60 )) "$a" "$b"
    assert_eq "CARE_IDLE_beta_62 save+warm" "$(echo $OUT)" "62 min: only the session that can work is told again" || return 1
}
run_test "care_idle_events: a usage-limit-stopped session is told once, not every half hour" test_limit_stopped_is_told_once

test_knob_zero_or_garbage_is_the_default() {
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs"
    local a; a=$(live 2001 sess-a alpha "${TI}000")
    CARE_IDLE_MIN=0 run_lib $(( TI + 31 * 60 )) "$a"
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "CARE_IDLE_MIN=0 is the default 30, never a division by zero (out: $OUT)"
    rm -f "$TEST_TMPDIR/seen"
    CARE_IDLE_MIN=abc run_lib $(( TI + 29 * 60 )) "$a"
    assert_eq "" "$OUT" "garbage is the default too: 29 min is below it (out: $OUT)"
    CARE_IDLE_MIN=10 run_lib $(( TI + 29 * 60 )) "$a"
    assert_eq "CARE_IDLE_alpha_29 save+warm" "$OUT" "CARE_IDLE_MIN=10: told (the third ten-minute period) (out: $OUT)"
}
run_test "care_idle_events: CARE_IDLE_MIN 0 or garbage falls back to 30" test_knob_zero_or_garbage_is_the_default

meta() {   # <log> <launch id> [sid] [project] — a tmux-launch .meta
    mkdir -p "$(dirname "$1")"
    { printf 'session: j\nstarted: now\nlaunch_id: %s\ncommand: bash x\ncaller: 7:bash\n' "$2"
      [[ -n "${3:-}" ]] && printf 'claude_pid: 2001\nsession_id: %s\nsession_project: %s\n' "$3" "${4:-alpha}"; true; } > "$1.meta"
}
test_meta_reader() {
    local log="$TEST_TMPDIR/logs/j.log"
    meta "$log" 123-7 sess-a alpha
    OUT=$(bash -c 'source "$1" && care_job_meta "$2.meta" && printf "%s|%s|%s" "$JM_LID" "$JM_SID" "$JM_PROJECT"' _ "$LIB" "$log" 2>&1)
    assert_eq "123-7|sess-a|alpha" "$OUT" "launch id, session id and project from the .meta (out: $OUT)"
    meta "$log" 124-7
    OUT=$(bash -c 'source "$1" && care_job_meta "$2.meta" && printf "%s|%s|%s" "$JM_LID" "$JM_SID" "$JM_PROJECT"' _ "$LIB" "$log" 2>&1)
    assert_eq "124-7||" "$OUT" "a launch from a plain shell: no session fields (out: $OUT)"
    OUT=$(bash -c 'source "$1" && care_job_meta "$2/none.meta"; echo "rc=$?"' _ "$LIB" "$TEST_TMPDIR" 2>&1)
    assert_eq "rc=1" "$OUT" "no .meta: 1 (out: $OUT)"
}
run_test "care_job_meta: launch_id, session_id, session_project; 1 without the file" test_meta_reader

test_job_end_at_or_after_idle_since() {
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs" CARE_IDLE_MIN=600
    mkdir -p "$CARE_JOBS_DIR"
    local log="$TEST_TMPDIR/logs/g.log" a; a=$(live 2001 sess-a alpha "${TI}000")
    meta "$log" 500-7 sess-a; printf '%s\n%s.exit\npane 1 2\n' "$log" "$log" > "$CARE_JOBS_DIR/g.log-path"
    printf 'EXIT_CODE: 0\n' > "$log"; printf 'exit 0\n' > "$log.exit"; touch -d "@$(( TI - 1 ))" "$log" "$log.exit"
    run_lib $(( TI + 60 )) "$a"
    assert_eq "|" "$OUT|$(seen)" "ended a second before the idle stretch began: the session had a turn since — nothing, no mark"
    touch -d "@$TI" "$log" "$log.exit"
    run_lib $(( TI + 60 )) "$a"
    assert_eq "CARE_JOB_DONE_alpha_g 0 (log $log)|job 500-7|" "$OUT|$(seen)" "ended the second it went idle: told, marked by the launch id"
    run_lib $(( TI + 120 )) "$a"
    assert_eq "|job 500-7|" "$OUT|$(seen)" "once"
    rm -f "$log.exit"   # an older launcher without exit files: the log's own EXIT_CODE line ends the job, its mtime the time
    meta "$log" 501-7 sess-a; touch -d "@$(( TI + 200 ))" "$log"
    run_lib $(( TI + 240 )) "$a"
    assert_eq "CARE_JOB_DONE_alpha_g 0 (log $log)|job 501-7|" "$OUT|$(seen)" "a new launch id on the same record: told again; the old mark pruned"
    rm -f "$CARE_JOBS_DIR/g.log-path"
    run_lib $(( TI + 360 )) "$a"
    assert_eq "|" "$OUT|$(seen)" "the record gone: its mark pruned"
}
run_test "care_job_events: the end must be at or after the idle stretch began; the mark is the launch id; pruned with the record" test_job_end_at_or_after_idle_since

suite_summary
