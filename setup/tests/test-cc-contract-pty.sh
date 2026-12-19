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
# scan <fixture> → ANCHORS (space-joined), MEMORY (space-joined memory file paths), MODE (the footer's permission mode
# in settings vocabulary, empty when no mode row is drawn), RC
scan() {
    local json
    RC=0; json=$(python3 "$PROBE" --scan "$1" 2>&1) || RC=$?
    ANCHORS=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(d["anchors_seen"]))' 2>/dev/null || echo "<unparseable: $json>")
    MEMORY=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(d.get("memory_files") or []))' 2>/dev/null)
    MODE=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("permission_mode") or "")' 2>/dev/null)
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

# CFG-1542 S5a: a linked git worktree (af's ~/.afleet-worktrees layout) whose MAIN checkout is untrusted draws trust —
# 2.1.348 the repository variant, 2.1.280 the plain one; the same worktree with the main's MCP approval missing draws
# the MCP dialog. These are the positive controls of the inheritance the gate scenarios below rely on.
test_worktree_trust_fixture_is_the_repository_variant_on_348() {
    assert_anchors "$FX/cc348/worktree-trust.txt" "trust worktree"
    assert_anchors "$FX/cc280/worktree-trust.txt" "trust"
}

test_worktree_mcp_fixture() {
    assert_anchors "$FX/cc348/worktree-mcp-server.txt" "mcp-server"
    assert_anchors "$FX/cc280/worktree-mcp-server.txt" "mcp-server"
}

