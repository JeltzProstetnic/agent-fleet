#!/usr/bin/env bash
# lib-afd-askslot.sh — a session's AskUserQuestion HELD for AFOS, as data (CFG-1395). The owner 2026-12-09, Q-ASK-CHANNEL: "while
# AFOS is running, sessions hand their questions to AFOS directly (your answer goes back as data, like Telegram answers),
# instead of AFOS pressing keys in the session's window." The hold is behind a switch, OFF by default (afd-ask.sh:
# ~/.config/afos/ask-hold, or AFD_ASK_HOLD=1 for tests), because a held question shows no picker and the session record
# most likely stays busy, so every reader of waiting questions (e.g. a voice assistant) must read the slot before it is switched on.
#
# Files, all under $AFD_MSG_DIR/.ask/ (default ~/.afd-msgs/.ask/), written atomically (temp file + rename):
#   .afos           heartbeat: the AFOS server touches it on every page poll and on GET /api/afos-alive (at most once a
#                   second), and REMOVES it on POST /api/afos-alive {"gone": true} — the page's pagehide beacon (CFG-1392).
#                   "AFOS is running" = the file exists and its mtime is younger than AFD_AFOS_WINDOW s (default 150: a
#                   visible page polls every 3-4 s, a HIDDEN page — minimized, another tab in front — polls nothing and
#                   heartbeats once a minute, Chrome's throttling floor, CFG-1392; 150 s = two missed minute beats). A closed
#                   page beacons gone, so the hook sees it within one poll; a stopped server stops the touches.
#   <sid>.json      the held question — {"pid": <hook pid>, "sid", "project", "cwd", "tool_use_id", "mode": "afos"|"afk",
#                   "q": <Telegram question id or ""> , "at", "tool_input": <the EXACT tool input: questions[] with every
#                   option, description, preview, header, multiSelect>}. Readers: the AFOS server (the card, where the answer
#                   goes), the statusline (the "?→AFOS" mark), remote-session.sh (a caretaker's answer verbs write the slot
#                   instead of typing). The holder pid tells a live hold from a dead hook's leftover (SIGKILL skips the trap).
#   <sid>.answer    the answer, written by AFOS, the driver or a test — {"kind": "answers", "answers": [{"picks": [1-based
#                   option numbers], "text": "<free text>"} per question], "via": "afos"} | {"kind": "decline"} |
#                   {"kind": "chat", "line": "<what he wants to say instead>"}. Taken (deleted) by the hook's wait loop.
# The hook maps answers as Claude Code's own picker does (read from the 2.1.280 binary): a single-select's text replaces its
# pick; a multiSelect joins its labels and text with ", "; a question with neither is ABSENT from the answers map (its own
# "(No answer provided)"); the answers go back as PreToolUse `allow` + `updatedInput.answers` (CFG-773). Decline and
# "Chat about this" are a `deny` whose reason is Claude Code's own wording for Esc / its "Chat about this" line.
#
# Sourced by afd-ask.sh; the statusline and remote-session read the files directly. Needs python3 for the mapping only.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_ASKSLOT_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_ASKSLOT_LOADED="true"

_afd_ask_dir() { echo "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask"; }

_afd_askslot_write() {   # <file> <content> — atomic
    local tmp; tmp="$(dirname "$1")/.$(basename "$1").tmp.$$"
    printf '%s\n' "$2" > "$tmp" 2>/dev/null && mv -f "$tmp" "$1" 2>/dev/null
}

# afd_afos_alive — 0 while the heartbeat exists (no pagehide beacon removed it) and an AFOS page polled or heartbeated
# its server within AFD_AFOS_WINDOW s (default 150, see the header). Pure bash.
afd_afos_alive() {
    local f mt now
    f="$(_afd_ask_dir)/.afos"
    [[ -f "$f" ]] || return 1
    mt=$(stat -c %Y "$f" 2>/dev/null) || mt=$(stat -f %m "$f" 2>/dev/null) || return 1
    now=$(date +%s)
    (( now - mt <= ${AFD_AFOS_WINDOW:-150} ))
}

