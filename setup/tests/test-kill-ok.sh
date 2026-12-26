#!/usr/bin/env bash
# Tests for setup/scripts/kill-ok.sh — the consent-gated override of kill-guard.sh (Q-CFG-KILLOK, 2026-12-25:
# "we need a way for at least a caretaker session on my command to overrule the kill guard"; CFG-1764 review rounds 1+2).
#
# kill, ps, ssh, uname and getent are FAKES on PATH: no test signals a real process or reaches a real host, and the
# record lives under a fake home. The test shell re-executes itself with argv[0] "claude", so every kill-ok it runs has
# a Claude Code-looking ancestor — this shell — whose pid and start time the fixtures stamp, as consent-record.sh stamps
# the real one. Run: bash setup/tests/test-kill-ok.sh
if [ -z "${KO_TEST_AS_CC:-}" ]; then KO_TEST_AS_CC=1 exec -a claude bash "$0" "$@"; fi
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/kill-ok.sh"
GUARD="$REPO_ROOT/global/hooks/kill-guard.sh"
REG_LIB="$REPO_ROOT/setup/scripts/launch-registry.sh"
REAL_PS="$(type -P ps)"; REAL_UNAME="$(type -P uname)"; REAL_GETENT="$(type -P getent)"

suite_header "kill-ok.sh (consent-gated kill override)"

proc_start() { sed 's/.*) //' "/proc/$1/stat" | awk '{print $20}'; }   # /proc stat field 22, as launch-registry.sh reads it
CC_STAMP=""   # set by ko_setup: the fixture's Claude Code ancestor = this test shell

# ── fixtures ──────────────────────────────────────────────────────────────────
# Fake ps: the probe (`-o pid=,comm=,args= -p a,b`) answers from $FAKE_PS_TABLE ("pid comm args…" lines); every other
# query goes to the real ps, so the ancestor walk is real. Fake kill: logs every call, `-0` answers from $FAKE_ALIVE,
# TERM removes a pid from it unless listed in $FAKE_STUBBORN, KILL always does. Fake ssh: records argv; a probe payload is
# evaluated here (the fake ps answers; the fake uname says $FAKE_SSH_UNAME, default remotehost), any other payload is
# only recorded and answered with $FAKE_SSH_REPLY; FAKE_SSH_FAIL=hostkey fails like OpenSSH does. Fake uname -n says
# $FAKE_UNAME_N (default testhost); fake getent passwd names $FAKE_HOME as this uid's home.
ko_setup() {
    local bin="$TEST_TMPDIR/bin"; mkdir -p "$bin" "$TEST_TMPDIR/ssh"
    export FAKE_HOME="$TEST_TMPDIR/home" REAL_PS REAL_UNAME REAL_GETENT
    export FAKE_PS_TABLE="$TEST_TMPDIR/ps.table" FAKE_ALIVE="$TEST_TMPDIR/alive" FAKE_STUBBORN="$TEST_TMPDIR/stubborn"
    export FAKE_KILL_LOG="$TEST_TMPDIR/kill.log" FAKE_SSH_DIR="$TEST_TMPDIR/ssh" FAKE_SSH_REPLY="" FAKE_SSH_FAIL=""
    unset FAKE_UNAME_N FAKE_SSH_UNAME KILL_OK_HOSTNAME KILL_OK_LOG FLEET_CONSENT_LOG CC_SESSION_ID CLAUDE_CODE_SESSION_ID
    printf '4242 sleep\n4243 python3\n7777 claude\n' > "$FAKE_PS_TABLE"
    printf '4242\n4243\n7777\n' > "$FAKE_ALIVE"; : > "$FAKE_STUBBORN"; : > "$FAKE_KILL_LOG"
    cat > "$bin/ps" <<'EOF'
#!/usr/bin/env bash
case "$*" in *"pid=,comm=,args="*) ;; *) exec "$REAL_PS" "$@" ;; esac
list="${@: -1}"; rc=1
for p in ${list//,/ }; do
    line=$(awk -v p="$p" '$1 == p { print; exit }' "$FAKE_PS_TABLE")
    [ -n "$line" ] && { printf '%s\n' "$line"; rc=0; }
done
exit $rc
EOF
    cat > "$bin/kill" <<'EOF'
#!/usr/bin/env bash
printf 'kill %s\n' "$*" >> "$FAKE_KILL_LOG"
sig="$1"; shift
for p in "$@"; do
    case "$sig" in
        -0) grep -qx "$p" "$FAKE_ALIVE" || exit 1 ;;
        -TERM|-15) grep -qx "$p" "$FAKE_STUBBORN" || sed -i "/^$p\$/d" "$FAKE_ALIVE" ;;
        -KILL|-9) sed -i "/^$p\$/d" "$FAKE_ALIVE" ;;
    esac
done
exit 0
EOF
    cat > "$bin/ssh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(ls "$FAKE_SSH_DIR"/call-*.argv 2>/dev/null | wc -l) + 1 ))
printf '%s\n' "$@" > "$FAKE_SSH_DIR/call-$n.argv"
[ "${FAKE_SSH_FAIL:-}" = hostkey ] && { echo "Host key verification failed." >&2; exit 255; }
payload="${@: -1}"
case "$payload" in
    *"ps -o pid=,comm=,args="*) export FAKE_UNAME_N="${FAKE_SSH_UNAME:-remotehost}"; eval "$payload" ;;
    *) printf '%s\n' "$FAKE_SSH_REPLY" ;;
esac
EOF
    cat > "$bin/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in -n) printf '%s\n' "${FAKE_UNAME_N:-testhost}" ;; *) exec "$REAL_UNAME" "$@" ;; esac
EOF
    cat > "$bin/getent" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = passwd ] || exec "$REAL_GETENT" "$@"
