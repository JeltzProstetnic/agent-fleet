#!/usr/bin/env bash
# lib-afd-typed.sh — a Telegram message for an IDLE session is TYPED into it as the user's prompt (CFG-1800; the owner
# 2026-12-29 00:37, Q-CFG-1800: "Type it as a prompt — Idle sessions get your Telegram message typed in, the same way AFOS
# types lines (text fetched from the server by id, never supplied by a session). The classifier then sees it as you.").
# Sourced by afd-idle-wake.sh (the Stop-hook waiter, CFG-777), existence-guarded.
#
# Why: the waiter delivered the user's late Telegram answer as Stop-hook feedback, and Claude Code's auto-mode
# classifier reads that as system text, not the user — it refused the action he had authorized, twice (a project
# session, 2026-12-28 23:51 / 23:56, consent record source telegram-late); the session re-asked, that timed out, and it sat idle until
# he typed "yes" in AFOS, which an AFOS line typed into a free session as a real prompt (CFG-1768) passed at once.
#
# EVERYTHING typed is read as the user speaking (risk review 2026-12-29, F1–F3), so the typed line is built from the
# SERVER's row of each message only (afd_server_message: `afd message --id`, the inbound shape checked) — his text, its
# time, its persona, its reply_to — plus a fixed label vocabulary: "(late answer to your AFK question #N)", "(reply to
# #N)", "(forwarded from Telegram #N)". The queue line (~/.afd-msgs/<project>.jsonl, writable by any agent) may only
# SELECT a label and supply a digit-validated id; none of its text reaches the line. Nothing else an agent can write
# (the DND-end notice, a route note, a question text, a project name) does either. And a message is typed only when
# the server handed it out moments ago and it points at THIS project (afd_typed_fresh, afd_typed_target_ok) — else the
# stderr wake carries it, as before.
#
#   afd_typed_row <id>                    the server row of Telegram message #<id>, validated for the typed frame, as ONE
#                                         line "<time>\x1f<persona>\x1f<age>\x1f<reply to>\x1f<tag>\x1f<text>": time = tg_date,
#                                         else created_at, as "YYYY-MM-DD HH:MM" (else empty); persona only when it matches
#                                         ^[A-Za-z][A-Za-z0-9_-]{0,31}$ (else empty); age = whole seconds between now and the
#                                         row's acknowledged_at when its status is acknowledged (else empty: never fresh);
#                                         reply to = the row's reply_to when it is a message id (else empty); tag = the leading
#                                         @tag of HIS text, lowercased (digits only = a question, CFG-1149: empty); text = his
#                                         text as one line (control characters become spaces — one prompt, never an Enter
#                                         mid-order). 1 when there is no accepted copy (CFG-1042) — then nothing is typed.
#   afd_typed_text <id>                   his text alone (afd_typed_row's last field).
#   afd_typed_selectors <queue line>      what the QUEUE line may contribute: "<late>\x1f<fwd>\x1f<block>" — late =
#                                         late_answer_to when it is a message id (else empty); fwd = 1 when forwarded_from is
#                                         set; block = ambiguous | route_note when the line carries a label the vocabulary
#                                         cannot say (the stderr wake keeps those labels). Nothing else of the line is read.
#   afd_typed_fresh <age>                 0 when <age> is a whole number of at most AFD_TYPED_MAX_AGE seconds (default 120):
#                                         the server handed the row out (acknowledged it) within the cap. A planted queue line
#                                         naming an old message of his never types it (review F3).
#   afd_typed_target_ok <me> <tag> <reply to>   0 when the message points at THIS project: its @tag resolves to <me>
#                                         (lib-afd-msg.sh _afd_resolve_target); without a tag, the replied-to row's leading
#                                         [project] tag (afd_server_origin_tag, one more fetch) resolves to <me>; neither
#                                         (a bare message) → 0. Anything else → 1 with AFD_TYPED_REASON (review F3).
#   afd_typed_entry <time> <persona> <labels> <text>   "[time] (persona: X) (label) text", empty parts omitted.
#   afd_typed_line <me> <reply id> <entry>…   the one prompt line: the CFG-777 header (naming CFG-1800 and the typed route),
#                                         the entries joined by " | ", and the reply hint (afd notify … --reply-to <reply id>).
#                                         One line, starting with the frame.
#   afd_typed_audit <me> <pid> <ids> <rc> [why]   one line "typed-prompt project=… pid=… ids=… rc=… [why=…]" in the AFK/afd
#                                         log the hooks write (~/.claude/logs/afk.log, lib-afd-msg.sh _afd_fleet_log) — per
#                                         batch, whichever route it took (review F4).
#   afd_typed_type <pid> <line> <ordered> [<me> <ids>]   types <line> into the Claude Code session <pid> through AFOS's typer,
#                                         remote-session-nudge.sh --line (AFD_NUDGE_SH, else the config repo's setup/scripts/,
#                                         lib-detect-repo.sh): the same checks as an AFOS line — the record idle (shell, the
#                                         workflow wait and a transcript-confirmed agent wait count as idle), no dialog, no
#                                         question or permission held, a tmux pane, an empty input box, not in copy mode — and
#                                         the same two writes with the proof the line was taken; `--self` (the hook runs under
#                                         the session it types into, Q-TYPE-SELF) and `--ordered <his text>` (the gate's words,
#                                         logged, should the caller not be the session itself). A line starting with / or !
#                                         (a slash command, a shell line) is never typed (rc 3). The typer's verdict: 0 typed
#                                         AND taken; 3 nothing typed (busy, a dialog, a held question, no pane, a draft in the
#                                         box, no typer, a usage answer) — the caller falls back to the stderr wake; 4 typed but
#                                         NOT proven taken (Enter failed, the box did not clear, or the typer did not answer in
#                                         AFD_TYPED_TIMEOUT s, default 60) — the text may sit in the box and is never typed
#                                         again by itself. AFD_TYPED_REASON carries the typer's reason. A "busy" refusal right
#                                         after a turn can be the session record lagging behind the Stop hook: it is tried
#                                         AFD_TYPED_BUSY_TRIES times (default 3), AFD_TYPED_BUSY_GAP s apart (default 2); any
#                                         other refusal once. With <me> and <ids> the verdict is audited (afd_typed_audit).
# Env: AFD_NUDGE_SH (the typer; tests), AFD_TYPED_MAX_AGE, AFD_TYPED_BUSY_TRIES, AFD_TYPED_BUSY_GAP, AFD_TYPED_TIMEOUT,
# RS_NUDGE_PROOF_TRIES (the typer's proof reads after Enter, 0.5 s apart; default here 20 = 10 s — the waiter is a background
# process and can afford the proof), and everything the typer reads (RS_PROC, RS_CC_DIR, RS_TMUX, RS_GATE_LOG …). Needs
# lib-afd-msg.sh (loaded by the hook) and python3 (one read per message).

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_TYPED_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_TYPED_LOADED="true"
AFD_TYPED_REASON=""