# afd_askslot_open <sid> <hook input json> <project> <mode> [telegram question id] — publish the held question.
afd_askslot_open() {
    local d; d=$(_afd_ask_dir)
    [[ -n "${1:-}" ]] || return 1
    mkdir -p "$d" 2>/dev/null || return 1
    rm -f "$d/$1.answer"   # a dead hook's leftover is never this question's answer
    printf '%s' "$2" | SID="$1" PROJECT="${3:-}" MODE="${4:-afos}" QID="${5:-}" HOOKPID="$$" _python3 -c '
import json, os, sys, time
d = json.load(sys.stdin)
slot = {"pid": int(os.environ["HOOKPID"]), "sid": os.environ["SID"], "project": os.environ["PROJECT"], "cwd": d.get("cwd", ""),
        "tool_use_id": d.get("tool_use_id", ""), "mode": os.environ["MODE"], "q": os.environ["QID"], "at": int(time.time()),
        "tool_input": d.get("tool_input") or {}}
print(json.dumps(slot))' > "$d/.$1.json.tmp.$$" 2>/dev/null && mv -f "$d/.$1.json.tmp.$$" "$d/$1.json"
}

# afd_askslot_close <sid> — EXIT: drop the slot while it is still this hook's, and any untaken answer.
afd_askslot_close() {
    local s; s="$(_afd_ask_dir)/${1:-}.json"
    [[ -n "${1:-}" && -f "$s" ]] || return 0
    [[ "$(_afd_askslot_pid "$s")" == "$$" ]] && rm -f "$s" "${s%.json}.answer"
    return 0
}

