#!/usr/bin/env bash
# lib-afd-ask.sh — how a waiting AskUserQuestion relay picks its Telegram answer (CFG-779).
#
# A tagged line for this project, or one the user redirected here, sits in the project's own
# queue and is the answer. An untagged line sits in the pool (lib-afd-pool.sh) and is CLAIMED first:
#   tier 0  a Telegram reply to the question itself (reply_to == Q): taken, no ask-back
#   tier 1  the text maps as afd_ask_map maps it: for a single question any text; for several, one valid
#           pick (option number, label, multiSelect "1,3") per question after an optional own "#Q" (CFG-1608): claim
#   tier 2  any newer line, once it has sat in the pool for AFD_ASK_GRACE s (default 20): claim
# A line with no text after its @tag is never a candidate. A claimed line is taken at once when
# no other relay waits; otherwise the relay asks "[proj] was #M for me? y / n / @project alone"
# (--type info, so a Telegram d cannot hit it, CFG-771c) and the marker becomes
# "<pid> Q claimed M C". The verdict (lib-afd-scan.sh) is a pooled line that explicitly answers
# the ask-back — a Telegram reply to C, or one naming #C or #M — read by its first token
# (yes-word, no-word, @project; anything else leaves the line alone), or, only while no OTHER
# ask-back is open, a newer bare verdict: strictly a sole y/n token or a sole @tag (decided
# 2026-10-25, "require a target": with another ask-back open the text says
# "y #M / n #M / @project #M", a bare y is nobody's and earns one nudge). y takes M and confirms
# "[proj] working on #M"; n releases M marked rejected by proj; a project re-files M into that
# queue flagged redirected (taken there without another ask-back). Lines another live relay
# claimed, or reads as its verdict, are left alone. 2026-10-24: one project took #472/#484.
# CFG-1782 (MG Q-CFG-1782 2026-12-31 "Strict binding"): the `single` take below is now guarded on the SERVER
# (afd/server/fleet.js openQuestions): an untagged free-text line reaches a machine only while exactly ONE question
# is open fleet-wide — a relay waiting on any machine, or a question a machine reported timed out and unanswered
# within the hour — so it is that one question's answer; with several open the server delivers it to nobody and
# tells the user once to Reply or prefix #id/@tag. The local ask-back stays as the fallback for a dormant or older
# server, where every row still reaches every machine. 2026-12-26: one project's session took another project's answer as `single`.
#
# Sourced by afd-relay.sh, whose globals it reads: ME, NOTIF_ID (Q), INPUT, MARKER, AFD_CLI, ASK_SID.
# Keeps ASK_M / ASK_C (the pending claim and ask-back) and sets ANSWER, ANSWER_ID,
# ANSWER_HOW (tagged | redirected | forwarded | rerouted | reply_to | single | confirmed; console when the
# line was typed at the session's console or sent by AFOS, lib-afd-console.sh, CFG-1363) and, for a
# forwarded or rerouted answer (CFG-1039), ANSWER_NOTE (where it came from) and ANSWER_FROM.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_ASK_LOADED:-}" == "true" ]] && return 0
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-msg.sh" || return 1
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-scan.sh" || return 1   # the pool scan
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-forward.sh" || return 1   # afd_answer_meta (CFG-1039)
_LIB_AFD_ASK_LOADED="true"

