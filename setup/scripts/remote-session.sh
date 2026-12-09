#!/usr/bin/env bash
# remote-session.sh — drive ONE other Claude Code session by project name or pid (CFG-878).
#
# Another session (e.g. the config repo's) can exit, shut down, or re-start THIS session without
# touching the wrong one. Targeting is by device: the pid's own /dev/pts, re-verified at the
# instant of injection. A session ends ONLY by `/exit` typed into it — never a signal. The
# caller runs its own shutdown narration; this script only types and waits, and reports. While it drives a shutdown
# (end-exit, cls-restart, relaunch) it holds driver.<pid> (CFG-1277, rs_driver_hold): the session's own shutdown-follow hooks and watcher stand down.
#
# A PROMPT (send's text, `startup`, start's --then line) is SUBMITTED, not just typed (CFG-1006):
# the text, a 1 s gap, Enter as a separate keystroke, and done only when the session's transcript
# records it as a user prompt — or as queued by a busy session, reported as "queued", not yet run;
# Enter is retried twice, then exit 4 "typed but NOT submitted" — except into a session that has NO
# transcript yet (a brand-new one from start/relaunch, or one just /clear-ed by cls-restart): its file
# appears only with its first PROCESSED prompt, after its SessionStart hooks (~100 s here), so the line is
# waited for (RS_SUBMIT_FIRST_WAIT, default 300 s) with no second Enter and no clearing keys, and a line
# still unconfirmed then is reported as "may have been submitted", never retyped (CFG-1043). A prompt is
# ONE line. The command
# lines end, cls, /exit and /clear go in the same way — the text, a gap, Enter alone — and are judged
# by their effect (a shutdown, the pid gone, a fresh session). Before every line typed the session's
# input line is cleared (Ctrl+K Ctrl+U, a few keys per write: Claude Code ignores control bytes that
# arrive in a read of 64+ bytes — a draft left there would go out merged with the line). A line whose
# effect did not show in time is looked up in the transcript: recorded → reported as submitted and NOT
# cleared (the box is empty; someone may be typing); not recorded → cleared, so nothing of ours waits
# there for the next Enter. The draft is in Claude Code's kill ring: Ctrl+Y pastes the NEWEST kill — after
# a give-up that is OUR order, never send it — and Alt+Y right after cycles back to the draft. A failure
# never invites a blind repeat: every exit 4 ends by naming the target's transcript to read first.
# NOTHING is typed — no line, no clearing key — while the session shows a dialog (record status waiting):
# a selector acts on single keys. The status is read again right before each text and each Enter, so a
# dialog that comes up mid-line stops it there.
#
# A <project> is found among the live sessions of EVERY config dir (CFG-1032): a session records itself in its own —
# the mclaude mirror, or an `af --account` claude-swap profile — and its record, status and transcript are read there,
# whichever dir the caller runs in. 0 or several matches are refused with the reason (exit 2): pass a pid.
#
# TYPING GATE (CFG-1028, the owner's rule of 2026-11-18): keystrokes go into another session only during an ACTIVE care shift,
# typed by the caretaker (--caretaker <pid> marks a care job; the caretaker's own shell needs no marker), or on
# the user's explicit order, passed as --ordered "<the user's words>" (logged). Anything else is refused BEFORE a key is
# typed (exit 3). `start` outside care opens the session and types nothing ("starting doesn't mean startup,
# only in caretaker mode", the owner, 2026-11-14). A session driving ITSELF (--self) is not gated. The rule and its
# scope: knowledge/session-care.md §Typing into sessions; the gate: remote-session-gate-lib.sh.
#
# Usage:
#   remote-session.sh <project|pid> <action> [options]
#   remote-session.sh start <project> [--account A] [--then "<line>"] [--allow-second] [options]
# Actions:
#   send "<text>"  submit ONE quoted line of text (refuses empty, unquoted multi-word or multi-line text;
#                  exit 4 when not confirmed — into a session without a transcript yet, after waiting
#                  RS_SUBMIT_FIRST_WAIT = 300 s for its file). No other action takes text (refused, exit 2).
#   exit           type /exit, wait for the pid to die
#   end-exit       type `end`, wait until the session's TRANSCRIPT shows a turn ended on a
#                  "Shutdown complete" line (after the injection) + not busy, then /exit and
#                  wait for the pid to die. No transcript → refuse, nothing typed (CFG-1001)
#   cls-restart    type `cls`, wait for shutdown + idle, type /clear, wait for the cleared
#                  session to come back idle (same pid, fresh SessionStart), submit `startup` (confirmed by
#                  waiting up to 300 s for the cleared session's transcript to appear, CFG-1043)
#   relaunch       end-exit (above), then open a NEW terminal running `af --hotswap [--account A]
#                  <project>` in the same project dir (WSL: a Windows Terminal tab), wait for the
#                  NEW claude there to sit idle at its prompt, submit `startup` into it (the new session's
#                  transcript appears with that first prompt: waited for up to 300 s). Refuses before
#                  touching the session when it cannot open a terminal (not WSL: prints the command)
#                  or the account is unknown. The new session is hot-swappable: swap session <p> <acct>.
#   start          (CFG-1004) open a NEW session for <project> — a registry name resolved as af resolves
#                  it (exact ignoring case, else a unique prefix; a shared prefix is refused, listing the
#                  candidates): the same terminal, new-pid, idle-prompt and guard steps as relaunch, in the
#                  project's registry dir,
#                  then submit the --then line — during an active care shift (the caretaker) or with
#                  --ordered; without --then the caretaker's session gets `startup`, any other start
#                  types NOTHING and reports "started, nothing submitted (not caretaking)" (exit 0).
#                  Refuses when a session already
#                  runs in that dir — also one that sits at a Claude Code dialog (below) — unless
#                  --allow-second, and before launching anything when the project or account is
#                  unknown, no terminal can be opened (not WSL: prints it), or a --then line is
#                  given outside care without --ordered (exit 3, nothing launched).
#   dialog         read-only, no gate (CFG-1023): print the Claude Code approval dialog on the pid's screen, its options
#                  numbered in screen order (a checklist with its boxes) and the answer-dialog line; exit 1 when none.
#                  A claude at a STARTUP dialog has written no session record, so a project name cannot find it:
#                  pass the pid from the start/relaunch report (review nit 8).
#   answer [N | "N M …"] [text "<line>"] [question "<text>"]  (CFG-1023, gated) answer ONE one-question
#                  AskUserQuestion — option, boxes, Other text; a pinned question that differs is refused (dialog lib).
#                  The pin is the question's whole text (at most 1000 characters, one line) or, ending in …, its
#                  OPENING — its first 200 characters, which the screen's question must start with (CFG-1390: a
#                  long question is pinned so; `lib-rs-screen.py pin` prints the pin for any text) — same for
#                  answer-all's q, decline and chat-about below
#   answer-all q "<question>" [N | "N M …"] [text "<line>"] [q "<question>" …]  (CFG-1283, gated) answer a WHOLE
#                  AskUserQuestion round: one group per question in the console's order, each pinned to its question's
#                  text (the transcript's), walked tab by tab, then `Submit answers` on the review page; a question that
#                  differs or does not move on stops it, Enter never repeated (round lib: exit 3 before any key, 4 after)
#                  A group `skip` leaves its question without an answer (Tab onto the next; Claude Code's result lacks it)
#   decline [question "<text>"]  (CFG-1322, gated) Esc on the open AskUserQuestion round: Claude Code's own "Esc to cancel",
#                  the session reads `User declined to answer questions`; refused (exit 3) unless an open question — the
#                  pinned one, when given — stands on the screen; 4 when Esc went in and the question still stands
#   chat-about [question "<text>"]  (CFG-1322, gated) Enter on the question's own `Chat about this` line: the round
#                  closes and the prompt is the user's (his line goes in with `send`); the session reads Claude Code's
#                  "The user wants to clarify these questions"; refused / stopped as decline
#   answer-dialog <folder-trust|mcp-server|external-imports> <N | "N M …">  (CFG-1023, gated like every key) answer
#                  that dialog with the option number the user picked — a checklist with the boxes to keep ticked —
#                  one arrow/Space key at a time, each verified on screen, then Enter once; done when the dialog is
#                  gone. Exit 3 when nothing was typed (another dialog, an AskUserQuestion, a number out of range,
#                  the first key not delivered), 4 after
#                  (a key without its effect: Enter NOT pressed; still up after Enter: Enter NOT repeated).
#   relaunch/start: a NEW claude that stops at a Claude Code dialog before its prompt (folder trust,
#                  CLAUDE.md external imports, MCP server approval, any selector) writes no session record;
#                  its screen is read, and the report names the dialog and the pid — nothing is typed into it
#                  (a selector acts on single keys). A human answers it, then: remote-session.sh <pid> send
#                  startup (or the --then line) (care shift or the user's explicit order only). Reported once the
#                  dialog has stood RS_DIALOG_GRACE s (env,
#                  default 10), not only when --start-wait ends; a claude under another claude (a hook's
#                  `claude -p`) is never taken for the new session. CFG-1022.
# Options:
#   --dry-run      resolve + guard, print the plan, inject nothing
#   --self         allow the target to be the calling session (default: refuse)
#   --max-wait S   seconds to wait for a /exit to take (default 90); a /exit the session TOOK (its exit-time rows, or its
#                  record gone; no prompt, no dialog) gets RS_EXIT_GRACE s more for its SessionEnd hooks (default 120, CFG-1277)
#   --end-wait S   seconds to wait for a shutdown/clear    (default 1200)
#   --account A    relaunch/start: the new session runs on claude-swap account A (af --account)
#   --start-wait S relaunch/start: seconds for the new session to appear, then again to reach its prompt (180)
#   --headless     start, relaunch: no window — af in a detached tmux session fleet-<project> (tmux attach -t=fleet-<project>);
#                  a Windows Terminal tab always takes the foreground (CFG-1151: a fullscreen game lost the foreground)
#   --then "<line>"  start only: the first line submitted into the new session (default: startup); one
#                    line — a multi-line order is refused before anything is launched (flatten it first)
#   --allow-second   start only: open another session even when one already runs in the project dir
#   --ordered "<the user's words>"  the user explicitly ordered this typing (their words, logged): the gate lets it
#                    through outside a care shift. Never for a consent given once in advance.
#   --caretaker <pid>  the caretaker's claude pid (field 3 of ~/.afd-care), for a care job run under
#                    tmux-launch.sh (no claude above it); must equal field 3 while the shift is active
# Exit codes: 0 ok, 2 usage/resolution/unknown or ambiguous project or account, 3 nothing typed: the
#             typing gate (outside an active care shift, or not its caretaker, without --ordered) / no
#             input target / safety refusal / a dialog is up / end-exit, cls-restart, relaunch: no
#             transcript to read the shutdown from / start: a session already runs there (or sits
#             at a dialog there), or --then outside care without --ordered — nothing launched,
#             4 action did not complete after the session was touched (pid alive, shutdown/clear never
#             seen, a later line refused, a line typed but NOT submitted, or the relaunch/start step
#             named in the message: end-exit, launch, new-session — none appeared, or the new claude
#             stopped at a Claude Code dialog (named, with its pid; nothing typed into it) —, prompt
#             (not idle; a dialog its screen shows is named), startup).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# CFG-1174 D17: Linux/WSL only for now (/proc, ptys, tmux, root TIOCSTI); the native Windows port is CFG-1178. lib-portable.sh ships.
source "$SCRIPT_DIR/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "remote-session: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
# shellcheck source=remote-session-lib.sh
source "$SCRIPT_DIR/remote-session-lib.sh"
# shellcheck source=remote-session-dialog-lib.sh
source "$SCRIPT_DIR/remote-session-dialog-lib.sh"   # dialog / answer / answer-dialog (CFG-1023)
# shellcheck source=remote-session-round-lib.sh
source "$SCRIPT_DIR/remote-session-round-lib.sh"    # answer-all: a whole AskUserQuestion round (CFG-1283)
# shellcheck source=remote-session-held-lib.sh
source "$SCRIPT_DIR/remote-session-held-lib.sh" 2>/dev/null || true   # the answer verbs while the hook holds the question for AFOS (CFG-1395)
# shellcheck source=afleet-lib.sh
source "$SCRIPT_DIR/afleet-lib.sh"   # parse_registry: the registry rows af resolves project names from
# shellcheck source=remote-session-launch.sh
source "$SCRIPT_DIR/remote-session-launch.sh"   # launch_cmd / launch_opener / launch_reachable, --headless (CFG-1151)

