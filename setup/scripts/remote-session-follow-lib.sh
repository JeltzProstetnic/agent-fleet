#!/usr/bin/env bash
# remote-session-follow-lib.sh — what the shutdown-follow mechanism (CFG-1043 / CFG-1044) shares with
# the remote-session libs: the TYPING STAMP and the judgement of a shutdown turn. Sourced by
# remote-session-lib.sh (at its end, like the submit lib); not run.
#
# The stamp: global/hooks/shutdown-follow.sh arms a watcher whenever a real prompt holds `cls` or `end`
# as a word. A line that remote-session typed itself (the caretaker's `cls` in cls-restart, a sent brief
# holding "end") must not arm one — the caretaker's script types /clear itself, and two /clears plus two
# `startup`s would follow. So the typing primitives (rs_type_text, rs_type_line) leave, BEFORE the keys,
# "<line>\n<epoch>\n<token>" at $RS_FOLLOW_DIR/stamp.<pid>; the hook, seeing a prompt equal to a fresh
# stamp's line, consumes it, cancels a pending watcher and arms nothing — unless <token> is the pending
# watcher's own (SHUTDOWN_FOLLOW_TOKEN in its environment: its /clear and `startup` change nothing). The
# stamp is written before the write because the hook can fire before the write returns (rs_type_line
# carries the Enter); a write that FAILS removes it again (rs_type_text / rs_type_line), as does a give-up
# that clears the line from the input box (rs_unstamp) — else the stale stamp would eat the user's next
# real `cls` for an hour, silently.
# Overridable: SHUTDOWN_FOLLOW_DIR (the hook reads the same), SHUTDOWN_FOLLOW_TOKEN (the watcher).

# rs_follow_dir — the state dir the hook reads (resolved per call: tests set it after sourcing)
rs_follow_dir() { printf '%s' "${SHUTDOWN_FOLLOW_DIR:-$HOME/.local/state/shutdown-follow}"; }

