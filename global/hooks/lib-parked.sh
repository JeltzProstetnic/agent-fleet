#!/usr/bin/env bash
# lib-parked.sh — parked decisions: the user's return and the record of their answers (CFG-1430). Sourced
# existence-guarded by lib-dnd.sh (so by afk-deactivate.sh §1c, afd-idle-wake.sh, afd-relay.sh, afd-ask.sh) and by
# lib-afd-msg.sh (the Telegram side). Pure bash: nothing is spawned unless a session is actually told to ask, or DND
# ends while AFK stays on (one afd notify).
#
# A session parks a decision only the user can make — under DND, or a looping session's AFK question that timed out
# (AFK_PARKED) — under `## Parked decisions` in its handover with a stable ID (session-care.md §Loop 7-8): `Q-` and the
# WHOLE token after it — letters, digits and hyphens, case as written, any length (the owner, Q-1430-C2: "why would longer IDs
# lead to answers not being recorded??? Sounds like 90ies technology....") — the ID is the AskUserQuestion header when
# it is asked (parked-answer-record.sh reads the header only; parked-header-check.sh refuses a question whose text
# names an open ID without it as header). Q-1430-RULE, Q-CFG-PXLIVE, Q-PORTFOLIO-HOME, Q-alpha-3; Q-1430-RULE,
# Q-1430-RULE2 and Q-1430 are three. CFG-1257 asked them at DND_END alone. The owner 2026-12-10 ("stale parked
# decisions and parked decisions not addressed despite user back") found a project showing six the owner had answered in
# AFOS hours before; on 2026-12-11 the owner settled the design (Q-1430-B2/B3/B7/B8, C1-C3). So, now:
#   1. The user's RETURN asks every open one: `afk off` (console or Telegram; lib-dnd.sh / lib-afd-msg.sh stamp
#      ~/.afd-back "<epoch> afk-off"), or DND's end while AFK is off (~/.afd-dnd.end, lib-dnd.sh). With AFK off a
#      session asks as it always would, so an own message is never a return (B2: "if afk is off, why would 30min of
#      silence be required for what????"). The PROJECT holding OPEN parked decisions gets USER_BACK once per stamp — one
#      of its sessions, marker user-back.<cwd> (B8: first session only), so a loop round's fresh session is not asked
#      the same return again (DND_END stays once per session, marker dnd-end.<sid>; the newer stamp gives the wording;
#      afd-idle-wake.sh wakes an idle session the same way) — and only within PARKED_BACK_MAX_AGE s (7200) of the
#      stamp: an old return is never replayed at a startup turn. Nothing is asked while DND is on, and nothing while
#      AFK is on (session-care.md §Run 17): a stamp that exists waits unconsumed for `afk off`.
#   2. DND ending while AFK STAYS on (B7): the sessions ask nothing. lib-dnd.sh marks that end stamp `afk` (superseded by
#      the user's later return: never DND_END) and calls parked_dnd_end_notice — ONE Telegram line, tagged with the
#      project that ended DND, naming every git repo under AFD_PROJECT_ROOTS that holds open parked decisions, with
#      its count, asking for a plain-text Reply (the owner, Q-1430-C1: "i am talking to an llm, right? so why can i not
#      just answer in plain text???" — no keyword). The Reply routes to that project (CFG-838, the leading tag); the session
#      gets it with the notice's text and a PARKED_REPLY hint (parked_reply_hint — the id and text are recorded in
#      $PARKED_STATE_D/dnd-end-notice, the server delivers neither), reads the user's words and, when they mean now, runs
#      `afx parked ask-now` (setup/scripts/parked.sh → parked_user_back ask-now): ~/.afd-back "<epoch> ask-now", the one
#      return delivered WHILE AFK is on — the session asks with AskUserQuestion and the AFK relay takes it to Telegram.
#      No reply, or words meaning wait: they wait for afk off.
#   3. An ANSWERED one is closed by the record parked-answer-record.sh (PostToolUse on AskUserQuestion) leaves at
#      $LOOP_STATE_DIR/parked-answered/<ID> ("<epoch> <project>" + the answer) — the one path every answer takes: the
#      built-in box, the AFOS card, a console line, the Telegram relay — and by that hook striking the entry through
#      in the handover itself (CFG-1430 d). Here and in AFOS (nightcare.py answered_ids) only an unstruck ID without a
#      record for its project is open, so the count is right the moment the user answers; the line names answered
#      ones still listed so the session strikes them (PARKED_STALE when nothing is open). A struck-through item
#      (~~…~~) and a settled file (Action: reference / Work status=done) are not open either — as AFOS reads them
#      (CFG-1329). An item without an ID is open and cannot be matched to an answer (parked-format-check.sh rejects it).
# Knobs: LOOP_STATE_DIR (default ~/.afd-loop.d: the markers and the record), PARKED_BACK_MAX_AGE (s), CARE_LOG, AFD_CLI,
# AFD_PROJECT_ROOTS (the repos the notice counts; lib-afd-msg.sh's set), PARKED_NOTIFY_TIMEOUT (s, default 10).