TARGET="" ACTION="" TEXT="" DRY=0 SELF=0 MAX_WAIT=90 END_WAIT=1200 EXIT_GRACE="${RS_EXIT_GRACE:-120}"
ACCOUNT="" START_WAIT=180 STEP="" CALLER=0 AFCMD="" LAUNCH=() NEW=""
THEN="" THEN_SET=0 ALLOW_SECOND=0 HEADLESS=0 ORDERED="" CARETAKER="" START_LINE="" ANS_LABEL="" ANS_OPTS=()

die()  { echo "remote-session: ${STEP:+$ACTION step '$STEP': }${1:-refused (exit ${2:-2}) and no reason was recorded — a bug in remote-session.sh, report it}" >&2; exit "${2:-2}"; }
note() { echo "remote-session: $*" >&2; }

parse_args() {
    local pos=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run) DRY=1 ;;
            --self) SELF=1 ;;
            --max-wait) MAX_WAIT="${2:-}"; shift ;;
            --end-wait) END_WAIT="${2:-}"; shift ;;
            --account) ACCOUNT="${2:-}"; [[ -n "$ACCOUNT" && "$ACCOUNT" != -* ]] || die "--account needs an account"; shift ;;
            --start-wait) START_WAIT="${2:-}"; shift ;;
            --then) THEN="${2:-}"; THEN_SET=1; [[ "$THEN" != --* ]] || die "--then needs a line"; shift ;;
            --allow-second) ALLOW_SECOND=1 ;;
            --headless) HEADLESS=1 ;;
            --ordered) ORDERED="${2:-}"; [[ -n "${ORDERED//[[:space:]]/}" && "$ORDERED" != --* ]] || die "--ordered needs the user's words (the order that names this typing)"; shift ;;
            --caretaker) CARETAKER="${2:-}"; [[ "$CARETAKER" =~ ^[0-9]+$ ]] || die "--caretaker needs the caretaker's claude pid (field 3 of ~/.afd-care)"; shift ;;
            -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
            --*) die "unknown option '$1'$(rs_option_hint "$1")" ;;
            *) pos+=("$1") ;;
        esac
        shift
    done
    (( ${#pos[@]} >= 2 )) || die "usage: remote-session.sh <project|pid> <action> [options] | start <project> [options]"
    if [[ "${pos[0]}" == start ]]; then ACTION=start; TARGET="${pos[1]}"
    else TARGET="${pos[0]}"; ACTION="${pos[1]}"; fi
    case "$ACTION" in send|exit|end-exit|cls-restart|relaunch|start|dialog|answer-dialog|answer|answer-all|decline|chat-about) ;; *) die "unknown action '$ACTION'";; esac
    RS_GATE_WHAT="$ACTION"
    take_text "${pos[@]:2}"
    [[ -n "$ACCOUNT" && "$ACTION" != relaunch && "$ACTION" != start ]] && die "--account applies to relaunch and start only"
    (( THEN_SET )) && [[ "$ACTION" != start ]] && die "--then applies to start only"
    (( THEN_SET )) && [[ -z "${THEN//[[:space:]]/}" ]] && die "--then needs a non-empty line"
    (( THEN_SET )) && one_line "$THEN" "--then"
    (( ALLOW_SECOND )) && [[ "$ACTION" != start ]] && die "--allow-second applies to start only"
    (( HEADLESS )) && [[ "$ACTION" != start && "$ACTION" != relaunch ]] && die "--headless applies to start and relaunch only"
    [[ "$START_WAIT" =~ ^[0-9]+$ ]] || die "--start-wait needs seconds"
}

