#!/usr/bin/env bash
# Tests for global/hooks/secret-commit-guard.sh — PreToolUse Bash guard (CFG-652/653).
#
# Why this guard exists (the lrn audit of 2026-09-21): a secret scan ALREADY
# existed, inside config-auto-sync.sh's own commit path. That path carried 213
# of 2,583 commits, so ~92% of commits — including all four CFG-608 leaks —
# were never scanned at all. The guard was bound to the SessionEnd event
# instead of to the commit event.
#
# Two properties this suite pins down, because they are the two things the old
# scan got wrong:
#   1. It must fire on an ORDINARY `git commit` typed in a Bash call, which is
#      how ~92% of this repo's commits are made.
#   2. It must catch a secret written as PROSE. The old patterns were
#      shape-based (`password\s*[:=]`, `ghp_…`), and three of the four leaked
#      values were human-memorable strings in sentences, which have no shape.
#      That is what the fingerprint path is for.
#
# And one thing it must NOT do: match the commit MESSAGE. CFG-621 is a live
# defect where vault-read-guard.sh blocks ordinary commits because the English
# word "more" appears in an -m body. A guard that false-blocks trains the
# bypass (CFG-513), so this one reads the staged diff and nothing else.
source "$(dirname "$0")/test-helpers.sh"

GUARD="$REPO_ROOT/global/hooks/secret-commit-guard.sh"

suite_header "secret-commit-guard.sh"

# Run the guard against a repo with a synthetic PreToolUse payload.
# CFG-667: the fleet now EXPORTS CC_SECRET_FINGERPRINTS/CC_SECRET_SALT from
# settings.json, so they are present in any real session's environment and would
# silently override every fixture below — the guard would consult the fleet's
# real fingerprints instead of the throwaway ones each test writes, and three
# cases went red the moment the export landed. Point them at the repo under test
# by default so the suite controls its own inputs; a case that wants the ambient
# or absent behaviour sets them explicitly. See knowledge/test-isolation-guards.md.
_run_guard() {  # usage: _run_guard <repo> <command> [salt_dir]; returns rc
    local repo="$1" cmd="$2" rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
        "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$cmd")" \
        | (cd "$repo" \
           && export CC_SECRET_FINGERPRINTS="${CC_SECRET_FINGERPRINTS_OVERRIDE:-$repo/secrets/.secret-fingerprints}" \
           && export CC_SECRET_SALT="${CC_SECRET_SALT_OVERRIDE:-$repo/secrets/.fingerprint-salt}" \
           && bash "$GUARD") 2>"$TEST_TMPDIR/guard.err" || rc=$?
    cat "$TEST_TMPDIR/guard.err" >&2
    return "$rc"
}

_run_guard_tool() {  # non-Bash tool payload
    local tool="$1" rc=0
    printf '{"tool_name":"%s","tool_input":{"file_path":"/tmp/x"}}' "$tool" \
        | bash "$GUARD" 2>"$TEST_TMPDIR/guard.err" || rc=$?
    return "$rc"
}

# A repo whose staged diff we control.
_mkrepo() {
    local d; d="$(mktemp -d "$TEST_TMPDIR/repo.XXXXXX")"
    git -C "$d" init -q
    git -C "$d" config user.email t@t; git -C "$d" config user.name t
    mkdir -p "$d/docs" "$d/secrets"
    echo base > "$d/docs/session-log.md"
    git -C "$d" add -A >/dev/null 2>&1
    git -C "$d" commit -qm base >/dev/null 2>&1
    echo "$d"
}

_stage() {  # _stage <repo> <relpath> <content>
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" >> "$1/$2"
    git -C "$1" add "$2" >/dev/null 2>&1
}

# Write a salted fingerprint set the way vault-manage.sh will.
_mkfingerprints() {  # _mkfingerprints <repo> <secret-value>...
    local repo="$1"; shift
    local salt="testsalt0123456789"
    printf '%s' "$salt" > "$repo/secrets/.fingerprint-salt"
    : > "$repo/secrets/.secret-fingerprints"
    local v
    for v in "$@"; do
        python3 -c 'import hashlib,sys;print(hashlib.sha256((sys.argv[1]+sys.argv[2]).encode()).hexdigest())' \
            "$salt" "$v" >> "$repo/secrets/.secret-fingerprints"
    done
}

# ── 1. The failure that actually happened: prose, no shape ────────────────────
# The vault passphrase entered via a sentence in a tracked report. No
# shape-based pattern can match this; only a value fingerprint can.
test_blocks_prose_secret_via_fingerprint() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "reports/audit.md" \
        "The audit found the passphrase correct-horse-battery-staple in a gitignored file."
    local rc=0; _run_guard "$repo" "git commit -m 'audit report'" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "prose secret matching a fingerprint must BLOCK"
}
run_test "blocks a secret written as prose, matched by fingerprint" test_blocks_prose_secret_via_fingerprint

# ── 1b. The SAME failure in any repo but cfg-agent-fleet ──────────────────────
# CFG-667. FP_FILE is "$ROOT/secrets/.secret-fingerprints" — repo-relative. Only
# cfg-agent-fleet has that file, so in the other 14 fleet repos the guard
# silently degrades to shape-only, which is the half that provably cannot match
# prose. Three of the four historical leaks were prose, and one of them was in
# a customer-facing project. The env override exists in the code and was set
# nowhere, so the detector that matters was inert exactly where it was needed.
test_env_override_arms_a_repo_without_its_own_fingerprints() {
    local repo fpdir
    repo="$(_mkrepo)"
    # A separate repo supplies the fingerprints — as cfg-agent-fleet does for the fleet.
    fpdir="$(_mkrepo)"
    _mkfingerprints "$fpdir" "correct-horse-battery-staple"
    # The repo under test has NO fingerprints of its own. This is the real case.
    [ -e "$repo/secrets/.secret-fingerprints" ] && return 1
    _stage "$repo" "docs/pending-next-session.md" \
        "Console login is jeltz, the password is correct-horse-battery-staple."
    local rc=0
    CC_SECRET_FINGERPRINTS_OVERRIDE="$fpdir/secrets/.secret-fingerprints" \
    CC_SECRET_SALT_OVERRIDE="$fpdir/secrets/.fingerprint-salt" \
        _run_guard "$repo" "git commit -m handover" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a repo without its own fingerprints must still value-match via CC_SECRET_FINGERPRINTS"
}
run_test "env override arms value-matching in a repo with no fingerprints of its own" test_env_override_arms_a_repo_without_its_own_fingerprints