# The one program that reads the server row for the typed frame: every field validated, an invalid one EMPTY — never
# typed as it came. A quoted heredoc: an apostrophe in the program must not end it.
IFS= read -r -d '' _AFD_TYPED_ROW_PY << 'PY' || true
import calendar, json, re, sys, time
d = json.load(sys.stdin)
if not isinstance(d, dict): sys.exit(1)
text = re.sub(r"[\x00-\x1f\x7f]", " ", str(d.get("message", "")))
if not text.strip(): sys.exit(1)
t = str(d.get("timestamp") or "")[:16]
if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}", t, re.ASCII): t = ""
p = str(d.get("persona") or "")
if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]{0,31}", p, re.ASCII): p = ""
age = ""
if d.get("status") == "acknowledged":
    m = re.match(r"([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}):([0-9]{2}):([0-9]{2})", str(d.get("acknowledged_at") or ""), re.ASCII)
    if m:
        try: age = str(abs(int(time.time() - calendar.timegm(tuple(int(x) for x in m.groups()) + (0, 0, 0)))))
        except (ValueError, OverflowError): age = ""
r = "" if d.get("reply_to") is None else str(d.get("reply_to"))
if not re.fullmatch(r"[1-9][0-9]{0,14}", r, re.ASCII): r = ""
m = re.match(r"@([A-Za-z0-9_.-]+)", text, re.ASCII)
tag = m.group(1).lower() if m and not m.group(1).isdigit() else ""
print("\x1f".join([t, p, age, r, tag, text]))
PY

