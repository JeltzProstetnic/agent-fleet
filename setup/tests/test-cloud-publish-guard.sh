#!/usr/bin/env bash
# Tests for global/hooks/cloud-publish-guard.sh
#
# Incident 2026-08-24: the Artifact tool published a user's
# unpublished cover art to claude.ai without consent. No hook matched Artifact
# and no rule mentioned publishing, so nothing in the fleet could have stopped
# it. The vendor tool description says "Publishing proactively is fine for your
# own work-product" at the point of action every turn and cannot be edited —
# only a hard block outranks it.
#
# Exit 2 = block. Exit 0 = allow.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${CLOUD_GUARD:-$REPO/global/hooks/cloud-publish-guard.sh}"

# The hook reads two per-installation settings from its environment
# (CLOUD_PUBLISH_PROTECTED_ORG, CLOUD_PUBLISH_ALTERNATIVES — settings.json "env" on
# a deployed machine, CFG-700). A Claude Code session running this suite inherits
# them, so the "unconfigured" message below came back as the configured one.
# Scrub them: every default case is the hook's own default, and 9/9b set them.
unset CLOUD_PUBLISH_PROTECTED_ORG CLOUD_PUBLISH_ALTERNATIVES

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/proj/.claude"

SID="sess-$$"
# run <json> — appends session_id the way Claude Code sends it on stdin (CFG-847).
run() {
  printf '%s' "${1%\}},\"session_id\":\"$SID\"}" | CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" >/dev/null 2>&1
  echo $?
}

expect() { # expect <label> <json> <code>
  local got; got=$(run "$2")
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (expected exit $3, got $got)"; fi
}

if [ ! -f "$HOOK" ]; then
  echo "  FAIL: hook not found at $HOOK"
  echo; echo "cloud-publish-guard: 0 passed, 1 failed"; exit 1
fi

echo "== cloud-publish-guard =="

# 1. The incident itself: a bare publish must be blocked.
expect "publish is blocked" \
  '{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/cover.html","favicon":"📕"}}' 2

# 2. Explicit action:publish must be blocked too.
expect "explicit action:publish is blocked" \
  '{"tool_name":"Artifact","tool_input":{"action":"publish","file_path":"/tmp/x.html"}}' 2

# 3. Enumeration sends nothing outward and must be allowed.
expect "action:list is allowed" \
  '{"tool_name":"Artifact","tool_input":{"action":"list"}}' 0

# 4. Other tools must pass straight through — this hook must not become a
#    general chokepoint on every tool call.
expect "non-Artifact tool passes through" \
  '{"tool_name":"Write","tool_input":{"file_path":"/tmp/x"}}' 0

# 5. Spacing variants of the JSON must not defeat the matcher.
expect "spaced JSON key still matches" \
  '{"tool_name": "Artifact", "tool_input": {"file_path": "/tmp/x.html"}}' 2

