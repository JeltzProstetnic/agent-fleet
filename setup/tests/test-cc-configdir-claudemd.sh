#!/usr/bin/env bash
# test-cc-configdir-claudemd.sh — setup/scripts/cc-configdir-claudemd.sh (CFG-1545): the config-dir CLAUDE.md that
# keeps ~/.claude/CLAUDE.md loading on Claude Code >= 2.1.347 when CLAUDE_CONFIG_DIR is set. Unit tests of ensure /
# check / retract (the rollback below 2.1.347: only the file ensure wrote is moved, to a dated backup) / installed-version
# on sandboxed dirs, the tui_probe.py --seed-cmd plumbing against a fake binary, and one
# LIVE run per candidate binary >= 2.1.347 under $CC_CANDIDATES_DIR (default ~/.cache/cfg-agent-fleet/cc-candidates/
# <version>/package/claude; SKIP with the reason when none is there): the real binary, a config dir written by
# `ensure` (never a hand-written file), /context all must list ~/.claude/CLAUDE.md and no imports dialog may draw.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-cc-install-fixture.sh"

LIB="$REPO_ROOT/setup/scripts/cc-configdir-claudemd.sh"
PROBE="$REPO_ROOT/setup/testbox/cc-contract/tui_probe.py"
CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-${REAL_HOME:-$HOME}/.cache}/cfg-agent-fleet/cc-candidates}"
IMPORT_LINE='@~/.claude/CLAUDE.md'

run_lib() { RC=0; OUT=$(bash "$LIB" "$@" 2>&1) || RC=$?; }
# A config dir and a global dir under the sandboxed HOME (the global is what ~/.claude is on a fleet machine).
mk_dirs() { CFG="$HOME/.cc-mirror/mclaude/config"; GLOBAL="$HOME/.claude"; mkdir -p "$CFG" "$GLOBAL"; printf '# global\n' > "$GLOBAL/CLAUDE.md"; }
import_lines() { grep -c -x -F "$IMPORT_LINE" "$1" 2>/dev/null || true; }

# ── ensure ─────────────────────────────────────────────────────────────────────────────────────────────────────
test_ensure_below_347_writes_nothing() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.346
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED" "an older version reads ~/.claude/CLAUDE.md itself"
    assert_contains "$OUT" "2.1.346" "the version is named"
    assert_file_not_exists "$CFG/CLAUDE.md" "nothing may be written below 2.1.347 (2.1.280 double-load is unmeasured)"
    [[ ! -e "$CFG/rules" ]] || { echo "    rules symlink created below 2.1.347" >&2; return 1; }
}

test_ensure_at_347_writes_the_import_file() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.347
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "WRITTEN" "ensure says what it did"
    assert_file_exists "$CFG/CLAUDE.md"
    echo "    measured file: $(tr '\n' '|' < "$CFG/CLAUDE.md")"
    assert_eq 1 "$(import_lines "$CFG/CLAUDE.md")" "exactly one import line"
    assert_eq 2 "$(wc -l < "$CFG/CLAUDE.md" | tr -d ' ')" "one comment header line + the import line, nothing else"
    assert_eq "<!--" "$(head -c 4 "$CFG/CLAUDE.md")" "the header is an HTML comment"
    assert_contains "$(head -1 "$CFG/CLAUDE.md")" "-->" "the comment closes on its own line"
    assert_eq "$IMPORT_LINE" "$(tail -1 "$CFG/CLAUDE.md")" "the import line is the last line, verbatim"
}

test_ensure_is_idempotent() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    local before; before=$(cat "$CFG/CLAUDE.md")
    run_lib ensure "$CFG" 2.1.348
    echo "    measured second run: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_eq "$before" "$(cat "$CFG/CLAUDE.md")" "the file is unchanged by a second ensure"
    assert_eq 0 "$(ls "$CFG"/CLAUDE.md.bak-* 2>/dev/null | wc -l | tr -d ' ')" "no backup of an identical file"
    assert_not_contains "$OUT" "WRITTEN" "a second run does not claim to have written"
}

