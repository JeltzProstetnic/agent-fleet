#!/usr/bin/env bash
# Tests for CFG-1794 (owner-approved 2026-12-26, lrn F2): the care watch saw idle sessions only on its own machine — a
# session idle on the other machine got no CARE_IDLE here, and a hand scan dropped it assuming the other caretaker had it.
# Now lib-care-remote.sh:
#   care_remote_fetch         (outside the care lock, before each scan) every OTHER machine in AFOS's machines.json that has
#                             a host is asked for its read-only `snapshot` over the forced-command key (the CARE_REMOTE_RUNNER
#                             stand-in in tests); the sessions are cached in $CARE_D/remote.<machine>: "at <epoch>", then
#                             "<label> <pid> <sid> <idle-since epoch|-> <caretaker 0|1>". Unreachable: nothing written, silent.
#   care_remote_idle_events   (under the lock, with the local idle lines) from caches younger than CARE_REMOTE_FRESH s:
#                             CARE_IDLE_<label>_<min> <mode> (on <machine>, pid <pid>) at CARE_IDLE_MIN and every CARE_IDLE_MIN
#                             while it stays idle, exactly as the local line; never the other machine's caretaker, a busy
#                             session or one outside the care scope. Marks "ridle <machine> <sid> <n>" in the watch's S.
# Fakes only.
source "$(dirname "$0")/test-helpers.sh"
suite_header "care watch: idle sessions on the other machines (CFG-1794)"

T0=1798400000

setup_env() {
    export CARE_D="$TEST_TMPDIR/care.d" CARE_PEER_THIS=z8 CARE_PEER_MACHINES="$TEST_TMPDIR/machines.json"
    export CARE_REMOTE_RUNNER="$TEST_TMPDIR/runner" CARE_MODE_FILE="$TEST_TMPDIR/care.mode" CALLS_FILE="$TEST_TMPDIR/calls"
    export SNAP_FILE="$TEST_TMPDIR/snap.json"
    mkdir -p "$CARE_D"; : > "$TEST_TMPDIR/seen"
    printf '{"this": "z8", "machines": [{"id": "z8"}, {"id": "wsl", "host": "wsl", "key": "~/k"}, {"id": "deck", "user": "deck"}]}\n' \
        > "$CARE_PEER_MACHINES"
    cat > "$CARE_REMOTE_RUNNER" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; echo "$1 $2" >> "$CALLS_FILE"
[ -n "${RUNNER_RC:-}" ] && exit "$RUNNER_RC"
python3 -c 'import json,sys; print(json.dumps({"ok": True, "rc": 0, "out": open(sys.argv[1]).read(), "err": ""}))' "$SNAP_FILE"
EOF
    chmod +x "$CARE_REMOTE_RUNNER"
}

# snap <session json>… — the other machine's snapshot (its `out`), sessions as given
snap() { local IFS=,; printf '{"v": 1, "machine": "wsl", "sessions": [%s]}' "$*" > "$SNAP_FILE"; }
sess() {   # <project> <pid> <status> <idle_s|null> [caretaker true|false]
    printf '{"project": "%s", "pid": %s, "sid": "%s:abc", "status": "%s", "idle_s": %s, "caretaker": %s}' \
        "$1" "$2" "$2" "$3" "$4" "${5:-false}"
}

