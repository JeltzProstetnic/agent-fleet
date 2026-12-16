#!/usr/bin/env bash
# test-cc-update-gate.sh — setup/scripts/cc-update-gate.sh (CFG-1542 S2, MG Q-1542-2 "Refuse, override flag"): the
# contract gate cc-update.sh runs as Phase 0.5, before anything is installed.
#   fetch <v>   npm pack of the PLATFORM package (@anthropic-ai/claude-code-<platform>@<v>: the main package's tarball
#               holds a 500-byte shim) into $CC_CANDIDATES_DIR/<v>/package/claude, sha512 against `npm view
#               dist.integrity`, the newest CC_CANDIDATES_KEEP versions kept (npm is a mock on PATH here)
#   run <v>     strings + diff (byte scans, on the host) then version + pty + turns inside a throwaway fleet testbox
#               (`testbox.sh new --git … --ro <candidate dir>` / exec / rm — a stub here) or, with --here, inside the
#               box this suite already runs in; last line `CONTRACT_GATE PASS <v>` (exit 0) or `CONTRACT_GATE FAIL <v>:
#               <check> — <what it protects>` (exit 1)
# Plus one live run of the real gate on the 2.1.348 candidate already in the cache (SKIP when absent), with an npm
# stub that fails loudly: the live gate must not download anything.
source "$(dirname "$0")/test-helpers.sh"

GATE="$REPO_ROOT/setup/scripts/cc-update-gate.sh"
REAL_CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-${REAL_HOME:-$HOME}/.cache}/cfg-agent-fleet/cc-candidates}"
KEEP=2   # CC_CANDIDATES_KEEP in the gate — MG's pending answer to Q-1542-8 ("keep the last two")

suite_header "cc-update-gate.sh — the contract gate before a Claude Code update (CFG-1542 S2)"

run_gate() { RC=0; OUT=$(bash "$GATE" "$@" 2>&1) || RC=$?; }
verdict() { printf '%s\n' "$OUT" | grep -E '^CONTRACT_GATE ' | tail -1; }
calls()   { grep -c "^$1 " "$STUB_LOG" 2>/dev/null || true; }
calls_matching() { grep "^$1 " "$STUB_LOG" 2>/dev/null | grep -c -- "$2" || true; }

# ── stubs ───────────────────────────────────────────────────────────────────────────────────────────────────────
# stub_env — a cache dir, a stub cc-contract.sh (behaviour from STUB_*_RC / STUB_DIFF_NEW), a stub testbox.sh that runs
# `exec` commands right here and logs new/exec/rm, a fake podman on PATH, a call log. Sets CANDS, STUB, STUB_LOG.
stub_env() {
    STUB="$TEST_TMPDIR/stub"; STUB_LOG="$TEST_TMPDIR/stub/calls.log"; CANDS="$TEST_TMPDIR/cands"
    mkdir -p "$STUB" "$CANDS"; : > "$STUB_LOG"
    cat > "$STUB/cc-contract.sh" <<'EOF'
#!/usr/bin/env bash
printf 'contract %s\n' "$*" >> "$STUB_LOG"
case "$1" in
    strings)
        if [[ "${STUB_STRINGS_RC:-0}" == 0 ]]; then echo "CONTRACT_OK 70 anchors (4 info-only missing; measured in 9 strings lines of $2)"
        else echo "CONTRACT_MISSING switch FAKE_DISABLE_ACCOUNT_DIALOG — the account dialog's off switch (template env)"
             echo "CONTRACT_FAIL 1 of 70 anchors missing (+4 info-only missing; measured in 9 strings lines of $2)"; exit 1; fi ;;
    diff)
        for n in ${STUB_DIFF_NEW:-}; do echo "NEW_SWITCH $n"; done
        echo "DIFF installed=10 candidate=12 new=$(wc -w <<<"${STUB_DIFF_NEW:-}") gone=0 (installed $2, candidate $3)" ;;
    pty)
        if [[ "${STUB_PTY_RC:-0}" == 0 ]]; then echo "PTY_OK unseeded (trust dialog drawn — the oracle sees dialogs)"; echo "PTY_OK 11 scenarios on $2"
        else echo "PTY_OK unseeded (trust dialog drawn — the oracle sees dialogs)"; echo "PTY_FAIL seeded mcp-server"; echo "PTY_FAIL 1 of 11 scenarios on $2"; exit 1; fi ;;
    turns)
        if [[ "${STUB_TURNS_RC:-0}" == 0 ]]; then echo "TURNS_OK ask-single (is_error=false; tool_result: \"x\")"; echo "TURNS_OK 3 scenarios on $2"
        else echo "TURNS_FAIL ask-single no-tool-result (main requests: 2, slot answer: true)"; echo "TURNS_FAIL 1 of 3 scenarios on $2"; exit 1; fi ;;
    *) echo "stub: unknown verb $1" >&2; exit 2 ;;
