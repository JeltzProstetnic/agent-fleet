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
# #N)", "(forwarded from Telegram #N)", "(forwarded by <project> from Telegram #N, sent <time> UTC)" (CFG-1809). The queue line (~/.afd-msgs/<project>.jsonl, writable by any agent) may only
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
#                                         mid-order). Then (CFG-1809) "\x1f<sent>\x1f<id>": sent = whole seconds since the
#                                         row's tg_date (else empty), id = the row's id. 1 when there is no accepted copy
#                                         (CFG-1042) — then nothing is typed.
#   afd_typed_text <id>                   his text alone (afd_typed_row's last field).
#   afd_typed_selectors <queue line>      what the QUEUE line may contribute: "<late>\x1f<fwd>\x1f<block>" — late =
#                                         late_answer_to when it is a message id (else empty); fwd = 1 when forwarded_from is
#                                         set; block = ambiguous | route_note when the line carries a label the vocabulary
#                                         cannot say (the stderr wake keeps those labels). Nothing else of the line is read.
#   afd_typed_late_ok <late> <id> <me>    0 when the consent record holds the binding "#<late> m<id>" (CFG-1784, CFG-1804
#                                         (2)) AND the server's row of question #<late> carries <me>'s own [project] tag
#                                         (_afd_typed_late_mine, batch19 re-review round 2 MED-1): only then is the late-answer
#                                         label typed — another project's late answer planted here is never labelled.
#   afd_typed_fresh <age>                 0 when <age> is a whole number of at most AFD_TYPED_MAX_AGE seconds (default 120):
#                                         the server handed the row out (acknowledged it) within the cap. A planted queue line
#                                         naming an old message of his never types it (review F3).
#   afd_typed_target_ok <me> <tag> <reply to>   0 when the message points at THIS project: its @tag resolves to <me>
#                                         (lib-afd-msg.sh _afd_resolve_target); without a tag, the replied-to row's leading
#                                         [project] tag (afd_server_origin_tag, one more fetch) resolves to <me>; neither
#                                         (a bare message) → 0. Anything else → 1 with AFD_TYPED_REASON (review F3).
#   CFG-1809 (a) (the owner 2026-12-29, Q-1809-BUILD "Build (a) now"): a line `afd forward <project> --id N` filed (fwd=1)
#   is typed into <project> as his prompt — the server row by id again, never the queue text:
#   afd_typed_fwd_ok <me> <row>           0 the forward route takes the row: its server tg_date (row field 7, seconds; never
#                                         acknowledged_at, stamped when the FIRST session polled it) is at most
#                                         AFD_TYPED_FWD_MAX_AGE (default 21600 = 6 h) old, and the consent record holds no
#                                         line for m<N> that counts (_afd_typed_used: used as an IN-TIME answer — telegram,
#                                         console, afos — CFG-1688, or already delivered to <me> — review MED-1, the owner
#                                         Q-1809-REPLAY "Once per target": the same message is typed into a target once, into
#                                         another project once more; a telegram-late* binding "#Q m<N>" recorded at forward
#                                         time is NOT a use in the project that asked Q — batch19 re-review HIGH-1 — the
#                                         forwarded late answer is typed there, labelled; in every OTHER project it IS a use
#                                         (re-review round 2 MED-1: the server's row of Q says whose it is — _afd_typed_late_mine,
#                                         one fetch, only when such a record exists; no row, no tag, a server that does not
#                                         answer → used, fail closed); so is the local delivery marker (afd_typed_done_mark,
#                                         round 2 LOW-1); a consent record that cannot be read is "cannot be judged yet"
#                                         (_afd_typed_used 2 → rc 3 here, round 4 LOW-B)); AFD_TYPED_USED_WHY says
#                                         which; 1 refused (AFD_TYPED_REASON); 2 its own @tag/Reply already names <me>:
#                                         ordinary delivery, the ordinary checks decide; 3 (round 3) the server did not answer
#                                         for the question its late binding names (_afd_typed_used rc 2): the waiter HOLDS the
#                                         line like a busy turn — requeued, no try counted, judged again at the next Stop —
#                                         never typed unverified, never dropped; the 6-h cap stays the outer bound.
#   afd_typed_server_answers <id>         0 when the server answers for #<id> at all (a row, or the CLI's exit 4 "no such row");
#                                         1 when it does not (unreachable, a timeout, no CLI) — round 3.
#   afd_typed_fwd_held <id>               stamps a held forwarded line's first hold (<msg dir>/.fwd-tries/<id>.held); 0 once the
#                                         hold has lasted AFD_TYPED_FWD_MAX_AGE — the cap when the message row itself cannot be
#                                         read. Cleared by afd_typed_fwd_clear.
#   afd_typed_record <source> <target> <id>…   one consent-record line per id — {"time", "source", "ref": "m<id>", "target"} in
#                                         lib-afd-late-consent.sh's file (FLEET_CONSENT_LOG) — for every message <target> got:
#                                         source forwarded-typed (a forward typed into it, the typer's rc 0 or 4), typed (an
#                                         ordinary message typed), wake (the stderr wake), prompt (its prompt hook). 0 when every
#                                         valid id is on record (or there was nothing to record); 1 when nothing was written —
#                                         an invalid source or target, an unwritable record — logged "typed-record FAILED …
#                                         ids=…" in the AFK log: fail closed, the caller must not count it (re-review LOW-new).
#   afd_typed_done_mark <target> <id>…    the local delivery marker <msg dir>/.typed-done/<target>/<id>, one per id, for a
#                                         delivery afd_typed_record could NOT take (re-review round 2 LOW-1): _afd_typed_used
#                                         reads it first, so a replay into <target> is refused by it alone. Logged "typed-done
#                                         project=… ids=…" (or "typed-done FAILED …" when a marker could not be written, rc 1).
#                                         It lives in the agent-writable queue dir (CFG-1042): a planted marker can only DROP a
#                                         forward here — which deleting the queue line does already — never add a delivery.
#   afd_typed_fwd_from <queue line>       the forwarded_from project when it matches ^[a-z0-9][a-z0-9_.-]{0,63}$ AND is a
#                                         REGISTERED project by its exact name (lib-afd-msg.sh _afd_registered_projects — the
#                                         registry, never any ~/<name>/.git; review LOW-2), else nothing.
#   afd_typed_fwd_label <id> <from> <sent>   "(forwarded by <from> from Telegram #N, sent <YYYY-MM-DD HH:MM> UTC)"; an
#                                         invalid <from> or <sent> is left out, an id that is not digits gives no label.
#   afd_typed_fwd_try|_due|_clear <id>    a refused forwarded line's tries (<msg dir>/.fwd-tries/<id>): due after
#                                         AFD_TYPED_FWD_TRIES (3) tries or AFD_TYPED_FWD_WINDOW (1800) s since the first.
#   afd_typed_refusal_kind <rc> <reason>  what a typer refusal means for a forwarded line's wait (review MED-2, the owner
#                                         Q-1809-WAIT "Wait for idle"): structural — nothing to type into (no typer, no tmux
#                                         pane, no session record, no such session, the typer's rc 2, a failed write, a line
#                                         never typed) → the wake at once; busy — a running turn (busy, the agent wait, a turn
#                                         that began) → wait, no try counted; idle — the session was idle and the typer still
#                                         refused (a dialog, a held question, a draft in the box, copy mode, and any reason
#                                         this table does not know) → a try. Empty for rc 0 and 4.
#   afd_typed_entry <time> <persona> <labels> <text>   "[time] (persona: X) (label) text", empty parts omitted.
#   afd_typed_line <me> <reply id> <entry>…   the one prompt line: the CFG-777 header (naming CFG-1800 and the typed route),
#                                         the entries joined by " | ", and the reply hint (afd notify … --reply-to <reply id>).
#                                         One line, starting with the frame.
#   afd_typed_audit <me> <pid> <ids> <rc> [why] [fwd ids] [relay q-ids]   one line "typed-prompt project=… pid=… ids=… rc=…
#                                         [fwd=…] [relay=…] [why=…]" in the AFK/afd log the hooks write (~/.claude/logs/afk.log,
#                                         lib-afd-msg.sh _afd_fleet_log) — per batch, whichever route it took (review F4); fwd=
#                                         names the forwarded ids of the batch (CFG-1809 review LOW-4), relay= the Q-IDs of a
#                                         relayed-answer batch (CFG-1809 (b), lib-afd-relay.sh).
#   afd_typed_type <pid> <line> <ordered> [<me> <ids> [<fwd ids> [<relay q-ids>]]]   types <line> into the Claude Code session <pid> through AFOS's typer,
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
#                                         AFD_TYPED_KIND = afd_typed_refusal_kind of a verdict 3 (else empty).
# Env: AFD_NUDGE_SH (the typer; tests), AFD_TYPED_MAX_AGE, AFD_TYPED_BUSY_TRIES, AFD_TYPED_BUSY_GAP, AFD_TYPED_TIMEOUT,
# RS_NUDGE_PROOF_TRIES (the typer's proof reads after Enter, 0.5 s apart; default here 20 = 10 s — the waiter is a background
# process and can afford the proof), and everything the typer reads (RS_PROC, RS_CC_DIR, RS_TMUX, RS_GATE_LOG …). Needs
# lib-afd-msg.sh (loaded by the hook) and python3 (one read per message).

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_TYPED_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_TYPED_LOADED="true"
AFD_TYPED_REASON="" AFD_TYPED_KIND=""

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
def age_of(v):
    m = re.match(r"([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}):([0-9]{2}):([0-9]{2})", str(v or ""), re.ASCII)
    if not m: return ""
    try: return str(abs(int(time.time() - calendar.timegm(tuple(int(x) for x in m.groups()) + (0, 0, 0)))))
    except (ValueError, OverflowError): return ""
