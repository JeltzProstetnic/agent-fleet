#!/usr/bin/env bash
# Tests for setup/scripts/z8-gate.sh (CFG-1424, lrn F2): rsync a tree to the Z8, run a test gate there (run.sh, AFOS
# pytest, Podman E2E), and keep the log and its anchored `EXIT_CODE: <rc>` last line LOCAL — the tmux-launch convention.
# Hermetic: `ssh` and `rsync` are STUBS first on PATH. The ssh stub records its argv and runs the remote command in a
# fake remote home (it drops the login flag, so no profile of this machine is read); the rsync stub records its argv
# and maps `host:path` into that fake home before calling the real rsync, so the git round trip is real. No host is
# ever contacted; the suites themselves are fakes in the fixture tree (run.sh, e2e-podman.sh) and a fake python3.
#
# The gate host is a SETTING with no default (CFG-1424 B1, the owner 2026-12-11: "Ship it with a configurable server
# name"): --host, else $Z8_GATE_HOST, else env.Z8_GATE_HOST of this machine's settings overlay
# (setup/config/machines/<machine>/settings.json), else a one-line refusal. So every test runs a COPY of the gate in a
# fixture fleet tree (the gate, sync-lib/common.sh, lib-portable.sh, a machine overlay) — never this machine's real
# overlay, which would make the result depend on where the suite runs.
source "$(dirname "$0")/test-helpers.sh"

REAL_GATE="$REPO_ROOT/setup/scripts/z8-gate.sh"
REAL_RSYNC="$(command -v rsync 2>/dev/null || true)"
REAL_PYTHON3="$(command -v python3 2>/dev/null || true)"
export REAL_PYTHON3

suite_header "z8-gate.sh — a test gate on the Z8, log and EXIT_CODE local (CFG-1424)"

# ── fixtures ─────────────────────────────────────────────────────────────────
# zg_fleet [host] — a fixture fleet tree at $TEST_TMPDIR/fleet holding a copy of the gate; machine overlay `gatebox`
# (FLEET_MACHINE) whose settings.json sets env.Z8_GATE_HOST=<host> (default z8; "" = an overlay without the key)
zg_fleet() {
    local f="$TEST_TMPDIR/fleet" host="${1-z8}"
    mkdir -p "$f/setup/scripts" "$f/sync-lib" "$f/global/hooks" "$f/setup/config/machines/gatebox"
    cp "$REAL_GATE" "$f/setup/scripts/z8-gate.sh"
    cp "$REPO_ROOT/sync-lib/common.sh" "$f/sync-lib/common.sh"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$f/global/hooks/lib-portable.sh"
    : > "$f/setup/config/machines/machine-map.conf"
    if [[ -n "$host" ]]; then
        printf '{"env": {"SCHED_MACHINE": "gatebox", "Z8_GATE_HOST": "%s"}}\n' "$host" > "$f/setup/config/machines/gatebox/settings.json"
    else
        printf '{"env": {"SCHED_MACHINE": "gatebox"}}\n' > "$f/setup/config/machines/gatebox/settings.json"
    fi
    export FLEET_MACHINE=gatebox
    GATE="$f/setup/scripts/z8-gate.sh"
}

# zg_setup — the stubs (ssh, rsync, python3, npm) in $STUB_DIR, an empty fake remote home, and the fixture fleet
# whose machine setting names the host z8
zg_setup() {
    export STUB_DIR="$TEST_TMPDIR/stubs" FAKE_REMOTE_HOME="$TEST_TMPDIR/remote" REAL_RSYNC
    mkdir -p "$STUB_DIR" "$FAKE_REMOTE_HOME"
    unset Z8_GATE_HOST Z8_GATE_REMOTE_BASE FAKE_SSH_RC FAKE_RSYNC_RC FAKE_SUITE_RC FLEET_MACHINE MACHINE_OVERRIDE
    zg_fleet z8
    cat > "$STUB_DIR/ssh" << 'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_DIR/calls" 2>/dev/null | wc -l) + 1 )); echo ssh >> "$STUB_DIR/calls"
printf '%s\0' "$@" > "$STUB_DIR/ssh.$n.argv"
if [[ -n "${FAKE_SSH_RC:-}" ]]; then echo "ssh: connect to host: Connection refused" >&2; exit "$FAKE_SSH_RC"; fi
while [[ $# -gt 0 ]]; do case "$1" in -o|-p|-i|-F|-l) shift 2 ;; -*) shift ;; *) break ;; esac; done
echo "$1" > "$STUB_DIR/ssh.$n.host"; shift
remote="$*"; printf '%s' "$remote" > "$STUB_DIR/ssh.$n.remote"
cd "$FAKE_REMOTE_HOME" || exit 255; export HOME="$FAKE_REMOTE_HOME"   # sshd starts in the remote home
eval "set -- $remote"                                  # the remote shell's parse
[[ "${1:-} ${2:-}" == "bash -lc" ]] && set -- bash -c "${@:3}"   # no login profile of THIS machine
exec "$@"
EOF
    cat > "$STUB_DIR/rsync" << 'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_DIR/calls" 2>/dev/null | wc -l) + 1 )); echo rsync >> "$STUB_DIR/calls"
printf '%s\0' "$@" > "$STUB_DIR/rsync.$n.argv"
if [[ -n "${FAKE_RSYNC_RC:-}" ]]; then echo "rsync: connection unexpectedly closed" >&2; exit "$FAKE_RSYNC_RC"; fi
args=(); skip=0
for a in "$@"; do
    if [[ $skip == 1 ]]; then skip=0; continue; fi
    case "$a" in -e) skip=1; continue ;; --rsh=*) continue ;; [!-]*:*) a="$FAKE_REMOTE_HOME/${a#*:}" ;; esac
    args+=("$a")