# afd_ask_map <hook input json> <answer> [note] [via] [context] — CFG-773: the allow decision with
# updatedInput.answers, so CC shows the user's answer instead of "PreToolUse hook error". A digit picks
# that option, a reply matching a label (any case) is that label, anything else is free text; with several
# questions the reply must be one VALID pick per question — an option number, a label (any case), or for a
# multiSelect question numbers joined by commas ("1,3") — after an optional leading "<Q>" / "#<Q>" naming this
# question (NOTIF_ID; CFG-1608: "I already answered" was mapped as three answers). Prints nothing and fails when
# unmappable.
# [note] (CFG-1039: who forwarded the answer, or why it was routed here) goes into the decision
# reason and, as additionalContext, to the model. [via] names where the answer came from in the reason
# ("via Telegram", the default, or "at the console", CFG-1363); [context], when given, is the
# additionalContext instead of the note's sentence. ASK_AFK=0 in the environment (afd-ask.sh holding a
# question for AFOS with AFK off, CFG-1395) drops the "(AFK)" label from the reason.
afd_ask_map() {
    printf '%s' "$1" | ANSWER="$2" NOTE="${3:-}" VIA="${4:-}" CTX="${5:-}" QID="${NOTIF_ID:-}" _python3 -I -c '
import json, os, sys
t = json.load(sys.stdin).get("tool_input", {})
qs, a = t.get("questions") or [], os.environ["ANSWER"].strip()
via, ctx = os.environ.get("VIA") or "via Telegram", os.environ.get("CTX", "")
afk = " (AFK)" if os.environ.get("ASK_AFK", "1") != "0" else ""
def pick(q, tok, strict=False):
    opts = [o.get("label", "") for o in q.get("options") or []]
    if tok.isdigit() and 1 <= int(tok) <= len(opts):
        return opts[int(tok) - 1]
    for o in opts:
        if o.lower() == tok.lower():
            return o
    ns = [p for p in tok.split(",") if p]   # a multiSelect question: "1,3" ticks options 1 and 3
    if q.get("multiSelect") and ns and all(p.isdigit() and 1 <= int(p) <= len(opts) for p in ns):
        return ", ".join(opts[n - 1] for n in sorted({int(p) for p in ns}))
    return None if strict else tok
if not qs or not a:
    sys.exit(1)
if len(qs) == 1:
    answers = {qs[0]["question"]: pick(qs[0], a)}
else:
    toks, qid = a.split(), os.environ.get("QID", "")
    if qid and len(toks) == len(qs) + 1 and toks[0].lstrip("#").rstrip(":,.)") == qid:
        toks = toks[1:]   # CFG-1608: "3071 1 3 1" / "#3071 1 3 1" names this question first
    if len(toks) != len(qs):
        sys.exit(1)
    answers = {q["question"]: pick(q, tok, True) for q, tok in zip(qs, toks)}
    if None in answers.values():
        sys.exit(1)       # CFG-1608: "I already answered" is three words, not three picks
out, note = dict(t, answers=answers), os.environ.get("NOTE", "")
hso = {"hookEventName": "PreToolUse", "permissionDecision": "allow",
       "permissionDecisionReason": "Answered %s%s" % (via, afk) + (", " + note if note else ""),
       "updatedInput": out}
if ctx: hso["additionalContext"] = ctx
elif note: hso["additionalContext"] = "The Telegram answer to this question was " + note + "."
print(json.dumps({"hookSpecificOutput": hso}))' 2>/dev/null
}

# afd_ask_question_text <hook input json> — the question(s) with numbered options, as the Telegram message shows them:
# per question a "Question ID: <header>" line first (CFG-1784: the user names a question by that ID, and a late answer
# is bound against this exact text on the server — lib-afd-late-bind.sh afd_ask_render is the one renderer). Current CC
# schema is tool_input.questions[]; the old single 'question' field is the fallback.
afd_ask_question_text() {
    declare -F afd_ask_render >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-late-bind.sh" 2>/dev/null
    if declare -F afd_ask_render >/dev/null; then afd_ask_render "$1"; return; fi
    printf '%s' "$1" | _python3 -I -c '
import json, sys
t = json.load(sys.stdin).get("tool_input", {})
out = []
for q in t.get("questions") or []:
    h = str(q.get("header") or "").strip()
    if h: out.append("Question ID: " + h)
    out.append(q.get("question", ""))
    for i, o in enumerate(q.get("options") or [], 1):
        out.append("  %d) %s" % (i, o.get("label", "")))
if not out and t.get("question"):
    out.append(t["question"])
print("\n".join(out))' 2>/dev/null
}

# afd_ask_timeout_text <question id> <project> <span> — TOLD, what the model hears after an unanswered wait:
# take a default and state it in one AFK_DEFAULT line (CFG-1034), or, in a LOOPING session, park the decision
# instead (CFG-1257: lib-loop.sh, lib-dnd.sh's text — the relay has sourced lib-dnd.sh).
afd_ask_timeout_text() {
    TOLD="No answer via Telegram within $3 (question #$1). Do not ask it again now: take your own default decision and keep working. State that decision in one line of your reply, exactly in this form: AFK_DEFAULT #$1: <your decision>. The user can bring the question back with re-ask on Telegram; a late answer then reaches you as a Telegram message."
    source "$(dirname "${BASH_SOURCE[0]}")/lib-loop.sh" 2>/dev/null && declare -F loop_active_here >/dev/null && loop_active_here \
        && declare -F dnd_timeout_park_text >/dev/null && { dnd_timeout_park_text "$1" "$2"; TOLD="$DND_TIMEOUT_TEXT"; }
    return 0
}

# _afd_ask_send <text> — "[ME] <text>" to Telegram as an info notification; prints its id.
_afd_ask_send() {
    local out
    out=$(timeout -k 2 15 "$AFD_CLI" notify all "[$ME] $1" --channel telegram --type info 2>&1) || true
    grep -oE '#[0-9]+' <<< "$out" | head -1 | tr -d '#'
}

# _afd_ask_mark [claimed M C] — rewrite the marker (atomically) while it is still this relay's.
_afd_ask_mark() {
    [[ "$(cut -d' ' -f1 "$MARKER" 2>/dev/null)" == "$$" ]] && afd_marker_write "$MARKER" "$$ $NOTIF_ID${1:+ $1}"
    return 0
}

