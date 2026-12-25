#!/usr/bin/env bash
# Tests for setup/scripts/care-ledger.sh and global/hooks/lib-care-ledger.sh (CFG-1467): the caretaker's
# ledger of conditional orders, kept as the `## Ledger` section of the care pending file (the newest
# docs/pending-care-*.md with Action: present in the caretaker's project), driven by
# `afx care ledger add|done|list` and read by care-watch.sh. The owner 2026-12-12: "keep a caretaking ledger that
# tracks caretaking jobs, like a scratchpad that you check with a timer … since it usually spans multiple
# sessions"; conditional orders held only in the caretaker's context were applied late or wrong.
# Every case runs in a temp HOME with CARE_* paths, CARE_LEDGER_DIR / CARE_LEDGER_FILE and CARE_NOW fixed:
# the real ~/.afd-care, the real care pending file, status.json and the tmux job records are never touched.
source "$(dirname "$0")/test-helpers.sh"

CMD="$REPO_ROOT/setup/scripts/care-ledger.sh"
CARE_CMD="$REPO_ROOT/setup/scripts/care.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-care.sh"
LEDGER_LIB="$REPO_ROOT/global/hooks/lib-care-ledger.sh"

suite_header "care-ledger.sh + lib-care-ledger.sh — the caretaker's ledger (CFG-1467)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$TEST_TMPDIR/state"
    export CARE_FILE="$TEST_TMPDIR/state/care" CARE_STATE_DIR="$TEST_TMPDIR/state/care.d"
    export CARE_AFK_FILE="$TEST_TMPDIR/state/afk" CARE_LOG="$TEST_TMPDIR/state/afk.log"
    export CARE_LIB="$REPO_LIB" CARE_PROC="$TEST_TMPDIR/proc" CARE_CLAUDE_PID=1001
    unset CARE_LEDGER_FILE CARE_LEDGER_REMIND CARE_NOW CARE_JOBS_DIR CARE_REGISTRY
    PROJ="$TEST_TMPDIR/cfg-agent-fleet"
    mkdir -p "$PROJ/docs" "$CARE_PROC/1001"
    export CARE_LEDGER_DIR="$PROJ"
    export CARE_JOBS_DIR="$TEST_TMPDIR/jobs"
}