test_ensure_skips_when_config_dir_is_the_global_dir() {   # the office: config dir is a symlink to ~/.claude
    mk_dirs
    rmdir "$CFG"; ln -s "$GLOBAL" "$CFG"
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
    assert_eq "# global" "$(cat "$GLOBAL/CLAUDE.md")" "the global CLAUDE.md itself is untouched"
    assert_eq 0 "$(ls "$GLOBAL"/CLAUDE.md.bak-* 2>/dev/null | wc -l | tr -d ' ')" "no backup, nothing was replaced"
    [[ ! -e "$GLOBAL/rules" ]] || { echo "    a rules link appeared inside ~/.claude" >&2; return 1; }
}

test_ensure_backs_up_a_different_file() {
    mk_dirs
    printf '# something else\n' > "$CFG/CLAUDE.md"
    run_lib ensure "$CFG" 2.1.348
    local bak; bak=$(ls "$CFG"/CLAUDE.md.bak-* 2>/dev/null | head -1 || true)
    echo "    measured: rc=$RC; backup=${bak:-<none>}; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    [[ -n "$bak" ]] || { echo "    no dated backup of the replaced file" >&2; return 1; }
    assert_eq "# something else" "$(cat "$bak")" "the backup holds the previous content"
    assert_contains "$OUT" "$bak" "the backup path is named"
    assert_eq 1 "$(import_lines "$CFG/CLAUDE.md")" "the new file imports the global"
    [[ "$bak" =~ CLAUDE\.md\.bak-[0-9]{8}-[0-9]{6}$ ]] || { echo "    backup name is not dated: $bak" >&2; return 1; }
}

test_ensure_backs_up_a_symlinked_file() {   # the research note's alternative (a symlink) is replaced, not followed
    mk_dirs
    ln -s "$GLOBAL/CLAUDE.md" "$CFG/CLAUDE.md"
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    [[ ! -L "$CFG/CLAUDE.md" ]] || { echo "    the config-dir CLAUDE.md is still a symlink" >&2; return 1; }
    assert_eq 1 "$(import_lines "$CFG/CLAUDE.md")"
    assert_eq "# global" "$(cat "$GLOBAL/CLAUDE.md")" "the symlink target was not overwritten"
}

test_ensure_leaves_a_file_that_already_imports() {
    mk_dirs
    printf '# mine\n\n%s\n\n# more of mine\n' "$IMPORT_LINE" > "$CFG/CLAUDE.md"
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_eq "# more of mine" "$(tail -1 "$CFG/CLAUDE.md")" "a file that already imports the global is left as it is"
    assert_eq 0 "$(ls "$CFG"/CLAUDE.md.bak-* 2>/dev/null | wc -l | tr -d ' ')" "no backup when nothing is replaced"
}

test_ensure_links_rules_when_the_global_has_them() {
    mk_dirs
    mkdir -p "$GLOBAL/rules"; printf 'rule\n' > "$GLOBAL/rules/a.md"
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; rules -> $(readlink "$CFG/rules" 2>/dev/null || echo '<not a symlink>')"
    assert_eq 0 "$RC"
    [[ -L "$CFG/rules" ]] || { echo "    \$CLAUDE_CONFIG_DIR/rules is not a symlink" >&2; return 1; }
    assert_eq "$(readlink -f "$GLOBAL/rules")" "$(readlink -f "$CFG/rules")" "rules resolves to ~/.claude/rules"
    assert_eq "rule" "$(cat "$CFG/rules/a.md")"
    run_lib ensure "$CFG" 2.1.348
    assert_eq 0 "$RC" "a second ensure with the link in place succeeds"
    [[ -L "$CFG/rules" ]] || { echo "    the link vanished on the second run" >&2; return 1; }
}

