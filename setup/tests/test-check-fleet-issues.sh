#!/usr/bin/env bash
# Tests for global/hooks/checks/21-fleet-issues.sh
#
# WHY THIS CHECK EXISTS (CFG-589). agent-fleet GH#6 was filed by an outside user
# on 2026-08-13, fixed on 2026-08-23 from an internal duplicate, and still had
# zero comments on 2026-09-11 — four weeks with the reporter never told. Nothing
# in SessionStart ever looked at the issue tracker, so "somebody reported this"
# and "nobody reported anything" were indistinguishable at the only moment a
# session is guaranteed to look at anything. The user's ruling: GitHub issues are the
# PREFERRED intake channel for fleet users, which only holds if the channel is
# actually read.
#
# The check must never cost a session anything when the network is absent, so
# every failure path is silent — the tests below pin that as hard as they pin
# the reporting.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/test-check-helpers.sh"

suite_header "SessionStart check 21: fleet issue tracker"

CHECK="$REPO_ROOT/global/hooks/checks/21-fleet-issues.sh"

# Run the module standalone with a controlled environment. Returns WARNINGS.
# A fetch command is injected so no test ever touches the network.
run_fleet_issues() {
    local project_dir="$1" config_repo="$2" fetch_cmd="$3"
    local marker_dir="${4:-$TEST_TMPDIR/markers-$RANDOM}"
    mkdir -p "$marker_dir"
    (
        PROJECT_DIR="$project_dir"
        CONFIG_REPO="$config_repo"
        WARNINGS=""
        FLEET_ISSUES_FETCH_CMD="$fetch_cmd"
        SCHED_MARKER_DIR="$marker_dir"
        # FI_TEST_REPO unset → a configured tracker; set to "" → none configured.
        if [ "${FI_TEST_REPO+set}" = set ]; then FLEET_ISSUE_REPO="$FI_TEST_REPO"
        else FLEET_ISSUE_REPO="example-owner/example-fleet"; fi
        # shellcheck disable=SC1090
        source "$CHECK"
        printf '%s' "$WARNINGS"
    )
}

# A fetch stub: `make_fetch_stub <issues-fixture> [comments-fixture] [call-log]`.
# The check calls it as `<stub> issues` or `<stub> comments <n> <page>` (CFG-1176); the
# comments fixture is a JSON object keyed by issue number. Without one, every issue has
# no readable comments. With a call log, every invocation's arguments are appended to it.
make_fetch_stub() {
    local fixture="$1" comments="${2:-}" log="${3:-}"
    local stub="$TEST_TMPDIR/fetch-stub-$RANDOM.sh"
    {
        printf '#!/usr/bin/env bash\n'
        [ -z "$log" ] || printf 'echo "$*" >> %q\n' "$log"
        printf 'if [ "${1:-}" = comments ]; then\n'
        if [ -n "$comments" ]; then
            printf '  python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2], [])))" %q "$2"\n' "$comments"
        else
            printf '  echo "[]"\n'
        fi
        printf 'else\n  cat %q\nfi\n' "$fixture"
    } > "$stub"
    chmod +x "$stub"
    printf '%s' "$stub"
}

# GitHub's issues payload, trimmed to the fields the check reads.
# `days_ago` is rendered into created_at so age assertions are stable.
# FI_ISSUE_AUTHOR overrides the reporter's login (default: an outside user).
make_issues_fixture() {
    local file="$TEST_TMPDIR/issues-$RANDOM.json"
    python3 - "$file" "$@" << 'PY'
import json, sys, os, datetime
out, spec = sys.argv[1], sys.argv[2:]
items = []
for s in spec:
    num, days, comments, title = s.split(":", 3)
    created = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=int(days))
    items.append({
        "number": int(num),
        "title": title,
        "comments": int(comments),
        "created_at": created.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "user": {"login": os.environ.get("FI_ISSUE_AUTHOR", "someone")},
    })
json.dump(items, open(out, "w"))
PY
    printf '%s' "$file"
}