# ── 1c. The template layout: fingerprints under setup/secrets/ (CFG-869) ──────
# The public template ships its vault scaffold as setup/secrets/, not secrets/.
# With FP_FILE fixed to "$ROOT/secrets/…" the value detector never armed in a
# template clone even when the fingerprint files existed. Both layouts must work.
_run_guard_no_env() {  # like _run_guard, but with NO fingerprint env override at all
    local repo="$1" cmd="$2" rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
        "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$cmd")" \
        | (cd "$repo" && env -u CC_SECRET_FINGERPRINTS -u CC_SECRET_SALT bash "$GUARD") \
          2>"$TEST_TMPDIR/guard.err" || rc=$?
    return "$rc"
}
test_setup_secrets_layout_arms_value_detector() {
    local repo; repo="$(_mkrepo)"
    # Move the scaffold to the template layout: setup/secrets/, no secrets/ at all.
    mkdir -p "$repo/setup/secrets"; rmdir "$repo/secrets" 2>/dev/null || true
    [ -d "$repo/secrets" ] && return 1
    local salt="testsalt0123456789"
    printf '%s' "$salt" > "$repo/setup/secrets/.fingerprint-salt"
    python3 -c 'import hashlib,sys;print(hashlib.sha256((sys.argv[1]+sys.argv[2]).encode()).hexdigest())' \
        "$salt" "correct-horse-battery-staple" > "$repo/setup/secrets/.secret-fingerprints"
    _stage "$repo" "reports/audit.md" \
        "The audit found the passphrase correct-horse-battery-staple in a gitignored file."
    local rc=0; _run_guard_no_env "$repo" "git commit -m 'audit report'" || rc=$?
    echo "    measured: rc=$rc with fingerprints under setup/secrets/ and no secrets/ dir"
    assert_eq "2" "$rc" "fingerprints under setup/secrets/ (template layout) must arm the value detector"
}
run_test "template layout: fingerprints under setup/secrets/ arm the value detector (CFG-869)" \
    test_setup_secrets_layout_arms_value_detector

test_secrets_layout_still_preferred_when_both_exist() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"        # secrets/ (root layout)
    mkdir -p "$repo/setup/secrets"                                  # an EMPTY template dir beside it
    _stage "$repo" "reports/audit.md" "passphrase correct-horse-battery-staple written as prose"
    local rc=0; _run_guard_no_env "$repo" "git commit -m 'audit report'" || rc=$?
    assert_eq "2" "$rc" "with both dirs present the root secrets/ fingerprints must still be read"
}
run_test "root secrets/ layout keeps precedence when setup/secrets/ also exists (CFG-869)" \
    test_secrets_layout_still_preferred_when_both_exist

# The deployment half: the override must actually be SET, or the code path above
# is dead everywhere. Asserts the shipped settings template arms it.
test_settings_template_arms_the_override() {
    local out
    out=$(python3 - "$REPO_ROOT/setup/config/settings.json" <<'PYEOF'
import json,sys
env=json.load(open(sys.argv[1])).get("env",{})
print(env.get("CC_SECRET_FINGERPRINTS",""), env.get("CC_SECRET_SALT",""))
PYEOF
)
    assert_contains "$out" ".secret-fingerprints" "settings template must export CC_SECRET_FINGERPRINTS" || return 1
    assert_contains "$out" ".fingerprint-salt" "settings template must export CC_SECRET_SALT"
}
run_test "settings template arms the fingerprint override fleet-wide" test_settings_template_arms_the_override

# ── 2. Shape-based secrets still blocked ──────────────────────────────────────
test_blocks_shaped_token() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "docs/notes.md" "export GH=ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m notes" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a shaped credential token must BLOCK"
}
run_test "blocks a shape-matched credential token" test_blocks_shaped_token

# ── 3. It must fire on an ORDINARY git commit, not only the hook's own path ───
test_fires_on_plain_commit_with_c_flag() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "docs/session-log.md" "NAS admin password is correct-horse-battery-staple"
    local rc=0
    # invoked from elsewhere, targeting the repo with -C — the common fleet form
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
        "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "git -C $repo commit -m log")" \
        | CC_SECRET_FINGERPRINTS="$repo/secrets/.secret-fingerprints" \
          CC_SECRET_SALT="$repo/secrets/.fingerprint-salt" \
          bash "$GUARD" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "guard must resolve the repo from 'git -C <dir> commit'"
}
run_test "fires on 'git -C <dir> commit', not just the cwd repo" test_fires_on_plain_commit_with_c_flag

# ── 4. Clean diff passes ──────────────────────────────────────────────────────
test_allows_clean_diff() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "docs/session-log.md" "Nothing sensitive here, just ordinary prose."
    local rc=0; _run_guard "$repo" "git commit -m log" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a clean staged diff must pass"
}
run_test "allows a clean staged diff" test_allows_clean_diff

# ── 4b. CFG-662: the three false-positive classes a sibling repo's own guard had to exempt ──
# A guard that false-blocks trains the bypass (CFG-513). Each case is a shape that exists
# in this fleet's repos; none carries a credential.
test_allows_shell_prompt_string() {   # cfg's own vps/setup-web-terminal.sh:98
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "vps/setup.sh" 'read -rsp "ttyd password: " TTYD_PASS'
    local rc=0; _run_guard "$repo" "git commit -m prompt" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a read -rsp prompt string names a password but holds none (measured rc=$rc)"
}
run_test "CFG-662: a shell prompt string ('read -rsp \"… password: \"') passes" test_allows_shell_prompt_string

test_allows_allcaps_placeholders_by_value() {   # infrastructure mail-relay config.json.example shape
    local repo; repo="$(_mkrepo)"
    local body='{"gmail": {"address": "alice@example.com", "app_password": "GMAIL_APP_PASSWORD_HERE"},
 "accounts": [{"address": "bob@example.com", "password": "HOSTINGER_PW"}]}
'
    _stage "$repo" "scripts/config.json.example" "$body"
    local rc=0; _run_guard "$repo" "git commit -m example" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "ALL_CAPS placeholder values pass in a .example file (measured rc=$rc)"
    repo="$(_mkrepo)"
    _stage "$repo" "scripts/config.json" "$body"
    rc=0; _run_guard "$repo" "git commit -m config" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "the same placeholders pass under a non-.example name: judged by value, not filename (measured rc=$rc)"
}
run_test "CFG-662: ALL_CAPS placeholder values pass, judged by value not filename" test_allows_allcaps_placeholders_by_value

test_allows_base64_run_containing_akia() {
    local repo; repo="$(_mkrepo)"
    # A base64 run (a data URI) that happens to contain AKIA + 16 [0-9A-Z] mid-string.
    _stage "$repo" "docs/icon.md" '![i](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAKIAB2C3D4E5F6G7H8I9J0dGVzdCBwbmcgYm9keQ==)'
    local rc=0; _run_guard "$repo" "git commit -m icon" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a base64 run that merely contains AKIA is not an AWS key (measured rc=$rc)"
    # Control: a real-shaped standalone key id must still BLOCK.
    repo="$(_mkrepo)"
    _stage "$repo" "docs/notes.md" 'aws_access_key_id = AKIAIOSFODNN7EXAMPLE'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m aws" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a standalone AKIA key id still blocks (measured rc=$rc)"
}
run_test "CFG-662: a base64 run containing AKIA passes; a standalone key id still blocks" test_allows_base64_run_containing_akia