# The probe's worktree layouts, without a binary: the project is a linked worktree of a seeded MAIN (its .git is a
# file naming the main's gitdir); the worktree path itself has no .claude.json entry and no settings.local.json;
# worktree-untrusted leaves the main untrusted; worktree-mcp-unapproved leaves the main without the MCP approval;
# worktree-nested puts the worktree under <main>/.claude/worktrees/ (Claude Code's own EnterWorktree layout).
test_probe_seeds_worktree_layouts() {
    local out
    out=$(python3 - "$PROBE" "$TEST_TMPDIR" <<'PY' 2>&1
import importlib.util, json, os, subprocess, sys
spec = importlib.util.spec_from_file_location("tui", sys.argv[1]); tui = importlib.util.module_from_spec(spec); spec.loader.exec_module(tui)
for scenario in ("worktree", "worktree-nested", "worktree-untrusted", "worktree-mcp-unapproved"):
    base = os.path.join(sys.argv[2], scenario); os.makedirs(base)
    home, cfg, wt = tui.seed(base, scenario, tui.TEMPLATE)
    main = os.path.join(base, "proj")
    user = json.load(open(os.path.join(cfg, ".claude.json")))
    gitfile = open(os.path.join(wt, ".git")).read().strip()
    common = subprocess.run(["git", "-C", wt, "rev-parse", "--git-common-dir"], capture_output=True, text=True).stdout.strip()
    print(scenario, "wt_under_home" if wt.startswith(home) else "wt_in_main" if wt.startswith(main + "/.claude/worktrees/") else "wt_elsewhere:" + wt,
          "linked" if gitfile.startswith("gitdir: ") and os.path.realpath(common) == os.path.realpath(os.path.join(main, ".git")) else "not-linked:" + gitfile,
          "main_trusted" if user["projects"].get(main, {}).get("hasTrustDialogAccepted") else "main_untrusted",
          "wt_entry" if wt in user["projects"] else "no_wt_entry",
          "main_slj" if os.path.exists(os.path.join(main, ".claude", "settings.local.json")) else "no_main_slj",
          "wt_slj" if os.path.exists(os.path.join(wt, ".claude", "settings.local.json")) else "no_wt_slj",
          "mcp_json" if os.path.exists(os.path.join(wt, ".mcp.json")) else "no_mcp_json")
PY
) || true
    echo "    measured:"; printf '%s\n' "$out" | sed 's/^/      /'
    assert_contains "$out" "worktree wt_under_home linked main_trusted no_wt_entry main_slj no_wt_slj mcp_json"
    assert_contains "$out" "worktree-nested wt_in_main linked main_trusted no_wt_entry main_slj no_wt_slj mcp_json"
    assert_contains "$out" "worktree-untrusted wt_under_home linked main_untrusted no_wt_entry main_slj no_wt_slj mcp_json"
    assert_contains "$out" "worktree-mcp-unapproved wt_under_home linked main_trusted no_wt_entry no_main_slj no_wt_slj mcp_json"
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

# CFG-1542 S5b (MG Q-1542-12 "Fleet setting wins"): the footer names the permission mode a session started in. With no
# mode configured 2.1.348 starts in auto ("auto mode on"), 2.1.280 in manual ("manual mode on"); the probe reports it in
# settings vocabulary (manual = `default`). Measured 2026-12-16.
test_footer_mode_of_the_unconfigured_start() {
    scan "$FX/cc348/prompt.txt"; echo "    measured: cc348/prompt.txt → mode='$MODE'"
    assert_eq "auto" "$MODE" "2.1.348 starts in auto when no mode is configured"
    scan "$FX/cc280/prompt.txt"; echo "    measured: cc280/prompt.txt → mode='$MODE'"
    assert_eq "default" "$MODE" "2.1.280 starts in manual when no mode is configured"
}

# With `permissions.defaultMode: "default"` in the user settings (and the one-time nudge pre-answered, see below) BOTH
# binaries start in manual mode — the fleet's setting, not 2.1.348's auto default, decides.
test_mode_default_fixture_is_manual_on_both() {
    local f
    for f in "$FX/cc348/mode-default.txt" "$FX/cc280/mode-default.txt"; do
        scan "$f"; echo "    measured: $(basename "$(dirname "$f")")/mode-default.txt → anchors='$ANCHORS' mode='$MODE'"
        assert_eq "prompt" "$ANCHORS" "prompt reached, no dialog"
        assert_eq "default" "$MODE" "the footer reads manual mode on"
    done
}

# 2.1.348 draws a one-time selector when the user settings hold a NON-auto defaultMode and `.claude.json` lacks
# `hasSeenAutoDefaultNudge`: "Make auto mode your default permission mode?" — a dialog, anchored by content words.
test_auto_nudge_fixture() {
    assert_anchors "$FX/cc348/auto-nudge.txt" "auto-nudge"
    assert_eq "" "$MODE" "the selector replaces the footer: no mode row"
}

# CFG-1596: 2.1.348's (and, behind the same remote flag, 2.1.280's) auto-mode environment offer, drawn after a turn.
test_env_onboarding_fixture() {
    assert_anchors "$FX/cc348/env-onboarding.txt" "env-onboarding prompt"
    assert_anchors "$FX/cc280/env-onboarding.txt" "env-onboarding prompt"
}

# The probe's env-onboarding layouts, without a binary: eligibility seeded as the binary needs it (numStartups >= 5, the
# entry warning seen, 5 classifier denials, the remote flag through the GrowthBook disk cache), auto mode, a trusted
# project; the gate carries the "Don't show again" answer unless --seed-cmd provides it (own_seed=False).
test_probe_seeds_env_onboarding_layouts() {
    local out
    out=$(python3 - "$PROBE" "$TEST_TMPDIR" <<'PY' 2>&1
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("tui", sys.argv[1]); tui = importlib.util.module_from_spec(spec); spec.loader.exec_module(tui)
for scenario, own in (("dialog-env-onboarding", True), ("env-onboarding", True), ("env-onboarding", False)):
    base = os.path.join(sys.argv[2], "%s-%s" % (scenario, own)); os.makedirs(base)
    home, cfg, proj = tui.seed(base, scenario, tui.TEMPLATE, own_seed=own)
    u = json.load(open(os.path.join(cfg, ".claude.json"))); s = json.load(open(os.path.join(cfg, ".claude.json").replace(".claude.json", "settings.json")))
    env = tui.offer_env("http://127.0.0.1:1")
    print(scenario, own, u["numStartups"] >= 5, u["hasSeenAutoModeEntryWarning"], u["autoModeEnvSetup"].get("denials"),
          u["autoModeEnvSetup"].get("dismissed"), u["cachedGrowthBookFeatures"]["tengu_auto_mode_config"]["envOnboarding"],
          s["permissions"]["defaultMode"], u["projects"][proj]["hasTrustDialogAccepted"],
          env["CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF"], env["ANTHROPIC_BASE_URL"], env["NO_PROXY"])
PY
)
    echo "    measured: $(printf '%s' "$out" | tr '\n' ';')"
    assert_contains "$out" "dialog-env-onboarding True True True 5 None True auto True 1 http://127.0.0.1:1 127.0.0.1,localhost"
    assert_contains "$out" "env-onboarding True True True 5 True True auto True 1"
    assert_contains "$out" "env-onboarding False True True 5 None True auto True 1"
}

test_mode_row_wordings_both_binaries() {   # the footer rows captured 2026-12-16, mapped to settings vocabulary
    local s="$TEST_TMPDIR/modes.txt" want got row
    while IFS='|' read -r row want; do
        printf '%s\n' "$row" > "$s"; scan "$s"
        echo "    measured: '$row' → mode='$MODE'"
        assert_eq "$want" "$MODE" "mode of '$row'"
    done <<'ROWS'
  ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents|auto
  ⏵⏵ auto mode on (shift+tab to cycle)|auto
  ⏸ manual mode on · ? for shortcuts · ← for agents|default
  ⏸ plan mode on (shift+tab to cycle) · ← for agents|plan
  ⏵⏵ accept edits on (shift+tab to cycle) · ← for agents|acceptEdits
ROWS
}

# The probe's mode and marketplace layouts, without a binary (CFG-1542 S5b): mode-template copies the template's own
# permissions.defaultMode into the throwaway user settings and seeds nothing else; mode-default forces `default` and
# pre-answers 2.1.348's one-time nudge (`hasSeenAutoDefaultNudge` in .claude.json); dialog-auto-nudge forces `default`
# without it; marketplace keeps the template's CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL in the env block,
# marketplace-unblocked drops it (the positive control); both marketplace scenarios run with egress.
test_probe_seeds_mode_and_marketplace_layouts() {
    local out
    out=$(python3 - "$PROBE" "$TEST_TMPDIR" <<'PY' 2>&1
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("tui", sys.argv[1]); tui = importlib.util.module_from_spec(spec); spec.loader.exec_module(tui)
tmpl_mode = json.load(open(tui.TEMPLATE))["permissions"]["defaultMode"]
for scenario in ("mode-template", "mode-default", "dialog-auto-nudge", "marketplace", "marketplace-unblocked"):
    base = os.path.join(sys.argv[2], scenario); os.makedirs(base)
    home, cfg, proj = tui.seed(base, scenario, tui.TEMPLATE)
    s = json.load(open(os.path.join(cfg, "settings.json"))); user = json.load(open(os.path.join(cfg, ".claude.json")))
    mode = s.get("permissions", {}).get("defaultMode")
    print(scenario, "mode=%s" % mode, "template_mode" if mode == tmpl_mode else "other_mode",
          "nudge_seen" if user.get("hasSeenAutoDefaultNudge") is True else "nudge_unseen",
          "switch=%s" % s.get("env", {}).get("CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL"),
          "egress" if scenario in tui.EGRESS_SCENARIOS else "no_egress",
          "trusted" if user["projects"].get(proj, {}).get("hasTrustDialogAccepted") else "untrusted")
PY
) || true
    echo "    measured:"; printf '%s\n' "$out" | sed 's/^/      /'
    local tmpl_mode; tmpl_mode=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["permissions"]["defaultMode"])' "$REPO_ROOT/setup/config/settings.json")
    assert_contains "$out" "mode-template mode=$tmpl_mode template_mode nudge_unseen switch=1 no_egress trusted"
    assert_contains "$out" "mode-default mode=default other_mode nudge_seen switch=1 no_egress trusted"
    assert_contains "$out" "dialog-auto-nudge mode=default other_mode nudge_unseen switch=1 no_egress trusted"
    assert_contains "$out" "marketplace mode=None other_mode nudge_unseen switch=1 egress trusted"
    assert_contains "$out" "marketplace-unblocked mode=None other_mode nudge_unseen switch=None egress trusted"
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
with open(os.path.join(os.environ["STUB_DIR"], "argv.log"), "a") as f:
    f.write(" ".join(sys.argv[2:]) + "\n")
if os.environ.get("STUB_GARBAGE") == "1":
    print("not json at all"); sys.exit(0)
with open(os.path.join(os.environ["STUB_DIR"], scenario + ".json")) as f:
    sys.stdout.write(f.read())
PY
    export STUB_DIR="$TEST_TMPDIR/stub"; mkdir -p "$STUB_DIR"
    stub_json unseeded '["trust"]' 'null'
    stub_json seeded '["prompt"]' 'null'
    stub_json seeded-configdir-claudemd '["prompt"]' 'true' '["~/.cc-mirror/mclaude/config/CLAUDE.md: 15 tokens", "~/.claude/CLAUDE.md: 12 tokens"]'
    stub_json worktree-untrusted '["trust"]' 'null'
    stub_json worktree '["prompt"]' 'null'
    stub_json worktree-nested '["prompt"]' 'null'
    stub_json worktree-mcp-unapproved '["mcp-server"]' 'null'
    stub_mode_json mode-template auto auto
    stub_mode_json mode-default default default
    stub_market_json marketplace false policy_blocked
    stub_market_json marketplace-unblocked true installed
    stub_env_json dialog-env-onboarding '["env-onboarding", "prompt"]' true
    stub_env_json env-onboarding '["prompt"]' true
    printf 'bin\n' > "$TEST_TMPDIR/claude"
}
# stub_env_json <scenario> <anchors_final json> <turn_completed json bool>: an env-onboarding scenario's probe JSON (the
# offer is drawn after a turn, so its verdict reads the final frame; the startup frame shows only the prompt)
stub_env_json() {
    printf '{"scenario": "%s", "anchors_seen": ["prompt"], "anchors_final": %s, "turn_completed": %s, "settled": true, "alive": true, "exit_status": null, "frames": ["x", "y"], "screen": "y"}\n' \
        "$1" "$2" "$3" > "$STUB_DIR/$1.json"
}
# stub_json <scenario> <anchors json> <global_claudemd_loaded json> [memory_files json]
stub_json() {
    printf '{"scenario": "%s", "anchors_seen": %s, "settled": true, "alive": true, "exit_status": null, "global_claudemd_loaded": %s, "memory_files": %s, "import_dialog": false, "frames": ["x"], "screen": "x"}\n' \
        "$1" "$2" "$3" "${4:-null}" > "$STUB_DIR/$1.json"
}
# stub_mode_json <scenario> <seeded mode> <footer mode> [anchors json]: a mode scenario's probe JSON
stub_mode_json() {
    printf '{"scenario": "%s", "anchors_seen": %s, "settled": true, "alive": true, "exit_status": null, "seeded_mode": "%s", "permission_mode": "%s", "mode_row": "stub footer", "frames": ["x"], "screen": "x"}\n' \
        "$1" "${4:-[\"prompt\"]}" "$2" "$3" > "$STUB_DIR/$1.json"
}
# stub_market_json <scenario> <clone present json bool> <marketplace state>: a marketplace scenario's probe JSON
stub_market_json() {
    printf '{"scenario": "%s", "anchors_seen": ["prompt"], "settled": true, "alive": true, "exit_status": null, "marketplace_clone": %s, "marketplace_state": "%s", "clone_after_s": 2.0, "frames": ["x"], "screen": "x"}\n' \
        "$1" "$2" "$3" > "$STUB_DIR/$1.json"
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
    assert_contains "$OUT" "PTY_OK worktree-untrusted (trust dialog drawn"
    assert_contains "$OUT" "PTY_OK worktree (prompt reached, no dialog)"
    assert_contains "$OUT" "PTY_OK worktree-nested (prompt reached, no dialog)"
    assert_contains "$OUT" "PTY_OK worktree-mcp-unapproved (mcp-server dialog drawn"
    assert_contains "$OUT" "MODE mode-template auto (seeded auto"
    assert_contains "$OUT" "PTY_OK mode-template (prompt reached, no dialog)"
    assert_contains "$OUT" "MODE mode-default default (seeded default"
    assert_contains "$OUT" "PTY_OK mode-default (prompt reached, no dialog)"
    assert_contains "$OUT" "MARKETPLACE marketplace blocked (policy_blocked)"
    assert_contains "$OUT" "PTY_OK marketplace (prompt reached, no dialog)"
    assert_contains "$OUT" "MARKETPLACE marketplace-unblocked cloned"
    assert_contains "$OUT" "PTY_OK marketplace-unblocked (clone appeared — the oracle sees clones)"
    assert_contains "$OUT" "PTY_OK dialog-env-onboarding (env-onboarding dialog drawn — the oracle sees dialogs)"
    assert_contains "$OUT" "PTY_OK env-onboarding (turn done, no dialog)"
    assert_contains "$OUT" "PTY_OK 13 scenarios"
    assert_not_contains "$OUT" "PTY_FAIL"
}