: "${PARKED_BACK_MAX_AGE:=7200}"   # s: a return stamp older than this is not delivered any more
: "${PARKED_NOTIFY_TIMEOUT:=10}"   # s: the bound on the one afd notify of parked_dnd_end_notice
parked_paths() {
    PARKED_BACK="$HOME/.afd-back" PARKED_AFK_F="$HOME/.afd-afk"
    PARKED_DND_F="$HOME/.afd-dnd" PARKED_DND_END="$HOME/.afd-dnd.end"
    PARKED_STATE_D="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}" PARKED_ANS_D="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}/parked-answered"
    PARKED_LOG="${CARE_LOG:-$HOME/.claude/logs/afk.log}" PARKED_CLI="${AFD_CLI:-$HOME/.local/bin/afd}"
}
_parked_log() { local ts; printf -v ts '%(%Y-%m-%dT%H:%M:%S%z)T' -1; mkdir -p "${PARKED_LOG%/*}" 2>/dev/null; echo "$ts $*" >> "$PARKED_LOG" 2>/dev/null || true; }

# parked_user_back <by> — the user's return, stamped at once: afk-off (a typed or Telegram `afk off`), or ask-now (the
# Telegram reply `ask` to the DND-end line — the one return delivered while AFK is on)
parked_user_back() {
    local now; parked_paths; printf -v now '%(%s)T' -1
    echo "$now ${1:-afk-off}" > "$PARKED_BACK" 2>/dev/null
    _parked_log "user-back by=${1:-afk-off}"
}

# _parked_settled <file> — 0 when the file's header says its decisions are settled (nightcare.py settled, CFG-1329)
_parked_settled() {
    head -n 12 "$1" 2>/dev/null | grep -qiE '^(<!--[[:space:]]*)?Action:[[:space:]]*reference\b|<!--[[:space:]]*Work:[^>]*\bstatus[[:space:]]*=[[:space:]]*done\b'
}

