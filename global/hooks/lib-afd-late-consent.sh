#!/usr/bin/env bash
# lib-afd-late-consent.sh — a late Telegram answer is recorded in the consent record (CFG-1688; the owner 2026-12-22
# 18:22: "answers that are uniquely addressed by questions message Id must be accepted no matter the timeout.").
#
# A Telegram question that timed out (or that a console/AFOS line closed unanswered) can still get its answer: a Reply to
# it, or a line leading with its number ("3318 1", "@cfg 3318 1"). lib-afd-asked.sh already routes that answer to the
# asking project, labelled late_answer_to — but the consent record never got it, so agent-launch-gate kept refusing what
# the owner had answered (3x on 2026-12-22). Now:
#   afd_late_save_input <q> <hook payload>    afd-ask.sh (through lib-afd-asked.sh afd_asked_save_input), right after the question went out: keeps the question's
#                                             tool_input + session_id as <consent dir>/asked-input/<q>.json (0600)
#   afd_late_consent <labelled json line>     lib-afd-asked.sh's late paths: records the answer like an answer in time —
#                                             one question + an option number in range → that option's label under the
#                                             question's own header and session; anything else verbatim with
#                                             answer_mapped false, so it unlocks no MG-OK (lib-agent-gate.sh). Source
#                                             "telegram-late", ref "#<q> m<message id>". Nothing without the saved input.
#   Never recorded: a late answer when the record already holds a line for that header newer than the question (an
#   in-time re-ask, a newer round — review F2; this also keeps the FIRST late answer, a later correction must be given
#   to a new question). "<q> - <answer>" reads like "<q> <answer>".
# Every call is a no-op on any error: a late answer is still delivered as before.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

# The saved inputs live BESIDE the consent record (review F1): ~/.afd-msgs is writable by any agent, so a header planted
# there would be laundered through the owner's real late answer; the consent dir is locked against every tool write
# (CFG-1770, cfg-boundary-guard) — only hook processes write here.
_afd_late_consent_file() { echo "${FLEET_CONSENT_LOG:-$HOME/.local/state/fleet-consent/answers.jsonl}"; }
_afd_late_dir() { echo "$(dirname "$(_afd_late_consent_file)")/asked-input"; }

afd_late_save_input() {
    [[ "${1:-}" =~ ^[0-9]+$ ]] || return 0
    local d; d="$(_afd_late_dir)"
    ( umask 077; mkdir -p "$d" 2>/dev/null && printf '%s' "${2:-}" | _python3 -I -c '
import json, sys
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
if isinstance(t.get("questions"), list) and t["questions"]:
    json.dump({"session_id": d.get("session_id", ""), "tool_input": t}, open(sys.argv[1], "w"))' "$d/$1.json" ) 2>/dev/null
    [[ -f "$d/$1.json" ]] && chmod 600 "$d/$1.json" 2>/dev/null
    # review F5: inputs older than the record's 7 days go (numbered .json files of this dir only)
    find "$d" -maxdepth 1 -type f -name '[0-9]*.json' -mtime +7 -delete 2>/dev/null
    return 0
}

afd_late_consent() {
    local q f payload
    [[ "${1:-}" == *late_answer_to* ]] || return 0
    q=$(printf '%s' "$1" | _python3 -I -c 'import json,sys; print(int(json.load(sys.stdin).get("late_answer_to")))' 2>/dev/null) || return 0
    f="$(_afd_late_dir)/$q.json"; [[ -f "$f" ]] || return 0
    payload=$(printf '%s' "$1" | _python3 -I -c '
import json, re, sys
import datetime, os
line = json.load(sys.stdin); saved = json.load(open(sys.argv[1])); q = str(line["late_answer_to"])
asked_at = datetime.datetime.fromtimestamp(os.path.getmtime(sys.argv[1]))
qs = [x for x in (saved.get("tool_input") or {}).get("questions") or [] if isinstance(x, dict) and x.get("question")]
text = str(line.get("message", "")).strip()
m = re.match(r"(?:@(?![0-9]+(?=[\s:,]|$))[A-Za-z0-9_.-]+[\s:,]*)?[#@]?([0-9]+)[:,.)]?\s+(?:[-\u2013\u2014]\s*)?(.*)", text, re.S | re.A)
if m and m.group(1).lstrip("0") == q.lstrip("0"):
    text = m.group(2).strip()          # "<q> <answer>": the answer is what follows the question number
if not qs or not text:
    sys.exit(1)
# review F2: the record keeps the LAST line per header, so a late answer must never override one given after this
# question was asked (a re-ask in time, a later round under the same header): then nothing is recorded
heads = {str(x.get("header") or "").strip() for x in qs} - {""}
try:
    for l in open(sys.argv[2]):
        try:
            r = json.loads(l)
            if str(r.get("header", "")).strip() in heads and datetime.datetime.fromisoformat(str(r.get("time"))) > asked_at:
                sys.exit(1)
        except (ValueError, TypeError):
            continue
except OSError:
    pass
mapped, answers = False, {x["question"]: text for x in qs}
opts = qs[0].get("options") or []
if len(qs) == 1 and re.fullmatch(r"[0-9]+", text) and 1 <= int(text) <= len(opts) and isinstance(opts[int(text) - 1], dict):
    answers, mapped = {qs[0]["question"]: str(opts[int(text) - 1].get("label", ""))}, True
print(json.dumps({"tool_name": "AskUserQuestion", "session_id": saved.get("session_id", ""), "tool_input": saved["tool_input"],
                  "tool_response": {"questions": qs, "answers": answers}, "answer_mapped": mapped,
                  "answer_source": "telegram-late", "answer_ref": "#%s m%s" % (q, line.get("id", ""))}))' "$f" "$(_afd_late_consent_file)" 2>/dev/null) || return 0
    # shellcheck disable=SC1091
    declare -F agent_gate_py >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-agent-gate.sh" 2>/dev/null || return 0
    printf '%s' "$payload" | agent_gate_py record >/dev/null 2>&1
    return 0
}