# CFG-1596: the env-onboarding gate runs with the FLEET's seeder as --seed-cmd (the key the binary reads is the one the
# fleet writes, never a stand-in); the control runs without it.
test_pty_env_gate_seeds_with_the_fleet_seeder() {
    make_stub
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    local gate control
    gate=$(grep '^env-onboarding ' "$STUB_DIR/argv.log"); control=$(grep '^dialog-env-onboarding' "$STUB_DIR/argv.log")
    echo "    measured: gate argv='$gate'; control argv='$control'"
    assert_contains "$gate" "--seed-cmd"
    assert_contains "$gate" "setup/scripts/cc-startup-offers.py ensure"
    assert_contains "$gate" '$CLAUDE_CONFIG_DIR/.claude.json'
    assert_not_contains "$control" "--seed-cmd" "the control keeps the offer unanswered"
}

test_pty_fail_when_env_gate_draws_the_offer() {
    make_stub
    stub_env_json env-onboarding '["env-onboarding", "prompt"]' true
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL env-onboarding env-onboarding"
    assert_contains "$OUT" "PTY_FAIL 1 of 13 scenarios"
}

test_pty_fail_when_env_gate_turn_never_ends() {   # no turn = no offer either: an absent dialog would prove nothing
    make_stub
    stub_env_json env-onboarding '["prompt"]' false
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL env-onboarding no-turn"
}

