#!/usr/bin/env bash
# Tests for deploy_gpi (sync-lib/deploy.sh): the `gpi` command on every machine (CFG-1679).
# tmux-launch.sh registers each job with `gpi`; deploy linked afx and afd but never gpi, so a new machine (the Z8,
# 2026-12-22) had no gpi on PATH — every job failed to register and AFOS's Jobs stayed empty (the user: "the jobs top bar
# conrtol shows no jobs again, despite the performance one clearly showing that work is happening on all 3 gpus").
# deploy_gpi links ~/.local/bin/gpi → setup/scripts/gpi.sh, on any OS, and never replaces an unrelated `gpi`.
# These run the REAL deploy_gpi in a sandbox HOME from a fixture repo.
source "$(dirname "$0")/test-helpers.sh"

suite_header "deploy_gpi (gpi → setup/scripts/gpi.sh on every machine)"

fixture_repo() {
    local f="$TEST_TMPDIR/fixture-repo"
    mkdir -p "$f/setup/scripts" "$f/global"
    if [[ "${FIXTURE_NO_SUBJECT:-}" == 1 ]]; then
        rm -f "$f/setup/scripts/gpi.sh"
    else
        printf '#!/usr/bin/env bash\necho gpi-stub "$@"\n' > "$f/setup/scripts/gpi.sh"
        chmod +x "$f/setup/scripts/gpi.sh"
    fi
    echo "$f"
}

run_deploy_gpi() {
    local fx; fx=$(fixture_repo)
    mkdir -p "$TEST_TMPDIR/home"
    (
        export HOME="$TEST_TMPDIR/home"
        SCRIPT_DIR="$fx"; GLOBAL_DIR="$fx/global"; PLATFORM="${1:-linux}"
        log_info()  { echo "[INFO] $*"; }
        log_warn()  { echo "[WARN] $*"; }
        log_error() { echo "[ERROR] $*"; }
        # shellcheck disable=SC1091
        source "$REPO_ROOT/sync-lib/common.sh"
        # shellcheck disable=SC1091
        source "$REPO_ROOT/sync-lib/deploy.sh"
        deploy_gpi
    ) >> "$TEST_TMPDIR/deploy.log" 2>&1
}

# What `gpi` runs when typed from an unrelated folder with ~/.local/bin on PATH.
run_gpi_from_elsewhere() {
    mkdir -p "$TEST_TMPDIR/somewhere"
    ( cd "$TEST_TMPDIR/somewhere" && PATH="$TEST_TMPDIR/home/.local/bin:/usr/bin:/bin" gpi status 2>&1 )
}

test_gpi_on_path() {
    run_deploy_gpi linux
    assert_eq "gpi-stub status" "$(run_gpi_from_elsewhere)" "gpi from any folder runs setup/scripts/gpi.sh" || return 1
}
run_test "linux: gpi on PATH runs setup/scripts/gpi.sh" test_gpi_on_path

test_twice_is_the_same() {
    run_deploy_gpi linux; run_deploy_gpi linux
    assert_eq "gpi-stub status" "$(run_gpi_from_elsewhere)" "a second deploy keeps it working" || return 1
    grep -q "WARN" "$TEST_TMPDIR/deploy.log" && { echo "    a second deploy warned: $(cat "$TEST_TMPDIR/deploy.log")"; return 1; }
    return 0
}
run_test "deploying twice changes nothing and warns nothing" test_twice_is_the_same

test_unrelated_gpi_left_alone() {
    mkdir -p "$TEST_TMPDIR/home/.local/bin"
    printf '#!/bin/sh\necho mine\n' > "$TEST_TMPDIR/home/.local/bin/gpi"; chmod +x "$TEST_TMPDIR/home/.local/bin/gpi"
    run_deploy_gpi linux
    assert_eq "mine" "$(run_gpi_from_elsewhere)" "an unrelated gpi stays" || return 1
    grep -q "Skipped 'gpi'" "$TEST_TMPDIR/deploy.log" || { echo "    no skip warning: $(cat "$TEST_TMPDIR/deploy.log")"; return 1; }
}
run_test "an unrelated gpi is never replaced (warned)" test_unrelated_gpi_left_alone

test_no_source_no_link() {
    FIXTURE_NO_SUBJECT=1 run_deploy_gpi linux
    local g="$TEST_TMPDIR/home/.local/bin/gpi"
    [[ ! -e "$g" && ! -L "$g" ]] || { echo "    gpi deployed without a gpi.sh"; return 1; }
}
run_test "no setup/scripts/gpi.sh: nothing deployed" test_no_source_no_link

test_wired_into_deploy_and_setup() {
    assert_file_contains "$REPO_ROOT/sync-lib/deploy.sh" "^    deploy_gpi$" || return 1
    assert_file_contains "$REPO_ROOT/sync-lib/setup.sh" "^    deploy_gpi$"
}
run_test "deploy_gpi runs in sync.sh deploy and sync.sh setup" test_wired_into_deploy_and_setup

suite_summary
