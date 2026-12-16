#!/usr/bin/env bash
# test-cc-contract-pty.sh — cc-contract.sh pty + setup/testbox/cc-contract/tui_probe.py (CFG-1542 S1): the content-anchor
# detection on the real rendered screens in setup/tests/fixtures/cc348/ and cc280/ (no binary needed), the pty verb's
# verdicts against a stub probe, and one live run per Claude Code candidate binary found under $CC_CANDIDATES_DIR
# (default ~/.cache/cfg-agent-fleet/cc-candidates/<version>/package/claude; SKIP with the reason when none is there).
source "$(dirname "$0")/test-helpers.sh"

CC="$REPO_ROOT/setup/scripts/cc-contract.sh"
PROBE="$REPO_ROOT/setup/testbox/cc-contract/tui_probe.py"
FX="$REPO_ROOT/setup/tests/fixtures"
CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-${REAL_HOME:-$HOME}/.cache}/cfg-agent-fleet/cc-candidates}"

run_cc() { RC=0; OUT=$(bash "$CC" "$@" 2>&1) || RC=$?; }
# scan <fixture> → ANCHORS (space-joined), MEMORY (space-joined memory file paths), RC
scan() {
    local json
    RC=0; json=$(python3 "$PROBE" --scan "$1" 2>&1) || RC=$?
    ANCHORS=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(d["anchors_seen"]))' 2>/dev/null || echo "<unparseable: $json>")
    MEMORY=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(d.get("memory_files") or []))' 2>/dev/null)
}
# assert_anchors <fixture> <expected anchors, space-joined, sorted as the probe prints them>
assert_anchors() {
    scan "$1"
    echo "    measured: $(basename "$(dirname "$1")")/$(basename "$1") → anchors='$ANCHORS'"
    assert_eq 0 "$RC" "scan exits 0"
    assert_eq "$2" "$ANCHORS" "anchors of $1"
}

test_trust_dialog_both_versions() {
    assert_anchors "$FX/cc348/trust.txt" "trust"
    assert_anchors "$FX/cc280/trust.txt" "trust"
}

test_nested_repo_trust_names_the_repository_variant_on_348() {
    assert_anchors "$FX/cc348/nested-trust.txt" "trust worktree"
    assert_anchors "$FX/cc280/nested-trust.txt" "trust"
}

test_mcp_server_dialog() {
    assert_anchors "$FX/cc348/mcp-server.txt" "mcp-server"
    assert_anchors "$FX/cc280/mcp-server.txt" "mcp-server"
}

test_external_imports_dialog() {
    assert_anchors "$FX/cc348/external-imports.txt" "external-imports"
    assert_anchors "$FX/cc280/external-imports.txt" "external-imports"
}

test_login_selector() {   # the selector replaces the input box: no `prompt` with it
    assert_anchors "$FX/cc348/login.txt" "login"
    assert_anchors "$FX/cc280/login.txt" "login"
}

test_theme_picker_is_the_onboarding_screen() {
    assert_anchors "$FX/cc348/theme.txt" "theme"
    assert_anchors "$FX/cc280/theme.txt" "theme"
}

test_prompt_reached_draws_no_dialog() {
    assert_anchors "$FX/cc348/prompt.txt" "prompt"
    assert_anchors "$FX/cc280/prompt.txt" "prompt"
}

test_context_all_lists_the_memory_files() {
    local f
    for f in "$FX/cc348/context.txt" "$FX/cc280/context.txt"; do
        scan "$f"
        echo "    measured: $f → anchors='$ANCHORS' memory='$MEMORY'"
        assert_eq "prompt" "$ANCHORS"
        assert_contains "$MEMORY" "~/.claude/CLAUDE.md: 12 tokens" "the imported global CLAUDE.md is listed"
        assert_contains "$MEMORY" "~/.cc-mirror/mclaude/config/CLAUDE.md: 16 tokens" "the config-dir CLAUDE.md that imports it"
        assert_contains "$MEMORY" "CLAUDE.local.md: 11 tokens" "the project's CLAUDE.local.md"
        assert_eq 4 "$(grep -o 'tokens' <<<"$MEMORY" | wc -l | tr -d ' ')" "four memory files: config-dir, global, project CLAUDE.md, CLAUDE.local.md"
    done
}