# ── 4c. CFG-890: a keyword assignment is judged on its VALUE ─────────────────
# Two defects the CFG-662 cases exposed. (a) FALSE NEGATIVE: the shape pattern
# needed the keyword immediately followed by [:=], so a JSON-quoted key —
# "password": "…" — never matched and a real credential in a .json went
# through. The CFG-662 placeholder case above passed for that wrong reason.
# (b) FALSE POSITIVE: a lowercase YAML/env key such as smtp_password with the
# ALL_CAPS placeholder CHANGE_ME_PASSWORD blocked. The chosen fix (option i) allows an
# optional '"' after the keyword and exempts a value shaped like a placeholder —
# judged on the matched value only, never the line and never the filename. A
# false negative is far worse than a false positive, so the exemption is kept
# narrow and the cases below pin where it ends. All values are fictional.

test_blocks_json_quoted_password() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "config/mail.json" '{"password": "Xk9vQ2mLp4Rt"}'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m config" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a JSON-quoted key with a real-looking value must BLOCK (measured rc=$rc)"
}
run_test "CFG-890: JSON-quoted \"password\": \"<value>\" blocks" test_blocks_json_quoted_password

test_blocks_json_quoted_password_among_other_keys() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "config/mail.json" \
        '{"host": "mail.example.com", "port": 587, "user": "alice", "password": "Xk9vQ2mLp4Rt", "tls": true}'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m config" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "the same key inside single-line JSON with other keys around it must BLOCK (measured rc=$rc)"
}
run_test "CFG-890: JSON-quoted password among other keys on one line blocks" test_blocks_json_quoted_password_among_other_keys

test_allows_yaml_allcaps_placeholder_after_lowercase_key() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "deploy/config.yaml" 'smtp_password: CHANGE_ME_PASSWORD'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m yaml" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a lowercase key with an ALL_CAPS placeholder value passes (measured rc=$rc)"
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env.example" 'DB_PASSWORD=REPLACE_WITH_REAL_PASSWORD'
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "an env-style placeholder passes (measured rc=$rc)"
}
run_test "CFG-890: a lowercase YAML key with the placeholder CHANGE_ME_PASSWORD passes" test_allows_yaml_allcaps_placeholder_after_lowercase_key

test_allows_json_quoted_allcaps_placeholder() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "config/mail.json" '{"user": "alice", "password": "YOUR_PASSWORD_HERE", "tls": true}'
    local rc=0; _run_guard "$repo" "git commit -m config" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a JSON-quoted key with an ALL_CAPS placeholder value passes (measured rc=$rc)"
}
run_test "CFG-890: JSON-quoted \"password\": \"YOUR_PASSWORD_HERE\" passes" test_allows_json_quoted_allcaps_placeholder

test_blocks_mixed_case_value_after_lowercase_key() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "deploy/config.yaml" 'smtp_password: Xk9vQ2mLp4Rt'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m yaml" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a value that starts with a capital but carries lowercase entropy must still BLOCK (measured rc=$rc)"
}
run_test "CFG-890: a mixed-case real-looking value after a lowercase key still blocks" test_blocks_mixed_case_value_after_lowercase_key

test_blocks_digit_heavy_allcaps_value() {
    # Shaped like a placeholder by the letter class alone — capitals and digits —
    # but a placeholder is a word, and three digits make it a key, not a word.
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "deploy/config.yaml" 'smtp_password: X9K2M4P7Q1R5'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m yaml" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "an ALL_CAPS value with digit-heavy entropy must still BLOCK (measured rc=$rc)"
}
run_test "CFG-890: an ALL_CAPS but digit-heavy value still blocks" test_blocks_digit_heavy_allcaps_value

test_placeholder_exemption_is_per_value_not_per_line() {
    # One line, two assignments: a placeholder and a real-looking value. Exempting
    # the line because the first value is a placeholder would let the second through.
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "config/mail.json" '{"password": "CHANGE_ME_PASSWORD", "secret": "Xk9vQ2mLp4Rt"}'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m config" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a real-looking value beside a placeholder on the same line must BLOCK (measured rc=$rc)"
}
run_test "CFG-890: the placeholder exemption is per matched value, not per line" test_placeholder_exemption_is_per_value_not_per_line

# ── 4e. Q-IV-HIST / CFG-1054: a closing shell quote is closing punctuation ──
# A JSON fixture wrapped in a shell single-quoted string ends with "}]}'" — the
# trailing "'" is a closing SHELL quote, not part of the value. The placeholder
# regex excluded it from the closer class []}),;], so the placeholder was read as
# a real value and the pre-push hook refused any push carrying those commits.

test_allows_placeholder_followed_by_shell_closing_quote() {
    local repo; repo="$(_mkrepo)"
    # Build the line at runtime so this test file itself does not carry the shape
    # the old detector blocks (a placeholder followed by ' on one line).
    local q="'"
    local kw="password"
    local line; line="{\"${kw}\": \"HOSTINGER_PW\"}]}"
    line="${line}${q}"
    _stage "$repo" "tests/fixture.sh" "    local body=${q}${line}"
    local rc=0; _run_guard "$repo" "git commit -m fixture" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a JSON ALL_CAPS placeholder followed by closing shell quote must pass (measured rc=$rc)"
}
run_test "Q-IV-HIST: a placeholder followed by a closing shell quote passes" \
    test_allows_placeholder_followed_by_shell_closing_quote

test_blocks_real_value_followed_by_shell_closing_quote() {
    local repo; repo="$(_mkrepo)"
    # A mixed-case real-looking value in the same position must still block.
    local q="'"
    local val; val="Xk$(printf '9vQ2mLp')4Rt"
    local line; line="{\"password\": \"${val}\"}]}${q}"
    _stage "$repo" "tests/fixture.sh" "    local body=${q}${line}"  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m fixture" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a real-looking value followed by a closing shell quote must still BLOCK (measured rc=$rc)"
}
run_test "Q-IV-HIST: a real-looking value followed by a closing shell quote still blocks" \
    test_blocks_real_value_followed_by_shell_closing_quote

test_placeholder_followed_by_quote_then_junk_still_blocks() {
    local repo; repo="$(_mkrepo)"
    # A placeholder followed by ' then more non-closer text should not pass,
    # because the regex is anchored at $. Ensures the fix is narrow.
    local q="'"
    local kw="password"
    local line; line="{\"${kw}\": \"HOSTINGER_PW\"}]}"
    line="${line}${q}xyz"
    _stage "$repo" "tests/fixture.sh" "    local body=${q}${line}"
    local rc=0; _run_guard "$repo" "git commit -m fixture" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a placeholder followed by a quote then non-closer text still blocks (measured rc=$rc)"
}
run_test "Q-IV-HIST: a placeholder then quote then trailing text still blocks" \
    test_placeholder_followed_by_quote_then_junk_still_blocks

