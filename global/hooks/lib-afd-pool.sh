#!/usr/bin/env bash
# lib-afd-pool.sh — the untagged pool, atomic claims and locked queue operations behind
# lib-afd-msg.sh (CFG-779, CFG-781).
#
# 2026-10-24: two sessions waited on relayed questions, so an untagged Telegram answer
# fell to whichever session consumed it, and that session took it as its own answer.
# Untagged lines are therefore pooled while any relay waits ($AFD_MSG_DIR/.untagged.jsonl,
# dot-prefixed so afd_wake_hint's per-project *.jsonl glob never reports it as a project),
# and a relay CLAIMS a line before acting on it: `mkdir .claims/<id>` is atomic, the owner
# file names "<pid> <project>", and a claim whose pid is gone is reaped by the next claimer.
#
# Every write to a queue file goes through one flock (.lock): the relay peeks in place and
# deletes by id, so a kill between any two steps leaves every line inside some file — the
# take-and-requeue of CFG-781 is gone. Without flock(1) the operations run unlocked.
# CFG-838 (2026-10-25): a Telegram Reply belongs to the project that SENT the replied-to message;
# the helpers that decide that, and the pool drain that honours it, live at the end of this file.
# Sourced by lib-afd-msg.sh; uses its _afd_msg_dir, _afd_known_projects and _afd_marker_live.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_POOL_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_POOL_LOADED="true"

_afd_pool_file() { echo "$(_afd_msg_dir)/.untagged.jsonl"; }

# _afd_locked <cmd...> — run <cmd> under the queue lock (fd 9 on $AFD_MSG_DIR/.lock). A lock
# still held after 3 s is treated as wedged: the command runs anyway, unlocked (an O_APPEND
# write is what the queues had before the lock existed) — a server-consumed line is already
# acknowledged and must NEVER be skipped (review 2026-10-25). A subshell, so pass results
# through stdout, not variables.
_afd_locked() {
    local lock; lock="$(_afd_msg_dir)/.lock"
    mkdir -p "$(dirname "$lock")" 2>/dev/null
    if command -v flock >/dev/null 2>&1; then
        ( flock -w 3 9 || exec 9>&-; "$@" ) 9>>"$lock"
    else
        "$@"
    fi
}

_afd_append_line() { printf '%s\n' "$2" >> "$1"; }

# _afd_take_file <file> — print and remove every line of <file> (mv: a concurrent append
# lands in a new file). Call under _afd_locked.
_afd_take_file() {
    local q="$1" tmp
    [[ -s "$q" ]] || return 0
    tmp="$q.taking.$$"
    mv -f "$q" "$tmp" 2>/dev/null || return 0
    cat "$tmp"
    rm -f "$tmp"
}

# _afd_take_file_split <file> <ordinary|forwarded|relay> — print and remove the lines of ONE kind of <file>: relay = `afd
# relay-answer` filed (a relay_q key, CFG-1809 (b) — whatever its value: a line carrying the key is never his message), forwarded
# = `afd forward` filed (forwarded_from set), ordinary = every other line; the other kinds stay, in order. CFG-1809: forwarded and
# relay lines are type-only — the idle waiter takes each kind alone (afd_take_messages --only-forwarded / --only-relay), the
# prompt hook never gets one.
# Fail closed (review LOW-1): the file is rewritten by ONE atomic replace and the taken lines are printed only after it, so a
# crash anywhere leaves every line in <file> and prints nothing — a forwarded line can never fall to the prompt hook as context,
# and no line is doubled; a line appended to the old inode meanwhile is re-appended (as _afd_queue_rewrite does). Under _afd_locked.
_afd_take_file_split() {
    local q="$1" want="$2"
    [[ -s "$q" ]] || return 0
    if ! grep -qE '"forwarded_from"|"relay_q"' "$q" 2>/dev/null; then   # fast path: no forwarded or relay line in the file
        [[ "$want" == ordinary ]] && _afd_take_file "$q"
        return 0
    fi
    _python3 -I -c '
import json, os, sys
f, want = sys.argv[1], sys.argv[2]
keep, take = [], []
fh = open(f, "rb")
for l in fh.read().decode(errors="surrogateescape").splitlines():
    if not l: continue
    try: d = json.loads(l)
    except ValueError: d = None
    kind = "relay" if isinstance(d, dict) and "relay_q" in d else ("forwarded" if isinstance(d, dict) and d.get("forwarded_from") else "ordinary")
    (take if kind == want else keep).append(l)
if not take: sys.exit(0)
tmp = f + ".tmp"
with open(tmp, "wb") as out: out.write("".join(x + "\n" for x in keep).encode(errors="surrogateescape"))
os.replace(tmp, f)
tail = fh.read()   # appended to the old inode after we parsed it (an append whose lock wait gave up)
if tail:
    with open(f, "ab") as out: out.write(tail if tail.endswith(b"\n") else tail + b"\n")
sys.stdout.buffer.write("".join(x + "\n" for x in take).encode(errors="surrogateescape")); sys.stdout.flush()' "$q" "$want" 2>/dev/null \
        || rm -f "$q.tmp" 2>/dev/null
    return 0
}
_afd_take_file_but_forwarded() { _afd_take_file_split "$1" ordinary; }   # ordinary = neither forwarded nor relay
_afd_take_file_only_forwarded() { _afd_take_file_split "$1" forwarded; }
_afd_take_file_only_relay() { _afd_take_file_split "$1" relay; }

