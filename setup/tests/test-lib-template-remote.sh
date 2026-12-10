#!/usr/bin/env bash
# Tests for global/hooks/lib-template-remote.sh (CFG-1417): a config repo never pushes to the
# public agent-fleet template. Local bare repos only — the stand-in for the template is a bare
# repo whose PATH ends in the template's owner/name, which is what the library matches.
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$REPO_ROOT/setup/tests/test-helpers.sh"
LIB="$REPO_ROOT/global/hooks/lib-template-remote.sh"
# shellcheck source=../../global/hooks/lib-template-remote.sh
source "$LIB"

suite_header "lib-template-remote.sh (CFG-1417)"

# The exact repair line handed to users of an existing install (CFG-1417 report). Kept here
# verbatim so what is handed out is what is tested.
REPAIR_ONE_LINER='d=~/agent-fleet; for r in $(git -C $d remote); do git -C $d remote get-url $r | grep -qiE '"'"'github.com/JeltzProstetnic/agent-fleet(\.git)?/?$'"'"' && git -C $d config --replace-all remote.$r.pushurl no-push://public-agent-fleet-template; done; git -C $d remote -v'

# _template_bare <dir> → path of a bare repo standing in for the public template, with one commit
_template_bare() {
    local src="$1/src" bare="$1/github.com/JeltzProstetnic/agent-fleet.git"
    mkdir -p "$(dirname "$bare")"
    git init -q -b main "$src"
    git -C "$src" commit -q --allow-empty -m "template"
    git clone -q --bare "$src" "$bare"
    printf '%s\n' "$bare"
}
# _push_lands <repo> <remote> <bare> → 0 when a push of a new commit reached <bare>
_push_lands() {
    local before after
    before=$(git -C "$3" rev-parse main)
    git -C "$1" commit -q --allow-empty -m "private: user profile"
    git -C "$1" push -q "$2" HEAD:main >/dev/null 2>&1 || true
    after=$(git -C "$3" rev-parse main)
    [ "$before" != "$after" ]
}

test_matches_the_public_template_in_every_form() {
    local u n=0 forms=(
        "$TEMPLATE_PUBLIC_URL" "$TEMPLATE_PUBLIC_URL.git" "$TEMPLATE_PUBLIC_URL/"
        "${TEMPLATE_PUBLIC_URL/https:\/\//https://someone@}.git"
        "git@github.com:${TEMPLATE_PUBLIC_URL#https://github.com/}.git"
        "$(printf '%s' "$TEMPLATE_PUBLIC_URL" | tr '[:lower:]' '[:upper:]')"
        "/tmp/x/github.com/${TEMPLATE_PUBLIC_URL#https://github.com/}.git")
    for u in "${forms[@]}"; do is_template_url "$u" && n=$((n + 1)); done
    echo "    matched $n of ${#forms[@]} forms of the public template URL"
    assert_eq "${#forms[@]}" "$n" "every form of the public template URL is the template"
}
run_test "the public template URL is recognised in https, .git, ssh, user@, upper-case and local forms" test_matches_the_public_template_in_every_form

test_other_repos_are_not_the_template() {
    local u hits="" slug="${TEMPLATE_PUBLIC_URL#https://github.com/}"
    for u in "https://github.com/${slug%/*}/cfg-agent-fleet.git" "https://github.com/${slug}-pro.git" \
             "https://github.com/someuser/agent-fleet.git" "https://github.com/someuser/my-fleet.git" ""; do
        is_template_url "$u" && hits+="[$u] "
    done
    echo "    wrongly matched: ${hits:-none}"
    assert_eq "" "$hits" "a private config repo, the pro edition, a user's own fork and an empty URL are not the template"
}
run_test "a private config repo, the pro edition and a user's fork are not the template" test_other_repos_are_not_the_template

test_template_orgs_file_and_env_add_patterns() {
    local repo="$TEST_TMPDIR/r" file_hit=0 env_hit=0 env_ignored=0 public_kept=0
    mkdir -p "$repo"
    printf '# company template\nmy-company/agent-fleet\n\n' > "$repo/.template-orgs"
    is_template_url "https://github.com/my-company/agent-fleet.git" "$repo" && file_hit=1
    is_template_url "$TEMPLATE_PUBLIC_URL" "$repo" && public_kept=1
    TEMPLATE_ORGS="env-org/agent-fleet" is_template_url "https://github.com/env-org/agent-fleet" "$TEST_TMPDIR" && env_hit=1
    TEMPLATE_ORGS="env-org/agent-fleet" is_template_url "https://github.com/env-org/agent-fleet" "$repo" || env_ignored=1
    echo "    file=$file_hit public-still=$public_kept env=$env_hit env-ignored-when-file=$env_ignored"
    assert_eq "1" "$file_hit" ".template-orgs adds its pattern"
    assert_eq "1" "$public_kept" "the public template stays the template whatever .template-orgs says"
    assert_eq "1" "$env_hit" "TEMPLATE_ORGS adds its pattern"
    assert_eq "1" "$env_ignored" "the file takes priority over TEMPLATE_ORGS"
}
run_test ".template-orgs and TEMPLATE_ORGS add patterns; the public template is always one" test_template_orgs_file_and_env_add_patterns