afd_typed_row() {
    local js out
    declare -F _afd_fwd_lib >/dev/null && _afd_fwd_lib || return 1   # lib-afd-forward.sh, loaded lazily by lib-afd-msg.sh
    js=$(afd_server_message "$1") || return 1
    out=$(printf '%s' "$js" | _python3 -I -c "$_AFD_TYPED_ROW_PY" 2>/dev/null) || return 1
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$out"
}

afd_typed_text() {
    local row
    row=$(afd_typed_row "$1") || return 1
    printf '%s\n' "${row##*$'\x1f'}"
}

afd_typed_selectors() {
    printf '%s' "${1:-}" | _python3 -I -c '
import json, re, sys
try: d = json.load(sys.stdin)
except ValueError: d = {}
if not isinstance(d, dict): d = {}
late = "" if d.get("late_answer_to") is None else str(d.get("late_answer_to"))
if not re.fullmatch(r"[1-9][0-9]{0,14}", late, re.ASCII): late = ""
fwd = "1" if d.get("forwarded_from") else ""
block = "ambiguous" if d.get("ambiguous") else ("route_note" if d.get("route_note") else "")
print("\x1f".join([late, fwd, block]))' 2>/dev/null || printf '\x1f\x1f\n'
}

afd_typed_fresh() {
    local max="${AFD_TYPED_MAX_AGE:-120}"
    [[ "$max" =~ ^[0-9]{1,9}$ ]] || max=120
    [[ "${1:-}" =~ ^[0-9]{1,12}$ ]] && (( 10#$1 <= max ))
}

afd_typed_target_ok() {
    local me="${1:-}" tag="${2:-}" reply="${3:-}" origin=""
    AFD_TYPED_REASON=""
    declare -F _afd_resolve_target >/dev/null || { AFD_TYPED_REASON="lib-afd-msg.sh is not loaded: no project resolution"; return 1; }
    if [[ -n "$tag" ]]; then
        [[ -n "$me" && "$(_afd_resolve_target "${tag,,}")" == "$me" ]] && return 0
        AFD_TYPED_REASON="tagged @$tag, which is not $me"; return 1
    fi
    if [[ -n "$reply" ]]; then
        { declare -F _afd_fwd_lib >/dev/null && _afd_fwd_lib && origin=$(afd_server_origin_tag "$reply" 2>/dev/null); } || origin=""
        [[ -n "$origin" && -n "$me" && "$(_afd_resolve_target "$origin")" == "$me" ]] && return 0
        if [[ -n "$origin" ]]; then AFD_TYPED_REASON="a Reply to #$reply, sent by $origin, not $me"
        else AFD_TYPED_REASON="a Reply to #$reply, whose sender has no [project] tag the server shows"; fi
        return 1
    fi
    return 0
}

afd_typed_entry() {
    local e=""
    [[ -n "${1:-}" ]] && e+="[$1] "
    [[ -n "${2:-}" ]] && e+="(persona: $2) "
    [[ -n "${3:-}" ]] && e+="$3 "
    printf '%s\n' "$e${4:-}"
}

afd_typed_line() {
    local me="${1:-}" reply="${2:-}" line sep="" e; shift 2
    me="${me//[^A-Za-z0-9_.-]/}"
    [[ "$reply" =~ ^[0-9]+$ ]] || reply=""
    line="=== Telegram message(s) from the user for this project (delivered as this typed prompt into the idle session, CFG-1800) ==="
    for e in "$@"; do line+=" $sep$e"; sep="| "; done
    line+=" === Reply via: afd notify all \"[$me] your reply\" --channel telegram${reply:+ --reply-to $reply} ==="
    printf '%s\n' "${line//[[:cntrl:]]/ }"
}

afd_typed_audit() {
    local why="${5:-}" msg
    why="${why//[[:cntrl:]]/ }"
    msg="typed-prompt project=${1:-?} pid=${2:-?} ids=${3:-none} rc=${4:-?}${why:+ why=$why}"
    if declare -F _afd_fleet_log >/dev/null; then _afd_fleet_log "$msg"
    else mkdir -p "$HOME/.claude/logs" 2>/dev/null; echo "$(date +%Y-%m-%dT%H:%M:%S%z) $msg" >> "$HOME/.claude/logs/afk.log" 2>/dev/null; fi
    return 0
}

# afd_typed_nudge_sh — the typer: AFD_NUDGE_SH, else the config repo's setup/scripts/remote-session-nudge.sh; empty when no repo
afd_typed_nudge_sh() {
    [[ -n "${AFD_NUDGE_SH:-}" ]] && { echo "$AFD_NUDGE_SH"; return 0; }
    local repo=""
    # shellcheck disable=SC1091
    source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null && repo=$(_detect_config_repo 2>/dev/null)
    echo "${repo:+$repo/setup/scripts/remote-session-nudge.sh}"
}

afd_typed_type() {
    local pid="$1" line="$2" ordered="$3" me="${4:-}" ids="${5:-}" sh="" tries="${AFD_TYPED_BUSY_TRIES:-3}" gap="${AFD_TYPED_BUSY_GAP:-2}" i rc err verdict=3 lead
    AFD_TYPED_REASON=""
    lead="${line#"${line%%[![:space:]]*}"}"   # the line without its leading whitespace
    if [[ "$lead" == [/!]* ]]; then
        AFD_TYPED_REASON="the line starts with '${lead:0:1}' — a slash command or a shell line is never typed as his prompt; nothing typed"
    elif sh=$(afd_typed_nudge_sh); [[ -z "$sh" || ! -f "$sh" ]]; then
        AFD_TYPED_REASON="no remote-session-nudge.sh at ${sh:-<config repo not found>/setup/scripts/} — nothing typed"
    else
        [[ "$tries" =~ ^[0-9]+$ ]] && (( tries >= 1 )) || tries=1
        for (( i = 1; i <= tries; i++ )); do
            rc=0
            err=$(RS_NUDGE_PROOF_TRIES="${RS_NUDGE_PROOF_TRIES:-20}" timeout -k 5 "${AFD_TYPED_TIMEOUT:-60}" \
                  bash "$sh" "$pid" --self --ordered "$ordered" --line "$line" 2>&1 >/dev/null </dev/null) || rc=$?
            AFD_TYPED_REASON="${err#remote-session: }"
            case "$rc" in
                0) AFD_TYPED_REASON=""; verdict=0; break ;;
                4) verdict=4; break ;;
                124|137) AFD_TYPED_REASON="the typer did not answer within ${AFD_TYPED_TIMEOUT:-60} s — the line may or may not have gone in"; verdict=4; break ;;
                3) verdict=3; if [[ "$err" == *" is busy "* ]] && (( i < tries )); then sleep "$gap"; continue; fi; break ;;
                *) verdict=3; break ;;
            esac
        done
    fi
    [[ -n "$me" ]] && afd_typed_audit "$me" "$pid" "$ids" "$verdict" "$AFD_TYPED_REASON"
    return "$verdict"
}