# GitHub's per-issue comments payload, trimmed: specs are `num:login:days_ago`, listed
# oldest first as the API returns them, so the LAST spec for a number is its newest comment.
make_comments_fixture() {
    local file="$TEST_TMPDIR/comments-$RANDOM.json"
    python3 - "$file" "$@" << 'PY'
import json, sys, datetime
out, spec = sys.argv[1], sys.argv[2:]
by_issue = {}
for s in spec:
    num, login, days = s.split(":", 2)
    created = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=int(days))
    by_issue.setdefault(num, []).append({
        "user": {"login": login},
        "created_at": created.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "body": "comment %d on #%s" % (len(by_issue.get(num, [])), num),
    })
json.dump(by_issue, open(out, "w"))
PY
    printf '%s' "$file"
}

# ── The reporting case this whole check exists for ───────────────────────────

test_unanswered_issue_is_named() {
    local cfg="$TEST_TMPDIR/cfg-a"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "6:29:0:First-run mode never exits")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_contains "$out" "FLEET_ISSUES:" "must emit a FLEET_ISSUES field"
    assert_contains "$out" "#6" "must name the issue number"
    assert_contains "$out" "29d" "must state how long it has waited"
    assert_contains "$out" "no reply" "an issue with zero comments must be called out as unanswered"
    assert_contains "$out" "someone" "must name who is waiting — the reporter, when nobody has commented"
    assert_contains "$out" "before other work" "an unanswered issue keeps the act-first instruction"
}
run_test "names an open issue that nobody has replied to" test_unanswered_issue_is_named

test_answered_issue_is_counted_not_flagged() {
    local cfg="$TEST_TMPDIR/cfg-b"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "4:30:2:Answered already")
    local cm; cm=$(make_comments_fixture "4:someone:29" "4:example-owner:28")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx" "$cm")")

    assert_contains "$out" "1 open" "an answered issue still counts toward the open total"
    assert_not_contains "$out" "no reply" "the owner commented last: not unanswered"
    # 2026-10-19: five answered issues still produced "Answer or close ... before other work",
    # which read as an order with nothing to do. The imperative belongs to unanswered issues only.
    assert_not_contains "$out" "before other work" "all answered: no instruction to act first (got: $out)"
    assert_contains "$out" "All have replies" "the owner commented last on every issue: say so"
}
run_test "an answered issue counts but is not flagged" test_answered_issue_is_counted_not_flagged

# ── CFG-1176: "replied" means the LAST comment is the owner's ───────────────
# 2026-12-01: GH#12 read "All have replies; nothing to answer" while its last comment
# (an outside user, 2026-10-27) had waited five weeks. The owner had replied earlier in
# the thread, and a comment COUNT cannot tell an answered thread from a re-opened one.

test_outsider_last_comment_is_flagged() {
    local cfg="$TEST_TMPDIR/cfg-l"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "12:62:3:Hook fails on first run")
    local cm; cm=$(make_comments_fixture "12:tonydzi:60" "12:example-owner:50" "12:tonydzi:35")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx" "$cm")")

    assert_contains "$out" "#12" "must name the issue whose last comment is not the owner's"
    assert_contains "$out" "tonydzi" "must name who is waiting for a reply"
    assert_contains "$out" "35d" "must say how long the last comment has waited, not the issue's age"
    assert_contains "$out" "no reply" "an outsider's last comment is an unanswered report"
    assert_contains "$out" "before other work" "an unanswered last comment gets the act-first instruction"
    assert_not_contains "$out" "All have replies" "an earlier owner reply is not a reply to the last comment"
}
run_test "CFG-1176: an issue whose last comment is an outsider's is flagged" test_outsider_last_comment_is_flagged

test_owner_authored_issue_without_comments_is_not_flagged() {
    local cfg="$TEST_TMPDIR/cfg-m"; mkdir -p "$cfg"
    local fx; fx=$(FI_ISSUE_AUTHOR="example-owner" make_issues_fixture "20:10:0:Owner's own tracking issue")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_contains "$out" "1 open" "the owner's own issue is still open"
    assert_not_contains "$out" "no reply" "nobody is waiting on the owner's own comment-less issue"
}
run_test "CFG-1176: the owner's own comment-less issue is not awaiting a reply" test_owner_authored_issue_without_comments_is_not_flagged

