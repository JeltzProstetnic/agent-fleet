#!/usr/bin/env bash
# test-cc-test-token-store.sh — setup/scripts/cc-test-token-store.sh (CFG-1542 S3b): the setup-token for the update-day
# real-model smoke goes into the vault as `cc_test.setup_token` — collected through the MASKED dialog (ask-passphrase.sh,
# seam CC_TOKEN_STORE_ASK) or from a PIPE (--stdin), never from argv, never echoed — and handed to `vault-manage.sh set`
# on its STDIN (seam CC_TOKEN_STORE_VAULT). The masked dialog and the vault are stubs here; no vault is opened.
source "$(dirname "$0")/test-helpers.sh"

STORE="$REPO_ROOT/setup/scripts/cc-test-token-store.sh"
TOKEN="sk-ant-oat01-FAKE-STORE-TEST-0123456789abcdefghij"  # fake fixture — pragma: allowlist secret

# stubs — ask: prints STUB_TOKEN for a title naming the setup-token, STUB_PASS otherwise, and logs the title;
#         vault: records argv, stdin and VAULT_PASS into files, exits STUB_VAULT_RC
make_stubs() {
    STUB="$TEST_TMPDIR/stub"; mkdir -p "$STUB"
    cat > "$STUB/ask" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/ask.titles"
case "$*" in *setup-token*) printf '%s' "$STUB_TOKEN" ;; *) printf '%s' "$STUB_PASS" ;; esac
EOF
    cat > "$STUB/vault" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/vault.argv"
cat > "$STUB_DIR/vault.stdin"
printf '%s' "${VAULT_PASS:-<unset>}" > "$STUB_DIR/vault.pass"
[[ "${STUB_VAULT_RC:-0}" == 0 ]] && echo "  [OK] set $2 (value not shown)" || { echo "ERROR: stub vault failed" >&2; exit "$STUB_VAULT_RC"; }
EOF
    chmod +x "$STUB/ask" "$STUB/vault"
    export STUB_DIR="$STUB" STUB_TOKEN="$TOKEN" STUB_PASS="stub-vault-pass" STUB_VAULT_RC=0
    export CC_TOKEN_STORE_ASK="$STUB/ask" CC_TOKEN_STORE_VAULT="$STUB/vault"
    unset VAULT_PASS 2>/dev/null || true
}
store() { RC=0; OUT=$(bash "$STORE" "$@" 2>&1 </dev/null) || RC=$?; }
vault_called() { [[ -f "$STUB_DIR/vault.argv" ]]; }

test_default_masked_dialog_then_vault_set_on_stdin() {
    make_stubs
    store
    echo "    measured: rc=$RC; out='$(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-200)'; argv='$(tr '\n' ' ' < "$STUB_DIR/vault.argv")'"
    assert_eq 0 "$RC"
    assert_eq "set cc_test.setup_token " "$(tr '\n' ' ' < "$STUB_DIR/vault.argv")" "vault-manage.sh set <key> — the key on argv, nothing else"
    assert_eq "$TOKEN" "$(cat "$STUB_DIR/vault.stdin")" "the token arrives on the vault's STDIN, byte for byte"
    assert_eq 0 "$(grep -c -- "$TOKEN" "$STUB_DIR/vault.argv")" "never on argv"
    assert_not_contains "$OUT" "$TOKEN" "never echoed"
    assert_contains "$OUT" "STORED cc_test.setup_token" "names the key"
    assert_contains "$OUT" "${#TOKEN} chars" "and the length, not the value"
    assert_eq 2 "$(wc -l < "$STUB_DIR/ask.titles" | tr -d ' ')" "two masked prompts: the token, then the vault passphrase"
    assert_contains "$(sed -n 1p "$STUB_DIR/ask.titles")" "setup-token" "the first title names the secret it wants"
    assert_contains "$(sed -n 2p "$STUB_DIR/ask.titles")" "Vault passphrase" "the second names the vault"
    assert_eq "stub-vault-pass" "$(cat "$STUB_DIR/vault.pass")" "the vault opens with the passphrase from the dialog (VAULT_PASS in its env)"
}

test_vault_pass_already_set_asks_only_for_the_token() {
    make_stubs
    RC=0; OUT=$(VAULT_PASS=given bash "$STORE" 2>&1 </dev/null) || RC=$?
    echo "    measured: rc=$RC; titles=$(tr '\n' '|' < "$STUB_DIR/ask.titles")"
    assert_eq 0 "$RC"
    assert_eq 1 "$(wc -l < "$STUB_DIR/ask.titles" | tr -d ' ')" "one prompt: the token"
    assert_eq "given" "$(cat "$STUB_DIR/vault.pass")"
}

test_value_on_argv_is_refused_before_anything_runs() {
    make_stubs
    store "$TOKEN"
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-200)"
    assert_eq 2 "$RC" "a value on the command line is a usage error"
    assert_contains "$OUT" "never" "says the value never travels on argv"
    assert_not_contains "$OUT" "$TOKEN" "and does not echo it back"
    vault_called && assert_eq no "called" "the vault was not touched" || true
    [[ -f "$STUB_DIR/ask.titles" ]] && assert_eq no "asked" "no dialog opened" || true
}

