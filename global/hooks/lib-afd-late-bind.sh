#!/usr/bin/env bash
# lib-afd-late-bind.sh — a late Telegram answer is bound to its question from SERVER facts only, and recorded here and
# nowhere else (CFG-1784 redesign, docs/design/cfg1784-redesign-2026-12-29.md; the owner, 2026-12-29: "if an answer is
# uniquely attributable to a question, because I used reply or mentioned the message number or question Id or the reply
# fits the only open questions, it must be accepted"). Replaces lib-afd-late-consent.sh (CFG-1688) and the late paths
# of lib-afd-asked.sh, whose verdicts read ~/.afd-msgs/.asked.jsonl, queue lines and file mtimes — all writable by any
# agent (reviews docs/research/cfg1784-review-2026-12-26.md, -2026-12-29.md).
#
# Trust: the AFD server's rows, re-fetched by id (`afd message --id M`, `afd questions --until M`: a question row exists
# only for a message that really went to the user's phone, an inbound row only for one he really sent — CFG-1042), and the
# consent record (answers.jsonl, this module's own output, read as the registry of used messages and closed questions).
# Everything else local — .asked.jsonl, a queue line, a .waiting marker, a saved input — is advisory: display, routing, or
# a payload verified against the server before use. No file mtime and no local clock enters a verdict: T = the user's
# Telegram time (M.tg_date, else created_at), asked = Q.created_at, both the server's UTC; the order of two messages is
# the order of their ids.
#
#   afd_ask_render <hook input json>        the question block the relay sends: per question a "Question ID: <header>" line
#                                           (what the user sees — and names — as the question's ID), the question, then
#                                           "  N) label" per option. The saved input must render to a substring of the
#                                           server's question text, else it is not the asked question (a forged input).
#   afd_ask_telegram_text <project> <block> <how> <span>   the whole Telegram message of a question ("[P] Question from
#                                           Claude (AFK): …"), composed here so a test can build the server row exactly.
#   afd_late_save_input <q> <hook payload>  afd-ask.sh, right after the question went out: {"session_id", "tool_input"} as
#                                           <consent dir>/asked-input/<q>.json, 0600, WRITTEN ONCE (never rewritten,
#                                           nothing added later); files older than 30 days — the server's memory — go at
#                                           the next save.
#   afd_late_bind <line json> <me> [live waiters]   routing (lib-afd-msg.sh): judge the consumed line, record a binding,
#                                           print the verdict (below). Never a pointer: <me> only tags a notice.
#   afd_late_judge <line json> <me> [live waiters]  the verdict without recording (plus a RECORD line), for `afd forward`,
#                                           which checks the project first and then calls afd_late_commit.
#   afd_late_commit <payload json> <q> <m>  the ONE consent write of a late answer (lib-agent-gate.sh `record`), then the
#                                           advisory late event for re-ask (lib-afd-asked.sh).
#   afd_late_label <line json>              the line with late_recorded true + the recorded question text when answers.jsonl
#                                           holds ref "#Q m<M>" for it, else late_unverified with why — a label, never a write.
#   afd_late_deliver <line json> <me>       delivery (afk-deactivate.sh, afd-idle-wake.sh through afd_asked_annotate): a line
#                                           routed in time to a relay's question that the relay never took (it timed out
#                                           first) is a late answer like any other — judged by afd_late_bind (server facts by
#                                           id), recorded once when it binds, labelled NOT recorded with why when it does not
#                                           (a planted line the server does not know); already judged lines are only labelled.
#   afd_late_recorded <q> <m>               0 when answers.jsonl holds a late-answer line with ref "#q m<m>".
# The verdict (afd_late_bind / afd_late_judge stdout), one line "<VERB> <project or -> <json line>", then optionally
# "NOTICE <text>" (ONE Telegram line for the user, tagged with the project, naming the resend forms) and, from
# afd_late_judge, "RECORD <payload>":
#   BIND   the line labelled late_answer_to / late_question / late_source; consent recorded (afd_late_bind)
#   OPEN   the line bound (for_question) to the question a LIVE relay of <project> waits on: that relay's answer, in time
#   SKIP   the line with late_why: filed for <project> and delivered as his words, nothing recorded
#   DROP   nothing to file (the message is on record as another answer, or an option pick for an answered question)
#   NONE   no late candidate: today's routing
#   UNAVAILABLE   the server (or the CLI) did not answer: today's routing, nothing claimed, the line not judged
# The view is asked for the pointer's project alone when nothing names a question by number (a bare number, IDs only) and
# for the project a Reply names — another project's volume never pushes this project's questions out; a view the server
# marks truncated refuses bare-number and ID-uniqueness verdicts (review finding 3). A re-ask row names its question only
# in the exact shape lib-afd-asked.sh sends (finding 4). A soft closure (an unmapped or unbound line) keeps a question
# OPEN for the bare-number count (finding 9).
# The rules (design §3): 0 the message is the user's (inbound shape) and unused (no consent ANSWER record with ref "m<M>" — a
# delivery record, {"ref":"m<M>","target":P} from lib-afd-typed.sh afd_typed_record, says only that P showed it); 1 a Reply to a
# question row, or to a re-ask row carrying that question's text, names it; 2 ONE leading number or "#N" that is a
# question names it, two distinct refuse; 3 ONE question ID (a header shown on the phone) names the question with that
# header — scoped to the project his @tag or his Reply points at, else fleet-wide; several still open refuse, only closed
# ones say "already answered"; an ID and a #N naming different questions refuse; 4 a bare option number needs a pointer
# FROM THE MESSAGE (@tag, or a Reply to a non-question row of a project) and binds to the ONE question of that project
# asked at or before T and not closed before T — the consuming session and `afd forward <P>` are never pointers; 5 a
# reference with free text that is no option is recorded unmapped (it unlocks nothing), a reference alone is delivered
# and nothing recorded; a firm answer (Reply / ID / #N / an option) overrides an unmapped or unbound line, a firm line
# is final; 6 a round of several questions maps as the relay maps it in time (one valid pick per question).
# Closed = the server says so (response set; an earlier Telegram row of his replying to or naming it), or answers.jsonl
# holds a line with ref "#Q" (an answer in time, at the console, in AFOS, a decline, a late one); a line that is
# unmapped or bound from a bare number is not firm. A newer round under the same header that was answered refuses too.
# A server that cannot be asked gives NONE — nothing is recorded, nothing is claimed, no notice (release needs the
# server endpoint, afd/server/fleet.js listQuestions).

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_LATE_BIND_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_LATE_BIND_LOADED="true"

