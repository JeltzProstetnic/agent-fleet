#!/usr/bin/env bash
# care-watch.sh — the caretaker's watch for session caretaking (CFG-1021, `care` / `care off`).
#
# The caretaker runs it as a Claude Code Monitor ON PURPOSE, not as a tmux job: it must die with the
# caretaker session. Every stdout line is one event and nothing else is ever printed:
#   standby (care armed)  CARE_START               AFK on (the flag exists), from any channel — switched on after
#                                                  `care`, or already on when it armed (CFG-1078). This watch is the
#                                                  ONLY writer of armed → active, under the care lock: once in total.
#                                                  Followed at once by CARE_MODE (below): the shift's work mode
#   active (the shift)    CARE_MODE <t>+<c> …      CFG-1761: the work mode — tokens burn|save, compute warm|cold — with its
#                                                  recipe, who set it and when (or "default: no mode was ever set"); at the
#                                                  shift's start and once per change of ~/.afd-care.mode (afx care mode,
#                                                  or the user's typed words through the prompt hook; lib-care-mode.sh)
#                         CARE_CTX_<label>_<pct>   a session reached the stored restart threshold (once per
#                                                  session id)
#                         CARE_GONE_<label>        a watched session's process is gone, or a scoped project has none
#                         CARE_BACK_<label>_<pid>  a GONE label has a live session again
#                         CARE_ACCOUNT_AT_<pct>    the watched account's 7-day usage reached CARE_ACCOUNT_PCT; once
#                                                  per account until it drops below the line again
#                         CARE_STATUS_UNREADABLE   the account status file cannot be read (once per spell)
#                         CARE_5H_RESET [<label>…] a 5-hour window of the watched account that reached CARE_5H_PCT
#                                                  has reset (first poll ≥ CARE_5H_GRACE s after its resetsAt; once
#                                                  per window, by the clock alone — CFG-1335); the labels are the
#                                                  watched sessions whose transcript ends on a usage-limit stop
#                         CARE_7D_RESET <account>  the 7-day window of an account that is active (or CARE_ACCOUNT's)
#                                                  or reached CARE_7D_PCT has reset (first poll ≥ CARE_7D_GRACE s after
#                                                  its resetsAt; once per account and window, by the clock — CFG-1376)
#                         CARE_IDLE_<label>_<min> <mode>   the session is idle — its own record says so (status "idle": not busy, not
#                                                  "waiting" at a dialog), or (CFG-1700, F13) its record says "shell" (a background
#                                                  Bash, Monitor or agent runs) while its transcript's last turn has ended, idle
#                                                  since the transcript's last write — for CARE_IDLE_MIN minutes or more, and again
#                                                  every CARE_IDLE_MIN while it stays idle, <min> growing (30, 60, 90 …; CFG-1410,
#                                                  Q-CFG-IDLE — the night of 2026-12-25 one line per stretch left every session
#                                                  idle for hours; lib-care-idle.sh); <mode> = the work mode, "burn+warm" …
#                                                  (CFG-1761), so the caretaker's recipe (session-care.md §Work modes) needs
#                                                  no lookup — under save+cold the session is still reported
#                         CARE_JOB_DONE_<label>_<job> <rc> (log <path>)   Q-CFG-IDLE: a tmux-launch.sh job that session launched
#                                                  (session_id in the job's .meta) ended while it sits idle — once per launch; the
#                                                  caretaker wakes it with the result (lib-care-idle.sh)
#                         CARE_AGENT_WAIT_<label>_<pid> <min> min (agents: <n>, oldest <age>)   CFG-1775: the session ended a turn
#                                                  while background agents it started still ran; Claude Code holds the turn ("✻ Waiting
#                                                  for N background agent(s) to finish") and takes no line — the record shell or busy, the
#                                                  transcript's turn_duration row with pendingBackgroundAgentCount (lib-rs-turn.py's reason
#                                                  in LIVE_WHY); at CARE_AGENT_WAIT_MIN min (15), then every CARE_AGENT_WAIT_REPEAT (30);
#                                                  never idle here: no CARE_IDLE, a wanted restart BLOCKED (lib-care-agentwait.sh)
#                         CARE_LEDGER_DUE <id> <trigger>  an open item of the caretaker's ledger (the `## Ledger`
#                                                  section of the care pending file, lib-care-ledger.sh) whose
#                                                  machine-checkable trigger holds — the clock, an account's 7-day or
#                                                  5-hour figure, a tmux-launch job's end, a 5-hour or 7-day reset;
#                                                  once per item (CFG-1467)
#                         CARE_LEDGER_OPEN <n> <ids>  while items are open: at the first poll and every
#                                                  CARE_LEDGER_REMIND s (30 min) after, so a caretaker that lost the
#                                                  thread is reminded; free-text items are listed here, never DUE
#                         CARE_RESTARTING_<label>_<pid> [record shell, turn over; background: <shells> — left running, not killed]
#                                                  CFG-1638: the watch itself restarts a watched session — past the stored
#                                                  threshold once it has been idle CARE_RESTART_IDLE_MIN minutes (15), or at its
#                                                  next idle moment after its `afx care ask restart` — through `remote-session.sh
#                                                  <pid> cls-restart --caretaker <owner>` as a detached tmux-launch.sh job
#                                                  (lib-care-restart.sh); once per session id, never two at once for one session.
#                                                  Idle = the record's "idle", or (CFG-1700) "shell" with the transcript's turn
#                                                  over (lib-rs-turn.py, CFG-1752's rule); then the suffix names the claude pid's
#                                                  shell children with their ages — the watch kills none
#                         CARE_RESTART_BLOCKED_<label>_<pid> status <st> (asked <n> min ago | past the threshold <n> min): <why>; background: <shells> — nothing typed, nothing killed
#                                                  CFG-1700: a restart is wanted but the session is not idle (mid-turn, a dialog, a
#                                                  busy record — a Workflow wait included) CARE_RESTART_IDLE_MIN min; once per stretch
#                         CARE_RESTARTED_<label>_<pid>    that job ended with exit 0
#                         CARE_RESTART_FAILED_<label>_<pid> rc <rc>: <reason>   it did not: rc 3 (refused before a key was
#                                                  typed — a dialog, a held question, CFG-1595) is said once and retried every
#                                                  CARE_RESTART_RETRY s (600) while the session is idle; any other rc, or
#                                                  "launch: …", is final for that session id — read the log it names
#                         CARE_ASK <label> <id> (pid <pid>, <pct> %): <text>   a watched session ran `afx care ask "<text>"`; `(pid -, - %)`:
#                                                                 a note from no session — a start remote-session.sh refused (CFG-1699)
#                                                  (once per request); a restart request reads "… restart — auto: …" and is
#                                                  the watch's own: nothing to do
#                         CARE_PEER_<kind>_<from> <id> <text> [sessions: <labels>] (ordered: <words>)
#                                                  CFG-1634 S2: another machine's caretaker sent this over the key (afos-remote.sh
#                                                  care.peer → care-peer.sh in → ~/.afd-care.peer.d/in/<id>, outside the care
#                                                  state dir so no arming wipes it); once per message — told= is written into
#                                                  the message itself (lib-care-peer.sh), so a new shift repeats nothing.
#                                                  Information: nothing types, nothing restarts (slices B/C give kinds actions)
#                         TMP_INODES: <pct>% — top: <dir> (<n> files), …   CFG-1767: /tmp inode use ≥ 80 %, once per crossing
#                                                  and per 5-point rise (tmp-inode-check.sh --once; CARE_TMP_CHECK overrides);
#                                                  INOTIFY: <used>/<max> … the same for inotify instances (CFG-1791, CARE_INOTIFY_CHECK)
#   always                CARE_OFF                 the arming this watch started under ended (`care off`, or a
#                                                  new arming replaced it); exit 0
#   refusals              CARE_WATCH_FOREIGN (exit 3: run in a session that is not the caretaker),
#                         CARE_WATCH_BROKEN (exit 2: lib-care.sh or one of lib-care-{ledger,restart,peer,idle,mode,agentwait}.sh not found, or flock missing)
# <label> = the session's project directory basename (a worktree counts as its project), the name
# remote-session.sh resolves. Sessions by discovery, never a list: every live process whose argv0 is
# claude or claude.exe (Claude Code's ugrep helpers share its comm, not its argv0) with an interactive
# session record in its own config dir (CLAUDE_CONFIG_DIR from its environment, so `af --account`
# profiles count) whose procStart is that pid's start time — the caretaker excluded, restricted to
# the stored scope. A project that leaves the scope (a new `care <projects>`) is forgotten without
# GONE. Context % from the statusline sidecar .context-budget-<session id>.json, else the transcript's
# last usage over CARE_CTX_WINDOW. State lives in $CARE_STATE_DIR: dedupe marks (`seen`), so a
# re-armed watch repeats nothing, and a heartbeat (`beat`: "<epoch> <poll> <watch pid>") every loop,
# which the caretaker's prompt hook checks. Nothing is printed or written for an arming that ended.
# A full 5-hour window (usage.fiveHour of the watched account) is marked "5h full <account> <reset
# epoch, rounded to the minute against cswap's jitter>", flipped to "5h done …" when it fires; done
# marks more than 6 h past their reset are pruned. The 7-day window of EVERY account that is active, named
# by CARE_ACCOUNT, or at CARE_7D_PCT is marked "7d full <account> <reset epoch>" / "7d done …" the same
# way, so a 7-day refill wakes the caretaker too (CFG-1376: an account's refill at 22:00 left it idle 74 min).
# A usage-limit stop is Claude Code's synthetic assistant line (isApiErrorMessage true, error
# "rate_limit" / apiErrorStatus 429, quotaLimits) as the last user/assistant line in the transcript's last 64 KB.
# Idle time runs from the record's statusUpdatedAt (else updatedAt), Claude Code's own idle-since: it writes it
# only when the status changes, and its fleet view counts idle time from it; a transcript's last write cannot tell
# a long tool call from idling. A stretch is marked "idle <session id> <since ms> <half hours told>" (lib-care-idle.sh)
# and pruned once it is no longer that live session's current stretch; a job's wake is marked "job <launch id>".
# The ledger (CFG-1467) is read every poll from the file lib-care-ledger.sh resolves (the newest
# docs/pending-care-*.md with Action: present in the caretaker project's dir — CARE_LEDGER_DIR, else its registry
# row — or CARE_LEDGER_FILE outright); a fired item is "ledger due <id>", the reminder "ledger open <epoch>", both
# pruned when no such item is open any more. A job trigger reads tmux-launch's record in CARE_JOBS_DIR.
# Restarts (CFG-1638) are decided under the lock in emit (lib-care-restart.sh care_restart_events: the record
# restart.<sid> is written state=queued there, so two watches never launch one session twice) and launched after it
# (care_restart_launch, in scan), because tmux-launch.sh takes a moment; `afx care ask` requests live in ask/<id>.
# The channel's outbox (CFG-1634 S2, ~/.afd-care.peer.d/out) is retried once per poll in any state (peer_retry → care-peer.sh
# retry, quietly); its knobs are lib-care-peer.sh's (CARE_PEER_DIR, CARE_PEER_LOG, CARE_PEER_KEEP) and care-peer.sh's
# (CARE_PEER_RUNNER — tests pass a stand-in for the hop —, CARE_PEER_THIS, CARE_PEER_MACHINES).
#
# Env (every path overridable, so tests run in a temp HOME): CARE_POLL (s, default 120), CARE_ONCE (one
# loop, then exit), CARE_CC_DIR, CARE_PROC, CARE_SIDECAR_DIR, CARE_STATUS_FILE (absent dir = no account
# watching), CARE_ACCOUNT (alias or number; default the active account), CARE_ACCOUNT_PCT (95), CARE_5H_PCT
# (95), CARE_5H_GRACE (s, 60), CARE_7D_PCT (95), CARE_7D_GRACE (s, 60), CARE_CTX_WINDOW (1000000), CARE_IDLE_MIN
# (min, 30; the idle line's period too), CARE_LEDGER_FILE, CARE_LEDGER_DIR, CARE_LEDGER_REMIND (s, 1800), CARE_JOBS_DIR
# (tmux-launch's TMUX_LAUNCH_JOBS_DIR: the ledger's job triggers and the idle sessions' finished jobs), CARE_RESTART_IDLE_MIN
# (min, 15), CARE_RESTART_RETRY (s, 600), CARE_RESTART_LAUNCH (the job
# launcher, default tmux-launch.sh beside this script; tests pass a stand-in), CARE_RS_CMD (remote-session.sh beside
# this script), CARE_TURN_PY (lib-rs-turn.py beside this script; CFG-1700), CARE_BG_MIN_AGE (s, 30),
# CARE_MODE_FILE (the work mode, default ~/.afd-care.mode; CFG-1761), CARE_AGENT_WAIT_MIN (min, 15) + CARE_AGENT_WAIT_REPEAT (min, 30; CFG-1775),
# CARE_LIB (lib-care-ledger.sh and lib-care-restart.sh are read beside it), CARE_TEST_HOLD (tests only: seconds to
# hold the lock between reading armed and writing active), CARE_NOW (tests only: the epoch the 5-hour, 7-day, idle
# and ledger checks take as now), plus lib-care.sh's CARE_FILE, CARE_STATE_DIR, CARE_AFK_FILE, CARE_LOG,
# CARE_CLAUDE_PID, CARE_LOCK_WAIT, CARE_FLOCK.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CARE_LIB="${CARE_LIB:-$SCRIPT_DIR/../../global/hooks/lib-care.sh}"
LIB_DIR=""
for _f in "$CARE_LIB" "$HOME/.claude/hooks/lib-care.sh"; do
    source "$_f" 2>/dev/null && { LIB_DIR="$(dirname "$_f")"; break; }
