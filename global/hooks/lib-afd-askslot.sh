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
#   <sid>.answer    the answer, written by AFOS, the driver, the prompt hook (a console line, CFG-1406) or a test — {"kind":
#                   "answers", "answers": [{"picks": [1-based option numbers], "text": "<free text>"} per question], "via":
#                   "afos"|"driver"|"console"} | {"kind": "decline"} | {"kind": "chat", "line": "<what he wants to say
#                   instead>"}. Taken (deleted) by the hook's wait loop.
#   <sid>.partial   CFG-1406 (Q-1406-MULTI "One at a time"): the console's picks for the first questions of a round, one
#                   number line per question, until the last question's line turns them into <sid>.answer. Dropped with
#                   the slot, or when a line closes the round as chat.
#   .sent-back      CFG-1406 (Q-1406-PRINT "Hook-enforced print"): "<epoch> <sid> <hash>" per question sent back to its
#                   session to be printed first — a held question draws no picker, so the console must show it before the
#                   hold; the SAME question (hash of its texts, labels and multiSelect flags) from the same session within
#                   AFD_ASK_PRINT_WINDOW s (default 900) is never sent back twice, printed or not. Pruned on every write.
#                   (The transcript cannot tell whether the session printed it: measured 2026-12-09 in cfg transcript
#                   09144654, lines 373-377 — the asking message's own entries, text blocks included, are written only
#                   when its PreToolUse hook has exited, after a queue-operation stamped two minutes later. Re-measured
#                   2026-12-11, CFG-1438: 11 transcripts, 172 calls, 24 asking messages behind a later-stamped
#                   queue-operation, 3 of them sent back within 0.1 s; a print in the calling message: 11 sent back, 32
#                   held. So a print never spares the first call, and the status line says so: afd_askslot_hint.)
# The hook maps answers as Claude Code's own picker does (read from the 2.1.280 binary): a single-select's text replaces its
# pick; a multiSelect joins its labels and text with ", "; a question with neither is ABSENT from the answers map (its own
# "(No answer provided)"); the answers go back as PreToolUse `allow` + `updatedInput.answers` (CFG-773). Decline and
# "Chat about this" are a `deny` whose reason is Claude Code's own wording for Esc / its "Chat about this" line.
# A console line while the question is held (CFG-1406, Q-1406-CONSOLE "Number=answer, else chat", afd_askslot_console):
# an option number, or exactly a label (case and spacing aside), is that pick; on a multiSelect a line of only numbers
# separated by spaces or commas ticks those boxes (Q-1406-MULTISEL); in a round each number line answers the next
# unanswered question and the last one sends the round; ANY other line — a message, a number past the options, two
# numbers on a single-select — closes the question as "Chat about this" with the line carried, so it reaches the session
# as his message and nothing he types is ever lost or misused as an answer (three of his messages were, in the 2026-12-09
# live test). Free text as an "Other" answer is not taken at the console while held: the AFOS card has the field.
#
# Sourced by afd-ask.sh and (for a held question's console line) lib-afd-console.sh; the statusline and remote-session read
# the files directly. Needs python3 for the mapping, the console rule and the print memory's hash.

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
    rm -f "$d/$1.answer" "$d/$1.partial"   # a dead hook's leftover is never this question's answer, nor its first picks
    printf '%s' "$2" | SID="$1" PROJECT="${3:-}" MODE="${4:-afos}" QID="${5:-}" HOOKPID="$$" _python3 -I -c '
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
    [[ "$(_afd_askslot_pid "$s")" == "$$" ]] && rm -f "$s" "${s%.json}.answer" "${s%.json}.partial"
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
    rm -f "$s" "${s%.json}.answer" "${s%.json}.partial"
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
# answer does not fit the question. Reads ASK_AFK (0 drops the "(AFK)" label of a console answer, as afd_ask_map) and CTX
# (the additionalContext of a console answer, afd_console_context's text — CFG-1406) from the environment.
afd_askslot_output() { printf '%s' "$1" | ANSWER="$2" ASK_AFK="${ASK_AFK:-1}" CTX="${CTX:-}" _python3 -I -c "$_AFD_ASKSLOT_PY" output; }

# afd_askslot_summary <hook input json> <answer json> — one line for the record: "Q1 → label; Q2 → a, b" / "declined" / "chat: …".
afd_askslot_summary() { printf '%s' "$1" | ANSWER="$2" _python3 -I -c "$_AFD_ASKSLOT_PY" summary 2>/dev/null; }