test_stdin_from_a_pipe_stores_without_a_dialog() {
    make_stubs
    RC=0; OUT=$(printf '%s\n' "$TOKEN" | VAULT_PASS=given bash "$STORE" --stdin 2>&1) || RC=$?
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-200)"
    assert_eq 0 "$RC"
    assert_eq "$TOKEN" "$(cat "$STUB_DIR/vault.stdin")" "a trailing newline from the pipe is stripped; the token itself intact"
    [[ -f "$STUB_DIR/ask.titles" ]] && assert_eq no "asked" "no dialog with --stdin and VAULT_PASS" || true
}

test_stdin_on_a_terminal_is_refused() {
    make_stubs
    local runner="$TEST_TMPDIR/ttyrun.py"   # not tty.py: Python would import it in place of the stdlib tty module
    cat > "$runner" <<'PY'
import os, pty, select, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
out = bytearray()
while True:
    r, _, _ = select.select([fd], [], [], 30)
    if not r: break
    try: chunk = os.read(fd, 65536)
    except OSError: break
    if not chunk: break
    out += chunk
_, st = os.waitpid(pid, 0)
sys.stdout.write(out.decode("utf-8", "replace")); sys.exit(os.waitstatus_to_exitcode(st))
PY
    RC=0; OUT=$(VAULT_PASS=given python3 "$runner" bash "$STORE" --stdin 2>&1) || RC=$?
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\r\n' ';;' | cut -c1-200)"
    assert_eq 2 "$RC" "--stdin on a terminal would echo the token as it is typed; refused"
    assert_contains "$OUT" "pipe" "says to pipe it"
    vault_called && assert_eq no "called" "the vault was not touched" || true
}

test_empty_whitespace_or_wrong_shape_refused_vault_untouched() {
    make_stubs; export STUB_TOKEN=""
    store; echo "    measured (empty): rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-160)"
    assert_eq 1 "$RC" "an empty value is refused"
    vault_called && assert_eq no "called" "vault untouched (empty)" || true
    make_stubs; export STUB_TOKEN="sk-ant-oat01-with space-inside"  # fake fixture — pragma: allowlist secret
    store; echo "    measured (space): rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-160)"
    assert_eq 1 "$RC" "whitespace inside is refused"
    assert_not_contains "$OUT" "with space" "the refused value is not echoed"
    make_stubs; export STUB_TOKEN="not-a-setup-token-0123456789"
    store; echo "    measured (shape): rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-160)"
    assert_eq 1 "$RC" "a value without the setup-token prefix is refused"
    assert_contains "$OUT" "sk-ant-oat" "names the expected prefix"
    assert_not_contains "$OUT" "not-a-setup-token" "without echoing the value"
    vault_called && assert_eq no "called" "vault untouched (shape)" || true
}

test_vault_failure_is_reported_as_failure() {
    make_stubs; export STUB_VAULT_RC=1
    store
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';' | cut -c1-200)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "not stored" "says nothing was stored"
    assert_not_contains "$OUT" "$TOKEN"
}

test_custom_key_and_usage() {
    make_stubs
    RC=0; OUT=$(VAULT_PASS=given bash "$STORE" --key other.token 2>&1 </dev/null) || RC=$?
    echo "    measured: rc=$RC; argv='$(tr '\n' ' ' < "$STUB_DIR/vault.argv")'"
    assert_eq 0 "$RC"
    assert_eq "set other.token " "$(tr '\n' ' ' < "$STUB_DIR/vault.argv")"
    store --nope
    assert_eq 2 "$RC" "an unknown option is a usage error"
    store --help
    assert_eq 0 "$RC"; assert_contains "$OUT" "mclaude setup-token" "the help names where the token comes from"
}

suite_header "cc-test-token-store.sh (the realsmoke setup-token into the vault: masked dialog or pipe, stdin to the vault, never argv, never echoed — CFG-1542 S3b)"
run_test "default: masked dialog → vault-manage.sh set <key> with the token on STDIN; key + length printed, value never" test_default_masked_dialog_then_vault_set_on_stdin
run_test "VAULT_PASS set: only the token is asked" test_vault_pass_already_set_asks_only_for_the_token
run_test "a value on argv → exit 2 before any dialog or vault call" test_value_on_argv_is_refused_before_anything_runs
run_test "--stdin from a pipe → stored, no dialog" test_stdin_from_a_pipe_stores_without_a_dialog
run_test "--stdin on a terminal → refused (it would echo)" test_stdin_on_a_terminal_is_refused
run_test "empty, inner whitespace or wrong prefix → refused, vault untouched, value not echoed" test_empty_whitespace_or_wrong_shape_refused_vault_untouched
run_test "the vault failing → exit 1, 'not stored'" test_vault_failure_is_reported_as_failure
run_test "--key <dotted>, --help, unknown option" test_custom_key_and_usage
suite_summary