age = age_of(d.get("acknowledged_at")) if d.get("status") == "acknowledged" else ""
sent = age_of(d.get("tg_date"))
i = str(d.get("id") or "")
if not re.fullmatch(r"[1-9][0-9]{0,14}", i, re.ASCII): i = ""
r = "" if d.get("reply_to") is None else str(d.get("reply_to"))
if not re.fullmatch(r"[1-9][0-9]{0,14}", r, re.ASCII): r = ""
m = re.match(r"@([A-Za-z0-9_.-]+)", text, re.ASCII)
tag = m.group(1).lower() if m and not m.group(1).isdigit() else ""
print("\x1f".join([t, p, age, r, tag, text, sent, i]))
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
    local row t p age r g text
    row=$(afd_typed_row "$1") || return 1
    IFS=$'\x1f' read -r t p age r g text _ <<< "$row"
    printf '%s\n' "$text"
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

# afd_typed_late_ok <late id> <message id> <me> — CFG-1784 / CFG-1804 (2): the "(late answer to your AFK question #N)" label is
# typed only when the consent record holds that binding (ref "#N m<id>", lib-afd-late-bind.sh afd_late_recorded) — a queue
# line's late_answer_to alone selects nothing — AND #N is <me>'s own question (_afd_typed_late_mine; batch19 re-review round 2
# MED-1): the owner's late answer to another project's question, planted into this queue, is never typed here as an answer to
# "your AFK question". No <me> → no label.
afd_typed_late_ok() {
    declare -F afd_late_recorded >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-late-bind.sh" 2>/dev/null
    declare -F afd_late_recorded >/dev/null && afd_late_recorded "$1" "$2" && _afd_typed_late_mine "$1" "${3:-}"
}

