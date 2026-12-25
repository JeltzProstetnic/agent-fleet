#!/usr/bin/env bash
# lib-afd-permslot.sh — a session's tool PERMISSION request (Claude Code's "Do you want to proceed?") HELD for AFOS as data
# (CFG-1542 S4; closes the permission part of CFG-1523). The PermissionRequest hook afd-permission.sh publishes the request
# here while AFOS is running (lib-afd-askslot.sh's heartbeat), the AFOS card answers it, and the hook returns Claude Code's
# documented decision. Slot kind `permission` — its own files, so the AskUserQuestion readers (the statusline's "?→AFOS" mark,
# lib-afd-console.sh's console rule, remote-session's held report) never take a permission for a question:
#   <sid>.perm.json    {"pid": <hook pid>, "kind": "permission", "sid", "project", "cwd", "prompt_id", "tool_use_id": "",
#                       "mode": "afos"|"afk", "q": <Telegram id or "">, "at", "tool_name", "tool_input", "permission_suggestions",
#                       "permission_mode"} — the EXACT payload fields the binary sent (measured 2026-12-17 on 2.1.280 and
#                       2.1.348: tool_name, tool_input, permission_suggestions [{type, destination, directories|rules|mode…}],
#                       permission_mode, prompt_id, session_id, transcript_path, cwd, effort; .348 adds model, context_window;
#                       NO reason field on either — the console's reason line is drawn, never sent)
#   <sid>.perm.answer  {"kind": "allow", "always": bool, "via": "afos"} | {"kind": "deny", "text": "<optional words>", "via": "afos"}
# Measured (2026-12-17, both binaries): Claude Code draws its OWN console dialog while this hook runs — a console answer kills
# the hook (its EXIT trap drops the slot); the hook's decision closes the dialog; exit 2 is NOT a decision (the dialog stays);
# a timed-out hook is cancelled and the dialog stays. So the hold never "releases" anything: it adds the AFOS/Telegram route.
# Decision (hooks reference): {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"
# [, "updatedPermissions": <permission_suggestions>]}}} | {… "decision": {"behavior": "deny", "message": "<for the model>"}}.
# Sourced by afd-permission.sh (and the tests); AFOS's side is prototypes/aos-shell/aos/permslot.py.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_PERMSLOT_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_PERMSLOT_LOADED="true"
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-askslot.sh" || return 1   # _afd_ask_dir, afd_afos_alive, _afd_askslot_pid
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-permwf.sh" 2>/dev/null || true   # a Workflow call's summary (CFG-1744); absent: today's text

_afd_permslot_file() { echo "$(_afd_ask_dir)/${1:-}.perm.json"; }

# afd_permslot_open <sid> <hook input json> <project> <mode> [telegram id] — publish the held request (atomically).
afd_permslot_open() {
    local d f; d=$(_afd_ask_dir); f=$(_afd_permslot_file "$1")
    [[ -n "${1:-}" ]] || return 1
    mkdir -p "$d" 2>/dev/null || return 1
    rm -f "${f%.json}.answer"   # a dead hook's leftover is never this request's answer
    printf '%s' "$2" | SID="$1" PROJECT="${3:-}" MODE="${4:-afos}" QID="${5:-}" HOOKPID="$$" _python3 -I -c '
import json, os, sys, time
d = json.load(sys.stdin)
slot = {"pid": int(os.environ["HOOKPID"]), "kind": "permission", "sid": os.environ["SID"], "project": os.environ["PROJECT"],
        "cwd": d.get("cwd", ""), "prompt_id": d.get("prompt_id", ""), "tool_use_id": d.get("tool_use_id", ""),
        "mode": os.environ["MODE"], "q": os.environ["QID"], "at": int(time.time()),
        "tool_name": d.get("tool_name", ""), "tool_input": d.get("tool_input") or {},
        "permission_suggestions": d.get("permission_suggestions") or [], "permission_mode": d.get("permission_mode", "")}
print(json.dumps(slot))' > "$f.tmp.$$" 2>/dev/null && [[ -s "$f.tmp.$$" ]] && mv -f "$f.tmp.$$" "$f" && return 0
    rm -f "$f.tmp.$$" 2>/dev/null   # a failed write leaves no litter and no half slot
    return 1
}

