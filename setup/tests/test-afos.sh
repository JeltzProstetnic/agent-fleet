#!/usr/bin/env bash
# Tests for setup/scripts/afos.sh — the `afos` command and the installer's AFOS question (CFG-1327 S1, UN-131).
# Run: bash setup/tests/test-afos.sh
#
# Q-1327-9: the installer ASKS, the default is NO, and nothing autostarts. A yes installs the `afos` command into
# ~/.local/bin and the marker ~/.config/afos/installed (how care, CFG-1325, will recognise an AFOS install); without a
# terminal nothing is asked and nothing installed unless AFOS_INSTALL=1 says yes (scripted and corporate setups).
# `afos start|stop|restart|status|open|version` wraps prototypes/aos-shell/tools/serve.sh (AFOS_SERVE overrides it here,
# so no test starts a real server) and prints the release label from aos/version.py.
source "$(dirname "$0")/test-helpers.sh"

AFOS="$REPO_ROOT/setup/scripts/afos.sh"

suite_header "afos.sh (CFG-1327 S1: the afos command and the installer's opt-in)"

fake_home() {
    FHOME="$TEST_TMPDIR/home"; mkdir -p "$FHOME"
    FSERVE="$TEST_TMPDIR/serve.sh"
    cat > "$FSERVE" << 'EOF'
#!/usr/bin/env bash
echo "serve.sh $*" >> "$AFOS_TEST_LOG"
EOF
    chmod +x "$FSERVE"
    export AFOS_TEST_LOG="$TEST_TMPDIR/serve.log"; : > "$AFOS_TEST_LOG"
}
run_afos() { RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" bash "$AFOS" "$@" 2>&1 < /dev/null) || RC=$?; }

test_offer_without_a_terminal_installs_nothing() {
    fake_home
    run_afos offer
    assert_eq "0" "$RC" "the offer never fails setup, got $RC" || return 1
    assert_file_not_exists "$FHOME/.local/bin/afos" "no terminal, no yes: nothing installed" || return 1
    assert_file_not_exists "$FHOME/.config/afos/installed" || return 1
    assert_contains "$OUT" "AFOS alpha 0.1" "it says what it skipped" || return 1
    assert_contains "$OUT" "afos.sh install" "and how to get it later"
}
run_test "Q-1327-9: without a terminal the offer installs nothing (default no)" test_offer_without_a_terminal_installs_nothing

test_offer_answer_no_and_yes() {
    fake_home
    RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" AFOS_ANSWER=n bash "$AFOS" offer 2>&1) || RC=$?
    assert_eq "0" "$RC" || return 1
    assert_file_not_exists "$FHOME/.local/bin/afos" "no: nothing installed" || return 1
    RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" AFOS_ANSWER="" bash "$AFOS" offer 2>&1) || RC=$?
    assert_file_not_exists "$FHOME/.local/bin/afos" "an empty answer is the default: no" || return 1
    RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" AFOS_ANSWER=y bash "$AFOS" offer 2>&1) || RC=$?
    assert_eq "0" "$RC" || return 1
    assert_file_exists "$FHOME/.local/bin/afos" "yes: the command is installed" || return 1
    assert_file_exists "$FHOME/.config/afos/installed" "and the marker" || return 1
    assert_eq "" "$(cat "$AFOS_TEST_LOG")" "a yes starts nothing (no autostart)"
}
run_test "Q-1327-9: the offer's answers — n and empty install nothing, y installs, nothing starts" test_offer_answer_no_and_yes

test_scripted_yes() {
    fake_home
    RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" AFOS_INSTALL=1 bash "$AFOS" offer 2>&1 < /dev/null) || RC=$?
    assert_eq "0" "$RC" || return 1
    assert_file_exists "$FHOME/.local/bin/afos" "AFOS_INSTALL=1 is a yes without a terminal" || return 1
    assert_eq "$(readlink -f "$AFOS")" "$(readlink -f "$FHOME/.local/bin/afos")" "the command is this script" || return 1
    run_afos offer
    assert_contains "$OUT" "already installed" "a second offer asks nothing"
}
run_test "CFG-1327: AFOS_INSTALL=1 installs without a terminal; a second offer asks nothing" test_scripted_yes

test_the_installed_command_runs() {
    # CFG-1327 S2's E2E found it: the command is a symlink to afos.sh, so afos.sh itself must be executable — run as
    # `afos version`, not `bash afos.sh version`, the way a user types it
    fake_home
    run_afos install
    RC=0; OUT=$(HOME="$FHOME" AFOS_SERVE="$FSERVE" "$FHOME/.local/bin/afos" version 2>&1 < /dev/null) || RC=$?
    assert_eq "0" "$RC" "the installed afos runs, got $RC: $OUT" || return 1
    assert_eq "AFOS alpha 0.1" "$OUT" "and answers"
}
run_test "CFG-1327: the installed afos command runs as typed (afos.sh is executable)" test_the_installed_command_runs

test_start_stop_status_delegate_to_serve() {
    fake_home
    run_afos start
    assert_eq "0" "$RC" "got $RC: $OUT" || return 1
    run_afos stop
    run_afos restart 8432
    assert_eq "serve.sh start 8431
serve.sh stop 8431
serve.sh restart 8432" "$(cat "$AFOS_TEST_LOG")" "start / stop / restart go to serve.sh with the port"
}
run_test "CFG-1327: afos start|stop|restart wrap serve.sh" test_start_stop_status_delegate_to_serve

test_version_and_status_when_down() {
    fake_home
    run_afos version
    assert_eq "AFOS alpha 0.1" "$OUT" "the release label from aos/version.py" || return 1
    run_afos status 1
    assert_eq "1" "$RC" "nothing on the port: status exits 1" || return 1
    assert_contains "$OUT" "not running"
}
run_test "CFG-1327: afos version prints the label; status says when AFOS is not running" test_version_and_status_when_down

test_unknown_verb() {
    fake_home
    run_afos frobnicate
    assert_eq "2" "$RC" || return 1
    assert_contains "$OUT" "usage: afos"
}
run_test "CFG-1327: an unknown verb prints the usage, exit 2" test_unknown_verb

test_installer_asks() {
    assert_contains "$(cat "$REPO_ROOT/setup/install.sh")" 'setup/scripts/afos.sh" offer' "install.sh offers AFOS" || return 1
    assert_not_contains "$(cat "$REPO_ROOT/setup/install.sh")" 'afos.sh" start' "and starts nothing"
}
run_test "Q-1327-9: install.sh asks (afos.sh offer) and starts nothing" test_installer_asks

suite_summary