# _afd_typed_late_mine <q> <me> — 0 when question #<q> is THIS project's: the server's row #<q> (the question the relay sent —
# "[project] Question from Claude (AFK): …", afd-ask.sh) carries a [project] tag that resolves to <me> (afd_server_origin_tag,
# one fetch, then lib-afd-msg.sh _afd_resolve_target, as afd_typed_target_ok reads a Reply's origin). 1 with AFD_TYPED_LATE_WHY
# otherwise — and for a row the server does not give (unreachable, no such row) or one without a tag: fail closed. Batch19
# re-review round 2 MED-1: a telegram-late binding "#Q m<N>" exempts a forwarded late answer from the used-check, and labels it,
# only in the project that asked Q.
_afd_typed_late_mine() {
    local q="${1:-}" me="${2:-}" origin=""
    AFD_TYPED_LATE_WHY=""
    [[ "$q" =~ ^[1-9][0-9]{0,14}$ && -n "$me" ]] || { AFD_TYPED_LATE_WHY="no question id, or no project to check it against"; return 1; }
    { declare -F _afd_resolve_target >/dev/null && declare -F _afd_fwd_lib >/dev/null && _afd_fwd_lib; } || { AFD_TYPED_LATE_WHY="lib-afd-msg.sh is not loaded: no project resolution"; return 1; }
    origin=$(afd_server_origin_tag "$q" 2>/dev/null) || {
        # round 3: a verdict the server GAVE (no such row → not this project's) is told from one it could not give (silent → 2: the
        # caller holds the line and asks again at the next Stop; never typed unverified, never dropped)
        if afd_typed_server_answers "$q"; then AFD_TYPED_LATE_WHY="the server holds no row for question #$q"; return 1; fi
        AFD_TYPED_LATE_WHY="the server did not answer for question #$q: whose it is cannot be told yet"; return 2
    }
    [[ -n "$origin" ]] || { AFD_TYPED_LATE_WHY="the server row of #$q carries no [project] tag"; return 1; }
    [[ "$(_afd_resolve_target "$origin")" == "$me" ]] && return 0
    AFD_TYPED_LATE_WHY="#$q is $origin's question, not $me's"
    return 1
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

# ── CFG-1809 (a): a line `afd forward` filed (forwarded_from set) is typed into the session it was forwarded to ──
afd_typed_fwd_from() {
    local f
    f=$(printf '%s' "${1:-}" | _python3 -I -c '
import json, sys
try: d = json.load(sys.stdin)
except ValueError: d = {}
f = d.get("forwarded_from") if isinstance(d, dict) else ""
print(f if isinstance(f, str) else "")' 2>/dev/null) || f=""
    [[ "$f" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ ]] || return 0
    declare -F _afd_registered_projects >/dev/null && grep -qxF -- "$f" <<< "$(_afd_registered_projects)" && printf '%s\n' "$f"
    return 0
}

afd_typed_fwd_label() {
    local id="${1:-}" from="${2:-}" sent="${3:-}"
    [[ "$id" =~ ^[1-9][0-9]{0,14}$ ]] || return 0
    [[ "$from" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ ]] || from=""
    [[ "$sent" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]] || sent=""
    printf '(forwarded%s from Telegram #%s%s)\n' "${from:+ by $from}" "$id" "${sent:+, sent $sent UTC}"
}

# _afd_typed_consent_file — the consent record: lib-afd-late-consent.sh's file when that lib is loaded, else the same default
_afd_typed_consent_file() {
    declare -F _afd_late_consent_file >/dev/null && { _afd_late_consent_file; return 0; }
    echo "${FLEET_CONSENT_LOG:-$HOME/.local/state/fleet-consent/answers.jsonl}"
}

# afd_typed_fwd_max_age — AFD_TYPED_FWD_MAX_AGE as 1-9 digits, else the default 21600 (CFG-1812: every reader takes it from here, so
# the raw env value never reaches a notice, a log line or arithmetic)
afd_typed_fwd_max_age() { local m="${AFD_TYPED_FWD_MAX_AGE:-21600}"; [[ "$m" =~ ^[0-9]{1,9}$ ]] || m=21600; echo "$m"; }

# CFG-1812: "a consent record was here" — a DELETED record read as "nothing used, nothing delivered", so a replayed forwarded order
# was typed into the same project again. Every reader and writer of the record leaves two stamps in two trees: <record>.seen beside
# it (the consent dir — locked against tool writes by cfg-boundary-guard.sh, and kill-guard's tripwire names it, as it names the
# record) and <msg dir>/.consent-seen/<cksum of the record's path>. The record missing while either stamp stands = it existed and is
# gone: cannot be judged (held, never "free"). Both stamps and the record missing = a fresh install, free as before. Erasing the
# record AND both stamps (two trees, one of them locked) remains possible for a determined agent — a denial it could also get by
# deleting the queue line; what it buys is no longer a silent second typing from a single `rm`.
_afd_typed_seen_files() {
    printf '%s\n' "$1.seen"
    declare -F _afd_msg_dir >/dev/null && printf '%s/.consent-seen/%s\n' "$(_afd_msg_dir)" "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
    return 0
}
_afd_typed_seen_stamp() {   # <record> — the record exists: make sure both stamps do
    local s
    while IFS= read -r s; do [[ -e "$s" ]] || { mkdir -p "$(dirname "$s")" && : > "$s"; } 2>/dev/null; done < <(_afd_typed_seen_files "$1")
    return 0
}
_afd_typed_seen_any() {   # <record> — 0 when a stamp says the record existed
    local s
    while IFS= read -r s; do [[ -e "$s" ]] && return 0; done < <(_afd_typed_seen_files "$1")
    return 1
}

# _afd_typed_used <id> <me> — 0 when message m<id> counts as used for <me>, with AFD_TYPED_USED_WHY: the local delivery marker
# (afd_typed_done_mark, round 2 LOW-1); a consent-record answer record (no target: used as an answer anywhere, CFG-1688); a
# delivery record (afd_typed_record) whose target is <me> — a line for another target does not count (Q-1809-REPLAY "Once per
# target"), one without a readable target counts (fail closed). 2 when it cannot be judged yet — the server silent on a late binding's
# question (round 3), or a consent record that cannot be read (round 4 LOW-B) or is gone after it existed (CFG-1812, its stamps —
# _afd_typed_seen_any) — so the caller holds the line instead of dropping (or replaying) it. A late binding (source
# telegram-late / telegram-late-unbound, ref "#Q m<id>", no target) is the exception — lib-afd-late-bind.sh records it at `afd
# forward` time, BEFORE the line reaches its target, and that record is why the line is delivered labelled, never a use that
# drops it (batch19 re-review HIGH-1, CFG-1784 × CFG-1809) — but ONLY in the project that asked Q (_afd_typed_late_mine, the
# server's row of Q; re-review round 2 MED-1): in every other project the owner's answer to Q is a used message. Once per target
# then holds through the delivery record alone, and `afd forward` itself refuses a used message before it is ever queued (the
# judge's DROP).
_afd_typed_used() {
    local f out q rc unknown="" me="${2:-}"; f=$(_afd_typed_consent_file)
    AFD_TYPED_USED_WHY=""
    [[ "${1:-}" =~ ^[1-9][0-9]{0,14}$ ]] || return 1
    if _afd_typed_done "$1" "$me"; then AFD_TYPED_USED_WHY="the local delivery marker stands in for a record that could not be written: $me got it"; return 0; fi
    if [[ ! -f "$f" ]]; then   # CFG-1812: gone after it existed → cannot be judged (held); never written (a fresh install) → free
        _afd_typed_seen_any "$f" || return 1
        AFD_TYPED_USED_WHY="the consent record is gone although one was written before (its stamp stands): cannot be judged yet"; return 2
    fi
    _afd_typed_seen_stamp "$f"
    out=$(_python3 -I -c '
import json, re, sys
pat, me, late = re.compile(r"(^|\s)m%s(\s|$)" % sys.argv[2]), sys.argv[3], []
for l in open(sys.argv[1], errors="replace"):
    try: r = json.loads(l)
    except ValueError: continue
    if not isinstance(r, dict) or not pat.search(str(r.get("ref") or r.get("answer_ref") or "")): continue
    src = str(r.get("source") or "?")
    if "target" not in r:   # an answer record: a use anywhere — unless it is a late binding, judged by its question below (HIGH-1 / MED-1)
        if not src.startswith("telegram-late"): print("used as an answer anywhere (source %s)" % src); sys.exit(0)
        m = re.search(r"(?<![\w#])#(\d+)(?!\d)", str(r.get("ref") or "")); late.append(str(int(m.group(1))) if m else "?"); continue
    if not str(r.get("target") or "").strip(): print("used a delivery record without a readable target"); sys.exit(0)
    if str(r["target"]) == me: print("used delivered to %s already (source %s)" % (me, src)); sys.exit(0)
print(" ".join(["late"] + sorted(set(late))) if late else "free")' "$f" "$1" "$me" 2>/dev/null) || out=""
    case "$out" in
        free) return 1 ;;
        "late "*)   # the binding exempts only in the project that asked its question; another project's → used; the server silent → 2
            for q in ${out#late }; do
                _afd_typed_late_mine "$q" "$me"; rc=$?
                (( rc == 0 )) && continue
                (( rc == 2 )) && { unknown="#$q — $AFD_TYPED_LATE_WHY"; continue; }
                AFD_TYPED_USED_WHY="its late binding answers #$q — $AFD_TYPED_LATE_WHY"; return 0
            done
            [[ -z "$unknown" ]] && return 1
            AFD_TYPED_USED_WHY="its late binding answers $unknown"; return 2 ;;
        "used "*) AFD_TYPED_USED_WHY="${out#used }"; return 0 ;;
        *) AFD_TYPED_USED_WHY="the consent record could not be read: cannot be judged yet"; return 2 ;;   # round 4 LOW-B: held, never dropped
    esac
}