# take_text <words after the action> — TEXT. Only send takes text, as ONE quoted single line; every
# other shape is refused here, before anything is resolved, launched or typed: an order dropped or
# cut to its first word would still end in a success report (start "<order>" did exactly that).
take_text() {
    [[ "$ACTION" == answer ]] && { rs_answer_args "$@" || die "$RS_REASON"; return 0; }
    [[ "$ACTION" == answer-all ]] && { rs_round_args "$@" || die "$RS_REASON"; return 0; }   # CFG-1283
    [[ "$ACTION" == decline || "$ACTION" == chat-about ]] && { rs_pin_args "$@" || die "$RS_REASON"; return 0; }   # CFG-1322
    if [[ "$ACTION" == answer-dialog ]]; then   # <label> "<N | N M …>" (CFG-1023)
        (( $# == 2 )) || die "usage: remote-session.sh <pid|project> answer-dialog <$(tr ' ' '|' <<<"$RS_ANSWER_LABELS")> <N | \"N M …\">"
        [[ " $RS_ANSWER_LABELS " == *" $1 "* ]] || die "answer-dialog answers $RS_ANSWER_LABELS — not '$1'"
        [[ "$2" =~ ^[1-9][0-9]{0,2}( +[1-9][0-9]{0,2})*$ ]] || die "answer-dialog takes option numbers as shown by the dialog action (got: $2)"
        ANS_LABEL="$1"; read -r -a ANS_OPTS <<<"$2"; return 0
    fi
    if [[ "$ACTION" != send ]]; then
        (( $# == 0 )) && return 0
        [[ "$ACTION" == start ]] && die "start takes one project; pass its first line with --then \"<line>\" (got: $*)"
        die "$ACTION takes no text — only send does (got: $*)"
    fi
    (( $# <= 1 )) || die "send takes ONE text — quote it: send \"$*\""
    TEXT="${1:-}"
    [[ -n "${TEXT//[[:space:]]/}" ]] || die "send needs non-empty text"
    one_line "$TEXT" "send's text"
}

# one_line <text> <label> — a prompt is one line: a newline or other control character would act as
# a keystroke (Enter mid-order on the tmux/Konsole paths), and rs_submit_line refuses it — only AFTER
# start/relaunch have opened a session. So it is refused here, first.
one_line() {
    [[ "$1" != *[[:cntrl:]]* ]] && return 0
    die "$2 must be one line (it holds a newline or another control character, which would act as a keystroke) — nothing typed. Flatten it first, e.g. \"\$(tr '\\n' ' ' < order.txt)\""
}

# project_name <dir> — the registry's project name for <dir> (af resolves projects by that name, which
# can differ from the directory's), else the directory's basename.
project_name() {
    local reg="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}" n=""
    [[ -f "$reg" ]] && n=$(awk -F'|' -v d="$1" -v h="$HOME" '/^\|/ && match($5, /`[^`]+`/) {
        p = substr($5, RSTART + 1, RLENGTH - 2); sub(/^~/, h, p); sub(/\/$/, "", p)
        if (p == d) { n = $2; gsub(/^ +| +$/, "", n); print n; exit } }' "$reg")
    echo "${n:-${1##*/}}"
}

# resolve_project <name> — PROJ_NAME / PROJ_DIR of the registry project <name>, resolved as af resolves
# it (afleet.sh resolve_project over afleet-lib.sh's parse_registry: an exact name ignoring case, else a
# unique prefix ignoring case). 1 no such project; 2 a prefix shared by several (RS_REASON lists them).
resolve_project() {
    local reg="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}" rows m
    PROJ_NAME="" PROJ_DIR=""
    [[ -n "$1" && -f "$reg" ]] || return 1   # never let parse_registry run on a missing file: it would create one
    rows=$(REGISTRY="$reg" parse_registry 2>/dev/null)
    m=$(awk -F'|' -v w="$1" 'tolower($1) == tolower(w) { print; exit }' <<<"$rows")
    [[ -n "$m" ]] || m=$(awk -F'|' -v w="$1" 'index(tolower($1), tolower(w)) == 1' <<<"$rows")
    [[ -n "$m" ]] || return 1
    if [[ "$m" == *$'\n'* ]]; then
        RS_REASON="project prefix '$1' matches $(wc -l <<<"$m") registry projects ($(cut -d'|' -f1 <<<"$m" | paste -sd, | sed 's/,/, /g')) — name one"
        return 2
    fi
    PROJ_NAME="${m%%|*}"; PROJ_DIR="${m#*|}"; PROJ_DIR="${PROJ_DIR%/}"
}

# check_account — an unknown account is refused BEFORE the session ends (a typo would leave none)
check_account() {
    [[ -z "$ACCOUNT" ]] && return 0
    local chk=(bash "$SCRIPT_DIR/cc-account-store.sh" resolve) r
    [[ -n "${RS_ACCOUNT_CHECK:-}" ]] && chk=($RS_ACCOUNT_CHECK)
    r=$("${chk[@]}" "$ACCOUNT" 2>/dev/null)
    [[ "$r" == num=[0-9]* ]] || die "unknown claude-swap account '$ACCOUNT' (cc-account-store.sh resolve) — nothing done" 2
}

# report_gone <pid> <label> — success line with evidence the pid is gone + last log lines
report_gone() {
    local tail; tail=$(rs_screen_text "$1" 2>/dev/null | grep -v '^$' | tail -3 | tr '\n' '|')
    note "$2: pid $1 gone. last output: ${tail:-<none>}"
}

# type_or_die <line> <exit-code> — type a command line (end, cls, /exit, /clear) into PID as a prompt is
# typed: its input line cleared (a draft left there would go out merged with the line), the text, a key
# gap, then Enter as a SEPARATE write (in a read of 64+ bytes Claude Code takes the CR as text). The dialog
# guard (record status waiting: a selector acts on single keys, and `end`, `cls` or `/exit` plus an Enter
# would answer it) is read before the clear, again right before the text (rs_submit_type) and again
# right before the Enter; a dialog stops the line there. The input target is resolved once, before the
# first of those reads, so each read is followed directly by its key (rs_input_target). A text typed but
# not entered is cleared again once the dialog closes (rs_giveup_clear). <exit-code>: 3 when this is the
# first line and its text never went in; 4 once it did, or an earlier line has already changed the
# session. The caller confirms the line's effect.
type_or_die() {
    local why code="$2" tgt; tgt=$(rs_input_target "$PID")
    if rs_dialog_up "$PID"; then
        why="refused: pid $PID shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}), whose selector acts on single keys — nothing typed"
    elif ! rs_submit_type "$PID" "$1" "$tgt"; then why="$RS_REASON"
    else
        code=4
        if rs_dialog_up "$PID"; then why="'$1' typed but NOT entered: pid $PID showed a dialog (${RS_DIALOG_EVIDENCE:-status waiting}) after the text, Enter not pressed"
        elif ! rs_press_enter "$PID" "$tgt"; then why="'$1' typed but NOT entered: Enter could not be delivered to pid $PID"
        else return 0; fi
        why+="; $(rs_giveup_clear "$PID" "$tgt")"
    fi
    [[ "$2" == 4 ]] && why+=" — the lines before '$1' were typed"
    (( code == 4 )) && why+=". $(blind_note)"
    die "$why" "$code"
}

# blind_note — the closing sentence of every exit 4 once PID was typed into: what was typed may have run
# (a shutdown, a /clear), so a caller reads the session's transcript (TR, else resolved now) first.
blind_note() {
    local tr="${TR:-}"
    [[ -n "$tr" ]] || tr=$(rs_transcript_of "$PID" 2>/dev/null) || tr="none found"
    echo "Read its transcript ($tr) before running this again — never repeat blind"
}

# leftover_report <line> <late> — the exit-4 report once <line> was typed and entered into PID but its
# effect did not show (<late>: what did not happen in time). The transcript decides first (TR after OFF,
# both taken before the line was typed): a line it records — submitted, queued or merged — has left the
# input box, so nothing is cleared (someone may be typing there now) and the report says the line went
# out; only a line it does not record may still sit unsent in the box, where the next Enter — anyone's —
# would fire it: that line is cleared (rs_giveup_clear). A gone pid has no box. Ends with blind_note.
leftover_report() {
    local st=none msg
    if ! rs_alive "$PID"; then msg="pid $PID is gone; $2"
    else
        if [[ -n "${TR:-}" ]]; then RS_SUBMIT_STATE=none; rs_wait_submitted "$PID" "$1" "$TR" "${OFF:-0}" 0; st="$RS_SUBMIT_STATE"; fi
        case "$st" in
            submitted) msg="$1 WAS submitted (its transcript records it); $2 — nothing cleared: its input box is empty, and someone may be typing there" ;;
            queued)    msg="$1 is QUEUED in pid $PID (its transcript; the session is busy) and has not run; $2 — nothing cleared" ;;
            merged)    msg="$1 went out MERGED with other text in one prompt (its transcript); $2 — nothing cleared" ;;
            *)         msg="$1 is NOT in its transcript, so it may sit unsent in the input box; $2; $(rs_giveup_clear "$PID")" ;;
        esac
    fi
    echo "$msg. $(blind_note)"
}

do_exit() {  # [exit-code when /exit cannot be typed: 3 alone, 4 after end-exit's shutdown]
    local TR OFF; TR=$(rs_transcript_of "$PID") && OFF=$(stat -c %s "$TR") || { TR=""; OFF=0; }
    type_or_die "/exit" "${1:-3}"
    note "typed /exit into pid $PID"
    rs_wait_exited "$PID" "$MAX_WAIT" "$EXIT_GRACE" "$TR" "$OFF"; local rc=$?   # CFG-1277: + EXIT_GRACE when the /exit was taken
    (( rc == 0 )) && { report_gone "$PID" exit; return 0; }
    # the selector came up because /exit went out: nothing of ours is in the box, and no key goes into it
    (( rc == 2 )) && die "pid $PID stuck on CC's background-work selector. $(blind_note)" 4
    (( rc == 3 )) && die "$RS_REASON. $(blind_note)" 4
    die "$(leftover_report /exit "pid $PID is still alive ${MAX_WAIT}s after it")" 4
}

# transcript_or_die — TR/OFF: the session's transcript and its size before we type. Without it
# nothing can tell when a shutdown has finished, so refuse before touching the session (CFG-1001):
# exit 3, nothing typed.
transcript_or_die() {
    TR=$(rs_transcript_of "$PID") || die "pid $PID has no transcript — cannot tell when its shutdown ends; nothing typed" 3
    OFF=$(stat -c %s "$TR")
}

do_end_exit() {
    local TR OFF; transcript_or_die; rs_driver_hold "$PID" "$ACTION" || die "$RS_REASON" 3   # CFG-1277: hooks + watcher stand down
    type_or_die end 3
    note "typed end into pid $PID; waiting up to ${END_WAIT}s for its turn to end on 'Shutdown complete' (transcript)"
    rs_wait_shutdown "$PID" "$TR" "$OFF" "$END_WAIT" \
        || die "NOT typing /exit: $(leftover_report end "the shutdown has not reported done ('Shutdown complete') within ${END_WAIT}s")" 4
    rs_alive "$PID" || { report_gone "$PID" end-exit; return 0; }
    note "pid $PID reported Shutdown complete"
    do_exit 4
}

do_cls_restart() {
    local sid TR OFF; sid=$(rs_session_field "$PID" sessionId); transcript_or_die; rs_driver_hold "$PID" "$ACTION" || die "$RS_REASON" 3
    type_or_die cls 3
    note "typed cls into pid $PID; waiting up to ${END_WAIT}s for its turn to end on 'Shutdown complete' (transcript)"
    rs_wait_shutdown "$PID" "$TR" "$OFF" "$END_WAIT" \
        || die "NOT typing /clear: $(leftover_report cls "the shutdown has not reported done ('Shutdown complete') within ${END_WAIT}s")" 4
    rs_alive "$PID" || die "pid $PID exited during cls — session gone, cannot restart. $(blind_note)" 4
    OFF=$(stat -c %s "$TR" 2>/dev/null || echo "$OFF")   # /clear is judged from here on
    type_or_die /clear 4
    note "typed /clear into pid $PID; waiting for a fresh SessionStart"
    rs_wait_cleared "$PID" "$sid" "$END_WAIT" \
        || die "NOT typing startup: $(leftover_report /clear "pid $PID has not come back idle with a fresh session within ${END_WAIT}s")" 4
    submit_or_die "$PID" startup 4   # cls and /clear already ran: any refusal now is a changed state
    note "cls-restart done: pid $PID cleared; startup $(submit_word)"
}

# submit_word — how rs_submit_line's success was confirmed, for a report
submit_word() {
    [[ "${RS_SUBMIT_STATE:-}" == queued ]] && { echo "queued (session busy) — confirmed in its queue, not run yet"; return; }
    echo "submitted (confirmed in its transcript)"
}

# submit_or_die <pid> <line> <exit-code-when-not-typed> — rs_submit_line (CFG-1006): the line counts
# only once the session's transcript records it. Not confirmed → exit 4, never retyped (RS_REASON says
# what reached the session and to read its transcript first). Any refusal once a STEP has run
# (start/relaunch opened a session) is exit 4: exit 2 promises "nothing done".
submit_or_die() {
    local rc; rs_submit_line "$1" "$2"; rc=$?
    case "$rc" in
        0) return 0 ;;
        3) die "${RS_REASON:-no input target for pid $1}" "$3" ;;
        4) die "${RS_REASON:-typed but NOT submitted into pid $1} — not retyped" 4 ;;
        *) die "${RS_REASON:-rs_submit_line rc $rc — nothing typed}" "$([[ -n "$STEP" ]] && echo 4 || echo 2)" ;;
    esac
}

