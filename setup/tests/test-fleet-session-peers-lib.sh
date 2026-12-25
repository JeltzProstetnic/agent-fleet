#!/usr/bin/env bash
# Tests for setup/scripts/fleet-session-peers-lib.sh + fleet-session-peers.py (CFG-1731): fleet-session.sh's send / read / list
# reach a session that runs on the fleet's OTHER machine, over the AFOS hop (ssh with the pair's key → that machine's
# afos-remote.sh → its fleet-session.sh), and "no live session" is said only when no machine runs it.
# Hermetic: a fixture machines config, a FAKE ssh that records its argv and runs the REAL afos-remote.sh as the forced command
# (SSH_ORIGINAL_COMMAND = the verb) with a stub fleet-session.sh for the remote side (records each call and the env it got),
# a stub remote-session.sh for the local side, a fixture /proc (lib-remote-session-fixture.sh). Nothing is typed anywhere.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

FS="$REPO_ROOT/setup/scripts/fleet-session.sh"
AR="$REPO_ROOT/setup/scripts/afos-remote.sh"
suite_header "fleet-session.sh — send / read / list reach the machine where the session runs (CFG-1731)"

q_setup() {
    a_setup
    export HOME="$TEST_TMPDIR/home"; mkdir -p "$HOME/.claude/logs" "$HOME/.config/afos"
    export RS_REGISTRY="$TEST_TMPDIR/registry.md" FLEET_SESSION_CONF="$TEST_TMPDIR/none.conf" RS_GATE_LOG="$TEST_TMPDIR/gate.log"
    printf '| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n| alpha | P1 | — | `~/alpha` | | x | code | active | |\n| demoproj | P1 | — | `~/demoproj` | | x | code | active | |\n' > "$RS_REGISTRY"
    export FLEET_SESSION_MACHINES="$HOME/.config/afos/machines.json"
    cat > "$FLEET_SESSION_MACHINES" << 'EOF'
{"this": "wsl", "machines": [{"id": "wsl", "label": "WSL"}, {"id": "z8", "label": "Z8", "host": "z8", "user": "u", "key": "~/.ssh/afos_z8"}]}
EOF
    # the local remote-session.sh: scripted (default: no local session, as rs_resolve says it)
    export FLEET_SESSION_RS="$TEST_TMPDIR/rs-stub" Q_LOCAL="$TEST_TMPDIR/local"; : > "$Q_LOCAL.calls"
    printf '2\n' > "$Q_LOCAL.rc"; printf "remote-session: no live claude session has project 'demoproj'\n" > "$Q_LOCAL.err"; : > "$Q_LOCAL.out"
    cat > "$FLEET_SESSION_RS" << 'EOF'
#!/usr/bin/env bash
printf '%s|' "$@" >> "$Q_LOCAL.calls"; echo >> "$Q_LOCAL.calls"
cat "$Q_LOCAL.out"; cat "$Q_LOCAL.err" >&2; exit "$(cat "$Q_LOCAL.rc")"
EOF
    # the fake ssh: records argv; host "down" = unreachable; else the real afos-remote.sh with the verb as the forced command
    export FLEET_SESSION_SSH="$TEST_TMPDIR/ssh" Q_SSH="$TEST_TMPDIR/ssh.calls" Q_REMOTE="$TEST_TMPDIR/remote"; : > "$Q_SSH"
    cat > "$FLEET_SESSION_SSH" << EOF
#!/usr/bin/env bash
printf '%s ' "\$@" >> "\$Q_SSH"; echo >> "\$Q_SSH"
verb="\${@: -1}" host="\${@: -2:1}"
[[ "\$host" == *down* ]] && { cat > /dev/null; echo "ssh: connect to host \${host#*@} port 22: Connection timed out" >&2; exit 255; }
SSH_ORIGINAL_COMMAND="\$verb" AFOS_REMOTE_FS="$TEST_TMPDIR/remote-fs" AFOS_REMOTE_LOG="$TEST_TMPDIR/afos-remote.log" exec bash "$AR"
EOF
    chmod +x "$FLEET_SESSION_SSH" "$FLEET_SESSION_RS"
    # the remote fleet-session.sh: records argv + the peers switch it got; list / send / read answer from fixture files
    : > "$Q_REMOTE.calls"; printf 'demoproj: idle, pid 4242, context 30 %%\n' > "$Q_REMOTE.list"; : > "$Q_REMOTE.rc"
    cat > "$TEST_TMPDIR/remote-fs" << 'EOF'
#!/usr/bin/env bash
echo "$* | peers=${FLEET_SESSION_PEERS:-unset}" >> "$Q_REMOTE.calls"
rc=$(cat "$Q_REMOTE.rc"); [[ "$1" == list ]] && { cat "$Q_REMOTE.list"; exit 0; }
[[ -n "$rc" ]] && { echo "fleet-session: $(cat "$Q_REMOTE.err")" >&2; exit "$rc"; }
case "$1" in send) echo "sent to $2 (pid 4242)" ;; read) printf 'The run finished.\nNo errors.\n' ;; esac
EOF
    chmod +x "$TEST_TMPDIR/remote-fs"
    unset FLEET_SESSION_PEERS SSH_ORIGINAL_COMMAND SSH_CONNECTION
}
q_teardown() { unset RS_REGISTRY FLEET_SESSION_CONF RS_GATE_LOG FLEET_SESSION_MACHINES FLEET_SESSION_RS FLEET_SESSION_SSH Q_LOCAL Q_SSH Q_REMOTE; a_teardown; }
q_run() { RC=0; OUT=$(env -u TMUX bash "$FS" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
remote_calls() { cat "$Q_REMOTE.calls"; }

test_send_routed() {
    q_setup
    q_run send demoproj "start the tease" --ordered "tell demoproj to start the tease"
    assert_eq 0 "$RC" "exit 0 (err: $ERR)"
    assert_eq "sent to demoproj (pid 4242) (on Z8)" "$OUT" "the other machine's answer, named"
    assert_contains "$(remote_calls)" "send demoproj start the tease --ordered tell demoproj to start the tease | peers=off" \
        "the remote fleet-session.sh sends it with the user's words (its gate logs them there), peers switched off there"
    assert_contains "$(cat "$Q_SSH")" "-o BatchMode=yes -o ConnectTimeout=3 -o IdentitiesOnly=yes -i $HOME/.ssh/afos_z8 u@z8 send" \
        "over the pair's key, no prompt, the verb as the whole remote command"
    assert_contains "$(cat "$Q_LOCAL.calls")" "demoproj|send|start the tease|--ordered|" "the local machine was asked first"
    q_teardown
}
run_test "send: no local session → sent on the machine where it runs, named in the answer" test_send_routed

test_send_nowhere() {
    q_setup
    : > "$Q_REMOTE.list"
    q_run send demoproj "hi" --ordered "say hi"
    assert_eq 2 "$RC" "exit 2: no machine runs it"
    assert_contains "$ERR" "no live claude session has project 'demoproj'" "the local refusal, unchanged — the caller files to the inbox"
    assert_not_contains "$(remote_calls)" "send" "nothing sent anywhere"
    q_teardown
}
run_test "send: no machine runs it → 'no live session', exit 2, nothing sent" test_send_nowhere

test_send_unreachable() {
    q_setup
    sed -i 's/"host": "z8"/"host": "z8down"/' "$FLEET_SESSION_MACHINES"
    q_run send demoproj "hi" --ordered "say hi"
    assert_eq 2 "$RC" "exit 2"
    assert_contains "$ERR" "no live claude session has project 'demoproj' (Z8 did not answer (ssh: connect to host z8down port 22: Connection timed out))" \
        "the refusal says which machine could not be asked"
    q_teardown
}
run_test "send: the other machine does not answer → 'no live session' naming it" test_send_unreachable

test_send_refused_there() {
    q_setup
    echo 3 > "$Q_REMOTE.rc"; echo "refused: pid 4242 shows a dialog (permission)" > "$Q_REMOTE.err"
    q_run send demoproj "hi" --ordered "say hi"
    assert_eq 3 "$RC" "its exit code passes through"
    assert_eq "fleet-session: refused: pid 4242 shows a dialog (permission) (on Z8)" "$ERR" "its refusal, named"
    q_teardown
}
run_test "send: refused over there → that refusal and exit code, named" test_send_refused_there

test_send_local_first() {
    q_setup
    echo 0 > "$Q_LOCAL.rc"; echo "remote-session: send done: pid 77" > "$Q_LOCAL.err"
    q_run send demoproj "hi" --ordered "say hi"
    assert_eq 0 "$RC" "exit 0"
    assert_eq "sent to demoproj (pid 77)" "$OUT" "the local answer, unchanged"
    assert_eq "" "$(cat "$Q_SSH")" "no other machine asked"
    q_teardown
}
run_test "send: a local session → sent here, no hop" test_send_local_first

test_read_routed() {
    q_setup
    q_run read demoproj --wait 5
    assert_eq 0 "$RC" "exit 0 (err: $ERR)"
    assert_eq $'The run finished.\nNo errors.' "$OUT" "the reply, verbatim"
    assert_contains "$(remote_calls)" "read demoproj --wait 5 | peers=off" "read with its wait, over there"
    q_run read 4242
    assert_eq 2 "$RC" "a pid is this machine's only"; assert_eq 0 "$(grep -c ' read 4242' "$Q_REMOTE.calls")" "never sent on"
    q_teardown
}
run_test "read: no local session → the reply from the machine where it runs; a pid stays local" test_read_routed

test_list_both() {
    q_setup
    local a; a=$(a_spawn_in "$CC" claude /dev/pts/40 "$HOME/alpha" claude)
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"%s","status":"busy","kind":"interactive","entrypoint":"cli"}\n' "$a" "$a" "$HOME/alpha" > "$CC/sessions/$a.json"
    q_run list
    assert_eq 0 "$RC" "exit 0"
    assert_eq "alpha: busy, pid $a"$'\n'"on Z8: demoproj: idle, pid 4242, context 30 %" "$OUT" "this machine's sessions, then the other machine's, named"
    : > "$Q_REMOTE.list"; kill "$a"; wait "$a" 2>/dev/null
    q_run list
    assert_eq "no live sessions" "$OUT" "none anywhere: as before"
    sed -i 's/"host": "z8"/"host": "z8down"/' "$FLEET_SESSION_MACHINES"
    q_run list
    assert_eq 0 "$RC" "an unreachable machine does not fail the list"
    assert_contains "$OUT" "on Z8: not reachable (Z8 did not answer" "and is named"
    q_teardown
}
run_test "list: this machine's sessions, then the other machine's as 'on <label>: …'" test_list_both

test_peers_off() {
    q_setup
    FLEET_SESSION_PEERS=off q_run send demoproj "hi" --ordered "say hi"
    assert_eq 2 "$RC" "FLEET_SESSION_PEERS=off: local only"
    SSH_ORIGINAL_COMMAND=send q_run list
    assert_eq "no live sessions" "$OUT" "inside a forced command: local only (a hop never hops back)"
    rm -f "$FLEET_SESSION_MACHINES"; q_run read demoproj
    assert_eq 2 "$RC" "no machines config: local only"
    assert_eq "" "$(cat "$Q_SSH")" "no ssh in any of them"
    q_teardown
}
run_test "never asked: FLEET_SESSION_PEERS=off, inside ssh, without a machines config" test_peers_off

test_afos_remote_verbs() {
    q_setup
    local out rc
    out=$(printf '{"x": 1}' | SSH_ORIGINAL_COMMAND=list AFOS_REMOTE_FS="$TEST_TMPDIR/remote-fs" AFOS_REMOTE_LOG="$TEST_TMPDIR/l" bash "$AR"); rc=$?
    assert_eq 2 "$rc" "list takes no argument"; assert_contains "$out" "unknown argument" "refused by name"
    out=$(printf '{"project": "demoproj", "wait": "5; rm"}' | SSH_ORIGINAL_COMMAND=read AFOS_REMOTE_FS="$TEST_TMPDIR/remote-fs" AFOS_REMOTE_LOG="$TEST_TMPDIR/l" bash "$AR"); rc=$?
    assert_eq 2 "$rc" "read's wait must be a number"
    out=$(printf '{"project": "demoproj", "wait": 9999}' | SSH_ORIGINAL_COMMAND=read AFOS_REMOTE_FS="$TEST_TMPDIR/remote-fs" AFOS_REMOTE_LOG="$TEST_TMPDIR/l" bash "$AR"); rc=$?
    assert_eq 2 "$rc" "and at most 600 s"
    out=$(printf '{"project": "demoproj"}' | SSH_ORIGINAL_COMMAND=read AFOS_REMOTE_FS="$TEST_TMPDIR/remote-fs" AFOS_REMOTE_LOG="$TEST_TMPDIR/l" bash "$AR"); rc=$?
    assert_eq 0 "$rc" "read {project} runs"; assert_contains "$(remote_calls)" "read demoproj | peers=off" "as fleet-session.sh read <project>"
    q_teardown
}
run_test "afos-remote.sh: the list and read verbs, their arguments checked" test_afos_remote_verbs

# the forced-command surface of the two new verbs, case by case (CFG-1738 review): every shape the validator's other verbs
# refuse is refused here too, the argv is exact, the body never reaches fleet-session.sh's stdin, nothing runs on a refusal
test_afos_remote_list_read_refusals() {
    q_setup
    local stub="$TEST_TMPDIR/rec-fs" rc body
    printf '#!/usr/bin/env bash\nprintf "%%s\\0" "$@" > "%s/rec.argv"; cat > "%s/rec.stdin"\n' "$TEST_TMPDIR" "$TEST_TMPDIR" > "$stub"; chmod +x "$stub"
    ar_v() { rc=0; printf '%s' "$2" | SSH_ORIGINAL_COMMAND="$1" AFOS_REMOTE_FS="$stub" AFOS_REMOTE_LOG="$TEST_TMPDIR/l" bash "$AR" > /dev/null 2>&1 || rc=$?; }
    argv() { tr '\0' '|' < "$TEST_TMPDIR/rec.argv"; }
    while IFS= read -r body; do
        rm -f "$TEST_TMPDIR/rec.argv"; ar_v read "$body"
        assert_eq 2 "$rc" "read refuses $body"
        [[ ! -f "$TEST_TMPDIR/rec.argv" ]]; assert_eq 0 "$?" "nothing ran for $body"
    done << 'EOF'
{}
{"wait": 5}
{"project": "-x"}
{"project": "--wait"}
{"project": "../etc"}
{"project": "a/b"}
{"project": "demoproj\n"}
{"project": "demoproj; id"}
{"project": ""}
{"project": 7}
{"project": "demoproj", "wait": true}
{"project": "demoproj", "wait": -1}
{"project": "demoproj", "wait": 601}
{"project": "demoproj", "wait": 1.5}
{"project": "demoproj", "wait": "5"}
{"project": "demoproj", "text": "hi"}
{"project": "demoproj", "ordered": "go"}
["demoproj"]
not json
EOF
    for body in '{"project": "demoproj"}' '[]' '{"ordered": "x"}' '"list"'; do
        rm -f "$TEST_TMPDIR/rec.argv"; ar_v list "$body"
        assert_eq 2 "$rc" "list refuses $body"; [[ ! -f "$TEST_TMPDIR/rec.argv" ]]; assert_eq 0 "$?" "nothing ran for list $body"
    done
    ar_v list '{}'; assert_eq 0 "$rc" "list {} runs"; assert_eq "list|" "$(argv)" "as fleet-session.sh list alone"
    assert_eq "" "$(cat "$TEST_TMPDIR/rec.stdin")" "the body is not on its stdin"
    ar_v read '{"project": "demoproj", "wait": 0}'; assert_eq 0 "$rc"; assert_eq "read|demoproj|--wait|0|" "$(argv)" "read with wait: exact argv"
    ar_v read '{"project": "demoproj"}'; assert_eq "read|demoproj|" "$(argv)" "read without wait: no --wait"
    assert_eq "" "$(cat "$TEST_TMPDIR/rec.stdin")" "the body is not on read's stdin"
    for v in 'list ' 'read;id' 'READ' 'read demoproj' 'list
'; do
        rm -f "$TEST_TMPDIR/rec.argv"; ar_v "$v" '{}'
        assert_eq 2 "$rc" "verb '$v' is not an exact match: refused"; [[ ! -f "$TEST_TMPDIR/rec.argv" ]]; assert_eq 0 "$?" "nothing ran"
    done
    unset -f ar_v argv
    q_teardown
}
run_test "afos-remote.sh: list/read refuse every shape the other verbs refuse, argv exact, stdin empty" test_afos_remote_list_read_refusals

test_structure() {
    local f n
    for f in fleet-session.sh fleet-session-peers-lib.sh fleet-session-list-lib.sh fleet-session-read-lib.sh afos-remote.sh; do
        n=$(wc -l < "$REPO_ROOT/setup/scripts/$f"); assert_eq 1 "$(( n < 600 ))" "$f under 600 lines (measured $n)"
        bash -n "$REPO_ROOT/setup/scripts/$f"; assert_eq 0 "$?" "$f parses"
    done
    python3 -m py_compile "$REPO_ROOT/setup/scripts/fleet-session-peers.py"; assert_eq 0 "$?" "fleet-session-peers.py compiles"
    assert_contains "$(cat "$REPO_ROOT/setup/scripts/afos-remote.sh")" "FLEET_SESSION_PEERS=off" "afos-remote.sh switches the peers off for what it runs"
}
run_test "structure: sizes, syntax, the recursion guard" test_structure

suite_summary