# afd_permslot_close <sid> — EXIT: drop the slot while it is still this hook's, and any untaken answer.
afd_permslot_close() {
    local f; f=$(_afd_permslot_file "${1:-}")
    [[ -n "${1:-}" && -f "$f" ]] || return 0
    [[ "$(_afd_askslot_pid "$f")" == "$$" ]] && rm -f "$f" "${f%.json}.answer"
    return 0
}

# afd_permslot_live <sid> — 0, printing the slot, while the hook holding it is alive; a dead hook's leftover is removed.
afd_permslot_live() {
    local f pid; f=$(_afd_permslot_file "${1:-}")
    [[ -n "${1:-}" && -f "$f" ]] || return 1
    pid=$(_afd_askslot_pid "$f")
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then cat "$f"; return 0; fi
    rm -f "$f" "${f%.json}.answer"
    return 1
}

# afd_permslot_take <sid> — the hook's wait loop: 0 with PERM_SLOT_ANSWER when an answer waits; the file is removed.
afd_permslot_take() {
    local a; a="$(_afd_ask_dir)/${1:-}.perm.answer"
    [[ -n "${1:-}" && -f "$a" ]] || return 1
    PERM_SLOT_ANSWER=$(cat "$a" 2>/dev/null); rm -f "$a"
    [[ -n "$PERM_SLOT_ANSWER" ]]
}

# afd_permslot_kind <answer json> — allow | deny (empty when unreadable). Pure bash.
afd_permslot_kind() { [[ "$1" =~ \"kind\":[[:space:]]*\"(allow|deny)\" ]] && echo "${BASH_REMATCH[1]}"; }

# afd_permslot_output <hook input json> <answer json> — the decision for a slot answer: allow (+ updatedPermissions = the
# binary's own permission_suggestions when "always" was chosen and it offered any), or deny with the user's words.
afd_permslot_output() { printf '%s' "$1" | ANSWER="$2" _python3 -I -c "$_AFD_PERMSLOT_PY" output; }

# afd_permslot_deny <message> — a deny decision with <message> for the model (timeouts, Telegram, the hold cap).
afd_permslot_deny() { MESSAGE="$1" _python3 -I -c "$_AFD_PERMSLOT_PY" deny < /dev/null; }

# afd_permslot_allow <hook input json> [always] — an allow decision; `always` adds the binary's permission_suggestions.
afd_permslot_allow() { printf '%s' "$1" | ALWAYS="${2:-}" _python3 -I -c "$_AFD_PERMSLOT_PY" allow; }

# afd_permslot_summary <hook input json> — one line for Telegram and the record: "Bash: echo x > y (Write the marker)".
# A Workflow call (CFG-1744): lib-afd-permwf.sh's lines — meta name, description, phases, agent() count, where the script is —
# never its code; when that python fails, "Workflow (could not read its meta)". Every other tool: the text above, unchanged.
afd_permslot_summary() {
    if [[ -n "${_AFD_PERMWF_PY:-}" && "$1" =~ $_AFD_PERMWF_RE ]]; then
        local s; s=$(printf '%s' "$1" | _python3 -I -c "$_AFD_PERMWF_PY"$'\n'"$_AFD_PERMSLOT_PY" summary 2>/dev/null)
        printf '%s\n' "${s:-Workflow (could not read its meta)}"; return 0
    fi
    printf '%s' "$1" | _python3 -I -c "$_AFD_PERMSLOT_PY" summary 2>/dev/null
}

# afd_permslot_always_label <hook input json> — what "always allow" would grant, in words; empty when the binary offers none.
afd_permslot_always_label() { printf '%s' "$1" | _python3 -I -c "$_AFD_PERMSLOT_PY" always-label 2>/dev/null; }

_AFD_PERMSLOT_PY='
import json, os, sys
mode = sys.argv[1]
def denied(via):
    where = "via Telegram (AFK)" if via == "telegram" else "in AFOS (the agentic OS shell), not in this terminal"
    return "The user denied this tool call %s: the call was NOT run." % where
def emit(decision):
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}))
def what(name, t):
    if not isinstance(t, dict):
        return ""
    for k in ("command", "file_path", "notebook_path", "path", "url", "pattern", "query", "prompt", "skill"):
        if isinstance(t.get(k), str) and t[k].strip():
            return " ".join(t[k].split())
    return json.dumps({k: v for k, v in t.items() if k != "description"}, ensure_ascii=False)[:300]