# afd_askslot_kind <answer json> — answers | decline | chat (empty when unreadable). Pure bash.
afd_askslot_kind() { [[ "$1" =~ \"kind\":[[:space:]]*\"(answers|decline|chat)\" ]] && echo "${BASH_REMATCH[1]}"; }

# afd_askslot_via <answer json> — console when the prompt hook wrote it for a console line (CFG-1406), else afos (the card,
# the driver, a test: all read as AFOS's, as before). Pure bash.
afd_askslot_via() { if [[ "$1" =~ \"via\":[[:space:]]*\"console\" ]]; then echo console; else echo afos; fi; }

# afd_askslot_console <sid> <line> — CFG-1406: a line typed at the session's console while its question is HELD here (the
# prompt hook, lib-afd-console.sh). Applies the rule in the header against the slot's questions and the partial picks so
# far, and writes <sid>.answer (kind answers via console — or kind chat with the line) or <sid>.partial. Prints
# `answered` | `partial <k> <n>` (question k of n took the line, the round waits for the rest) | `chat`. 1 and nothing
# written when no slot is live or an answer already waits to be taken (the first answer wins; the line is then only his
# message). Needs python3.
afd_askslot_console() {
    local d s; d=$(_afd_ask_dir); s="$d/${1:-}.json"
    [[ -n "${1:-}" && -f "$s" ]] || return 1
    [[ -e "$d/$1.answer" ]] && return 1
    LINE="${2:-}" PARTIAL="$d/$1.partial" ANSWER_FILE="$d/$1.answer" _python3 -I -c "$_AFD_ASKSLOT_PY" console < "$s"
}

# afd_askslot_printed <sid> <hook input json> — CFG-1406 (Q-1406-PRINT): 0 when this question was already sent back to this
# session within AFD_ASK_PRINT_WINDOW s (default 900), so the hold may begin; 1 after recording it the first time, so the
# hook sends it back once (afd_askslot_print_deny). An unreadable payload is never gated (0).
afd_askslot_printed() {
    local d f h now win t s hh keep=()
    d=$(_afd_ask_dir); f="$d/.sent-back"; win="${AFD_ASK_PRINT_WINDOW:-900}"; [[ "$win" =~ ^[0-9]+$ ]] || win=900
    h=$(printf '%s' "${2:-}" | _python3 -I -c '
import hashlib, json, sys
t = json.load(sys.stdin).get("tool_input") or {}
key = [[q.get("question", ""), [o.get("label", "") for o in (q.get("options") or []) if isinstance(o, dict)], bool(q.get("multiSelect"))]
       for q in (t.get("questions") or []) if isinstance(q, dict)]
print(hashlib.sha1(json.dumps(key, sort_keys=True, ensure_ascii=True).encode()).hexdigest()[:16] if key else "")' 2>/dev/null) || return 0
    [[ -n "$h" ]] || return 0
    now=$(date +%s)
    if [[ -f "$f" ]]; then
        while read -r t s hh _; do
            [[ "$t" =~ ^[0-9]+$ ]] && (( now - t <= win )) || continue
            [[ "$s" == "${1:-}" && "$hh" == "$h" ]] && return 0
            keep+=("$t $s $hh")
        done < "$f"
    fi
    mkdir -p "$d" 2>/dev/null || return 0
    keep+=("$now ${1:-} $h")
    _afd_askslot_write "$f" "$(printf '%s\n' "${keep[@]}")"
    return 1
}

# afd_askslot_print_deny — the JSON decision that sends an unprinted question back to its session (CFG-1406). Static text,
# no quotes inside: printf makes the JSON.
afd_askslot_print_deny() {
    local r
    r="PRINT IT FIRST, THEN ASK AGAIN. AFOS is running, so this AskUserQuestion will be held for AFOS and Claude Code draws no picker for a held question; the console must show it before it is held. In your reply write every question of this call as plain text: its text, then its options numbered 1. to N., one option per line with the exact label (on a multiSelect question add that several numbers may be given, e.g. 1 3). Then call AskUserQuestion again with exactly the same input: that call is held and answered from the AFOS card, by an option number or exact label typed at this console, or on Telegram under AFK. This denial is not an answer and not a decline; the user has not seen the question yet."
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$r"
}

# afd_askslot_hint — CFG-1438: the segment context-budget.sh adds to the per-turn status line while AFOS holds questions, so
# a session knows the send-back before its first call instead of from the denial. A print never spares that call: the
# calling message's own text is not in the transcript at PreToolUse (header, .sent-back). No " | " (the line's separator).
afd_askslot_hint() {
    echo "AFOS holds questions: each question's first AskUserQuestion is sent back once, printed or not; then print it with options numbered 1. to N. by exact label and call again with the same input"
}

# Claude Code 2.1.280's own result texts (bin/claude.exe): an Esc on the picker, and its "Chat about this" line.
_AFD_ASKSLOT_PY='
import json, os, re, sys
mode = sys.argv[1]
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
qs = t.get("questions") or []
try:
    a = json.loads(os.environ.get("ANSWER") or "{}")
except ValueError:
    a = {}
kind = a.get("kind")
console = a.get("via") == "console"   # CFG-1406: the prompt hook wrote it for a line typed at the console
ESC = ("The user doesn'"'"'t want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string "
       "was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed.")
CLARIFY = ("The user wants to clarify these questions.\n    This means they may have additional information, context or questions for you.\n"
           "    Take their response into account and then reformulate the questions if appropriate.\n")
CONSOLE_CTX = ("The user answered this question by typing an option number or label at this console while AFOS held it for its question "
               "card; the same text may also reach you as a mid-turn message — it is this answer, do not act on it twice.")

def asked():
    return "\n".join("- \"%s\"\n  (No answer provided)" % q.get("question", "") for q in qs)

def labels(q):
    return [" ".join(str(o.get("label", "")).split()) for o in (q.get("options") or []) if isinstance(o, dict)]

def write_json(path, rec):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w") as fh:
        fh.write(json.dumps(rec) + "\n")
    os.replace(tmp, path)

def console_picks(q, line):
    """Q-1406-CONSOLE / MULTISEL: the picks a console line means for question q, or None (the line is chat)."""
    norm = " ".join(line.split())
    opts = labels(q)
    if not norm or not opts:
        return None
    if q.get("multiSelect"):
        toks = [x for x in re.split(r"[\s,]+", norm) if x]
        if toks and all(re.fullmatch(r"[0-9]+", x) for x in toks):
            nums = sorted({int(x) for x in toks})
            return nums if all(1 <= n <= len(opts) for n in nums) else None
    elif re.fullmatch(r"[0-9]+", norm):
        return [int(norm)] if 1 <= int(norm) <= len(opts) else None
    for i, o in enumerate(opts, 1):
        if o.lower() == norm.lower():
            return [i]
    return None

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
        if console:
            afk = " (AFK)" if os.environ.get("ASK_AFK", "1") != "0" else ""
            emit({"permissionDecision": "allow", "permissionDecisionReason": "Answered at the console" + afk, "updatedInput": dict(t, answers=answers),
                  "additionalContext": os.environ.get("CTX") or CONSOLE_CTX})
        else:
            emit({"permissionDecision": "allow", "permissionDecisionReason": "Answered in AFOS", "updatedInput": dict(t, answers=answers),
                  "additionalContext": "The user answered this question in AFOS (the agentic OS shell), not in this terminal; the tool result carries the answers. "
                                       "If a lone option number or a short line reaches you as a mid-turn message right after this, it was his answer to the same question typed at the console a moment too late — do not act on it twice."})
    elif kind == "decline":
        emit({"permissionDecision": "deny", "permissionDecisionReason": "The user declined to answer (Decline in AFOS). " + ESC})
    elif kind == "chat":
        line = " ".join(str(a.get("line") or "").split())
        if console:
            reason = ("The user typed a line at this console that is not an option number or label of this question while AFOS held it "
                      "(no picker is drawn for a held question), which closes the question like Claude Code'"'"'s own Chat about this. " + CLARIFY)
        else:
            reason = "The user chose Chat about this in AFOS. " + CLARIFY
        if line:
            reason += "    They wrote: \"%s\"\n\n    Questions asked:\n%s" % (line, asked())
        else:
            reason += "    Start by asking them what they would like to clarify.\n\n    Questions asked:\n%s" % asked()
        if console:
            reason += ("\n\n    The same line also reaches you as a mid-turn message: it is this one message of the user'"'"'s, not an answer. "
                       "Answer it once, then ask the question again.")
        emit({"permissionDecision": "deny", "permissionDecisionReason": reason})
    else:
        print("AFOS answer dropped: unknown kind %r" % kind, file=sys.stderr); sys.exit(1)
elif mode == "console":   # CFG-1406: stdin is the SLOT file (it carries tool_input too); LINE the typed line
    line = os.environ.get("LINE", "")
    partial, answer_file = os.environ["PARTIAL"], os.environ["ANSWER_FILE"]
    try:
        part = json.load(open(partial))
    except (OSError, ValueError):
        part = []
    if not isinstance(part, list) or not qs or len(part) >= len(qs):
        part = []
    k = len(part)
    picks = console_picks(qs[k], line) if qs else None
    if picks is None:
        write_json(answer_file, {"kind": "chat", "line": line, "via": "console"})
        try: os.remove(partial)
        except OSError: pass
        print("chat")
    else:
        part.append({"picks": picks, "text": ""})
        if len(part) == len(qs):
            write_json(answer_file, {"kind": "answers", "answers": part, "via": "console"})
            try: os.remove(partial)
            except OSError: pass
            print("answered")
        else:
            write_json(partial, part)
            print("partial %d %d" % (k + 1, len(qs)))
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
