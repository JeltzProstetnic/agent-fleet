#!/usr/bin/env bash
# UserPromptSubmit hook: deactivate AFK + inject pending Telegram messages
# stdout from this hook IS added to Claude's context.
# CRITICAL: This hook runs on EVERY Enter press. It MUST be fast.
# Any network call MUST have a timeout — a hang here = "Interrupted..." for the user.
#
# CFG-770: AFK stays on through console typing until the user says "afk off"
# (decided 2026-10-18). Task notifications, subagent hand-backs, cross-session messages
# and scheduled fires also fire UserPromptSubmit and never end AFK, whatever they quote
# (hook_prompt_is_synthetic, lib-hook-stdin.sh). Every deactivation is logged to
# ~/.claude/logs/afk.log.
#
# CFG-1021: a typed `care` / `care off` that is the WHOLE message arms or ends session caretaking
# (§1b, lib-care.sh, its own state ~/.afd-care that AFK never changes); a Telegram-only
# `care off` ends it too (lib-afd-msg.sh).
#
# CFG-1036: §0 prints AFK_CHANGED / DND_CHANGED once when another session, Telegram or a shell
# switched a mode since this session's last turn (lib-afd-mode.sh); a switch this hook makes
# itself (§1, §1c, §2) is recorded for this session, not echoed back.
#
# CFG-1035: a typed `dnd` / `dnd on` / `dnd off` that is the WHOLE message switches DND through
# `afd dnd on|off` (§1c), which holds every afd notify until the digest at dnd off; a Telegram
# message that is only one of those does the same (lib-afd-msg.sh).
#
# CFG-1257: `dnd` also switches AFK on, DND ends on the user's first message that is not only a quick
# command (restoring AFK), and a session holding parked decisions then gets DND_END (lib-dnd.sh, §1c);
# a typed `loop [limits]` / `loop off` that is the WHOLE message arms or ends a self-restarting session
# (lib-loop.sh, §1d, its own state ~/.afd-loop.d/<claude pid>); Telegram `loop off` ends loops (lib-afd-msg.sh).
#
# CFG-1363: a line typed while THIS session's AskUserQuestion relay (afd-relay.sh) waits for a Telegram answer is
# that answer (§1e, lib-afd-console.sh): the relay blocks in PreToolUse, no picker is up, and this hook fires at
# once for a line typed meanwhile (measured 2026-12-08). AFOS's lines arrive the same way (remote-session.sh).
#
# CFG-1430: the user's return — a typed `afk off` (§1, AFK_OFF_NOW; a Telegram one in lib-afd-msg.sh) — stamps ~/.afd-back
# (lib-parked.sh), and the project holding OPEN parked decisions is told USER_BACK once per return (idle ones woken by
# afd-idle-wake.sh; never while AFK is on), as DND_END did for DND's end alone; an own message is not a return (the
# owner 2026-12-11, Q-1430-B2). DND ending while AFK stays on asks nothing: one Telegram line with the open counts goes out
# (lib-parked.sh), tagged with this project; his plain-text Reply comes back here as a Telegram message with a PARKED_REPLY
# hint (§2, parked_reply_hint) and this session decides — `afx parked ask-now` is the return delivered under AFK (the
# owner, Q-1430-C1: no keyword). Answered ones are closed — and struck through in the handover — by parked-answer-record.sh.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

AFD_CLI="${HOME}/.local/bin/afd"
AFK_LOG="$HOME/.claude/logs/afk.log"

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
# One field of the hook input JSON (bash 3.2 compatible: no NUL-split array read).
_field() {
  printf '%s' "$INPUT" | _python3 -I -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
v = d.get(sys.argv[1], "") if isinstance(d, dict) else ""
sys.stdout.write(v if isinstance(v, str) else "")' "$1" 2>/dev/null
}
PROMPT=$(_field prompt)
CWD=$(_field cwd)
[[ -n "$CWD" ]] || CWD="$PWD"

source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-msg.sh" 2>/dev/null || true
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-typed.sh" 2>/dev/null || true  # afd_typed_record (CFG-1809 MED-1); without it nothing is recorded
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-relay.sh" 2>/dev/null || true  # afd_relay_notice (CFG-1809 (b)); without it relay lines stay queued unnamed
source "$(dirname "${BASH_SOURCE[0]}")/lib-hook-stdin.sh" 2>/dev/null || true  # hook_prompt_is_synthetic
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-console.sh" 2>/dev/null || true  # §1e (CFG-1363); without it nothing changes
ME=$(afd_project_of "$CWD" 2>/dev/null || basename "$CWD")
SID=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"

