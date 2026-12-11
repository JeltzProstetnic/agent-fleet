#!/usr/bin/env bash
# Check group 21: fleet issue tracker (daily)
#
# GitHub issues are the PREFERRED intake channel for fleet users, which only
# means anything if somebody reads them. GH#6 was filed 2026-08-13, fixed
# 2026-08-23 from an internal duplicate, and still had zero comments four weeks
# later — because nothing in SessionStart ever looked. This makes "somebody
# reported a bug" mechanically visible at the one moment a session is
# guaranteed to look at something. See CFG-589.
#
# "Replied" means the LAST comment is the repo owner's (CFG-1176): GH#12 read as answered
# for five weeks because the owner had commented earlier in the thread, and the issues
# payload only carries a comment count — so each commented open issue costs one more call.
#
# Silent on every failure path: no network, rate limit, junk response, missing
# python3. A startup check that can break a session is worse than no check.
# Shared vars used: PROJECT_DIR, CONFIG_REPO, WARNINGS

# _python3 / _have_python3 (lib-portable.sh, loaded by config-check.sh; CFG-1087) — fallbacks for a standalone source.
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
type _have_python3 >/dev/null 2>&1 || _have_python3() { command -v python3 >/dev/null 2>&1; }

_FI_PROJECT_DIR="${PROJECT_DIR:-}"
_FI_CONFIG_REPO="${CONFIG_REPO:-}"

# Only the config repo's own sessions own the fleet tracker. Every other project
# would pay a network call for somebody else's inbox.
[ -n "$_FI_PROJECT_DIR" ] && [ "$_FI_PROJECT_DIR" = "$_FI_CONFIG_REPO" ] \
    || return 0 2>/dev/null || true

_have_python3 || return 0 2>/dev/null || true

# No default (owner decision 2026-09-28, CFG-700 (3)): an installation that has not named its
# own tracker makes no network call. The config repo sets FLEET_ISSUE_REPO in its
# settings env; a downstream install would otherwise poll somebody else's repo.
_FI_REPO="${FLEET_ISSUE_REPO:-}"
[ -n "$_FI_REPO" ] || return 0 2>/dev/null || true

# An issue younger than this has not been ignored yet — flagging it would train
# the reader to skim past the field.
_FI_UNANSWERED_DAYS="${FLEET_ISSUES_UNANSWERED_DAYS:-1}"

# Daily gate — same pattern as check 17.
_fi_sched_lib="${_FI_CONFIG_REPO}/setup/scripts/sched-lib.sh"
if [ -f "$_fi_sched_lib" ]; then
    source "$_fi_sched_lib"
    sched_is_due "fleet-issue-check" "daily" || return 0 2>/dev/null || true
else
    # fallback inline marker — never a bare /tmp (GH#13: read-only in the CC sandbox)
    _fi_gate="${SCHED_MARKER_DIR:-${TMPDIR:-/tmp}}""/.fleet-issue-check-$(date +%Y-%m-%d)"
    [ ! -f "$_fi_gate" ] || return 0 2>/dev/null || true
fi

# Fetch is injectable so the tests never touch the network. Shapes: `issues` (the open
# issues, one call) and `comments <n> <page>` (page <page> of issue <n>'s comments, oldest first).
_fi_fetch() {
    if [ -n "${FLEET_ISSUES_FETCH_CMD:-}" ]; then "$FLEET_ISSUES_FETCH_CMD" "$@" 2>/dev/null; return; fi
    command -v curl >/dev/null 2>&1 || return 1
    local path="issues?state=open&per_page=20"
    [ "$1" = comments ] && path="issues/$2/comments?per_page=100&page=$3"
    curl -sS --max-time 4 -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/${_FI_REPO}/${path}" 2>/dev/null
}
_fi_json=$(_fi_fetch issues) || _fi_json=""

# Mark done regardless of outcome — a rate-limited day should not retry every
# session, which is how a cheap check turns into a startup tax.
if type sched_mark_done &>/dev/null; then
    sched_mark_done "fleet-issue-check" "daily"