_afd_askslot_pid() {   # <slot file> — its holder pid, pure bash (the file is one JSON line, "pid" first)
    local line=""; { read -r line < "$1" || [[ -n "$line" ]]; } 2>/dev/null || return 1   # a line without a newline counts too
    [[ "$line" =~ \"pid\":[[:space:]]*([0-9]+) ]] && echo "${BASH_REMATCH[1]}"
}

# afd_askslot_live <sid> — 0, printing the slot JSON, while the hook holding it is alive; a dead hook's slot and answer
# are removed here. Pure bash. For the statusline and remote-session.
afd_askslot_live() {
    local s pid; s="$(_afd_ask_dir)/${1:-}.json"
    [[ -n "${1:-}" && -f "$s" ]] || return 1
    pid=$(_afd_askslot_pid "$s")
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then cat "$s"; return 0; fi
    rm -f "$s" "${s%.json}.answer"
    return 1
}

# afd_askslot_take <sid> — the hook's wait loop: 0 with ASK_SLOT_ANSWER (the answer JSON) when one waits; the file is removed.
afd_askslot_take() {
    local a; a="$(_afd_ask_dir)/${1:-}.answer"
    [[ -n "${1:-}" && -f "$a" ]] || return 1
    ASK_SLOT_ANSWER=$(cat "$a" 2>/dev/null); rm -f "$a"
    [[ -n "$ASK_SLOT_ANSWER" ]]
}

# afd_askslot_output <hook input json> <answer json> — the hook's JSON decision for a slot answer: allow + updatedInput.answers
# for answers, deny + Claude Code's own wording for decline / chat. Prints nothing and fails (reason on stderr) when the
# answer does not fit the question.
afd_askslot_output() { printf '%s' "$1" | ANSWER="$2" _python3 -c "$_AFD_ASKSLOT_PY" output; }

# afd_askslot_summary <hook input json> <answer json> — one line for the record: "Q1 → label; Q2 → a, b" / "declined" / "chat: …".
afd_askslot_summary() { printf '%s' "$1" | ANSWER="$2" _python3 -c "$_AFD_ASKSLOT_PY" summary 2>/dev/null; }

# afd_askslot_kind <answer json> — answers | decline | chat (empty when unreadable). Pure bash.
afd_askslot_kind() { [[ "$1" =~ \"kind\":[[:space:]]*\"(answers|decline|chat)\" ]] && echo "${BASH_REMATCH[1]}"; }

# Claude Code 2.1.280's own result texts (bin/claude.exe): an Esc on the picker, and its "Chat about this" line.
_AFD_ASKSLOT_PY='
import json, os, sys
mode = sys.argv[1]
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
qs = t.get("questions") or []
try:
    a = json.loads(os.environ.get("ANSWER") or "{}")
except ValueError:
    a = {}
kind = a.get("kind")
ESC = ("The user doesn'"'"'t want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string "
       "was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed.")
CLARIFY = ("The user wants to clarify these questions.\n    This means they may have additional information, context or questions for you.\n"
           "    Take their response into account and then reformulate the questions if appropriate.\n")

def asked():
    return "\n".join("- \"%s\"\n  (No answer provided)" % q.get("question", "") for q in qs)

def mapped():
    answers = a.get("answers")
    if not isinstance(answers, list) or len(answers) != len(qs):
        raise ValueError("every question needs an answer or a blank: %d asked, %d given" % (len(qs), len(answers) if isinstance(answers, list) else 0))
    out = {}
    for i, (q, ans) in enumerate(zip(qs, answers), 1):
        opts = [o.get("label", "") for o in (q.get("options") or []) if isinstance(o, dict)]
        ans = ans if isinstance(ans, dict) else {}
        picks = sorted({int(p) for p in (ans.get("picks") or []) if str(p).isdigit()})
        text = str(ans.get("text") or "").strip()   # free text as he wrote it (no length limit, no leading-digit rule: nothing is typed)
        if any(p < 1 or p > len(opts) for p in picks):
            raise ValueError("question %d: a pick is not one of its %d options" % (i, len(opts)))
        if q.get("multiSelect"):
            parts = [opts[p - 1] for p in picks] + ([text] if text else [])
            if parts:
                out[q.get("question", "")] = ", ".join(parts)
        else:
            if len(picks) > 1:
                raise ValueError("question %d takes one pick" % i)
            if text:
                out[q.get("question", "")] = text
            elif picks:
                out[q.get("question", "")] = opts[picks[0] - 1]
    if not out:
        raise ValueError("no question was answered — decline is the way to answer none")
    return out

def emit(hso):
    print(json.dumps({"hookSpecificOutput": dict(hookEventName="PreToolUse", **hso)}))

if mode == "output":
    if kind == "answers":
        try:
            answers = mapped()
        except ValueError as e:
            print("AFOS answer dropped: %s" % e, file=sys.stderr); sys.exit(1)
        emit({"permissionDecision": "allow", "permissionDecisionReason": "Answered in AFOS", "updatedInput": dict(t, answers=answers),
              "additionalContext": "The user answered this question in AFOS (the agentic OS shell), not in this terminal; the tool result carries the answers. "
                                   "If a lone option number or a short line reaches you as a mid-turn message right after this, it was his answer to the same question typed at the console a moment too late — do not act on it twice."})
    elif kind == "decline":
        emit({"permissionDecision": "deny", "permissionDecisionReason": "The user declined to answer (Decline in AFOS). " + ESC})
    elif kind == "chat":
        line = " ".join(str(a.get("line") or "").split())
        reason = "The user chose Chat about this in AFOS. " + CLARIFY
        if line:
            reason += "    They wrote: \"%s\"\n\n    Questions asked:\n%s" % (line, asked())
        else:
            reason += "    Start by asking them what they would like to clarify.\n\n    Questions asked:\n%s" % asked()
        emit({"permissionDecision": "deny", "permissionDecisionReason": reason})
    else:
        print("AFOS answer dropped: unknown kind %r" % kind, file=sys.stderr); sys.exit(1)
elif mode == "summary":
    if kind == "decline":
        print("declined")
    elif kind == "chat":
        print("chat: " + " ".join(str(a.get("line") or "").split()))
    else:
        try:
            m = mapped()
        except ValueError as e:
            print("unmappable: %s" % e); sys.exit(0)
        print("; ".join("%s → %s" % (q.get("question", "")[:60], m[q.get("question", "")]) for q in qs if q.get("question", "") in m) if len(qs) > 1
              else next(iter(m.values())))
'