# ── 4f. CFG-891: three more false negatives, and the value rule that makes the third safe ──
# Measured by the CFG-890 build (2026-10-30), pre-existing: (1) a Python dict quotes its
# keys with ', and the prefix allowed only " — a single-quoted key with a real value
# passed. (2) The sibling 40+-base64 rule for key/token/secret had the same quoting gap,
# so a JSON-quoted "api_key" with a 40+ char base64 value passed. (3) The keyword match
# was case-sensitive, so every UPPERCASE .env key with a real value (DB_PASSWORD, then
# the value) passed. Case-insensitivity alone would block the reference shapes an .env
# file is full of (a path, a $VAR, an empty value), so the value rule gains exemptions
# beside the ALL_CAPS placeholder: a variable reference, a path, a URL without userinfo
# and a sub-floor value — each judged per value, each pinned below at the edge where it
# stops. The minimum value length stays at six, the floor the CFG-890 rule and the
# fingerprint tokenizer already use. The known false positives — a `********` or a
# `<redacted>` value after a lowercase key — are unchanged.
# All values are fictional. The pragma on a PASS-case line below exempts that line of
# THIS file for the older rules still deployed when it is committed; the fixture content
# inside the quotes carries no marker, so the test still exercises the guard.

test_blocks_python_dict_single_quoted_password() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "app/settings.py" "DATABASES = {'host': 'db', 'password': 'Xk9vQ2mLp4Rt', 'port': 5432}"  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m settings" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a single-quoted Python dict key with a real-looking value must BLOCK (measured rc=$rc)"
}
run_test "CFG-891 (1): a single-quoted Python dict password key with a real value blocks" test_blocks_python_dict_single_quoted_password

test_allows_python_dict_single_quoted_placeholder() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "app/settings.py" "DATABASES = {'host': 'db', 'password': 'YOUR_PASSWORD_HERE', 'port': 5432}"
    local rc=0; _run_guard "$repo" "git commit -m settings" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "the placeholder exemption must follow the ' widening (measured rc=$rc)"
}
run_test "CFG-891 (1): Python dict 'password': 'YOUR_PASSWORD_HERE' passes" test_allows_python_dict_single_quoted_placeholder

test_blocks_json_quoted_api_key_base64() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "config/client.json" '{"endpoint": "https://api.example.com", "api_key": "QWxhZGRpbjpvcGVuIHNlc2FtZQ9KzRlN2YxYjA4ZTk3Mw=="}'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m client" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" 'a JSON-quoted "api_key" with a 40+ char base64 value must BLOCK (measured rc='"$rc"')' || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'API_KEY=QWxhZGRpbjpvcGVuIHNlc2FtZQ9KzRlN2YxYjA4ZTk3Mw=='  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "the same rule must reach an UPPERCASE .env key (measured rc=$rc)"
}
run_test "CFG-891 (2): JSON \"api_key\": \"<40+ base64>\" blocks, and so does API_KEY=<40+ base64>" test_blocks_json_quoted_api_key_base64

test_blocks_uppercase_env_password_with_real_value() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=Xk9vQ2mLp4Rt'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "an UPPERCASE .env key with a real-looking value must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "docker-compose.yml" '      POSTGRES_PASSWORD: correct-horse-battery-staple'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m compose" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "an UPPERCASE compose key with a lowercase passphrase value must BLOCK (measured rc=$rc)"
}
run_test "CFG-891 (3): DB_PASSWORD and POSTGRES_PASSWORD with real values block" test_blocks_uppercase_env_password_with_real_value

test_allows_env_reference_shapes() {
    # The shapes an .env or compose file is full of, none of them a credential. One repo,
    # one commit: every line must pass together, as a real .env would carry them together.
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'PASSWORD_FILE=/run/secrets/db_password'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD='
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=${DB_PASSWORD}'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=$DB_PASSWORD'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=${DB_PASSWORD:-}'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=$(cat /run/secrets/db_password)'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=CHANGE_ME'
    _stage "$repo" "deploy/.env" 'PRIVATE_KEY=/etc/ssl/private/server.key'
    _stage "$repo" "deploy/.env" 'PRIVATE_KEY=./certs/server.key'
    _stage "$repo" "deploy/.env" 'PRIVATE_KEY=~/.ssh/id_ed25519'
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=op://Fleet/postgres/password'
    _stage "$repo" "deploy/.env" 'PRIVATE_KEY=file:///run/secrets/tls.key'
    _stage "$repo" "docker-compose.yml" '      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set it in .env}'
    local rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "path, empty, variable, placeholder and URL values after an UPPERCASE key must pass (measured rc=$rc)"
}
run_test "CFG-891 (3): PASSWORD_FILE=/path, DB_PASSWORD=, \${VAR}, \$VAR, \$(…), CHANGE_ME, a path and a URL pass" test_allows_env_reference_shapes

test_reference_exemptions_apply_to_lowercase_keys_too() {
    # Measured 2026-12-02 against the CFG-890 rule: both of these BLOCKED. One value rule
    # for every key, so an Ansible template and a key path pass after a lowercase key as well.
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "roles/db/defaults/main.yml" 'db_password: {{vault_db_password}}'  # pragma: allowlist secret
    _stage "$repo" "roles/db/defaults/main.yml" 'private_key: /etc/ssh/id_rsa'  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m role" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a template reference and a path after a lowercase key must pass (measured rc=$rc)"
}
run_test "CFG-891 (3): {{template}} and /path values pass after a lowercase key too" test_reference_exemptions_apply_to_lowercase_keys_too

test_allows_shapes_measured_on_fleet_content() {
    # Measured 2026-12-02 over six fleet repos: every committed line the widened keyword
    # match would newly block and the old one did not, by value SHAPE (never by value).
    # The fixtures below reproduce each false-positive class found: a template placeholder
    # wrapped in underscores (the fleet's own mcp.json.template), a Python expression
    # after a single-quoted key (an unquoted value there is code, not a literal), an
    # f-string interpolation, a command substitution whole or mid-value, and a value
    # under six chars once its quotes and closers are taken off.
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "setup/config/mcp.json.template" '      "TWITTER_ACCESS_SECRET": "__TWITTER_ACCESS_SECRET__",'
    _stage "$repo" "scripts/oauth.py" "    'client_secret': cfg.client_secret,"
    _stage "$repo" "scripts/oauth.py" "    'client_secret': os.environ['LINKEDIN_CLIENT_SECRET'],"
    _stage "$repo" "scripts/kc.py" '    f"KC_PASSWORD={kc_pw}",'
    _stage "$repo" "scripts/smoke.sh" 'PASSWORD="$(cat /run/secrets/pw)"'
    _stage "$repo" "scripts/smoke.sh" 'SECRET="fixture-$(date +%s)"'
    _stage "$repo" "tests/t.sh" "    local body='{\"SECRET\": \"x\"}}'"
    _stage "$repo" "scripts/kc.py" "    'PASSWORD=%s\\n'"
    local rc=0; _run_guard "$repo" "git commit -m shapes" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "__PLACEHOLDER__, a Python expression, {f-string}, \$(cmd) and a sub-floor value must pass (measured rc=$rc)"
}
run_test "CFG-891: the false-positive shapes measured on fleet content pass" test_allows_shapes_measured_on_fleet_content