# 6. Explicit consent unblocks it — but only for the session it was given in (CFG-847):
#    a marker left by a crashed session, another cwd or a git sync carries a different id.
#    Since CFG-1416 only artifact-consent-record.sh writes it, on the user's yes.
PUB='{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/cover.html"}}'
echo "$SID" > "$TMP/proj/.claude/.artifact-consent"
expect "this session's consent allows publish" "$PUB" 0
echo "sess-older" > "$TMP/proj/.claude/.artifact-consent"
expect "another session's consent does not count" "$PUB" 2
: > "$TMP/proj/.claude/.artifact-consent"
expect "an empty (touched) consent file does not count" "$PUB" 2
echo "$SID" > "$TMP/proj/.claude/.artifact-consent"
got=$(printf '%s' "$PUB" | CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" >/dev/null 2>&1; echo $?)
if [ "$got" = 2 ]; then ok "consent without a session_id on stdin does not count"
else bad "consent without a session_id on stdin was accepted (exit $got)"; fi
rm -f "$TMP/proj/.claude/.artifact-consent"

# 7. Removing the marker re-arms the block — consent must not be sticky.
expect "block re-arms once consent is removed" \
  '{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/cover.html"}}' 2

# 8. The block message must name a usable alternative, or the next session just
#    retries the same call. Self-owned hosting is the whole point.
msg=$(printf '%s' '{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/x.html"}}' \
      | CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" 2>&1 >/dev/null)
if grep -qi 'vps\|nuc\|hostinger\|local' <<<"$msg"; then ok "block message names a self-hosted alternative"
else bad "block message gives no alternative"; fi

# 9. The protected organisation is configured, not hardcoded (CFG-700): with
#    CLOUD_PUBLISH_PROTECTED_ORG set, the block message names it; unset, it still
#    carries a generic corporate-content prohibition.
msg_org=$(printf '%s' '{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/x.html"}}' \
      | CLOUD_PUBLISH_PROTECTED_ORG="Acme Corp" CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" 2>&1 >/dev/null)
if grep -q 'Acme Corp content must NEVER' <<<"$msg_org"; then ok "block message names the configured protected organisation"
else bad "configured protected organisation missing from the block message"; fi
if grep -qi 'employer or client content must NEVER' <<<"$msg"; then ok "unconfigured: generic corporate prohibition"
else bad "unconfigured message lacks the corporate prohibition"; fi

# 9b. The self-hosted alternatives are configured per installation.
msg_alt=$(printf '%s' '{"tool_name":"Artifact","tool_input":{"file_path":"/tmp/x.html"}}' \
      | CLOUD_PUBLISH_ALTERNATIVES="  - myhost : ssh myhost" CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" 2>&1 >/dev/null)
if grep -q 'myhost : ssh myhost' <<<"$msg_alt"; then ok "configured hosting alternatives are listed"
else bad "configured hosting alternatives missing"; fi

# 9c. (CFG-847's "print the unblock command" cases are gone: since CFG-1416 the session may not
#     unlock itself — case 15 asserts the message shows no such path.)

# 9d. Fails closed: if the evaluator cannot run, the Artifact call is blocked, not waved through.
got=$(printf '%s' "$PUB" | PATH="/nonexistent" CLAUDE_PROJECT_DIR="$TMP/proj" /bin/bash "$HOOK" >/dev/null 2>&1; echo $?)
if [ "$got" = 2 ]; then ok "fails closed without python3"; else bad "without python3 the guard exited $got"; fi

# 9e. Malformed spacing / escaping in tool_name no longer slips past a text prefilter.
expect "pretty-printed JSON still blocked" $'{\n  "tool_name" :\t"Artifact",\n  "tool_input": {"file_path": "/tmp/x.html"}}' 2

# 10. The guard's consent path and the SessionEnd cleaner must name the SAME
#     file. If they drift apart the marker is never expired, consent silently
#     becomes permanent, and the guard looks armed while being disabled.
SYNC="$REPO/global/hooks/config-auto-sync.sh"
gpath=$(grep -oE '\.claude/\.artifact-consent' "$HOOK" | head -1)
cpath=$(grep -oE '\.claude/\.artifact-consent' "$SYNC" | head -1)
if [ -n "$gpath" ] && [ "$gpath" = "$cpath" ]; then
  ok "guard and SessionEnd cleaner agree on the consent path"
else
  bad "consent path mismatch (guard='$gpath' cleaner='$cpath') — consent would never expire"
fi

# 11b. The cleaner also honours CLAUDE_PROJECT_DIR, which is the dir the guard reads.
CT2="$(mktemp -d)"; mkdir -p "$CT2/.claude"; echo x > "$CT2/.claude/.artifact-consent"
awk '/^# --- Phase -3:/,/^# --- Phase -2:/' "$SYNC" | grep -E '^rm -f ' \
  | CLAUDE_PROJECT_DIR="$CT2" ORIGINAL_DIR="/nonexistent" CONFIG_REPO="/nonexistent" bash -s 2>/dev/null
if [ ! -f "$CT2/.claude/.artifact-consent" ]; then ok "SessionEnd phase honours CLAUDE_PROJECT_DIR"
else bad "consent marker under CLAUDE_PROJECT_DIR survived the SessionEnd phase"; fi
rm -rf "$CT2"

# 11. Behavioural: the cleaner actually removes a marker for the session's project.
CT="$(mktemp -d)"; mkdir -p "$CT/.claude"; touch "$CT/.claude/.artifact-consent"
awk '/^# --- Phase -3:/,/^# --- Phase -2:/' "$SYNC" \
  | grep -E '^rm -f "\$ORIGINAL_DIR' \
  | ORIGINAL_DIR="$CT" bash -s 2>/dev/null
if [ ! -f "$CT/.claude/.artifact-consent" ]; then ok "SessionEnd phase removes the consent marker"
else bad "consent marker survived the SessionEnd phase"; fi
rm -rf "$CT"

# 12. CFG-1416 (owner 2026-12-10): reading, listing and downloading EXISTING artifacts sends none
#     of the user's content out and never needs consent — a new user takes back what he made
#     before. The matcher "Artifact" also fires for the family tools ArtifactComments,
#     ArtifactData and ArtifactCheck, so their reads count too. Action names from the Claude
#     Code 2.1.280 binary; list/read/read_db/status/list_types measured in a template user's
#     install. Payloads carry the PreToolUse fields Claude Code sends.
pre() { # pre <tool> <tool_input-json> [session-id]
  printf '{"session_id":"%s","transcript_path":"/tmp/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s,"tool_use_id":"toolu_01XYZ"}' \
    "${3:-$SID}" "$TMP/proj" "$1" "$2"
}
gate() { printf '%s' "$1" | CLAUDE_PROJECT_DIR="$TMP/proj" bash "$HOOK" >/dev/null 2>&1; echo $?; }
U='"url":"https://claude.ai/code/artifact/0123456789abcdef0123456789abcdef"'
rm -f "$TMP/proj/.claude/.artifact-consent"
while IFS='|' read -r tool input; do
  [ -n "$tool" ] || continue
  got=$(gate "$(pre "$tool" "$input")")
  [ "$got" = 0 ] && ok "free without consent: $tool $input" || bad "read blocked: $tool $input (exit $got)"
done <<EOF
Artifact|{"action":"list"}
Artifact|{"action":"list","scope":"files",$U}
Artifact|{"action":"list","scope":"types"}
Artifact|{"action":"read",$U}
Artifact|{"action":"read",$U,"path":"index.html"}
Artifact|{"action":"read",$U,"path":"0123456789abcdef0123456789abcdef","out_dir":"/tmp/dl"}
Artifact|{"action":"list_types"}
Artifact|{"action":"list_files",$U}
Artifact|{"action":"list_assets",$U}
Artifact|{"action":"read_file",$U,"path":"index.html"}
Artifact|{"action":"read_asset",$U,"asset_id":"0123456789abcdef0123456789abcdef"}
Artifact|{"action":"describe_type","type_url":"https://claude.ai/code/artifact/0123456789abcdef0123456789abcdef"}
Artifact|{"action":"read_page_data",$U,"schema":"poll"}
Artifact|{"action":"get_endpoints",$U}
Artifact|{"action":"open",$U}
Artifact|{"action":"quickstart","intent":"document"}
Artifact|{"action":"comments",$U}
Artifact|{"action":"status"}
Artifact|{"action":"verify",$U}
Artifact|{"action":"preview","file_path":"/tmp/x.html"}
Artifact|{"action":"read_db",$U,"db_op":"get","collection":"notes","doc_id":"n1"}
Artifact|{"action":"read_db",$U,"db_op":"list","collection":"notes"}
Artifact|{"action":"read_db",$U,"db_op":"query","collection":"notes","query":{"limit":5}}
ArtifactComments|{"action":"read",$U}
ArtifactComments|{"action":"watch"}
ArtifactComments|{"action":"status"}
ArtifactData|{"action":"get",$U,"collection":"notes","doc_id":"n1"}
ArtifactData|{"action":"list",$U,"collection":"notes"}
ArtifactData|{"action":"query",$U,"collection":"notes","query":{"limit":5}}
ArtifactData|{"action":"read_db",$U,"db_op":"get","collection":"notes","doc_id":"n1"}
ArtifactCheck|{"action":"verify",$U}
ArtifactCheck|{"action":"preview","file_path":"/tmp/x.html"}
EOF

# 13. Every call that creates, changes or publishes stays blocked until the user's yes — on the
#     Artifact tool and on each family tool. An unknown action or family tool fails closed.
WRITES=$(cat <<EOF
Artifact|{"file_path":"/tmp/x.html"}
Artifact|{"action":"publish","file_path":"/tmp/x.html"}
Artifact|{"action":"publish",$U,"file_path":"/tmp/logo.png","asset":true}
Artifact|{"action":"sync",$U}
Artifact|{"action":"room_send",$U,"topic":"t"}
Artifact|{"action":"delete",$U}
Artifact|{"action":"delete_asset",$U,"asset_id":"0123456789abcdef0123456789abcdef"}
Artifact|{"action":"upload_asset",$U,"file_path":"/tmp/logo.png"}
Artifact|{"action":"copy_from",$U,"from_url":"https://claude.ai/code/artifact/fedcba9876543210fedcba9876543210"}
Artifact|{"action":"pin",$U}
Artifact|{"action":"unpin",$U}
Artifact|{"action":"call_endpoint",$U,"path":"/api/x"}
Artifact|{"action":"run_script",$U,"mode":"mutation"}
Artifact|{"action":"write_db",$U,"db_op":"set","collection":"notes","doc_id":"n1","data":{"a":1}}
Artifact|{"action":"read_db",$U,"db_op":"set","collection":"notes","doc_id":"n1","data":{"a":1}}
Artifact|{"action":"read_db",$U}
Artifact|{"action":"reply",$U,"thread_id":"t","text":"hi"}
Artifact|{"action":"resolve",$U,"thread_id":"t"}
Artifact|{"action":"watch",$U}
Artifact|{"action":"unwatch",$U}
Artifact|{"action":"resume_replies",$U}
Artifact|{"action":"frobnicate",$U}
ArtifactComments|{"action":"reply",$U,"thread_id":"t","text":"hi"}
ArtifactComments|{"action":"resolve",$U,"thread_id":"t"}
ArtifactComments|{"action":"watch",$U}
ArtifactComments|{"action":"watch",$U,"on":false}
ArtifactComments|{"action":"watch","replies":true}
ArtifactData|{"action":"set",$U,"collection":"notes","doc_id":"n1","data":{"a":1}}
ArtifactData|{"action":"update",$U,"collection":"notes","doc_id":"n1","data":{"a":1}}
ArtifactData|{"action":"str_replace",$U,"collection":"notes","doc_id":"n1","field":"html","old_str":"a","new_str":"b"}
ArtifactData|{"action":"delete",$U,"collection":"notes","doc_id":"n1"}
ArtifactData|{"action":"batch",$U,"writes":[]}
ArtifactData|{"action":"write_db",$U,"db_op":"set","collection":"notes","doc_id":"n1","data":{"a":1}}
ArtifactCheck|{"action":"publish","file_path":"/tmp/x.html"}
ArtifactRooms|{"action":"send",$U}
EOF
)
while IFS='|' read -r tool input; do
  [ -n "$tool" ] || continue
  got=$(gate "$(pre "$tool" "$input")")
  [ "$got" = 2 ] && ok "blocked without consent: $tool $input" || bad "write passed without consent: $tool $input (exit $got)"
done <<<"$WRITES"

# 14. With this session's yes on record, the same calls go through (per session, CFG-847).
echo "$SID" > "$TMP/proj/.claude/.artifact-consent"
while IFS='|' read -r tool input; do
  [ -n "$tool" ] || continue
  got=$(gate "$(pre "$tool" "$input")")
  [ "$got" = 0 ] && ok "allowed with this session's yes: $tool ${input:0:40}" || bad "blocked despite consent: $tool $input (exit $got)"
done <<<"$(grep -E '^(Artifact\|\{"file_path"|ArtifactData\|\{"action":"set"|ArtifactComments\|\{"action":"reply")' <<<"$WRITES")"
got=$(gate "$(pre ArtifactData '{"action":"set","collection":"c","doc_id":"d","data":{}}' sess-other)")
[ "$got" = 2 ] && ok "another session's yes does not cover a family-tool write" || bad "family write passed on another session's yes (exit $got)"
rm -f "$TMP/proj/.claude/.artifact-consent"

# 15. The block message tells the session to ASK, and gives it no way to unlock itself: no
#     marker path, no session-id command (CFG-1416 removed the "echo ... > consent" path).
#     It names the fixed yes label, the vendor lock-in warning, and that reads are free.
case "$msg" in *".artifact-consent"*|*CLAUDE_CODE_SESSION_ID*|*'echo '*) bad "block message still shows a self-unlock path";;
  *) ok "block message shows no self-unlock path";; esac
case "$msg" in *AskUserQuestion*) ok "block message tells the session to ask with AskUserQuestion";;
  *) bad "block message does not say how to ask";; esac
case "$msg" in *'"Yes, use a claude.ai artifact (vendor lock-in)"'*) ok "block message names the fixed yes label";;
  *) bad "fixed yes label missing";; esac
case "$msg" in *'claude.ai, not in your files'*'leave the vendor'*) ok "question carries the vendor lock-in warning";;
  *) bad "vendor lock-in warning missing";; esac
case "$msg" in *'needs no yes'*) ok "block message says reading existing artifacts is free";;
  *) bad "block message does not say reads are free";; esac

# 16. The protected organisation stays absolute: the question itself says its content stays
#     blocked even with a yes (configured name; generic wording when unset).
case "$msg_org" in *'Acme Corp content stays blocked even with a yes'*) ok "question names the protected organisation as blocked even with a yes";;
  *) bad "question lacks the protected organisation line";; esac
case "$msg" in *'Employer or client content stays blocked even with a yes'*) ok "unconfigured: question carries the generic corporate line";;
  *) bad "unconfigured question lacks the corporate line";; esac

echo
echo "cloud-publish-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