test_ensure_links_no_rules_without_a_global_rules_dir() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | grep -i rules || echo '<no rules line>')"
    assert_eq 0 "$RC"
    [[ ! -e "$CFG/rules" && ! -L "$CFG/rules" ]] || { echo "    a rules link was created with no ~/.claude/rules" >&2; return 1; }
}

test_ensure_leaves_a_real_rules_dir_alone() {
    mk_dirs
    mkdir -p "$GLOBAL/rules" "$CFG/rules"; printf 'theirs\n' > "$CFG/rules/x.md"
    run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | grep -i rules || echo '<no rules line>')"
    assert_eq 0 "$RC"
    [[ ! -L "$CFG/rules" ]] || { echo "    a real rules directory was replaced by a symlink" >&2; return 1; }
    assert_eq "theirs" "$(cat "$CFG/rules/x.md")" "its content survives"
    assert_contains "$OUT" "rules" "ensure says the rules dir was left alone"
}

test_ensure_creates_a_missing_config_dir() {
    mk_dirs; rmdir "$CFG"
    run_lib ensure "$CFG" 2.1.348
    assert_eq 0 "$RC"
    assert_eq 1 "$(import_lines "$CFG/CLAUDE.md")"
}

# ── check ──────────────────────────────────────────────────────────────────────────────────────────────────────
test_check_missing_when_absent_on_347() {
    mk_dirs
    run_lib check "$CFG" 2.1.347
    echo "    measured: rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "MISSING"
    assert_contains "$OUT" "afx cc-configdir-claudemd ensure $CFG 2.1.347" "the fix is named with its arguments"
    assert_file_not_exists "$CFG/CLAUDE.md" "check never writes"
}

test_check_missing_when_the_file_does_not_import() {
    mk_dirs
    printf '# not an import\n' > "$CFG/CLAUDE.md"
    run_lib check "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "MISSING"
    assert_contains "$OUT" "import" "the reason says the file does not import the global"
    assert_eq "# not an import" "$(cat "$CFG/CLAUDE.md")" "check never writes"
}

test_check_ok_after_ensure() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    run_lib check "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_eq "OK" "${OUT%%:*}" "the first word is OK"
}

test_check_ok_for_an_absolute_import() {   # tui_probe's fixtures import by absolute path; that counts too
    mk_dirs
    printf '@%s/CLAUDE.md\n' "$GLOBAL" > "$CFG/CLAUDE.md"
    run_lib check "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
}

test_check_not_needed_below_347_even_without_the_file() {
    mk_dirs
    run_lib check "$CFG" 2.1.280
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
}

test_check_not_needed_when_config_dir_is_the_global_dir() {
    mk_dirs
    rmdir "$CFG"; ln -s "$GLOBAL" "$CFG"
    run_lib check "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
}

test_check_reports_unlinked_rules_in_the_ok_line() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348          # no ~/.claude/rules yet → nothing linked
    mkdir -p "$GLOBAL/rules"
    run_lib check "$CFG" 2.1.348
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC" "the import file is what MISSING is about; rules are reported, not failed"
    assert_contains "$OUT" "rules" "the OK line says where the rules stand"
    assert_contains "$OUT" "not linked" "…and that they are not linked"
}

# ── retract: a rollback below 2.1.347 undoes what ensure wrote, and only that ───────────────────────────────
n_baks() { ls "$1"/CLAUDE.md.bak-* 2>/dev/null | wc -l | tr -d ' '; }