test_all_answered_wording_only_when_owner_commented_last_everywhere() {
    local cfg="$TEST_TMPDIR/cfg-n"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "12:62:3:First" "16:40:1:Second")
    # GitHub logins are case-insensitive: EXAMPLE-OWNER is the owner.
    local cm; cm=$(make_comments_fixture "12:tonydzi:60" "12:example-owner:35" "16:EXAMPLE-OWNER:30")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx" "$cm")")

    assert_contains "$out" "2 open" "both issues are counted"
    assert_contains "$out" "All have replies" "owner last on every issue: the all-answered wording"
    assert_not_contains "$out" "no reply" "nothing awaits a reply"
    assert_not_contains "$out" "before other work" "nothing to act on first"
}
run_test "CFG-1176: 'All have replies' only when the owner commented last on every issue" test_all_answered_wording_only_when_owner_commented_last_everywhere

test_unreadable_comments_neither_flag_nor_claim_answered() {
    local cfg="$TEST_TMPDIR/cfg-o"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "12:62:3:Comments could not be read")
    local stub="$TEST_TMPDIR/fetch-comments-fail-$RANDOM.sh"
    printf '#!/usr/bin/env bash\n[ "${1:-}" = comments ] && exit 7\ncat %q\n' "$fx" > "$stub"; chmod +x "$stub"
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$stub")

    assert_contains "$out" "1 open" "the issue list still reports when only the comment fetch failed"
    assert_not_contains "$out" "no reply" "an unreadable thread is not flagged — a false alarm trains skimming"
    assert_not_contains "$out" "All have replies" "an unreadable thread is not claimed answered either (got: $out)"
}
run_test "CFG-1176: comment fetch failure neither flags nor claims 'All have replies'" test_unreadable_comments_neither_flag_nor_claim_answered

test_comments_fetched_only_for_issues_that_have_any() {
    local cfg="$TEST_TMPDIR/cfg-p"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "6:29:0:No comments" "12:62:3:Three comments")
    local cm; cm=$(make_comments_fixture "12:example-owner:35")
    local log="$TEST_TMPDIR/fetch-log-$RANDOM"
    run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx" "$cm" "$log")" >/dev/null

    local calls; calls=$(cat "$log" 2>/dev/null)
    assert_eq $'issues\ncomments 12 1' "$calls" "one issues call, then one comments call per commented issue — none for #6"
}
run_test "CFG-1176: the extra fetch is one call per open issue that has comments" test_comments_fetched_only_for_issues_that_have_any

test_fresh_issue_is_not_flagged_as_ignored() {
    local cfg="$TEST_TMPDIR/cfg-c"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "9:0:0:Filed minutes ago")
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_contains "$out" "1 open" "a brand-new issue is still an open issue"
    assert_not_contains "$out" "no reply" "an issue filed today has not been ignored yet"
}
run_test "an issue filed today is not shamed as unanswered" test_fresh_issue_is_not_flagged_as_ignored

# ── Silence cases. Each of these used to be the easy way to break a session. ──

test_no_open_issues_is_silent() {
    local cfg="$TEST_TMPDIR/cfg-d"; mkdir -p "$cfg"
    local fx="$TEST_TMPDIR/empty.json"; echo '[]' > "$fx"
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_eq "" "$out" "an empty tracker must say nothing at all"
}
run_test "no open issues: silent" test_no_open_issues_is_silent

test_fetch_failure_is_silent() {
    local cfg="$TEST_TMPDIR/cfg-e"; mkdir -p "$cfg"
    local stub="$TEST_TMPDIR/failing-fetch.sh"
    printf '#!/usr/bin/env bash\nexit 7\n' > "$stub"; chmod +x "$stub"
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$stub")

    assert_eq "" "$out" "an offline or rate-limited fetch must never produce output"
}
run_test "fetch failure (offline, rate-limited): silent" test_fetch_failure_is_silent

test_garbage_response_is_silent() {
    local cfg="$TEST_TMPDIR/cfg-f"; mkdir -p "$cfg"
    local fx="$TEST_TMPDIR/garbage.json"; printf 'not json at all' > "$fx"
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_eq "" "$out" "an unparseable response must never produce output"
}
run_test "unparseable response: silent" test_garbage_response_is_silent