test_pty_oracle_lost_when_env_control_draws_nothing() {
    make_stub
    stub_env_json dialog-env-onboarding '["prompt"]' true
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST dialog-env-onboarding drew no env-onboarding dialog"
}

# CFG-1542 S5b: a mode gate whose footer shows another mode than the one seeded fails naming both (2.1.348 starting in
# auto despite the template's `default` would read `mode auto (want default)`).
test_pty_fail_when_footer_mode_is_not_the_seeded_one() {
    make_stub
    stub_mode_json mode-default default auto
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL mode-default mode auto (want default)"
    assert_contains "$OUT" "PTY_FAIL 1 of 13 scenarios"
}

test_pty_fail_when_footer_shows_no_mode() {
    make_stub
    stub_mode_json mode-template auto ""
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL mode-template mode-unreadable (want auto)"
}

test_pty_fail_when_mode_gate_draws_the_auto_nudge() {
    make_stub
    stub_mode_json mode-template default "" '["auto-nudge"]'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL mode-template auto-nudge"
}

# CFG-1542 S5b (MG Q-1542-13 "Block it"): the official-marketplace clone appearing under the config dir fails the gate.
test_pty_fail_when_marketplace_clone_appears() {
    make_stub
    stub_market_json marketplace true installed
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "MARKETPLACE marketplace cloned"
    assert_contains "$OUT" "PTY_FAIL marketplace clone-present"
    assert_contains "$OUT" "PTY_FAIL 1 of 13 scenarios"
}