test_retract_moves_the_file_ensure_wrote_and_its_rules_link() {
    mk_dirs
    mkdir -p "$GLOBAL/rules"
    run_lib ensure "$CFG" 2.1.348
    local before; before=$(cat "$CFG/CLAUDE.md")
    run_lib retract "$CFG" 2.1.280
    local bak; bak=$(ls "$CFG"/CLAUDE.md.bak-* 2>/dev/null | head -1 || true)
    echo "    measured: rc=$RC; backup=${bak:-<none>}; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-220)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "RETRACTED" "retract says what it did"
    assert_contains "$OUT" "2.1.280" "the version is named"
    assert_file_not_exists "$CFG/CLAUDE.md" "the import file is gone on 2.1.280 (double-load unmeasured there)"
    [[ -n "$bak" ]] || { echo "    no dated backup of the retracted file" >&2; return 1; }
    [[ "$bak" =~ CLAUDE\.md\.bak-[0-9]{8}-[0-9]{6}$ ]] || { echo "    backup name is not dated: $bak" >&2; return 1; }
    assert_eq "$before" "$(cat "$bak")" "the backup holds exactly what ensure wrote"
    assert_contains "$OUT" "$bak" "the backup path is named"
    [[ ! -e "$CFG/rules" && ! -L "$CFG/rules" ]] || { echo "    the rules symlink ensure made is still there" >&2; return 1; }
    [[ -d "$GLOBAL/rules" ]] || { echo "    the global rules directory itself vanished" >&2; return 1; }
}

test_retract_leaves_a_hand_edited_file_alone_with_a_warning() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    printf '# mine\n' >> "$CFG/CLAUDE.md"           # one added line: no longer the file ensure wrote
    local before; before=$(cat "$CFG/CLAUDE.md")
    run_lib retract "$CFG" 2.1.280
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-260)"
    assert_eq 0 "$RC"
    assert_eq "$before" "$(cat "$CFG/CLAUDE.md")" "a file with any other content is never touched"
    assert_eq 0 "$(n_baks "$CFG")" "no backup of a file that is not ours"
    assert_contains "$OUT" "NOT_NEEDED" "retract did nothing"
    assert_contains "$OUT" "WARNING" "…but warns"
    assert_contains "$OUT" "$CFG/CLAUDE.md" "…naming the file"
    assert_not_contains "$OUT" "RETRACTED"
}

test_retract_touches_no_rules_entry_it_did_not_make() {
    mk_dirs
    mkdir -p "$GLOBAL/rules" "$HOME/elsewhere"
    run_lib ensure "$CFG" 2.1.348
    rm "$CFG/rules"; mkdir -p "$CFG/rules"; printf 'theirs\n' > "$CFG/rules/x.md"   # a real dir in place of the link
    run_lib retract "$CFG" 2.1.280
    echo "    measured (real dir): rc=$RC; $(printf '%s' "$OUT" | grep -i rules | tr '\n' ';' | cut -c1-200)"
    assert_eq 0 "$RC"; assert_contains "$OUT" "RETRACTED"
    assert_eq "theirs" "$(cat "$CFG/rules/x.md")" "a real rules directory survives"
    rm -rf "$CFG/rules"
    run_lib ensure "$CFG" 2.1.348
    ln -sfn "$HOME/elsewhere" "$CFG/rules"                                          # somebody re-pointed the link
    run_lib retract "$CFG" 2.1.280
    echo "    measured (foreign link): rc=$RC; rules -> $(readlink "$CFG/rules" 2>/dev/null || echo '<gone>')"
    assert_eq 0 "$RC"; assert_contains "$OUT" "RETRACTED"
    assert_eq "$HOME/elsewhere" "$(readlink "$CFG/rules" 2>/dev/null)" "a rules link not made by ensure is left alone"
}

test_retract_not_needed_at_or_above_347() {
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    local before; before=$(cat "$CFG/CLAUDE.md")
    run_lib retract "$CFG" 2.1.347
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
    assert_eq "$before" "$(cat "$CFG/CLAUDE.md")" "the import file stays — this version needs it"
    assert_eq 0 "$(n_baks "$CFG")" "no backup, nothing was moved"
}