# dialog_label <name>: remote-session-dialog-lib.sh (moved there at the 600-line limit, CFG-1283)

# stuck_report <pid> <dialog> <line> — CFG-1022: a claude sits at a Claude Code dialog. Nothing is ever typed into it:
# a selector acts on single keys, and Enter on the folder-trust dialog picks its default, "No, exit". A human answers
# it; then <line> goes in with send (an empty <line>: a start that types nothing — no send hint).
stuck_report() {
    echo "pid $1 stopped at $(dialog_label "$2") before its prompt — Claude Code writes no session record until it is answered. Nothing typed into it. Answer it in that terminal$(send_hint "$1" "$3")"
}

# send_hint <pid> <line> — ", then: remote-session.sh <pid> send <line> (care shift or the user's explicit order only)";
# nothing for an empty line. The scope is part of every hint a reader acts on (CFG-1028, conflict 4).
send_hint() {
    [[ -n "$2" ]] || return 0
    echo ", then: remote-session.sh $1 send $(printf %q "$2") (care shift or the user's explicit order only)"
}

# norecord_note — for a "no new session" report: the record-less claudes rs_stuck_claude saw, whose screen showed no
# dialog it names (or could not be read)
norecord_note() {
    [[ -n "${RS_NORECORD// /}" ]] || return 0
    echo " (claude pid${RS_NORECORD% } runs there but keeps no session record, and its screen shows no dialog this script names — look at that terminal)"
}