# --- 0. CFG-1036: a mode switch made elsewhere since this session's last turn ---
# Without the lib (a partial deploy) nothing is reported and nothing else changes.
_mode_seen() { declare -F afd_mode_seen >/dev/null && afd_mode_seen "$SID" "$1"; return 0; }   # <afk|dnd>: only the mode this hook switched
if source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-mode.sh" 2>/dev/null && declare -F afd_mode_check >/dev/null; then
  afd_mode_check "$SID"
  [[ -n "$AFD_MODE_LINES" ]] && echo "$AFD_MODE_LINES"
  if declare -F afd_mode_held_note >/dev/null; then   # held DND messages a cut-short dnd off never sent
    afd_mode_held_note "$SID"
    [[ -n "$AFD_MODE_HELD" ]] && echo "$AFD_MODE_HELD"
  fi
fi

# --- 1. Only a typed "afk off" ends AFK ---
# A harness-delivered turn never does, whatever it quotes: hand-backs, notifications,
# cross-session messages, and scheduled fires, known by the payload's `source` or a cron
# the Stop hook recorded. The test is shared with context-budget.sh's detectors (CFG-911).
# A partial deploy keeps a text test: an older lib-hook-stdin.sh its prompt_is_synthetic,
# no lib the pre-CFG-911 inline test; either way a typed "afk off" still ends AFK.
_afk_turn_synthetic() {
  if declare -F hook_prompt_is_synthetic >/dev/null; then
    hook_prompt_is_synthetic "$INPUT"
  elif declare -F prompt_is_synthetic >/dev/null; then
    prompt_is_synthetic "$PROMPT"
  else
    [[ "$PROMPT" =~ ^[[:space:]]*\<(task-notification|cross-session-message|agent-message) ]]
  fi
}
if [[ -f "$HOME/.afd-afk" ]] \
   && printf '%s' "$PROMPT" | grep -qiE '(^|[^[:alnum:]_])afk[[:space:]]+off([^[:alnum:]_]|$)' \
   && ! _afk_turn_synthetic; then
  # CFG-1667: the switch is fleet-wide — through the CLI (the flag here, then the server, bounded); a missing or failing
  # CLI, or a server without the fleet API, still ends AFK on this machine exactly as before
  [[ -x "$AFD_CLI" ]] && timeout -k 2 8 "$AFD_CLI" afk off >/dev/null 2>&1 || true
  rm -f "$HOME/.afd-afk"
  date '+%Y-%m-%dT%H:%M:%S%z' > "$HOME/.afd-afk.off" 2>/dev/null   # the switch time, for the others (CFG-1036)
  AFK_OFF_NOW=1   # CFG-1430: the user's explicit return (§1c stamps it)
  _mode_seen afk
  mkdir -p "$(dirname "$AFK_LOG")" 2>/dev/null
  echo "$(date +%Y-%m-%dT%H:%M:%S%z) deactivated by=afk-deactivate project=$ME trigger=afk-off" >> "$AFK_LOG" 2>/dev/null
  echo "AFK mode deactivated."
fi

# --- 1b. CFG-1021: a typed `care` / `care off` (the whole message) arms or ends caretaking ---
# lib-care.sh holds the state machine; a harness-delivered turn never arms or disarms (the same
# strict test as §1). On any turn it reminds the caretaker when its watch stopped beating, and tells a
# session an active shift covers ONCE what caretaking does for it (CARETAKER_NOTICE, CFG-1638; the cwd names
# the session's label). No care file and no care command: pure bash, nothing spawned. A partial deploy
# without the lib, or a bash older than 4.2, skips this step and changes nothing else. (SID was read above.)
if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) \
   && source "$(dirname "${BASH_SOURCE[0]}")/lib-care.sh" 2>/dev/null; then
  care_on_prompt "$PROMPT" "$ME" "$SID" _afk_turn_synthetic "$CWD"
fi