# The saved inputs live BESIDE the consent record (CFG-1688 review F1): the consent dir is locked against every tool
# write (CFG-1770, cfg-boundary-guard) — only hook processes write here.
_afd_late_consent_file() { echo "${FLEET_CONSENT_LOG:-$HOME/.local/state/fleet-consent/answers.jsonl}"; }
_afd_late_dir() { echo "$(dirname "$(_afd_late_consent_file)")/asked-input"; }
# The CLI the server facts come from is the deployed one and nothing else (review 2026-12-29 finding 1: an env-selected binary
# would let `AFD_CLI=/tmp/fake afd forward …` feed the judge forged rows; kill-guard.sh trips on that assignment too).
_afd_late_cli() { echo "$HOME/.local/bin/afd"; }

_afd_late_py() {   # _afd_late_py <mode> [args] — the program below with the module's paths
    AFD_LATE_CONSENT="$(_afd_late_consent_file)" AFD_LATE_INPUTS="$(_afd_late_dir)" AFD_LATE_CLI="$(_afd_late_cli)" \
        _python3 -I -c "$_AFD_LATE_PY" "$@" 2>/dev/null
}

afd_ask_render() { printf '%s' "${1:-}" | _afd_late_py render; }

afd_ask_telegram_text() {
    local nl=$'\n'
    printf '%s' "[$1] Question from Claude (AFK):${nl}${nl}${2}${nl}${nl}Reply with your answer as plain text ($3). Reply d to decline.${nl}I wait $4, then go on with my own default; send re-ask to get the question back."
}

afd_late_save_input() {
    [[ "${1:-}" =~ ^[0-9]+$ ]] || return 0
    local d f; d="$(_afd_late_dir)"; f="$d/$1.json"
    [[ -e "$f" ]] && return 0                       # immutable: written once, at the ask
    ( umask 077; mkdir -p "$d" 2>/dev/null && printf '%s' "${2:-}" | _python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
if isinstance(t.get("questions"), list) and t["questions"]:
    with open(sys.argv[1], "x") as fh: json.dump({"session_id": d.get("session_id", ""), "tool_input": t}, fh)' "$f" ) 2>/dev/null
    [[ -f "$f" ]] && chmod 600 "$f" 2>/dev/null
    find "$d" -maxdepth 1 -type f -name '[0-9]*.json' -mtime +30 -delete 2>/dev/null   # the server's 30-day memory
    return 0
}

# _afd_late_waiter_pairs <live waiters, newline-separated> — "w:q …" from the live markers (routing state, advisory)
_afd_late_waiter_pairs() {
    local w m q pairs=""
    while IFS= read -r w; do
        [[ -n "$w" ]] || continue
        m="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.waiting/$w"; q=""
        [[ -f "$m" ]] && { ! declare -F _afd_marker_live >/dev/null || _afd_marker_live "$m"; } && read -r _ q _ < "$m" 2>/dev/null
        [[ "$q" =~ ^[0-9]+$ ]] && pairs="$pairs $w:$q"
    done <<< "${1:-}"
    printf '%s' "${pairs# }"
}

afd_late_judge() {
    local known=""
    declare -F _afd_known_projects >/dev/null && known=$(_afd_known_projects)
    AFD_LATE_LINE="$1" AFD_LATE_ME="${2:-}" AFD_LATE_WAITERS="$(_afd_late_waiter_pairs "${3:-}")" KNOWN="$known" _afd_late_py judge
}

afd_late_bind() {
    local out verdict payload="" l
    out=$(afd_late_judge "$@") || true
    [[ -n "$out" ]] || { echo "NONE - $1"; return 0; }
    while IFS= read -r l; do
        case "$l" in
            "RECORD "*) payload="${l#RECORD }" ;;
            *) verdict+="$l"$'\n' ;;
        esac
    done <<< "$out"
    if [[ -n "$payload" && "$verdict" == BIND* ]]; then
        afd_late_commit "$payload" "$(printf '%s' "$payload" | _python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d.get("answer_ref",""))' 2>/dev/null)"
    fi
    printf '%s' "$verdict"
}