elif [ -n "${_fi_gate:-}" ]; then
    touch "$_fi_gate" 2>/dev/null || true
fi

[ -n "$_fi_json" ] || return 0 2>/dev/null || true

# Which open issues (not PRs) have comments, and on which page their last one sits.
_fi_pages=$(printf '%s' "$_fi_json" | _python3 -I -c "
import json, sys
try: items = json.load(sys.stdin)
except Exception: sys.exit()
for i in (items if isinstance(items, list) else []):
    if isinstance(i, dict) and 'pull_request' not in i and (i.get('comments') or 0) > 0:
        print(i.get('number'), (i['comments'] - 1) // 100 + 1)
" 2>/dev/null)
_fi_last=""
while read -r _fi_n _fi_p; do
    [ -n "$_fi_n" ] || continue
    _fi_c=$(_fi_fetch comments "$_fi_n" "$_fi_p") || _fi_c=""
    _fi_last+="${_fi_n}"$'\t'"${_fi_c//$'\n'/}"$'\n'
done <<< "$_fi_pages"

# stdin: the issues on line 1 (newlines stripped), then one '<number>TAB<comments json>' line per
# commented issue. stdout: the summary, then a state line — flagged | answered | unknown (unreadable).
_fi_out=$(printf '%s\n%s' "${_fi_json//$'\n'/}" "$_fi_last" | _FI_OWNER="${_FI_REPO%%/*}" _python3 -I -c "
import json, sys, os, datetime
lines = sys.stdin.read().split('\n')
try: items = json.loads(lines[0])
except Exception: sys.exit()
if not isinstance(items, list): sys.exit()
# The issues endpoint returns pull requests too; a PR is not a bug report.
issues = [i for i in items if isinstance(i, dict) and 'pull_request' not in i]
if not issues: sys.exit()
last = {}
for line in lines[1:]:
    num, _, raw = line.partition('\t')
    try:
        c = json.loads(raw)
        if isinstance(c, list) and c: last[int(num)] = c[-1]
    except Exception:
        pass
owner = os.environ.get('_FI_OWNER', '').lower()
now = datetime.datetime.now(datetime.timezone.utc)
threshold = int('${_FI_UNANSWERED_DAYS}')
def days(ts):
    return (now - datetime.datetime.strptime(ts, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)).days
parts, state = [], 'answered'
for i in issues:
    try: age = days(i['created_at'])
    except Exception: continue
    # The last word in the thread: the newest comment, or the issue itself if nobody commented.
    w = i if (i.get('comments') or 0) == 0 else last.get(i.get('number'))
    tag = ''
    try:
        who = (w.get('user') or {}).get('login') or 'ghost'
        since = days(w['created_at'])
    except Exception:
        state = state if state == 'flagged' else 'unknown'
    else:
        if who.lower() != owner and since >= threshold:
            tag = ', no reply to %s' % who + ('' if w is i else ' for %dd' % since)
            state = 'flagged'
    title = (i.get('title') or '')[:60]
    parts.append('#%s \"%s\" (%dd%s)' % (i.get('number'), title, age, tag))
if parts: print('%d open — %s\n%s' % (len(issues), '; '.join(parts[:6]), state))
" 2>/dev/null)

[ -n "$_fi_out" ] || return 0 2>/dev/null || true
_fi_summary="${_fi_out%$'\n'*}"; _fi_state="${_fi_out##*$'\n'}"

# The act-first instruction belongs to unanswered reports only; on answered-but-open issues it
# read as an order with nothing to do (2026-10-19). "All have replies" claims every open issue's
# LAST comment is the owner's, so it is withheld when a thread could not be read.
case "$_fi_state" in
    flagged)  _fi_tail="Answer or close anything flagged above before other work — an unanswered report is the channel failing, not the reporter." ;;
    answered) _fi_tail="All have replies; nothing to answer — close them when resolved." ;;
    *)        _fi_tail="Could not read who commented last on every issue; close them when resolved." ;;
esac
WARNINGS="${WARNINGS:+$WARNINGS | }FLEET_ISSUES: ${_fi_summary} on ${_FI_REPO}. ${_fi_tail}"