# --- 1c. CFG-1035 / CFG-1257: a typed `dnd` / `dnd off` (the whole message) switches DND; DND's AFK, its end
# on the user's first other message, and DND_END for parked decisions live in lib-dnd.sh. The CLI holds the
# flag and sends the digest at off (bounded, 45 s). A harness-delivered turn never switches (the test of §1). CFG-1430: the
# same call stamps the user's return (`afk off` above) and prints USER_BACK / DND_END.
if source "$(dirname "${BASH_SOURCE[0]}")/lib-dnd.sh" 2>/dev/null && declare -F dnd_on_prompt >/dev/null; then
  dnd_on_prompt "$PROMPT" "$ME" "$SID" "$CWD" "$AFD_CLI" _afk_turn_synthetic _mode_seen "${AFK_OFF_NOW:-0}"
elif [[ "$PROMPT" =~ ^[[:space:]]*[Dd][Nn][Dd]([[:space:]]|[!.]*$) ]]; then
  echo "DND: FAILED — lib-dnd.sh is missing beside afk-deactivate.sh (partial deploy), so DND is unchanged; run bash ~/cfg-agent-fleet/sync.sh deploy."
fi

# --- 1c'. lrn 2026-12-18: open parked decisions are named on EVERY turn while AFK and DND are off (lib-parked.sh), not
# only at DND's end or the user's return; a harness-delivered turn gets nothing.
if declare -F parked_open_hint >/dev/null && ! _afk_turn_synthetic; then
  parked_open_hint "$CWD"
  [[ -n "$PARKED_HINT_LINE" ]] && echo "$PARKED_HINT_LINE"
fi

