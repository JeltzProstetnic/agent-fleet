#!/usr/bin/env bash
# cc-test-token-store.sh — put the setup-token of the update-day real-model smoke into the vault (CFG-1542 S3b;
# owner decision 2026-12-16: a SEPARATE long-lived token, its own grant, read at run time by `cc-contract.sh
# realsmoke` and passed into a throwaway box as the env var CLAUDE_CODE_OAUTH_TOKEN — never a credentials file).
# Verb: `afx cc-test-token-store`.
#
#   cc-test-token-store.sh [--key <dotted.key>] [--stdin]
#
# The token is minted by the OWNER in a SEPARATE plain terminal: `mclaude setup-token` (never `! …` inside a Claude Code
# session — its output would land in the transcript). This script then takes the value
#   - through the MASKED dialog (default; setup/scripts/ask-passphrase.sh — paste the token there), or
#   - from a PIPE with --stdin (`printf '%s' "$T" | cc-test-token-store.sh --stdin`; refused on a terminal: typed there
#     it would echo),
#   - NEVER from argv (ps and the shell history would see it; a positional argument is a usage error),
# checks its shape (one token, no whitespace, the `sk-ant-oat` prefix both Claude Code 2.1.280 and 2.1.348 carry), and
# hands it to `secrets/vault-manage.sh set <key>` on that script's STDIN (its own rule) under VAULT_PASS — given, or
# collected through the masked dialog. Default key: cc_test.setup_token. Prints the key and the LENGTH, never the value.
# Exit 0 stored; 1 refused (empty, whitespace, wrong shape, dialog cancelled) or the vault failed — nothing stored;
# 2 usage. Seams: CC_TOKEN_STORE_ASK (the dialog script), CC_TOKEN_STORE_VAULT (vault-manage.sh).
# Tests: setup/tests/test-cc-test-token-store.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ASK="${CC_TOKEN_STORE_ASK:-$SCRIPT_DIR/ask-passphrase.sh}"
VAULT="${CC_TOKEN_STORE_VAULT:-$REPO_ROOT/secrets/vault-manage.sh}"
KEY="cc_test.setup_token"
FROM_STDIN=false

usage() {
    cat <<EOF
Usage: cc-test-token-store.sh [--key <dotted.key>] [--stdin]
  Stores the real-model smoke's setup-token in the vault (default key $KEY), value from the masked dialog or a pipe.
  1. In a SEPARATE plain terminal (never inside a Claude Code session): mclaude setup-token
  2. Here: afx cc-test-token-store        (paste the token into the masked dialog; then the vault passphrase)
     or:   printf '%s' "\$T" | afx cc-test-token-store --stdin
  The value never travels on the command line and is never printed; the key and its length are.
EOF
}
die() { printf 'cc-test-token-store: %s\n' "$1" >&2; exit "${2:-1}"; }

while (($#)); do
    case "$1" in
        --key) [[ $# -ge 2 && -n "${2:-}" ]] || { usage >&2; exit 2; }; KEY="$2"; shift 2 ;;
        --stdin) FROM_STDIN=true; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; exit 2 ;;
        *) die "a token value never travels on the command line (ps and the shell history see it) — paste it into the masked dialog, or pipe it with --stdin; nothing stored" 2 ;;
    esac
done

# read_token → TOKEN (trailing newline / CR stripped), or exit
read_token() {
    if $FROM_STDIN; then
        [[ -t 0 ]] && die "--stdin needs a pipe, not a terminal (typed here the token would echo): printf '%s' \"\$T\" | cc-test-token-store.sh --stdin" 2
        TOKEN=$(cat)
    else
        [[ -x "$ASK" || -f "$ASK" ]] || die "masked dialog script not found: $ASK"
        TOKEN=$(bash "$ASK" "Claude Code test setup-token for vault key $KEY - paste the output of: mclaude setup-token (run in a separate plain terminal)") \
            || die "the masked dialog was cancelled or empty; nothing stored"
    fi
    TOKEN="${TOKEN%%$'\n'*}"; TOKEN="${TOKEN%$'\r'}"
}

# check_shape — one token: non-empty, no whitespace, the setup-token prefix; the value is never echoed
check_shape() {
    [[ -n "$TOKEN" ]] || die "empty value refused — nothing stored"
    [[ "$TOKEN" != *[[:space:]]* ]] || die "the value carries whitespace — not one token; nothing stored (value not shown)"
    [[ "$TOKEN" == sk-ant-oat* ]] || die "the value does not start with sk-ant-oat (the setup-token prefix in Claude Code 2.1.280 and 2.1.348); nothing stored (value not shown)"
}

store() {
    local out rc=0
    [[ -f "$VAULT" ]] || die "vault-manage.sh not found at $VAULT"
    if [[ -z "${VAULT_PASS:-}" ]]; then
        VAULT_PASS=$(bash "$ASK" "Vault passphrase (cfg-agent-fleet vault) - store $KEY") || die "no vault passphrase; nothing stored"
    fi
    export VAULT_PASS
    out=$(printf '%s' "$TOKEN" | bash "$VAULT" set "$KEY" 2>&1) || rc=$?
    unset VAULT_PASS
    if [[ $rc -ne 0 ]]; then
        printf '%s\n' "$out" | grep -v '^Reminder:' | sed 's/^/  /' >&2
        die "vault-manage.sh set $KEY failed (exit $rc) — not stored"
    fi
    printf 'STORED %s (%d chars; value not shown). Read at run time by: cc-contract.sh realsmoke <binary> --i-started-this\n' "$KEY" "${#TOKEN}"
}

read_token
check_shape
store
TOKEN=""
