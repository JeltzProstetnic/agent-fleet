#!/usr/bin/env bash
# Tests for global/hooks/artifact-consent-record.sh (CFG-1416).
#
# Owner 2026-12-10: "claude code should be blocked from creating artifacts without even telling
# the user." Before CFG-1416 the guard's block message told the session to write the consent
# marker itself, so a session could unlock claude.ai artifacts without the user ever seeing a
# question. Now only the USER's pick of the fixed yes option, in an AskUserQuestion that showed
# the vendor lock-in warning, records consent for the session — this PostToolUse hook does it.
#
# Payloads have the shape Claude Code 2.1.280 sends to a PostToolUse hook: session_id,
# transcript_path, cwd, permission_mode, hook_event_name, tool_name, tool_input, tool_response,
# tool_use_id, duration_ms; tool_response = the tool's result data (questions, answers,
# optional annotations / response / afkTimeoutMs / followUp), as recorded in transcripts.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REC="$REPO/global/hooks/artifact-consent-record.sh"
GUARD="$REPO/global/hooks/cloud-publish-guard.sh"
SYNC="$REPO/global/hooks/config-auto-sync.sh"
SETTINGS="$REPO/setup/config/settings.json"
unset CLOUD_PUBLISH_PROTECTED_ORG CLOUD_PUBLISH_ALTERNATIVES

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "== artifact-consent-record =="
if [ ! -f "$REC" ]; then
  echo "  FAIL: hook not found at $REC"
  echo; echo "artifact-consent-record: 0 passed, 1 failed"; exit 1
fi

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
P="$TMP/proj"; mkdir -p "$P/.claude"
MARK="$P/.claude/.artifact-consent"
SID="sess-a-$$"
YES="Yes, use a claude.ai artifact (vendor lock-in)"
NO="No, keep it in my own files"
Q="Vendor lock-in: an artifact lives on claude.ai, not in your files, and is gone if you leave the vendor or lose the account. Use claude.ai artifacts for the rest of this session?"

# The question the guard prescribes, as Claude Code returns it.
QS='[{"question":"'"$Q"'","header":"Artifact","options":[{"label":"'"$YES"'","description":"Lives on claude.ai"},{"label":"'"$NO"'","description":"Local files"}],"multiSelect":false}]'

# payload <answers-json> [extra-response-json] [session-id] [tool-name] [questions-json]
payload() {
  local answers="$1" extra="${2:-}" sid="${3-$SID}" tool="${4:-AskUserQuestion}" qs="${5:-$QS}"
  local sidf=""; [ -n "$sid" ] && sidf="\"session_id\":\"$sid\","
  printf '{%s"transcript_path":"%s/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"PostToolUse","tool_name":"%s","tool_input":{"questions":%s,"answers":%s},"tool_response":{"questions":%s,"answers":%s,"annotations":{}%s},"tool_use_id":"toolu_01ABC","duration_ms":4211}' \
    "$sidf" "$TMP" "$P" "$tool" "$qs" "$answers" "$qs" "$answers" "$extra"
}
record() { printf '%s' "$1" | CLAUDE_PROJECT_DIR="$P" bash "$REC" >/dev/null 2>&1; echo $?; }
reset_mark() { rm -f "$MARK"; }
marked_for() { [ -f "$MARK" ] && [ "$(cat "$MARK")" = "$1" ]; }