# poll <now> — fetch, then the events as the watch runs them (S from and back into the seen file); OUT = the lines
poll() {
    OUT=$(CARE_NOW="$1" bash -c '
        r="$1"; seen="$2"
        source "$r/global/hooks/lib-care.sh" && source "$r/global/hooks/lib-care-ledger.sh" && source "$r/global/hooks/lib-care-restart.sh" && source "$r/global/hooks/lib-care-idle.sh" \
            && source "$r/global/hooks/lib-care-mode.sh" && source "$r/global/hooks/lib-care-remote.sh" || exit 9
        declare -A S=(); LIVE=()
        while IFS= read -r l; do [[ -n "$l" ]] && S["$l"]=1; done < "$seen"
        care_remote_fetch
        care_remote_idle_events
        { (( ${#S[@]} == 0 )) || printf "%s\n" "${!S[@]}"; } > "$seen"' _ "$REPO_ROOT" "$TEST_TMPDIR/seen" 2>&1)
    echo "    measured: [$OUT] calls=[$(tr '\n' ';' < "$CALLS_FILE" 2>/dev/null)]"
}

test_remote_idle_is_told() {
    setup_env
    snap "$(sess proj-a 3306162 idle 1900)" "$(sess proj-b 3311 busy null)" "$(sess fleet-care 3339632 idle 4000 true)"
    poll "$T0"
    assert_contains "$OUT" "CARE_IDLE_proj-a_31" "a session idle 31 min on the other machine is told" || return 1
    assert_contains "$OUT" "(on wsl, pid 3306162)" "naming the machine and the pid" || return 1
    assert_not_contains "$OUT" "proj-b" "a busy session is not" || return 1
    assert_not_contains "$OUT" "fleet-care" "the other machine's caretaker is not" || return 1
    assert_eq "wsl snapshot;" "$(tr '\n' ';' < "$CALLS_FILE")" "only the other machine with a host is asked, with the snapshot verb"
}
run_test "an idle session on another machine gets its CARE_IDLE line, naming the machine" test_remote_idle_is_told

test_repeats_like_local() {
    setup_env
    snap "$(sess proj-a 3306162 idle 1900)"; poll "$T0"
    snap "$(sess proj-a 3306162 idle 2020)"; poll "$((T0 + 120))"
    assert_eq "" "$OUT" "the same stretch two minutes later: silent" || return 1
    snap "$(sess proj-a 3306162 idle 3700)"; poll "$((T0 + 1800))"
    assert_contains "$OUT" "CARE_IDLE_proj-a_61" "again at the next half hour" || return 1
    snap "$(sess proj-a 3306162 idle 60)"; poll "$((T0 + 2000))"
    assert_eq "" "$OUT" "a new turn ends the stretch, silently" || return 1
    snap "$(sess proj-a 3306162 idle 1850)"; poll "$((T0 + 3800))"
    assert_contains "$OUT" "CARE_IDLE_proj-a_30" "a new stretch is told again at 30"
}
run_test "the remote line repeats every half hour and restarts with a new stretch, like the local one" test_repeats_like_local

test_remote_idle_carries_orders() {   # CFG-1801: the remote CARE_IDLE line carries the project's open ledger orders too
    setup_env
    export CARE_LEDGER_FILE="$TEST_TMPDIR/docs/pending-care-x.md"; mkdir -p "$TEST_TMPDIR/docs"
    printf '<!-- Action: present -->\n## Ledger\n- L-73 · trigger: always · action: proj-a never idle · order: o\n- L-74 · trigger: always · action: proj-b only · order: o\n' > "$CARE_LEDGER_FILE"
    snap "$(sess proj-a 3306162 idle 1900)"; poll "$T0"
    unset CARE_LEDGER_FILE
    assert_contains "$OUT" "$(printf 'CARE_IDLE_proj-a_31 save+warm (on wsl, pid 3306162)\nCARE_IDLE_ORDER_proj-a L-73: proj-a never idle')" "the order line follows the remote idle line" || return 1
    assert_not_contains "$OUT" "L-74" "another project's order is not"
}
run_test "a remote idle line is followed by the project's open ledger orders (CFG-1801)" test_remote_idle_carries_orders

test_unreachable_is_silent() {
    setup_env
    snap "$(sess proj-a 3306162 idle 1900)"
    RUNNER_RC=255 poll "$T0"
    assert_eq "" "$OUT" "an unreachable machine: no line, no error"
}
run_test "an unreachable machine is silent" test_unreachable_is_silent

test_stale_cache_is_ignored() {
    setup_env
    snap "$(sess proj-a 3306162 idle 100)"; poll "$T0"
    snap "$(sess proj-a 3306162 idle 1900)"
    RUNNER_RC=255 poll "$((T0 + 3600))"
    assert_eq "" "$OUT" "an old cache (the machine stopped answering) tells nothing"
}
run_test "a cache older than CARE_REMOTE_FRESH tells nothing" test_stale_cache_is_ignored

test_scope_applies() {
    setup_env
    snap "$(sess proj-a 3306162 idle 1900)" "$(sess proj-b 4000 idle 1900)"
    CARE_SCOPE="proj-b" poll "$T0"
    assert_contains "$OUT" "CARE_IDLE_proj-b_31" "a scoped project is told" || return 1
    assert_not_contains "$OUT" "proj-a" "one outside the care scope is not"
}
run_test "the care scope applies to remote sessions too" test_scope_applies

test_garbage_answer_is_silent() {
    setup_env
    printf 'not json' > "$SNAP_FILE"
    poll "$T0"
    assert_eq "" "$OUT" "a garbage snapshot: no line, no error"
}
run_test "a garbage snapshot is silent" test_garbage_answer_is_silent

test_watch_needs_the_lib() {
    setup_env
    mkdir -p "$TEST_TMPDIR/libs"
    cp "$REPO_ROOT"/global/hooks/lib-care.sh "$REPO_ROOT"/global/hooks/lib-care-{match,ledger,restart,peer,order,idle,mode,agentwait}.sh "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$REPO_ROOT/setup/scripts/care-watch.sh" 2>&1) || RC=$?
    echo "    measured: rc=$RC out=[${OUT:0:200}]"
    assert_eq 2 "$RC" "a deploy without lib-care-remote.sh: the watch does not run" || return 1
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-remote.sh" "naming it"
}
run_test "the watch is CARE_WATCH_BROKEN without lib-care-remote.sh" test_watch_needs_the_lib

suite_summary
