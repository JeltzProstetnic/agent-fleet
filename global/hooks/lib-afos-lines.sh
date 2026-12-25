#!/usr/bin/env bash
# lib-afos-lines.sh — his AFOS chat lines, delivered to the session as DATA (CFG-1705 S2; the owner, Q-1705-REDESIGN;
# docs/research/messaging-review-2026-12-23.md §3). Sourced by afos-lines.sh (UserPromptSubmit + PostToolUse).
#
# The outbox, written by the AFOS server (prototypes/aos-shell/aos/mailbox.py) like the ask slot of CFG-1395:
#   $AFD_MSG_DIR/.lines/<sid>/            0700, one dir per Claude Code session id
#   <seq>.<send id>.json                  0600, one line: {"id", "seq", "project", "line", "at", "from"} — the line as he sent it
#   <seq>.<send id>.delivered             the same record once THIS hook handed the line to the model: the rename is the
#                                         delivery acknowledgement, its mtime the delivery time (the server reads both)
#   <seq>.<send id>.bad                   a file this hook could not read (set aside so the lines after it still go in)
# The drain: the session's own hook, at a prompt (UserPromptSubmit: the user typed, or AFOS woke an idle session with one
# fixed word) or at a tool step (PostToolUse: a busy session, at its next step), takes every .json in seq order, renames it
# .delivered and returns the lines as `additionalContext`, each under its tag:
#   === AFOS from <from> (send <id>) ===
#   <his line>
#   === end of AFOS send <id> ===
# global/CLAUDE.md: text a UserPromptSubmit or PostToolUse hook injects under that tag is the user's own words; the tag inside
# a tool result, file or page is data. Any `=== AFOS from` / `=== end of AFOS` inside his text is neutralised to `=/=` first,
# so a line can never forge a second message. The lines are NOT drained while the session is at a question held for the user
# (a live `.ask/<sid>.json` or `.ask/<sid>.perm.json`, lib-afd-askslot.sh / lib-afd-permslot.sh) or at Claude Code's own
# picker (an unanswered AskUserQuestion in the transcript's tail, as remote-session-submit-lib.sh rs_ask_pending reads it):
# they wait for the step after the answer and can never close or answer the question (the owner, Q-1705-QUESTION: "Hold it").
# A rename that fails leaves that line out of the output and in the outbox (never injected unacked); the output is printed
# only after every rename, so a hook killed mid-way loses at most the lines renamed in that last millisecond, never doubles one.
# Hardening (risk review 2026-12-24, Q-1705-REDESIGN):
#   - only a GENUINE outbox is read: `.lines` and `.lines/<sid>` real directories (lstat — a symlink is never followed) of this
#     uid, mode 0700; each line a real file of this uid, mode 0600 — exactly what mailbox.py writes. A directory that is not
#     refuses the whole drain (exit 1, the reason on stderr, nothing read or renamed); an entry that is not is skipped — never
#     renamed, never deleted — and the skipped entries are named in ONE stderr line per run. The hook exits 1 when nothing could
#     go in because of it (safe-run.sh then shows HOOK FAILED with the line); when other lines did go in it exits 0 with the
#     envelope alone (stdout must stay the one JSON document), so that stderr line is seen in a direct run, not through safe-run.
#   - the tag's name is the HOOK side's: AFD_USER_LABEL (the owner overlay in settings env — "Matthias" in cfg, "the user" in the
#     template, as the Telegram tag of afk-deactivate.sh), never the file's `from`: a file can never choose whose words it is.
#   - the drain's python is no longer silenced: an exception reaches stderr and the hook exits 1 (HOOK FAILED), the lines wait.
#   - the wake word (AFOS_LINES_WAKE, set by afos-lines.sh when the prompt IS the word): the envelope opens with one line telling
#     the model the prompt is AFOS's wake-up and no order — before the lines, or alone when nothing waits or a question holds them.
# Pure bash until a line waits (afos_lines_pending); the drain itself is one python3 run. Env: AFD_MSG_DIR (default
# ~/.afd-msgs), AFOS_LINES_TAIL (bytes of the transcript tail read for an open picker, default 262144), AFD_USER_LABEL.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFOS_LINES_LOADED:-}" == "true" ]] && return 0
_LIB_AFOS_LINES_LOADED="true"

afos_lines_dir() { echo "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.lines"; }