def always_label(sugg):
    parts = []
    for s in sugg if isinstance(sugg, list) else []:
        if not isinstance(s, dict):
            continue
        where = {"session": "for this session", "localSettings": "in this project (local settings)", "projectSettings": "in this project (shared settings)", "userSettings": "for every project (user settings)"}.get(s.get("destination"), str(s.get("destination") or ""))
        if s.get("type") == "addDirectories":
            parts.append("access to " + ", ".join(map(str, s.get("directories") or [])) + " " + where)
        elif s.get("type") in ("addRules", "replaceRules"):
            rules = ["%s(%s)" % (r.get("toolName", ""), r.get("ruleContent", "")) if isinstance(r, dict) and r.get("ruleContent") else str(r.get("toolName", "") if isinstance(r, dict) else r) for r in (s.get("rules") or [])]
            parts.append("%s %s %s" % (s.get("behavior", "allow"), ", ".join(rules), where))
        elif s.get("type") == "setMode":
            parts.append("switch to %s mode %s" % (s.get("mode", "?"), where))
        else:
            parts.append(json.dumps(s, ensure_ascii=False)[:120])
    return "; ".join(p.strip() for p in parts if p.strip())
if mode == "deny":
    emit({"behavior": "deny", "message": os.environ.get("MESSAGE") or denied("afos")}); sys.exit(0)
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
if mode == "summary" and d.get("tool_name") == "Workflow" and "wf_summary" in globals():   # CFG-1744, lib-afd-permwf.sh
    try:
        print(wf_summary(d))
    except Exception:
        print("Workflow (could not read its meta)")
    sys.exit(0)
if mode == "summary":
    desc = t.get("description") if isinstance(t, dict) else None
    print("%s: %s%s" % (d.get("tool_name", "?"), what(d.get("tool_name"), t), " (%s)" % " ".join(str(desc).split()) if desc else "")); sys.exit(0)
if mode == "always-label":
    print(always_label(d.get("permission_suggestions"))); sys.exit(0)
if mode == "allow":
    dec = {"behavior": "allow"}
    if os.environ.get("ALWAYS") and d.get("permission_suggestions"):
        dec["updatedPermissions"] = d["permission_suggestions"]
    emit(dec); sys.exit(0)
try:
    a = json.loads(os.environ.get("ANSWER") or "{}")
except ValueError:
    a = {}
kind = a.get("kind")
if kind == "allow":
    dec = {"behavior": "allow"}
    if a.get("always") and d.get("permission_suggestions"):
        dec["updatedPermissions"] = d["permission_suggestions"]   # only what the binary itself offered (Q-1542-1)
    emit(dec)
elif kind == "deny":
    text = " ".join(str(a.get("text") or "").split())
    msg = denied(a.get("via")) + (" They wrote: \"%s\"" % text if text else "") + " Do not retry the same call; follow the user'"'"'s words or ask how to proceed."
    emit({"behavior": "deny", "message": msg})
else:
    print("AFOS permission answer dropped: unknown kind %r" % kind, file=sys.stderr); sys.exit(1)
'