test_reference_exemptions_do_not_swallow_a_following_value() {
    # Minified JSON puts the rest of the object into the value token. An exemption that
    # ended in .* would let a real value ride behind a URL, a $(…) or a path.
    local repo rc
    repo="$(_mkrepo)"
    _stage "$repo" "config/min.json" '{"password":"op://x/y","secret":"Xk9vQ2mLp4Rt"}'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m min" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a real value behind a URL in minified JSON must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "config/min.json" '{"password":"$(x)","secret":"Xk9vQ2mLp4Rt"}'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m min" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a real value behind a \$(…) in minified JSON must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "config/min.json" '{"password":"/run/x","secret":"Xk9vQ2mLp4Rt"}'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m min" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a real value behind a path in minified JSON must BLOCK (measured rc=$rc)"
}
run_test "CFG-891: an exemption never swallows a following value in minified JSON" test_reference_exemptions_do_not_swallow_a_following_value

test_reference_exemptions_stop_at_the_edge() {
    # Each exemption pinned where it ends: a value that merely resembles a reference blocks.
    local repo rc
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'SECRET=redis://:Xk9vQ2mLp4Rt@cache:6379/0'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a URL with userinfo carries the credential it names and must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=${DB_PASSWORD:-Xk9vQ2mLp4Rt}'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a non-empty default inside \${…} is a committed literal and must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=$ecretPa55w0rd'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a \$-prefixed value that is not an ALL_CAPS name must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=/Xk9vQ2mLp4Rt'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a single-segment slash value is not a path and must BLOCK (measured rc=$rc)" || return 1
    repo="$(_mkrepo)"
    _stage "$repo" "deploy/.env" 'DB_PASSWORD=changeme'  # pragma: allowlist secret
    rc=0; _run_guard "$repo" "git commit -m env" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a lowercase word is a value by the CFG-890 convention (it blocks after a lowercase key too) and must BLOCK (measured rc=$rc)"
}
run_test "CFG-891 (3): userinfo URL, \${X:-default}, \$ecretPa55, /onesegment and changeme still block" test_reference_exemptions_stop_at_the_edge

test_value_rule_fails_closed_when_a_regex_cannot_compile() {
    # CFG-892 principle, applied to the value rule: a detector that cannot run refuses, it
    # never silently passes. A grep that rejects one exemption regex (exit 2) must leave a
    # reference-shaped value judged UNSAFE, not exempt — the unguarded `|| return 1` read
    # "grep failed" and "no value left" alike as safe. Direct lib call: the guard's hook
    # path cannot inject a broken regex.
    local rc=0
    bash -c 'source "$1"; SECRET_REF_PATH="("; printf "%s\n" "\$DB_PASSWORD" | _secret_values_unsafe' \
        _ "$REPO_ROOT/global/hooks/lib-secret-detect.sh" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a value rule whose regex fails to compile must report the value unsafe (fail closed), measured rc=$rc"
}
run_test "CFG-891: the value rule fails closed when an exemption regex cannot compile" \
    test_value_rule_fails_closed_when_a_regex_cannot_compile

# ── 5. CFG-621 lesson: never match the commit MESSAGE ─────────────────────────
# vault-read-guard.sh blocks commits because the word "more" appears in an -m
# body. This guard must read the staged diff only, so a message that quotes a
# secret-shaped string while the diff is clean still passes.
test_ignores_commit_message_content() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "docs/session-log.md" "ordinary line"
    local rc=0
    _run_guard "$repo" "git commit -m 'rotate the password: see vault-ops for more'" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "guard must not scan the commit message, only the staged diff"
}
run_test "does not match the commit message (CFG-621 class)" test_ignores_commit_message_content

# ── 6. Narrowness: unrelated commands and tools are untouched ─────────────────
test_ignores_non_commit_bash() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "docs/session-log.md" "passphrase correct-horse-battery-staple"
    local rc=0; _run_guard "$repo" "git status" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a non-commit git command must pass even with a dirty index"
}
run_test "ignores Bash commands that are not a commit" test_ignores_non_commit_bash

test_ignores_non_bash_tool() {
    local rc=0; _run_guard_tool "Read" || rc=$?
    assert_eq "0" "$rc" "non-Bash tools must pass"
}
run_test "ignores non-Bash tools" test_ignores_non_bash_tool

# ── 7. Degradation: no fingerprint file means shape-only, never a hard error ──
test_degrades_without_fingerprints() {
    local repo; repo="$(_mkrepo)"   # no _mkfingerprints call
    _stage "$repo" "docs/session-log.md" "ordinary line"
    local rc=0; _run_guard "$repo" "git commit -m log" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "absent fingerprint file must degrade to shape-only, not error"
}
run_test "degrades to shape-only when no fingerprint file exists" test_degrades_without_fingerprints

# ── 8. The guard must never print the secret value ────────────────────────────
# A block message that echoes the matched line would put the credential into the
# transcript and the scrollback — the exact exposure being prevented.
test_block_message_hides_value() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "reports/audit.md" "passphrase correct-horse-battery-staple here"
    local out; out="$( _run_guard "$repo" "git commit -m audit" 2>&1 >/dev/null || true )"
    assert_not_contains "$out" "correct-horse-battery-staple" \
        "block message must name the file, never the value"
    assert_contains "$out" "reports/audit.md" "block message must name the offending file"
}
run_test "block message names the file but never the value" test_block_message_hides_value

# ── 9. The allowlist marker, and its narrowness ───────────────────────────────
# Documentation about secret scanning has to contain secret-shaped examples;
# this guard blocked its own first real commit for exactly that reason. The
# marker must exempt the line that carries it and NOTHING else, so an unmarked
# line with identical content still blocks.
test_allowlist_marker_exempts_that_line() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "docs/notes.md" \
        "example only: ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  # pragma: allowlist secret"
    local rc=0; _run_guard "$repo" "git commit -m notes" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a line carrying the allowlist marker must pass"
}
run_test "allowlist marker exempts the line that carries it" test_allowlist_marker_exempts_that_line

test_allowlist_marker_does_not_exempt_neighbours() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "docs/notes.md" \
        "documented: ghp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  # pragma: allowlist secret"
    _stage "$repo" "docs/notes.md" \
        "real leak: ghp_cccccccccccccccccccccccccccccccccccc"  # pragma: allowlist secret
    local rc=0; _run_guard "$repo" "git commit -m notes" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "an unmarked line in the same file must still BLOCK"
}
run_test "allowlist marker does not exempt neighbouring lines" test_allowlist_marker_does_not_exempt_neighbours

# ── 10. CFG-668: the commit forms that never touch the index first ───────────
# The guard read `git diff --cached` and nothing else, so a commit that stages
# and commits in one step — a modified TRACKED file, which is exactly the shape
# of a handover or a knowledge file being edited — went through unexamined.
# This suite had zero such cases, so the gap was invisible from inside it.
#
# Every case below modifies a tracked file WITHOUT staging it, then issues the
# form of commit that would carry it. The staged diff is clean in all of them.

# Modify a tracked file in the working tree without staging it.
_modify() {  # _modify <repo> <relpath> <content>
    printf '%s\n' "$3" >> "$1/$2"
}