# afd_late_commit <payload json> [ref "#q m<m>"] — the one consent write of a late answer; then the advisory late event
afd_late_commit() {
    local q=""
    declare -F agent_gate_py >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-agent-gate.sh" 2>/dev/null || return 0
    declare -F agent_gate_py >/dev/null || return 0
    printf '%s' "$1" | agent_gate_py record >/dev/null 2>&1
    [[ "${2:-}" =~ \#([0-9]+)\ m([0-9]+) ]] && q="${BASH_REMATCH[1]}" && {
        declare -F afd_asked_mark_late >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-asked.sh" 2>/dev/null || true
        declare -F afd_asked_mark_late >/dev/null && afd_asked_mark_late "$q" "${BASH_REMATCH[2]}"
    }
    return 0
}

# afd_late_label <line json> [me] — round 3 of the batch19 re-review: the "late_recorded" claim, rendered on delivery as "(late answer
# to YOUR AFK question #Q)", is made only when the server's row of #Q carries <me>'s own [project] tag (one fetch; the binding itself
# is the judge's, written under the consent lock, so only the ownership is checked here); another project's question → late_unverified
# + late_foreign (whose it is), a server that cannot be asked → late_unverified "server unreachable" + late_foreign "?" (the owner cannot
# be told, so the delivery label never says "your" — round 4 LOW-A), no <me> → unverified.
afd_late_label() {
    local out known=""
    declare -F _afd_known_projects >/dev/null && known=$(_afd_known_projects)
    out=$(AFD_LATE_LINE="$1" AFD_LATE_ME="${2:-}" KNOWN="$known" _afd_late_py label)
    printf '%s\n' "${out:-$1}"
}

# afd_late_deliver <line json> <me> — delivery (afk-deactivate.sh, afd-idle-wake.sh via afd_asked_annotate): a line routed
# IN TIME to a relay's question (for_question, no verdict yet) that the relay never took — it timed out first — is a late
# answer like any other: judged here through afd_late_bind (the one judge, server facts by id, consent recorded once),
# then labelled; a line already judged (late_why, late_answer_to) or recorded is only labelled. A planted line the server
# does not know gets no binding and says so. One notice per refusal, through the CLI.
afd_late_deliver() {
    local line="$1" out first verb rest notice=""
    # a line marked late_unavailable (the server did not answer last time) is NOT judged yet: it is judged again here
    if [[ "$line" == *'"for_question"'* && "$line" != *'"late_answer_to"'* && "$line" != *'"late_why"'* ]]; then
        out=$(afd_late_bind "$line" "${2:-}"); first="${out%%$'\n'*}"; verb="${first%% *}"; rest="${first#* }"; rest="${rest#* }"
        case "$verb" in
            BIND|SKIP) line="$rest" ;;
            DROP) line=$(AFD_LATE_LINE="$line" AFD_LATE_WHY="${out#*$'\n'NOTICE }" _afd_late_py why) ;;
            UNAVAILABLE) line=$(AFD_LATE_LINE="$line" _afd_late_py unavailable) ;;   # finding 7: said so, not marked judged
            *) line=$(AFD_LATE_LINE="$line" AFD_LATE_WHY="the server holds no Telegram message of the user under this id answering a question it knows: not recorded" _afd_late_py why) ;;
        esac
        [[ "$out" == *$'\n'"NOTICE "* ]] && { notice="${out#*$'\n'NOTICE }"; notice="${notice%%$'\n'*}"; }
        [[ -n "$notice" && -x "$(_afd_late_cli)" ]] && timeout -k 2 45 "$(_afd_late_cli)" notify all "$notice" --channel telegram --type info >/dev/null 2>&1
    fi
    afd_late_label "${line:-$1}" "${2:-}"
}

afd_late_recorded() {
    [[ "${1:-}" =~ ^[0-9]+$ && "${2:-}" =~ ^[0-9]+$ ]] || return 1
    [[ "$(_afd_late_py recorded "$1" "$2")" == yes ]]
}

# A quoted heredoc, not a single-quoted string: apostrophes in the program must not end it.
IFS= read -r -d '' _AFD_LATE_PY << 'PY' || true
import datetime, json, os, re, subprocess, sys
E = os.environ
MODE = sys.argv[1]
CONSENT, INPUTS, CLI = E.get("AFD_LATE_CONSENT", ""), E.get("AFD_LATE_INPUTS", ""), E.get("AFD_LATE_CLI", "")
QMARK = "Question from Claude (AFK):"
TAG = re.compile(r"^@(?![0-9]+(?=[\s:,]|$))[A-Za-z0-9_.-]+[\s:,]*", re.ASCII)
LEAD = re.compile(r"[#@]?(\d+)(?=[:,.)]?(?:\s|$))", re.ASCII)                       # the router's leading-number rule
HNUM = re.compile(r"(?<![A-Za-z0-9_#-])#([0-9]+)(?![A-Za-z0-9_-])", re.ASCII)        # "#N" anywhere
IDTOKEN = re.compile(r"(?<![A-Za-z0-9_-])[Qq]-[A-Za-z0-9-]*[A-Za-z0-9](?![A-Za-z0-9_-])", re.ASCII)
BARE = re.compile(r"([0-9]+)[.)]?", re.ASCII)
ORIGIN = re.compile(r"^\[([^\]\s]+)\]")
REASK = re.compile(r"^\[[^\]\s]+\] Re-ask of #([0-9]+)(?![0-9])")
HEADER = re.compile(r"^Question ID: (.+?)\s*$", re.M)

def render(t):
    out = []
    for q in (t or {}).get("questions") or []:
        if not isinstance(q, dict): continue
        h = str(q.get("header") or "").strip()
        if h: out.append("Question ID: " + h)
        out.append(str(q.get("question", "")))
        for i, o in enumerate(q.get("options") or [], 1):
            out.append("  %d) %s" % (i, o.get("label", "") if isinstance(o, dict) else ""))
    if not out and isinstance(t, dict) and t.get("question"): out.append(str(t["question"]))
    return "\n".join(out)