# _parked_item <text> — 0 for an item, PARKED_ITEM_ID its ID ("" without one): the item's first word when it is `Q-` plus
# the whole token (letters, digits, hyphens; case as written; trailing hyphens dropped); 1 for a struck-through one or a "none"
_parked_item() {
    local s="${1#"${1%%[![:space:]]*}"}" l
    PARKED_ITEM_ID=""
    [[ -n "$s" ]] || return 1
    [[ "$s" =~ ^[[:space:]*_\`]*~~ ]] && return 1
    l="${s,,}"
    [[ "$l" =~ ^\(?[[:space:]]*(none|nothing|n/a|—|-)[[:space:]]*\)?\.?$ ]] && return 1
    [[ "$s" =~ ^[^A-Za-z0-9]*(Q-[A-Za-z0-9-]*[A-Za-z0-9]) ]] && PARKED_ITEM_ID="${BASH_REMATCH[1]}"
    return 0
}

# _parked_items_of <file> <project> — the items under the file's `## Parked decisions` (bullets and sub-headings, until a
# heading of the same level or higher): open IDs into PARKED_OPEN, ID-less ones counted in PARKED_NOID, answered ones
# still listed into PARKED_DONE ("ID (answer, HH:MM)"); 0 when the file held any item at all
_parked_items_of() {
    local line l level=0 item any=0 e p ans hhmm
    while IFS= read -r line || [[ -n "$line" ]]; do
        if (( level == 0 )); then
            l="${line,,}"
            [[ "$l" =~ ^(##+)[[:space:]]+parked[[:space:]]decisions ]] && level=${#BASH_REMATCH[1]}
            continue
        fi
        if [[ "$line" =~ ^(#+)[[:space:]] ]]; then
            (( ${#BASH_REMATCH[1]} <= level )) && break
            item="${line#"${BASH_REMATCH[0]}"}"
        elif [[ "$line" =~ ^[-*+][[:space:]] ]]; then item="${line:2}"
        else continue; fi
        _parked_item "$item" || continue
        any=1
        if [[ -z "$PARKED_ITEM_ID" ]]; then PARKED_NOID=$(( PARKED_NOID + 1 )); continue; fi
        e="" p="" ans=""
        [[ -f "$PARKED_ANS_D/$PARKED_ITEM_ID" ]] && { read -r e p; IFS= read -r ans; } < "$PARKED_ANS_D/$PARKED_ITEM_ID" 2>/dev/null
        if [[ "$e" =~ ^[0-9]+$ && ( -z "$p" || "$p" == "$2" ) ]]; then
            [[ " $PARKED_DONE_IDS " == *" $PARKED_ITEM_ID "* ]] && continue
            PARKED_DONE_IDS="${PARKED_DONE_IDS:+$PARKED_DONE_IDS }$PARKED_ITEM_ID"
            printf -v hhmm '%(%H:%M)T' "$e"
            PARKED_DONE="${PARKED_DONE:+$PARKED_DONE, }$PARKED_ITEM_ID (${ans:-answered}, $hhmm)"
        elif [[ " $PARKED_OPEN " != *" $PARKED_ITEM_ID "* ]]; then
            PARKED_OPEN="${PARKED_OPEN:+$PARKED_OPEN }$PARKED_ITEM_ID"
        fi
    done < "$1"
    (( any ))
}

# parked_scan <cwd> — the project's parked decisions from the files DND's end reads (docs/pending-*.md, next-session-task.md,
# session-context.md): PARKED_FILES (those holding items, relative, comma-separated), PARKED_OPEN (open IDs, space-separated),
# PARKED_NOID (open items without an ID), PARKED_DONE (answered ones still listed); 0 when anything is open
parked_scan() {
    local LC_ALL=C f proj
    PARKED_FILES="" PARKED_OPEN="" PARKED_NOID=0 PARKED_DONE="" PARKED_DONE_IDS=""
    parked_paths
    [[ -n "${1-}" && -d "$1" ]] || return 1
    proj="${1%/}"; proj="${proj##*/}"
    for f in "$1"/docs/pending-*.md "$1"/next-session-task.md "$1"/session-context.md; do
        [[ -f "$f" ]] && grep -qiE '^##+[[:space:]]+Parked decisions' "$f" 2>/dev/null || continue
        _parked_settled "$f" && continue
        _parked_items_of "$f" "$proj" && PARKED_FILES="${PARKED_FILES:+$PARKED_FILES, }${f#"$1"/}"
    done
    [[ -n "$PARKED_OPEN" || "$PARKED_NOID" -gt 0 ]]
}

# _parked_line <kind dnd|back> <by> <epoch> — PARKED_ASK_LINE from parked_scan's results: DND_END / USER_BACK naming the
# open IDs (ask them), PARKED_STALE when only answered ones are still listed (strike them), nothing without items
_parked_line() {
    local when how open
    PARKED_ASK_LINE=""
    [[ -n "$PARKED_FILES" ]] || return 0
    printf -v when '%(%H:%M)T' "$3"
    if [[ -n "$PARKED_OPEN" || "$PARKED_NOID" -gt 0 ]]; then
        open="${PARKED_OPEN// /, }"
        (( PARKED_NOID )) && open="${open:+$open and }$PARKED_NOID without an ID"
        if [[ "$1" == dnd ]]; then how="DND_END: DND ended at $when (by ${2:-the user})."
        elif [[ "$2" == ask-now ]]; then how="USER_BACK: the user asked on Telegram at $when for the open parked decisions now (afx parked ask-now); with AFK on each AskUserQuestion goes to Telegram by itself (the relay)."
        else how="USER_BACK: the user is back (afk off at $when)."; fi
        PARKED_ASK_LINE="$how You hold parked decisions ($PARKED_FILES; open: $open): ask them one by one with AskUserQuestion — the stable ID as the question's header (nothing else in it), the question, its options, your recommendation first — before your next piece of work; parked-answer-record.sh settles each answered one in ## Parked decisions itself (struck through), do not edit the section for it.${PARKED_DONE:+ Already answered but still listed: $PARKED_DONE — strike them through (the recorder could not).}"
    elif [[ -n "$PARKED_DONE" ]]; then
        PARKED_ASK_LINE="PARKED_STALE: nothing is open, but $PARKED_FILES still list answered parked decisions: $PARKED_DONE — strike them through in ## Parked decisions (the recorder could not)."
    fi
    return 0
}

# parked_ask_check <sid> <cwd> — PARKED_ASK_LINE when <cwd> holds parked decisions and there is a DND end this SESSION has
# not seen (marker dnd-end.<sid>, CFG-1257: once per session) or a return of the user this PROJECT has not seen (marker
# user-back.<cwd>: once per project, B8), no older than PARKED_BACK_MAX_AGE. Nothing while DND is on. Nothing while AFK is
# on (session-care.md §Run 17) — the stamps wait, unconsumed, for `afk off` — except an ask-now return, which the user
# asked for on Telegram. A DND end marked `afk` (it ended while AFK stayed on) is only marked seen, never asked: the
# user's return covers it. Both pending stamps are consumed together; the newer gives the wording.
parked_ask_check() {
    local now ed="" by="" flag="" e2="" by2="" kind="" e="" seen="" md mb afk=0
    PARKED_ASK_LINE=""
    parked_paths
    [[ -n "${1-}" && -n "${2-}" && ! -f "$PARKED_DND_F" ]] || return 0
    [[ -f "$PARKED_AFK_F" ]] && afk=1
    printf -v now '%(%s)T' -1
    md="$PARKED_STATE_D/dnd-end.${1//[^A-Za-z0-9_-]/_}" mb="$PARKED_STATE_D/user-back.${2//[^A-Za-z0-9_-]/_}"
    { read -r ed by flag < "$PARKED_DND_END"; } 2>/dev/null; [[ "$ed" =~ ^[0-9]+$ ]] || ed=""
    seen=""; { read -r seen < "$md"; } 2>/dev/null; [[ -n "$ed" && "$seen" != "$ed" ]] || ed=""       # seen by this session
    { read -r e2 by2 < "$PARKED_BACK"; } 2>/dev/null; [[ "$e2" =~ ^[0-9]+$ ]] && (( now - e2 <= PARKED_BACK_MAX_AGE )) || e2=""
    seen=""; { read -r seen < "$mb"; } 2>/dev/null; [[ -n "$e2" && "$seen" != "$e2" ]] || e2=""       # seen by this project
    if [[ -n "$ed" && "$flag" == afk ]]; then   # DND ended while AFK stayed on: superseded by the user's return, never DND_END
        mkdir -p "$PARKED_STATE_D" 2>/dev/null; echo "$ed" > "$md" 2>/dev/null; ed=""
    fi
    if (( afk )) && ! [[ -n "$e2" && "$by2" == ask-now ]]; then return 0; fi   # under AFK the stamps wait for afk off
    [[ -n "$ed" || -n "$e2" ]] || return 0
    mkdir -p "$PARKED_STATE_D" 2>/dev/null
    if [[ -n "$ed" ]] && echo "$ed" > "$md" 2>/dev/null; then kind=dnd e="$ed"; fi
    if [[ -n "$e2" ]] && echo "$e2" > "$mb" 2>/dev/null && { [[ -z "$kind" ]] || (( e2 > ed )); }; then kind=back e="$e2" by="$by2"; fi
    [[ -n "$kind" ]] || return 0
    parked_scan "$2"
    _parked_line "$kind" "$by" "$e"
    return 0
}

# parked_open_hint <cwd> — PARKED_HINT_LINE on EVERY turn while <cwd>'s project holds open parked decisions and AFK and DND are
# both off (lrn 2026-12-18: a session asked them under other headers, then said "nothing to do" with four still open); empty
# otherwise. The answer recorder settles only a question whose header is the ID, so the line says so.
parked_open_hint() {
    local n open
    PARKED_HINT_LINE=""
    parked_paths
    [[ -n "${1-}" && ! -f "$PARKED_DND_F" && ! -f "$PARKED_AFK_F" ]] || return 0
    parked_scan "$1" || return 0
    open="${PARKED_OPEN// /, }"; n=0; [[ -n "$PARKED_OPEN" ]] && n=$(wc -w <<<"$PARKED_OPEN")
    (( PARKED_NOID )) && { open="${open:+$open and }$PARKED_NOID without an ID"; n=$(( n + PARKED_NOID )); }
    PARKED_HINT_LINE="PARKED_OPEN: $n open parked decision$( (( n == 1 )) || echo s) ($open) in $PARKED_FILES — ask each with AskUserQuestion, its whole ID as the question's header (no other header settles it), before you report there is nothing to do."
    return 0
}

# parked_fleet_open — PARKED_FLEET = "<project> <n>, …" for every git repo directly under AFD_PROJECT_ROOTS (space-separated
# dirs, default $HOME: lib-afd-msg.sh's project set, the one a Telegram @tag reaches) holding open parked decisions,
# by name; PARKED_FLEET_N their sum. 0 when any is open.
parked_fleet_open() {
    local r d n name
    PARKED_FLEET="" PARKED_FLEET_N=0
    for r in ${AFD_PROJECT_ROOTS:-$HOME}; do
        [[ -d "$r" ]] || continue
        for d in "$r"/*/; do
            [[ -d "$d" && -e "${d}.git" ]] || continue
            parked_scan "${d%/}" || continue
            n=$(( $(wc -w <<< "$PARKED_OPEN") + PARKED_NOID ))
            (( n )) || continue
            name="${d%/}"; name="${name##*/}"
            PARKED_FLEET="${PARKED_FLEET:+$PARKED_FLEET, }$name $n"; PARKED_FLEET_N=$(( PARKED_FLEET_N + n ))
        done
    done
    (( PARKED_FLEET_N ))
}

# parked_dnd_end_notice <by> [project] — DND ended while AFK stays on (lib-dnd.sh dnd_end_extras, B7): the sessions ask
# nothing; ONE Telegram line, tagged [<project>] (the session that ended DND, so CFG-838 routes the user's Reply back to
# it), names every project holding open parked decisions with its count and asks for a plain-text Reply (C1: no keyword).
# The notification id and the text are recorded ($PARKED_STATE_D/dnd-end-notice: "<id> <epoch>", then the text) so
# parked_reply_hint recognises the Reply and can show what it answered. Nothing is sent when nothing is open
# anywhere. PARKED_NOTICE_LINE tells the console what happened (empty when nothing was open). Bounded by
# PARKED_NOTIFY_TIMEOUT; a failed send is said and logged.
parked_dnd_end_notice() {
    local msg out rc=0 id="-" now
    PARKED_NOTICE_LINE=""
    parked_paths
    parked_fleet_open || { _parked_log "dnd-end-notice by=${1:-?} open=0 sent=no"; return 0; }
    msg="[${2:-fleet}] DND ended (by ${1:-the user}); AFK stays on, so nothing is asked. Open parked decisions: $PARKED_FLEET. Reply to this message if you want them asked here on Telegram now (a session reads your words); otherwise they wait for afk off."
    if [[ -x "$PARKED_CLI" ]]; then
        out=$(timeout -k 2 "$PARKED_NOTIFY_TIMEOUT" "$PARKED_CLI" notify all "$msg" --channel telegram --type info 2>&1) || rc=$?
        [[ "$out" =~ Notification\ #([0-9]+) ]] && id="${BASH_REMATCH[1]}"
    else rc=127; fi
    if (( rc == 0 )); then
        printf -v now '%(%s)T' -1
        mkdir -p "$PARKED_STATE_D" 2>/dev/null; printf '%s %s\n%s\n' "$id" "$now" "$msg" > "$PARKED_STATE_D/dnd-end-notice" 2>/dev/null
    fi
    _parked_log "dnd-end-notice by=${1:-?} open=$PARKED_FLEET_N rc=$rc id=$id"
    if (( rc == 0 )); then PARKED_NOTICE_LINE="nothing is asked now: one Telegram line (#$id) lists the open parked decisions ($PARKED_FLEET) and asks the user to reply in their own words; the Reply reaches this project with a PARKED_REPLY hint — run afx parked ask-now when the words mean now, else they wait for afk off."
    else PARKED_NOTICE_LINE="nothing is asked now, and the Telegram line listing the open parked decisions ($PARKED_FLEET) could NOT be sent (afd notify rc $rc) — send it: afd notify all \"$msg\" --channel telegram"; fi
    return 0
}

# parked_reply_hint <messages (afd JSON lines)> — PARKED_REPLY_LINE when one of them is the user's Telegram Reply to the
# DND-end notice this machine recorded (its reply_to is the notice's notification id): the notice's text — the server
# delivers a Reply with reply_to and reply_to_project, never the replied-to text — and the one command for "now". The
# session decides from the user's words (C1). 0 when set; 1 otherwise. Pure bash.
parked_reply_hint() {
    local id="" e="" text="" f
    PARKED_REPLY_LINE=""
    parked_paths; f="$PARKED_STATE_D/dnd-end-notice"
    [[ -n "${1-}" && -f "$f" ]] || return 1
    { read -r id e; IFS= read -r text; } < "$f" 2>/dev/null
    [[ "$id" =~ ^[0-9]+$ ]] || return 1
    [[ "$1" =~ \"reply_to\"[[:space:]]*:[[:space:]]*\"?${id}\"?([^0-9]|$) ]] || return 1
    PARKED_REPLY_LINE="PARKED_REPLY: the message above that replies to #$id answers your DND-end line \"$text\" — decide from the user's words: when they mean ask now, run afx parked ask-now (every project holding open parked decisions gets USER_BACK on its next turn, idle sessions are woken, and with AFK on the relay takes each AskUserQuestion to Telegram); when they mean wait, do nothing — they are asked at afk off. Answer the user either way: afd notify all \"[<project>] …\" --channel telegram."
    return 0
}