# Like _run_guard, but the Bash call's cwd is <cwd> — pathspecs resolve there.
_run_guard_in() {  # usage: _run_guard_in <repo> <cwd> <command>; returns rc
    local repo="$1" cwd="$2" cmd="$3" rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
        "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$cmd")" \
        | (cd "$cwd" \
           && export CC_SECRET_FINGERPRINTS="$repo/secrets/.secret-fingerprints" \
           && export CC_SECRET_SALT="$repo/secrets/.fingerprint-salt" \
           && bash "$GUARD") 2>"$TEST_TMPDIR/guard.err" || rc=$?
    cat "$TEST_TMPDIR/guard.err" >&2
    return "$rc"
}

# A repo with one unstaged secret in a tracked file and nothing staged.
_mkrepo_with_unstaged_secret() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _modify "$repo" "docs/session-log.md" "NAS admin password is correct-horse-battery-staple"
    echo "$repo"
}

test_blocks_commit_dash_a() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0 out
    out="$( _run_guard "$repo" "git commit -a -m log" 2>&1 >/dev/null )" || rc=$?
    assert_eq "2" "$rc" "'git commit -a' commits the unstaged edit, so it must BLOCK" || return 1
    assert_contains "$out" "docs/session-log.md" "the block message must name the file the -a commit carries"
}
run_test "blocks 'git commit -a' carrying an unstaged secret (CFG-668)" test_blocks_commit_dash_a

test_blocks_commit_dash_am() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit -am 'log update'" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit -am' must BLOCK"
}
run_test "blocks 'git commit -am' (CFG-668)" test_blocks_commit_dash_am

# CFG-897: lib-commit-scan.sh folds a `git add` earlier in the same Bash call into the commit
# it precedes, so the working-tree content of the added paths is read too (PreToolUse runs
# before the add; the index does not show it yet). Over-read only — the index is still read.
test_blocks_add_then_commit_same_call() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git add docs/session-log.md && git commit -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "exit was $rc: a secret in a file staged by 'git add f && git commit' in the same call must BLOCK (2)"
}
run_test "blocks a secret staged by 'git add <file> && git commit' in one call (CFG-897)" test_blocks_add_then_commit_same_call

test_blocks_commit_all_long() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit --all -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit --all' must BLOCK"
}
run_test "blocks 'git commit --all' (CFG-668)" test_blocks_commit_all_long

test_blocks_commit_short_cluster_with_a() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit -qam log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'-qam' carries -a inside a short-flag cluster and must BLOCK"
}
run_test "blocks '-a' inside a short-flag cluster (-qam) (CFG-668)" test_blocks_commit_short_cluster_with_a

test_blocks_commit_am_with_heredoc_message() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0
    _run_guard "$repo" "git commit -am \"\$(cat <<'EOF'
log update

Body text.
EOF
)\"" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "-am with a heredoc message is still an -a commit and must BLOCK"
}
run_test "blocks '-am' with a heredoc message (CFG-668)" test_blocks_commit_am_with_heredoc_message

test_blocks_commit_dash_a_via_C_flag() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0
    _run_guard_in "$repo" "$TEST_TMPDIR" "git -C $repo commit -am log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git -C <dir> commit -am' must resolve the repo and BLOCK"
}
run_test "blocks 'git -C <dir> commit -am' (CFG-668)" test_blocks_commit_dash_a_via_C_flag

test_blocks_commit_with_pathspec() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit -m log docs/session-log.md" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit <path>' commits the working-tree file and must BLOCK"
}
run_test "blocks 'git commit <path>' carrying an unstaged secret (CFG-668)" test_blocks_commit_with_pathspec

test_blocks_commit_with_pathspec_after_double_dash() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit -m log -- docs/session-log.md" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit -- <path>' must BLOCK"
}
run_test "blocks 'git commit -- <path>' (CFG-668)" test_blocks_commit_with_pathspec_after_double_dash

test_blocks_commit_only() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit --only docs/session-log.md -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit --only <path>' must BLOCK" || return 1
    rc=0; _run_guard "$repo" "git commit -o docs/session-log.md -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit -o <path>' must BLOCK"
}
run_test "blocks 'git commit --only/-o <path>' (CFG-668)" test_blocks_commit_only

test_blocks_commit_include() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "git commit --include docs/session-log.md -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit --include <path>' must BLOCK" || return 1
    rc=0; _run_guard "$repo" "git commit -i docs/session-log.md -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'git commit -i <path>' must BLOCK"
}
run_test "blocks 'git commit --include/-i <path>' (CFG-668)" test_blocks_commit_include

test_include_still_scans_the_index() {
    # --include = index PLUS the named paths; a staged secret elsewhere must not
    # slip through just because a clean path was named.
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _stage "$repo" "reports/audit.md" "passphrase correct-horse-battery-staple"
    _modify "$repo" "docs/session-log.md" "ordinary line"
    local rc=0; _run_guard "$repo" "git commit -i docs/session-log.md -m log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "--include must scan the index as well as the named paths"
}
run_test "--include scans the index as well as the named paths (CFG-668)" test_include_still_scans_the_index

test_pathspec_resolves_against_command_cwd() {
    # A Bash call issued from a subdirectory names the path relative to it.
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0
    _run_guard_in "$repo" "$repo/docs" "git commit -m log session-log.md" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a pathspec relative to the call's cwd must still be scanned"
}
run_test "pathspec resolves against the call's cwd, not the repo root (CFG-668)" test_pathspec_resolves_against_command_cwd

# ── 10b. Narrowness: the working tree is read ONLY when the commit carries it ─
# A guard that false-blocks trains the bypass (CFG-513). A plain commit must
# stay index-only, message words must never be mistaken for pathspecs, and an
# untracked file is never part of a -a commit.

test_plain_commit_ignores_unstaged_working_tree() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    _stage "$repo" "docs/notes.md" "ordinary staged line"
    local rc=0; _run_guard "$repo" "git commit -m notes" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a plain commit records the index only; the unstaged secret is not in it"
}
run_test "plain commit does not scan unstaged working-tree edits" test_plain_commit_ignores_unstaged_working_tree

test_message_words_are_not_pathspecs() {
    # 'docs' is a real directory holding an unstaged secret. Naive word-splitting
    # of the -m body would hand it to the pathspec scan and false-block.
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    _stage "$repo" "docs/notes.md" "ordinary staged line"
    local rc=0
    _run_guard "$repo" "git commit -m 'update docs and README' --author 'docs <d@d>'" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "words inside a quoted -m body or an option value must not be read as pathspecs"
}
run_test "message words and option values are not mistaken for pathspecs" test_message_words_are_not_pathspecs

test_dash_a_ignores_untracked_files() {
    local repo; repo="$(_mkrepo)"
    _mkfingerprints "$repo" "correct-horse-battery-staple"
    _modify "$repo" "docs/session-log.md" "ordinary edit"
    printf '%s\n' "passphrase correct-horse-battery-staple" > "$repo/docs/untracked.md"
    local rc=0; _run_guard "$repo" "git commit -am log" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "-a never commits an untracked file, so it must not be scanned"
}
run_test "-a does not scan untracked files" test_dash_a_ignores_untracked_files