# pending <basename> <action> [item lines…] — a care pending file with the shape §Prepare 4 writes
pending() {
    local f="$PROJ/docs/$1" action="$2"; shift 2
    {
        printf '<!-- Action: %s -->\n<!-- Work: stage=care; status=open; next=watch; approved=2026-12-12 owner -->\n\n' "$action"
        printf '# Care fixture (caretaker: cfg-agent-fleet)\n\n'
        if (( $# )); then
            printf '## Ledger — conditional orders\nCheck this list at every expiry.\n'
            printf '%s\n' "$@"
            printf '\n'
        fi
        printf '## Orders\n- fixture order\n\n## Log\n- [x] armed\n'
    } > "$f"
}
run_cmd() { RC=0; OUT=$(bash "$CMD" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
# lib <fn> [args…] — a lib function in a fresh shell with both libs loaded (env passes through)
lib() { bash -c 'source "$1" && source "$2" && shift 2 && "$@"' _ "$REPO_LIB" "$LEDGER_LIB" "$@"; }
ledger_lines() { sed -n '/^## Ledger/,/^## [^L]/p' "$1" | grep '^- ' || true; }
epoch() { date -d "$1" +%s; }   # <YYYY-MM-DD HH:MM> local

# ── add ──────────────────────────────────────────────────────────────────────────
test_add_creates_section_and_ids() {
    setup_env
    pending pending-care-2026-12-12.md present
    local f="$PROJ/docs/pending-care-2026-12-12.md"
    run_cmd add "primary 7d >= 97 %" "pause all work; tell the owner on Telegram" 'owner 18:26: "pause work at primary 97%"'
    assert_eq "0" "$RC" "add exits 0 (err: $ERR)"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-1" "it prints the new id (out: $OUT)"
    assert_contains "$OUT" "7d" "and the trigger kind (out: $OUT)"
    assert_contains "$OUT" "$f" "and the file it wrote (out: $OUT)"
    assert_eq '- L-1 · trigger: primary 7d >= 97 % · action: pause all work; tell the owner on Telegram · order: owner 18:26: "pause work at primary 97%"' \
        "$(ledger_lines "$f")" "one item line: id, trigger, action, the owner's words (file: $(cat "$f"))"
    assert_eq "1" "$(grep -c '^## Ledger — conditional orders$' "$f")" "the section was created once"
    assert_eq "1" "$(awk '/^## Ledger/ {l=NR} /^## Orders/ {o=NR} END {print (l && o && l < o) ? 1 : 0}' "$f")" "before the first existing ## heading (file: $(cat "$f"))"
    run_cmd add "job gate1467 done" "read its log, then ask the owner the release go" "owner: ship it once the gate is green"
    assert_eq "0 2" "$RC $(ledger_lines "$f" | wc -l)" "a second add appends to the same section (err: $ERR)"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-2" "with the next id (out: $OUT)"
    assert_eq "L-1 L-2" "$(ledger_lines "$f" | grep -oE 'L-[0-9]+' | tr '\n' ' ' | sed 's/ $//')" "in order"
    assert_eq "1" "$(grep -c '^## Ledger' "$f")" "and no second heading"
    assert_eq "fixture order" "$(grep -A1 '^## Orders' "$f" | tail -1 | sed 's/^- //')" "the rest of the file is untouched"
    run_cmd add "at 19:00 2026-12-24" "check with the owner before long PC jobs" "owner: machines until 19:00"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-3" "ids keep counting (out: $OUT)"
}
run_test "add: creates the ## Ledger section before the first heading, L-1, L-2, … with trigger, action and the owner's words" test_add_creates_section_and_ids

test_add_ids_continue_after_done_items() {
    setup_env
    pending pending-care-2026-12-12.md present \
        '- ~~L-1~~ done 14:05 (briefed) · trigger: sessions up · action: brief each · order: owner: start them' \
        '- ~~L-3 · trigger: integration staged~~ done 18:13 (released) · action: integrate · order: owner: go' \
        '- L-2 · trigger: 19:00 or the owner'"'"'s word · action: check with the owner before long PC jobs · order: owner: until 19:00'
    local f="$PROJ/docs/pending-care-2026-12-12.md"
    run_cmd add "5h reset" "resume the builders" "owner: do not get stuck idle"
    assert_eq "0" "$RC" "add exits 0 (err: $ERR)"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-4" "the next id is max + 1, done items counted (out: $OUT)"
    assert_eq "4" "$(ledger_lines "$f" | wc -l)" "appended after the last item"
    assert_eq "L-4" "$(ledger_lines "$f" | tail -1 | grep -oE 'L-[0-9]+' | head -1)" "as the last line of the section"
}
run_test "add: the next id is one above the highest, struck items included; appended after the last item" test_add_ids_continue_after_done_items

test_add_normalises_at_time() {
    setup_env
    pending pending-care-2026-12-12.md present
    local f="$PROJ/docs/pending-care-2026-12-12.md"
    CARE_NOW=$(epoch "2026-12-12 18:00") run_cmd add "at 19:00" "tell alpha the 4090 is its" "owner: in about one hour"
    assert_eq "0" "$RC" "add exits 0 (err: $ERR)"
    assert_contains "$(ledger_lines "$f")" "trigger: at 19:00 2026-12-12 ·" "a time still ahead today gets today's date (file: $(ledger_lines "$f"))"
    CARE_NOW=$(epoch "2026-12-12 20:00") run_cmd add "at 19:00" "same" "owner: tomorrow then"
    assert_contains "$(ledger_lines "$f" | tail -1)" "trigger: at 19:00 2026-12-13 ·" "a time already past today gets tomorrow's date"
    CARE_NOW=$(epoch "2026-12-12 20:00") run_cmd add "at 07:30 2026-12-20" "same" "owner: on the 20th"
    assert_contains "$(ledger_lines "$f" | tail -1)" "trigger: at 07:30 2026-12-20 ·" "a dated time is kept as given"
}
run_test "add: 'at HH:MM' without a date gets today's date when still ahead, else tomorrow's; a given date is kept" test_add_normalises_at_time

test_add_free_text_is_listed_only() {
    setup_env
    pending pending-care-2026-12-12.md present
    run_cmd add "the owner's word, expected ~19:30" "tell alpha the 4090 is its" "owner: i will tell you then"
    assert_eq "0" "$RC" "a free-text trigger is accepted (err: $ERR)"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-1" "and gets an id (out: $OUT)"
    assert_contains "$OUT" "text" "its kind is text: listed, never fired by the watch (out: $OUT)"
}
run_test "add: a free-text trigger is accepted as kind text" test_add_free_text_is_listed_only

test_add_usage_and_no_file() {
    setup_env
    pending pending-care-2026-12-12.md present
    local f="$PROJ/docs/pending-care-2026-12-12.md" before
    before=$(cat "$f")
    run_cmd add "at 19:00 2026-12-24" "only two words"
    assert_eq "2" "$RC" "add without the owner's words exits 2 (out: $OUT)"
    assert_contains "$ERR" "usage" "with usage on stderr (err: $ERR)"
    run_cmd frobnicate
    assert_eq "2" "$RC" "an unknown subcommand exits 2 (out: $OUT)"
    run_cmd
    assert_eq "2" "$RC" "no subcommand exits 2"
    assert_eq "$before" "$(cat "$f")" "and nothing was written"
    rm -f "$f"
    pending pending-care-2026-12-11.md reference
    run_cmd add "at 19:00 2026-12-24" "x" "owner: y"
    assert_eq "3" "$RC" "with no Action: present care pending file add exits 3 (out: $OUT)"
    assert_contains "$ERR" "pending-care" "and says which file is missing (err: $ERR)"
    assert_eq "" "$(ledger_lines "$PROJ/docs/pending-care-2026-12-11.md")" "a reference file is never written"
    run_cmd list
    assert_eq "3" "$RC" "list without a file exits 3 too (out: $OUT)"
}
run_test "add/list: usage exits 2 and writes nothing; no present care pending file exits 3" test_add_usage_and_no_file

# ── which file ───────────────────────────────────────────────────────────────────
test_file_resolution() {
    setup_env
    pending pending-care-2026-12-06c.md present
    pending pending-care-2026-12-06.md reference
    pending pending-care-2026-12-10.md reference '- L-1 · trigger: x · action: y · order: z'
    pending pending-care-2026-12-03.md present
    assert_eq "$PROJ/docs/pending-care-2026-12-06c.md" "$(lib care_ledger_file)" "the newest (by name) docs/pending-care-*.md with Action: present, skipping newer reference files"
    run_cmd add "at 19:00 2026-12-24" "x" "owner: y"
    assert_contains "$OUT" "pending-care-2026-12-06c.md" "add writes there (out: $OUT)"
    assert_eq "" "$(ledger_lines "$PROJ/docs/pending-care-2026-12-03.md")" "not into the older present file"
    export CARE_LEDGER_FILE="$PROJ/docs/pending-care-2026-12-10.md"
    assert_eq "$CARE_LEDGER_FILE" "$(lib care_ledger_file)" "CARE_LEDGER_FILE names the file outright"
    run_cmd list
    assert_eq "0" "$RC" "list reads it (err: $ERR)"
    assert_contains "$OUT" "L-1" "(out: $OUT)"
    export CARE_LEDGER_FILE="$PROJ/docs/nope.md"
    run_cmd list
    assert_eq "3" "$RC" "a CARE_LEDGER_FILE that does not exist is exit 3, no fallback (out: $OUT)"
    unset CARE_LEDGER_FILE
    # without CARE_LEDGER_DIR: the caretaker project's registry row (care on); the lib never falls back to the
    # working directory (the watch must not read whatever repo it runs in), the command does
    unset CARE_LEDGER_DIR
    export CARE_REGISTRY="$TEST_TMPDIR/registry.md"
    printf '| Project | Priority | Parent | Path |\n|---|---|---|---|\n| cfg-agent-fleet | P1 | — | `%s` |\n' "$PROJ" > "$CARE_REGISTRY"
    printf 'active 1700000000 1001 cfg-agent-fleet sess-own 75\n' > "$CARE_FILE"
    assert_eq "$PROJ" "$(cd / && lib care_ledger_dir)" "care on: the dir is the caretaker project's registry row, wherever the command runs"
    local other="$TEST_TMPDIR/other"; mkdir -p "$other/sub" "$other/docs"; git -C "$other" init -q
    PROJ="$other" pending pending-care-2026-12-12.md present '- L-1 · trigger: at 09:00 2026-12-24 · action: elsewhere · order: owner: o'
    RC=0; OUT=$(cd "$other/sub" && bash "$CMD" list 2>"$TEST_TMPDIR/err") || RC=$?
    assert_contains "$OUT" "pending-care-2026-12-06c.md" "care on, run inside another repo: still the caretaker project's file (out: $OUT)"
    rm -f "$CARE_FILE"
    RC=0; OUT=$(cd "$other/sub" && lib care_ledger_dir 2>/dev/null) || RC=$?
    assert_eq "1|" "$RC|$OUT" "care off: the lib names no dir (rc $RC, out: $OUT)"
    RC=0; OUT=$(cd "$other/sub" && bash "$CMD" list 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq "0" "$RC" "care off: the command falls back to the git repo it runs in (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$OUT" "$other/docs/pending-care-2026-12-12.md" "and lists that repo's file (out: $OUT)"
    printf 'active 1700000000 1001 nosuchproject sess-own 75\n' > "$CARE_FILE"
    RC=0; OUT=$(cd "$other/sub" && lib care_ledger_dir 2>/dev/null) || RC=$?
    assert_eq "1|" "$RC|$OUT" "a caretaker project the registry does not know: no dir either (rc $RC, out: $OUT)"
}
run_test "which file: newest present pending-care in CARE_LEDGER_DIR; CARE_LEDGER_FILE outright; the dir from the caretaker's registry row, else the working repo" test_file_resolution

# pending_machine <basename> <action> <machine> [item lines…] — a care pending file with a Machine tag
pending_machine() {
    local f="$PROJ/docs/$1" action="$2" machine="$3"; shift 3
    {
        printf '<!-- Action: %s -->\n<!-- Work: stage=care; status=open; next=watch; approved=2026-12-12 owner -->\n<!-- Machine: %s -->\n\n' "$action" "$machine"
        printf '# Care fixture (caretaker: cfg-agent-fleet)\n\n'
        if (( $# )); then
            printf '## Ledger — conditional orders\nCheck this list at every expiry.\n'
            printf '%s\n' "$@"
            printf '\n'
        fi
        printf '## Orders\n- fixture order\n\n## Log\n- [x] armed\n'
    } > "$f"
}

# ── machine-tagged file resolution (CFG-1742) ──────────────────────────────────
test_machine_tag_prefers_own_machine() {
    setup_env
    local this_host; this_host=$(hostname)
    # Newer file tagged for another machine, older for this machine → pick the older
    pending_machine pending-care-2026-12-20.md present "other-host" \
        '- L-1 · trigger: at 10:00 2026-12-20 · action: other · order: other: other'
    pending_machine pending-care-2026-12-18.md present "$this_host" \
        '- L-1 · trigger: at 09:00 2026-12-18 · action: mine · order: mine: mine'
    local got; got=$(lib care_ledger_file "$PROJ")
    assert_eq "$PROJ/docs/pending-care-2026-12-18.md" "$got" \
        "the older file tagged for this machine is picked over a newer one tagged for another (got: $got)"
}
run_test "CFG-1742: machine tag — prefers own machine's file over a newer file tagged for another" test_machine_tag_prefers_own_machine

test_machine_tag_untagged_fallback() {
    setup_env
    # Only an untagged file — it is picked, with a stderr note
    pending pending-care-2026-12-15.md present \
        '- L-1 · trigger: at 08:00 2026-12-15 · action: untagged · order: untagged: o'
    local got err_out
    got=$(lib care_ledger_file "$PROJ" 2>"$TEST_TMPDIR/tag-err") || true
    err_out=$(cat "$TEST_TMPDIR/tag-err")
    assert_eq "$PROJ/docs/pending-care-2026-12-15.md" "$got" \
        "an untagged file is picked when no tagged file exists for this machine (got: $got)"
    assert_contains "$err_out" "untagged" \
        "stderr mentions the file is untagged (err: $err_out)"
}
run_test "CFG-1742: machine tag — untagged file is a fallback with stderr note" test_machine_tag_untagged_fallback

test_machine_tag_env_override_wins() {
    setup_env
    local this_host; this_host=$(hostname)
    pending_machine pending-care-2026-12-20.md present "other-host" \
        '- L-1 · trigger: at 10:00 2026-12-20 · action: other · order: other: other'
    pending_machine pending-care-2026-12-18.md present "$this_host"
    local got
    export CARE_LEDGER_FILE="$PROJ/docs/pending-care-2026-12-20.md"
    got=$(lib care_ledger_file "$PROJ")
    assert_eq "$CARE_LEDGER_FILE" "$got" \
        "CARE_LEDGER_FILE wins over machine-tag logic (got: $got)"
    unset CARE_LEDGER_FILE
}
run_test "CFG-1742: machine tag — CARE_LEDGER_FILE env override wins" test_machine_tag_env_override_wins

test_recorded_path_wins_over_newer_file() {
    setup_env
    mkdir -p "$CARE_STATE_DIR"
    pending pending-care-2026-12-10.md present \
        '- L-1 · trigger: at 09:00 2026-12-10 · action: old · order: old: o'
    pending pending-care-2026-12-15.md present \
        '- L-1 · trigger: at 09:00 2026-12-15 · action: new · order: new: o'
    # Record the older file as this shift's ledger
    printf '%s\n' "$PROJ/docs/pending-care-2026-12-10.md" > "$CARE_STATE_DIR/ledger-file"
    local got; got=$(lib care_ledger_file "$PROJ" 2>/dev/null)
    assert_eq "$PROJ/docs/pending-care-2026-12-10.md" "$got" \
        "a recorded path wins over a newer file (got: $got)"
}
run_test "CFG-1742: recorded path wins over a newer file" test_recorded_path_wins_over_newer_file

test_no_record_picks_and_records() {
    setup_env
    mkdir -p "$CARE_STATE_DIR"
    pending pending-care-2026-12-15.md present \
        '- L-1 · trigger: at 09:00 2026-12-15 · action: only · order: only: o'
    # No recorded path — should pick and record
    local got; got=$(lib care_ledger_file "$PROJ" 2>/dev/null)
    assert_eq "$PROJ/docs/pending-care-2026-12-15.md" "$got" "picks the file when no record exists (got: $got)"
    assert_eq "$PROJ/docs/pending-care-2026-12-15.md" "$(cat "$CARE_STATE_DIR/ledger-file")" \
        "the pick is recorded in CARE_STATE_DIR/ledger-file"
}
run_test "CFG-1742: no record — picks the file and records it" test_no_record_picks_and_records

test_recorded_file_gone_repicks() {
    setup_env
    mkdir -p "$CARE_STATE_DIR"
    printf '%s\n' "$PROJ/docs/pending-care-gone.md" > "$CARE_STATE_DIR/ledger-file"
    pending pending-care-2026-12-15.md present \
        '- L-1 · trigger: at 09:00 2026-12-15 · action: survivor · order: survivor: o'
    local got; got=$(lib care_ledger_file "$PROJ" 2>/dev/null)
    assert_eq "$PROJ/docs/pending-care-2026-12-15.md" "$got" \
        "a recorded file that is gone causes a re-pick (got: $got)"
    assert_eq "$PROJ/docs/pending-care-2026-12-15.md" "$(cat "$CARE_STATE_DIR/ledger-file")" \
        "the re-pick is recorded"
}
run_test "CFG-1742: recorded file gone — re-picks and re-records" test_recorded_file_gone_repicks

test_care_off_clears_record() {
    setup_env
    mkdir -p "$CARE_STATE_DIR"
    printf '%s\n' "$PROJ/docs/pending-care-2026-12-15.md" > "$CARE_STATE_DIR/ledger-file"
    # care_clear_dir removes everything in CARE_STATE_DIR except lock; it uses CARE_D set by care_paths
    lib eval 'care_paths && care_clear_dir'
    assert_file_not_exists "$CARE_STATE_DIR/ledger-file" \
        "care_clear_dir (called on care off and new shift) removes the ledger-file record"
}
run_test "CFG-1742: care off (care_clear_dir) clears the recorded path" test_care_off_clears_record

# ── done ─────────────────────────────────────────────────────────────────────────
test_done_strikes_once() {
    setup_env
    pending pending-care-2026-12-12.md present \
        '- L-1 · trigger: at 19:00 2026-12-12 · action: tell alpha the 4090 is its · order: owner: in about one hour' \
        '- L-2 · trigger: primary 7d >= 97 % · action: pause all work · order: owner: pause at 97'
    local f="$PROJ/docs/pending-care-2026-12-12.md"
    CARE_NOW=$(epoch "2026-12-12 19:03") run_cmd done L-1 "afd afk on; alpha told"
    assert_eq "0" "$RC" "done exits 0 (err: $ERR)"
    assert_contains "$OUT" "CARE_LEDGER_DONE L-1" "(out: $OUT)"
    assert_eq '- ~~L-1~~ done 19:03 (afd afk on; alpha told) · trigger: at 19:00 2026-12-12 · action: tell alpha the 4090 is its · order: owner: in about one hour' \
        "$(ledger_lines "$f" | head -1)" "the item is struck with the time and the note, the rest of the line kept"
    assert_eq '- L-2 · trigger: primary 7d >= 97 % · action: pause all work · order: owner: pause at 97' "$(ledger_lines "$f" | tail -1)" "the other item is untouched"
    run_cmd done L-1 again
    assert_eq "3" "$RC" "done on a struck item exits 3 (out: $OUT)"
    run_cmd done L-9
    assert_eq "3" "$RC" "done on an unknown id exits 3 (out: $OUT)"
    assert_contains "$ERR" "L-9" "and names it (err: $ERR)"
    CARE_NOW=$(epoch "2026-12-12 21:00") run_cmd done L-2
    assert_eq '- ~~L-2~~ done 21:00 · trigger: primary 7d >= 97 % · action: pause all work · order: owner: pause at 97' "$(ledger_lines "$f" | tail -1)" "done without a note"
    run_cmd done
    assert_eq "2" "$RC" "done without an id exits 2"
}
run_test "done <id> [note]: strikes the item once with HH:MM and the note; a struck or unknown id exits 3" test_done_strikes_once

# ── list ─────────────────────────────────────────────────────────────────────────
test_list_parses_hand_written_items() {
    setup_env
    # the shapes the live ledger had before this command existed, neutralised
    pending pending-care-2026-12-12.md present \
        '- ~~L-1 · trigger: alpha + bravo sessions up~~ done 14:05 (both briefed) · action: brief each · order: owner 13:58 "once back on primary you should restart them"' \
        '- ~~L-2~~ done 18:13 (RELEASED) · trigger: REACHED 15:49 (staged) · action: integration agent — patch, commit, gate; STOP before push' \
        '- L-4 (REACHED 19:00; the 4090 given to alpha 19:03) · trigger: 19:00 or the owner'"'"'s word · action: check with the owner before long PC jobs after that' \
        '- L-5 · trigger: Primary weekly 97 % (owner 18:26: "pause work at primary 97%, until then go on") · action: PAUSE all work — tell the owner on Telegram' \
        '- L-6 · trigger: primary 7d >= 97 % · action: pause all work · order: owner: pause at 97'
    run_cmd list
    assert_eq "0" "$RC" "list exits 0 (err: $ERR)"
    assert_contains "$OUT" "pending-care-2026-12-12.md" "it names the file (out: $OUT)"
    assert_eq "5" "$(grep -c '^L-' <<< "$OUT")" "one line per item (out: $OUT)"
    assert_contains "$OUT" "L-1 done 14:05" "a struck item is done, with its time: the id-and-trigger struck form"
    assert_contains "$OUT" "L-2 done 18:13" "and the id-only struck form"
    assert_contains "$OUT" "L-4 open text" "an open item with a free-text trigger is listed as text"
    assert_contains "$OUT" "L-5 open text" "a hand-written trigger with the owner's words is text too"
    assert_contains "$OUT" "L-6 open 7d" "a machine-checkable trigger shows its kind"
    assert_contains "$OUT" "trigger: primary 7d >= 97 % · action: pause all work" "with trigger and action"
    assert_eq "L-4 L-5 L-6" "$(lib care_ledger_open_ids "$PROJ/docs/pending-care-2026-12-12.md")" "the open ids, in file order"
    pending pending-care-2026-12-13.md present
    run_cmd list
    assert_eq "0" "$RC" "a care file without a ledger lists fine (err: $ERR)"
    assert_contains "$OUT" "no ledger items" "and says so (out: $OUT)"
}
run_test "list: every item with state, time, kind, trigger and action; both struck shapes of the hand-kept ledger parse" test_list_parses_hand_written_items

# ── the trigger grammar and when it holds ────────────────────────────────────────
due() { lib care_ledger_due "$1" >/dev/null 2>&1 && echo due || echo no; }

# kind <trigger> — "<kind>|<account>|<pct>|<job name>" as the parser reads it (eval runs in the lib's shell)
kind() { TRIG="$1" lib eval 'care_ledger_trigger_kind "$TRIG"; echo "$LT_KIND|$LT_ACCT|$LT_PCT|$LT_NAME"'; }

test_trigger_kinds() {
    setup_env
    assert_eq "at|||" "$(kind "at 19:00 2026-12-12")" "at HH:MM date"
    assert_eq "at|||" "$(kind "AT 7:05")" "at H:MM, any case, no date"
    assert_eq "7d|primary|97|" "$(kind "Primary 7d >= 97 %")" "<account> 7d >= N %"
    assert_eq "7d||90|" "$(kind "7d>=90%")" "7d >= N% without an account or spaces"
    assert_eq "5h|spare|95|" "$(kind "spare 5h ≥ 95")" "5h with ≥ and no % sign"
    assert_eq "job|||gate1467" "$(kind "job gate1467 done")" "job <name> done"
    assert_eq "5h-reset|||" "$(kind "5h reset")" "5h reset"
    assert_eq "7d-reset|primary||" "$(kind "7d reset primary")" "7d reset <account>"
    assert_eq "7d-reset|||" "$(kind "7d reset")" "7d reset, any account"
    local t
    for t in "19:00 or the owner's word" "Primary weekly 97 % (owner 18:26)" "at noon" "7d >= 97 % primary" "job done" "primary 7d >= 97 % and quiet" "" "at 19:00 tomorrow"; do
        assert_eq "text|||" "$(kind "$t")" "'$t' is free text"
    done
}
run_test "trigger grammar: at HH:MM [date], [acct] 7d|5h >= N %, job <name> done, 5h reset, 7d reset [acct]; everything else is text" test_trigger_kinds

test_due_at_and_accounts() {
    setup_env
    export LEDGER_ACCT_DEFAULT=main
    export LEDGER_ACCTS=$'main 64 92\nspare 97 -'
    export LEDGER_5H_FIRED="" LEDGER_7D_FIRED="" LEDGER_JOBS_DIR="$CARE_JOBS_DIR"
    LEDGER_NOW=$(epoch "2026-12-12 18:59") ; export LEDGER_NOW
    assert_eq "no" "$(due "at 19:00 2026-12-12")" "a minute before: not due"
    LEDGER_NOW=$(epoch "2026-12-12 19:00"); export LEDGER_NOW
    assert_eq "due" "$(due "at 19:00 2026-12-12")" "at the minute: due"
    LEDGER_NOW=$(epoch "2026-12-13 03:00"); export LEDGER_NOW
    assert_eq "due" "$(due "at 19:00 2026-12-12")" "long after: still due (the watch remembers it fired)"
    assert_eq "no" "$(due "at 19:00 2026-12-13")" "tomorrow's: not yet"
    assert_eq "due" "$(due "at 02:00")" "an undated time is read on the day of the clock: 02:00 passed at 03:00"
    assert_eq "no" "$(due "at 04:00")" "and 04:00 has not"
    assert_eq "due" "$(due "spare 7d >= 97 %")" "an account at the line: due"
    assert_eq "due" "$(due "SPARE 7D >= 90")" "any case, with or without the % sign"
    assert_eq "no" "$(due "spare 7d >= 98 %")" "below the line: not due"
    assert_eq "no" "$(due "main 7d >= 65 %")" "the other account's own figure counts, not the highest"
    assert_eq "due" "$(due "7d >= 60 %")" "no account named: the watched (default) account"
    assert_eq "due" "$(due "5h >= 90 %")" "5h on the watched account"
    assert_eq "no" "$(due "5h >= 93 %")" "below its 5-hour figure: not due"
    assert_eq "no" "$(due "spare 5h >= 1 %")" "an account without a 5-hour figure (-) never fires"
    assert_eq "no" "$(due "nosuch 7d >= 1 %")" "an unknown account never fires"
    assert_eq "no" "$(LEDGER_ACCT_DEFAULT="" due "7d >= 1 %")" "no watched account known: a bare 7d never fires"
    assert_eq "no" "$(due "19:00 or the owner's word")" "free text never fires"
}
run_test "due: at by the clock (undated = the clock's day); [acct] 7d/5h >= N against the account lines, the watched account by default" test_due_at_and_accounts

test_due_jobs_and_resets() {
    setup_env
    export LEDGER_ACCT_DEFAULT=main LEDGER_ACCTS="main 10 10" LEDGER_NOW=1700000000
    export LEDGER_5H_FIRED="" LEDGER_7D_FIRED="" LEDGER_JOBS_DIR="$CARE_JOBS_DIR"
    mkdir -p "$CARE_JOBS_DIR" "$TEST_TMPDIR/logs"
    local log="$TEST_TMPDIR/logs/gate.log"
    assert_eq "no" "$(due "job gate done")" "no job record: not due (a job launched without --log cannot be followed)"
    printf '%s\n%s.exit\npane 4242 123\n' "$log" "$log" > "$CARE_JOBS_DIR/gate.log-path"
    assert_eq "no" "$(due "job gate done")" "a record whose log does not exist yet: not due"
    printf '=== Log ===\nsuite output mentions EXIT_CODE: 0 in prose\nmore\n' > "$log"
    assert_eq "no" "$(due "job gate done")" "EXIT_CODE inside a line is not the sentinel (the CFG-1437 trap)"
    printf 'EXIT_CODE: 3\n' >> "$log"
    assert_eq "due" "$(due "job gate done")" "the log's own ^EXIT_CODE: line: due, whatever the code"
    rm -f "$log"; printf 'running\n' > "$log"; printf 'exit 0\n' > "$log.exit"
    assert_eq "due" "$(due "job gate done")" "the exit file alone (tmux-launch writes it after the line): due"
    assert_eq "no" "$(due "5h reset")" "5h reset: not due on an ordinary poll"
    assert_eq "due" "$(LEDGER_5H_FIRED=1 due "5h reset")" "due on the poll CARE_5H_RESET fires"
    assert_eq "no" "$(due "7d reset")" "7d reset: not due on an ordinary poll"
    assert_eq "due" "$(LEDGER_7D_FIRED="spare" due "7d reset")" "due on the poll any CARE_7D_RESET fires"
    assert_eq "due" "$(LEDGER_7D_FIRED="main spare" due "7d reset spare")" "7d reset <acct>: due when that account fired"
    assert_eq "no" "$(LEDGER_7D_FIRED="main" due "7d reset spare")" "not when another did"
}
run_test "due: job <name> done by the tmux-launch record (exit file or ^EXIT_CODE: line); 5h reset / 7d reset [acct] on the poll the reset event fires" test_due_jobs_and_resets

# ── through care.sh (afx care ledger …) ─────────────────────────────────────────
test_through_care_sh() {
    setup_env
    pending pending-care-2026-12-12.md present '- L-1 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/ccfg"; mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    RC=0; OUT=$(bash "$CARE_CMD" ledger list 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq "0" "$RC" "care.sh ledger list runs the ledger command (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$OUT" "L-1 open at" "with its output (out: $OUT)"
    assert_file_not_exists "$CARE_FILE" "and arms nothing"
    RC=0; OUT=$(bash "$CARE_CMD" ledger add "job g done" "read the log" "owner: go" 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq "0" "$RC" "care.sh ledger add writes (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$OUT" "CARE_LEDGER_ADDED L-2" "(out: $OUT)"
    RC=0; OUT=$(bash "$CARE_CMD" ledger nope 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq "2" "$RC" "a bad ledger subcommand is the ledger's exit 2, not care.sh's usage (out: $OUT)"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "ledger" "its usage names the ledger (err: $(cat "$TEST_TMPDIR/err"))"
    assert_file_not_exists "$CARE_FILE" "nothing armed on any path"
}
run_test "afx care ledger …: care.sh hands the ledger words to care-ledger.sh, exit code and output through, nothing armed" test_through_care_sh

suite_summary