def ts(s):
    m = re.match(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})", str(s or ""))
    return "%s %s" % (m.group(1), m.group(2)) if m else ""

def hhmm(s):
    t = ts(s); return (t[11:16] + " UTC") if t else "?"

def question_block(msg):
    body = str(msg or "").split(QMARK + "\n\n", 1)
    return body[1].split("\n\nReply with your answer", 1)[0] if len(body) == 2 else ""

def first_line(msg):
    for l in question_block(msg).splitlines():
        if l.strip() and not l.startswith("Question ID: ") and not re.match(r"^  \d+\) ", l): return l.strip()[:120]
    return ""

def consent_lines():
    out = []
    try:
        with open(CONSENT, errors="replace") as fh:
            for l in fh:
                try: r = json.loads(l)
                except ValueError: continue
                if isinstance(r, dict): out.append(r)
    except OSError: pass
    return out

def ref_q(r):
    m = re.search(r"(?<![\w#])#(\d+)(?!\d)", str(r.get("ref", ""))); return str(int(m.group(1))) if m else ""
def ref_m(r):
    m = re.search(r"(?<!\w)m(\d+)(?!\d)", str(r.get("ref", ""))); return str(int(m.group(1))) if m else ""
def firm(r): return r.get("mapped") is not False and r.get("source") != "telegram-late-unbound"
def line_utc(r):
    try: return datetime.datetime.fromisoformat(str(r.get("time"))).astimezone(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    except (ValueError, TypeError, OverflowError): return ""
def where_of(r):
    s, m = r.get("source"), ref_m(r)
    return {"console": "at the console", "afos": "in AFOS", "telegram": "on Telegram (#%s)" % m, "telegram-late": "late, by your Telegram #%s" % m,
            "telegram-late-unbound": "by your bare number #%s, bound as the only open question" % m}.get(s, "")

def cli(*args):
    """(row or None, state): state = ok | nosuch (the CLI's exit 4: no such row) | unavailable (the server or the CLI did not
    answer — review finding 7: said as such, never as "no such message")."""
    try:
        r = subprocess.run([CLI, *args], capture_output=True, text=True, timeout=float(E.get("AFD_SERVER_MSG_TIMEOUT") or 12), stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError, ValueError): return None, "unavailable"
    if r.returncode == 4: return None, "nosuch"
    if r.returncode != 0 or not r.stdout.strip(): return None, "unavailable"
    try: d = json.loads(r.stdout)
    except ValueError: return None, "unavailable"
    return (d, "ok") if isinstance(d, dict) else (None, "unavailable")

REASK_SHAPE = re.compile(r"\A\[([a-z0-9_.-]+)\] Re-ask of #([0-9]+) \(on [A-Za-z0-9_.-]{1,64}, asked [0-9]{2}:[0-9]{2}, no answer within [0-9]+ (?:min|s); \1 went on with: [^\n]{0,500}\):\n\n(.+)\n\nReply to THIS message to answer; \1 gets your answer as a Telegram message\.\Z", re.S)

def reask_of(row, Q):
    """The question id a re-ask row re-sends, ONLY in the exact shape lib-afd-asked.sh cmd_reask sends it — its tag, the
    question's number, the one-line header, that question's block verbatim, the fixed footer, nothing else (review finding
    4: any token holder can POST an info row containing the block plus his own words). None otherwise."""
    m = REASK_SHAPE.match(str((row or {}).get("message") or ""))
    if not m: return None
    q0 = str(int(m.group(2)))
    if q0 not in Q or project_of(Q[q0]) != m.group(1): return None
    return q0 if m.group(3) == question_block(Q[q0].get("message")) else None

def inbound(n):
    return (isinstance(n, dict) and n.get("source") == "telegram" and n.get("type") == "message" and n.get("machine") == "all"
            and n.get("channel") == "all" and n.get("tg_message_id") is None and n.get("delivered_at") is None
            and isinstance(n.get("message"), str) and n["message"].strip() != "")

def is_question(n):
    return isinstance(n, dict) and n.get("type") == "permission" and n.get("source") != "telegram" and ORIGIN.match(str(n.get("message") or "")) is not None and QMARK in str(n.get("message") or "")

def project_of(n):
    m = ORIGIN.match(str((n or {}).get("message") or "")); return m.group(1).lower() if m else ""

def header_of(n):
    m = HEADER.search(question_block((n or {}).get("message"))); return m.group(1).strip() if m else ""

def pick(q, tok, strict=False):
    opts = [str(o.get("label", "")) if isinstance(o, dict) else "" for o in q.get("options") or []]
    if tok.isdigit() and 1 <= int(tok) <= len(opts): return opts[int(tok) - 1]
    for o in opts:
        if o.lower() == tok.lower(): return o
    ns = [p for p in tok.split(",") if p]
    if q.get("multiSelect") and ns and all(p.isdigit() and 1 <= int(p) <= len(opts) for p in ns):
        return ", ".join(opts[n - 1] for n in sorted({int(p) for p in ns}))
    return None if strict else tok

def map_answer(qs, text, qid):
    """(answers, mapped) as lib-afd-ask.sh afd_ask_map maps a Telegram answer onto the round."""
    if len(qs) == 1:
        a = pick(qs[0], text); return {qs[0]["question"]: a}, pick(qs[0], text, True) is not None
    toks = text.split()
    if len(toks) == len(qs) + 1 and toks[0].lstrip("#").rstrip(":,.)") == qid: toks = toks[1:]
    if len(toks) == len(qs):
        picks = {q["question"]: pick(q, t, True) for q, t in zip(qs, toks)}
        if None not in picks.values(): return picks, True
    return {q["question"]: text for q in qs}, False

def strip_refs(body, pats):
    for p in pats:
        body = re.sub(r"(?:(?<![A-Za-z0-9])(?:for|to|re|on)\s+|\s*[:,\-–—]\s*)?" + p + r"(?:\s*[:,\-–—]|\s+(?:for|to|re|on)(?![A-Za-z0-9]))?", " ", body, count=1, flags=re.I)
    return re.sub(r"\s+", " ", body).strip().strip(":,.;-–— ").strip()

def resolve(tag, known):
    if not tag: return ""
    if tag in known: return tag
    hits = [k for k in known if k.startswith(tag)]
    return hits[0] if len(hits) == 1 else ""

def emit(verb, project, d, notice=None, record=None):
    print("%s %s %s" % (verb, project or "-", json.dumps(d)))
    if notice: print("NOTICE " + re.sub(r"[\r\n]+", " ", notice))
    if record is not None: print("RECORD " + json.dumps(record))
    sys.exit(0)

def judge():
    d = json.loads(E["AFD_LATE_LINE"]); me = E.get("AFD_LATE_ME", "")
    d.pop("late_unavailable", None)   # a stale (or planted) mark from an earlier attempt: this verdict replaces it (finding 7)
    known =[k for k in E.get("KNOWN", "").split("\n") if k]
    waiters = {}
    for p in E.get("AFD_LATE_WAITERS", "").split():
        w, q = (p.split(":") + [""])[:2]
        if q.isdigit(): waiters[str(int(q))] = w
    mid = str(d.get("id") or "")
    if not re.fullmatch(r"[1-9][0-9]{0,14}", mid): return emit("NONE", "", d)
    M, st = cli("message", "--id", mid)
    if st == "unavailable": return emit("UNAVAILABLE", "", d)
    if M is None or str(M.get("id")) != mid or not inbound(M): return emit("NONE", "", d)
    text = str(M["message"]); body = TAG.sub("", text).strip()
    tm = re.match(r"@([A-Za-z0-9_.-]+)", text); tag = tm.group(1).lower() if tm and not tm.group(1).isdigit() else ""
    pointer = resolve(tag, known) if tag else ""
    reply = M.get("reply_to") if isinstance(M.get("reply_to"), int) and M.get("reply_to") > 0 else None
    lead = LEAD.match(body); L = str(int(lead.group(1))) if lead else None
    nums = {str(int(n)) for n in HNUM.findall(body)}
    ids = {t.casefold() for t in IDTOKEN.findall(body)}
    bare = BARE.fullmatch(body)
    if not (reply or nums or L or ids or (bare and pointer)): return emit("NONE", "", d)
    lines = consent_lines()
    # a delivery record ({"ref":"m<M>","target":P}, lib-afd-typed.sh afd_typed_record: P SHOWED the message) is no use of it —
    # the prompt hook writes its own before it labels the line (batch19 re-review MED-A); ANSWER records carry no target
    used = [r for r in lines if ref_m(r) == mid and "target" not in r]
    if used:
        q0 = ref_q(used[-1]) or "?"
        return emit("DROP", pointer or me, d, "[%s] Telegram #%s is already on record as the answer to #%s; it answers nothing else." % (pointer or me, mid, q0))
    # The Reply target first (review finding 3): a Reply to a question or re-ask row scopes the view to that row's project;
    # a Reply to any other outgoing row is a pointer to its project
    R = None
    if reply is not None:
        R, st = cli("message", "--id", str(reply))
        if st == "unavailable": return emit("UNAVAILABLE", "", d)
        if R is not None and (str(R.get("id")) != str(reply) or R.get("source") == "telegram"): R = None
        if R is not None and not pointer and not (is_question(R) or REASK_SHAPE.match(str(R.get("message") or ""))):
            pointer = resolve(project_of(R), known) or project_of(R)
    # The view: the pointer's project alone when nothing names a question by number (a bare number, IDs only — finding 3:
    # another project's volume must not push this project's questions out), the project a Reply names, else fleet-wide
    scope = ""
    if R is not None and (is_question(R) or REASK_SHAPE.match(str(R.get("message") or ""))): scope = project_of(R)
    elif pointer and (bare or (L is None and not nums)): scope = pointer
    S, st = cli("questions", "--until", mid, *(["--project", scope] if scope else []))
    if st == "unavailable": return emit("UNAVAILABLE", "", d)
    if S is None or not isinstance(S.get("questions"), list): return emit("NONE", "", d)
    truncated = S.get("truncated") if isinstance(S.get("truncated"), dict) else {}
    trunc_q = bool(truncated.get("questions"))
    T = ts((S.get("until") or {}).get("at")) or ts(M.get("tg_date")) or ts(M.get("created_at"))
    Q = {str(r["id"]): r for r in S["questions"] if isinstance(r, dict) and is_question(r) and str(r.get("id", "")).isdigit()}
    reasks = {str(r["id"]): r for r in S.get("reasks") or [] if isinstance(r, dict) and str(r.get("id", "")).isdigit()}
    rows = [r for r in S.get("inbound") or [] if isinstance(r, dict) and str(r.get("id", "")).isdigit() and int(r["id"]) < int(mid)]
    # a question named BY ID (a Reply, "#N", a leading number) stands whatever the view's volume: fetched by id when a
    # truncated view left it out (finding 3 — only the uniqueness verdicts need the whole view)
    if R is not None and is_question(R): Q.setdefault(str(reply), R)
    if trunc_q and not bare:
        for n in nums | ({L} if L is not None else set()):
            if n in Q: continue
            row, st0 = cli("message", "--id", n)
            if row is not None and str(row.get("id")) == n and is_question(row): Q[n] = row
    def answered_by(row, q):
        """The answer an EARLIER Telegram row of his gave to question q — a Reply to q with text, or ONE named question
        (leading number / #N) that is q with text after it — else None. A bare reference, or one naming two, is no answer."""
        b = TAG.sub("", str(row.get("message") or "")).strip(); l = LEAD.match(b)
        if str(row.get("reply_to") or "") == q: return b or None
        named = {str(int(n)) for n in HNUM.findall(b)} | ({str(int(l.group(1)))} if l else set())
        named = {n for n in named if n in Q}
        if named != {q}: return None
        return strip_refs(b, [r"(?<![A-Za-z0-9_#-])[#@]?0*%s(?![A-Za-z0-9_-])" % q]) or None
    def closures(q):
        """[(where, answer, before T, firm)] — the consent record's lines first (they know where and what), then the
        server's own facts: the row's response, an earlier Telegram row of his that answered it."""
        out, r = [], Q[q]
        for ln in lines:
            if ref_q(ln) != q: continue
            m = ref_m(ln); lt = line_utc(ln)
            out.append((where_of(ln), str(ln.get("answer", "")), (int(m) < int(mid)) if m else ((lt <= T) if lt else True), firm(ln)))
        if r.get("response"):
            at = ts(r.get("acknowledged_at")); out.append(("on Telegram", str(r["response"]), (not at) or at <= T, True))
        for row in rows:
            a = answered_by(row, q)
            if a is not None: out.append(("by your Telegram #%s" % row["id"], a[:80], True, True))
        return out
    def closed_before(q): return any(c[2] and c[3] for c in closures(q))   # a soft closure (unmapped / unbound) keeps it OPEN for the count (finding 9)
    def firm_closure(q):
        for c in closures(q):
            if c[3]: return c
        return None
    def say(project, text): return "[%s] %s" % (project or me, text)
    forms = "Reply to the question, or send #<its number> <answer>, or <its Question ID> <answer>"
    Qn = None; why = None; pats = []
    # 1. a Reply names its question, or its re-ask's question; anything else is a pointer to that row's project
    if reply is not None:
        rs = str(reply)
        if rs in Q: Qn = rs
        elif rs in reasks: Qn = reask_of(reasks[rs], Q)   # only the canonical re-ask shape names its question (finding 4)
    # 2. ONE leading number or #N that is a question
    named = {n for n in nums if n in Q}
    if L is not None and L in Q: named.add(L)
    def common(qs_):
        ps = {project_of(Q[x]) for x in qs_}; return ps.pop() if len(ps) == 1 else ""
    if len(named) > 1:
        why = "it names %d message numbers (%s), so it answers none of them" % (len(named), ", ".join("#" + n for n in sorted(named, key=int)))
        p0 = pointer or common(named) or me
        return emit("SKIP", p0, dict(d, late_why=why), say(p0, "Telegram #%s %s. %s." % (mid, why, forms)))
    if named:
        n = named.pop()
        if Qn is not None and Qn != n:
            why = "it replies to #%s but names #%s, two questions" % (Qn, n)
            return emit("SKIP", project_of(Q[Qn]), dict(d, late_why=why), say(project_of(Q[Qn]), "Telegram #%s %s: answered neither. %s." % (mid, why, forms)))
        Qn = n
        pats.append(r"(?<![A-Za-z0-9_#-])[#@]?0*%s(?![A-Za-z0-9_-])" % n)
    # 3. ONE question ID: the header shown on the phone, scoped to the pointer's project when there is one
    if len(ids) > 1:
        why = "it names %d question IDs (%s), so it answers none of them" % (len(ids), ", ".join(sorted(t.upper() for t in ids)))
        p0 = pointer or common([q for q, r in Q.items() if header_of(r).casefold() in ids]) or me
        return emit("SKIP", p0, dict(d, late_why=why), say(p0, "Telegram #%s %s. %s." % (mid, why, forms)))
    if ids:
        want = next(iter(ids))
        cands = sorted((q for q, r in Q.items() if header_of(r).casefold() == want and (not pointer or project_of(r) == pointer)), key=int)
        if trunc_q and Qn is None:   # finding 3: whether the ID names ONE question cannot be told from a truncated view
            why = "the server's view of questions is truncated, so whether %s names one question cannot be told" % want.upper()
            return emit("SKIP", pointer or me, dict(d, late_why=why), say(pointer or me, "Telegram #%s: %s. %s." % (mid, why, forms)))
        if cands:
            if Qn is not None and Qn not in cands:
                why = "it names two questions (%s is %s, and #%s)" % (want.upper(), ", ".join("#" + c for c in cands), Qn)
                return emit("SKIP", project_of(Q[Qn]), dict(d, late_why=why), say(project_of(Q[Qn]), "Telegram #%s %s: answered neither. %s." % (mid, why, forms)))
            if Qn is None:
                live = [c for c in cands if firm_closure(c) is None]
                if len(live) > 1:
                    tags = sorted({project_of(Q[c]) for c in live})
                    how = "Reply to the one you mean, or send #<number> <answer>" + (", or tag its project (%s)" % " / ".join("@" + t for t in tags) if len(tags) > 1 else "")
                    why = "%s names %d questions still open (%s), so it answers none of them" % (want.upper(), len(live), ", ".join("#%s [%s] asked %s" % (c, project_of(Q[c]), hhmm(Q[c].get("created_at"))) for c in live))
                    return emit("SKIP", pointer or (tags[0] if len(tags) == 1 else me), dict(d, late_why=why), say(pointer or (tags[0] if len(tags) == 1 else me), "Telegram #%s: %s. %s." % (mid, why, how)))
                Qn = live[0] if live else cands[-1]
            pats.append(r"(?<![A-Za-z0-9_-])%s(?![A-Za-z0-9_-])" % re.escape(want))
    how = "reply" if reply is not None and Qn is not None and not pats else ("ref" if Qn is not None else None)
    # 4. a bare option number with a pointer from the message: the ONE question of that project open when he sent it
    if Qn is None:
        if not (bare and pointer): return emit("NONE", "", d)
        if any(w == pointer for w in waiters.values()): return emit("NONE", "", d)   # a live relay of that project: its answer, in time
        if trunc_q:   # finding 3: the ONE open question cannot be told from a truncated view
            why = "the server's view of %s's questions is truncated (more than it returns), so the one open question cannot be told" % pointer
            return emit("SKIP", pointer, dict(d, late_why=why), say(pointer, "Telegram #%s (%s): %s. %s." % (mid, body, why, forms)))
        mine = sorted((q for q, r in Q.items() if project_of(r) == pointer), key=int)
        n = int(bare.group(1))
        if not mine:
            return emit("SKIP", pointer, dict(d, late_why="no question of %s is on the server within its memory; %s" % (pointer, forms)),
                        say(pointer, "Telegram #%s (%s): no question of %s is on record. %s." % (mid, body, pointer, forms)))
        open_qs = [q for q in mine if ts(Q[q].get("created_at")) <= T and not closed_before(q)]
        def state(q):
            c = closures(q)
            if ts(Q[q].get("created_at")) > T: return "asked after it"
            return ("already answered %s: %s" % (c[0][0], c[0][1][:60])) if c else "still unanswered"
        if not open_qs:
            why = "no question of %s was open when you sent it (%s)" % (pointer, "; ".join("#%s asked %s, %s" % (q, hhmm(Q[q].get("created_at")), state(q)) for q in mine[-3:]))
            return emit("SKIP", pointer, dict(d, late_why=why), say(pointer, "Telegram #%s (%s): %s. %s." % (mid, body, why, forms)))
        if len(open_qs) > 1:
            why = "%s had %d questions open when you sent it (%s), so a bare number names none of them" % (pointer, len(open_qs), ", ".join("#%s (%s)" % (q, first_line(Q[q].get("message"))) for q in open_qs))
            return emit("SKIP", pointer, dict(d, late_why=why), say(pointer, "Telegram #%s (%s): %s. Send %s, or Reply to the one you mean." % (mid, body, why, " or ".join("#%s %d" % (q, n) for q in open_qs))))
        Qn = open_qs[0]; how = "unbound"
    P = project_of(Q[Qn]); row = Q[Qn]
    # a LIVE relay waits on it: in time, the relay's — a leading ID routes there, a Reply or number takes today's path
    if Qn in waiters:
        if how == "ref" and ids and re.match(r"^[\s*`_]*" + re.escape(next(iter(ids))), body, re.I):
            return emit("OPEN", waiters[Qn], dict(d, for_question=int(Qn), lead_question=int(Qn)))
        return emit("NONE", "", d)
    answer = body if how in ("reply", "unbound") else strip_refs(body, pats)
    saved = None
    try: saved = json.load(open(os.path.join(INPUTS, Qn + ".json")))
    except (OSError, ValueError): saved = None
    qs = [x for x in ((saved or {}).get("tool_input") or {}).get("questions") or [] if isinstance(x, dict) and x.get("question")] if isinstance(saved, dict) else []
    def maps(txt): return bool(qs) and bool(txt) and map_answer(qs, txt, Qn)[1]
    fc = firm_closure(Qn)
    if fc is not None:
        where, ans = fc[0], fc[1]
        if where in ("at the console", "in AFOS"): notice = say(P, "already answered %s: %s" % (where, ans))
        else: notice = say(P, "#%s was already answered %s: %s — a correction needs a new question." % (Qn, where, ans))
        if not answer or maps(answer): return emit("DROP", P, d, notice)
        return emit("SKIP", P, dict(d, for_question=int(Qn), late_why="#%s already answered %s: %s; not recorded" % (Qn, where, ans)), notice)
    soft = [c for c in closures(Qn) if not c[3]]
    if soft and how == "unbound":
        why = "#%s already has a late answer (%s: %s), which a bare number never overrides" % (Qn, soft[-1][0], soft[-1][1])
        return emit("SKIP", P, dict(d, for_question=int(Qn), late_why=why), say(P, "Telegram #%s (%s): %s. Reply to #%s, or send #%s <n> / %s <n>, to correct it." % (mid, body, why, Qn, Qn, header_of(row) or "<its Question ID>")))
    if not answer: return emit("SKIP", P, dict(d, for_question=int(Qn), late_why="names #%s without an answer: nothing recorded" % Qn))
    if not qs:
        why = "no saved input for #%s on this machine (asked elsewhere?): not recorded" % Qn
        return emit("SKIP", P, dict(d, for_question=int(Qn), late_why=why), say(P, "Telegram #%s names #%s, but this machine has no record of that question's input: not recorded; the session gets it as your message." % (mid, Qn)))
    if render(saved["tool_input"]).strip() != question_block(row.get("message")).strip():   # equal, not contained (finding 2: a sub-question alone is no match)
        why = "the saved input of #%s does not match the server's question text: not recorded" % Qn
        return emit("SKIP", P, dict(d, for_question=int(Qn), late_why=why), say(P, "Telegram #%s names #%s, but the saved question input here does not match the question sent: not recorded." % (mid, Qn)))
    heads = {str(x.get("header") or "").strip() for x in qs} - {""}
    qc = ts(row.get("created_at"))
    for ln in lines:
        if str(ln.get("header", "")).strip() not in heads: continue
        rq = ref_q(ln)
        if (rq and int(rq) > int(Qn)) or (not rq and line_utc(ln) and qc and line_utc(ln) > qc):
            why = "a newer round of %s (%s) was answered: %s; the older #%s is not re-answered" % ("/".join(sorted(heads)), ("#" + rq) if rq else "at the console", str(ln.get("answer", ""))[:60], Qn)
            return emit("SKIP", P, dict(d, for_question=int(Qn), late_why=why), say(P, "Telegram #%s: %s. Ask it again for a new answer." % (mid, why)))
    answers, mapped = map_answer(qs, answer, Qn)
    if how == "unbound" and not mapped:   # a bare number is an OPTION of the one open question, or nothing (design §3.4)
        if len(qs) != 1: why = "#%s is a round of %d questions, which a bare number cannot answer" % (Qn, len(qs))
        else: why = "%s is no option of #%s (1..%d)" % (answer, Qn, len(qs[0].get("options") or []))
        return emit("SKIP", P, dict(d, for_question=int(Qn), late_why=why), say(P, "Telegram #%s (%s): %s. Reply to #%s, or send #%s <answer>." % (mid, body, why, Qn, Qn)))
    payload = {"tool_name": "AskUserQuestion", "session_id": saved.get("session_id", ""), "tool_input": saved["tool_input"],
               "tool_response": {"questions": qs, "answers": answers}, "answer_mapped": mapped,
               "answer_source": "telegram-late-unbound" if how == "unbound" else "telegram-late", "answer_ref": "#%s m%s" % (Qn, mid),
               "answer_tg_date": T, "answer_q_created": qc}
    out = dict(d, late_answer_to=int(Qn), late_question=first_line(row.get("message")), late_source=payload["answer_source"])
    return emit("BIND", P, out, None, payload)

def label():
    d = json.loads(E["AFD_LATE_LINE"])
    d.pop("late_recorded", None); d.pop("late_unverified", None); d.pop("late_source", None); d.pop("late_foreign", None)   # first: a planted flag claims nothing (finding 6)
    q = d.get("late_answer_to") if d.get("late_answer_to") not in (None, "") else d.get("for_question")
    mid = str(d.get("id") or "")
    if d.get("late_unavailable"):
        d["late_unverified"] = "server unreachable: not recorded; resend or forward later"; print(json.dumps(d)); return
    if q in (None, ""): print(json.dumps(d)); return
    if not re.fullmatch(r"[0-9]+", str(q)) or not re.fullmatch(r"[0-9]+", mid):
        d["late_unverified"] = "not a question id: not recorded"; print(json.dumps(d)); return
    q = str(int(q))
    for r in reversed(consent_lines()):
        if ref_q(r) == q and ref_m(r) == str(int(mid)) and str(r.get("source", "")).startswith("telegram-late"):
            # round 3: "your AFK question" only in the project that asked #q — the server's row of #q says whose (one fetch); the
            # binding itself is the judge's, written under the consent lock, so only the ownership is checked here
            me = E.get("AFD_LATE_ME", ""); known = [k for k in E.get("KNOWN", "").split("\n") if k]
            row, st = cli("message", "--id", q)
            if st == "unavailable":   # round 4 LOW-A: whose it is cannot be told, so the label never says "your" (late_foreign "?")
                d["late_unverified"] = "server unreachable: whose question #%s is cannot be told; not labelled" % q; d["late_foreign"] = "?"; print(json.dumps(d)); return
            p = project_of(row) if row is not None and str(row.get("id")) == q else ""
            if not p:
                d["late_unverified"] = "the server holds no question #%s of any project: not an answer to yours" % q; print(json.dumps(d)); return
            if not me or (resolve(p, known) or p) != me:
                d["late_unverified"] = "#%s is %s's question%s: not an answer to yours" % (q, p, (", not %s's" % me) if me else ""); d["late_foreign"] = p
                print(json.dumps(d)); return
            d["late_answer_to"] = int(q); d["late_recorded"] = True; d["late_question"] = str(r.get("question", ""))[:120]
            d["late_source"] = r.get("source"); print(json.dumps(d)); return
    d["late_unverified"] = str(d.get("late_why") or "no consent line for #%s m%s" % (q, mid))
    print(json.dumps(d))

def recorded(q, m):
    print("yes" if any(ref_q(r) == str(int(q)) and ref_m(r) == str(int(m)) and str(r.get("source", "")).startswith("telegram-late") for r in consent_lines()) else "no")

def why():
    d = json.loads(E["AFD_LATE_LINE"]); d.pop("late_unavailable", None); d["late_why"] =re.sub(r"^\[[^\]]*\]\s*", "", str(E.get("AFD_LATE_WHY") or "")).split("\n")[0][:300]; print(json.dumps(d))

def unavailable():
    d = json.loads(E["AFD_LATE_LINE"]); d["late_unavailable"] = True; print(json.dumps(d))   # not judged: no late_why (finding 7)

if MODE == "render": print(render(json.load(sys.stdin).get("tool_input") or {}))
elif MODE == "judge": judge()
elif MODE == "label": label()
elif MODE == "recorded": recorded(sys.argv[2], sys.argv[3])
elif MODE == "why": why()
elif MODE == "unavailable": unavailable()
PY