test_anchors_are_content_words_not_key_hints() {
    local s="$TEST_TMPDIR/hints.txt"
    printf 'Enter to confirm · Esc to cancel\nenter to confirm · esc to cancel\n↑/↓ to navigate · enter to select · esc to close\nesc to reject\n' > "$s"
    scan "$s"
    echo "    measured: anchors='$ANCHORS'"
    assert_eq 0 "$RC"
    assert_eq "" "$ANCHORS" "key hints alone anchor nothing (2.1.341 lower-cased them)"
}

test_scan_missing_file_exit_2() {
    RC=0; OUT=$(python3 "$PROBE" --scan "$TEST_TMPDIR/none.txt" 2>&1) || RC=$?
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "none.txt"
}

# A stub probe at $STUB: prints the JSON of $STUB_DIR/<scenario>.json (or garbage when STUB_GARBAGE=1), and a fake
# binary at $TEST_TMPDIR/claude. Sets the variables in the calling shell (no subshell).
make_stub() {
    STUB="$TEST_TMPDIR/stub_probe.py"
    cat > "$STUB" <<'PY'
import os, sys
scenario = sys.argv[2]
if os.environ.get("STUB_GARBAGE") == "1":
    print("not json at all"); sys.exit(0)
with open(os.path.join(os.environ["STUB_DIR"], scenario + ".json")) as f:
    sys.stdout.write(f.read())
PY
    export STUB_DIR="$TEST_TMPDIR/stub"; mkdir -p "$STUB_DIR"
    stub_json unseeded '["trust"]' 'null'
    stub_json seeded '["prompt"]' 'null'
    stub_json seeded-configdir-claudemd '["prompt"]' 'true' '["~/.cc-mirror/mclaude/config/CLAUDE.md: 15 tokens", "~/.claude/CLAUDE.md: 12 tokens"]'
    printf 'bin\n' > "$TEST_TMPDIR/claude"
}
# stub_json <scenario> <anchors json> <global_claudemd_loaded json> [memory_files json]
stub_json() {
    printf '{"scenario": "%s", "anchors_seen": %s, "settled": true, "alive": true, "exit_status": null, "global_claudemd_loaded": %s, "memory_files": %s, "import_dialog": false, "frames": ["x"], "screen": "x"}\n' \
        "$1" "$2" "$3" "${4:-null}" > "$STUB_DIR/$1.json"
}

test_pty_all_good() {
    make_stub
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "PTY_OK unseeded"
    assert_contains "$OUT" "PTY_OK seeded "
    assert_contains "$OUT" "PTY_OK seeded-configdir-claudemd"
    assert_contains "$OUT" "GLOBAL_CLAUDEMD loaded"
    assert_contains "$OUT" "IMPORT_DIALOG none"
    assert_contains "$OUT" "PTY_OK 3 scenarios"
    assert_not_contains "$OUT" "PTY_FAIL"
}

test_pty_oracle_lost_when_unseeded_shows_no_trust() {
    make_stub
    stub_json unseeded '["prompt"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST unseeded"
    assert_contains "$OUT" "prompt" "the anchors it did see are named"
    assert_not_contains "$OUT" "PTY_OK 3 scenarios"
}

test_pty_fail_names_scenario_and_anchor() {
    make_stub
    stub_json seeded '["mcp-server"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL seeded mcp-server"
    assert_contains "$OUT" "PTY_OK unseeded" "the other scenarios still run and report"
    assert_contains "$OUT" "PTY_OK seeded-configdir-claudemd"
    assert_contains "$OUT" "PTY_FAIL 1 of 3 scenarios"
}

test_pty_fail_when_global_claudemd_does_not_load() {
    make_stub
    stub_json seeded-configdir-claudemd '["prompt"]' 'false' '["~/.cc-mirror/mclaude/config/CLAUDE.md: 15 tokens"]'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL seeded-configdir-claudemd global-claudemd-not-loaded"
    assert_contains "$OUT" "GLOBAL_CLAUDEMD not-loaded"
}

test_pty_fail_when_no_prompt_and_no_dialog() {
    make_stub
    printf '{"scenario":"seeded","anchors_seen":["offline"],"settled":false,"alive":false,"exit_status":1,"global_claudemd_loaded":null,"memory_files":null,"import_dialog":false,"frames":["x"],"screen":"x"}\n' > "$STUB_DIR/seeded.json"
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL seeded exited 1"
}