# The local delivery marker <msg dir>/.typed-done/<target>/<id> (batch19 re-review round 2, LOW-1): a delivery the consent record
# could not take (afd_typed_record rc 1) — typed and taken, or shown by the wake — left nothing behind, so a replay into the same
# target was typed again. The marker stands in; _afd_typed_used reads it first. It lives in the agent-writable queue dir (CFG-1042),
# where a planted marker can only DROP a forward here — which deleting the queue line does already — never add a delivery.
_afd_typed_done_file() {   # _afd_typed_done_file <target> <id>
    [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ && "${2:-}" =~ ^[1-9][0-9]{0,14}$ ]] && declare -F _afd_msg_dir >/dev/null || return 1
    echo "$(_afd_msg_dir)/.typed-done/$1/$2"
}
_afd_typed_done() { local f; f=$(_afd_typed_done_file "${2:-}" "${1:-}") && [[ -f "$f" ]]; }   # _afd_typed_done <id> <target>
afd_typed_done_mark() {
    local me="${1:-}" id f rc=0 ids; shift
    ids=$(IFS=,; echo "$*"); ids="${ids//[^0-9,]/}"
    for id in "$@"; do
        f=$(_afd_typed_done_file "$me" "$id") && { mkdir -p "$(dirname "$f")" && : > "$f"; } 2>/dev/null || rc=1
    done
    if (( rc == 0 )); then _afd_typed_log "typed-done project=$me ids=$ids why=the consent record could not take the delivery; the marker under $(_afd_msg_dir 2>/dev/null)/.typed-done/$me/ alone refuses a replay into $me"
    else _afd_typed_log "typed-done FAILED project=${me//[[:cntrl:]]/ } ids=$ids why=neither the consent record nor the marker could be written: a replay into this project cannot be refused"; fi
    return $rc
}