test_pty_oracle_lost_when_unblocked_control_does_not_clone() {
    make_stub
    stub_market_json marketplace-unblocked false ""
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST marketplace-unblocked drew no clone"
    assert_contains "$OUT" "PTY_FAIL 1 of 13 scenarios"
}

# 2.1.348 draws the trust dialog's repository variant for a worktree: TWO dialog anchors (trust, worktree) on one
# screen. The control must pass on the anchor it waits for, whatever else the same dialog matches.
test_pty_control_passes_with_two_dialog_anchors() {
    make_stub
    stub_json worktree-untrusted '["trust", "worktree"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "PTY_OK worktree-untrusted (trust dialog drawn"
    assert_contains "$OUT" "PTY_OK 13 scenarios"
}

test_pty_oracle_lost_when_worktree_controls_draw_nothing() {
    make_stub
    stub_json worktree-untrusted '["prompt"]' 'null'
    stub_json worktree-mcp-unapproved '["prompt"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST worktree-untrusted drew no trust dialog"
    assert_contains "$OUT" "ORACLE_LOST worktree-mcp-unapproved drew no mcp-server dialog"
    assert_contains "$OUT" "PTY_FAIL 2 of 13 scenarios"
}

# A worktree gate that draws a dialog fails naming the FIRST dialog anchor (trust before worktree, as ANCHORS orders them).
test_pty_fail_worktree_gates_name_the_dialog() {
    make_stub
    stub_json worktree '["trust", "worktree"]' 'null'
    stub_json worktree-nested '["mcp-server"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "PTY_FAIL worktree trust"
    assert_contains "$OUT" "PTY_FAIL worktree-nested mcp-server"
    assert_contains "$OUT" "PTY_FAIL 2 of 13 scenarios"
}