# waiting_note <pid> <line> — for a new session whose record says "waiting": the dialog its screen shows, when named
waiting_note() {
    local d; [[ "${RS_LAST_STATUS:-}" == waiting ]] && d=$(rs_screen_dialog "$1") || return 0
    echo "; it shows $(dialog_label "$d") — answer it in that terminal$(send_hint "$1" "$2")"
}

# open_new_session <dir> "<known pids>" <line> — open the new terminal (LAUNCH), wait for the ONE new claude in
# <dir> to sit idle at its prompt and — when <line> is to be typed — pass the guard (the typing gate included):
# NEW = its pid. Each failure exits 4 naming its STEP; a new claude that stopped at a Claude Code dialog is
# reported with the dialog, its pid and <line> to send once answered.
open_new_session() {
    local dir="$1" rc
    STEP=launch; note "opening a new terminal: $(printf '%q ' "${LAUNCH[@]}")"
    timeout "${RS_LAUNCH_TIMEOUT:-60}" "${LAUNCH[@]}" </dev/null >/dev/null; rc=$?
    if (( rc == 126 || rc == 127 )); then   # not found / not executable: no window can come (CFG-1137)
        die "cannot open a window: $(basename "$(launch_opener)") could not run (rc $rc)" 4
    fi
    (( rc == 0 )) || note "launcher exited rc $rc — waiting for the new session anyway (its appearance is the evidence)"
    STEP=new-session; RS_NORECORD=""; note "waiting up to ${START_WAIT}s for a new Claude Code session in $dir"
    rs_wait_new_claude "$dir" "$2" "$START_WAIT"; rc=$?
    if (( rc == 3 )) || { (( rc == 1 )) && rs_stuck_claude "$dir" "$2"; }; then   # 3: a dialog stood RS_DIALOG_GRACE s
        die "new claude $(stuck_report "$RS_STUCK_PID" "$RS_STUCK_DIALOG" "$3")$( (( HEADLESS )) && echo " — $(headless_look)")" 4
    fi
    (( rc == 0 )) || die "${RS_REASON:-no new Claude Code session in $dir within ${START_WAIT}s}$(norecord_note) — $( (( HEADLESS )) && headless_look || echo "start it by hand: cd $(printf %q "$dir") && $AFCMD")" 4
    NEW="$RS_NEW_PID"; STEP=prompt; note "new pid $NEW; waiting up to ${START_WAIT}s for its prompt (status idle)"
    rs_wait_prompt "$NEW" "$START_WAIT" || die "new pid $NEW is not idle at its prompt (last status: ${RS_LAST_STATUS:-none}) — NOT typing into it$(waiting_note "$NEW" "$3")" 4
    [[ -n "$3" ]] || return 0   # nothing will be typed: no guard to pass
    STEP=startup; rs_safety_check "$NEW" "$CALLER" 0 "$ORDERED" "$CARETAKER" || die "$RS_REASON — NOT typing into it" 4
}