test_retract_not_needed_when_config_dir_is_the_global_dir() {   # the office: the guard fires BEFORE any content check
    mk_dirs
    run_lib ensure "$CFG" 2.1.348
    local ours; ours=$(cat "$CFG/CLAUDE.md")
    rm -rf "$CFG"; ln -s "$GLOBAL" "$CFG"; printf '%s\n' "$ours" > "$GLOBAL/CLAUDE.md"
    run_lib retract "$CFG" 2.1.280
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
    assert_eq "$ours" "$(cat "$GLOBAL/CLAUDE.md")" "the global dir's own CLAUDE.md is never moved, whatever it holds"
    assert_eq 0 "$(n_baks "$GLOBAL")" "no backup inside the global dir"
}

test_retract_absent_file_is_not_needed() {
    mk_dirs
    run_lib retract "$CFG" 2.1.280
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "NOT_NEEDED"
    assert_file_not_exists "$CFG/CLAUDE.md" "retract creates nothing"
    assert_eq 0 "$(n_baks "$CFG")"
}

test_retract_then_ensure_round_trip() {   # rollback, then the next update to >= 2.1.347: the import comes back
    mk_dirs
    run_lib ensure "$CFG" 2.1.348; run_lib retract "$CFG" 2.1.280; run_lib ensure "$CFG" 2.1.348
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-160)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "WRITTEN"
    assert_eq 1 "$(import_lines "$CFG/CLAUDE.md")"
    assert_eq 1 "$(n_baks "$CFG")" "exactly the one backup retract made"
}

# ── usage + installed-version ─────────────────────────────────────────────────────────────────────────────────
test_usage_errors_exit_2() {
    mk_dirs
    run_lib ensure "$CFG" latest;      echo "    measured: version 'latest' rc=$RC"; assert_eq 2 "$RC"
    run_lib ensure "$CFG";             echo "    measured: no version rc=$RC";      assert_eq 2 "$RC"
    run_lib retract "$CFG" latest;     echo "    measured: retract 'latest' rc=$RC"; assert_eq 2 "$RC"
    run_lib retract "$CFG";            echo "    measured: retract, no version rc=$RC"; assert_eq 2 "$RC"
    run_lib frobnicate "$CFG" 2.1.348; echo "    measured: bad verb rc=$RC";        assert_eq 2 "$RC"
    assert_file_not_exists "$CFG/CLAUDE.md"
}

test_installed_version_npm_layout() {
    make_cc_mirror_fixture "$HOME/.cc-mirror/mclaude" "$HOME/.local/bin/mclaude" 2.1.348 "^2.1.348" false
    run_lib installed-version "$HOME/.cc-mirror/mclaude"
    echo "    measured: rc=$RC out=$OUT"
    assert_eq 0 "$RC"; assert_eq "2.1.348" "$OUT"
}

test_installed_version_native_layout() {
    make_cc_mirror_fixture "$HOME/.cc-mirror/mclaude" "$HOME/.local/bin/mclaude" 2.1.280 "" false native
    run_lib installed-version "$HOME/.cc-mirror/mclaude"
    echo "    measured: rc=$RC out=$OUT"
    assert_eq 0 "$RC"; assert_eq "2.1.280" "$OUT"
}

test_installed_version_unknown_is_empty_and_nonzero() {
    mkdir -p "$HOME/.cc-mirror/mclaude"
    run_lib installed-version "$HOME/.cc-mirror/mclaude"
    echo "    measured: rc=$RC out='$OUT'"
    assert_eq 1 "$RC"; assert_eq "" "$OUT"
}