test_pull_requests_are_excluded() {
    # GitHub's issues endpoint returns PRs too; they carry a pull_request key.
    local cfg="$TEST_TMPDIR/cfg-g"; mkdir -p "$cfg"
    local fx="$TEST_TMPDIR/withpr.json"
    python3 - "$fx" << 'PY'
import json, sys, datetime
c = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=40)).strftime("%Y-%m-%dT%H:%M:%SZ")
json.dump([{"number": 11, "title": "a pull request", "comments": 0, "created_at": c,
            "user": {"login": "x"}, "pull_request": {"url": "..."}}], open(sys.argv[1], "w"))
PY
    local out; out=$(run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")

    assert_eq "" "$out" "a pull request is not an issue report and must not be counted"
}
run_test "pull requests are not counted as issues" test_pull_requests_are_excluded

# ── Scope and cost ───────────────────────────────────────────────────────────

test_silent_outside_the_config_repo() {
    local cfg="$TEST_TMPDIR/cfg-h"; mkdir -p "$cfg"
    local other="$TEST_TMPDIR/some-other-project"; mkdir -p "$other"
    local fx; fx=$(make_issues_fixture "6:29:0:Would have fired")
    local out; out=$(run_fleet_issues "$other" "$cfg" "$(make_fetch_stub "$fx")")

    assert_eq "" "$out" "the fleet tracker is not every project's business — only the config repo's"
}
run_test "silent in projects other than the config repo" test_silent_outside_the_config_repo

# Owner decision 2026-09-28 (CFG-700 (3)): the default must be EMPTY. A hardcoded tracker made
# every downstream install, corporate ones included, call github.com daily about
# somebody else's repo. Only an installation that names its tracker checks it.
test_no_configured_tracker_is_silent_and_offline() {
    local cfg="$TEST_TMPDIR/cfg-j"; mkdir -p "$cfg"
    local sentinel="$TEST_TMPDIR/fetched-$RANDOM"
    local stub="$TEST_TMPDIR/fetch-sentinel-$RANDOM.sh"
    printf '#!/usr/bin/env bash\ntouch %q\necho "[]"\n' "$sentinel" > "$stub"; chmod +x "$stub"
    local out; out=$(FI_TEST_REPO="" run_fleet_issues "$cfg" "$cfg" "$stub")
    assert_eq "" "$out" "no FLEET_ISSUE_REPO configured: nothing to report"
    local fetched="no"; [ -e "$sentinel" ] && fetched="yes"
    assert_eq "no" "$fetched" "no FLEET_ISSUE_REPO configured: the tracker must not be fetched at all"
}
run_test "no configured tracker: silent, and no network call" test_no_configured_tracker_is_silent_and_offline

test_configured_tracker_is_named_in_report() {
    local cfg="$TEST_TMPDIR/cfg-k"; mkdir -p "$cfg"
    local fx; fx=$(make_issues_fixture "6:29:0:Named repo")
    local out; out=$(FI_TEST_REPO="acme/fleet" run_fleet_issues "$cfg" "$cfg" "$(make_fetch_stub "$fx")")
    assert_contains "$out" "acme/fleet" "the report names the tracker it actually read"
}
run_test "configured tracker is the one reported" test_configured_tracker_is_named_in_report

test_daily_gate_suppresses_the_second_run() {
    local cfg="$TEST_TMPDIR/cfg-i"; mkdir -p "$cfg"
    local markers="$TEST_TMPDIR/markers-shared"; mkdir -p "$markers"
    local fx; fx=$(make_issues_fixture "6:29:0:Only once a day")
    local stub; stub=$(make_fetch_stub "$fx")

    local first second
    first=$(run_fleet_issues "$cfg" "$cfg" "$stub" "$markers")
    second=$(run_fleet_issues "$cfg" "$cfg" "$stub" "$markers")

    assert_contains "$first" "#6" "the first run of the day reports"
    assert_eq "" "$second" "the second run of the day must not hit the network again"
}
run_test "daily gate: reports once per day, not once per session" test_daily_gate_suppresses_the_second_run

suite_summary