# do_relaunch <dir> — end-exit (the same flow, in a subshell so its die is caught), open the new
# terminal, wait for the NEW claude in <dir> to sit idle at its prompt, guard it, submit startup.
do_relaunch() {
    local dir="$1" known rc TR; TR=$(rs_transcript_of "$PID") || TR=""
    known=" $PID $(rs_claude_pids_in "$dir" | tr '\n' ' ')"   # sessions already in <dir> are not the new one
    STEP=end-exit; ( do_end_exit ); rc=$?
    (( rc == 3 )) && die "refused before anything was typed (rc 3) — no new terminal opened; pid $PID untouched" 3
    (( rc == 0 )) || die "did not complete (rc $rc) — no new terminal opened; pid $PID is $(rs_alive "$PID" && echo still running || echo gone). $(blind_note)" 4
    if (( HEADLESS )); then   # its old tmux session closes with the old af: wait for the name before reusing it
        local i; for (( i = 0; i < 30; i++ )); do headless_taken "$PROJ_NAME" || break; sleep 0.5; done
        headless_taken "$PROJ_NAME" && die "the old tmux session $(headless_name "$PROJ_NAME") is still there after the end-exit — no new session opened; look at it: tmux attach -t=$(headless_name "$PROJ_NAME")" 4
    fi
    open_new_session "$dir" "$known" startup
    submit_or_die "$NEW" startup 4
    STEP=""
    echo "relaunch done: old pid $PID gone → new pid $NEW in $dir on ${ACCOUNT:-the default lineage} (af --hotswap$(headless_note)); record status idle, startup $(submit_word)"
}

# sessions_in <dir> — " <pid> ..." of the claudes running in <dir> that keep a session record (a cswap
# auth probe is a claude too, but records nothing and is not a session)
sessions_in() {
    local p out=" "
    for p in $(rs_claude_pids_in "$1"); do [[ -f "$(rs_cc_dir_of "$p")/sessions/$p.json" ]] && out+="$p "; done
    echo "$out"
}

# start_line — START_LINE, the first line `start` submits (CFG-1028): the --then line; without one, `startup`
# only for the caretaker during an active care shift ("starting doesn't mean startup, only in caretaker mode",
# the owner, 2026-11-14 — a start the user ordered opens a tab they are about to type into); else nothing. A --then line outside
# care needs --ordered, and is refused BEFORE anything is launched (exit 3).
start_line() {
    START_LINE=""
    if (( THEN_SET )); then START_LINE="$THEN"
    elif rs_care_caretaker "$CALLER" "$CARETAKER"; then START_LINE=startup
    else return 0; fi
    RS_GATE_WHAT=start rs_typing_allowed "new session ($PROJ_NAME)" "$CALLER" "$ORDERED" "$CARETAKER" \
        || die "$RS_REASON, nothing launched" 3
}