test_pty_oracle_lost_when_unseeded_shows_no_trust() {
    make_stub
    stub_json unseeded '["prompt"]' 'null'
    run_cc pty "$TEST_TMPDIR/claude" --probe "$STUB"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST unseeded"
    assert_contains "$OUT" "prompt" "the anchors it did see are named"
    assert_not_contains "$OUT" "PTY_OK 13 scenarios"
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
    assert_contains "$OUT" "PTY_FAIL 1 of 13 scenarios"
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

# The seven gate scenarios on a real binary, plus the unseeded and worktree-untrusted frames against the committed
# fixtures (a fixture stays what the binary draws). LIVE_BIN is set by the caller.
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
    assert_contains "$OUT" "PTY_OK worktree-untrusted (trust dialog drawn" "an untrusted main's worktree draws trust (oracle)"
    assert_contains "$OUT" "PTY_OK worktree (prompt reached, no dialog)" "af's worktree inherits the main's trust and MCP approval"
    assert_contains "$OUT" "PTY_OK worktree-nested (prompt reached, no dialog)" "an EnterWorktree worktree inherits them too"
    assert_contains "$OUT" "PTY_OK worktree-mcp-unapproved (mcp-server dialog drawn" "without the main's approval the MCP dialog is drawn (oracle)"
    assert_contains "$OUT" "PTY_OK mode-template (prompt reached, no dialog)" "the template's own defaultMode is the mode the session starts in (Q-1542-12)"
    assert_contains "$OUT" "MODE mode-default default (seeded default" "a non-auto fleet setting wins over 2.1.348's auto default"
    assert_contains "$OUT" "PTY_OK mode-default (prompt reached, no dialog)"
    assert_contains "$OUT" "MARKETPLACE marketplace blocked (policy_blocked)" "the template's switch stops the official-marketplace clone (Q-1542-13)"
    assert_contains "$OUT" "PTY_OK marketplace (prompt reached, no dialog)"
    assert_contains "$OUT" "PTY_OK marketplace-unblocked (clone appeared" "without the switch the clone appears (oracle)"
    assert_contains "$OUT" "PTY_OK dialog-env-onboarding (env-onboarding dialog drawn" "an eligible auto-mode start draws the offer after a turn (oracle)"
    assert_contains "$OUT" "PTY_OK env-onboarding (turn done, no dialog)" "the fleet seeder's answer keeps the offer away (CFG-1596)"
    assert_live_fixture unseeded trust.txt "$fxdir" "$ver"
    assert_live_fixture worktree-untrusted worktree-trust.txt "$fxdir" "$ver"
    assert_live_fixture mode-default mode-default.txt "$fxdir" "$ver"
    assert_live_fixture dialog-auto-nudge auto-nudge.txt "$fxdir" "$ver"
    # env-onboarding.txt is not diffed live: its turn line carries the clock and a random verb ("Crunched for 0s · done …")
}
# assert_live_fixture <scenario> <fixture file> <fixture dir> <version>: the committed frame is what the binary draws today
assert_live_fixture() {
    local out
    [[ -f "$3/$2" ]] || return 0
    out=$(python3 "$PROBE" "$LIVE_BIN" "$1" --fixture-dir "$TEST_TMPDIR/fx" >/dev/null 2>&1; diff "$3/$2" "$TEST_TMPDIR/fx/$2" 2>&1 || true)
    echo "    measured: $2 fixture diff lines=$(printf '%s' "$out" | grep -c . || true)"
    assert_eq "" "$out" "the committed $3/$2 is what $4 draws today"
}