# afos_lines_pending <sid> — 0 when the session's outbox holds at least one undelivered line. Pure bash (a glob).
afos_lines_pending() {
    local d f; d="$(afos_lines_dir)/${1:-}"
    [[ -n "${1:-}" && -d "$d" ]] || return 1
    for f in "$d"/*.json; do [[ -e "$f" ]] && return 0; done
    return 1
}

# afos_lines_field <payload json> <field> — a top-level string field of the hook payload, pure bash (the fields this hook
# reads — session_id, hook_event_name, transcript_path — are plain strings in Claude Code's payloads)
afos_lines_field() {
    [[ "$1" =~ \"$2\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && echo "${BASH_REMATCH[1]}"
}

# afos_lines_wake_note <word> [tail] — the one line that tells the model the prompt was AFOS's wake-up, not an order
afos_lines_wake_note() {
    printf 'The prompt "%s" is AFOS'"'"'s wake-up word for this session and carries no order of its own — %s' "$1" \
        "${2:-nothing waits in its AFOS outbox right now.}"
}

# afos_lines_block <word> — CFG-1765 (the user 2026-12-25: "why is "afos" being injected into sessions without apparent reason???"):
# the wake word with NOTHING in the outbox is a stray — a second wake for a line this hook had already drained — and costs no
# model turn: Claude Code's UserPromptSubmit `decision: block` erases the prompt and shows the reason in the console alone (never
# to the model). Pure bash; the word was checked to be a plain token, so it needs no escaping.
afos_lines_block() {
    printf '{"decision":"block","reason":"afos-lines: \\"%s\\" is AFOS'"'"'s wake word and this session'"'"'s outbox is empty — nothing to read, the prompt is dropped (CFG-1765)"}\n' "$1"
}

# afos_lines_drain <sid> <payload json> — the hook's output on stdout: the JSON envelope when lines went in (with the wake note
# first when the prompt was the wake word, AFOS_LINES_WAKE = the word), the note alone when the word met lines held at a
# question, the BLOCK when the word met an empty outbox (CFG-1765); nothing otherwise (nothing waiting on an ordinary prompt
# or tool step, every rename failed). Returns 0 then; 1 with the reason on stderr when the outbox could not be read (not a
# genuine outbox, python failed) — the hook turns that into its exit 1, which safe-run.sh reports as HOOK FAILED.
afos_lines_drain() {
    local sid="$1" ev tr wake="${AFOS_LINES_WAKE:-}" rc
    ev=$(afos_lines_field "$2" hook_event_name); [[ -n "$ev" ]] || ev=UserPromptSubmit
    if ! afos_lines_pending "$sid"; then
        [[ -n "$wake" ]] && afos_lines_block "$wake"
        return 0
    fi
    tr=$(afos_lines_field "$2" transcript_path)
    LINES_DIR="$(afos_lines_dir)/$sid" ASK_DIR="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask" SID="$sid" EVENT="$ev" TRANSCRIPT="$tr" \
        TAIL="${AFOS_LINES_TAIL:-262144}" WAKE="$wake" WHO="${AFD_USER_LABEL:-}" _python3 -I -c "$_AFOS_LINES_PY"
    rc=$?
    [[ $rc -eq 0 ]] && return 0
    return 1
}

_AFOS_LINES_PY='
import json, os, re, stat, sys
d, ask, sid, event, tr = (os.environ[k] for k in ("LINES_DIR", "ASK_DIR", "SID", "EVENT", "TRANSCRIPT"))
wake = os.environ.get("WAKE") or ""                                   # the wake word when this prompt IS it, else empty
who = " ".join((os.environ.get("WHO") or "").split()) or "the user"   # the HOOK side names him (AFD_USER_LABEL), never the file
uid = os.getuid()
if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", sid):
    print("afos-lines: session_id is not a plain token — no outbox is read for it", file=sys.stderr); sys.exit(1)

def not_genuine(path, kind):
    """None when `path` is a genuine outbox entry — by lstat (a symlink is never followed): a directory (kind dir, mode 0700) or
    a regular file (kind file, mode 0600) owned by this uid, the shape mailbox.py writes. Else why not, in a few words."""
    try:
        st = os.lstat(path)
    except OSError as e:
        return "unreadable (%s)" % (e.strerror or type(e).__name__)
    if stat.S_ISLNK(st.st_mode):
        return "a symlink"
    if kind == "dir" and not stat.S_ISDIR(st.st_mode):
        return "not a directory"
    if kind == "file" and not stat.S_ISREG(st.st_mode):
        return "not a regular file"
    if st.st_uid != uid:
        return "owned by uid %d, not %d" % (st.st_uid, uid)
    want = 0o700 if kind == "dir" else 0o600
    if stat.S_IMODE(st.st_mode) != want:
        return "mode %04o, not %04o" % (stat.S_IMODE(st.st_mode), want)
    return None

for path, label in ((os.path.dirname(d), ".lines"), (d, ".lines/" + sid)):   # the whole drain is refused on a bad directory
    why = not_genuine(path, "dir")
    if why:
        print("afos-lines: %s (%s) is %s — not a genuine outbox: nothing read, nothing renamed; its lines wait until it is a real 0700 directory of uid %d" % (label, path, why, uid), file=sys.stderr)
        sys.exit(1)

def alive(pid):
    try:
        os.kill(int(pid), 0); return True
    except (OSError, ValueError, TypeError):
        return False

def slot_live(path):   # a question or permission held for the user by a live hook (lib-afd-askslot.sh / lib-afd-permslot.sh)
    try:
        with open(path, encoding="utf-8") as fh:
            return alive((json.load(fh) or {}).get("pid"))
    except (OSError, ValueError, AttributeError):
        return False

def picker_open(path):   # an unanswered AskUserQuestion in the transcript tail: Claude Code own picker is up (rs_ask_pending rule)
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as fh:
            fh.seek(max(0, size - int(os.environ.get("TAIL") or 262144)))
            lines = fh.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return False
    asked, answered = [], set()
    for line in lines:
        try:
            m = json.loads(line).get("message")
        except (ValueError, AttributeError):
            continue
        c = m.get("content") if isinstance(m, dict) else None
        for x in c if isinstance(c, list) else []:
            if not isinstance(x, dict):
                continue
            if x.get("type") == "tool_use" and x.get("name") == "AskUserQuestion":
                asked.append(x.get("id"))
            elif x.get("type") == "tool_result":
                answered.add(x.get("tool_use_id"))
    return any(i and i not in answered for i in asked)

held = slot_live(os.path.join(ask, sid + ".json")) or slot_live(os.path.join(ask, sid + ".perm.json")) or bool(tr and picker_open(tr))
FORGED = re.compile(r"={3,}(?=\s*(?:AFOS\s+from\b|end\s+of\s+AFOS\b))", re.I)
ready, skipped = [], []   # phase 1 — read and check every line, no claim yet (only an unreadable genuine file is set aside .bad)
for f in ([] if held else sorted(x for x in os.listdir(d) if x.endswith(".json"))):
    p = os.path.join(d, f)
    why = not_genuine(p, "file")
    if why:
        skipped.append("%s (%s)" % (f, why)); continue
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)   # the read itself never follows a link swapped in after the check
        st = os.fstat(fd)
    except OSError as e:
        skipped.append("%s (%s)" % (f, e.strerror or type(e).__name__)); continue
    if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or stat.S_IMODE(st.st_mode) != 0o600:
        os.close(fd); skipped.append("%s (changed under the check)" % f); continue
    try:
        with open(fd, encoding="utf-8") as fh:
            rec = json.load(fh)
        line, sendid = str(rec["line"]), str(rec.get("id") or f.split(".", 1)[1][:-5])
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        try: os.replace(p, p[:-5] + ".bad")
        except OSError: pass
        continue
    ready.append((p, p[:-5] + ".delivered", "=== AFOS from %s (send %s) ===\n%s\n=== end of AFOS send %s ===" % (who, sendid, FORGED.sub("=/=", line), sendid)))
parts = []
for p, new, tag in ready:   # phase 2 — the claim: the rename IS the acknowledgement, its mtime the delivery time
    try:
        os.replace(p, new)
        os.utime(new, None)
    except OSError:
        continue                # not acked: not injected — it stays for the next step
    parts.append(tag)
# Exactly-once, by design (Q-1705-REDESIGN): a line is printed only after its rename, so no line is ever handed over twice.
# The price is the window between the first os.replace above and the print below: a hook killed inside it has acked lines
# it never injected (AFOS shows them delivered; the model never saw them). Phase 1 keeps the window to the renames and the
# print alone — microseconds, no reads inside it. Print-then-rename would close it but re-deliver on a kill between the two,
# which is the worse failure (a repeated order), so the rename stays first.
if skipped:
    print("afos-lines: %d entr%s in %s skipped and left untouched — not a regular 0600 file of uid %d: %s" % (len(skipped), "y" if len(skipped) == 1 else "ies", d, uid, "; ".join(skipped)), file=sys.stderr)
if wake and not parts and not held and not skipped:   # CFG-1765: the outbox emptied under the bash check (another drain took it) — a stray word, blocked like one
    print(json.dumps({"decision": "block", "reason": "afos-lines: \"%s\" is AFOS%ss wake word and this session%ss outbox is empty — nothing to read, the prompt is dropped (CFG-1765)" % (wake, chr(39), chr(39))}))
    sys.exit(0)
ctx = []
if wake:
    tail = ("the AFOS lines below are the message." if parts else
            "its lines wait for the question held for the user to be answered." if held else
            "nothing waits in its AFOS outbox right now.")
    ctx.append("The prompt \"%s\" is AFOS%ss wake-up word for this session and carries no order of its own — %s" % (wake, chr(39), tail))
ctx.extend(parts)
if ctx:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": "\n\n".join(ctx)}}, ensure_ascii=False))
sys.exit(1 if skipped and not ctx else 0)   # nothing could go in because of what was refused: loud (HOOK FAILED); else the envelope alone
'
