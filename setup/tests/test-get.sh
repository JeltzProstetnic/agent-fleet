#!/usr/bin/env bash
# Tests for get.sh — the one-line install (`curl.exe -fsSL …/get.sh | bash`): it trusts a TLS-inspecting
# proxy when GitHub's certificate fails, clones (or updates) the repo, and runs setup.sh with the keyboard.
# Local bare repos and stubs only: a `git` wrapper that fails `ls-remote` with a certificate error until the
# CA step has run, a `curl.exe` stub that delivers a fake corporate-ca.sh, and a setup.sh that records its run.
source "$(dirname "$0")/test-helpers.sh"

suite_header "get.sh"

SCRIPT="$REPO_ROOT/get.sh"

# _world <dir> — a fake home, a bare "template" repo whose setup.sh logs its args, env and stdin kind,
# a git wrapper (TLS failure while $H/tls-broken exists and ~/.certs/corporate-ca.env does not),
# and a curl.exe stub that writes a fake corporate-ca.sh (its `setup` creates the env file).
_world() {
    local w="$1" src
    H="$w/home"; B="$w/bin"; REPO="$w/template.git"; mkdir -p "$H" "$B"
    src="$w/src"; git init -q "$src"
    printf '#!/usr/bin/env bash\n{ echo "args=$*"; echo "ccv=${CLAUDE_CODE_VERSION:-}"; [ -t 0 ] && echo stdin=tty || echo stdin=other; } >> "$HOME/setup.log"\n' > "$src/setup.sh"
    git -C "$src" add setup.sh && git -C "$src" -c user.name=t -c user.email=t@t commit -q -m init
    git clone -q --bare "$src" "$REPO"
    local real_git; real_git=$(command -v git)
    cat > "$B/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = ls-remote ] && [ -e "$H/tls-broken" ] && [ ! -e "$H/.certs/corporate-ca.env" ]; then
    echo "fatal: unable to access 'https://github.com/x/': SSL certificate problem: unable to get local issuer certificate" >&2; exit 128
fi
exec "$real_git" "\$@"
STUB
    cat > "$B/curl.exe" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$H/curl.exe.calls"
printf '#!/usr/bin/env bash\n[ "\$1" = setup ] || exit 2\nmkdir -p "\$HOME/.certs"; echo "export GIT_SSL_CAINFO=\$HOME/.certs/ca-bundle.pem" > "\$HOME/.certs/corporate-ca.env"\n'
STUB
    chmod +x "$B/git" "$B/curl.exe"
}
_run() { env -u CLAUDE_CODE_VERSION HOME="$H" PATH="$B:$PATH" AGENT_FLEET_REPO="$REPO" AGENT_FLEET_RAW="file://$REPO_ROOT" "$@" bash "$SCRIPT" < /dev/null 2>&1; }

test_direct_network_clones_and_runs_setup() {
    local out rc; _world "$TEST_TMPDIR/w1"
    out=$(_run); rc=$?
    echo "    rc=$rc | setup.log: $(tr '\n' ' ' < "$H/setup.log" 2>/dev/null) | curl.exe called: $([ -e "$H/curl.exe.calls" ] && echo yes || echo no)"
    assert_eq "0" "$rc" "exit 0" &&
    assert_file_exists "$H/agent-fleet/.git/HEAD" "cloned into ~/agent-fleet" &&
    assert_contains "$(cat "$H/setup.log")" "args=" "setup.sh ran" &&
    assert_file_not_exists "$H/curl.exe.calls" "no proxy, no CA step"
}
run_test "a direct network: clone, then setup.sh; no CA step" test_direct_network_clones_and_runs_setup

test_proxy_gets_ca_then_clones() {
    local out rc; _world "$TEST_TMPDIR/w2"; touch "$H/tls-broken"
    out=$(_run); rc=$?
    echo "    rc=$rc | curl.exe: $(head -1 "$H/curl.exe.calls" 2>/dev/null) | env file: $([ -e "$H/.certs/corporate-ca.env" ] && echo yes || echo no)"
    assert_eq "0" "$rc" "exit 0 behind the proxy" &&
    assert_contains "$(cat "$H/curl.exe.calls")" "corporate-ca.sh" "corporate-ca.sh fetched through curl.exe" &&
    assert_file_exists "$H/.certs/corporate-ca.env" "its setup ran" &&
    assert_file_exists "$H/agent-fleet/.git/HEAD" "then the clone worked" &&
    assert_contains "$(cat "$H/setup.log")" "args=" "and setup.sh ran"
}
run_test "behind a TLS proxy: corporate-ca.sh through curl.exe, then clone + setup" test_proxy_gets_ca_then_clones

test_existing_checkout_is_updated_not_recloned() {
    local out rc; _world "$TEST_TMPDIR/w3"; git clone -q "$REPO" "$H/agent-fleet"; echo mine > "$H/agent-fleet/local.txt"
    out=$(_run); rc=$?
    echo "    rc=$rc | $(grep -iE 'updat|already' <<< "$out" | head -1)"
    assert_eq "0" "$rc" "exit 0" &&
    assert_file_exists "$H/agent-fleet/local.txt" "the existing checkout is kept" &&
    assert_contains "$(cat "$H/setup.log")" "args=" "setup.sh ran"
}
run_test "an existing checkout is updated, not re-cloned" test_existing_checkout_is_updated_not_recloned