# rs_in_headless <pid> <project> — rc 0 when the session runs in its project's headless tmux session fleet-<project>
# (a pane proven to drive it, rs_tmux_pane) — not the user's own tmux, not a window (Fable pass 3, M3)
rs_in_headless() {
    local pane; pane=$(rs_tmux_pane "$1") || return 1
    [[ -n "$pane" && "$("$RS_TMUX" display -p -t "$pane" '#{session_name}' 2>/dev/null)" == "$(headless_name "$2")" ]]
}

# headless_look — where a stalled headless start is: "it runs headless: tmux attach -t=<name> (last lines: …)" (M5)
headless_look() {
    local n last; n=$(headless_name "$PROJ_NAME")
    last=$("$RS_TMUX" capture-pane -p -t "=$n:" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 | tr '\n' ' ' | tr -s ' ')
    printf 'it runs headless — look at it: tmux attach -t=%s%s' "$n" "${last:+ (its last lines: ${last% })}"
}

# headless_note — ", headless: tmux attach -t=fleet-<project>" for a --headless start, else nothing (CFG-1151)
headless_note() { (( HEADLESS )) && printf ', headless: tmux attach -t=%s' "$(headless_name "$PROJ_NAME")"; return 0; }

# do_start — CFG-1004: open a NEW session for registry project TARGET and submit its first line
# (start_line). Everything that can be refused is refused before anything is launched.
do_start() {
    local dir running known rc
    resolve_project "$TARGET"; rc=$?
    (( rc == 2 )) && die "$RS_REASON — nothing done" 2
    (( rc == 0 )) || die "no project '$TARGET' in the registry (${RS_REGISTRY:-registry.md}) — nothing done" 2
    dir="$PROJ_DIR"
    [[ -d "$dir" ]] || die "project '$PROJ_NAME': directory $dir does not exist on this machine — nothing done" 2
    check_account; start_line
    running=$(sessions_in "$dir")
    if [[ -n "${running// /}" ]] && (( ! ALLOW_SECOND )); then
        die "a Claude Code session already runs in $dir (pid${running% }) — drive it with remote-session.sh <pid> send (care shift or the user's explicit order only), or pass --allow-second to open another" 3
    fi
    if (( ! ALLOW_SECOND )) && rs_stuck_claude "$dir" " "; then   # CFG-1022: no second terminal stacked on a stuck one
        die "a Claude Code session already runs in $dir: $(stuck_report "$RS_STUCK_PID" "$RS_STUCK_DIALOG" "$START_LINE") — or pass --allow-second to open another" 3
    fi
    if (( HEADLESS )) && headless_taken "$PROJ_NAME"; then   # CFG-1151: one headless session per project name
        die "a tmux session $(headless_name "$PROJ_NAME") already exists — see it with: tmux attach -t=$(headless_name "$PROJ_NAME") — nothing done" 3
    fi
    if ! launch_cmd "$dir" "$PROJ_NAME" && (( ! DRY )); then
        die "cannot open a terminal on this platform (not WSL) — nothing done. By hand: cd $(printf %q "$dir") && $AFCMD${START_LINE:+, then type: $START_LINE}" 4
    fi
    if (( ! DRY )) && ! launch_reachable; then
        die "$RS_REASON — nothing done. By hand: cd $(printf %q "$dir") && $AFCMD${START_LINE:+, then type: $START_LINE}" 4
    fi
    if (( DRY )); then print_plan "" "$PROJ_NAME" "$dir"; return 0; fi
    known=" $(rs_claude_pids_in "$dir" | tr '\n' ' ')"   # every claude already there, recorded or not
    open_new_session "$dir" "$known" "$START_LINE"
    STEP=""
    if [[ -z "$START_LINE" ]]; then
        echo "start done: new pid $NEW in $dir on ${ACCOUNT:-the default lineage} (af --hotswap$(headless_note)); started, nothing submitted (not caretaking)"
        return 0
    fi
    STEP=startup; submit_or_die "$NEW" "$START_LINE" 4; STEP=""
    echo "start done: new pid $NEW in $dir on ${ACCOUNT:-the default lineage} (af --hotswap$(headless_note)); $(submit_word): $START_LINE"
}