# afd_forwarded_waiting <me> — "<id>\x1f<forwarded_from>" for each forwarded line left in <me>'s queue (ids digits only;
# the sender as the line has it — the caller validates it before showing it)
afd_forwarded_waiting() {
    local q; q="$(_afd_msg_dir)/$1.jsonl"
    grep -q '"forwarded_from"' "$q" 2>/dev/null || return 0
    _python3 -I -c '
import json, re, sys
for l in open(sys.argv[1], errors="replace"):
    try: d = json.loads(l)
    except ValueError: continue
    if not isinstance(d, dict) or not d.get("forwarded_from"): continue
    i = str(d.get("id", ""))
    if re.fullmatch(r"[1-9][0-9]{0,14}", i, re.ASCII): print(i + "\x1f" + re.sub(r"[\x00-\x1f\x7f]", " ", str(d["forwarded_from"])))' "$q" 2>/dev/null
}

# afd_forwarded_notice <me> — for the prompt hook (afk-deactivate.sh), one line per forwarded line waiting in <me>'s queue:
# "Telegram #N forwarded[ by <from>] is waiting; it will be typed when you are idle" — the sender only as a REGISTERED project's
# exact name (_afd_registered_projects, CFG-1809 LOW-2), else left out; nothing of the line's text.
afd_forwarded_notice() {
    local id from reg="" loaded=""
    while IFS=$'\x1f' read -r id from; do
        [[ "$id" =~ ^[0-9]+$ ]] || continue
        [[ -n "$loaded" ]] || { reg=$(_afd_registered_projects); loaded=1; }
        [[ "$from" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ ]] && grep -qxF -- "$from" <<< "$reg" || from=""
        echo "Telegram #$id forwarded${from:+ by $from} is waiting; it will be typed when you are idle"
    done < <(afd_forwarded_waiting "$1")
    return 0
}