# 1. The user picks the yes option: consent is recorded for exactly this session.
reset_mark
rc=$(record "$(payload "{\"$Q\":\"$YES\"}")")
if [ "$rc" = 0 ] && marked_for "$SID"; then ok "the user's yes records consent for this session"
else bad "yes not recorded (exit $rc, marker '$(cat "$MARK" 2>/dev/null)')"; fi

# 2. ... and the guard then lets this session publish (end to end).
PUB='{"session_id":"'"$SID"'","hook_event_name":"PreToolUse","tool_name":"Artifact","tool_input":{"action":"publish","file_path":"/tmp/x.html"},"tool_use_id":"toolu_02"}'
got=$(printf '%s' "$PUB" | CLAUDE_PROJECT_DIR="$P" bash "$GUARD" >/dev/null 2>&1; echo $?)
[ "$got" = 0 ] && ok "after the yes the guard allows this session's publish" || bad "guard still blocks after the yes (exit $got)"

# 3. Consent is per session: another session still has to ask.
OTHER=${PUB//$SID/sess-other}
got=$(printf '%s' "$OTHER" | CLAUDE_PROJECT_DIR="$P" bash "$GUARD" >/dev/null 2>&1; echo $?)
[ "$got" = 2 ] && ok "another session is still blocked" || bad "another session got through on this session's yes (exit $got)"

# 4. Anything but the exact yes label records nothing.
for ans in "$NO" "yes" "Yes" "yes, use a claude.ai artifact (vendor lock-in)" " $YES" "$YES." "Yes, use a claude.ai artifact"; do
  reset_mark
  record "$(payload "{\"$Q\":\"$ans\"}")" >/dev/null
  [ -f "$MARK" ] && bad "answer '$ans' recorded consent" || ok "answer '$ans' records nothing"
done

# 5. The yes label must be an option the user was shown in that question: a typed answer that
#    equals the label, to a question that never offered it, records nothing.
reset_mark
QX='[{"question":"Which colour?","header":"Colour","options":[{"label":"Red","description":"r"},{"label":"Blue","description":"b"}],"multiSelect":false}]'
record "$(payload "{\"Which colour?\":\"$YES\"}" "" "$SID" AskUserQuestion "$QX")" >/dev/null
[ -f "$MARK" ] && bad "label typed into an unrelated question recorded consent" || ok "label not offered in the question records nothing"

# 6. A question that auto-resolved while the user was away, or a request for another round, is
#    no answer from the user.
reset_mark
record "$(payload "{\"$Q\":\"$YES\"}" ',"afkTimeoutMs":60000')" >/dev/null
[ -f "$MARK" ] && bad "AFK auto-resolve recorded consent" || ok "AFK auto-resolve (afkTimeoutMs) records nothing"
reset_mark
record "$(payload "{\"$Q\":\"$YES\"}" ',"followUp":true')" >/dev/null
[ -f "$MARK" ] && bad "a follow-up round recorded consent" || ok "a request for another round (followUp) records nothing"

# 7. The answer counts only from tool_response (what the question returned), never from an
#    input the session wrote itself.
reset_mark
J='{"session_id":"'"$SID"'","hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"'"$Q"'","header":"Artifact","options":[{"label":"'"$YES"'","description":"d"},{"label":"'"$NO"'","description":"d"}],"multiSelect":false}],"answers":{"'"$Q"'":"'"$YES"'"}},"tool_response":"User declined to answer questions","tool_use_id":"toolu_03"}'
record "$J" >/dev/null
[ -f "$MARK" ] && bad "answers in tool_input alone recorded consent" || ok "answers in tool_input alone record nothing"

# 8. Other tools, other events, no session id: nothing.
reset_mark
record "$(payload "{\"$Q\":\"$YES\"}" "" "$SID" Bash)" >/dev/null
[ -f "$MARK" ] && bad "a non-AskUserQuestion tool recorded consent" || ok "another tool records nothing"
reset_mark
PRE=$(payload "{\"$Q\":\"$YES\"}"); PRE=${PRE//\"PostToolUse\"/\"PreToolUse\"}
record "$PRE" >/dev/null
[ -f "$MARK" ] && bad "a PreToolUse payload recorded consent" || ok "a PreToolUse payload records nothing"
reset_mark
record "$(payload "{\"$Q\":\"$YES\"}" "" "")" >/dev/null
[ -f "$MARK" ] && bad "a payload without session_id recorded consent" || ok "no session_id records nothing"

# 9. Several questions in one call: the yes counts wherever it is.
reset_mark
Q2='[{"question":"Which colour?","header":"Colour","options":[{"label":"Red","description":"r"},{"label":"Blue","description":"b"}],"multiSelect":false},{"question":"'"$Q"'","header":"Artifact","options":[{"label":"'"$YES"'","description":"d"},{"label":"'"$NO"'","description":"d"}],"multiSelect":false}]'
record "$(payload "{\"Which colour?\":\"Red\",\"$Q\":\"$YES\"}" "" "$SID" AskUserQuestion "$Q2")" >/dev/null
marked_for "$SID" && ok "the yes as the second of two questions records consent" || bad "the yes in a two-question call was missed"

# 10. A yes replaces another session's earlier marker; a missing .claude dir is created.
echo "sess-older" > "$MARK"
record "$(payload "{\"$Q\":\"$YES\"}")" >/dev/null
marked_for "$SID" && ok "a new yes replaces an older session's marker" || bad "older marker not replaced"
P2="$TMP/fresh"; mkdir -p "$P2"
printf '%s' "$(payload "{\"$Q\":\"$YES\"}")" | CLAUDE_PROJECT_DIR="$P2" bash "$REC" >/dev/null 2>&1
[ "$(cat "$P2/.claude/.artifact-consent" 2>/dev/null)" = "$SID" ] && ok "a project without .claude gets the marker" \
  || bad "no marker written where .claude did not exist"

# 11. The hook never blocks and never breaks the turn: garbage, empty input, no python3.
for junk in "" "not json" "[]" '{"tool_name":"AskUserQuestion","tool_response":{"answers":[1,2]}}'; do
  rc=$(printf '%s' "$junk" | CLAUDE_PROJECT_DIR="$P" bash "$REC" >/dev/null 2>&1; echo $?)
  [ "$rc" = 0 ] && ok "input '${junk:0:20}' exits 0" || bad "input '${junk:0:20}' exited $rc"
done
reset_mark
rc=$(printf '%s' "$(payload "{\"$Q\":\"$YES\"}")" | PATH=/nonexistent CLAUDE_PROJECT_DIR="$P" /bin/bash "$REC" >/dev/null 2>&1; echo $?)
if [ "$rc" = 0 ] && [ ! -f "$MARK" ]; then ok "without python3: exit 0, nothing recorded"
else bad "without python3: exit $rc, marker present: $([ -f "$MARK" ] && echo yes || echo no)"; fi

# 12. The label the guard tells the session to offer is the label this hook accepts, and the
#     guard's question carries the vendor lock-in warning — the two scripts cannot drift apart.
msg=$(printf '%s' '{"session_id":"x","tool_name":"Artifact","tool_input":{"action":"publish"}}' \
      | CLAUDE_PROJECT_DIR="$TMP/none" bash "$GUARD" 2>&1 >/dev/null)
glabel=$(grep -o '"Yes, [^"]*"' <<<"$msg" | head -1 | tr -d '"')
if [ "$glabel" = "$YES" ] && grep -qF "\"$YES\"" "$REC"; then ok "guard and recorder name the same yes label"
else bad "label drift: guard='$glabel' recorder has '$YES': $(grep -cF "\"$YES\"" "$REC")"; fi
grep -qi 'lock-in' <<<"$msg" && grep -q 'claude.ai, not in your files' <<<"$msg" \
  && ok "the guard's question carries the vendor lock-in warning" || bad "lock-in warning missing from the guard's question"

# 13. Same marker file as the guard and the SessionEnd cleaner (else consent never expires
#     or is never seen).
rpath=$(grep -oE '\.claude/\.artifact-consent' "$REC" | head -1)
gpath=$(grep -oE '\.claude/\.artifact-consent' "$GUARD" | head -1)
cpath=$(grep -oE '\.claude/\.artifact-consent' "$SYNC" | head -1)
if [ -n "$rpath" ] && [ "$rpath" = "$gpath" ] && [ "$rpath" = "$cpath" ]; then ok "recorder, guard and SessionEnd cleaner share the marker path"
else bad "marker path mismatch (recorder='$rpath' guard='$gpath' cleaner='$cpath')"; fi

# 14. Registered where Claude Code calls it: a PostToolUse group whose matcher selects
#     AskUserQuestion runs it through safe-run.sh.
reg=$(python3 - "$SETTINGS" <<'PY' 2>/dev/null
import json, re, sys
d = json.load(open(sys.argv[1]))
ok = False
for g in (d.get("hooks") or {}).get("PostToolUse") or []:
    m = g.get("matcher") or ""
    try:
        hit = m in ("", "*") or "AskUserQuestion" in m.split("|") or re.fullmatch(m, "AskUserQuestion") is not None
    except re.error:
        hit = False
    for h in g.get("hooks") or []:
        if hit and re.search(r"safe-run\.sh\s+artifact-consent-record\.sh", h.get("command") or ""):
            ok = True
print("yes" if ok else "no")
PY
)
[ "$reg" = yes ] && ok "settings.json registers it on PostToolUse/AskUserQuestion via safe-run.sh" \
  || bad "not registered on PostToolUse for AskUserQuestion through safe-run.sh"

echo
echo "artifact-consent-record: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