# afd_ask_begin — once the question is sent: count its questions, no claim pending yet.
afd_ask_begin() {
    ASK_QN=$(printf '%s' "$INPUT" | _python3 -I -c 'import json,sys; print(len(json.load(sys.stdin).get("tool_input",{}).get("questions") or []) or 1)' 2>/dev/null || echo 1)
    # CFG-1608: each question's option labels and multiSelect flag, for the scan's tier-1 fit (lib-afd-scan.sh)
    ASK_OPTS=$(printf '%s' "$INPUT" | _python3 -I -c 'import json,sys; print(json.dumps([[[o.get("label","") for o in q.get("options") or []], bool(q.get("multiSelect"))] for q in json.load(sys.stdin).get("tool_input",{}).get("questions") or []]))' 2>/dev/null || echo "[]")
    ASK_M=""; ASK_C=""; ANSWER=""; ANSWER_ID=""; ANSWER_HOW=""; ANSWER_NOTE=""; ANSWER_FROM=""
}

# afd_ask_step — one wait-loop cycle after afd_route_messages: 0 with ANSWER set, else 1.
# While an ask-back is out, a reply to the question itself still wins (tier 0 is decided).
afd_ask_step() {
    _afd_ask_own_answer && return 0
    if [[ -z "$ASK_M" ]]; then _afd_ask_claim; else _afd_ask_direct_reply || _afd_ask_verdict; fi
}