# ── tui_probe.py --seed-cmd: the config dir the probe launches with comes from ensure ─────────────────────────
# A fake binary prints the config-dir CLAUDE.md it was given and exits; the probe's screen shows it.
test_probe_seed_cmd_replaces_the_hand_written_file() {
    local fake="$TEST_TMPDIR/claude" json
    printf '#!/bin/sh\nprintf "CFGDIR=%%s\\n" "$CLAUDE_CONFIG_DIR"\ncat "$CLAUDE_CONFIG_DIR/CLAUDE.md"\nls -l "$HOME/.claude/CLAUDE.md" >/dev/null && echo GLOBAL_PRESENT\n' > "$fake"
    chmod +x "$fake"
    RC=0; json=$(python3 "$PROBE" "$fake" seeded-configdir-claudemd --timeout 10 --quiet 1 \
        --seed-cmd "bash '$LIB' ensure \"\$CLAUDE_CONFIG_DIR\" 2.1.348" 2>&1) || RC=$?
    local screen seed_out
    screen=$(printf '%s' "$json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["screen"])' 2>/dev/null || echo "<unparseable: ${json:0:300}>")
    seed_out=$(printf '%s' "$json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("seed_cmd_output",""))' 2>/dev/null)
    echo "    measured: rc=$RC; seed_cmd_output=$(printf '%s' "$seed_out" | tr '\n' ';' | cut -c1-120)"
    echo "    measured screen: $(printf '%s' "$screen" | tr '\n' '|' | cut -c1-240)"
    assert_eq 0 "$RC"
    assert_contains "$seed_out" "WRITTEN" "ensure ran and wrote the file"
    assert_contains "$screen" "$IMPORT_LINE" "the binary saw the import line ensure wrote"
    assert_contains "$screen" "<!--" "…with ensure's comment header, not the probe's bare line"
    assert_contains "$screen" "GLOBAL_PRESENT" "the probe still seeds the global CLAUDE.md the import points at"
    assert_not_contains "$screen" "@/" "the probe's own absolute-path import (@<home>/.claude/CLAUDE.md) is gone"
}

# ── live: the real binary, the config dir written by ensure ──────────────────────────────────────────────────
ver_ge_347() { [[ "$(printf '%s\n%s\n' "$1" 2.1.347 | sort -V | head -1)" == "2.1.347" ]]; }
live_binaries() { ls -d "$CANDIDATES"/*/package/claude 2>/dev/null || true; }

test_live_ensure_then_context_all() {   # LIVE_BIN set by the caller
    local ver json field
    ver=$(basename "$(dirname "$(dirname "$LIVE_BIN")")")
    RC=0; json=$(python3 "$PROBE" "$LIVE_BIN" seeded-configdir-claudemd \
        --seed-cmd "bash '$LIB' ensure \"\$CLAUDE_CONFIG_DIR\" $ver" 2>/dev/null) || RC=$?
    field() { printf '%s' "$json" | python3 -c 'import json,sys; v=json.load(sys.stdin).get(sys.argv[1]); print(" ".join(v) if isinstance(v,list) else "" if v is None else str(v).lower() if isinstance(v,bool) else v)' "$1" 2>/dev/null; }
    echo "    measured ($ver): probe rc=$RC alive=$(field alive) settled=$(field settled) anchors='$(field anchors_seen)'"
    echo "    measured ($ver): seed_cmd: $(field seed_cmd_output | tr '\n' ';' | cut -c1-160)"
    echo "    measured ($ver): import_dialog=$(field import_dialog) global_claudemd_loaded=$(field global_claudemd_loaded)"
    echo "    measured ($ver): memory files: $(field memory_files)"
    assert_eq 0 "$RC" "the probe ran"
    assert_contains "$(field seed_cmd_output)" "WRITTEN" "the config dir came from ensure, not a hand-written file"
    assert_eq "true" "$(field alive)" "the binary is still running at the prompt"
    assert_contains "$(field anchors_seen)" "prompt" "the prompt was reached"
    assert_eq "false" "$(field import_dialog)" "IMPORT_DIALOG none"
    assert_eq "true" "$(field global_claudemd_loaded)" "GLOBAL_CLAUDEMD loaded: /context all lists ~/.claude/CLAUDE.md"
}

suite_header "cc-configdir-claudemd.sh (CFG-1545)"
run_test "ensure below 2.1.347 writes nothing and says so" test_ensure_below_347_writes_nothing
run_test "ensure at 2.1.347 writes comment header + the import line" test_ensure_at_347_writes_the_import_file
run_test "ensure is idempotent (no change, no backup on a second run)" test_ensure_is_idempotent
run_test "ensure: config dir symlinked to ~/.claude (office) → NOT_NEEDED, nothing touched" test_ensure_skips_when_config_dir_is_the_global_dir
run_test "ensure: a different existing file is backed up with a date" test_ensure_backs_up_a_different_file
run_test "ensure: a symlinked CLAUDE.md is replaced, its target untouched" test_ensure_backs_up_a_symlinked_file
run_test "ensure: a file that already imports the global is left alone" test_ensure_leaves_a_file_that_already_imports
run_test "ensure: rules symlink when ~/.claude/rules exists (idempotent)" test_ensure_links_rules_when_the_global_has_them
run_test "ensure: no rules symlink without ~/.claude/rules" test_ensure_links_no_rules_without_a_global_rules_dir
run_test "ensure: a real rules directory in the config dir is left alone" test_ensure_leaves_a_real_rules_dir_alone
run_test "ensure: creates a missing config dir" test_ensure_creates_a_missing_config_dir
run_test "check: MISSING (exit 1) when absent on >= 2.1.347, fix named" test_check_missing_when_absent_on_347
run_test "check: MISSING when the file does not import the global" test_check_missing_when_the_file_does_not_import
run_test "check: OK after ensure" test_check_ok_after_ensure
run_test "check: OK for an absolute-path import" test_check_ok_for_an_absolute_import
run_test "check: NOT_NEEDED below 2.1.347" test_check_not_needed_below_347_even_without_the_file
run_test "check: NOT_NEEDED when the config dir is ~/.claude" test_check_not_needed_when_config_dir_is_the_global_dir
run_test "check: unlinked rules are reported in the OK line" test_check_reports_unlinked_rules_in_the_ok_line
run_test "retract below 2.1.347: the file ensure wrote → dated backup, its rules link removed" test_retract_moves_the_file_ensure_wrote_and_its_rules_link
run_test "retract: a hand-edited file is left alone, WARNING names it" test_retract_leaves_a_hand_edited_file_alone_with_a_warning
run_test "retract: a real rules dir or a re-pointed link is left alone" test_retract_touches_no_rules_entry_it_did_not_make
run_test "retract: NOT_NEEDED at or above 2.1.347, file untouched" test_retract_not_needed_at_or_above_347
run_test "retract: NOT_NEEDED when the config dir is ~/.claude (office), whatever it holds" test_retract_not_needed_when_config_dir_is_the_global_dir
run_test "retract: NOT_NEEDED when the file is absent" test_retract_absent_file_is_not_needed
run_test "retract then ensure: the import comes back with one backup" test_retract_then_ensure_round_trip
run_test "usage errors exit 2 and write nothing" test_usage_errors_exit_2
run_test "installed-version: npm layout from package.json" test_installed_version_npm_layout
run_test "installed-version: native layout from the binary" test_installed_version_native_layout
run_test "installed-version: unknown → empty, exit 1" test_installed_version_unknown_is_empty_and_nonzero
run_test "tui_probe --seed-cmd: the launched config dir comes from ensure" test_probe_seed_cmd_replaces_the_hand_written_file
LIVE_FOUND=0
for LIVE_BIN in $(live_binaries); do
    _v=$(basename "$(dirname "$(dirname "$LIVE_BIN")")")
    ver_ge_347 "$_v" || { skip_test "live: ensure + /context all on $_v" "below 2.1.347 — ensure refuses by design"; continue; }
    LIVE_FOUND=1
    run_test "live: ensure-written config dir, real $_v, /context all lists the global, no imports dialog" test_live_ensure_then_context_all
done
[[ $LIVE_FOUND -eq 1 ]] || skip_test "live: ensure + /context all on a >= 2.1.347 binary" "no binary >= 2.1.347 under $CANDIDATES/*/package/claude (set CC_CANDIDATES_DIR)"
suite_summary
