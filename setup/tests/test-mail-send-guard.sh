#!/usr/bin/env bash
# Tests for global/hooks/mail-send-guard.sh (PreToolUse) and global/hooks/mail-send-approval-record.sh
# (PostToolUse on AskUserQuestion) — CFG-1434.
#
# The owner 2026-12-10, after a session mailed a contact in his name on "positive answer NOW" before he
# had a chance to see the draft. The rule (communication-policy.md § Email Drafting): no mail leaves on his behalf
# before he approved its exact text in an AskUserQuestion; an order to answer, even "NOW", is an order to
# draft. The guard denies every send unless the user picked an option whose label starts with "Send" in
# an AskUserQuestion of THIS session whose question text names every recipient address, at most 30
# minutes ago; one yes allows one send. Drafts stay free.
#
# PostToolUse payloads have the shape Claude Code 2.1.280 sends (as test-artifact-consent-record.sh):
# session_id, transcript_path, cwd, permission_mode, hook_event_name, tool_name, tool_input,
# tool_response (the tool's result data: questions, answers, optional annotations / afkTimeoutMs /
# followUp), tool_use_id, duration_ms.
#
# The AFOS / Telegram / console paths (afd-ask.sh): the answer goes back as PreToolUse `allow` +
# `updatedInput.answers`; Claude Code then runs the tool with the updated input and calls PostToolUse
# with tool_input = that input and tool_response = the tool's result data (binary 2.1.280:
# `svn(c,g,y,s.message.id,v,A.data,…)` with `v = z.decision.updatedInput ?? z.input`). Measured
# 2026-12-10: every AskUserQuestion answered in AFOS in the transcripts (14 calls, 2026-12-09/10) has a
# result `{questions, answers}`. Test 19 drives the real afd-ask.sh hold to that point.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GUARD="$REPO/global/hooks/mail-send-guard.sh"
REC="$REPO/global/hooks/mail-send-approval-record.sh"
ASKHOOK="$REPO/global/hooks/afd-ask.sh"
SETTINGS="$REPO/setup/config/settings.json"
POLICY="$REPO/global/reference/communication-policy.md"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "== mail-send-guard + mail-send-approval-record (CFG-1434) =="
for f in "$GUARD" "$REC"; do
  if [ ! -f "$f" ]; then
    echo "  FAIL: hook not found at $f"
    echo; echo "mail-send-guard: 0 passed, 1 failed"; exit 1
  fi
done

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_STATE_HOME AFD_ASK_HOLD AFD_MSG_DIR
STORE="$HOME/.local/state/mail-send-guard"
P="$TMP/proj"; mkdir -p "$P/.claude"
SID="sess-a-$$"
TO="alex.example@uni-example.edu"
SEND="Send it as shown"
EDIT="Change it first"
Q="Send this mail? To: $TO | Subject: Your proposal | Body: Dear Alex, yes, gladly. Best, Sam"