esac
EOF
    cat > "$STUB/testbox.sh" <<'EOF'
#!/usr/bin/env bash
printf 'testbox %s\n' "$*" >> "$STUB_LOG"
case "$1" in
    new) echo "testbox: box '$2' running (fleet-box-$2), worktree stub" ;;
    exec) shift; shift; [[ "${1:-}" == --cwd ]] && shift 2; [[ "${1:-}" == -- ]] && shift; "$@" ;;
    rm) echo "testbox: box '$2' removed" ;;
    *) echo "stub testbox: unknown verb $1" >&2; exit 2 ;;
esac
EOF
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/podman"
    chmod +x "$STUB"/*.sh "$STUB/podman"
    export STUB_LOG CC_GATE_CONTRACT="$STUB/cc-contract.sh" CC_GATE_CONTRACT_IN_BOX="$STUB/cc-contract.sh" \
           CC_GATE_TESTBOX="$STUB/testbox.sh" CC_CANDIDATES_DIR="$CANDS"
    export PATH="$STUB:$PATH"
    unset STUB_STRINGS_RC STUB_PTY_RC STUB_TURNS_RC STUB_DIFF_NEW 2>/dev/null || true
}

# candidate <version> [<reports>] — a cached candidate at $CANDS/<v>/package/claude reporting <reports> (default <v>)
candidate() {
    mkdir -p "$CANDS/$1/package"
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "${2:-$1}" > "$CANDS/$1/package/claude"; chmod +x "$CANDS/$1/package/claude"
}

# mock_npm <tgz> <integrity> — an npm on PATH: `view … dist.integrity` prints <integrity>, `pack` copies <tgz> into
# --pack-destination (or the cwd) and prints its name; every call logged
mock_npm() {
    cat > "$STUB/npm" <<EOF
#!/usr/bin/env bash
printf 'npm %s\n' "\$*" >> "$STUB_LOG"
case "\$1" in
    view) printf '%s\n' "$2" ;;
    pack) dest=.; for ((i=1; i<=\$#; i++)); do [[ "\${!i}" == --pack-destination ]] && { j=\$((i+1)); dest="\${!j}"; }; done
          cp "$1" "\$dest/\$(basename "$1")"; basename "$1" ;;
    *) exit 2 ;;
esac
EOF
    chmod +x "$STUB/npm"
}

# make_tgz <version> → path of a tarball shaped like the platform package (package/claude + package.json)
make_tgz() {
    local d="$TEST_TMPDIR/tgz-src-$1"; mkdir -p "$d/package"
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$1" > "$d/package/claude"; chmod +x "$d/package/claude"
    printf '{"name":"@anthropic-ai/claude-code-linux-x64","version":"%s"}\n' "$1" > "$d/package/package.json"
    tar -czf "$TEST_TMPDIR/anthropic-ai-claude-code-linux-x64-$1.tgz" -C "$d" package
    printf '%s' "$TEST_TMPDIR/anthropic-ai-claude-code-linux-x64-$1.tgz"
}
integrity_of() { python3 -c 'import base64,hashlib,sys; print("sha512-"+base64.b64encode(hashlib.sha512(open(sys.argv[1],"rb").read()).digest()).decode())' "$1"; }

# ── platform ────────────────────────────────────────────────────────────────────────────────────────────────────
test_platform_maps_os_and_arch_to_the_npm_package_suffix() {
    local got
    for pair in "Linux x86_64 linux-x64" "Linux aarch64 linux-arm64" "Darwin arm64 darwin-arm64" "Darwin x86_64 darwin-x64" "MINGW64_NT-10.0 x86_64 win32-x64"; do
        set -- $pair
        got=$(bash "$GATE" platform "$1" "$2" 2>&1 || true)
        echo "    measured: $1 $2 → $got"
        assert_eq "$3" "$got" "platform for $1 $2"
    done
    got=$(CC_GATE_PLATFORM=linux-x64-musl bash "$GATE" platform Linux x86_64 2>&1 || true)
    assert_eq "linux-x64-musl" "$got" "CC_GATE_PLATFORM overrides the mapping (musl, odd machines)"
}
run_test "platform: uname → npm platform package suffix (override via CC_GATE_PLATFORM)" test_platform_maps_os_and_arch_to_the_npm_package_suffix

# ── fetch ───────────────────────────────────────────────────────────────────────────────────────────────────────
test_fetch_packs_the_platform_package_and_verifies_sha512() {
    stub_env
    local tgz; tgz=$(make_tgz 2.1.300); mock_npm "$tgz" "$(integrity_of "$tgz")"
    run_gate fetch 2.1.300
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tail -1 | cut -c1-160)"
    echo "    measured npm calls: $(grep '^npm ' "$STUB_LOG" | cut -c1-120 | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_eq 1 "$(calls_matching npm 'pack @anthropic-ai/claude-code-linux-x64@2.1.300')" "npm pack of the PLATFORM package at the exact version"
    assert_eq 1 "$(calls_matching npm 'view @anthropic-ai/claude-code-linux-x64@2.1.300 dist.integrity')" "the registry's integrity is read"
    assert_file_exists "$CANDS/2.1.300/package/claude" "extracted to <cache>/<v>/package/claude"
    [[ -x "$CANDS/2.1.300/package/claude" ]] || { echo "    the extracted binary is not executable" >&2; return 1; }
    assert_eq "$(integrity_of "$tgz")" "$(cat "$CANDS/2.1.300/.integrity" 2>/dev/null)" "the verified integrity is recorded beside the package"
    assert_eq 0 "$(ls "$CANDS/2.1.300"/*.tgz 2>/dev/null | wc -l | tr -d ' ')" "the tarball is not kept (160 MB each)"
    assert_contains "$OUT" "$CANDS/2.1.300/package/claude" "the candidate path is printed"
}
run_test "fetch: npm pack of @anthropic-ai/claude-code-<platform>@<v>, sha512 verified, extracted to <cache>/<v>/package/claude" test_fetch_packs_the_platform_package_and_verifies_sha512

test_fetch_refuses_a_tarball_whose_sha512_differs() {
    stub_env
    local tgz; tgz=$(make_tgz 2.1.300); mock_npm "$tgz" "sha512-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="
    run_gate fetch 2.1.300
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -i integrity | head -1 | cut -c1-160)"
    assert_neq 0 "$RC" "a tarball that does not match dist.integrity is refused"
    assert_contains "$OUT" "integrity" "the refusal names the integrity check"
    [[ ! -e "$CANDS/2.1.300" ]] || { echo "    a refused candidate must leave nothing in the cache: $(ls -A "$CANDS/2.1.300")" >&2; return 1; }
}
run_test "fetch: a tarball whose sha512 is not npm's dist.integrity is refused and leaves no cache entry" test_fetch_refuses_a_tarball_whose_sha512_differs

test_fetch_keeps_the_newest_versions_only() {
    stub_env
    candidate 2.1.100; candidate 2.1.200
    local tgz; tgz=$(make_tgz 2.1.300); mock_npm "$tgz" "$(integrity_of "$tgz")"
    run_gate fetch 2.1.300
    echo "    measured: rc=$RC; cache now: $(ls "$CANDS" | tr '\n' ' ')"
    assert_eq 0 "$RC"
    assert_eq "$KEEP" "$(ls "$CANDS" | wc -l | tr -d ' ')" "CC_CANDIDATES_KEEP=$KEEP versions stay"
    [[ ! -e "$CANDS/2.1.100" ]] || { echo "    the oldest version was not pruned" >&2; return 1; }
    assert_file_exists "$CANDS/2.1.200/package/claude" "the second-newest stays"
    assert_file_exists "$CANDS/2.1.300/package/claude" "the fetched one stays"
    assert_contains "$OUT" "2.1.100" "the pruned version is named"
}
run_test "fetch: keeps the newest $KEEP versions, prunes older ones and names them (CC_CANDIDATES_KEEP)" test_fetch_keeps_the_newest_versions_only

test_fetch_is_a_no_op_when_the_version_is_cached() {
    stub_env
    candidate 2.1.300
    mock_npm /dev/null "sha512-x"
    run_gate fetch 2.1.300
    echo "    measured: rc=$RC; npm calls=$(calls npm)"
    assert_eq 0 "$RC"
    assert_eq 0 "$(calls npm)" "a cached candidate is not downloaded again"
    assert_contains "$OUT" "$CANDS/2.1.300/package/claude"
}
run_test "fetch: a cached version is not downloaded again" test_fetch_is_a_no_op_when_the_version_is_cached

# ── run: verdicts against the stubs ─────────────────────────────────────────────────────────────────────────────
test_run_pass_runs_every_check_in_order_and_cleans_the_box_up() {
    stub_env
    candidate 2.1.348; candidate 2.1.280
    export STUB_DIFF_NEW="disableFooBar CLAUDE_CODE_DISABLE_NEW_THING"
    run_gate run 2.1.348 --installed "$CANDS/2.1.280/package/claude"
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    echo "    measured calls:"; sed 's/^/      /' "$STUB_LOG" | cut -c1-150
    assert_eq 0 "$RC"
    assert_eq "CONTRACT_GATE PASS 2.1.348" "$(verdict)" "the verdict line, exactly"
    assert_eq "$(verdict)" "$(printf '%s\n' "$OUT" | tail -1)" "the verdict is the LAST line"
    assert_eq 1 "$(calls_matching contract "strings $CANDS/2.1.348/package/claude")" "strings on the candidate"
    assert_eq 1 "$(calls_matching contract "diff $CANDS/2.1.280/package/claude $CANDS/2.1.348/package/claude")" "diff installed vs candidate"
    assert_eq 1 "$(calls_matching contract "pty $CANDS/2.1.348/package/claude")"
    assert_eq 1 "$(calls_matching contract "turns $CANDS/2.1.348/package/claude")"
    assert_contains "$OUT" "NEW_SWITCH disableFooBar" "new switches are listed (informational)"
    assert_contains "$OUT" "NEW_SWITCH CLAUDE_CODE_DISABLE_NEW_THING"
    assert_eq 1 "$(calls_matching testbox "new ")" "one throwaway box"
    assert_eq 1 "$(calls_matching testbox "new .*--ro $CANDS/2.1.348/package")" "the candidate's directory is mounted read-only"
    assert_eq 1 "$(calls_matching testbox "new .*--git $REPO_ROOT ")" "the box holds a clone of this tree (nothing can be pushed from it)"
    assert_eq 1 "$(calls_matching testbox "rm ")" "the box is removed afterwards"
    # order: strings/diff on the host before the box exists; pty before turns; rm last
    local order; order=$(grep -oE '^(contract strings|contract diff|testbox new|contract pty|contract turns|testbox rm)' "$STUB_LOG" | tr '\n' ',')
    echo "    measured order: $order"
    assert_eq "contract strings,contract diff,testbox new,contract pty,contract turns,testbox rm," "$order"
}
run_test "run: PASS — strings, diff, box(new --git --ro), version, pty, turns, rm; NEW_SWITCH listed; verdict last" test_run_pass_runs_every_check_in_order_and_cleans_the_box_up

test_run_fail_strings_refuses_before_any_box() {
    stub_env
    candidate 2.1.348
    export STUB_STRINGS_RC=1
    run_gate run 2.1.348
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    assert_eq 1 "$RC"
    assert_contains "$(verdict)" "CONTRACT_GATE FAIL 2.1.348: strings — " "the failed check is named"
    assert_contains "$(verdict)" "FAKE_DISABLE_ACCOUNT_DIALOG" "the first missing anchor is in the verdict line"
    assert_contains "$(verdict)" "account dialog" "and what it protects"
    assert_eq 0 "$(calls testbox)" "no box for a candidate that already failed strings"
    assert_eq 0 "$(calls_matching contract pty)" "pty never ran"
}
run_test "run: strings FAIL → CONTRACT_GATE FAIL <v>: strings — <anchor> — <why>, no box made" test_run_fail_strings_refuses_before_any_box

test_run_fail_pty_names_the_scenario_and_removes_the_box() {
    stub_env
    candidate 2.1.348
    export STUB_PTY_RC=1
    run_gate run 2.1.348
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    assert_eq 1 "$RC"
    assert_contains "$(verdict)" "CONTRACT_GATE FAIL 2.1.348: pty — PTY_FAIL seeded mcp-server" "the scenario and anchor cc-contract named"
    assert_contains "$(verdict)" "dialog" "what the check protects: a start that draws no dialog"
    assert_eq 0 "$(calls_matching contract turns)" "turns is not run after a pty failure"
    assert_eq 1 "$(calls_matching testbox "rm ")" "the box is removed even on failure"
}
run_test "run: pty FAIL → CONTRACT_GATE FAIL <v>: pty — <PTY_FAIL line> — <what it protects>; box removed" test_run_fail_pty_names_the_scenario_and_removes_the_box

test_run_fail_turns_names_the_scenario() {
    stub_env
    candidate 2.1.348
    export STUB_TURNS_RC=1
    run_gate run 2.1.348
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    assert_eq 1 "$RC"
    assert_contains "$(verdict)" "CONTRACT_GATE FAIL 2.1.348: turns — TURNS_FAIL ask-single no-tool-result"
    assert_contains "$(verdict)" "AskUserQuestion" "what it protects: the slot-answered question"
    assert_eq 1 "$(calls_matching testbox "rm ")"
}
run_test "run: turns FAIL → CONTRACT_GATE FAIL <v>: turns — <TURNS_FAIL line> — <what it protects>" test_run_fail_turns_names_the_scenario

test_run_fail_version_when_the_candidate_reports_another_version() {
    stub_env
    candidate 2.1.348 2.1.347
    run_gate run 2.1.348
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    assert_eq 1 "$RC"
    assert_contains "$(verdict)" "CONTRACT_GATE FAIL 2.1.348: version — " "the version check, run inside the box"
    assert_contains "$(verdict)" "2.1.347" "what the candidate reported"
    assert_eq 0 "$(calls_matching contract pty)" "pty is not run on the wrong binary"
    assert_eq 1 "$(calls_matching testbox "exec .*--version")" "--version ran through the box, never on the host"
}
run_test "run: the candidate reports another version → CONTRACT_GATE FAIL <v>: version — …, checked in the box" test_run_fail_version_when_the_candidate_reports_another_version

test_run_without_podman_fails_fast_naming_the_manual_path() {
    stub_env
    rm -f "$STUB/podman"
    local p; p=$(mktemp -d "$TEST_TMPDIR/nopodman.XXXXXX")
    for t in bash python3 grep sed awk cut tr sort head tail wc tar mktemp date uname rm mkdir cp mv ls cat chmod basename dirname readlink realpath env tee timeout; do
        command -v "$t" >/dev/null 2>&1 && ln -s "$(command -v "$t")" "$p/$t"; done
    ln -s "$STUB/npm" "$p/npm" 2>/dev/null || true
    export STUB_DIFF_NEW=""
    RC=0; OUT=$(PATH="$p" bash "$GATE" run 2.1.348 2>&1) || RC=$?
    echo "    measured: rc=$RC; verdict=[$(verdict)]"
    assert_eq 1 "$RC"
    assert_contains "$(verdict)" "CONTRACT_GATE FAIL 2.1.348: box — " "the box is the failed check"
    assert_contains "$(verdict)" "podman" "it says podman is missing"
    assert_contains "$(verdict)" "manual path" "and names the manual path"
    assert_contains "$(verdict)" "afx cc-update-gate run 2.1.348" "the command to run on a machine with podman"
    assert_eq 0 "$(calls npm)" "no download when the gate cannot run here"
    assert_eq 0 "$(calls contract)" "no check ran — a verdict needs the box"
}
run_test "run: no podman → CONTRACT_GATE FAIL <v>: box — …podman… manual path…, nothing downloaded" test_run_without_podman_fails_fast_naming_the_manual_path

test_run_here_runs_the_box_checks_in_this_box_only_inside_a_fleet_testbox() {
    stub_env
    candidate 2.1.348
    rm -f "$STUB/podman"
    run_gate run 2.1.348 --here
    echo "    measured (inside a box, no podman): rc=$RC; verdict=[$(verdict)]"
    assert_eq 0 "$RC"
    assert_eq "CONTRACT_GATE PASS 2.1.348" "$(verdict)"
    assert_eq 0 "$(calls testbox)" "--here makes no box"
    assert_eq 1 "$(calls_matching contract pty)"
    assert_eq 1 "$(calls_matching contract turns)"
    assert_contains "$OUT" "here" "the output says the checks ran in this box"
    : > "$STUB_LOG"
    RC=0; OUT=$(FLEET_TESTBOX= bash "$GATE" run 2.1.348 --here 2>&1) || RC=$?
    echo "    measured (outside a box): rc=$RC; $(printf '%s\n' "$OUT" | tail -1 | cut -c1-140)"
    assert_eq 2 "$RC" "--here outside a fleet testbox is a usage error, never a verdict"
    assert_contains "$OUT" "fleet testbox"
    assert_eq 0 "$(calls_matching contract pty)" "nothing executed the candidate on the host"
}
run_test "run --here: pty/turns in the box this runs in (FLEET_TESTBOX); refused (exit 2) outside one" test_run_here_runs_the_box_checks_in_this_box_only_inside_a_fleet_testbox

test_run_fetches_when_the_candidate_is_not_cached_and_uses_a_given_candidate_without_fetching() {
    stub_env
    local tgz; tgz=$(make_tgz 2.1.348); mock_npm "$tgz" "$(integrity_of "$tgz")"
    run_gate run 2.1.348
    echo "    measured (not cached): rc=$RC; npm pack calls=$(calls_matching npm pack); verdict=[$(verdict)]"
    assert_eq 0 "$RC"
    assert_eq 1 "$(calls_matching npm pack)" "the candidate is fetched once"
    assert_eq "CONTRACT_GATE PASS 2.1.348" "$(verdict)"

    stub_env; mock_npm /dev/null "sha512-x"
    printf '#!/bin/sh\necho "2.1.348 (Claude Code)"\n' > "$TEST_TMPDIR/claude.new"; chmod +x "$TEST_TMPDIR/claude.new"
    run_gate run 2.1.348 --candidate "$TEST_TMPDIR/claude.new"
    echo "    measured (--candidate): rc=$RC; npm calls=$(calls npm); verdict=[$(verdict)]"
    assert_eq 0 "$RC"
    assert_eq 0 "$(calls npm)" "a given candidate (the fleet's staged binary) is not fetched"
    assert_eq 1 "$(calls_matching contract "pty $TEST_TMPDIR/claude.new")"
    assert_eq 1 "$(calls_matching testbox "new .*--ro $TEST_TMPDIR\$")" "its directory is the read-only mount"
}
run_test "run: fetches an uncached candidate once; --candidate <binary> gates that file and fetches nothing" test_run_fetches_when_the_candidate_is_not_cached_and_uses_a_given_candidate_without_fetching

test_run_without_installed_skips_diff_and_says_so() {
    stub_env
    candidate 2.1.348
    run_gate run 2.1.348
    echo "    measured: rc=$RC; diff calls=$(calls_matching contract diff); $(printf '%s\n' "$OUT" | grep -i 'diff' | head -1 | cut -c1-120)"
    assert_eq 0 "$RC"
    assert_eq 0 "$(calls_matching contract diff)"
    assert_contains "$OUT" "diff" ; assert_contains "$OUT" "skipped"
}
run_test "run: without --installed the diff is skipped and the output says so (never a FAIL)" test_run_without_installed_skips_diff_and_says_so

# cc-update.sh SOURCES this script for gate_phase05 (its Phase 0.5 wiring lives here, not in the 600-LOC-bound wrapper):
# sourcing must define the functions without running the dispatcher, and the downgrade test must be STRICT — the same
# version is not a downgrade (an up-to-date run is not a rollback).
test_sourcing_defines_phase05_and_the_downgrade_test_is_strict() {
    local out
    out=$(bash -c 'source "$1"; declare -F gate_phase05 >/dev/null && echo phase05-defined
        gate_is_downgrade 2.1.280 2.1.348 && echo lower-is-downgrade
        gate_is_downgrade 2.1.348 2.1.348 || echo same-is-not
        gate_is_downgrade 2.1.348 2.1.280 || echo higher-is-not
        gate_is_downgrade 2.1.9 2.1.10 && echo sort-V-not-lexical' _ "$GATE" 2>&1)
    echo "    measured: $(tr '\n' ' ' <<<"$out")"
    assert_contains "$out" "phase05-defined" "sourcing defines gate_phase05 and prints no usage"
    assert_not_contains "$out" "Usage:" "the dispatcher must not run when sourced"
    assert_contains "$out" "lower-is-downgrade"
    assert_contains "$out" "same-is-not"
    assert_contains "$out" "higher-is-not"
    assert_contains "$out" "sort-V-not-lexical"
}
run_test "library: sourcing defines gate_phase05 (no dispatch); gate_is_downgrade is strict and sort -V" test_sourcing_defines_phase05_and_the_downgrade_test_is_strict

test_usage_errors_exit_2() {
    run_gate
    assert_eq 2 "$RC" "no verb"
    run_gate run
    assert_eq 2 "$RC" "run without a version"
    run_gate run 2.1
    assert_eq 2 "$RC" "run with a vague version"
    run_gate fetch latest
    assert_eq 2 "$RC" "fetch needs a concrete x.y.z"
    echo "    measured: all four exit 2"
}
run_test "usage errors exit 2 (no verb, no version, vague version, 'latest')" test_usage_errors_exit_2

# ── live: the real gate on the 2.1.348 candidate already in the cache, in this box, with no download possible ──
test_live_gate_on_the_cached_candidate() {
    local inst=() npmstub="$TEST_TMPDIR/nonpm"
    mkdir -p "$npmstub"; printf '#!/usr/bin/env bash\necho "LIVE TEST: npm must not be called ($*)" >&2; exit 99\n' > "$npmstub/npm"; chmod +x "$npmstub/npm"
    [[ -x "$REAL_CANDIDATES/2.1.280/package/claude" ]] && inst=(--installed "$REAL_CANDIDATES/2.1.280/package/claude")
    local start; start=$(date +%s)
    # the stub seams exported by stub_env must not reach the live run
    RC=0; OUT=$(env -u CC_GATE_CONTRACT -u CC_GATE_CONTRACT_IN_BOX -u CC_GATE_TESTBOX PATH="$npmstub:$PATH" CC_CANDIDATES_DIR="$REAL_CANDIDATES" \
        bash "$GATE" run 2.1.348 "${inst[@]}" --here 2>&1) || RC=$?
    echo "    measured: rc=$RC in $(( $(date +%s) - start )) s; verdict=[$(verdict)]"
    printf '%s\n' "$OUT" | grep -E '^(GATE|CONTRACT_OK|CONTRACT_FAIL|DIFF|NEW_SWITCH|PTY_OK [0-9]|PTY_FAIL|ORACLE|TURNS_OK [0-9]|TURNS_FAIL|CONTRACT_GATE)' | sed 's/^/      /' | cut -c1-160
    assert_eq 0 "$RC" "the real gate passes on 2.1.348"
    assert_eq "CONTRACT_GATE PASS 2.1.348" "$(verdict)"
    assert_not_contains "$OUT" "npm must not be called" "nothing was downloaded"
    assert_contains "$OUT" "PTY_OK 11 scenarios"
    assert_contains "$OUT" "MARKETPLACE marketplace blocked (policy_blocked)" "the template's switch keeps the official-marketplace clone closed (S5b)"
    assert_contains "$OUT" "TURNS_OK 3 scenarios"
    [[ ${#inst[@]} -eq 0 ]] || assert_contains "$OUT" "NEW_SWITCH" "2.1.348 carries switches 2.1.280 lacks (S0)"
}
if [[ -x "$REAL_CANDIDATES/2.1.348/package/claude" ]]; then
    run_test "live: cc-update-gate.sh run 2.1.348 --here on the cached candidate → PASS, no download" test_live_gate_on_the_cached_candidate
else
    skip_test "live: cc-update-gate.sh run 2.1.348 --here on the cached candidate" "no binary at $REAL_CANDIDATES/2.1.348/package/claude (set CC_CANDIDATES_DIR)"
fi

suite_summary