test_non_git_dir_is_refused() {
    local out rc; _world "$TEST_TMPDIR/w4"; mkdir -p "$H/agent-fleet"; echo keep > "$H/agent-fleet/x"
    out=$(_run); rc=$?
    echo "    rc=$rc | $(tail -1 <<< "$out")"
    assert_eq "2" "$rc" "exit 2" &&
    assert_eq "keep" "$(cat "$H/agent-fleet/x")" "the folder is untouched" &&
    assert_file_not_exists "$H/setup.log" "setup.sh not run"
}
run_test "~/agent-fleet existing without git is refused, untouched" test_non_git_dir_is_refused

test_version_and_args_reach_setup() {
    local out rc; _world "$TEST_TMPDIR/w5"
    out=$(env HOME="$H" PATH="$B:$PATH" AGENT_FLEET_REPO="$REPO" AGENT_FLEET_RAW="file://$REPO_ROOT" CLAUDE_CODE_VERSION=2.1.280 bash "$SCRIPT" --yes < /dev/null 2>&1); rc=$?
    echo "    rc=$rc | $(tr '\n' ' ' < "$H/setup.log")"
    assert_eq "0" "$rc" "exit 0" &&
    assert_contains "$(cat "$H/setup.log")" "ccv=2.1.280" "CLAUDE_CODE_VERSION reaches setup.sh" &&
    assert_contains "$(cat "$H/setup.log")" "args=--yes" "and the arguments too"
}
run_test "CLAUDE_CODE_VERSION and arguments reach setup.sh" test_version_and_args_reach_setup

# ── CFG-1417: the checkout becomes the user's private config repo — it must never push to the template ──
# _push_lands <checkout> <remote> → 0 when a commit pushed to <remote> reached the template ($REPO)
_push_lands() {
    git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "private: my user profile"
    git -C "$1" push -q "$2" HEAD:refs/heads/leak >/dev/null 2>&1
    git -C "$REPO" rev-parse -q --verify refs/heads/leak >/dev/null
}

test_fresh_clone_cannot_push_to_the_template() {
    local out rc lands=no fetch_rc=0; _world "$TEST_TMPDIR/w6"
    out=$(_run); rc=$?
    _push_lands "$H/agent-fleet" origin && lands=yes
    git -C "$H/agent-fleet" fetch -q origin || fetch_rc=$?
    echo "    rc=$rc | origin fetch: $(git -C "$H/agent-fleet" remote get-url origin) | push URL: $(git -C "$H/agent-fleet" remote get-url --push origin) | push landed: $lands | fetch rc=$fetch_rc"
    assert_eq "0" "$rc" "exit 0" || return 1
    assert_eq "$REPO" "$(git -C "$H/agent-fleet" remote get-url origin)" "updates still come from the template"
    assert_eq "0" "$fetch_rc" "fetching works"
    assert_eq "no" "$lands" "a push never reaches the template"
    assert_contains "$out" "pushing to the template is disabled" "and get.sh says so"
}
run_test "a fresh clone can fetch from the template but never push to it" test_fresh_clone_cannot_push_to_the_template

test_rerun_repairs_an_unprotected_checkout() {
    local out lands=no; _world "$TEST_TMPDIR/w7"; git clone -q "$REPO" "$H/agent-fleet"   # an older install: push open
    out=$(_run)
    _push_lands "$H/agent-fleet" origin && lands=yes
    echo "    push URL after re-run: $(git -C "$H/agent-fleet" remote get-url --push origin) | push landed: $lands"
    assert_eq "no" "$lands" "re-running the install line closes the push to the template"
}
run_test "re-running get.sh repairs an older checkout that could push to the template" test_rerun_repairs_an_unprotected_checkout

test_private_origin_is_left_alone() {
    local out priv; _world "$TEST_TMPDIR/w8"; priv="$TEST_TMPDIR/w8/mine.git"
    git init -q --bare "$priv"; git clone -q "$REPO" "$H/agent-fleet"; git -C "$H/agent-fleet" remote set-url origin "$priv"
    out=$(_run)
    echo "    origin push URL: $(git -C "$H/agent-fleet" remote get-url --push origin)"
    assert_eq "$priv" "$(git -C "$H/agent-fleet" remote get-url --push origin)" "the user's own private origin can still be pushed to"
}
run_test "a checkout whose origin is the user's own repo is left alone" test_private_origin_is_left_alone

test_get_and_setup_agree_on_the_template_url() {
    local default; default=$(sed -n 's/^REPO="\${AGENT_FLEET_REPO:-\(.*\)}"$/\1/p' "$SCRIPT")
    # shellcheck source=../../global/hooks/lib-template-remote.sh
    local lib_url; lib_url=$(source "$REPO_ROOT/global/hooks/lib-template-remote.sh" && printf '%s' "$TEMPLATE_PUBLIC_URL")
    echo "    get.sh clones: $default | setup treats as the template: $lib_url"
    assert_eq "$lib_url" "$default" "what get.sh clones is what setup/install.sh protects"
}
run_test "get.sh's default repo is the template setup/install.sh protects" test_get_and_setup_agree_on_the_template_url

suite_summary