# _afd_typed_log <message> — one timestamped line in the AFK/afd log the hooks write (lib-afd-msg.sh _afd_fleet_log, else the same file)
_afd_typed_log() {
    if declare -F _afd_fleet_log >/dev/null; then _afd_fleet_log "$1"
    else mkdir -p "$HOME/.claude/logs" 2>/dev/null; echo "$(date +%Y-%m-%dT%H:%M:%S%z) $1" >> "$HOME/.claude/logs/afk.log" 2>/dev/null; fi
    return 0
}

# afd_typed_record — see the header. 0 when every valid id is on record (or there was nothing to record); 1 when NOTHING was
# written for ids that were given — an invalid source or target, or a record that could not be written (batch19 re-review
# LOW-new, fail closed): the caller must then not count the batch as recorded (afd-idle-wake.sh leaves RECORDED empty), and the
# failure stands in the AFK log with the ids, so the line is not lost silently.
afd_typed_record() {
    local src="${1:-}" target="${2:-}" f rc=0 ids
    (( $# >= 3 )) || return 0
    shift 2; ids=$(IFS=,; echo "$*"); ids="${ids//[^0-9,]/}"
    if ! [[ "$src" =~ ^[a-z][a-z-]{0,31}$ && "$target" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ ]]; then
        _afd_typed_log "typed-record FAILED source=${src//[[:cntrl:]]/ } target=${target//[[:cntrl:]]/ } ids=$ids why=invalid source or target: nothing recorded"
        return 1
    fi
    f=$(_afd_typed_consent_file)
    ( umask 077; mkdir -p "$(dirname "$f")" && _python3 -I -c '
import datetime, json, re, sys
f, src, target = sys.argv[1], sys.argv[2], sys.argv[3]
ids = [i for i in sys.argv[4:] if re.fullmatch(r"[1-9][0-9]{0,14}", i, re.ASCII)]
if ids:
    now = datetime.datetime.now().isoformat(timespec="seconds")
    with open(f, "a") as out: out.write("".join(json.dumps({"time": now, "source": src, "ref": "m" + i, "target": target}) + "\n" for i in ids))' "$f" "$src" "$target" "$@" ) 2>/dev/null || rc=$?
    (( rc == 0 )) && [[ -f "$f" ]] && _afd_typed_seen_stamp "$f"   # CFG-1812: a record now exists — its deletion is "gone", not "free"
    (( rc == 0 )) && return 0
    _afd_typed_log "typed-record FAILED source=$src target=$target ids=$ids why=$f could not be written (rc $rc): not counted as recorded"
    return 1
}

afd_typed_fwd_ok() {
    local me="${1:-}" t p age r g text sent id max; max=$(afd_typed_fwd_max_age)
    AFD_TYPED_REASON=""
    IFS=$'\x1f' read -r t p age r g text sent id <<< "${2:-}"
    [[ "$id" =~ ^[1-9][0-9]{0,14}$ ]] || { AFD_TYPED_REASON="the server row has no message id"; return 1; }
    # its own @tag or Reply already names this project: ordinary delivery — the ordinary checks decide (a forward never
    # re-types an old message into the session it was meant for)
    if [[ -n "$g$r" ]] && afd_typed_target_ok "$me" "$g" "$r"; then AFD_TYPED_REASON="its own pointer names $me"; return 2; fi
    if ! [[ "$sent" =~ ^[0-9]{1,12}$ ]]; then AFD_TYPED_REASON="#$id has no Telegram send time (tg_date) on the server"; return 1; fi
    if (( 10#$sent > max )); then AFD_TYPED_REASON="#$id was sent $sent s ago, over AFD_TYPED_FWD_MAX_AGE $max s"; return 1; fi
    _afd_typed_used "$id" "$me"; case $? in
        0) AFD_TYPED_REASON="#$id counts as used for $me (the consent record: ${AFD_TYPED_USED_WHY:-typed, delivered or used as an answer}): never twice into the same session"; return 1 ;;
        2) AFD_TYPED_REASON="#$id cannot be judged yet: ${AFD_TYPED_USED_WHY} — held for the next Stop"; return 3 ;;   # round 3: the server silent
    esac
    AFD_TYPED_REASON=""
    return 0
}

afd_typed_refusal_kind() {
    local rc="${1:-}" r="${2:-}"
    [[ "$rc" == 2 ]] && { echo structural; return 0; }
    [[ "$rc" == 3 ]] || { echo ""; return 0; }
    case "$r" in
        *"no tmux pane"*|*"without a session record"*|*"no remote-session-nudge.sh"*|*"no live claude session"*|*"could not be typed into"*|*"is never typed"*|*Usage*|*"Linux/WSL only"*) echo structural ;;
        *" is busy"*|*"background agents"*|*"a turn began"*) echo busy ;;
        *) echo idle ;;
    esac
}