# origin stays the fetch source: setup/scripts/upgrade.sh and the session-start pull fetch from it.
test_protect_keeps_origin_and_disables_push() {
    local bare clone="$TEST_TMPDIR/clone" out1 out2 remotes pushurl lands=no fetch_rc=0
    bare=$(_template_bare "$TEST_TMPDIR")
    git clone -q "$bare" "$clone"
    out1=$(protect_template_remote "$clone")
    out2=$(protect_template_remote "$clone")
    remotes=$(git -C "$clone" remote | tr '\n' ' ')
    pushurl=$(git -C "$clone" config --get-all remote.origin.pushurl)
    _push_lands "$clone" origin "$bare" && lands=yes
    git -C "$clone" fetch -q origin || fetch_rc=$?
    echo "    remotes: $remotes| origin pushurl: $pushurl | push landed: $lands | fetch rc=$fetch_rc | 2nd run said: ${out2:-nothing}"
    assert_eq "origin " "$remotes" "origin is kept as the update source" || return 1
    assert_eq "$TEMPLATE_NO_PUSH_URL" "$pushurl" "origin cannot be pushed to"
    assert_eq "no" "$lands" "a push never reaches the template"
    assert_eq "0" "$fetch_rc" "updates still arrive by fetch"
    assert_contains "$out1" "disabled for 'origin'" "the first run says what it did"
    assert_eq "" "$out2" "a second run changes and says nothing"
}
run_test "install time: a template origin keeps fetching, push disabled, idempotent" test_protect_keeps_origin_and_disables_push

# The product, not the function: setup/install.sh (whose `--help` exits right after the origin
# safety step, before anything needs root) run in a manual clone of the template.
test_install_sh_protects_a_manual_clone() {
    local bare clone="$TEST_TMPDIR/clone" out rc=0 remotes pushurl lands=no
    bare=$(_template_bare "$TEST_TMPDIR")
    git clone -q "$bare" "$clone"
    mkdir -p "$clone/setup" "$clone/global/hooks"
    cp "$REPO_ROOT/setup/install.sh" "$REPO_ROOT/setup/lib.sh" "$clone/setup/"
    cp "$LIB" "$REPO_ROOT/global/hooks/lib-portable.sh" "$clone/global/hooks/"
    out=$(bash "$clone/setup/install.sh" --help < /dev/null 2>&1) || rc=$?
    remotes=$(git -C "$clone" remote | tr '\n' ' ')
    pushurl=$(git -C "$clone" config --get-all remote.origin.pushurl || true)
    _push_lands "$clone" origin "$bare" && lands=yes
    echo "    rc=$rc | remotes: $remotes| origin pushurl: ${pushurl:-unset} | push landed: $lands"
    assert_eq "0" "$rc" "install.sh --help exits 0" || return 1
    assert_eq "origin " "$remotes" "origin stays the update source"
    assert_eq "$TEMPLATE_NO_PUSH_URL" "$pushurl" "install.sh disabled pushing to it"
    assert_eq "no" "$lands" "a push never reaches the template"
}
run_test "setup/install.sh: a manual clone of the template can no longer push to it" test_install_sh_protects_a_manual_clone

test_protect_leaves_a_private_origin_alone() {
    local priv="$TEST_TMPDIR/someuser/my-fleet.git" clone="$TEST_TMPDIR/clone" pushurl
    git init -q --bare -b main "$priv"
    git clone -q "$priv" "$clone" 2>/dev/null
    protect_template_remote "$clone" >/dev/null
    pushurl=$(git -C "$clone" config --get-all remote.origin.pushurl || true)
    echo "    origin: $(git -C "$clone" remote get-url origin) | pushurl: ${pushurl:-unset}"
    assert_eq "$priv" "$(git -C "$clone" remote get-url origin)" "the user's own origin is kept"
    assert_eq "" "$pushurl" "and it can still be pushed to"
}
run_test "install time: the user's own origin is left alone" test_protect_leaves_a_private_origin_alone

test_protect_covers_every_template_remote() {
    local bare clone="$TEST_TMPDIR/clone" remotes
    bare=$(_template_bare "$TEST_TMPDIR")
    git clone -q "$bare" "$clone"
    git -C "$clone" remote add upstream "$bare"
    git -C "$clone" remote set-url --push origin DISABLED-public-template   # the hand-set stopgap
    protect_template_remote "$clone" >/dev/null
    remotes=$(git -C "$clone" remote | tr '\n' ' ')
    echo "    remotes: $remotes| origin push: $(git -C "$clone" config --get-all remote.origin.pushurl) | upstream push: $(git -C "$clone" config --get-all remote.upstream.pushurl)"
    assert_eq "origin upstream " "$remotes" "no remote is removed"
    assert_eq "$TEMPLATE_NO_PUSH_URL" "$(git -C "$clone" config --get-all remote.origin.pushurl)" "origin cannot be pushed to (stopgap replaced)"
    assert_eq "$TEMPLATE_NO_PUSH_URL" "$(git -C "$clone" config --get-all remote.upstream.pushurl)" "upstream cannot be pushed to"
}
run_test "install time: every remote pointing at the template is covered, none removed" test_protect_covers_every_template_remote