done
if [[ -z "$LIB_DIR" ]]; then
    echo "CARE_WATCH_BROKEN: lib-care.sh not found ($CARE_LIB); the watch cannot run"
    exit 2
fi
# the libs beside lib-care.sh, in this order: idle (Q-CFG-IDLE) after restart, whose job readers it uses; mode (CFG-1761); agentwait (CFG-1775);
# order (CFG-1793: peer orders typed here and confirmed back) after peer, whose fields it reads; remote (CFG-1794: idle sessions
# on the other machines) after idle and mode, whose count and tag it uses
for _l in ledger restart peer order idle mode agentwait remote; do
    source "$LIB_DIR/lib-care-$_l.sh" 2>/dev/null && continue
    echo "CARE_WATCH_BROKEN: lib-care-$_l.sh not found beside $LIB_DIR/lib-care.sh (redeploy: sync.sh deploy); the watch cannot run"
    exit 2
done
CARE_SCRIPTS="$SCRIPT_DIR"   # CFG-1638: the restart jobs run tmux-launch.sh and remote-session.sh from beside this script
CARE_TURN_PY="${CARE_TURN_PY:-$SCRIPT_DIR/lib-rs-turn.py}"   # CFG-1700: the turn judgement (CFG-1752's one rule)
[[ -f "$CARE_TURN_PY" ]] || { echo "CARE_WATCH_BROKEN: lib-rs-turn.py not found ($CARE_TURN_PY; beside care-watch.sh) — a shell record could not be judged idle; the watch cannot run"; exit 2; }
if ! command -v "${CARE_FLOCK:-flock}" >/dev/null 2>&1; then
    echo "CARE_WATCH_BROKEN: flock missing"
    exit 2