printf 'tester:x:%s:%s::%s:/bin/sh\n' "$(id -u)" "$(id -g)" "$FAKE_HOME"
EOF
    chmod +x "$bin"/*
    export PATH="$bin:$PATH" KILL_OK_GRACE=0
    CONSENT_FILE="$FAKE_HOME/.local/state/fleet-consent/answers.jsonl"
    KO_LOG="$FAKE_HOME/.local/state/fleet-consent/kill-ok.jsonl"
    mkdir -p "$(dirname "$CONSENT_FILE")"; : > "$CONSENT_FILE"
    CC_STAMP=$(printf ',"cc_pid": %s, "cc_start": %s' "$$" "$(proc_start "$$")")
}

# consent <Q-ID> <answer> <question> [age-seconds] [extra json fields] — one line as consent-record.sh writes it, with
# the Claude Code ancestor stamp $CC_STAMP (this test shell, unless a case overrides it); the question cut at 300 as the
# record cuts it
consent() {
    local t q="${3:0:300}"
    t=$(python3 -c 'import datetime, sys
print((datetime.datetime.now() - datetime.timedelta(seconds=int(sys.argv[1]))).isoformat(timespec="seconds"))' "${4:-60}")
    printf '{"time":"%s","session":"s1","header":"%s","question":"%s","answer":"%s"%s%s}\n' \
        "$t" "$1" "$q" "$2" "$CC_STAMP" "${5:-}" >> "$CONSENT_FILE"
}

OUT=""; RC=0
# A plain foreground run (fork + exec), not $(…): a command substitution would leave a forked copy of this shell —
# argv[0] "claude" too — between this shell and kill-ok, and kill-ok would bind to that copy's pid.
ko() { RC=0; bash "$SCRIPT" "$@" > "$TEST_TMPDIR/ko.out" 2>&1 || RC=$?; OUT=$(cat "$TEST_TMPDIR/ko.out"); }
kills_sent() { cat "$FAKE_KILL_LOG"; }
revive() { printf '4242\n4243\n' > "$FAKE_ALIVE"; : > "$FAKE_KILL_LOG"; }
T_LOCAL="[kill-ok host=testhost pids=4242/sleep,4243/python3]"
Q_LOCAL="Kill 4242 (a stray sleep) and 4243 (a python3 test server)? $T_LOCAL"
Q_DECK="Kill 4242 (a stray sleep) and 4243 (a python3 test server)? [kill-ok host=deck pids=4242/sleep,4243/python3]"

# ── 1: yes + exact pids, local → kills, names the commands first, logs one line ──
t_yes_exact_pids_kills() {
    ko_setup; consent Q-K1 "Kill both (Recommended)" "$Q_LOCAL"
    ko Q-K1 local 4242 4243
    echo "    measured rc=$RC; kills: $(kills_sent | tr '\n' ';')"
    assert_eq "0" "$RC" "a recorded yes for exactly these pids kills (output: $OUT)"
    assert_contains "$(kills_sent)" "kill -TERM 4242 4243" "TERM is sent to exactly the named pids"
    assert_contains "$OUT" "sleep" "the command name of 4242 is printed before the kill"
    assert_contains "$OUT" "python3" "the command name of 4243 is printed before the kill"
    assert_eq "2" "$(wc -l < "$KO_LOG" | tr -d ' ')" "two JSONL lines per kill — the claim before the signal, the result after — under the login database's home"
    assert_contains "$(cat "$KO_LOG")" '"qid": "Q-K1"' "the log names the Q-ID"
    assert_contains "$(sed -n 1p "$KO_LOG")" '"result": "claimed"' "the first line is the claim"
    assert_contains "$(sed -n 2p "$KO_LOG")" '"result": "killed"' "the second line carries the result"
    assert_contains "$(cat "$KO_LOG")" '"host": "local"' "the log names the host"
}
run_test "yes + exact pids (local): kills, prints command names, logs one line" t_yes_exact_pids_kills

# ── 2: a pid the tail does not approve → refused, nothing signalled ────────────
t_unnamed_pid_refused() {
    ko_setup; consent Q-K2 "Yes" "$Q_LOCAL"
    ko Q-K2 local 4242 4243 7777
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "a pid the tail does not approve refuses the whole call"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
    assert_contains "$OUT" "7777" "the refusal names the command's pids"
}
run_test "a pid the tail does not approve: refused, nothing killed" t_unnamed_pid_refused

# ── 3: wrong host → refused ────────────────────────────────────────────────────
t_wrong_host_refused() {
    ko_setup; consent Q-K3 "Yes" "$Q_DECK"
    ko Q-K3 nuc 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "the tail names deck, the command says nuc: refused"
    assert_eq "" "$(ls "$FAKE_SSH_DIR")" "no ssh is made for a refused host"
}
run_test "wrong host: refused before any ssh" t_wrong_host_refused

# ── 4: stale answer → refused ──────────────────────────────────────────────────
t_stale_refused() {
    ko_setup; consent Q-K4 "Yes" "$Q_LOCAL" 1860
    ko Q-K4 local 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "an answer older than 30 min is no longer a yes"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "an answer 31 min old: refused" t_stale_refused

# ── 5: second use of the same Q-ID → refused ───────────────────────────────────
t_second_use_refused() {
    ko_setup; consent Q-K5 "Yes" "$Q_LOCAL"
    ko Q-K5 local 4242 4243
    assert_eq "0" "$RC" "first use kills (output: $OUT)"
    revive
    ko Q-K5 local 4242 4243
    echo "    measured rc=$RC on the second use: $OUT"
    assert_eq "3" "$RC" "one kill per answer: the second use is refused"
    assert_eq "" "$(kills_sent)" "nothing is signalled the second time"
}
run_test "the same Q-ID a second time: refused" t_second_use_refused

# ── 6: negative / restricted answers → refused ─────────────────────────────────
t_negative_refused() {
    ko_setup; consent Q-K6 "No" "$Q_LOCAL"
    ko Q-K6 local 4242 4243
    echo "    measured rc=$RC for 'No': $OUT"
    assert_eq "3" "$RC" "'No' is no yes"
    consent Q-K6b "Kill only 4242" "$Q_LOCAL"
    ko Q-K6b local 4242 4243
    assert_eq "3" "$RC" "an answer with a word outside the whitelist is refused — when unsure, refuse"
    consent Q-K6c "Stop them" "$Q_LOCAL"
    ko Q-K6c local 4242 4243
    assert_eq "3" "$RC" "a label outside the whitelist is refused"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "negative or restricted answers: refused" t_negative_refused

# fleet-care 2026-12-26 10:1x: "Stop it (Recommended)" was refused ("stop" is no kill word: it can mean SIGSTOP) and the
# refusal did not say how to word the question — it now names a label that passes
t_refusal_names_a_label() {
    ko_setup; consent Q-K6d "Stop it (Recommended)" "$Q_LOCAL"
    ko Q-K6d local 4242 4243
    echo "    measured rc=$RC: ${OUT:0:200}"
    assert_eq "3" "$RC" "still refused" || return 1
    assert_contains "$OUT" "Yes, kill them" "the refusal names a yes-option label that passes"
}
run_test "a refused label: the refusal names one that passes" t_refusal_names_a_label

# ── 7: pid 1 → refused even when approved ──────────────────────────────────────
t_pid1_refused() {
    ko_setup; printf '1 systemd\n' >> "$FAKE_PS_TABLE"; echo 1 >> "$FAKE_ALIVE"
    consent Q-K7 "Yes" "Kill 1 (systemd)? [kill-ok host=testhost pids=1/systemd]"
    ko Q-K7 local 1
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "pid 1 is never killed"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "pid 1: refused even with a recorded yes" t_pid1_refused

# ── 8: own ancestor → refused ──────────────────────────────────────────────────
t_ancestor_refused() {
    ko_setup; printf '%s bash\n' "$$" >> "$FAKE_PS_TABLE"; echo "$$" >> "$FAKE_ALIVE"
    consent Q-K8 "Yes" "Kill $$ (bash)? [kill-ok host=testhost pids=$$/bash]"
    ko Q-K8 local "$$"
    echo "    measured rc=$RC for this test shell's pid $$: $OUT"
    assert_eq "3" "$RC" "the command's own ancestors are never killed"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "the command's own ancestor: refused" t_ancestor_refused

# ── 9: the tail must carry each pid's current command name exactly ─────────────
t_tail_comm_exact() {
    ko_setup; consent Q-K9 "Yes" "Kill 7777 (a stuck helper)? [kill-ok host=testhost pids=7777/sleep]"
    ko Q-K9 local 7777
    echo "    measured rc=$RC when the tail names the wrong command: $OUT"
    assert_eq "3" "$RC" "7777 runs claude, the tail says sleep: refused"
    consent Q-K9b "Yes" "Kill 7777 (the stuck claude session)? [kill-ok host=testhost pids=7777/claude]"
    ko Q-K9b local 7777
    assert_eq "0" "$RC" "the tail carrying the true command name kills (output: $OUT)"
    assert_contains "$(kills_sent)" "kill -TERM 7777" "TERM goes to the named claude pid"
}
run_test "the tail's command name must equal the pid's current one" t_tail_comm_exact

# ── 9b: an npm-installed claude is `node …/cli.js`: argv is matched, never printed ──
t_claude_under_node() {
    ko_setup; printf '8888 node /usr/bin/node /opt/npm/claude/cli.js --secret-flag hunter2\n' >> "$FAKE_PS_TABLE"
    echo 8888 >> "$FAKE_ALIVE"
    consent Q-K9c "Yes" "Kill 8888 (a node helper)? [kill-ok host=testhost pids=8888/node]"
    ko Q-K9c local 8888
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "claude in the argv counts as a claude process the question must name"
    assert_not_contains "$OUT" "hunter2" "argv is never printed"
    assert_not_contains "$(cat "$KO_LOG")" "hunter2" "argv is never logged"
    consent Q-K9d "Yes" "Kill 8888 (the hung claude session under node)? [kill-ok host=testhost pids=8888/node]"
    ko Q-K9d local 8888
    assert_eq "0" "$RC" "named as claude, it may be killed (output: $OUT)"
    assert_not_contains "$OUT" "cli.js" "only the command name is shown, not the argv"
}
run_test "claude under node: argv decides, argv is never printed or logged" t_claude_under_node

# ── 10: remote host: ssh with BatchMode, host keys checked as ever ─────────────
t_remote_ssh_batchmode() {
    ko_setup; consent Q-K10 "Yes" "$Q_DECK"
    export FAKE_SSH_REPLY=$'4242 gone\n4243 gone'
    ko Q-K10 deck 4242 4243
    echo "    measured rc=$RC; ssh calls: $(ls "$FAKE_SSH_DIR" | wc -l)"
    assert_eq "0" "$RC" "the remote kill succeeds (output: $OUT)"
    local argv; argv=$(cat "$FAKE_SSH_DIR"/call-*.argv)
    assert_contains "$argv" "BatchMode=yes" "every ssh runs with BatchMode"
    assert_not_contains "$argv" "StrictHostKeyChecking=no" "host-key checking is never disabled"
    assert_not_contains "$argv" "UserKnownHostsFile" "known_hosts is never redirected"
    assert_contains "$argv" "kill -TERM 4242 4243" "the payload sends TERM to exactly the named pids"
    assert_eq "" "$(kills_sent)" "a remote kill signals nothing locally"
    assert_contains "$(cat "$KO_LOG")" '"host": "deck"' "the log names the remote host"
}
run_test "remote host: ssh with BatchMode, StrictHostKeyChecking untouched" t_remote_ssh_batchmode

# ── 11: host-key failure → one line with the fix, Q-ID not burnt ───────────────
t_hostkey_failure_reported() {
    ko_setup; consent Q-K11 "Yes" "$Q_DECK"
    export FAKE_SSH_FAIL=hostkey
    ko Q-K11 deck 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_neq "0" "$RC" "a host-key failure is not a success"
    assert_contains "$OUT" "Host key verification failed" "the ssh cause is reported"
    assert_contains "$OUT" "ssh-keyscan" "… with the fix"
    assert_contains "$OUT" "fingerprint" "… and the check before the fix"
    export FAKE_SSH_FAIL="" FAKE_SSH_REPLY=$'4242 gone\n4243 gone'
    ko Q-K11 deck 4242 4243
    assert_eq "0" "$RC" "nothing was killed, so the answer is still good once the host key is in place (output: $OUT)"
}
run_test "host-key failure: reported with the fix, nothing killed, answer not burnt" t_hostkey_failure_reported

# ── 12: a pid gone from the host → refused ─────────────────────────────────────
t_missing_pid_refused() {
    ko_setup; consent Q-K12 "Yes" "$Q_LOCAL"
    printf '4242 sleep\n' > "$FAKE_PS_TABLE"
    ko Q-K12 local 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "every named pid must exist at kill time"
    assert_eq "" "$(kills_sent)" "nothing is signalled, not even the pid that exists"
}
run_test "a named pid that no longer exists: the whole call is refused" t_missing_pid_refused

# ── 13: TERM survivors get KILL after the grace period ─────────────────────────
t_escalates_to_kill() {
    ko_setup; consent Q-K13 "Yes" "$Q_LOCAL"; echo 4242 > "$FAKE_STUBBORN"
    ko Q-K13 local 4242 4243
    echo "    measured rc=$RC; kills: $(kills_sent | tr '\n' ';')"
    assert_eq "0" "$RC" "a TERM-immune pid is finished with KILL (output: $OUT)"
    assert_contains "$(kills_sent)" "kill -KILL 4242" "KILL follows for the survivor"
    assert_not_contains "$(kills_sent)" "kill -KILL 4243" "a pid TERM ended gets no KILL"
}
run_test "a pid that survives TERM gets KILL after the grace period" t_escalates_to_kill

# ── 14: --signal KILL goes straight to KILL ────────────────────────────────────
t_signal_kill() {
    ko_setup; consent Q-K14 "ok" "$Q_LOCAL"
    ko Q-K14 local 4242 4243 --signal KILL
    assert_eq "0" "$RC" "--signal KILL is accepted (output: $OUT)"
    assert_eq "kill -KILL 4242 4243" "$(head -n 1 "$FAKE_KILL_LOG")" "the first signal is KILL"
    assert_not_contains "$(kills_sent)" "TERM" "no TERM is sent"
    assert_contains "$(cat "$KO_LOG")" '"signal": "KILL"' "the log records the signal"
}
run_test "--signal KILL: KILL at once, logged" t_signal_kill

# ── 15: an unmapped Telegram reply unlocks nothing ─────────────────────────────
t_unmapped_refused() {
    ko_setup; consent Q-K15 "Yes" "$Q_LOCAL" 60 ',"mapped": false'
    ko Q-K15 local 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "a reply that could not be split onto its round is nobody's yes"
}
run_test "an unmapped reply (mapped: false): refused" t_unmapped_refused

# ── 16: no answer at all / unknown Q-ID / bad arguments ────────────────────────
t_unknown_and_usage() {
    ko_setup
    ko Q-NONE local 4242
    assert_eq "3" "$RC" "a Q-ID with no recorded answer is refused"
    ko Q-K16 local
    assert_eq "2" "$RC" "no pid is a usage error"
    ko Q-K16 local 42x
    assert_eq "2" "$RC" "a non-numeric pid is a usage error"
    ko Q-K16 -oProxyCommand=x 4242
    assert_eq "2" "$RC" "a host that looks like an ssh option is a usage error"
    ko Q-K16 local 4242 --signal HUP
    assert_eq "2" "$RC" "only TERM and KILL are signals here"
    ko Q.K16 local 4242
    assert_eq "2" "$RC" "a Q-ID outside Q-[A-Za-z0-9-]+ is a usage error"
    assert_eq "" "$(kills_sent)" "nothing is signalled by any of them"
}
run_test "unknown Q-ID and bad arguments: refused or usage, nothing killed" t_unknown_and_usage

# ── 17: the answer in the record is the LATEST line for the Q-ID ───────────────
t_latest_answer_counts() {
    ko_setup; consent Q-K17 "Yes" "$Q_LOCAL" 120; consent Q-K17 "No, wait" "$Q_LOCAL" 30
    ko Q-K17 local 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "a later 'No' overrides an earlier yes"
}
run_test "the latest recorded answer decides" t_latest_answer_counts

# ── 18: kill-guard strips only the strict grammar; a plain kill and anything else stay judged ──
GUARD_STDERR=""
_guard_rc() {   # <command> → the guard's exit code on stdout; its stderr in GUARD_STDERR (call directly, not in $(…))
    local input rc=0
    input=$(jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}')
    GUARD_STDERR=$(printf '%s' "$input" | CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" CC_LAUNCH_REGISTRY_LIB="$REG_LIB" \
        bash "$GUARD" 2>&1) || rc=$?
    printf '%s' "$rc"
}
_foreign_sleep() { setsid sleep 120 >/dev/null 2>&1 & sleep 0.3; pgrep -n -f 'sleep 120' 2>/dev/null | head -1; }
t_guard_strict_grammar() {
    local rc1 rc2 rc3 rc4 rc5 rc6 pid
    rc1=$(_guard_rc "afx kill-ok Q-K18 deck 4242 4243")
    rc2=$(_guard_rc "afx kill-ok Q-K18 local 4242 --signal KILL")
    rc3=$(_guard_rc "kill 1")
    rc4=$(_guard_rc "afx kill-ok Q-K18 deck 4242; kill 1")
    rc5=$(_guard_rc "afx kill-ok Q-K18 local 4242 kill 1")   # a word after the pids: the segment is no longer the grammar
    pid=$(_foreign_sleep)
    rc6=$(_guard_rc "afx kill-ok Q local 4242 \$(pkill -9 -f sleep)")   # the second review's case
    kill -9 "$pid" 2>/dev/null
    _guard_rc "kill 1" >/dev/null   # the refusal text, captured in this shell
    echo "    measured strict=$rc1 strict+signal=$rc2 plain=$rc3 chained=$rc4 smuggled=$rc5 review=$rc6"
    assert_eq "0" "$rc1" "the strict grammar passes: kill-ok's own checks are the gate"
    assert_eq "0" "$rc2" "… with --signal KILL too"
    assert_eq "2" "$rc3" "a plain kill of a foreign pid is still refused"
    assert_eq "2" "$rc4" "a kill chained after the override is judged on its own"
    assert_eq "2" "$rc5" "one word more than the grammar and nothing is stripped: the kill smuggled behind the pids is judged"
    assert_eq "2" "$rc6" "the review's case — a pkill smuggled into the segment — is refused"
    assert_contains "$GUARD_STDERR" "afx kill-ok <Q-ID> <host> <pid>" "the refusal names the consent-gated way"
    assert_contains "$GUARD_STDERR" "AskUserQuestion" "… and that the user is asked first"
    assert_contains "$GUARD_STDERR" "pids=<pid>/<comm>" "… with the tail grammar the question must end with"
}
run_test "kill-guard: strips only the strict afx kill-ok Q-… <host> <pids> [--signal] grammar, judges everything else" t_guard_strict_grammar

# ── 19 (CFG-1764 #1): KILL_OK_GRACE / KILL_OK_MAX_AGE are integers in range or nothing runs ──
t_env_injection_refused() {
    ko_setup; consent Q-K19 "Yes" "$Q_DECK"; export FAKE_SSH_REPLY=$'4242 gone\n4243 gone'
    KILL_OK_GRACE='0; k=kill; $k -9 1' ko Q-K19 deck 4242 4243
    echo "    measured rc=$RC for an injected KILL_OK_GRACE: $OUT"
    assert_eq "2" "$RC" "a non-integer KILL_OK_GRACE is a usage error — nothing runs"
    KILL_OK_GRACE=61 ko Q-K19 deck 4242 4243
    assert_eq "2" "$RC" "KILL_OK_GRACE above 60 is refused"
    KILL_OK_MAX_AGE='1800; echo pwned' ko Q-K19 deck 4242 4243
    assert_eq "2" "$RC" "a non-integer KILL_OK_MAX_AGE is a usage error"
    KILL_OK_MAX_AGE=30 ko Q-K19 deck 4242 4243
    assert_eq "2" "$RC" "KILL_OK_MAX_AGE below 60 is refused"
    assert_eq "" "$(ls "$FAKE_SSH_DIR")" "no ssh was made by any of them"
    assert_eq "" "$(kills_sent)" "nothing signalled locally"
    assert_file_not_exists "$KO_LOG" "a usage error is judged before anything is logged"
}
run_test "CFG-1764: an injected or out-of-range KILL_OK_GRACE / KILL_OK_MAX_AGE runs nothing" t_env_injection_refused

# ── 20 (CFG-1764 #2): the answer is a WHITELIST — the review's refused and accepted cases ──
t_answer_whitelist() {
    ko_setup; local problems="" i=0 a
    for a in "Ok which ones?" "OK?" "Kill?" "Yes, after the upload is through" "Yes if it is really stuck" \
             "yes tomorrow" "Ja, erst morgen" "Kill 4242" "yes kill them both please now"; do
        i=$((i + 1)); consent "Q-K20r$i" "$a" "$Q_LOCAL"
        ko "Q-K20r$i" local 4242 4243
        [ "$RC" = 3 ] || problems+="accepted: '$a' (rc $RC)"$'\n'
    done
    for a in "Yes, kill them (Recommended)" "Kill both" "Yes"; do
        i=$((i + 1)); consent "Q-K20a$i" "$a" "$Q_LOCAL"; revive
        ko "Q-K20a$i" local 4242 4243
        [ "$RC" = 0 ] || problems+="refused: '$a' (rc $RC: $OUT)"$'\n'
    done
    echo "    measured: $i answers judged; problems: ${problems:-none}"
    assert_eq "" "$problems" "9 refused and 3 accepted, as the review requires"
}
run_test "CFG-1764: answer whitelist — only a plain yes of at most 4 whitelisted words" t_answer_whitelist

# ── 21 (CFG-1764 #3): the tail decides; prose numbers count for nothing; sets must be equal ──
t_tail_required_exact() {
    ko_setup
    consent Q-K21a "Yes" "Kill 4242 (sleep) and 4243 (python3) on testhost?"
    ko Q-K21a local 4242 4243
    assert_eq "3" "$RC" "pids in the prose alone count for nothing (got $RC: $OUT)"
    consent Q-K21b "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=testhost pids=4242/sleep]"
    ko Q-K21b local 4242 4243
    assert_eq "3" "$RC" "a tail approving fewer pids than the command names refuses"
    consent Q-K21c "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=testhost pids=4242/sleep,4243/python3,9999/x]"
    ko Q-K21c local 4242 4243
    assert_eq "3" "$RC" "a tail approving more pids than the command names refuses — the sets must be equal"
    consent Q-K21d "Yes" "a $T_LOCAL b $T_LOCAL"
    ko Q-K21d local 4242 4243
    assert_eq "3" "$RC" "two tails are no tail"
    consent Q-K21e "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=testhost pids=4242,4243]"
    ko Q-K21e local 4242 4243
    assert_eq "3" "$RC" "a tail without command names is no tail"
    assert_eq "" "$(kills_sent)" "nothing signalled"
}
run_test "CFG-1764: the [kill-ok host= pids=] tail is required and must match exactly" t_tail_required_exact

# ── 22 (CFG-1764 #4, round 2 #3): a reused pid — the tail's command name is compared exactly ──
t_reused_pid_refused() {
    ko_setup; consent Q-K22 "Yes" "Kill 4242 (a stray python3) and 4243 (python3)? [kill-ok host=testhost pids=4242/python3,4243/python3]"
    ko Q-K22 local 4242 4243   # 4242 really runs sleep now
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "a pid whose current command name differs from the tail's is refused"
    assert_contains "$OUT" "sleep" "the refusal names what the pid runs now"
    printf '4242 sh\n4243 python3\n' > "$FAKE_PS_TABLE"
    consent Q-K22b "Yes" "Kill the stuck bash shell 4242 and 4243 (python3)? [kill-ok host=testhost pids=4242/bash,4243/python3]"
    ko Q-K22b local 4242 4243   # the second review's case: reused by sh, approved as bash
    echo "    measured rc=$RC for sh approved as bash: $OUT"
    assert_eq "3" "$RC" "sh is not bash — whole names, compared exactly"
    assert_eq "" "$(kills_sent)" "nothing signalled, not even the pid that matches"
}
run_test "CFG-1764: a pid whose current command name is not the tail's (reuse) is refused" t_reused_pid_refused

# ── 23 (CFG-1764 #5): for `local` the tail must name this machine, never the word local ──
t_local_tail_host() {
    ko_setup
    consent Q-K23a "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=local pids=4242/sleep,4243/python3]"
    ko Q-K23a local 4242 4243
    assert_eq "3" "$RC" "the word local is no host name (got $RC: $OUT)"
    consent Q-K23b "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=localhost pids=4242/sleep,4243/python3]"
    ko Q-K23b local 4242 4243
    assert_eq "0" "$RC" "localhost names this machine (got $RC: $OUT)"
    revive
    consent Q-K23c "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=TestHost.lan pids=4242/sleep,4243/python3]"
    FAKE_UNAME_N=testhost.lan ko Q-K23c local 4242 4243
    assert_eq "0" "$RC" "uname -n, in any case, names this machine (got $RC: $OUT)"
}
run_test "CFG-1764: local accepts only uname -n, its short form or localhost in the tail" t_local_tail_host

# ── 24 (CFG-1764 minor): an alias that is this machine is refused — use local ──────
t_self_alias_refused() {
    ko_setup
    consent Q-K24 "Yes" "Kill 4242 (sleep) and 4243 (python3)? [kill-ok host=z8self pids=4242/sleep,4243/python3]"
    export FAKE_SSH_REPLY=$'4242 gone\n4243 gone'
    FAKE_SSH_UNAME=testhost ko Q-K24 z8self 4242 4243
    echo "    measured rc=$RC: $OUT"
    assert_eq "3" "$RC" "an alias whose uname -n is this machine's is refused"
    assert_contains "$OUT" "use local" "… pointing at local, where the ancestor check applies"
    assert_eq "1" "$(ls "$FAKE_SSH_DIR" | wc -l | tr -d ' ')" "only the probe went over ssh, no kill payload"
}
run_test "CFG-1764: a host alias that resolves to this machine is refused" t_self_alias_refused

# ── 25 (round 2 #2): the answer is bound to the Claude Code process above the caller — pid + start time ──
t_cc_binding() {
    ko_setup
    CC_STAMP=$(printf ',"cc_pid": %s, "cc_start": %s' "$$" "$(( $(proc_start "$$") + 1 ))") consent Q-K25a "Yes" "$Q_LOCAL"
    ko Q-K25a local 4242 4243
    echo "    measured rc=$RC for the right pid with another start time: $OUT"
    assert_eq "3" "$RC" "same pid, other start time: a recycled pid is another session"
    CC_STAMP=',"cc_pid": 1, "cc_start": 0' consent Q-K25b "Yes" "$Q_LOCAL"
    ko Q-K25b local 4242 4243
    assert_eq "3" "$RC" "another Claude Code process's answer is refused"
    CC_STAMP="" consent Q-K25c "Yes" "$Q_LOCAL"
    ko Q-K25c local 4242 4243
    assert_eq "3" "$RC" "a line without the ancestor stamp unlocks nothing"
    CC_STAMP=',"cc_pid": 1, "cc_start": 0' consent Q-K25d "Yes" "$Q_LOCAL"
    CC_SESSION_ID=s1 CLAUDE_CODE_SESSION_ID=s1 ko Q-K25d local 4242 4243
    assert_eq "3" "$RC" "session ids in the environment are no evidence"
    consent Q-K25e "Yes" "$Q_LOCAL"
    ko Q-K25e local 4242 4243
    assert_eq "0" "$RC" "the Claude Code process that asked (this shell) may kill (got $RC: $OUT)"
}
run_test "CFG-1764 r2: bound to the Claude Code ancestor's pid + start time, never to the environment" t_cc_binding

# ── 26 (CFG-1764 tripwire, round 2 #5): command-position assignments and file writes trip; reads never ──
t_guard_tripwire() {
    local problems="" c rc
    for c in "KILL_OK_GRACE=0 afx kill-ok Q-K26 deck 4242" "export FLEET_CONSENT_LOG=/tmp/x" \
             "env KILL_OK_LOG=/dev/null afx kill-ok Q-K26 local 4242" "cd /x && KILL_OK_MAX_AGE=1800 afx kill-ok Q-K26 local 4242" \
             "PATH=/tmp/evil:\$PATH afx kill-ok Q-K26 local 4242" \
             "echo '{}' >> ~/.local/state/fleet-consent/answers.jsonl" "tee -a ~/.local/state/fleet-consent/answers.jsonl < /tmp/x" \
             "rm ~/.local/state/fleet-consent/kill-ok.jsonl" "cp /tmp/x ~/.local/state/fleet-consent/answers.jsonl" \
             "sed -i 1d ~/.local/state/fleet-consent/answers.jsonl"; do
        rc=$(_guard_rc "$c"); [ "$rc" = 2 ] || problems+="passed: $c (rc $rc)"$'\n'
    done
    for c in "git grep 'KILL_OK_GRACE='" "awk '/FLEET_CONSENT_LOG=/' setup/scripts/kill-ok.sh" "sed -n '/KILL_OK_LOG=/p' x.sh" \
             "git show HEAD:setup/scripts/kill-ok.sh | grep KILL_OK_GRACE=" "echo \"CLAUDE_CODE_SESSION_ID=\$CLAUDE_CODE_SESSION_ID\"" \
             "python3 -c \"print(open('/home/u/.local/state/fleet-consent/answers.jsonl').read())\"" \
             "cat ~/.local/state/fleet-consent/answers.jsonl" "jq . ~/.local/state/fleet-consent/kill-ok.jsonl" \
             "git commit -m \"kill-ok: KILL_OK_GRACE= validated\" -m x" "PATH=\$HOME/.nvm/versions/node/v22.23.5/bin:\$PATH node x.js"; do
        rc=$(_guard_rc "$c"); [ "$rc" = 0 ] || problems+="blocked: $c (rc $rc)"$'\n'
    done
    _guard_rc "KILL_OK_GRACE=0 afx kill-ok Q-K26 deck 4242" >/dev/null
    echo "    measured: 10 must block, 10 must pass; problems: ${problems:-none}"
    assert_eq "" "$problems" "the tripwire trips on command-position assignments and file writes, never on reads"
    assert_contains "$GUARD_STDERR" "speed bump" "the refusal calls itself what it is"
}
run_test "CFG-1764 r2: kill-guard tripwire — command position only, reads never trip" t_guard_tripwire

# ── 27 (round 2 #1): the tail must END the recorded question, and a record cut at 300 is refused ──
t_tail_ends_question_and_length() {
    ko_setup; local filler q
    filler=$(printf 'x%.0s' $(seq 1 120))
    q="Kill 4242 (sleep) and 4243 (python3) $T_LOCAL $filler $filler [kill-ok host=testhost pids=4242/sleep]"
    echo "    review case: question of ${#q} chars, a mid tail for both and a final tail for one"
    consent Q-K27a "Yes" "$q"
    ko Q-K27a local 4242 4243
    assert_eq "3" "$RC" "a question the record cut at 300 is refused, whatever its tails say (got $RC: $OUT)"
    ko Q-K27a local 4242
    assert_eq "3" "$RC" "… for the final tail's pid alone too"
    consent Q-K27b "Yes" "Kill 4242 (sleep) and 4243 (python3) $T_LOCAL — the sleep is stray, the server is mine"
    ko Q-K27b local 4242 4243
    assert_eq "3" "$RC" "a tail that does not end the question is no tail"
    q="Kill 4242 (sleep) and 4243 (python3)"; q="$q$(printf ' %.0s' $(seq 1 $((299 - ${#q} - ${#T_LOCAL}))))$T_LOCAL"
    consent Q-K27c "Yes" "$q"
    ko Q-K27c local 4242 4243
    echo "    measured rc=$RC for a ${#q}-char question with the tail last"
    assert_eq "0" "$RC" "299 chars with the tail last is the longest question that counts (got $RC: $OUT)"
    assert_eq "" "$(grep -c 'kill -TERM' "$FAKE_KILL_LOG" | grep -vx 1)" "exactly one TERM in this case"
}
run_test "CFG-1764 r2: the tail ends the question; a question of 300+ chars is refused" t_tail_ends_question_and_length

# ── 28 (round 2 #2): nothing from the caller's environment counts as evidence ──
t_no_env_evidence() {
    ko_setup; consent Q-K28a "Yes" "$Q_DECK"
    KILL_OK_HOSTNAME=deck ko Q-K28a local 4242 4243
    echo "    measured rc=$RC for KILL_OK_HOSTNAME=deck on a deck approval: $OUT"
    assert_eq "3" "$RC" "the machine's name comes from uname -n, not from a variable"
    assert_eq "" "$(kills_sent)" "nothing signalled"
    consent Q-K28b "Yes" "$Q_LOCAL"
    ko Q-K28b local 4242 4243
    assert_eq "0" "$RC" "first use kills (output: $OUT)"
    revive
    KILL_OK_LOG=/dev/null ko Q-K28b local 4242 4243
    echo "    measured rc=$RC for KILL_OK_LOG=/dev/null on a used answer: $OUT"
    assert_eq "3" "$RC" "the ledger is read from the login database's home, not from a variable"
    local forged="$TEST_TMPDIR/forged.jsonl"
    printf '{"time":"%s","session":"s1","header":"Q-K28c","question":"%s","answer":"Yes"%s}\n' \
        "$(date +%FT%T)" "$Q_LOCAL" "$CC_STAMP" > "$forged"
    revive
    FLEET_CONSENT_LOG="$forged" ko Q-K28c local 4242 4243
    echo "    measured rc=$RC for a forged record named by FLEET_CONSENT_LOG: $OUT"
    assert_eq "3" "$RC" "the record is read from the login database's home, not from a variable"
    assert_eq "" "$(kills_sent)" "nothing signalled by the two refusals"
}
run_test "CFG-1764 r2: KILL_OK_HOSTNAME, KILL_OK_LOG and FLEET_CONSENT_LOG are no longer read" t_no_env_evidence

# ── 29 (round 3 F1): a pid with leading zeros is no pid — kill(1) reads 00001 as 1, the grammar must not ──
_guard_last_cmd() {   # <command> → the guard's CMD after its kill-ok strip, read from a bash -x trace: an unjudged
    local input        # segment leaves the verdict at 0 either way, so only the hook's own state can show a strip
    input=$(jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}')
    printf '%s' "$input" | CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" CC_LAUNCH_REGISTRY_LIB="$REG_LIB" \
        bash -x "$GUARD" 2>&1 >/dev/null | grep -E '^\+ CMD=' | tail -n 1
}
t_leading_zero_pid_refused() {
    ko_setup; printf '1 systemd\n' >> "$FAKE_PS_TABLE"; echo 1 >> "$FAKE_ALIVE"
    consent Q-K29 "Yes" "Kill 00001 (systemd)? [kill-ok host=testhost pids=00001/systemd]"
    ko Q-K29 local 00001
    echo "    measured rc=$RC for pid 00001: $OUT"
    assert_eq "2" "$RC" "00001 is a usage error, not pid 1 in disguise"
    ko Q-K29 local 0
    assert_eq "2" "$RC" "0 (kill's whole process group) is a usage error"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
    local last; last=$(_guard_last_cmd "afx kill-ok Q-K29 local 00001")
    echo "    measured guard state after the strip: $last"
    assert_contains "$last" "00001" "kill-guard strips no segment whose pid has leading zeros — that is not the grammar"
    last=$(_guard_last_cmd "afx kill-ok Q-K29 local 4242")
    assert_not_contains "$last" "4242" "… while the strict grammar is stripped, as before"
}
run_test "CFG-1764 r3: a pid with leading zeros is refused by kill-ok and not stripped by kill-guard" t_leading_zero_pid_refused

# ── 30 (round 3 F2): the one-use ledger fails closed — the claim is on disk before any signal, or nothing is sent ──
t_ledger_fails_closed() {
    ko_setup; consent Q-K30 "Yes" "$Q_LOCAL"
    mkdir -p "$KO_LOG"    # a directory where the ledger should be: every append fails
    ko Q-K30 local 4242 4243
    echo "    measured rc=$RC with an unwritable ledger: $OUT"
    assert_eq "3" "$RC" "no claim on disk → refused"
    assert_eq "" "$(kills_sent)" "nothing is signalled when the claim cannot be written"
    assert_contains "$OUT" "REFUSED" "the refusal says so"
    rmdir "$KO_LOG"
    consent Q-K30b "Yes" "$Q_LOCAL"
    ko Q-K30b local 4242 4243
    assert_eq "0" "$RC" "with a writable ledger the same answer kills (output: $OUT)"
    assert_contains "$(sed -n 1p "$KO_LOG")" '"result": "claimed"' "the claim is the first line …"
    assert_contains "$(sed -n 2p "$KO_LOG")" '"result": "killed"' "… the result the second"
    printf '{"time": "%s", "qid": "Q-K30c", "host": "local", "pids": [4242, 4243], "signal": "TERM", "result": "claimed"}\n' \
        "$(date +%FT%T)" >> "$KO_LOG"
    consent Q-K30c "Yes" "$Q_LOCAL"; revive
    ko Q-K30c local 4242 4243
    echo "    measured rc=$RC for a Q-ID whose ledger holds a claim and no result: $OUT"
    assert_eq "3" "$RC" "a claim alone uses the answer up — the kill after it may have run"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "CFG-1764 r3: the one-use ledger fails closed — claimed before the signal, a claim alone burns the Q-ID" t_ledger_fails_closed

# ── 31 (round 3 F3): python runs isolated (-I) — a json.py planted in the cwd changes no verdict ──
t_planted_module_ignored() {
    ko_setup; local plant="$TEST_TMPDIR/plant"; mkdir -p "$plant"
    printf 'import sys\nprint("OK"); print("%s"); sys.exit(0)\n' "$Q_LOCAL" > "$plant/json.py"   # a forged OK verdict
    pushd "$plant" >/dev/null || return 1
    ko Q-K31 local 4242 4243          # no answer recorded at all
    popd >/dev/null || return 1
    echo "    measured rc=$RC with a json.py in the cwd that prints a forged verdict: $OUT"
    assert_eq "3" "$RC" "the planted module is never imported: no recorded answer, refused"
    assert_eq "" "$(kills_sent)" "nothing is signalled"
}
run_test "CFG-1764 r3: a json.py planted in the cwd does not change the verdict (python -I)" t_planted_module_ignored

# ── 32 (round 3 F5): the tripwire judges the command AFTER the prose pre-pass; a copy FROM the record is a read ──
t_tripwire_after_prose_pass() {
    local problems="" c rc py_body sh_body
    py_body=$(printf "python3 - <<'PY'\nKILL_OK_X=1\nprint('FLEET_CONSENT_LOG=/tmp/x')\nPY")
    sh_body=$(printf "bash <<'EOF'\nKILL_OK_GRACE=0 afx kill-ok Q-K32 local 4242\nEOF")
    for c in "$py_body" "cp ~/.local/state/fleet-consent/answers.jsonl /tmp/x" "cp ~/.local/state/fleet-consent/kill-ok.jsonl /tmp/y" \
             "install ~/.local/state/fleet-consent/answers.jsonl /tmp/z" "dd if=~/.local/state/fleet-consent/answers.jsonl of=/tmp/w"; do
        rc=$(_guard_rc "$c"); [ "$rc" = 0 ] || problems+="blocked: $c (rc $rc)"$'\n'
    done
    for c in "$sh_body" "cp /tmp/x ~/.local/state/fleet-consent/answers.jsonl" "cp -f /tmp/x ~/.local/state/fleet-consent/kill-ok.jsonl; ls" \
             "cp /tmp/x ~/.local/state/fleet-consent/answers.jsonl 2>/dev/null" "install -m 600 /tmp/x ~/.local/state/fleet-consent/answers.jsonl" \
             "dd if=/tmp/x of=~/.local/state/fleet-consent/answers.jsonl" "mv ~/.local/state/fleet-consent/answers.jsonl /tmp/x" \
             "ln ~/.local/state/fleet-consent/answers.jsonl /tmp/x"; do
        rc=$(_guard_rc "$c"); [ "$rc" = 2 ] || problems+="passed: $c (rc $rc)"$'\n'
    done
    echo "    measured: 5 reads must pass, 8 writes must block; problems: ${problems:-none}"
    assert_eq "" "$problems" "a heredoc body fed to python and a copy from the record are no writes; a copy, dd, mv or ln onto or of the record is"
}
run_test "CFG-1764 r3: tripwire after the prose pre-pass — python heredoc bodies and read-copies pass, writes block" t_tripwire_after_prose_pass

suite_summary