test_refusal_for_template_disabled_and_missing_remote() {
    local bare repo="$TEST_TMPDIR/repo" l_tpl l_dis l_old l_none rc_tpl=1 rc_dis=1 rc_old=1 rc_none=1
    bare=$(_template_bare "$TEST_TMPDIR")
    git clone -q "$bare" "$repo"
    l_tpl=$(config_push_refusal "$repo" origin) && rc_tpl=0
    git -C "$repo" remote set-url --push origin "$TEMPLATE_NO_PUSH_URL"
    l_dis=$(config_push_refusal "$repo" origin) && rc_dis=0
    git -C "$repo" remote set-url --push origin DISABLED-public-template
    l_old=$(config_push_refusal "$repo" origin) && rc_old=0
    l_none=$(config_push_refusal "$repo" private) && rc_none=0
    printf '    template rc=%s: %s\n    disabled rc=%s: %s\n    stopgap rc=%s: %s\n    missing rc=%s: %s\n' \
        "$rc_tpl" "$l_tpl" "$rc_dis" "$l_dis" "$rc_old" "$l_old" "$rc_none" "$l_none"
    assert_eq "0 0 0 0" "$rc_tpl $rc_dis $rc_old $rc_none" "all four are refused"
    assert_contains "$l_tpl" "public agent-fleet template" "the template refusal says why"
    assert_contains "$l_dis" "disabled" "the disabled refusal says why"
    assert_contains "$l_old" "disabled" "the hand-set stopgap value counts as disabled"
    assert_contains "$l_none" "no remote 'private'" "the missing-remote refusal names it"
    assert_eq "1 1 1 1" "$(for l in "$l_tpl" "$l_dis" "$l_old" "$l_none"; do printf '%s\n' "$l" | wc -l | tr -d ' '; done | tr '\n' ' ' | sed 's/ $//')" \
        "each refusal is exactly one line"
}
run_test "push time: template, disabled push URL, stopgap value and missing remote are refused with one line" test_refusal_for_template_disabled_and_missing_remote

test_private_remote_is_not_refused() {
    local priv="$TEST_TMPDIR/someuser/my-fleet.git" repo="$TEST_TMPDIR/repo" line rc=1
    git init -q --bare -b main "$priv"
    git clone -q "$priv" "$repo" 2>/dev/null
    line=$(config_push_refusal "$repo" origin) && rc=0
    echo "    rc=$rc line=${line:-none}"
    assert_eq "1" "$rc" "a private remote may be pushed"
    assert_eq "" "$line" "silently"
}
run_test "push time: a private remote is not refused" test_private_remote_is_not_refused

test_refusal_never_prints_credentials() {
    local repo="$TEST_TMPDIR/repo" line
    git init -q -b main "$repo"
    git -C "$repo" remote add origin "https://someone:s3cr3t-t0ken@github.com/${TEMPLATE_PUBLIC_URL#https://github.com/}.git"
    line=$(config_push_refusal "$repo" origin) || true
    echo "    line: $line"
    assert_contains "$line" "public agent-fleet template" "refused"
    assert_not_contains "$line" "s3cr3t-t0ken" "the token in the URL is not printed"
    assert_not_contains "$line" "someone:" "nor the user name"
}
run_test "push time: a URL carrying credentials is printed without them" test_refusal_never_prints_credentials

test_repair_one_liner_twice() {
    local bare home="$TEST_TMPDIR/u" priv="$TEST_TMPDIR/someuser/my-fleet.git" lands=no fetch_rc=0 out1 out2 mine
    bare=$(_template_bare "$TEST_TMPDIR")
    mkdir -p "$home"; git init -q --bare -b main "$priv"
    git clone -q "$bare" "$home/agent-fleet"
    git -C "$home/agent-fleet" remote add mine "$priv"
    out1=$(HOME="$home" bash -c "$REPAIR_ONE_LINER" 2>&1)
    out2=$(HOME="$home" bash -c "$REPAIR_ONE_LINER" 2>&1)
    _push_lands "$home/agent-fleet" origin "$bare" && lands=yes
    git -C "$home/agent-fleet" fetch -q origin || fetch_rc=$?
    mine=$(git -C "$home/agent-fleet" config --get remote.mine.pushurl || true)
    printf '    after two runs:\n%s\n    push landed: %s | fetch rc=%s | private pushurl: %s\n' "$(sed 's/^/      /' <<< "$out2")" "$lands" "$fetch_rc" "${mine:-unset}"
    assert_eq "$out1" "$out2" "the second run ends in the same state"
    assert_contains "$out2" "origin"$'\t'"$TEMPLATE_NO_PUSH_URL (push)" "origin's push URL is disabled"
    assert_eq "no" "$lands" "a push never reaches the template"
    assert_eq "0" "$fetch_rc" "updates still arrive by fetch"
    assert_eq "" "$mine" "a private remote is untouched"
}
run_test "the repair line for existing installs: push disabled, fetch kept, safe twice" test_repair_one_liner_twice

suite_summary