fi
POLL="${CARE_POLL:-120}"
CC_DIR="${CARE_CC_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"
SIDECARS="${CARE_SIDECAR_DIR:-${CONTEXT_BUDGET_DIR:-$HOME/.claude}}"
STATUS="${CARE_STATUS_FILE:-$HOME/.local/state/cswap-fleet/status.json}"
ACCT_PCT="${CARE_ACCOUNT_PCT:-95}"
H5_PCT="${CARE_5H_PCT:-95}" H5_GRACE="${CARE_5H_GRACE:-60}" H5_KEEP=21600   # 5-hour marks kept 6 h past their reset
D7_PCT="${CARE_7D_PCT:-95}" D7_GRACE="${CARE_7D_GRACE:-60}" D7_KEEP=21600   # 7-day marks likewise (done marks only outlive a stale file)
WINDOW="${CARE_CTX_WINDOW:-1000000}"
LEDGER_REMIND="${CARE_LEDGER_REMIND:-1800}"; [[ "$LEDGER_REMIND" =~ ^[0-9]+$ ]] || LEDGER_REMIND=1800   # CFG-1467
LEDGER_JOBS_DIR="${CARE_JOBS_DIR:-${TMUX_LAUNCH_JOBS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/tmux-jobs}}"
CARE_LOCK_WAIT="${CARE_LOCK_WAIT:-30}"   # a busy lock skips this loop; the next one retries
declare -A LIVE_CFG=() LIVE_WHY=() LIVE_TSINCE=()   # session id → its config dir / the transcript's reason / the record's statusUpdatedAt, from collect
H5_FIRED="" D7_FIRED=""                  # set by five_hour / seven_day for the ledger's reset triggers, per poll