# Tries of a forwarded line the typer refused: <msg dir>/.fwd-tries/<id> = "<tries> <first try epoch>"; a relayed answer's
# (CFG-1809 (b)) are keyed by its Q-ID (^Q-[A-Za-z0-9-]{1,40}$, file-name safe) the same way
_afd_typed_fwd_file() { [[ "${1:-}" =~ ^([1-9][0-9]{0,14}|Q-[A-Za-z0-9-]{1,40})$ ]] && echo "$(_afd_msg_dir)/.fwd-tries/$1"; }
afd_typed_fwd_try() {
    local f n=0 first
    f=$(_afd_typed_fwd_file "$1") || return 1
    first=$(date +%s)
    [[ -f "$f" ]] && read -r n first < "$f" 2>/dev/null
    [[ "$n" =~ ^[0-9]+$ ]] || n=0
    [[ "$first" =~ ^[0-9]+$ ]] || first=$(date +%s)
    mkdir -p "$(dirname "$f")" 2>/dev/null && echo "$(( n + 1 )) $first" > "$f"
}
afd_typed_fwd_due() {
    local f n first
    f=$(_afd_typed_fwd_file "$1") || return 1
    [[ -f "$f" ]] && read -r n first < "$f" 2>/dev/null || return 1
    [[ "$n" =~ ^[0-9]+$ && "$first" =~ ^[0-9]+$ ]] || return 1
    (( n >= ${AFD_TYPED_FWD_TRIES:-3} || $(date +%s) - first >= ${AFD_TYPED_FWD_WINDOW:-1800} ))
}
afd_typed_fwd_clear() { local f; f=$(_afd_typed_fwd_file "$1") && rm -f "$f" "$f.held"; return 0; }