suite_header "cc-contract.sh pty + tui_probe.py (CFG-1542 S1)"
run_test "fixtures: trust dialog, both versions" test_trust_dialog_both_versions
run_test "fixtures: nested-repo trust is trust (+worktree variant on 348)" test_nested_repo_trust_names_the_repository_variant_on_348
run_test "fixtures: MCP server dialog" test_mcp_server_dialog
run_test "fixtures: worktree of an untrusted main draws trust (+worktree variant on 348)" test_worktree_trust_fixture_is_the_repository_variant_on_348
run_test "fixtures: worktree without the main's MCP approval draws the MCP dialog" test_worktree_mcp_fixture
run_test "probe: worktree layouts (linked worktree, main seeded, worktree bare)" test_probe_seeds_worktree_layouts
run_test "fixtures: external imports dialog" test_external_imports_dialog
run_test "fixtures: login selector" test_login_selector
run_test "fixtures: theme picker" test_theme_picker_is_the_onboarding_screen
run_test "fixtures: prompt reached, no dialog" test_prompt_reached_draws_no_dialog
run_test "fixtures: the unconfigured start is auto on 348, manual on 280 (footer mode)" test_footer_mode_of_the_unconfigured_start
run_test "fixtures: defaultMode default → manual mode on both (S5b, Q-1542-12)" test_mode_default_fixture_is_manual_on_both
run_test "fixtures: 2.1.348's auto-mode nudge is a dialog anchor" test_auto_nudge_fixture
run_test "fixtures: the auto-mode environment offer is a dialog anchor (CFG-1596)" test_env_onboarding_fixture
run_test "probe: env-onboarding layouts (eligibility seeds, auto mode, the gate's answer, fake-API env)" test_probe_seeds_env_onboarding_layouts
run_test "footer mode rows map to settings vocabulary" test_mode_row_wordings_both_binaries
run_test "probe: mode and marketplace layouts (template mode, nudge seed, switch kept/dropped, egress)" test_probe_seeds_mode_and_marketplace_layouts
run_test "fixtures: /context all lists both memory files" test_context_all_lists_the_memory_files
run_test "anchors are content words, never key hints" test_anchors_are_content_words_not_key_hints
run_test "--scan of a missing file exits 2" test_scan_missing_file_exit_2
run_test "pty: all thirteen scenarios pass → PTY_OK, exit 0" test_pty_all_good
run_test "pty: footer mode differs from the seeded mode → PTY_FAIL <scenario> mode <got> (want <seeded>)" test_pty_fail_when_footer_mode_is_not_the_seeded_one
run_test "pty: no mode row on a mode gate → PTY_FAIL mode-unreadable" test_pty_fail_when_footer_shows_no_mode
run_test "pty: the auto-mode nudge on a mode gate → PTY_FAIL <scenario> auto-nudge" test_pty_fail_when_mode_gate_draws_the_auto_nudge
run_test "pty: the marketplace clone appears → PTY_FAIL marketplace clone-present" test_pty_fail_when_marketplace_clone_appears
run_test "pty: the unblocked control does not clone → ORACLE_LOST" test_pty_oracle_lost_when_unblocked_control_does_not_clone
run_test "pty: the env-onboarding gate is seeded by cc-startup-offers.py (--seed-cmd), the control is not" test_pty_env_gate_seeds_with_the_fleet_seeder
run_test "pty: the offer on the env-onboarding gate → PTY_FAIL env-onboarding env-onboarding" test_pty_fail_when_env_gate_draws_the_offer
run_test "pty: the env-onboarding gate's turn never ends → PTY_FAIL env-onboarding no-turn" test_pty_fail_when_env_gate_turn_never_ends
run_test "pty: the env-onboarding control draws nothing → ORACLE_LOST" test_pty_oracle_lost_when_env_control_draws_nothing
run_test "pty: a control drawing two dialog anchors (348 worktree trust) passes" test_pty_control_passes_with_two_dialog_anchors
run_test "pty: unseeded without trust → ORACLE_LOST, exit 1" test_pty_oracle_lost_when_unseeded_shows_no_trust
run_test "pty: worktree controls drawing nothing → ORACLE_LOST each" test_pty_oracle_lost_when_worktree_controls_draw_nothing
run_test "pty: a dialog on a worktree gate → PTY_FAIL <scenario> <first dialog anchor>" test_pty_fail_worktree_gates_name_the_dialog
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