# ── 10c. CFG-668 repair: the index is ALWAYS read ───────────────────────────
# The first CFG-668 fix scanned the working tree for named paths and then
# STOPPED reading the index. The word-splitter did not know redirections, heredoc
# bodies or line continuations, so `2>&1`, `>/dev/null`, `<<'EOF'` and a
# message with "(x)" in it became "pathspecs", the index was skipped, and a
# STAGED credential in an everyday commit shape was committed unexamined. The
# base guard blocked every one of these because it always read --cached. So
# each shape below stages a secret and must BLOCK: whatever else the guard
# learns to read, it may never read less than the index.

# A repo with one STAGED shaped token and an otherwise clean tree.
_mkrepo_with_staged_token() {
    local repo; repo="$(_mkrepo)"
    _stage "$repo" "docs/notes.md" "token ghp_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"  # pragma: allowlist secret
    echo "$repo"
}

_assert_staged_blocks() {  # _assert_staged_blocks <command> <label>
    local repo; repo="$(_mkrepo_with_staged_token)"
    local rc=0; _run_guard "$repo" "$1" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "staged secret must BLOCK for: $2"
}

test_staged_blocks_stderr_merge_and_pipe() {
    _assert_staged_blocks 'git commit -m "update docs" 2>&1 | tail -5' "2>&1 | tail"
}
run_test "staged secret blocks: commit ... 2>&1 | tail (CFG-668 repair)" test_staged_blocks_stderr_merge_and_pipe

test_staged_blocks_stderr_to_devnull() {
    _assert_staged_blocks 'git commit -q -m x 2>/dev/null' "2>/dev/null"
}
run_test "staged secret blocks: commit ... 2>/dev/null (CFG-668 repair)" test_staged_blocks_stderr_to_devnull

test_staged_blocks_stdout_to_devnull() {
    _assert_staged_blocks 'git commit -m "update docs" > /dev/null' "> /dev/null"
}
run_test "staged secret blocks: commit ... > /dev/null (CFG-668 repair)" test_staged_blocks_stdout_to_devnull

test_staged_blocks_stdin_from_devnull() {
    _assert_staged_blocks 'git commit -m "update docs" </dev/null' "</dev/null"
}
run_test "staged secret blocks: commit ... </dev/null (CFG-668 repair)" test_staged_blocks_stdin_from_devnull

test_staged_blocks_message_from_stdin_heredoc() {
    _assert_staged_blocks "git commit -F - <<'EOF'
update docs
EOF" "-F - <<'EOF'"
}
run_test "staged secret blocks: commit -F - <<'EOF' (CFG-668 repair)" test_staged_blocks_message_from_stdin_heredoc

test_staged_blocks_line_continuation() {
    _assert_staged_blocks 'git commit \
  -m "update docs" \
  -m "second paragraph"' "backslash-newline continuation"
}
run_test "staged secret blocks: commit split over continued lines (CFG-668 repair)" test_staged_blocks_line_continuation

test_staged_blocks_heredoc_message_with_parenthesis_and_quote() {
    # A ")" in the body used to end the $( early; the next '"' then closed the
    # quote and the rest of the message spilled into "pathspecs".
    _assert_staged_blocks "git commit -m \"\$(cat <<'EOF'
Fix guard (CFG-1) so \"up to date\" holds
EOF
)\"" "heredoc message with (x) and a quote"
}
run_test "staged secret blocks: heredoc message containing '(x)' and '\"' (CFG-668 repair)" \
    test_staged_blocks_heredoc_message_with_parenthesis_and_quote

test_staged_blocks_heredoc_message_with_odd_quote_then_redirect() {
    _assert_staged_blocks "git commit -m \"\$(cat <<'EOF'
fix (x): handle 12\" screens
EOF
)\" 2>&1 | tail -3" "heredoc message with an odd quote, then 2>&1 | tail"
}
run_test "staged secret blocks: heredoc message with an odd quote, then a pipe (CFG-668 repair)" \
    test_staged_blocks_heredoc_message_with_odd_quote_then_redirect

test_staged_blocks_after_comment_with_apostrophe() {
    # An apostrophe in a comment must not open a quote that swallows the commit.
    _assert_staged_blocks "# don't forget the notes
git commit -m notes" "comment line containing an apostrophe"
}
run_test "staged secret blocks: commit after a comment with an apostrophe (CFG-668 repair)" \
    test_staged_blocks_after_comment_with_apostrophe

test_second_commit_in_chain_is_scanned() {
    # The first commit names a clean path; the second records the staged index.
    local repo; repo="$(_mkrepo_with_staged_token)"
    _modify "$repo" "docs/session-log.md" "ordinary edit"
    local rc=0
    _run_guard "$repo" "git commit -m a docs/session-log.md && git commit -m b" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "every commit in the command is scanned, not only the first"
}
run_test "a second commit in the same command is scanned (CFG-668 repair)" test_second_commit_in_chain_is_scanned

test_distinct_pathspec_lists_are_both_scanned() {
    # "docs/x y.md" (one path) and docs/x y.md (two paths) must not be merged
    # into one scan job just because they read the same when joined by spaces.
    local repo; repo="$(_mkrepo)"
    printf 'base\n' > "$repo/docs/x"; printf 'base\n' > "$repo/docs/x y.md"; printf 'base\n' > "$repo/y.md"
    git -C "$repo" add -A >/dev/null 2>&1; git -C "$repo" commit -qm files >/dev/null 2>&1
    _modify "$repo" "docs/x y.md" "harmless edit"
    _modify "$repo" "docs/x" "export GH=ghp_CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"  # pragma: allowlist secret
    _modify "$repo" "y.md" "harmless edit"
    local rc=0
    _run_guard "$repo" 'git commit -m a "docs/x y.md" && git commit -m b docs/x y.md' 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "the second commit's pathspecs carry the secret and must be scanned"
}
run_test "two commits whose pathspecs join to the same text are both scanned (CFG-668 repair)" \
    test_distinct_pathspec_lists_are_both_scanned

# ── 10d. CFG-668 repair: the repo a leading `cd` moves into is the target ────
# The hook runs in the session's cwd. `cd <other repo> && git commit -am …`
# commits the OTHER repo, so its working tree is what -a records. Reading the
# session repo's tree instead false-blocks on unrelated edits there, and never
# looks at the content actually being committed.

test_cd_into_other_repo_ignores_session_repo_tree() {
    local a b; a="$(_mkrepo_with_unstaged_secret)"; b="$(_mkrepo)"
    _modify "$b" "docs/session-log.md" "harmless edit"
    local rc=0
    _run_guard_in "$a" "$a" "cd $b && git commit -am 'sync notes'" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "the session repo's unrelated unstaged edits are not part of a commit in another repo"
}
run_test "'cd <other> && git commit -am' ignores the session repo's tree (CFG-668 repair)" \
    test_cd_into_other_repo_ignores_session_repo_tree

test_cd_into_other_repo_scans_that_repo() {
    local a b; a="$(_mkrepo)"; b="$(_mkrepo_with_unstaged_secret)"
    local rc=0
    _run_guard_in "$b" "$a" "cd $b && git commit -am 'sync notes'" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'cd <repo> && git commit -am' must scan the repo it moved into"
}
run_test "'cd <other> && git commit -am' scans the repo it moved into (CFG-668 repair)" \
    test_cd_into_other_repo_scans_that_repo