# afd_typed_server_answers <id> — 0 when the server answers for #<id> at all: a row, or "no such row" (the CLI's exit 4); 1 when it
# does not (unreachable, a timeout, no CLI). Round 3 of the batch19 re-review: a verdict the server GAVE (a binding to a question it
# has no row for is not the receiving project's) is told from one it could not give (the line is held, never typed unverified, never
# dropped). The deployed CLI only, as _afd_server_fetch.
afd_typed_server_answers() {
    local cli="$HOME/.local/bin/afd" rc=0
    [[ "${1:-}" =~ ^[1-9][0-9]{0,14}$ && -x "$cli" ]] || return 1
    timeout -k 2 "${AFD_SERVER_MSG_TIMEOUT:-12}" "$cli" message --id "$1" >/dev/null 2>&1 </dev/null || rc=$?
    (( rc == 0 || rc == 4 ))
}

# afd_typed_fwd_held <id> — a forwarded line held because the server did not answer (round 3): stamps the FIRST hold
# (<msg dir>/.fwd-tries/<id>.held, an epoch) and is 0 once the hold has lasted AFD_TYPED_FWD_MAX_AGE (default 21600 s) — the 6-h cap
# measured locally, for the case where the message row itself cannot be read and its tg_date is out of reach. No try is counted;
# afd_typed_fwd_clear removes the stamp with the tries.
afd_typed_fwd_held() {   # <id> [<min epoch>] — CFG-1809 (b) review LOW-3: a stamp earlier than <min> (the answer's own time; a planted epoch 0) is no first hold
    local f first now max min="${2:-0}"; max=$(afd_typed_fwd_max_age)
    f=$(_afd_typed_fwd_file "$1") || return 1; f="$f.held"; now=$(date +%s)
    [[ "$min" =~ ^[0-9]{1,12}$ ]] || min=0
    { [[ -f "$f" ]] && read -r first < "$f" 2>/dev/null && [[ "$first" =~ ^[0-9]{1,12}$ ]] && (( first >= min )); } || { first=$now; mkdir -p "$(dirname "$f")" 2>/dev/null && echo "$first" > "$f"; }
    (( now - first >= max ))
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
    local why="${5:-}" fwd="${6:-}" relay="${7:-}" msg
    why="${why//[[:cntrl:]]/ }"; fwd="${fwd//[^0-9,]/}"; relay="${relay//[^A-Za-z0-9,-]/}"
    msg="typed-prompt project=${1:-?} pid=${2:-?} ids=${3:-none} rc=${4:-?}${fwd:+ fwd=$fwd}${relay:+ relay=$relay}${why:+ why=$why}"
    _afd_typed_log "$msg"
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
    local pid="$1" line="$2" ordered="$3" me="${4:-}" ids="${5:-}" fwd="${6:-}" relay="${7:-}" sh="" tries="${AFD_TYPED_BUSY_TRIES:-3}" gap="${AFD_TYPED_BUSY_GAP:-2}" i rc=3 err verdict=3 lead
    AFD_TYPED_REASON="" AFD_TYPED_KIND=""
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
    (( verdict == 3 )) && AFD_TYPED_KIND=$(afd_typed_refusal_kind "$rc" "$AFD_TYPED_REASON")
    [[ -n "$me" ]] && afd_typed_audit "$me" "$pid" "$ids" "$verdict" "$AFD_TYPED_REASON" "$fwd" "$relay"
    return "$verdict"
}