# A PostToolUse payload for AskUserQuestion. ask_payload <answers-json> [extra-response-json] [sid] [questions-json]
QS='[{"question":"'"$Q"'","header":"Mail","options":[{"label":"'"$SEND"'","description":"Sends exactly this text"},{"label":"'"$EDIT"'","description":"Back to the draft"}],"multiSelect":false}]'
ask_payload() {
  local answers="$1" extra="${2:-}" sid="${3-$SID}" qs="${4:-$QS}"
  local sidf=""; [ -n "$sid" ] && sidf="\"session_id\":\"$sid\","
  printf '{%s"transcript_path":"%s/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":%s,"answers":%s},"tool_response":{"questions":%s,"answers":%s,"annotations":{}%s},"tool_use_id":"toolu_01ASK","duration_ms":5120}' \
    "$sidf" "$TMP" "$P" "$qs" "$answers" "$qs" "$answers" "$extra"
}
record() { printf '%s' "$1" | CLAUDE_PROJECT_DIR="$P" bash "$REC" >/dev/null 2>&1; echo $?; }
yes_to() { record "$(ask_payload "{\"$Q\":\"$SEND\"}" "" "${1:-$SID}")" >/dev/null; }

# A PreToolUse payload. send_payload <tool> <tool-input-json> [sid]
send_payload() {
  printf '{"session_id":"%s","transcript_path":"%s/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s,"tool_use_id":"toolu_01SND"}' \
    "${3:-$SID}" "$TMP" "$P" "$1" "$2"
}
# guard <tool> <tool-input-json> [sid] — sets RC and ERR
guard() {
  RC=0
  ERR=$(send_payload "$1" "$2" "${3:-$SID}" | CLAUDE_PROJECT_DIR="$P" bash "$GUARD" 2>&1 >/dev/null) || RC=$?
}
GW=mcp__google-workspace__send_gmail_message
MAIL='{"to":"'"$TO"'","subject":"Your proposal","body":"Dear Alex, yes, gladly. Best, Sam"}'
reset() { rm -rf "$STORE"; }

# 1. No approval: denied, with the way to get one.
reset; guard "$GW" "$MAIL"
if [ "$RC" = 2 ] && grep -q "BLOCKED: mail-send-guard" <<<"$ERR"; then ok "a send without approval is denied (exit $RC)"
else bad "a send without approval: exit $RC, stderr: $ERR"; fi
for want in AskUserQuestion '"Send"' "unchanged" "30 minutes" "draft"; do
  grep -qF -- "$want" <<<"$ERR" && ok "the deny message names: $want" || bad "the deny message lacks '$want': $ERR"
done
[ "$(grep -c . <<<"$ERR")" = 1 ] && ok "the deny message is one paragraph" || bad "deny message has $(grep -c . <<<"$ERR") lines"
grep -qE 'mail-send-guard/|\.jsonl|\.local/state' <<<"$ERR" && bad "the deny message reveals where approvals are stored" \
  || ok "the deny message does not say where approvals are stored"
grep -q "cannot see every recipient" <<<"$ERR" && bad "a plain send got the hidden-recipient message" || ok "a plain send gets the plain deny"
grep -qF "$TO" <<<"$ERR" && ok "the deny message names the recipient it needs a yes for" || bad "the deny message does not name $TO"

# 2. The user's "Send …" pick in a question naming the address approves one send.
reset; rc=$(record "$(ask_payload "{\"$Q\":\"$SEND\"}")")
[ "$rc" = 0 ] && ok "the recorder exits 0" || bad "the recorder exited $rc"
guard "$GW" "$MAIL"
[ "$RC" = 0 ] && ok "after the Send pick the send passes" || bad "after the Send pick still denied (exit $RC): $ERR"

# 3. One yes, one send: the approval is consumed.
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "a second send on the same yes is denied" || bad "a second send passed on one yes (exit $RC)"

# 4. Wrong address: denied, and the approval stays for the right one.
reset; yes_to
guard "$GW" '{"to":"someone.else@example.org","subject":"x","body":"y"}'
[ "$RC" = 2 ] && ok "a send to an address the question did not name is denied" || bad "wrong address passed (exit $RC)"
guard "$GW" "$MAIL"
[ "$RC" = 0 ] && ok "the denied wrong-address call did not use up the approval" || bad "approval lost to a denied call (exit $RC)"

# 5. Address match is case-insensitive and reads "Name <addr>".
reset; yes_to
guard "$GW" '{"to":"Alex Example <Alex.Example@Uni-Example.EDU>","subject":"x","body":"y"}'
[ "$RC" = 0 ] && ok "case and a display name do not matter" || bad "case/display-name form denied (exit $RC): $ERR"

# 6. At most 30 minutes old.
age_store() { python3 -I - "$STORE/$SID.jsonl" "$1" <<'PY'
import json, sys
p, secs = sys.argv[1], int(sys.argv[2])
rows = [json.loads(l) for l in open(p) if l.strip()]
for r in rows: r["at"] = r["at"] - secs
open(p, "w").write("".join(json.dumps(r) + "\n" for r in rows))
PY
}
reset; yes_to; age_store 1801
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "an approval older than 30 minutes is denied" || bad "an approval 30 min + 1 s old passed (exit $RC)"
reset; yes_to; age_store 1740
guard "$GW" "$MAIL"
[ "$RC" = 0 ] && ok "an approval 29 minutes old passes" || bad "an approval 29 min old was denied (exit $RC): $ERR"

# 7. Another session's approval does not count.
reset; yes_to "sess-other"
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "another session's yes does not approve this session's send" || bad "another session's yes was used (exit $RC)"

# 8. A question that auto-resolved while the user was away, or a request for another round, approves nothing.
reset; record "$(ask_payload "{\"$Q\":\"$SEND\"}" ',"afkTimeoutMs":60000')" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "an AFK auto-resolve (afkTimeoutMs) approves nothing" || bad "afkTimeoutMs answer approved a send"
reset; record "$(ask_payload "{\"$Q\":\"$SEND\"}" ',"followUp":true')" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "a followUp round approves nothing" || bad "followUp answer approved a send"

# 9. Only an offered option whose label starts with the word "Send" approves.
QW='[{"question":"'"$Q"'","header":"Mail","options":[{"label":"'"$SEND"'","description":"s"},{"label":"Sending later","description":"l"},{"label":"Sender check first","description":"c"},{"label":"'"$EDIT"'","description":"e"}],"multiSelect":false}]'
for ans in "$EDIT" "Sending later" "Sender check first" "send it as shown" " $SEND" "$SEND."; do
  reset; record "$(ask_payload "{\"$Q\":\"$ans\"}" "" "$SID" "$QW")" >/dev/null
  guard "$GW" "$MAIL"
  [ "$RC" = 2 ] && ok "answer '$ans' approves nothing" || bad "answer '$ans' approved a send"
done
reset
QX='[{"question":"Which tone? '"$TO"'","header":"Tone","options":[{"label":"Warm","description":"w"},{"label":"Dry","description":"d"}],"multiSelect":false}]'
record "$(ask_payload "{\"Which tone? $TO\":\"Send\"}" "" "$SID" "$QX")" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "'Send' typed into a question that never offered it approves nothing" || bad "typed 'Send' approved a send"
reset
J='{"session_id":"'"$SID"'","hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":'"$QS"',"answers":{"'"$Q"'":"'"$SEND"'"}},"tool_response":"User declined to answer questions","tool_use_id":"toolu_03"}'
record "$J" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "answers in tool_input alone approve nothing" || bad "tool_input answers approved a send"

# 10. The question text must name the address.
reset
QN='[{"question":"Send the mail to Alex as drafted?","header":"Mail","options":[{"label":"'"$SEND"'","description":"'"$TO"'"},{"label":"'"$EDIT"'","description":"d"}],"multiSelect":false}]'
record "$(ask_payload "{\"Send the mail to Alex as drafted?\":\"$SEND\"}" "" "$SID" "$QN")" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 2 ] && ok "a Send pick on a question that does not name the address approves nothing" || bad "approval without the address in the question text"

# 11. Drafts and every other tool stay free, approval or not.
reset
for t in mcp__google-workspace__draft_gmail_message mcp__claude_ai_Gmail__create_draft mcp__claude_ai_Gmail__update_draft \
         mcp__google-workspace__search_gmail_messages Bash; do
  guard "$t" "$MAIL"
  [ "$RC" = 0 ] && ok "$t passes without approval" || bad "$t blocked (exit $RC): $ERR"
done

# 12. Every send tool is guarded, and each takes the approval.
for t in mcp__google-workspace__send_gmail_message mcp__claude_ai_Gmail__send_message mcp__claude_ai_Gmail__reply mcp__claude_ai_Gmail__forward; do
  reset; guard "$t" '{"to":["'"$TO"'"],"subject":"x","body":"y","messageId":"m1"}'
  [ "$RC" = 2 ] && ok "$t is denied without approval" || bad "$t passed without approval (exit $RC)"
  yes_to; guard "$t" '{"to":["'"$TO"'"],"subject":"x","body":"y","messageId":"m1"}'
  [ "$RC" = 0 ] && ok "$t passes with approval" || bad "$t denied with approval (exit $RC): $ERR"
done

# 13. Every recipient (to, cc, bcc) must be named in the approved question.
reset; yes_to
guard "$GW" '{"to":"'"$TO"'","cc":"boss@example.org","subject":"x","body":"y"}'
[ "$RC" = 2 ] && ok "a cc the question did not name is denied" || bad "unnamed cc passed (exit $RC)"
reset
Q2="Send? To: $TO, Cc: boss@example.org, Bcc: archive@example.net | Subject: x | Body: y"
QS2='[{"question":"'"$Q2"'","header":"Mail","options":[{"label":"Send","description":"s"},{"label":"Stop","description":"t"}],"multiSelect":false}]'
record "$(ask_payload "{\"$Q2\":\"Send\"}" "" "$SID" "$QS2")" >/dev/null
guard mcp__claude_ai_Gmail__send_message '{"to":["'"$TO"'"],"cc":["Boss@Example.org"],"bcc":["archive@example.net"],"subject":"x","body":"y"}'
[ "$RC" = 0 ] && ok "to + cc + bcc all named: passes (bare label 'Send' counts)" || bad "fully named multi-recipient send denied (exit $RC): $ERR"

# 14. A send whose recipients are not all visible is denied even with an approval.
for inp in '{"messageId":"m1","body":"y"}' '{"draftId":"d1"}' '{"draftId":"d1","to":["'"$TO"'"]}' \
           '{"thread_id":"t1","reply_all":true,"to":"'"$TO"'","body":"y"}'; do
  reset; yes_to
  tool=mcp__claude_ai_Gmail__reply; [[ "$inp" == *draftId* ]] && tool=mcp__claude_ai_Gmail__send_message
  [[ "$inp" == *reply_all* ]] && tool="$GW"
  guard "$tool" "$inp"
  if [ "$RC" = 2 ] && grep -q "cannot see every recipient" <<<"$ERR"; then ok "hidden recipients ($inp) are denied"
  else bad "hidden recipients ($inp): exit $RC, $ERR"; fi
done
reset; yes_to
guard "$GW" '{"thread_id":"t1","reply_all":true,"to":"'"$TO"'","cc":"","body":"y"}'
[ "$RC" = 2 ] && ok "reply_all with an empty cc is still hidden" || bad "reply_all + empty cc passed"

# 15. Two parallel sends on one approval: exactly one passes.
reset; yes_to
for i in 1 2 3 4; do ( send_payload "$GW" "$MAIL" | CLAUDE_PROJECT_DIR="$P" bash "$GUARD" >/dev/null 2>&1; echo $? > "$TMP/par.$i" ) & done
wait
n=$(cat "$TMP"/par.* | grep -c '^0$')
[ "$n" = 1 ] && ok "four parallel sends on one yes: exactly one passes" || bad "four parallel sends on one yes: $n passed"

# 16. Two yeses, two sends.
reset; yes_to; yes_to
guard "$GW" "$MAIL"; r1=$RC; guard "$GW" "$MAIL"; r2=$RC; guard "$GW" "$MAIL"; r3=$RC
[ "$r1$r2$r3" = "002" ] && ok "two yeses allow two sends, not three" || bad "two yeses: exits $r1 $r2 $r3"

# 17. Fail closed; never break the turn.
reset; yes_to
RC=0; ERR=$(send_payload "$GW" "$MAIL" | PATH=/nonexistent CLAUDE_PROJECT_DIR="$P" /bin/bash "$GUARD" 2>&1 >/dev/null) || RC=$?
[ "$RC" = 2 ] && grep -q "fails closed" <<<"$ERR" && ok "guard without python3: denied (fails closed)" || bad "guard without python3: exit $RC, $ERR"
mkdir -p "$TMP/badpy"; printf '#!/bin/sh\nexit 1\n' > "$TMP/badpy/python3"; chmod +x "$TMP/badpy/python3"
RC=0; ERR=$(send_payload "$GW" "$MAIL" | PATH="$TMP/badpy:$PATH" CLAUDE_PROJECT_DIR="$P" bash "$GUARD" 2>&1 >/dev/null) || RC=$?
[ "$RC" = 2 ] && grep -q "fails closed" <<<"$ERR" && ok "guard with a failing python3: denied (fails closed)" || bad "guard with a failing python3: exit $RC, $ERR"
reset
rc=$(printf '%s' "$(ask_payload "{\"$Q\":\"$SEND\"}")" | PATH=/nonexistent CLAUDE_PROJECT_DIR="$P" /bin/bash "$REC" >/dev/null 2>&1; echo $?)
[ "$rc" = 0 ] && [ ! -d "$STORE" ] && ok "recorder without python3: exit 0, nothing recorded" || bad "recorder without python3: exit $rc"
for junk in "" "not json" "[]" '{"tool_name":"AskUserQuestion","tool_response":{"answers":[1,2]}}' \
            '{"tool_name":"AskUserQuestion","hook_event_name":"PostToolUse","session_id":"../../x","tool_response":{"questions":'"$QS"',"answers":{"'"$Q"'":"'"$SEND"'"}}}'; do
  rc=$(printf '%s' "$junk" | CLAUDE_PROJECT_DIR="$P" bash "$REC" >/dev/null 2>&1; echo $?)
  [ "$rc" = 0 ] && ok "recorder input '${junk:0:24}' exits 0" || bad "recorder input '${junk:0:24}' exited $rc"
done
[ -z "$(find "$TMP" -name '*.jsonl' -path '*x*' ! -path "$STORE/*" 2>/dev/null)" ] && ok "a session id with a path in it writes nothing outside the store" \
  || bad "a path-like session id escaped the store"
reset; RC=0; ERR=$(printf '%s' "garbage" | CLAUDE_PROJECT_DIR="$P" bash "$GUARD" 2>&1 >/dev/null) || RC=$?
[ "$RC" = 0 ] && ok "guard on unreadable input that is no send: exit 0" || bad "guard on garbage: exit $RC"

# 18. The store: owner-only, outside every project, and stale files of other sessions are pruned.
reset; yes_to
mode=$(stat -c %a "$STORE/$SID.jsonl" 2>/dev/null)
[ "$mode" = 600 ] && ok "the approval file is owner-only (mode $mode)" || bad "approval file mode '$mode'"
[ -z "$(ls -A "$P/.claude")" ] && ok "nothing is written into the project's .claude/" || bad "the project's .claude/ got: $(ls -A "$P/.claude")"
touch -d '2 days ago' "$STORE/$SID.jsonl"; cp "$STORE/$SID.jsonl" "$STORE/sess-stale.jsonl"; touch -d '2 days ago' "$STORE/sess-stale.jsonl"
yes_to "sess-new"
[ ! -e "$STORE/sess-stale.jsonl" ] && ok "another session's file older than a day is removed on the next record" || bad "stale session file kept"

# 19. The AFOS-held path: afd-ask.sh holds the question, the AFOS card picks "Send", the hook answers with
#     allow + updatedInput.answers; Claude Code runs the tool with that input and hands PostToolUse the
#     result {questions, answers} — the recorder takes it and the guard lets the send through.
reset
export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_ASK_HOLD=1 AFD_ASK_POLL=0.3 AFD_AFOS_HOLD=20
mkdir -p "$AFD_MSG_DIR/.ask"; touch "$AFD_MSG_DIR/.ask/.afos"
PRE=$(python3 -I - "$SID" "$P" "$QS" <<'PY'
import json, sys
sid, cwd, qs = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
print(json.dumps({"session_id": sid, "transcript_path": "/tmp/x/" + sid + ".jsonl", "cwd": cwd, "permission_mode": "auto",
                  "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_input": {"questions": qs},
                  "tool_use_id": "toolu_" + sid}))
PY
)
( source "$REPO/global/hooks/lib-afd-askslot.sh"; afd_askslot_printed "$SID" "$PRE" ) >/dev/null 2>&1 || true
( for _ in $(seq 1 60); do [ -f "$AFD_MSG_DIR/.ask/$SID.json" ] && break; sleep 0.2; done
  printf '%s\n' '{"kind":"answers","answers":[{"picks":[1],"text":""}],"via":"afos"}' > "$AFD_MSG_DIR/.ask/$SID.answer.tmp"
  mv -f "$AFD_MSG_DIR/.ask/$SID.answer.tmp" "$AFD_MSG_DIR/.ask/$SID.answer" ) &
AOUT=$(printf '%s' "$PRE" | AFD_RELAY_PARENT_PID=$$ timeout 60 bash "$ASKHOOK" 2>/dev/null); arc=$?
wait
# cc_post <PreToolUse hook stdout> — what Claude Code hands PostToolUse after that allow: the updated input, and the
# tool's result data {questions, answers} (the shape measured in the transcripts).
cc_post() { HOOKOUT="$1" python3 -I - "$SID" "$P" <<'PY'
import json, os, sys
h = json.loads(os.environ["HOOKOUT"])["hookSpecificOutput"]
assert h["permissionDecision"] == "allow"
inp = h["updatedInput"]
print(json.dumps({"session_id": sys.argv[1], "transcript_path": "/tmp/x/t.jsonl", "cwd": sys.argv[2], "permission_mode": "auto",
                  "hook_event_name": "PostToolUse", "tool_name": "AskUserQuestion", "tool_input": inp,
                  "tool_response": {"questions": inp["questions"], "answers": inp["answers"]},
                  "tool_use_id": "toolu_" + sys.argv[1], "duration_ms": 1500}))
PY
}
POST=$(cc_post "$AOUT" 2>/dev/null) || POST=""
if [ "$arc" = 0 ] && [ -n "$POST" ]; then ok "afd-ask.sh held the question and AFOS's pick came back as allow + updatedInput.answers"
else bad "AFOS hold did not answer (exit $arc, out: ${AOUT:0:200})"; fi
record "$POST" >/dev/null
guard "$GW" "$MAIL"
[ "$RC" = 0 ] && ok "a Send picked on the AFOS card approves the send" || bad "AFOS-answered Send did not approve (exit $RC): $ERR"
unset AFD_MSG_DIR AFD_ASK_HOLD AFD_ASK_POLL AFD_AFOS_HOLD

#     The Telegram (AFK) and console relays map a reply the same way (afd_ask_map): "1" or the label is the label.
reset
for reply in 1 "send it as shown"; do
  MAPPED=$( source "$REPO/global/hooks/lib-afd-ask.sh" 2>/dev/null; afd_ask_map "$PRE" "$reply" )
  POST=$(cc_post "$MAPPED" 2>/dev/null) || POST=""
  record "$POST" >/dev/null
  guard "$GW" "$MAIL"
  [ "$RC" = 0 ] && ok "a Telegram/console reply '$reply' mapped to the Send label approves the send" || bad "relay reply '$reply' did not approve (exit $RC)"
done

# 20. Registered where Claude Code calls them, through safe-run.sh.
reg=$(python3 -I - "$SETTINGS" <<'PY' 2>/dev/null
import json, re, sys
d = json.load(open(sys.argv[1]))
def hits(m, tool):
    if m in ("", "*"): return True
    if re.fullmatch(r"[A-Za-z0-9_|]+", m): return tool in m.split("|")
    return re.search(m, tool) is not None
def runs(event, hook, tool):
    for g in (d.get("hooks") or {}).get(event) or []:
        if hits(g.get("matcher") or "", tool):
            for h in g.get("hooks") or []:
                if re.fullmatch(r"bash ~/\.claude/hooks/safe-run\.sh " + re.escape(hook), h.get("command") or ""):
                    return True
    return False
sends = ["mcp__google-workspace__send_gmail_message", "mcp__claude_ai_Gmail__send_message",
         "mcp__claude_ai_Gmail__reply", "mcp__claude_ai_Gmail__forward"]
print("guard:" + ("yes" if all(runs("PreToolUse", "mail-send-guard.sh", t) for t in sends) else "no"))
print("rec:" + ("yes" if runs("PostToolUse", "mail-send-approval-record.sh", "AskUserQuestion") else "no"))
PY
)
grep -q "guard:yes" <<<"$reg" && ok "settings.json runs the guard on PreToolUse for all four send tools via safe-run.sh" \
  || bad "guard not registered on PreToolUse for every send tool via safe-run.sh ($reg)"
grep -q "rec:yes" <<<"$reg" && ok "settings.json runs the recorder on PostToolUse/AskUserQuestion via safe-run.sh" \
  || bad "recorder not registered on PostToolUse/AskUserQuestion via safe-run.sh ($reg)"

# 21. The rule names its guard.
grep -q "mail-send-guard.sh" "$POLICY" && ok "communication-policy.md names the guard" || bad "communication-policy.md does not name mail-send-guard.sh"

echo
echo "mail-send-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