test_pty_garbage_probe_exit_2() {
    make_stub
    RC=0; OUT=$(STUB_GARBAGE=1 bash "$CC" pty "$TEST_TMPDIR/claude" --probe "$STUB" 2>&1) || RC=$?
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 2 "$RC" "a probe that prints no JSON is a broken check, never a verdict"
    assert_not_contains "$OUT" "PTY_OK"
}

test_pty_missing_binary_exit_2() {
    run_cc pty "$TEST_TMPDIR/nope/claude"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "nope/claude"
}

# ── live: one run per candidate binary ──────────────────────────────────────────────────────────────────────────
live_binaries() { ls -d "$CANDIDATES"/*/package/claude 2>/dev/null || true; }

# The three gate scenarios on a real binary, plus the unseeded frame against the committed fixture (the fixture
# stays what the binary draws). LIVE_BIN is set by the caller.
test_live_pty() {
    local ver fxdir out
    ver=$(basename "$(dirname "$(dirname "$LIVE_BIN")")"); fxdir="$FX/cc${ver##*.}"
    run_cc pty "$LIVE_BIN"
    echo "    measured ($ver): rc=$RC"; printf '%s\n' "$OUT" | sed 's/^/      /'
    assert_eq 0 "$RC" "cc-contract.sh pty on $ver"
    assert_contains "$OUT" "PTY_OK unseeded"
    assert_contains "$OUT" "PTY_OK seeded "
    assert_contains "$OUT" "PTY_OK seeded-configdir-claudemd"
    assert_contains "$OUT" "GLOBAL_CLAUDEMD loaded"
    if [[ -f "$fxdir/trust.txt" ]]; then
        out=$(python3 "$PROBE" "$LIVE_BIN" unseeded --fixture-dir "$TEST_TMPDIR/fx" >/dev/null 2>&1; diff "$fxdir/trust.txt" "$TEST_TMPDIR/fx/trust.txt" 2>&1 || true)
        echo "    measured: fixture diff lines=$(printf '%s' "$out" | grep -c . || true)"
        assert_eq "" "$out" "the committed $fxdir/trust.txt is what $ver draws today"
    fi
}

suite_header "cc-contract.sh pty + tui_probe.py (CFG-1542 S1)"
run_test "fixtures: trust dialog, both versions" test_trust_dialog_both_versions
run_test "fixtures: nested-repo trust is trust (+worktree variant on 348)" test_nested_repo_trust_names_the_repository_variant_on_348
run_test "fixtures: MCP server dialog" test_mcp_server_dialog
run_test "fixtures: external imports dialog" test_external_imports_dialog
run_test "fixtures: login selector" test_login_selector
run_test "fixtures: theme picker" test_theme_picker_is_the_onboarding_screen
run_test "fixtures: prompt reached, no dialog" test_prompt_reached_draws_no_dialog
run_test "fixtures: /context all lists both memory files" test_context_all_lists_the_memory_files
run_test "anchors are content words, never key hints" test_anchors_are_content_words_not_key_hints
run_test "--scan of a missing file exits 2" test_scan_missing_file_exit_2
run_test "pty: all three scenarios pass → PTY_OK, exit 0" test_pty_all_good
run_test "pty: unseeded without trust → ORACLE_LOST, exit 1" test_pty_oracle_lost_when_unseeded_shows_no_trust
run_test "pty: a dialog on the seeded start → PTY_FAIL <scenario> <anchor>" test_pty_fail_names_scenario_and_anchor
run_test "pty: global CLAUDE.md not loaded → PTY_FAIL" test_pty_fail_when_global_claudemd_does_not_load
run_test "pty: binary exited → PTY_FAIL <scenario> exited <n>" test_pty_fail_when_no_prompt_and_no_dialog
run_test "pty: probe prints no JSON → exit 2" test_pty_garbage_probe_exit_2
run_test "pty: missing binary → exit 2" test_pty_missing_binary_exit_2
LIVE_FOUND=0
for LIVE_BIN in $(live_binaries); do
    LIVE_FOUND=1
    run_test "live: cc-contract.sh pty on $(basename "$(dirname "$(dirname "$LIVE_BIN")")")" test_live_pty
done
[[ $LIVE_FOUND -eq 1 ]] || skip_test "live: cc-contract.sh pty on a candidate binary" "no binary under $CANDIDATES/*/package/claude (set CC_CANDIDATES_DIR)"
suite_summary