# afd_pool_add <json line> — pool an untagged line, stamped with the time it was pooled
# (the tier-2 grace in lib-afd-ask.sh runs from it).
afd_pool_add() {
    local line
    line=$(printf '%s' "$1" | _python3 -I -c '
import json, sys, time
d = json.load(sys.stdin); d["pooled"] = int(time.time()); print(json.dumps(d))' 2>/dev/null) || return 0
    [[ -n "$line" ]] && _afd_locked _afd_append_line "$(_afd_pool_file)" "$line"
    return 0
}

# afd_queue_first_after <file> <id> [me] — the first line newer than <id> that has text once a
# leading @tag is stripped (a bare "@project" can never be an answer), or nothing. A late answer
# to an older, timed-out question (late_answer_to, CFG-1034) is never the answer to <id>, nor is a
# Telegram Reply to any OTHER message of the project (reply_to set and not <id>; the user ordered
# this wrong-answer path fixed, 2026-11-15) — unless the user redirected it here, or its text
# starts with an explicit @tag for <me> (exact or unique prefix, as routing resolves it: "@tag
# wins", Q-REPLY-TAG 2026-11-15). Skipped lines stay queued and reach the session as ordinary messages.
# A line BOUND to a question (for_question: routed or forwarded for it, CFG-1039 lib-afd-forward.sh)
# is the answer to that question only, whatever its id. A line routing marked ambiguous (it answers
# neither of two waiting questions, Q-1039-4) is no answer, nor is one that is only the number of an
# open question: <id> itself or the question a live relay waits on (Q-1039-F6). Any other number —
# also one that equals an old, closed question id — still answers (review 3 S-3).
afd_queue_first_after() {
    [[ -f "$1" ]] || return 0
    local known=""
    declare -F _afd_known_projects >/dev/null && known=$(_afd_known_projects)
    KNOWN="$known" WAITING="$(_afd_msg_dir)/.waiting" _python3 -I -c '
import json, os, re, sys
me = sys.argv[3] if len(sys.argv) > 3 else ""
known = [k for k in os.environ.get("KNOWN", "").split("\n") if k]
def open_ids():
    """<id> and the question each live relay waits on (.waiting/<project>: "<pid> <Q> ...")."""
    out, d = {sys.argv[2]}, os.environ["WAITING"]
    try: names = os.listdir(d)
    except OSError: return out
    for n in names:
        if n.startswith("."): continue
        try:
            f = open(os.path.join(d, n)).read().split()
            if len(f) >= 2 and f[1].isdigit(): os.kill(int(f[0]), 0); out.add(str(int(f[1])))
        except Exception: pass
    return out
def only_question_number(body):
    m = re.fullmatch(r"#?(\d+)[:,.)]?", body.strip(), re.ASCII)
    return bool(m) and str(int(m.group(1))) in open_ids()
def tagged_for_me(text):
    m = re.match(r"@([A-Za-z0-9_.-]+)", text)
    if not (m and me): return False
    t = m.group(1).lower()
    if t == me: return True
    hits = [k for k in known if k.startswith(t)]
    return hits == [me]
for l in open(sys.argv[1]):
    try: d = json.loads(l)
    except Exception: continue
    if d.get("ambiguous"): continue
    fq = d.get("for_question")
    if fq not in (None, ""):
        if str(fq) != sys.argv[2]: continue
    else:
        if int(d.get("id", 0) or 0) <= int(sys.argv[2]): continue
        if d.get("late_answer_to"): continue
        rt = d.get("reply_to")
        if rt not in (None, "", 0) and str(rt) != sys.argv[2] and not d.get("redirected") \
           and not tagged_for_me(str(d.get("message", ""))): continue
    body = re.sub(r"^@[A-Za-z0-9_.-]+[\s:,]*", "", str(d.get("message", ""))).strip()
    if not body or only_question_number(body): continue
    print(l.rstrip("\n")); break' "$1" "$2" "${3:-}" 2>/dev/null
}

# _afd_pool_take_rejected <live waiters, newline-separated> — print and remove every pooled
# line that each live waiter has rejected: nobody waiting will claim it, so it belongs to the
# consumer now instead of after the last relay exits. Call under _afd_locked.
_afd_pool_take_rejected() {
    local f; f="$(_afd_pool_file)"
    [[ -f "$f" && -n "$1" ]] || return 0
    _python3 -I -c '
import json, os, sys, time
f, live = sys.argv[1], {x for x in sys.argv[2].split("\n") if x}
keep, take = [], []
fh = open(f, "rb")
for l in fh.read().decode().splitlines():
    try: d = json.loads(l)
    except Exception: keep.append(l); continue
    (take if live <= set(d.get("rejected") or []) else keep).append(l)
if take:
    time.sleep(float(os.environ.get("_AFD_REWRITE_DELAY") or 0))   # tests only
    tmp = f + ".tmp"
    with open(tmp, "w") as out: out.write("".join(x + "\n" for x in keep))
    os.replace(tmp, f)
    tail = fh.read()   # appended to the old inode after we parsed it
    if tail:
        with open(f, "ab") as out: out.write(tail if tail.endswith(b"\n") else tail + b"\n")
    print("\n".join(take))' "$f" "$1" 2>/dev/null
}

# afd_queue_get <file> <id> — the line with exactly that id, or nothing.
afd_queue_get() {
    [[ -f "$1" ]] || return 0
    _python3 -I -c '
import json, sys
for l in open(sys.argv[1]):
    try: d = json.loads(l)
    except Exception: continue
    if int(d.get("id", 0) or 0) == int(sys.argv[2]):
        print(l.rstrip("\n")); break' "$1" "$2" 2>/dev/null
}

# _afd_queue_rewrite <file> <id> <delete|reject|redirect> [project|target file] — rewrite
# <file> without the line <id> (delete), with that line marked rejected by [project], or
# with it moved to [target file] flagged "redirected". Atomic: temp file + rename. Under lock.
# The parsed descriptor stays open: a line appended to the old inode while this stalled (an
# append whose 3 s lock wait gave up) is re-appended after the rename, so it is never lost.
_afd_queue_rewrite() {
    [[ -f "$1" ]] || return 0
    _python3 -I -c '
import json, os, sys, time
f, want, op, arg = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else ""
keep, moved = [], []
fh = open(f, "rb")
for l in fh.read().decode().splitlines():
    try: d = json.loads(l); i = int(d.get("id", 0) or 0)
    except Exception: keep.append(l); continue
    if i != want: keep.append(l); continue
    if op == "reject":
        r = d.get("rejected") or []
        if arg not in r: r.append(arg)
        d["rejected"] = r; keep.append(json.dumps(d))
    elif op == "redirect":
        d.pop("pooled", None); d.pop("rejected", None); d["redirected"] = True
        moved.append(json.dumps(d))
time.sleep(float(os.environ.get("_AFD_REWRITE_DELAY") or 0))   # tests only: stall before replacing
tmp = f + ".tmp"
with open(tmp, "w") as out: out.write("".join(x + "\n" for x in keep))
os.replace(tmp, f)
tail = fh.read()   # appended to the old inode after we parsed it (an append whose lock wait gave up)
if tail:
    with open(f, "ab") as out: out.write(tail if tail.endswith(b"\n") else tail + b"\n")
if moved:
    with open(arg, "a") as out: out.write("".join(x + "\n" for x in moved))' "$@" 2>/dev/null
}

afd_queue_delete() { _afd_locked _afd_queue_rewrite "$1" "$2" delete; }
afd_pool_reject()  { _afd_locked _afd_queue_rewrite "$(_afd_pool_file)" "$1" reject "$2"; }
afd_pool_redirect() { _afd_locked _afd_queue_rewrite "$(_afd_pool_file)" "$1" redirect "$(_afd_msg_dir)/$2.jsonl"; }

# afd_claim <id> <project> [pid] — 0 when [pid] (default: this shell) owns .claims/<id>
# afterwards. A claim whose owner pid is gone (SIGKILL skips EXIT traps) is reaped first.
afd_claim() {
    local pid="${3:-$$}"
    _afd_locked _afd_claim_unlocked "$1" "$2" "$pid"
}
_afd_claim_unlocked() {
    local d="$(_afd_msg_dir)/.claims/$1" owner
    mkdir -p "$(dirname "$d")" 2>/dev/null
    if ! mkdir "$d" 2>/dev/null; then
        owner=$(cut -d' ' -f1 "$d/owner" 2>/dev/null)
        [[ "$owner" == "$3" ]] && return 0
        [[ "$owner" =~ ^[0-9]+$ ]] && kill -0 "$owner" 2>/dev/null && return 1
        rm -rf "$d"; mkdir "$d" 2>/dev/null || return 1
    fi
    echo "$3 $2" > "$d/owner"
}

# afd_release_claim <id> [pid] — drop the claim if [pid] (default: this shell) owns it.
afd_release_claim() {
    local d="$(_afd_msg_dir)/.claims/$1" pid="${2:-$$}"
    [[ "$(cut -d' ' -f1 "$d/owner" 2>/dev/null)" == "$pid" ]] && rm -rf "$d"
    return 0
}

# afd_release_claims_of <pid> — drop every claim <pid> owns (a relay's EXIT trap).
afd_release_claims_of() {
    local d
    for d in "$(_afd_msg_dir)"/.claims/*/; do
        [[ -d "$d" ]] && [[ "$(cut -d' ' -f1 "$d/owner" 2>/dev/null)" == "$1" ]] && rm -rf "$d"
    done
    return 0
}

# ── CFG-838: a Telegram Reply belongs to the project that SENT the replied-to message ──────────
# 2026-10-25: the user replied to one project's info message #529; the server stored reply_to=529,
# but no relay of that project waited, so the line counted as untagged and the first consumer took it.

# _afd_reply_meta <json line> — "<project> <reply_to> [#n …]" when the line is a Telegram Reply to a
# KNOWN project's message, else nothing. The server's reply_to_project is the replied-to notification's
# leading "[project]" tag, machine-written as the sender's full name — so it is matched exactly
# (case-insensitive), never as a prefix the way a human's @tag is (a prefix must not pick another
# project; review MINOR 3). Fast path: no such field, no python.
_afd_reply_meta() {
    local meta
    [[ "$1" == *reply_to_project* ]] || return 0
    meta=$(printf '%s' "$1" | _python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
p = str(d.get("reply_to_project") or "").lower()
if re.fullmatch(r"[A-Za-z0-9_.-]+", p):
    print(p, d.get("reply_to") or 0, *re.findall(r"#\d+", str(d.get("message", ""))))' 2>/dev/null)
    [[ -n "$meta" ]] && grep -qxF -- "${meta%% *}" <<< "$(_afd_known_projects)" && echo "$meta"
    return 0
}

# _afd_reply_origin <json line> — the project to file a Reply into (the one that sent what it
# answers), or nothing: not such a Reply, or one that may be the verdict or answer its origin's LIVE
# relay waits for and so belongs in the pool — a Reply to that relay's question Q (tier 0,
# lib-afd-ask.sh), to its ask-back C, or naming #C / #M (the verdict scan, lib-afd-scan.sh). Any
# other Reply to that project goes to its queue even mid-ask-back: pooled, it would reach whichever
# consumer drains the pool once the relay exits (review MAJOR 1).
_afd_reply_origin() {
    local meta origin rt refs m q claimed mm c
    meta=$(_afd_reply_meta "$1"); [[ -n "$meta" ]] || return 0
    read -r origin rt refs <<< "$meta"
    m="$(_afd_msg_dir)/.waiting/$origin"
    if [[ -f "$m" ]] && _afd_marker_live "$m"; then
        read -r _ q claimed mm c < "$m" || true   # "<pid> Q" or "<pid> Q claimed M C"
        [[ "$rt" == "$q" ]] && return 0
        if [[ "$claimed" == claimed && -n "$c" ]]; then
            [[ "$rt" == "$c" || " $refs " == *" #$c "* || " $refs " == *" #$mm "* ]] && return 0
        fi
    fi
    echo "$origin"
}

# _afd_refile_replies <me> — filter for a pool drain (afd_take_messages): a line that is a Reply to
# ANOTHER project's message is re-filed into that project's queue, pool bookkeeping (pooled, rejected)
# dropped, instead of reaching the consumer; every other line passes through. A relay that exits
# (answered, timed out, killed) leaves such lines behind — a tier-0 Reply it never claimed, a Reply to
# its ask-back the verdict scan left alone — and the next consumer must not take them (review MAJOR 1).
# A line is never dropped: if the bookkeeping cannot be stripped it is re-filed as it is.
_afd_refile_replies() {
    local me="$1" line meta origin stripped
    while IFS= read -r line; do
        meta=$(_afd_reply_meta "$line"); origin="${meta%% *}"
        if [[ -n "$origin" && "$origin" != "$me" ]]; then
            stripped=$(printf '%s' "$line" | _python3 -I -c '
import json, sys
d = json.load(sys.stdin); d.pop("pooled", None); d.pop("rejected", None); print(json.dumps(d))' 2>/dev/null)
            _afd_locked _afd_append_line "$(_afd_msg_dir)/$origin.jsonl" "${stripped:-$line}"
        else
            printf '%s\n' "$line"
        fi
    done
}