test_cd_in_subshell_scans_that_repo() {
    local a b; a="$(_mkrepo)"; b="$(_mkrepo_with_unstaged_secret)"
    local rc=0
    _run_guard_in "$b" "$a" "(cd $b && git commit -am 'sync notes')" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'(cd <repo> && git commit -am)' must scan the repo it moved into"
}
run_test "'(cd <other> && git commit -am)' scans the repo it moved into (CFG-668 repair)" \
    test_cd_in_subshell_scans_that_repo

test_cd_then_plain_commit_scans_that_index() {
    local a b; a="$(_mkrepo)"; b="$(_mkrepo_with_staged_token)"
    local rc=0
    _run_guard_in "$b" "$a" "cd $b; git commit -m notes" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "'cd <repo>; git commit' must scan that repo's index"
}
run_test "'cd <other>; git commit' scans that repo's index (CFG-668 repair)" \
    test_cd_then_plain_commit_scans_that_index

# ── 10e. CFG-668 repair: forms that carry the working tree some other way ────

test_env_prefixed_commit_is_scanned() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" "GIT_AUTHOR_NAME=x git commit -am log" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "an env-prefixed 'git commit -am' is still a commit and must BLOCK"
}
run_test "blocks an env-prefixed 'VAR=x git commit -am' (CFG-668 repair)" test_env_prefixed_commit_is_scanned

test_pathspec_from_file_is_scanned() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    printf 'docs/session-log.md\n' > "$repo/list.txt"
    local rc=0
    _run_guard "$repo" "git commit -m log --pathspec-from-file=list.txt" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "--pathspec-from-file commits the working-tree content of the listed paths"
}
run_test "blocks '--pathspec-from-file' carrying an unstaged secret (CFG-668 repair)" test_pathspec_from_file_is_scanned

test_unresolvable_pathspec_scans_tracked_tree() {
    # "$F" is unknown before the command runs; it may name any tracked file.
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    local rc=0; _run_guard "$repo" 'git commit -m log "$F"' 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a pathspec the shell computes at run time must not be assumed harmless"
}
run_test "an unresolvable pathspec scans the tracked working tree (CFG-668 repair)" \
    test_unresolvable_pathspec_scans_tracked_tree

# ── 10f. CFG-668 repair: narrowness kept ──────────────────────────────────────

test_redirect_target_is_not_a_pathspec() {
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    _stage "$repo" "docs/notes.md" "ordinary staged line"
    local rc=0
    _run_guard "$repo" "git commit -m log >> docs/session-log.md" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "a redirection target is where output goes, not a path the commit records"
}
run_test "a redirection target is not mistaken for a pathspec (CFG-668 repair)" \
    test_redirect_target_is_not_a_pathspec

test_abbreviated_message_option_takes_its_value() {
    # git accepts unique prefixes of long options: --mess is --message.
    local repo; repo="$(_mkrepo_with_unstaged_secret)"
    _stage "$repo" "docs/notes.md" "ordinary staged line"
    local rc=0; _run_guard "$repo" "git commit --mess docs" 2>/dev/null || rc=$?
    assert_eq "0" "$rc" "the value of an abbreviated --message is a message, not a pathspec"
}
run_test "an abbreviated --message option consumes its value (CFG-668 repair)" \
    test_abbreviated_message_option_takes_its_value

# ── 10g. CFG-668 repair: cost and degradation ─────────────────────────────────
test_large_message_is_parsed_quickly() {
    # The guard runs on every Bash call that mentions "git " and "commit". A
    # quadratic word-splitter took ~24 s on a 100 KB heredoc; the hook timeout
    # is 60 s and Git-Bash is slower still.
    local repo; repo="$(_mkrepo_with_staged_token)"
    local body; body="$(python3 -c 'print(("prose line (x) with a \" quote\n" * 3300)[:100000])')"
    local cmd="git commit -m \"\$(cat <<'EOF'
subject
$body
EOF
)\""
    local rc=0 start end
    start=$(date +%s)
    _run_guard "$repo" "$cmd" 2>/dev/null || rc=$?
    end=$(date +%s)
    assert_eq "2" "$rc" "the staged secret must still block under a 100 KB message" || return 1
    [ $((end - start)) -le 5 ] || { echo "    took $((end - start)) s for a 100 KB message" >&2; return 1; }
}
run_test "a 100 KB heredoc message is parsed in seconds, not minutes (CFG-668 repair)" \
    test_large_message_is_parsed_quickly

# Run the guard with a python3 that exits 127, as if it were not installed. The
# payload is built first, while python3 still works.
_run_guard_without_python() {  # usage: _run_guard_without_python <repo> <command>; returns rc
    local repo="$1" cmd="$2" rc=0 payload
    local shim="$TEST_TMPDIR/no-python-bin"; mkdir -p "$shim"
    printf '#!/usr/bin/env bash\nexit 127\n' > "$shim/python3"; chmod +x "$shim/python3"
    payload=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
        "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$cmd")")
    printf '%s' "$payload" \
        | (cd "$repo" && export PATH="$shim:$PATH" && bash "$GUARD") 2>/dev/null || rc=$?
    return "$rc"
}

test_without_parser_lib_index_is_still_scanned() {
    # The parser lives in lib-commit-scan.sh. A deploy that carries the hook but
    # not the lib must degrade to the base walk, never to no scan.
    local repo; repo="$(_mkrepo_with_staged_token)"
    local lone="$TEST_TMPDIR/lone-hook"; mkdir -p "$lone"
    cp "$GUARD" "$lone/secret-commit-guard.sh"
    local rc=0
    GUARD="$lone/secret-commit-guard.sh" _run_guard "$repo" 'git commit -m "update docs" 2>&1 | tail -3' 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a staged secret must block when lib-commit-scan.sh is missing"
}
run_test "without lib-commit-scan.sh the guard still reads the index (CFG-668 repair)" \
    test_without_parser_lib_index_is_still_scanned

test_without_python_index_is_still_scanned() {
    # Without a working python3 the guard must degrade to at least the base
    # scan (the index), never to nothing.
    local repo; repo="$(_mkrepo_with_staged_token)"
    local rc=0
    _run_guard_without_python "$repo" 'git commit -m "update docs" 2>&1 | tail -3' || rc=$?
    assert_eq "2" "$rc" "a staged secret must block even when python3 is unusable" || return 1
    local repo2; repo2="$(_mkrepo)"
    _modify "$repo2" "docs/session-log.md" "export GH=ghp_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"  # pragma: allowlist secret
    rc=0; _run_guard_without_python "$repo2" "git commit -am log" || rc=$?
    assert_eq "2" "$rc" "an -a commit must still read the tree when python3 is unusable"
}
run_test "without python3 the guard still reads the index and -a (CFG-668 repair)" \
    test_without_python_index_is_still_scanned

# ── 11. Syntax ────────────────────────────────────────────────────────────────
test_syntax_valid() {
    assert_success bash -n "$GUARD"
}
run_test "bash syntax is valid" test_syntax_valid

suite_summary