# afd_ask_nap <take fn> — CFG-1814: the wait between two Telegram polls (AFD_AFK_POLL_INTERVAL s, default 5), slept in steps
# of AFD_ASK_POLL s (default 1) with <take fn> run after each, so the AFOS card's answer or a console line is taken within a
# step, not a whole interval (AFOS waits 5 s for the take). The Telegram poll itself keeps its interval. 0 when <take fn>
# took one; 1 when the interval is up, or at once when AFK went off or DND came on (the wait loop's own checks then run).
afd_ask_nap() {
    local iv st n i
    iv=$(_afd_ask_ms "${AFD_AFK_POLL_INTERVAL:-5}") || iv=5000
    st=$(_afd_ask_ms "${AFD_ASK_POLL:-1}") || st=1000
    (( st > 0 )) || st=1000
    n=$(( (iv + st - 1) / st )); (( n > 0 )) || n=1
    for (( i = 0; i < n; i++ )); do
        sleep "$(( st / 1000 )).$(printf '%03d' $(( st % 1000 )))"
        "$1" && return 0
        [[ -f "${AFK_MARKER:-$HOME/.afd-afk}" && ! -f "${DND_MARKER:-$HOME/.afd-dnd}" ]] || return 1
    done
    return 1
}
# _afd_ask_ms <seconds> — "5", "0.3", "1.25" in milliseconds; 1 for anything else.
_afd_ask_ms() {
    [[ "${1:-}" =~ ^([0-9]*)(\.([0-9]*))?$ ]] || return 1
    local f="${BASH_REMATCH[3]}000"
    echo $(( 10#${BASH_REMATCH[1]:-0} * 1000 + 10#${f:0:3} ))
}

_afd_ask_direct_reply() {
    local pick tier id npend
    pick=$(ONLY0=1 _afd_ask_scan candidate); [[ -n "$pick" ]] || return 1
    read -r tier id npend <<< "$pick"
    afd_claim "$id" "$ME" || return 1
    afd_release_claim "$ASK_M"; ASK_M=""; ASK_C=""; _afd_ask_mark
    _afd_ask_take_pooled "$id" reply_to
}

# The first line newer than the question in ME's own queue: tagged for ME, or redirected here.
# A line without text, a late answer to an older question, and a Telegram Reply to any other
# message without a leading @tag for ME are never taken (nor deleted): afd_queue_first_after
# skips them (2026-11-15; "@tag wins", Q-REPLY-TAG). A line forwarded or routed here for this
# question (CFG-1039) keeps where it came from, and "1154 2" answers #1154 with "2" (afd_answer_meta).
_afd_ask_own_answer() {
    local q line text how
    q="$(_afd_msg_dir)/$ME.jsonl"
    line=$(afd_queue_first_after "$q" "$NOTIF_ID" "$ME"); [[ -n "$line" ]] || return 1
    { IFS=$'\x1f' read -r how ANSWER_ID ANSWER_FROM ANSWER_NOTE; text=$(cat); } < <(afd_answer_meta "$line" "$NOTIF_ID")
    [[ -n "$text" && -n "$how" ]] || return 1
    ANSWER="$text"; ANSWER_HOW="$how"
    afd_queue_delete "$q" "$ANSWER_ID"
    [[ -n "$ASK_M" ]] && { afd_release_claim "$ASK_M"; ASK_M=""; ASK_C=""; }   # back to the pool
    return 0
}

# _afd_ask_take_pooled <id> <how> — the pooled line <id> becomes the answer. A line without
# text is released, not consumed (review MINOR 5).
_afd_ask_take_pooled() {
    local line text
    line=$(afd_queue_get "$(_afd_pool_file)" "$1"); text=$(afd_message_text "$line")
    afd_release_claim "$1"; ASK_M=""; ASK_C=""
    [[ -n "$text" ]] || return 1
    ANSWER_ID="$1"; ANSWER="$text"; ANSWER_HOW="$2"
    afd_queue_delete "$(_afd_pool_file)" "$1"
}

# Claim the best pool line; take it, or ask the user back when another relay is waiting too.
# With another ask-back already open it asks for the message number (decided 2026-10-25).
_afd_ask_claim() {
    local pick tier id npend others
    pick=$(_afd_ask_scan candidate); [[ -n "$pick" ]] || return 1
    read -r tier id npend <<< "$pick"
    afd_claim "$id" "$ME" || return 1
    others=$(_afd_live_waiters | grep -vx -- "$ME" | head -1) || true
    if [[ "$tier" == 0 ]]; then _afd_ask_take_pooled "$id" reply_to; return; fi
    if [[ -z "$others" ]]; then _afd_ask_take_pooled "$id" single; return; fi
    if (( npend > 0 )); then
        ASK_C=$(_afd_ask_send "was #$id for me? y #$id / n #$id / @project #$id (another session is asking too)")
    else
        ASK_C=$(_afd_ask_send "was #$id for me? y / n / @project alone")
    fi
    if [[ -z "$ASK_C" ]]; then
        afd_release_claim "$id"
        echo "Could not ask on Telegram whether #$id was meant for $ME; will retry." >&2
        return 1
    fi
    ASK_M="$id"; _afd_ask_mark "claimed $ASK_M $ASK_C"
    echo "Asked on Telegram whether #$ASK_M was meant for $ME (#$ASK_C); waiting for y / n / @project..." >&2
    return 1
}

# Act on the user's verdict about the claimed line: y takes it, n rejects it, a project gets
# it. A bare verdict that is nobody's because another ask-back is open stays in the pool and
# earns one nudge per asked-about message, naming the numbered form.
_afd_ask_verdict() {
    local v kind target id rc=1
    v=$(_afd_ask_scan verdict); [[ -n "$v" ]] || return 1
    read -r kind target id <<< "$v"
    if [[ "$kind" == nudge ]]; then
        [[ "${ASK_NUDGED:-}" == "$ASK_M" ]] && return 1
        ASK_NUDGED="$ASK_M"
        _afd_ask_send "two sessions are asking - reply y #$ASK_M / n #$ASK_M" >/dev/null
        return 1
    fi
    afd_queue_delete "$(_afd_pool_file)" "$id"
    case "$kind" in
        yes) echo "Telegram: #$ASK_M is for $ME." >&2; _afd_ask_take_pooled "$ASK_M" confirmed && rc=0 ;;
        no)  echo "Telegram: #$ASK_M was not for $ME; waiting on." >&2
             afd_pool_reject "$ASK_M" "$ME"; afd_release_claim "$ASK_M" ;;
        redirect) echo "Telegram: #$ASK_M is for $target; re-filed there." >&2
             afd_pool_redirect "$ASK_M" "$target"; afd_release_claim "$ASK_M" ;;
    esac
    ASK_M=""; ASK_C=""; _afd_ask_mark
    return $rc
}

# afd_ask_confirm — design point 2 (decided 2026-10-25): after a confirmed or redirected
# answer, tell Telegram this session is working again. A forwarded or rerouted answer (CFG-1039)
# names the question and the message taken, so the user sees which session took it.
afd_ask_confirm() {
    case "$ANSWER_HOW" in
        confirmed|redirected) _afd_ask_send "working on #$ANSWER_ID" >/dev/null ;;
        forwarded|rerouted) _afd_ask_send "working on #$NOTIF_ID: took your message #$ANSWER_ID as its answer${ANSWER_FROM:+ (forwarded by the $ANSWER_FROM session)}" >/dev/null ;;
    esac
    return 0
}

# afd_ask_cleanup — EXIT trap: drop the marker while it is still ours, every claim we hold, and the console
# slot of this session's question (lib-afd-console.sh, CFG-1363).
afd_ask_cleanup() {
    [[ "$(cut -d' ' -f1 "$MARKER" 2>/dev/null)" == "$$" ]] && rm -f "$MARKER"
    afd_release_claims_of "$$"
    declare -F afd_console_close >/dev/null && afd_console_close "${ASK_SID:-}"
    return 0
}