done
exec "$REAL_RSYNC" "${args[@]}"
EOF
    # python3 is faked only on the "remote" (the AFOS suite); the gate's own local read of the machine setting
    # gets the real one
    cat > "$STUB_DIR/python3" << 'EOF'
#!/usr/bin/env bash
[[ "$PWD" == "$FAKE_REMOTE_HOME"* ]] || exec "$REAL_PYTHON3" "$@"
echo "FAKE python3 in $PWD: $*"
printf '%s\n' "$PWD" "$@" > "$FAKE_REMOTE_HOME/.suite-ran"
exit "${FAKE_SUITE_RC:-0}"
EOF
    cat > "$STUB_DIR/npm" << 'EOF'
#!/usr/bin/env bash
echo "npm $*" >> "$STUB_DIR/npm.calls"; mkdir -p afd/server/node_modules
EOF
    cat > "$STUB_DIR/node" << 'EOF'
#!/usr/bin/env bash
echo v22.0.0
EOF
    chmod +x "$STUB_DIR"/*
}

# zg_tree <name> — a committed git repo at $TEST_TMPDIR/src/<name> whose suites are fakes; prints its path
zg_tree() {
    local t="$TEST_TMPDIR/src/$1" f
    mkdir -p "$t/setup/tests" "$t/setup/scripts" "$t/prototypes/aos-shell/tests"
    for f in setup/tests/run.sh setup/scripts/e2e-podman.sh; do
        cat > "$t/$f" << 'EOF'
#!/usr/bin/env bash
src=""; prev=""; for a in "$@"; do [[ "$prev" == --source ]] && src=$(cd "$a" && pwd); prev="$a"; done
echo "FAKE $(basename "$0") in $PWD: $*"
printf '%s\n' "$PWD" "$@" "source=$src" "PATH=$PATH" "node=$(command -v node)" > "$FAKE_REMOTE_HOME/.suite-ran"
exit "${FAKE_SUITE_RC:-0}"
EOF
    done
    echo "tracked" > "$t/README"; echo "secret.txt" > "$t/.gitignore"
    create_git_repo "$t" >/dev/null 2>&1 || git -C "$t" init -q
    git -C "$t" add -A && git -C "$t" commit -qm fixture
    echo "$t"
}

# zg_run [args…] — the gate with the stubs first on PATH; RC, OUT (stdout), ERR (stderr)
zg_run() {
    RC=0; OUT=$(PATH="$STUB_DIR:$PATH" bash "$GATE" "$@" 2> "$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
calls() { [[ -f "$STUB_DIR/calls" ]] && tr '\n' ' ' < "$STUB_DIR/calls"; true; }   # calls are numbered across ssh and rsync
# argv_of <tool> <n> — that call's argv, one element per line
argv_of() { [[ -f "$STUB_DIR/$1.$2.argv" ]] && tr '\0' '\n' < "$STUB_DIR/$1.$2.argv"; }
# last_ssh — the number of the last ssh call (the suite run)
last_ssh() { grep -n '^ssh$' "$STUB_DIR/calls" | tail -1 | cut -d: -f1; }
remote_dir() { echo "$FAKE_REMOTE_HOME/z8-gate/$1"; }

if [[ -z "$REAL_RSYNC" ]]; then
    skip_test "z8-gate suite" "no rsync on this machine (the rsync stub copies through the real one)"
    suite_summary; exit $?
fi

# ── structure (CFG-171) ──────────────────────────────────────────────────────
test_structure() {
    local lines longest
    lines=$(wc -l < "$REAL_GATE")
    assert_eq 1 "$(( lines < 400 ))" "script under 400 lines (measured $lines)"
    longest=$(awk '/^[a-z_]+\(\) *\{/ { n = 0; name = $1 } n >= 0 { n++ } /^\}/ { if (n > max) { max = n; who = name }; n = -1 } END { print max " " who }' "$REAL_GATE")
    assert_eq 1 "$(( ${longest%% *} <= 52 ))" "every function at most 50 body lines (longest: $longest)"
    bash -n "$REAL_GATE"; assert_eq 0 "$?" "bash -n passes"
    assert_eq 1 "$(( $(wc -l < "$0") < 800 ))" "this test file under 800 lines"
}
run_test "structure: under 400 lines, functions at most 50 lines, syntax ok" test_structure

# ── refusals: exit 2, nothing contacted ──────────────────────────────────────
test_unknown_suite() {
    zg_setup; local t; t=$(zg_tree tr1)
    printf 'old run\nEXIT_CODE: 0\n' > "$TEST_TMPDIR/g.log"
    zg_run "$t" pytest --log "$TEST_TMPDIR/g.log"
    assert_eq 2 "$RC" "an unknown suite exits 2 (measured $RC)"
    assert_contains "$ERR" "Usage:" "usage on stderr"
    assert_contains "$ERR" "runsh" "the usage names the suites"
    assert_eq "" "$(calls)" "no ssh or rsync call (measured: '$(calls)')"
    assert_eq "EXIT_CODE: 2" "$(tail -n 1 "$TEST_TMPDIR/g.log")" "a named log gets EXIT_CODE: 2, not a previous run's 0"
    assert_not_contains "$(cat "$TEST_TMPDIR/g.log")" "old run" "the stale log is replaced"
}
run_test "an unknown suite is a usage error (exit 2), no ssh/rsync call" test_unknown_suite

test_missing_args_and_bad_tree() {
    zg_setup
    zg_run; assert_eq 2 "$RC" "no arguments exits 2 (measured $RC)"
    zg_run "$TEST_TMPDIR/nope" runsh; assert_eq 2 "$RC" "a tree that is not a directory exits 2 (measured $RC)"
    assert_contains "$ERR" "not a directory" "says why"
    zg_run "$TEST_TMPDIR" runsh --bogus; assert_eq 2 "$RC" "an unknown option exits 2 (measured $RC)"
    assert_eq "" "$(calls)" "no ssh or rsync call (measured: '$(calls)')"
}
run_test "missing arguments, a non-directory tree and an unknown option exit 2 with no call" test_missing_args_and_bad_tree

test_refuses_tmux_launch_log() {
    zg_setup; local t log="$TEST_TMPDIR/shared.log"; t=$(zg_tree tr2)
    printf '=== tmux-launch ===\nSession: x\n' > "$log"
    zg_run "$t" runsh --log "$log"
    assert_eq 2 "$RC" "tmux-launch's own log is refused (measured $RC)"
    assert_contains "$ERR" "different --log" "says what to do"
    assert_eq "=== tmux-launch ===" "$(head -1 "$log")" "tmux-launch's log is left alone"
    assert_eq "" "$(calls)" "no ssh or rsync call"
}
run_test "a --log that tmux-launch already owns is refused (two writers, two EXIT_CODE lines)" test_refuses_tmux_launch_log

# ── the three suites ─────────────────────────────────────────────────────────
test_runsh_default_host_and_command() {
    zg_setup; local t log="$TEST_TMPDIR/g.log" n argv; t=$(zg_tree tr3)
    zg_run "$t" runsh --log "$log" -- rotate --no-afd
    assert_eq 0 "$RC" "exit is the suite's (measured $RC; err: $ERR)"
    n=$(last_ssh); argv=$(argv_of ssh "$n")
    assert_eq z8 "$(cat "$STUB_DIR/ssh.$n.host")" "the host is the machine setting's z8 (Z8_GATE_HOST unset in the environment)"
    assert_contains "$argv" "BatchMode=yes" "ssh never prompts"
    assert_contains "$(cat "$STUB_DIR/ssh.$n.remote")" "'bash' 'setup/tests/run.sh' 'rotate' '--no-afd'" "remote runs run.sh with the extra args"
    assert_eq "$(remote_dir tr3-runsh)" "$(sed -n 1p "$FAKE_REMOTE_HOME/.suite-ran")" "run.sh ran in ~/z8-gate/<tree>-<suite>"
    assert_contains "$(cat "$log")" "FAKE run.sh in" "the remote output is in the local log"
    assert_contains "$OUT" "FAKE run.sh in" "… and on stdout"
    assert_eq "EXIT_CODE: 0" "$(tail -n 1 "$log")" "the log ends EXIT_CODE: 0"
}
run_test "runsh: host z8 from the machine setting, run.sh with pass-through args, output in the log, EXIT_CODE: 0" test_runsh_default_host_and_command

test_remote_rc_is_exit_code() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr4)
    FAKE_SUITE_RC=3 zg_run "$t" runsh --log "$log"
    assert_eq 3 "$RC" "the gate exits with the remote suite's rc (measured $RC)"
    assert_eq "EXIT_CODE: 3" "$(tail -n 1 "$log")" "the last line is exactly EXIT_CODE: 3"
    assert_eq 1 "$(grep -c '^EXIT_CODE:' "$log")" "exactly one anchored EXIT_CODE line"
    assert_eq "" "$(grep -n 'EXIT_CODE' "$log" | grep -v "^$(wc -l < "$log"):")" "no other line mentions EXIT_CODE (CFG-659)"
}
run_test "remote rc 3 → exit 3 and the log's anchored last line is EXIT_CODE: 3" test_remote_rc_is_exit_code

test_afos_command() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr5)
    zg_run "$t" afos --log "$log" -- -x -q
    assert_eq 0 "$RC" "exit 0 (measured $RC; err: $ERR)"
    assert_contains "$(cat "$STUB_DIR/ssh.$(last_ssh).remote")" "'python3' '-I' '-m' 'pytest' 'prototypes/aos-shell/tests' '-x' '-q'" "AFOS pytest as the README runs it, isolated (-I, CFG-1431)"
    assert_eq "$(remote_dir tr5-afos)" "$(sed -n 1p "$FAKE_REMOTE_HOME/.suite-ran")" "from the synced tree's root"
    assert_eq "EXIT_CODE: 0" "$(tail -n 1 "$log")" "EXIT_CODE: 0"
}
run_test "afos: python3 -m pytest prototypes/aos-shell/tests from the tree root, args pass through" test_afos_command

test_e2e_command() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr6)
    FAKE_SUITE_RC=1 zg_run "$t" e2e --log "$log" -- --test afos
    assert_eq 1 "$RC" "exit is E2E's (measured $RC)"
    assert_contains "$(cat "$STUB_DIR/ssh.$(last_ssh).remote")" "'bash' 'setup/scripts/e2e-podman.sh' '--source' '.' '--test' 'afos'" "e2e-podman.sh --source <synced tree> --test afos"
    assert_contains "$(cat "$FAKE_REMOTE_HOME/.suite-ran")" "source=$(remote_dir tr6-e2e)" "--source resolves to the synced tree"
    assert_eq "EXIT_CODE: 1" "$(tail -n 1 "$log")" "EXIT_CODE: 1"
}
run_test "e2e: e2e-podman.sh --source <the synced tree>, extra args (--test afos) pass through" test_e2e_command

# The owner, Q-1424-BUILDER-3 (2026-12-10, "Yes, on a Z8 pass"): a passing Z8 E2E counts for anti-lockout-check here
test_e2e_pass_writes_local_marker() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr8)
    export ANTILOCKOUT_E2E_MARKER="$TEST_TMPDIR/e2e-marker"; rm -f "$ANTILOCKOUT_E2E_MARKER"
    zg_run "$t" e2e --log "$log"
    assert_eq 0 "$RC" "E2E passed on the Z8 (measured $RC)"
    assert_eq 1 "$([[ -f "$ANTILOCKOUT_E2E_MARKER" ]] && echo 1 || echo 0)" "the local marker is written"
    assert_contains "$(cat "$ANTILOCKOUT_E2E_MARKER" 2>/dev/null)" "host=z8" "it names the Z8 as the host that ran it"
    assert_contains "$(cat "$ANTILOCKOUT_E2E_MARKER" 2>/dev/null)" "source=z8:" "and the synced tree it tested"
    assert_eq "EXIT_CODE: 0" "$(tail -n 1 "$log")" "EXIT_CODE: 0 stays the last line"
    unset ANTILOCKOUT_E2E_MARKER
}
run_test "e2e pass on the Z8 writes the local anti-lockout E2E marker (host and tree noted)" test_e2e_pass_writes_local_marker

test_no_marker_on_fail_or_other_suites() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr9)
    export ANTILOCKOUT_E2E_MARKER="$TEST_TMPDIR/e2e-marker"; rm -f "$ANTILOCKOUT_E2E_MARKER"
    FAKE_SUITE_RC=1 zg_run "$t" e2e --log "$log"
    assert_eq 0 "$([[ -f "$ANTILOCKOUT_E2E_MARKER" ]] && echo 1 || echo 0)" "a failed E2E writes no marker"
    zg_run "$t" runsh --log "$log"
    assert_eq 0 "$([[ -f "$ANTILOCKOUT_E2E_MARKER" ]] && echo 1 || echo 0)" "a passing run.sh writes no E2E marker"
    unset ANTILOCKOUT_E2E_MARKER
}
run_test "no marker for a failed E2E or for the other suites" test_no_marker_on_fail_or_other_suites

# ── transport failures: 255, a reason, the suite not run ─────────────────────
test_rsync_failure() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr7)
    FAKE_RSYNC_RC=12 zg_run "$t" runsh --log "$log"
    assert_eq 255 "$RC" "an rsync failure exits 255 (measured $RC)"
    assert_contains "$(cat "$log")" "rsync" "the log names the failed step"
    assert_contains "$(cat "$log")" "suite not run" "… and that the suite did not run"
    assert_file_not_exists "$FAKE_REMOTE_HOME/.suite-ran" "the suite never ran"
    assert_not_contains "$(cat "$STUB_DIR"/ssh.*.remote 2>/dev/null)" "run.sh" "no ssh call carried the suite"
    assert_eq "EXIT_CODE: 255" "$(tail -n 1 "$log")" "the last line is EXIT_CODE: 255"
}
run_test "rsync failure → EXIT_CODE: 255 with a reason line, suite not run" test_rsync_failure

test_ssh_failure() {
    zg_setup; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree tr8)
    FAKE_SSH_RC=255 zg_run "$t" afos --log "$log"
    assert_eq 255 "$RC" "an unreachable host exits 255 (measured $RC)"
    assert_contains "$(cat "$log")" "z8" "the log names the host"
    assert_not_contains "$(calls)" "rsync" "nothing is synced to a host that does not answer"
    assert_eq "EXIT_CODE: 255" "$(tail -n 1 "$log")" "EXIT_CODE: 255"
}
run_test "an unreachable host → EXIT_CODE: 255 before any rsync" test_ssh_failure

test_remote_git_failure() {
    zg_setup; local t log="$TEST_TMPDIR/g.log" real_git; t=$(zg_tree tr15); real_git=$(command -v git)
    # git fails only for `reset` inside the fake remote home; everywhere else it is the real git
    printf '#!/usr/bin/env bash\n[[ "$PWD" == "$FAKE_REMOTE_HOME"* && "$1" == reset ]] && { echo "fatal: bad object" >&2; exit 128; }\nexec %q "$@"\n' "$real_git" > "$STUB_DIR/git"
    chmod +x "$STUB_DIR/git"
    zg_run "$t" runsh --log "$log"
    assert_eq 255 "$RC" "a remote git setup failure exits 255 (measured $RC)"
    assert_contains "$(cat "$log")" "suite not run" "the log says the suite did not run"
    assert_contains "$(cat "$log")" "fatal: bad object" "git's own error is in the log"
    assert_file_not_exists "$FAKE_REMOTE_HOME/.suite-ran" "the suite never ran"
    assert_eq "EXIT_CODE: 255" "$(tail -n 1 "$log")" "EXIT_CODE: 255"
}
run_test "the remote cannot load the commit → EXIT_CODE: 255, git's error logged, suite not run" test_remote_git_failure

# ── overrides ────────────────────────────────────────────────────────────────
test_host_overrides() {
    zg_setup; local t; t=$(zg_tree tr9)
    Z8_GATE_HOST=nuc zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    assert_eq nuc "$(cat "$STUB_DIR/ssh.$(last_ssh).host")" "Z8_GATE_HOST beats the machine setting (z8)"
    assert_eq "ssh rsync rsync ssh " "$(calls)" "mkdir, tree, git history, suite"
    assert_contains "$(argv_of rsync 2)" "nuc:z8-gate/tr9-runsh/" "rsync targets the same host"
    Z8_GATE_HOST=nuc zg_run "$t" runsh --host z8b --log "$TEST_TMPDIR/b.log"
    assert_eq z8b "$(cat "$STUB_DIR/ssh.$(last_ssh).host")" "--host beats the env"
}
run_test "--host, Z8_GATE_HOST and the machine setting, in that order" test_host_overrides

# ── the gate host is a setting, no default (CFG-1424 B1) ─────────────────────
# zg_refusal_checks <log> — the common shape of a refusal for want of a host: exit 2, ONE line on stderr that says what
# to set, no ssh/rsync call, and the log's anchored last line EXIT_CODE: 2 (a waiter never reads an older run's)
zg_refusal_checks() {
    local log="$1"
    assert_eq 2 "$RC" "no gate host: exit 2 (measured $RC)"
    assert_eq 1 "$(printf '%s\n' "$ERR" | grep -c .)" "exactly one line on stderr (measured: '$ERR')"
    assert_contains "$ERR" "no gate host" "it says what is missing"
    assert_contains "$ERR" "--host" "it names --host"
    assert_contains "$ERR" "Z8_GATE_HOST" "it names the variable"
    assert_contains "$ERR" "setup/config/machines/" "it names where the machine setting lives"
    assert_eq "" "$(calls)" "nothing contacted, no host guessed (measured: '$(calls)')"
    assert_eq "EXIT_CODE: 2" "$(tail -n 1 "$log" 2>/dev/null)" "the log ends EXIT_CODE: 2"
}

test_no_host_setting_refuses() {
    zg_setup; zg_fleet ""; local t log="$TEST_TMPDIR/g.log"; t=$(zg_tree nh1)
    printf 'old run\nEXIT_CODE: 0\n' > "$log"
    zg_run "$t" runsh --log "$log"
    zg_refusal_checks "$log"
    assert_contains "$ERR" "gatebox" "it names this machine's overlay"
}
run_test "no host anywhere (overlay without the key): one-line refusal, exit 2, nothing contacted" test_no_host_setting_refuses

test_no_overlay_refuses_default_log() {
    zg_setup; unset FLEET_MACHINE; local t name log; t=$(zg_tree "nh$$y"); name="nh$$y-afos"; log="/tmp/z8-gate-$name.log"
    printf 'old run\nEXIT_CODE: 0\n' > "$log"
    MACHINE_OVERRIDE="some-laptop:someone" zg_run "$t" afos
    zg_refusal_checks "$log"
    assert_not_contains "$(cat "$log")" "old run" "the default log's previous run is replaced"
    rm -f "$log"
}
run_test "no machine overlay for this host and no env: refusal, and the DEFAULT log ends EXIT_CODE: 2" test_no_overlay_refuses_default_log

test_machine_setting_via_host_map() {
    zg_setup; zg_fleet buildbox; unset FLEET_MACHINE; local t; t=$(zg_tree hm1)
    printf '# test map\nbuild-pc*:me  gatebox\n' > "$TEST_TMPDIR/fleet/setup/config/machines/machine-map.conf"
    MACHINE_OVERRIDE="build-pc-7:me" zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    assert_eq 0 "$RC" "exit 0 (measured $RC; err: $ERR)"
    assert_eq buildbox "$(cat "$STUB_DIR/ssh.$(last_ssh).host" 2>/dev/null)" "the hostname maps to the overlay, whose setting names buildbox"
}
run_test "the machine is found through machine-map.conf (hostname:user), not only FLEET_MACHINE" test_machine_setting_via_host_map

test_bad_host_refused() {
    zg_setup; local t h; t=$(zg_tree bh1)
    for h in "-oProxyCommand=touch$TEST_TMPDIR/pwned" "two words" "host:22"; do
        zg_run "$t" runsh --host "$h" --log "$TEST_TMPDIR/a.log"
        assert_eq 2 "$RC" "host '$h' is refused (measured $RC)"
        assert_contains "$ERR" "not a valid ssh host" "says why for '$h'"
    done
    zg_fleet "-oProxyCommand=x"; zg_run "$t" runsh --log "$TEST_TMPDIR/b.log"
    assert_eq 2 "$RC" "an option-shaped host from the machine setting is refused too (measured $RC)"
    assert_eq "" "$(calls)" "nothing contacted (measured: '$(calls)')"
    assert_file_not_exists "$TEST_TMPDIR/pwned" "no ssh option was smuggled in"
}
run_test "a host that is option-shaped, has spaces or a colon is refused (exit 2, no call)" test_bad_host_refused

# This fleet's own setting: the real gate, resolving a WSL hostname through the real machine map, gates on z8 — the
# behaviour before the setting existed. Skipped where the map is not this fleet's (the public template has none).
test_this_fleets_wsl_setting() {
    zg_setup; unset FLEET_MACHINE; local t; t=$(zg_tree fw1)
    GATE="$REAL_GATE"
    MACHINE_OVERRIDE="DESKTOP-TEST:someone" zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    assert_eq 0 "$RC" "exit 0 (measured $RC; err: $ERR)"
    assert_eq z8 "$(cat "$STUB_DIR/ssh.$(last_ssh).host" 2>/dev/null)" "the WSL machine gates on z8, as before"
}
if [[ -f "$REPO_ROOT/setup/config/machines/machine-map.conf" && -f "$REPO_ROOT/setup/config/machines/wsl/settings.json" ]]; then
    run_test "this fleet's WSL machine setting names z8 (real gate, real machine map)" test_this_fleets_wsl_setting
else
    skip_test "this fleet's WSL machine setting names z8" "no machine-map.conf / wsl overlay here — not the owner's fleet"
fi

test_remote_base_override() {
    zg_setup; local t; t=$(zg_tree tr10)
    Z8_GATE_REMOTE_BASE='~/scratch/gates' zg_run "$t" afos --log "$TEST_TMPDIR/a.log"
    assert_eq 0 "$RC" "exit 0 (measured $RC; err: $ERR)"
    assert_eq "$FAKE_REMOTE_HOME/scratch/gates/tr10-afos" "$(sed -n 1p "$FAKE_REMOTE_HOME/.suite-ran")" "the suite ran under the base from Z8_GATE_REMOTE_BASE"
    assert_contains "$(argv_of rsync 2)" "z8:scratch/gates/tr10-afos/" "~/ becomes a home-relative path for rsync"
}
run_test "Z8_GATE_REMOTE_BASE moves the remote scratch dir (~/ is home-relative)" test_remote_base_override

test_default_log_path() {
    zg_setup; local t name log; t=$(zg_tree "dl$$x"); name="dl$$x-runsh"; log="/tmp/z8-gate-$name.log"
    rm -f "$log"
    zg_run "$t" runsh
    assert_file_exists "$log" "the default log is /tmp/z8-gate-<tree>-<suite>.log"
    assert_eq "EXIT_CODE: 0" "$(tail -n 1 "$log" 2>/dev/null)" "… ending EXIT_CODE: 0"
    assert_contains "$OUT" "$log" "stdout names the log"
    rm -f "$log"
}
run_test "the default log is /tmp/z8-gate-<tree>-<suite>.log" test_default_log_path

# ── what reaches the Z8 ──────────────────────────────────────────────────────
test_git_state_mirrored() {
    zg_setup; local t r sha; t=$(zg_tree tr11)
    echo "edited" >> "$t/README"; echo "new" > "$t/untracked.txt"; echo "token" > "$t/secret.txt"
    git -C "$t" config remote.origin.url "https://user:tok@example.invalid/x.git"
    sha=$(git -C "$t" rev-parse HEAD)
    zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    r=$(remote_dir tr11-runsh)
    assert_eq "$sha" "$(git -C "$r" rev-parse HEAD 2>&1)" "the remote HEAD is the local HEAD"
    assert_contains "$(git -C "$r" status --porcelain 2>&1)" " M README" "an uncommitted edit shows as one (working tree synced, index from HEAD)"
    assert_file_exists "$r/untracked.txt" "untracked, not ignored files go"
    assert_file_not_exists "$r/secret.txt" "git-ignored files stay here"
    assert_not_contains "$(cat "$r/.git/config" 2>/dev/null)" "tok@" "the repo config (remote URL with a credential) is not copied"
    zg_run "$t" runsh --log "$TEST_TMPDIR/b.log"
    assert_eq 0 "$RC" "a second run over the same scratch dir works (measured $RC; err: $ERR)"
}
run_test "git: remote HEAD = local HEAD, edits and untracked files synced, ignored files and .git/config not" test_git_state_mirrored

test_worktree_tree() {
    zg_setup; local t w r sha; t=$(zg_tree tr12); w="$TEST_TMPDIR/src/wt12"
    git -C "$t" worktree add -q -b wt-branch "$w"
    echo "on the branch" > "$w/branch.txt"; git -C "$w" add branch.txt; git -C "$w" commit -qm branch
    sha=$(git -C "$w" rev-parse HEAD)
    zg_run "$w" runsh --log "$TEST_TMPDIR/a.log"
    assert_eq 0 "$RC" "a linked worktree gates (measured $RC; err: $ERR)"
    r=$(remote_dir wt12-runsh)
    assert_eq "$sha" "$(git -C "$r" rev-parse HEAD 2>&1)" "the remote HEAD is the worktree's commit"
    assert_eq "wt-branch" "$(git -C "$r" symbolic-ref --short HEAD 2>&1)" "… on the worktree's branch"
    assert_eq "" "$(git -C "$r" status --porcelain 2>&1)" "a clean worktree is clean there"
}
run_test "a linked git worktree: its HEAD and branch reach the Z8 (the .git file is not copied)" test_worktree_tree

test_npm_prep_once() {
    zg_setup; local t; t=$(zg_tree tr13)
    mkdir -p "$t/afd/server"; echo '{"dependencies":{}}' > "$t/afd/server/package.json"; echo '{}' > "$t/afd/server/package-lock.json"
    zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    assert_contains "$(cat "$STUB_DIR/npm.calls" 2>/dev/null)" "ci --prefix afd/server" "runsh installs afd/server's deps on the Z8"
    zg_run "$t" runsh --log "$TEST_TMPDIR/b.log"
    assert_eq 1 "$(wc -l < "$STUB_DIR/npm.calls")" "an unchanged lockfile (and node) installs only once"
    zg_run "$t" afos --log "$TEST_TMPDIR/c.log"
    assert_eq 1 "$(wc -l < "$STUB_DIR/npm.calls")" "afos never runs npm"
}
run_test "runsh: npm ci for afd/server once per lockfile + node version; afos never" test_npm_prep_once

# nvm's node is not on a non-interactive ssh PATH (the Z8, measured 2026-12-10): the newest nvm bin goes first
test_nvm_path_prefix() {
    zg_setup; local t v ran; t=$(zg_tree tr14)
    zg_run "$t" runsh --log "$TEST_TMPDIR/a.log"
    ran=$(cat "$FAKE_REMOTE_HOME/.suite-ran")
    assert_contains "$ran" "PATH=$STUB_DIR:" "without an nvm dir PATH is left as it is"
    assert_not_contains "$ran" "$FAKE_REMOTE_HOME/.nvm" "… and adds no nvm dir of its own (an inherited one, e.g. when run.sh itself runs under z8-gate on the Z8, is not ours)"
    for v in v9.11.2 v22.23.5 v20.19.0; do
        mkdir -p "$FAKE_REMOTE_HOME/.nvm/versions/node/$v/bin"
        printf '#!/usr/bin/env bash\necho %s\n' "$v" > "$FAKE_REMOTE_HOME/.nvm/versions/node/$v/bin/node"
        chmod +x "$FAKE_REMOTE_HOME/.nvm/versions/node/$v/bin/node"
    done
    zg_run "$t" runsh --log "$TEST_TMPDIR/b.log"
    ran=$(cat "$FAKE_REMOTE_HOME/.suite-ran")
    assert_contains "$ran" "PATH=$FAKE_REMOTE_HOME/.nvm/versions/node/v22.23.5/bin:$STUB_DIR:" "the newest nvm bin by VERSION (not v9 by text) is first"
    assert_contains "$ran" "node=$FAKE_REMOTE_HOME/.nvm/versions/node/v22.23.5/bin/node" "the suite's node is nvm's"
    zg_run "$t" e2e --log "$TEST_TMPDIR/c.log"
    assert_contains "$(cat "$FAKE_REMOTE_HOME/.suite-ran")" "PATH=$FAKE_REMOTE_HOME/.nvm/versions/node/v22.23.5/bin:" "every suite gets it, not only runsh"
}
run_test "the newest ~/.nvm/versions/node/*/bin goes first on the remote PATH; PATH untouched without nvm" test_nvm_path_prefix

# ── the afx verb ─────────────────────────────────────────────────────────────
test_afx_verb() {
    local out
    out=$(CONFIG_REPO="$REPO_ROOT" bash "$REPO_ROOT/setup/scripts/afx.sh" --which z8-gate 2>&1)
    assert_eq "$REAL_GATE" "$out" "afx z8-gate resolves to setup/scripts/z8-gate.sh"
    out=$(CONFIG_REPO="$REPO_ROOT" bash "$REPO_ROOT/setup/scripts/afx.sh" --list 2>&1)
    assert_contains "$out" "z8-gate" "afx --list shows it"
}
run_test "afx z8-gate dispatches to the script and is listed" test_afx_verb

suite_summary