beat() {
    local now tmp="$CARE_D/beat.tmp.$$"
    printf -v now '%(%s)T' -1
    mkdir -p "$CARE_D" 2>/dev/null
    printf '%s %s %s\n' "$now" "$POLL" "$$" > "$tmp" 2>/dev/null && mv -f "$tmp" "$CARE_D/beat" 2>/dev/null
}

# mine — under the lock: the care file still holds the arming this watch started under
mine() { care_read && [[ "$CARE_EPOCH" == "$MY_EPOCH" && "$CARE_OWNER" == "$MY_OWNER" ]]; }

# try_start — under the lock: armed (still this watch's arming) and AFK on → active. AFK that was already on
# when `care` armed counts (CFG-1078, the owner 2026-11-18: "care must not wait for afk to start").
try_start() {
    mine && [[ "$CARE_STATE" == armed ]] || return 0
    # the owner 2026-12-20: "care on means the shift starts from now on" — AFK gates it only after `care … afk`
    [[ -f "$CARE_D/start-at-afk" && ! -f "$CARE_AFK" ]] && return 0
    [[ -n "${CARE_TEST_HOLD:-}" ]] && sleep "$CARE_TEST_HOLD"
    care_write active "$CARE_EPOCH" "$CARE_OWNER" "$CARE_PROJECT" "$CARE_SID" "$CARE_THRESHOLD" "$CARE_SCOPE" || return 0
    CARE_STATE=active
    care_log "care-active by=watch project=$CARE_PROJECT"
    echo CARE_START
    care_mode_start_line   # CFG-1761: the shift's work mode (the default said so), marked so emit repeats nothing for it
}

is_claude() {   # <pid> — argv0 is claude or claude.exe
    local a=""
    { IFS= read -r -d '' a < "$CARE_P/$1/cmdline"; } 2>/dev/null
    a="${a##*/}"
    [[ "$a" == claude || "$a" == claude.exe ]]
}

start_of() {    # <pid> — field 22 (start time) of its /proc stat
    local s="" f=()
    { read -r s < "$CARE_P/$1/stat"; } 2>/dev/null || return 1
    s="${s##*) }"; read -r -a f <<< "$s"
    echo "${f[19]-}"
}

config_dir_of() {   # <pid> → its CLAUDE_CONFIG_DIR, else CC_DIR
    local kv
    while IFS= read -r -d '' kv; do
        [[ "$kv" == CLAUDE_CONFIG_DIR=* ]] && { echo "${kv#*=}"; return 0; }
    done 2>/dev/null < "$CARE_P/$1/environ"
    echo "$CC_DIR"
}