# rs_stamp_typed <pid> <text> — leave the stamp for <pid>; never fails the typing (0 whatever happens).
# CFG-1257: beside it, a record the hook never consumes, "<line>\n<epoch>" at typed.<pid> (overwritten by the
# next typed line) — lib-dnd.sh reads it so a line a driver typed (a caretaker's brief, `startup`) does not
# count as the user's message that ends DND. CFG-1274: a third line `user` when the typing gate was passed on
# the user's words and those words ARE this line (rs_typed_on_users_words) — the AFOS chat passes his line as
# --ordered — so lib-dnd.sh counts that line as the user's; a two-line record stays a driver's, as before.
rs_stamp_typed() {
    local d now tmp by=""; d=$(rs_follow_dir); tmp="$d/stamp.$1.tmp.$$"
    mkdir -p "$d" 2>/dev/null || return 0
    printf -v now '%(%s)T' -1
    { printf '%s\n%s\n%s\n' "$2" "$now" "${SHUTDOWN_FOLLOW_TOKEN:-}" > "$tmp" && mv -f "$tmp" "$d/stamp.$1"; } 2>/dev/null \
        || rm -f "$tmp" 2>/dev/null
    rs_typed_on_users_words "$2" && by=$'user\n'
    { printf '%s\n%s\n%s' "$2" "$now" "$by" > "$tmp" && mv -f "$tmp" "$d/typed.$1"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
    return 0
}

# rs_typed_on_users_words <line> — 0 when the words the typing gate passed on (RS_GATE_ORDERED, the user's
# --ordered words; remote-session-gate-lib.sh) are this very line, whitespace-normalised; 1 for other words
# (a click's description), for no words (the care path, a self-typing session) and for an empty line.
rs_typed_on_users_words() {
    local -a a b; local l="${1-}" w="${RS_GATE_ORDERED-}"
    l="${l//[[:space:]]/ }"; w="${w//[[:space:]]/ }"   # every whitespace (a newline too) is one separator
    read -r -a a <<< "$l"; read -r -a b <<< "$w"
    [[ -n "${a[*]-}" && "${a[*]-}" == "${b[*]-}" ]]
}

# rs_unstamp <pid> — the line never reached the session (a refused write) or left the input box unsent (a
# give-up cleared it): the stamp goes with it
rs_unstamp() { rm -f "$(rs_follow_dir)/stamp.$1" 2>/dev/null; return 0; }

# ── the driver marker (CFG-1277) ──────────────────────────────────────────────
# A driver (remote-session.sh end-exit / cls-restart / relaunch) types the follow-up command itself, so while it
# drives a shutdown the session's own shutdown-follow mechanism must type none. The stamp keeps the PROMPT hook from
# arming on the driver's `end` / `cls`; the Stop hook (CFG-1201) arms on the completion turn and had no way to know a
# driver was waiting — 2026-12-04 09:52 the driver and the watcher it armed both typed /exit into one input line, the
# session got `/exit/exit` as a message, the relaunch gave up. So before its first key the driver leaves
# "<driver pid>\n<driver start ticks>\n<action>\n<epoch>" at $RS_FOLLOW_DIR/driver.<pid>, and both hooks and the
# watcher stand down while that driver LIVES (rs_driver_live: the pid alive and, where /proc is readable, its start
# time unchanged — a reused pid is not the driver). The driver removes it on every exit path (rs_driver_hold sets the
# EXIT trap); a marker whose driver is gone is stale: ignored and removed by the next reader.
RS_DRIVER_PID="" RS_DRIVER_ACTION=""   # rs_driver_live: the live driver's pid and action

# rs_proc_start <pid> — its start time (clock ticks since boot: /proc/<pid>/stat field 22, the 20th word after the
# comm's closing paren); nothing where /proc is not readable
rs_proc_start() { local s; { read -r s < "/proc/$1/stat"; } 2>/dev/null || return 0; s="${s##*) }"; set -- $s; echo "${20:-}"; }

# rs_driver_hold <target pid> <action> — leave the marker for <target pid>, naming THIS script ($$) as the driver, and
# arrange its removal when the shell exits: `trap … EXIT` in the CALLER's shell — a subshell's, when called from one —
# which is the point: every die, every return path. 0 held; 1 + RS_REASON when it cannot be written (the caller refuses
# the action: without the marker two parties could type).
rs_driver_hold() {
    local d now tmp; d=$(rs_follow_dir); tmp="$d/driver.$1.tmp.$$"
    RS_REASON=""; printf -v now '%(%s)T' -1
    if ! mkdir -p "$d" 2>/dev/null || ! { printf '%s\n%s\n%s\n%s\n' "$$" "$(rs_proc_start $$)" "$2" "$now" > "$tmp" && mv -f "$tmp" "$d/driver.$1"; } 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        RS_REASON="cannot write the driver marker $d/driver.$1 — the session's own shutdown-follow would type the follow-up too; nothing typed"
        return 1
    fi
    # shellcheck disable=SC2064
    trap "rs_driver_release $1" EXIT
}

# rs_driver_release <target pid> — remove the marker when it is ours ($$); another driver's stays. Never fails.
rs_driver_release() {
    local f p; f="$(rs_follow_dir)/driver.$1"
    { read -r p; } 2>/dev/null < "$f" || return 0
    [[ "$p" == "$$" ]] && rm -f "$f" 2>/dev/null
    return 0
}

# rs_driver_live <target pid> — 0 while a LIVE driver holds <target pid>'s shutdown (RS_DRIVER_PID / RS_DRIVER_ACTION
# name it); 1 with no marker, or one whose driver is gone — stale, removed here. A pid alive with another start time is
# a reused pid, not the driver. Pure bash: the hooks call it on every Enter and every turn end.
rs_driver_live() {
    local f p st act; f="$(rs_follow_dir)/driver.$1"
    RS_DRIVER_PID="" RS_DRIVER_ACTION=""
    { read -r p; read -r st; read -r act; } 2>/dev/null < "$f" || return 1   # stderr first: a missing file says nothing
    if [[ "$p" =~ ^[0-9]+$ ]] && kill -0 "$p" 2>/dev/null && { [[ -z "$st" ]] || [[ "$(rs_proc_start "$p")" == "$st" ]]; }; then
        RS_DRIVER_PID="$p" RS_DRIVER_ACTION="$act"; return 0
    fi
    rm -f "$f" 2>/dev/null; return 1
}

# ── the shutdown turn ─────────────────────────────────────────────────────────
# A turn COMPLETED the shutdown when it ended (system/turn_duration) and its last assistant text has a line
# starting "Shutdown complete" (CFG-1001): tool output, a quoted phrase, or the phrase followed by more work
# never count. A QUOTED completion is not the session's own either — a line inside a ``` / ~~~ fence or on a
# `>` blockquote line is dropped before the test (a live answer that quotes the row must never /exit a
# session; 0 of 274 real completions were written that way). The `Next: /exit|/clear` hint is read from the
# same visible text. Three judges share this script, RS_SHUTDOWN_MODE selects:
#   last   exit 0 when the LAST completed turn after the offset is a completion (rs_shutdown_reported —
#          remote-session's end-exit / cls-restart: a later prompt and its answer VOID the shutdown there)
#   first  print the hint ("exit" | "clear" | "none") of the FIRST completed turn after the offset and exit 0;
#          exit 1 when none (rs_shutdown_turn — the watcher: it is cancelled by the user's prompts itself,
#          and a synthetic turn that starts and ends between two polls must not hide the shutdown)
#   stop   print "<byte offset where the LAST turn began> <hint>" and exit 0 when that turn's final assistant
#          text is a completion — ended (turn_duration seen) or still OPEN: Claude Code writes the turn_duration
#          row only after its Stop hooks return (rs_shutdown_stop_turn — the Stop hook, CFG-1201); exit 1 when
#          not. A tool call after the line, or a later turn, is not a completion here. With RS_SHUTDOWN_TEXT_FD
#          set, the text on that fd IS the turn's final text (the Stop payload's last_assistant_message): it is
#          judged by the same rules in place of the transcript's last text, which may not be on disk yet
#          (2026-12-03 13:27: the hook ran before Claude Code wrote the final text row); the offset still comes
#          from the transcript. An fd, not an env value: one env string is capped at 128 KiB (E2BIG, silently).
# The rows are read as bytes, so the offsets are byte offsets (the ones tail -c and the hook's stat work in).
RS_SHUTDOWN_PY='import json,os,re,sys
mode = os.environ.get("RS_SHUTDOWN_MODE", "last")
own = None   # stop: the final text as the Stop payload carries it, read from the fd RS_SHUTDOWN_TEXT_FD names
if os.environ.get("RS_SHUTDOWN_TEXT_FD"):
    own = os.fdopen(int(os.environ["RS_SHUTDOWN_TEXT_FD"]), encoding="utf-8", errors="replace").read().rstrip("\n") or None
def visible(text):
    out, fence = [], False
    for l in text.splitlines():
        s = l.strip()
        if s.startswith("```") or s.startswith("~~~"): fence = not fence; continue
        if fence or s.startswith(">"): continue
        out.append(l)
    return "\n".join(out)
def completion(text):
    return text is not None and re.search(r"(?m)^[\s*_#-]*Shutdown complete", visible(text)) is not None
hint_re = re.compile(r"Next:\s*`?/(exit|clear)\b")
def hint(text):
    m = hint_re.findall(visible(text)); return m[-1] if m else "none"
last, done, first = None, False, None
start, pos, ended = 0, 0, None   # stop: where the current turn began; its judgement once its turn_duration row landed
for line in sys.stdin.buffer:
    at = pos; pos += len(line)
    try: d = json.loads(line)
    except Exception: continue
    if d.get("type") == "system" and d.get("subtype") == "turn_duration":
        ok = completion(last)
        done = ok
        if ok and first is None: first = hint(last)
        ended = (ok, hint(last) if ok else "none")
        last = None
    elif d.get("type") == "assistant":
        c = (d.get("message") or {}).get("content")
        if isinstance(c, str): c = [{"type": "text", "text": c}]
        for b in c or []:
            if b.get("type") == "text": last = b.get("text") or ""
            elif b.get("type") == "tool_use": last = None
        ended = None
    elif d.get("type") == "user":
        c = (d.get("message") or {}).get("content")
        if not (isinstance(c, list) and any(b.get("type") == "tool_result" for b in c)):
            last = None; start = at; ended = None
if mode == "last": sys.exit(0 if done else 1)
if mode == "first":
    if first is None: sys.exit(1)
    print(first); sys.exit(0)
if own is not None: ended, last = None, own
ok, h = ended if ended is not None else (completion(last), hint(last) if completion(last) else "none")
if not ok: sys.exit(1)
print(start, h)'

# rs_shutdown_turn <transcript> <offset> — the watcher's judge: 0 and the hint ("exit" | "clear" | "none") of
# the first turn after byte <offset> that completed the shutdown; 1 when there is none (or no transcript).
rs_shutdown_turn() {
    [[ -f "$1" ]] || return 1
    tail -c +"$(( $2 + 1 ))" "$1" 2>/dev/null | RS_SHUTDOWN_MODE=first python3 -I -c "$RS_SHUTDOWN_PY"
}

# rs_shutdown_stop_turn <transcript> [window] [text] — the Stop hook's judge (CFG-1201): 0 and "<offset> <hint>" when
# the transcript's LAST turn — ended, or still open at Stop time — has a completion as its final assistant text;
# <offset> is the byte where that turn began (its prompt row), the arming offset the watcher then judges from
# (rs_shutdown_turn finds this very turn once its turn_duration row lands); <hint> exit | clear | none. 1 when
# not (or no transcript). Only the last [window] bytes are read (RS_SHUTDOWN_WINDOW, 1 MiB): a turn's closing text
# is always within them; a turn longer than the window gets the window's start as its offset — mid-turn, mid-row,
# which the judges skip as a cut row — and is still found from there. A non-empty [text] is the turn's final text as
# Claude Code reports it (the Stop payload's last_assistant_message, CC 2.1.280) and is judged in place of the
# transcript's last text — which the 2026-12-03 13:27 race showed may not be on disk yet; the offset still comes
# from the transcript, whose prompt row is down at turn start.
rs_shutdown_stop_turn() {
    local w="${2:-${RS_SHUTDOWN_WINDOW:-1048576}}" size base out
    [[ -f "$1" && "$w" =~ ^[0-9]+$ ]] || return 1
    size=$(stat -c %s "$1" 2>/dev/null) || return 1
    base=$(( size > w ? size - w : 0 ))
    out=$(tail -c +"$(( base + 1 ))" "$1" 2>/dev/null | RS_SHUTDOWN_MODE=stop RS_SHUTDOWN_TEXT_FD="${3:+3}" python3 -I -c "$RS_SHUTDOWN_PY" 3<<<"${3:-}") || return 1
    echo "$(( base + ${out%% *} )) ${out##* }"
}

# rs_shutdown_next <transcript> <offset> — "exit" | "clear" | "": that turn's hint alone (nothing when none)
rs_shutdown_next() {
    local h; h=$(rs_shutdown_turn "$1" "$2") || return 0
    [[ "$h" == none ]] || echo "$h"
}