# --- 1d. CFG-1257: a typed `loop [limits]` / `loop off` (the whole message) arms or ends a self-restarting
# session (lib-loop.sh; state keyed by the claude pid, so it survives cls → /clear: a new session id is the
# next round, LOOP_ACTIVE). Every turn of a looping session checks its time and items (LOOP_END). A partial
# deploy without the lib, or a bash older than 4.2, skips this step and changes nothing else.
_TRANSCRIPT=""
[[ "$INPUT" =~ \"transcript_path\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && _TRANSCRIPT="${BASH_REMATCH[1]}"
if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) \
   && source "$(dirname "${BASH_SOURCE[0]}")/lib-loop.sh" 2>/dev/null && declare -F loop_on_prompt >/dev/null; then
  loop_on_prompt "$PROMPT" "$ME" "$SID" "$CWD" "$_TRANSCRIPT" _afk_turn_synthetic
fi

# --- 1e. CFG-1363: a line typed while this session's AFK relay waits on Telegram is the answer ---
# afd-relay.sh holds the question in PreToolUse (no picker is up) and this hook fires at once for a line typed
# meanwhile; lib-afd-console.sh hands the text to the relay's wait loop, which maps it like a Telegram reply and
# tells the model to propose afk off. A harness-delivered turn (the test of §1) and a whole-message quick command
# (`afk off` above, dnd, care, loop, re-ask, cls, end …) are never the answer. No live slot for this session:
# one file test, nothing spawned.
if declare -F afd_console_live >/dev/null && afd_console_live "$SID" >/dev/null && ! _afk_turn_synthetic; then
  afd_console_offer "$SID" "$PROMPT"
fi

# --- 1f. CFG-1589: a typed `show care` (the whole message) makes the background fleet-care session visible ---
# fleet-care.sh show: on WSL a Windows Terminal tab attached to its tmux pane, elsewhere the attach command. Pure bash test
# first (it runs on every Enter); a harness-delivered turn never runs it. FLEET_CARE_SCRIPT overrides the script (tests).
if [[ "$PROMPT" =~ ^[[:space:]]*[Ss][Hh][Oo][Ww][[:space:]]+[Cc][Aa][Rr][Ee][[:space:].!]*$ ]] && ! _afk_turn_synthetic; then
  source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null || true
  _fc_sh="${FLEET_CARE_SCRIPT:-$(_detect_config_repo 2>/dev/null)/setup/scripts/fleet-care.sh}"
  if [[ -f "$_fc_sh" ]]; then
    _fc_out=$(timeout -k 1 20 bash "$_fc_sh" show </dev/null 2>&1 | tr '\n' ' ')
  else
    _fc_out="fleet-care.sh is not deployed here ($_fc_sh missing)"
  fi
  echo "SHOW_CARE: the prompt hook ran fleet-care.sh show (CFG-1589): ${_fc_out% } — tell the user this in one line; run nothing else for it."
fi

# --- 2. Inject this project's Telegram messages (others are queued for theirs) ---
MESSAGES=""
if [[ -x "$AFD_CLI" ]]; then
  if declare -F afd_route_messages >/dev/null; then
    FOREIGN=$(afd_route_messages "$ME")
    # A waiting AskUserQuestion relay owns this project's queue (2026-10-20, #406/#408).
    afd_question_waiting "$ME" || MESSAGES=$(afd_take_messages "$ME")
    # CFG-1809 MED-1 (Q-1809-REPLAY): what this hook shows the session is recorded (source prompt), so `afd forward` of the same
    # message INTO this project is refused afterwards — never typed into a session that already got it
    if [[ -n "$MESSAGES" ]] && declare -F afd_typed_record >/dev/null; then
      _ids=(); while IFS= read -r _l; do [[ -n "$_l" ]] && _ids+=("$(afd_message_id "$_l")"); done <<< "$MESSAGES"
      # re-review round 2 LOW-1 (round 3): a record that cannot be written leaves the local marker instead (afd_typed_done_mark), so a
      # forward of the same message into this project is still refused
      afd_typed_record prompt "$ME" "${_ids[@]}" || { declare -F afd_typed_done_mark >/dev/null && afd_typed_done_mark "$ME" "${_ids[@]}"; :; }
    fi
    # CFG-1809 (a): a line `afd forward` filed is type-only — it stays queued and the idle waiter types it as the user's prompt
    # at the next Stop; here only the notice (lib-afd-pool.sh: the id and a sender that is a REGISTERED project's exact name)
    declare -F afd_forwarded_notice >/dev/null && afd_forwarded_notice "$ME"
    # CFG-1809 (b): so is a relay line (`afd relay-answer`, lib-afd-relay.sh) — the notice names the Q-ID and the relaying project only
    declare -F afd_relay_notice >/dev/null && afd_relay_notice "$ME"
    for t in $FOREIGN; do
      case "$t" in
        afk:on)  _mode_seen afk; echo "AFK switched ON from Telegram; the CLI already confirmed it there, naming the host (CFG-1662), so send no confirmation." ;;
        afk:off) _mode_seen afk; echo "AFK switched OFF from Telegram; the CLI already confirmed it there, naming the host (CFG-1662), so send no confirmation." ;;
        afk:on:noack)  _mode_seen afk; echo "AFK switched ON from Telegram, but the confirmation could not be sent. Confirm it there: afd notify all \"[$ME] AFK is on\" --channel telegram" ;;
        afk:off:noack) _mode_seen afk; echo "AFK switched OFF from Telegram, but the confirmation could not be sent. Confirm it there: afd notify all \"[$ME] AFK is off\" --channel telegram" ;;
        dnd:on)  _mode_seen dnd; echo "DND switched ON from Telegram (CFG-1035) on this machine; the CLI already told the user so, naming the host, so send no confirmation. afd notify now holds every message for one digest at dnd off; only afd notify --critical gets through. Do not ask the user: write each question into your handover with a stable ID and keep working." ;;
        dnd:off) _mode_seen dnd; echo "DND switched OFF from Telegram (CFG-1035); the digest of held messages went out. Messages and questions reach the user again." ;;
        dnd:on:noack) _mode_seen dnd; echo "DND switched ON from Telegram (CFG-1035) on this machine, but the acknowledgement could not be sent: the user does not know it took effect here. Do not message the user now; afd notify holds every message for one digest at dnd off. Do not ask: write each question into your handover with a stable ID and keep working." ;;
        dnd:off:noack) _mode_seen dnd; echo "DND switched OFF from Telegram (CFG-1035); nothing was held, and the acknowledgement could not be sent. Tell the user: afd notify all \"[$ME] DND is off\" --channel telegram" ;;
        dnd:*:failed) echo "DND switch from Telegram FAILED (${t%:failed}): afd dnd did not succeed; run afd dnd status, then tell the user: afd notify all \"[$ME] dnd switch failed - send it again\" --channel telegram" ;;
        dnd:end*) _mode_seen dnd; _mode_seen afk; echo "DND_OFF: DND ended — the user's Telegram message (the first that was not a quick command) ended it (CFG-1257); the digest of held messages went out and AFK was restored to what it was before dnd. With AFK off, sessions holding parked decisions get DND_END on their next turn and ask them one by one; with AFK still on nothing is asked — the user got one Telegram line with the open counts per project, and his Reply to it comes back here with a PARKED_REPLY hint (CFG-1430)." ;;
        loop:off:*) echo "LOOP_OFF from Telegram (CFG-1257): ${t##*:} loop(s) ended on this machine; each looping session learns it on its next turn (LOOP_END). Confirm it there: afd notify all \"[$ME] loop off: ${t##*:} loop(s) ended\" --channel telegram" ;;
        care:off) echo "CARE_OFF: caretaking switched OFF from Telegram; AFK is unchanged. The caretaker is told by its watch or on its next turn, and runs §Stop of ~/.claude/knowledge/session-care.md. Confirm it there: afd notify all \"[$ME] care is off\" --channel telegram" ;;
        care:off:owner) echo "CARE_OFF: caretaking switched OFF from Telegram; AFK is unchanged. You were the caretaker: run §Stop of ~/.claude/knowledge/session-care.md now (TaskStop the watch first). Confirm it there: afd notify all \"[$ME] care is off\" --channel telegram" ;;
        care:off:none) echo "CARE_OFF from Telegram: caretaking was not on; nothing changed. Tell it there: afd notify all \"[$ME] care was not on\" --channel telegram" ;;
        care:off:failed) echo "CARE_OFF from Telegram FAILED: the care lock was busy, caretaking is unchanged. Tell it there: afd notify all \"[$ME] care off failed (busy) - send care off again\" --channel telegram" ;;
        reask:*) IFS=: read -r _ _n _m <<< "$t"
                 echo "REASK: the user sent re-ask on Telegram; this hook re-sent $_n open AFK question(s) and a summary of $_m default decision(s) there (CFG-1034). Nothing for you to do." ;;
        # CFG-1667: the fleet modes mirrored here by this poll (switched on another machine, from Telegram or by AFOS)
        fleet:afk:on)  _mode_seen afk; echo "AFK_FLEET: AFK was switched ON elsewhere in the fleet (another machine or Telegram, CFG-1667); this machine's flag follows the server. Send no confirmation." ;;
        fleet:afk:off) _mode_seen afk; echo "AFK_FLEET: AFK was switched OFF elsewhere in the fleet (CFG-1667): the user is back; this machine's flag follows the server. Send no confirmation." ;;
        fleet:dnd:on)  _mode_seen dnd; _mode_seen afk; echo "DND_FLEET: DND switched ON fleet-wide (CFG-1667; AFK with it): afd notify holds every message for one digest per machine at dnd off; only afd notify --critical gets through. Do not ask the user: write each question into your handover with a stable ID and keep working." ;;
        fleet:dnd:off) _mode_seen dnd; _mode_seen afk; echo "DND_OFF: DND ended fleet-wide (CFG-1667); this machine's digest goes out by itself (afd dnd flush) and AFK is as it was before dnd. Sessions holding parked decisions get DND_END on their next turn. Send no confirmation." ;;
        fleet:care:on:*) echo "CARE_FLEET_ON: care switched ON fleet-wide (CFG-1667); this machine's fleet-care: ${t##*:} (armed = a fresh shift here; takeover = a dead caretaker's shift taken; held = a live caretaker already holds this machine's shift; starting = fleet-care is being started and arms itself; none = no fleet-care script on this machine; failed = check afx care status). Nothing to type; send no confirmation." ;;
        fleet:care:off) echo "CARE_OFF: caretaking switched OFF fleet-wide (CFG-1667); AFK is unchanged. This machine's caretaker is told by its watch or on its next turn and runs §Stop of ~/.claude/knowledge/session-care.md. Send no confirmation." ;;
        fleet:care:off:owner) echo "CARE_OFF: caretaking switched OFF fleet-wide (CFG-1667); AFK is unchanged. You were this machine's caretaker: run §Stop of ~/.claude/knowledge/session-care.md now (TaskStop the watch first)." ;;
        fleet:care:off:none) echo "CARE_OFF: care switched OFF fleet-wide (CFG-1667); no shift ran on this machine, nothing changed here." ;;
        fleet:care:off:*) echo "CARE_OFF: care switched OFF fleet-wide (CFG-1667) but this machine's shift could not be ended (${t##*:}): run afx care off." ;;
        fleet:care:threshold:*) echo "CARE_FLEET: the fleet's restart threshold is now ${t##*:} % (CFG-1667); this machine's shift took it." ;;
        fleet:dropped:*) IFS=: read -r _ _ _dm _don <<< "$t"
                 echo "FLEET_DROPPED: the '$_dm $_don' switch made here while the fleet server was unreachable was dropped — the fleet changed meanwhile and the server wins (Q-1667-OFFLINE); the flags here follow the server now (see any AFK_CHANGED / DND_CHANGED line, or run afd mode status)." ;;
        *) echo "Telegram message(s) for @$t were queued for that project, not this one. Do not act on them. If a $t session is live (ListAgents), wake it with SendMessage: \"Telegram message(s) are queued for you; your prompt hook delivers them.\"" ;;
      esac
    done
  else
    echo "WARNING: lib-afd-msg.sh missing next to afk-deactivate.sh; Telegram messages are not routed per project."
    MESSAGES=$(timeout -k 2 3 "$AFD_CLI" messages 2>/dev/null)
  fi
  if [[ -n "$MESSAGES" ]]; then
    HAS_UNTAGGED=false
    LAST_PERSONA=""
    COLLECTED=""

    # Persona-agnostic: the channel a message arrived on is read from the message
    # itself, never hardcoded, so this works with whatever personas are configured
    # in foundation/personas.md. The server tags EVERY message with its bot's persona;
    # only one other than AFD_DEFAULT_PERSONA asks the model to switch persona. A labelled line
    # (redirected, forwarded, routed for an AFK question, late answer, Reply to this project's
    # message; afd_delivery_label, CFG-779/839/1034/1039) is exempt from the untagged triage note.
    while IFS= read -r line; do
      ts="" persona="" redirected="" msg=""
      if declare -F afd_delivery_label >/dev/null; then
        { IFS=$'\x1f' read -r ts persona redirected; msg=$(cat); } < <(afd_delivery_label "$line" "$ME")
      else
        msg=$(echo "$line" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('message',''))" 2>/dev/null)
      fi
      redirected="${redirected:+$redirected }"
      if [[ -n "$msg" ]]; then
        [[ "$msg" == @* || -n "$redirected" ]] || HAS_UNTAGGED=true
        if [[ -n "$persona" ]]; then
          COLLECTED="${COLLECTED}[$ts] ($persona channel) $redirected$msg"$'\n'
          [[ "$persona" != "${AFD_DEFAULT_PERSONA:-}" ]] && LAST_PERSONA="$persona"
        else
          COLLECTED="${COLLECTED}[$ts] $redirected$msg"$'\n'
        fi
      fi
    done <<< "$MESSAGES"

    if [[ -n "$COLLECTED" ]]; then
      # CFG-1080: name the user's newest message, so the reply passes DND (afd checks #N with the server)
      REPLY_TO=$(printf '%s\n' "$MESSAGES" | _python3 -I -c 'import json, sys
ids = []
for l in sys.stdin:
    try: i = json.loads(l).get("id")
    except Exception: continue
    if isinstance(i, int): ids.append(i)
print(max(ids) if ids else "")' 2>/dev/null)
      REPLY_ARG="${REPLY_TO:+ --reply-to $REPLY_TO}"
      echo ""
      echo "=== Telegram from ${AFD_USER_LABEL:-the user} ==="
      echo "$COLLECTED"
      if [[ -n "$LAST_PERSONA" ]]; then
        echo "ACTION: These arrived on the '$LAST_PERSONA' persona channel. Reply as that persona, then switch back."
        echo "Send reply: afd notify all \"<your reply>\" --channel telegram --persona $LAST_PERSONA$REPLY_ARG"
      else
        echo "Reply via: afd notify all \"[$ME] your reply\" --channel telegram$REPLY_ARG"
      fi
      if [[ "$HAS_UNTAGGED" == "true" ]]; then
        echo "NOTE: message(s) above are not addressed to a project (no @tag); this session got them first. Decide for each whether it is for $ME. If it is, act on it. If not, relay it verbatim to the right session with SendMessage (ListAgents for live sessions; if none is live, file it with inbox-file.sh), and tell the user on Telegram where it went, tagged [$ME]."
      fi
      # CFG-1430 (C1): his Reply to this project's DND-end line — the replied-to text (the server sends none) and the command
      if declare -F parked_reply_hint >/dev/null && parked_reply_hint "$MESSAGES"; then echo "$PARKED_REPLY_LINE"; fi
      echo "==="
    fi
  fi
fi

# --- 3. CFG-776: another project's queue nobody picked up → tell this model to wake it ---
# (SID was read from the payload above §0.)
if declare -F afd_wake_hint >/dev/null; then
  afd_wake_hint "$ME" "$SID"
fi