# ctx_pct <session id> <config dir> — the session's context %, or nothing when unknown
ctx_pct() {
    local f js=""
    f="$SIDECARS/.context-budget-$1.json"
    if [[ -f "$f" ]]; then
        { IFS= read -r -d '' js < "$f"; } 2>/dev/null
        [[ "$js" =~ \"pct\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && { echo "${BASH_REMATCH[1]}"; return 0; }
    fi
    f=$(transcript_of "$1" "$2") || return 0
    tail -c 400000 "$f" 2>/dev/null | python3 -I -c '
import json, sys
t = None
for line in sys.stdin:
    try:
        m = json.loads(line).get("message")
    except Exception:
        continue
    if isinstance(m, dict) and isinstance(m.get("usage"), dict):
        u = m["usage"]
        t = sum(int(u.get(k) or 0) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
if t is not None:
    print(t * 100 // int(sys.argv[1]))' "$WINDOW" 2>/dev/null
    return 0
}

# transcript_of <session id> <config dir> — the session's transcript (its own config dir first), or 1
transcript_of() {
    local f
    for f in "$2"/projects/*/"$1".jsonl "$CC_DIR"/projects/*/"$1".jsonl; do
        [[ -f "$f" ]] && { echo "$f"; return 0; }
    done
    return 1
}

# record_of <pid> — SID, LABEL, STATUS (idle | busy | shell | waiting, else "-"), TSINCE (statusUpdatedAt else updatedAt,
# ms, else "-") and IDLE (TSINCE for a record that says idle, else "-") from its interactive session record, if it is this pid's
record_of() {
    local cfg js=""
    cfg=$(config_dir_of "$1")
    { IFS= read -r -d '' js < "$cfg/sessions/$1.json"; } 2>/dev/null
    [[ -n "$js" ]] || { IFS= read -r -d '' js < "$CC_DIR/sessions/$1.json"; } 2>/dev/null
    # only terminal sessions: a "bg" (or any other non-interactive) kind has nothing to restart
    [[ "$js" =~ \"kind\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" && "${BASH_REMATCH[1]}" != interactive ]] && return 1
    # a headless `claude -p` (entrypoint sdk-*) records kind interactive but has no terminal either (CFG-1131)
    [[ "$js" =~ \"entrypoint\"[[:space:]]*:[[:space:]]*\"sdk ]] && return 1
    # a record for an earlier process that had this pid: its procStart is not this pid's start time
    [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) && "${BASH_REMATCH[1]}" != "$(start_of "$1")" ]] && return 1
    [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] || return 1
    SID="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] || return 1
    LABEL="${BASH_REMATCH[1]%%/.claude/worktrees/*}"; LABEL="${LABEL##*/}"; CFG="$cfg"; IDLE=- STATUS=- TSINCE=-
    [[ "$js" =~ \"status\"[[:space:]]*:[[:space:]]*\"([a-z]+)\" ]] && STATUS="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"statusUpdatedAt\"[[:space:]]*:[[:space:]]*([0-9]+) || "$js" =~ \"updatedAt\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && TSINCE="${BASH_REMATCH[1]}"
    [[ "$STATUS" == idle ]] && IDLE="$TSINCE"
    [[ -n "$LABEL" ]]
}

# collect — LIVE = "pid sid label idle pct status turn" per watched live session (idle: ms or -; pct: % or -; turn: over | mid | -
# from the transcript for a shell or busy record, lib-care-restart.sh care_turn_state — a shell record whose turn is over is idle
# since the transcript's last write, CFG-1700); LIVE_PIDS / LIVE_LABELS = " a b "
collect() {
    local d pid SID LABEL CFG IDLE STATUS TSINCE TURN TURN_WHY TURN_SINCE tr pct
    LIVE=() LIVE_PIDS=" " LIVE_LABELS=" " SCOPE_USED="$CARE_SCOPE" LIVE_CFG=() LIVE_WHY=() LIVE_TSINCE=()
    for d in "$CARE_P"/[0-9]*; do
        pid="${d##*/}"
        [[ "$pid" == "$CARE_OWNER" || "$LIVE_PIDS" == *" $pid "* ]] && continue
        is_claude "$pid" && record_of "$pid" || continue
        [[ -z "$CARE_SCOPE" || " $CARE_SCOPE " == *" $LABEL "* ]] || continue
        LIVE_PIDS="$LIVE_PIDS$pid "
        LIVE_CFG["$SID"]="$CFG"; LIVE_TSINCE["$SID"]="$TSINCE"
        tr=$(transcript_of "$SID" "$CFG") || tr=-
        care_turn_state "$STATUS" "$tr"; LIVE_WHY["$SID"]="$TURN_WHY"
        [[ "$TURN" == over ]] && IDLE="$TURN_SINCE"
        pct=$(ctx_pct "$SID" "$CFG")
        LIVE+=("$pid $SID $LABEL $IDLE ${pct:--} $STATUS $TURN")
        LIVE_LABELS="$LIVE_LABELS$LABEL "
    done
}

# account — "OK <who> <pct> <reset> <5h pct|-> <5h reset epoch|->" | UNREADABLE | nothing (no account
# state dir: not watched). The 5-hour reset is rounded to the minute: cswap's resetsAt jitters around it.
account() {
    [[ -d "$(dirname "$STATUS")" ]] || return 0
    python3 -I - "$STATUS" "${CARE_ACCOUNT:-}" << 'PY' 2>/dev/null || echo UNREADABLE
import json, sys
from datetime import datetime
d = json.load(open(sys.argv[1]))
want, accts = sys.argv[2], d.get("accounts") or []
if want:
    a = [x for x in accts if x.get("alias") == want or str(x.get("number")) == want]
else:
    a = [x for x in accts if x.get("active")] or [x for x in accts if x.get("number") == d.get("activeAccountNumber")]
s, p5, r5 = a[0]["usage"]["sevenDay"], "-", "-"
try:
    f = a[0]["usage"].get("fiveHour") or {}
    p5 = int(float(f["pct"]))
    r5 = round(datetime.fromisoformat(f["resetsAt"].replace("Z", "+00:00")).timestamp() / 60) * 60
except Exception:
    pass
print("OK", a[0].get("alias") or a[0].get("number"), int(float(s["pct"])), s.get("resetsAt") or "-", p5, r5)
PY
}

# seven_day_lines — "7D <alias> <1: active or CARE_ACCOUNT's, else 0> <pct> <reset epoch, rounded to the minute,
# or - without a resetsAt> <5-hour pct, or ->" per account with a sevenDay pct; nothing without the state dir or
# for an unreadable file (marks still fire). seven_day times only the lines with an epoch; the ledger reads every
# account's figures from them (CFG-1467).
seven_day_lines() {
    [[ -d "$(dirname "$STATUS")" ]] || return 0
    python3 -I - "$STATUS" "${CARE_ACCOUNT:-}" << 'PY' 2>/dev/null || true
import json, sys
from datetime import datetime
d = json.load(open(sys.argv[1]))
want = sys.argv[2]
for a in d.get("accounts") or []:
    u = a.get("usage") or {}
    s = u.get("sevenDay") or {}
    try:
        p7 = int(float(s["pct"]))
    except Exception:
        continue
    try:
        e = round(datetime.fromisoformat(s["resetsAt"].replace("Z", "+00:00")).timestamp() / 60) * 60
    except Exception:
        e = "-"
    try:
        p5 = int(float((u.get("fiveHour") or {})["pct"]))
    except Exception:
        p5 = "-"
    mine = bool(a.get("active")) or (want != "" and (a.get("alias") == want or str(a.get("number")) == want))
    print("7D", a.get("alias") or a.get("number"), int(mine), p7, e, p5)
PY
}

# seven_day <7D lines> — (S is emit's) remember the 7-day window of every account that is active (or
# CARE_ACCOUNT's) or at CARE_7D_PCT; at the first poll CARE_7D_GRACE s past its reset print
# CARE_7D_RESET <account> once, by the clock alone (a stale or already-refreshed file fires too) — CFG-1376.
seven_day() {
    local now l who mine pct e k kind fire=()
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    while read -r l who mine pct e _; do
        [[ "$l" == 7D && "$pct" =~ ^[0-9]+$ && "$e" =~ ^[0-9]+$ ]] || continue
        if (( (pct >= D7_PCT || mine == 1) && now < e + D7_KEEP )) && [[ -z "${S["7d done $who $e"]+x}" ]]; then
            S["7d full $who $e"]=1
        fi
    done <<< "$1"
    for k in "${!S[@]}"; do
        [[ "$k" == "7d "* ]] || continue
        read -r _ kind who e <<< "$k"
        if [[ ! "$e" =~ ^[0-9]+$ ]]; then unset 'S[$k]'
        elif [[ "$kind" == full ]] && (( now >= e + D7_GRACE )); then
            unset 'S[$k]'; S["7d done $who $e"]=1; fire+=("$who")
        elif [[ "$kind" == done ]] && (( now >= e + D7_KEEP )); then unset 'S[$k]'
        fi
    done
    (( ${#fire[@]} )) || return 0
    D7_FIRED="${fire[*]}"
    printf '%s\n' "${fire[@]}" | sort -u | sed 's/^/CARE_7D_RESET /'; return 0
}

# five_hour <account line> — (S is emit's) remember a full 5-hour window; at the first poll CARE_5H_GRACE s
# past its reset print CARE_5H_RESET once, by the clock alone (a stale or already-refreshed file fires too).
five_hour() {
    local now who p5="" r5="" k kind e fire=""
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    [[ "$1" == OK\ * ]] && read -r _ who _ _ p5 r5 _ <<< "$1"
    if [[ "$p5" =~ ^[0-9]+$ && "$r5" =~ ^[0-9]+$ ]] && (( p5 >= H5_PCT && now < r5 + H5_KEEP )) \
            && [[ -z "${S["5h done $who $r5"]+x}" ]]; then
        S["5h full $who $r5"]=1
    fi
    for k in "${!S[@]}"; do
        [[ "$k" == "5h "* ]] || continue
        read -r _ kind who e <<< "$k"
        if [[ ! "$e" =~ ^[0-9]+$ ]]; then unset 'S[$k]'
        elif [[ "$kind" == full ]] && (( now >= e + H5_GRACE )); then
            unset 'S[$k]'; S["5h done $who $e"]=1; fire=1
        elif [[ "$kind" == done ]] && (( now >= e + H5_KEEP )); then unset 'S[$k]'
        fi
    done
    [[ -n "$fire" ]] || return 0
    H5_FIRED=1
    k=$(limit_stopped)
    echo "CARE_5H_RESET${k:+ $k}"
}

# limit_stopped — the labels (sorted, once each) of the watched sessions whose transcript's last user or
# assistant line, within its last 64 KB, is a usage-limit stop (Claude Code's synthetic assistant line).
limit_stopped() {
    local l pid sid label f args=()
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label _ <<< "$l"
        f=$(transcript_of "$sid" "${LIVE_CFG[$sid]:-$CC_DIR}") && args+=("$label" "$f")
    done
    (( ${#args[@]} )) || return 0
    python3 -I - "${args[@]}" << 'PY' 2>/dev/null
import json, sys
hit, a = set(), sys.argv[1:]
for label, path in zip(a[0::2], a[1::2]):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2); f.seek(max(0, f.tell() - 65536)); data = f.read()
    except OSError:
        continue
    last = None
    for line in data.decode("utf-8", "replace").splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if isinstance(d, dict) and d.get("type") in ("user", "assistant"):
            last = d
    if last and last.get("type") == "assistant" and last.get("isApiErrorMessage") is True \
            and (last.get("error") == "rate_limit" or last.get("apiErrorStatus") == 429):
        hit.add(label)
print(" ".join(sorted(hit)))
PY
}

# emit <account line> <7D lines> — under the lock: compare with the dedupe marks, print each new event once.
# Nothing at all for an arming that ended while collect ran (care off): no event, no `seen` file;
# nor when the scope changed meanwhile (collect's sessions would not match the new scope's marks).
emit() {
    local -A S=()
    local k l pid sid label pct who
    H5_FIRED="" D7_FIRED=""
    mine && [[ "$CARE_SCOPE" == "$SCOPE_USED" ]] || return 0
    [[ -f "$CARE_D/seen" ]] && while IFS= read -r l; do [[ -n "$l" ]] && S["$l"]=1; done < "$CARE_D/seen"
    forget_unscoped
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label _ pct _ <<< "$l"
        if [[ -z "${S["pid $pid $label"]+x}" ]]; then
            k="gone $label"
            [[ -n "${S[$k]+x}" ]] && { echo "CARE_BACK_${label}_$pid"; unset 'S[$k]'; }
            S["pid $pid $label"]=1
        fi
        [[ "$pct" =~ ^[0-9]+$ ]] && (( pct >= CARE_THRESHOLD )) && [[ -z "${S["ctx $sid"]+x}" ]] \
            && { echo "CARE_CTX_${label}_$pct"; S["ctx $sid"]=1; }
    done
    for k in "${!S[@]}"; do
        [[ "$k" == "pid "* ]] || continue
        read -r _ pid label <<< "$k"
        [[ "$LIVE_PIDS" == *" $pid "* ]] && continue
        unset 'S[$k]'
        gone_once "$label"
    done
    for label in $CARE_SCOPE; do gone_once "$label"; done
    care_mode_events      # CFG-1761 (lib-care-mode.sh): CARE_MODE once per change of the work mode; first, so the idle lines' mode is the one told
    care_idle_events      # Q-CFG-IDLE (lib-care-idle.sh): CARE_IDLE every CARE_IDLE_MIN while a session stays idle …
    care_remote_idle_events   # CFG-1794 (lib-care-remote.sh): … and on the other machines, from scan's fetch
    care_job_events       # … and CARE_JOB_DONE once per tmux-launch job that ended while the session that launched it sits idle
    care_agentwait_events # CFG-1775 (lib-care-agentwait.sh): CARE_AGENT_WAIT for a turn held for background agents, at 15 min and every 30
    care_peer_events      # CFG-1634 S2: another machine's caretaker's messages, once each (told= in the message, lib-care-peer.sh); first, so a peer's restart-request is queued for this poll's restarts
    care_restart_events   # CFG-1638: asks, finished restart jobs, and the restarts to launch after the lock (RESTART_QUEUE)
    case "$1" in
        UNREADABLE) [[ -n "${S[unreadable]+x}" ]] || { echo CARE_STATUS_UNREADABLE; S[unreadable]=1; } ;;
        OK\ *) unset 'S[unreadable]'; read -r _ who pct _ <<< "$1"; k="acct $who"
               if [[ "$pct" =~ ^[0-9]+$ ]] && (( pct >= ACCT_PCT )); then
                   [[ -n "${S[$k]+x}" ]] || { echo "CARE_ACCOUNT_AT_$pct"; S[$k]=1; }
               else unset 'S[$k]'; fi ;;
    esac
    five_hour "$1"
    seven_day "${2:-}"
    ledger_events "$1" "${2:-}"
    { (( ${#S[@]} == 0 )) || printf '%s\n' "${!S[@]}"; } > "$CARE_D/seen.tmp.$$" 2>/dev/null && mv -f "$CARE_D/seen.tmp.$$" "$CARE_D/seen"
    return 0
}

# ledger_events <account line> <7D lines> — (S is emit's; CFG-1467) the ledger of the care pending file:
# CARE_LEDGER_DUE <id> <trigger> once per open item whose trigger holds (care_ledger_due, after five_hour and
# seven_day so their resets count this poll); CARE_LEDGER_OPEN <n> <ids> at the first poll with an open item and
# every LEDGER_REMIND s after; the marks of items no longer open are pruned.
ledger_events() {
    local f now i id l who p7 p5 k last="" open=" " ids="" n=0
    f=$(care_ledger_file) && care_ledger_scan "$f" || LEDGER_N=0
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    LEDGER_NOW=$now LEDGER_ACCT_DEFAULT="" LEDGER_ACCTS="" LEDGER_5H_FIRED="$H5_FIRED" LEDGER_7D_FIRED="$D7_FIRED"
    [[ "$1" == OK\ * ]] && { read -r _ who _ <<< "$1"; LEDGER_ACCT_DEFAULT="$who"; }
    while read -r l who _ p7 _ p5 _; do [[ "$l" == 7D ]] && LEDGER_ACCTS="$LEDGER_ACCTS$who $p7 ${p5:--}"$'\n'; done <<< "${2:-}"
    for (( i = 0; i < LEDGER_N; i++ )); do
        [[ "${LEDGER_STATE[i]}" == open ]] || continue
        id="${LEDGER_ID[i]}"; open="$open$id "; ids="${ids:+$ids }$id"; n=$(( n + 1 ))
        [[ -z "${S["ledger due $id"]+x}" ]] && care_ledger_due "${LEDGER_TRIGGER[i]}" \
            && { echo "CARE_LEDGER_DUE $id ${LEDGER_TRIGGER[i]}"; S["ledger due $id"]=1; }
    done
    for k in "${!S[@]}"; do
        case "$k" in
            "ledger due "*)  [[ "$open" == *" ${k#ledger due } "* ]] || unset 'S[$k]' ;;
            "ledger open "*) last="${k#ledger open }"; (( n )) || unset 'S[$k]' ;;
        esac
    done
    (( n )) || return 0
    if ! [[ "$last" =~ ^[0-9]+$ ]] || (( now - last >= LEDGER_REMIND )); then
        [[ -n "$last" ]] && unset "S[ledger open $last]"
        echo "CARE_LEDGER_OPEN $n $ids"
        S["ledger open $now"]=1
    fi
    return 0
}

# forget_unscoped — (S is emit's) with a scope set, drop the marks of labels outside it, silently
forget_unscoped() {
    local k label
    [[ -n "$CARE_SCOPE" ]] || return 0
    for k in "${!S[@]}"; do
        case "$k" in "pid "*) label="${k##* }" ;; "gone "*) label="${k#gone }" ;; *) continue ;; esac
        [[ " $CARE_SCOPE " == *" $label "* ]] || unset 'S[$k]'
    done
}

gone_once() {   # <label> — GONE once while no live session has the label (S is emit's)
    [[ "$LIVE_LABELS" == *" $1 "* || -n "${S["gone $1"]+x}" ]] && return 0
    echo "CARE_GONE_$1"
    S["gone $1"]=1
}

scan() {
    local acct d7
    collect
    acct=$(account)
    d7=$(seven_day_lines)
    RESTART_QUEUE=()
    care_remote_fetch     # CFG-1794: the other machines' sessions (a read-only hop each), before the lock
    care_locked emit "$acct" "$d7" || true
    care_restart_launch   # CFG-1638: the restarts emit queued, launched outside the lock (tmux-launch.sh takes a moment)
    care_order_deliver    # CFG-1793: peer orders typed into their sessions and judged, outside the lock (lib-care-order.sh)
    # CFG-1767: TMP_INODES once per crossing of 80 % and per 5-point rise (its mark in the state dir); fails open
    timeout -k 2 20 bash "${CARE_TMP_CHECK:-$SCRIPT_DIR/tmp-inode-check.sh}" --once "$CARE_D/tmp-inodes" 2>/dev/null </dev/null || true
    timeout -k 2 10 bash "${CARE_INOTIFY_CHECK:-$SCRIPT_DIR/inotify-check.sh}" --once "$CARE_D/inotify" 2>/dev/null </dev/null || true   # CFG-1791
}

# fleet_sync — CFG-1667 S4: this caretaker's beat to the server (`afd fleet beat --care`: the lead by the server's rules
# — the Z8 preferred, Q-1667-LEADBACK — and the fleet modes mirrored into this machine's flags by the CLI, the lead
# included in ~/.afd-care.fleet) and the fleet's care switch applied to THIS machine's shift: an EXPLICIT fleet-wide
# `care off` ends it (care_disarm fleet; the next loop says CARE_OFF — a switch nobody ever used is no verdict), a
# changed fleet threshold is taken. Bounded (8 s), never inside the care lock; no CLI, an old server or an unreachable
# one changes nothing: the local shift is the state, as before. CARE_AFD names the CLI (tests: a stand-in, or none).
fleet_sync() {
    local cli="${CARE_AFD:-$HOME/.local/bin/afd}" out t
    [[ -x "$cli" ]] || return 0
    out=$(timeout -k 2 8 "$cli" fleet beat --care 2>/dev/null </dev/null) || return 0
    [[ "$out" == *"fleet rev "* ]] || return 0
    if [[ "$out" == *"care off"* && "$out" != *"(never switched)"* ]]; then
        care_disarm fleet >/dev/null 2>&1 || true
    elif [[ "$out" =~ care\ on\ \(threshold\ ([0-9]+)\ % ]]; then
        t="${BASH_REMATCH[1]}"
        [[ "$t" == "$CARE_THRESHOLD" ]] || { care_locked _care_set_threshold "$t" >/dev/null 2>&1 || true; }
    fi
    return 0
}

# peer_retry — CFG-1634 S2: resend what this machine's caretaker could not deliver to another machine (care-peer.sh retry,
# beside this script), once per poll in any state, silently — its answers are not events; a hop is ssh with a 3 s connect
# timeout and a 20 s cap, so an unreachable machine delays a poll, never blocks it. Nothing to send: no process spawned.
peer_retry() {
    care_peer_paths
    compgen -G "$CARE_PEER_OUT/*" >/dev/null 2>&1 || return 0
    bash "$SCRIPT_DIR/care-peer.sh" retry >/dev/null 2>&1 </dev/null || true
}

main() {
    care_paths
    care_read || { echo CARE_OFF; exit 0; }
    MY_EPOCH="$CARE_EPOCH" MY_OWNER="$CARE_OWNER"
    care_my_pid
    if [[ -n "$CARE_MY_PID" && "$CARE_OWNER" != - && "$CARE_MY_PID" != "$CARE_OWNER" ]]; then
        echo "CARE_WATCH_FOREIGN: $CARE_PROJECT (pid $CARE_OWNER) is the caretaker, not this session (pid $CARE_MY_PID); run the watch there"
        exit 3
    fi
    while :; do
        care_paths
        if care_read && [[ "$CARE_EPOCH" == "$MY_EPOCH" && "$CARE_OWNER" != "$MY_OWNER" ]]; then
            # CFG-1634: the same shift under a new owner — taken over, not ended: the old caretaker must not run §Stop
            echo "CARE_TAKEN_OVER: $CARE_PROJECT (pid $CARE_OWNER) holds the shift now; this watch stops — do NOT run §Stop, the shift goes on"
            exit 0
        fi
        if ! care_read || [[ "$CARE_EPOCH" != "$MY_EPOCH" || "$CARE_OWNER" != "$MY_OWNER" ]]; then
            echo CARE_OFF
            exit 0
        fi
        beat
        peer_retry
        fleet_sync   # CFG-1667 S4: the fleet's care switch and lead; an explicit fleet-wide off ends this shift
        care_read || continue
        [[ "$CARE_STATE" == armed ]] && { care_locked try_start || true; }
        [[ "$CARE_STATE" == active ]] && scan
        [[ -n "${CARE_ONCE:-}" ]] && exit 0
        sleep "$POLL"
    done
}

main "$@"