print_plan() {  # <tty> <project> <dir>
    local plan sub="submit (text, Enter, confirm in its transcript):" first="type nothing into it (not caretaking, no --then: CFG-1028)"
    [[ -z "$START_LINE" ]] || first="$sub $START_LINE into the NEW pid"
    case "$ACTION" in
        send)        plan="$sub $TEXT" ;;
        exit)        plan="type: /exit ; wait ${MAX_WAIT}s for exit" ;;
        end-exit)    plan="type: end ; wait shutdown ; type: /exit ; wait exit" ;;
        cls-restart) plan="type: cls ; wait shutdown ; type: /clear ; wait reset ; $sub startup" ;;
        relaunch)    plan="type: end ; wait shutdown ; type: /exit ; wait exit ; $( (( HEADLESS )) && echo "start a detached tmux session $(headless_name "$PROJ_NAME") (no window) in $3 running: $AFCMD" || echo "open a new terminal in $3 running: $AFCMD") ; wait ${START_WAIT}s for a new claude there + its idle prompt ; $sub startup into the NEW pid" ;;
        start)       plan="$( (( HEADLESS )) && echo "start a detached tmux session $(headless_name "$2") (no window) in $3 running: $AFCMD" || echo "open a new terminal in $3 running: $AFCMD") ; wait ${START_WAIT}s for a new claude there + its idle prompt ; $first" ;;
        answer-dialog) plan="answer the $ANS_LABEL dialog with ${ANS_OPTS[*]}: one verified arrow/space key at a time, then Enter once"
                     rs_dialog_report "$PID" || echo "  (no dialog with options on its screen now — a real run refuses, exit 3)" ;;
        answer)      plan="answer the question${ANS_QUESTION:+ '$ANS_QUESTION'} with ${ANS_OPTS[*]:-no option}${ANS_TEXT:+ and text '$ANS_TEXT'}: verified keys, Enter once per page"
                     rs_answer_dry "$PID" ;;
        answer-all)  plan="answer the $RS_ROUND_N-question round, each question pinned to its text: verified keys, Enter once per page"
                     rs_round_dry "$PID" ;;
        decline)     plan="decline the open question${ANS_QUESTION:+ '$ANS_QUESTION'}: Esc once, then the question must be gone"
                     rs_answer_dry "$PID" ;;
        chat-about)  plan="close the open question${ANS_QUESTION:+ '$ANS_QUESTION'} with its 'Chat about this': verified arrow keys, Enter once, then the question must be gone"
                     rs_answer_dry "$PID" ;;
    esac
    case "$ACTION" in answer|answer-all|decline|chat-about) declare -F rs_held_dry >/dev/null && rs_held_dry "$PID" ;; esac
    if [[ "$ACTION" == start ]]; then echo "remote-session DRY-RUN: project=$2 dir=$3 action=start"
    else echo "remote-session DRY-RUN: project=$2 pid=$PID tty=$1 action=$ACTION"; fi
    echo "  would $plan"
    [[ "$ACTION" == relaunch || "$ACTION" == start ]] || return 0
    if (( ${#LAUNCH[@]} )); then echo "  launch command: $(printf '%q ' "${LAUNCH[@]}")"
    else echo "  launch command: none on this platform — a real run refuses (exit 4) before touching anything"; fi
}

main() {
    parse_args "$@"
    local caller; caller=$(rs_caller_pid || echo ""); CALLER="${caller:-0}"; RS_GATE_WHAT="$ACTION"
    [[ "$ACTION" == start ]] && { do_start; return; }
    rs_resolve "$TARGET" >/dev/null || die "$RS_REASON" 2   # not $(rs_resolve): the reason would die with the subshell
    PID="$RS_RESOLVED"
    if [[ "$ACTION" == dialog ]]; then   # read-only: no key, so no typing gate (CFG-1023)
        rs_is_claude "$PID" || die "pid $PID is not a live Claude Code session" 2
        # CFG-1395: a question its hook holds for AFOS shows no picker — the report comes from the hook's slot, same format
        declare -F rs_held_report >/dev/null && rs_held_report "$PID" && return 0
        rs_dialog_report "$PID" || die "pid $PID shows no dialog with options on its screen" 1
        return 0
    fi
    rs_safety_check "$PID" "$CALLER" "$SELF" "$ORDERED" "$CARETAKER" || die "$RS_REASON" 3   # incl. the typing gate (CFG-1028)
    local tty dir name; tty=$(rs_tty "$PID"); dir=$(rs_cwd "$PID")
    if [[ "$ACTION" == relaunch ]]; then   # everything the new session needs is recorded BEFORE anything is typed
        [[ -n "$dir" ]] || dir=$(rs_session_field "$PID" cwd)
        [[ -n "$dir" ]] || die "cannot read the project dir of pid $PID — nothing done" 4
        name=$(project_name "$dir"); check_account; PROJ_NAME="$name"
        (( HEADLESS )) || { rs_in_headless "$PID" "$name" && HEADLESS=1; }   # a headless session stays headless (M3)
        if ! launch_cmd "$dir" "$name" && (( ! DRY )); then
            die "cannot open a terminal on this platform (not WSL) — nothing done. By hand: remote-session.sh $PID end-exit (care shift or the user's explicit order only), then: cd $(printf %q "$dir") && $AFCMD" 4
        fi
        if (( ! DRY )) && ! launch_reachable; then   # the old session stays up when no new one could be opened
            die "$RS_REASON — nothing done, pid $PID left running" 4
        fi
    fi
    if (( DRY )); then print_plan "$tty" "$(basename "$dir")" "$dir"; return 0; fi
    # CFG-1395: while the target's hook holds its question for AFOS no picker is on its screen — the answer verbs write the
    # hook's slot instead of typing (remote-session-held-lib.sh); every other action, and a question nobody holds, as below.
    if [[ "$ACTION" =~ ^(answer|answer-all|decline|chat-about)$ ]] && declare -F rs_held_slot >/dev/null && rs_held_slot "$PID"; then
        rs_held_answer "$PID" "$ACTION"
        case $? in
            0) note "answered pid $PID's question held for AFOS (written into its hook's slot, no key): $RS_ANSWER_PICKED"; return 0 ;;
            3) die "$RS_REASON" 3 ;;
            *) die "$RS_REASON" 4 ;;
        esac
    fi
    case "$ACTION" in
        send)        submit_or_die "$PID" "$TEXT" 3
                     if [[ "$RS_SUBMIT_STATE" == queued ]]; then
                         note "queued (session busy) — confirmed in its queue of pid $PID, not run yet ($RS_SUBMIT_TRIES Enter press(es)): $TEXT"
                     else note "submitted to pid $PID (confirmed in its transcript after $RS_SUBMIT_TRIES Enter press(es)): $TEXT"; fi ;;
        exit)        do_exit ;;
        end-exit)    do_end_exit ;;
        cls-restart) do_cls_restart ;;
        relaunch)    do_relaunch "$dir" ;;
        answer|answer-dialog|answer-all|decline|chat-about)
                       case "$ACTION" in answer) rs_answer_ask "$PID" ;; answer-all) rs_answer_round "$PID" ;;
                                         decline) rs_decline_ask "$PID" ;; chat-about) rs_chat_ask "$PID" ;;
                                         *) rs_answer_dialog "$PID" "$ANS_LABEL" "${ANS_OPTS[@]}" ;; esac
                       case $? in
                         0) note "answered pid $PID's ${ANS_LABEL:-question}${ANS_LABEL:+ dialog}: $RS_ANSWER_PICKED (it closed)" ;;
                         3) die "$RS_REASON" 3 ;;
                         *) die "$RS_REASON. $(blind_note)" 4 ;;
                       esac ;;
    esac
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
main "$@"
