#!/usr/bin/env bash
# kill-ok.sh — kill named pids on a host on the user's RECORDED yes: the consent-gated override of kill-guard.sh
# (Q-CFG-KILLOK, 2026-12-25: "we need a way for at least a caretaker session on my command to overrule the kill guard";
# CFG-1764 security-review rounds 1 and 2 the same day).
#
#   kill-ok <Q-ID> <host|local> <pid>… [--signal TERM|KILL]
#
# The session asks the user first: AskUserQuestion with header <Q-ID>, under 300 characters (the record keeps no more),
# ENDING with the tail the user sees —  [kill-ok host=<host> pids=<pid>/<comm>,<pid>/<comm>]  — each pid with its
# current command name (`ps -o comm=`; a name with / , ] or a space cannot be approved). The answer lands in the consent
# record (consent-record.sh / afd-ask.sh → <home>/.local/state/fleet-consent/answers.jsonl), stamped with the Claude Code
# process above the hook (pid + start time). This verb kills ONLY when that record's latest line for exactly that Q-ID
#   - was given under THE SAME Claude Code process that stands above this command — pid and start time equal, both
#     read from /proc, nothing from the environment;
#   - is a plain yes: lowercased, "(Recommended)" and punctuation dropped, at most 4 words, every one of them from
#     {yes, ja, ok, okay, kill, them, both, all, it, please}, no question mark;
#   - is under 300 characters and carries exactly one tail, at its very end, whose host equals the host given here (for
#     `local`: this machine's `uname -n`, its short form or localhost — never the word local) and whose pid set equals
#     the pids given here; a number in the prose counts for nothing;
#   - is at most KILL_OK_MAX_AGE s old (1800) and was not a reply mapped verbatim onto a round ("mapped": false);
#   - was not used before: one kill per Q-ID, remembered in this verb's own ledger — a `claimed` line goes there BEFORE
#     the first signal, and when that write fails nothing is signalled; a claim alone uses the answer up, a refusal
#     does not (round 3).
# Then every pid must exist on the host with EXACTLY the command name the tail gives it (a reused pid is refused); pid 1,
# this command and its ancestors are never killed; a host alias that is this machine is refused (use `local`); a
# process running claude (name or argv) only when the question calls it one. Command NAMES are printed, never argv.
# Default TERM, then KILL after KILL_OK_GRACE s (5) for survivors; --signal KILL goes straight to KILL. KILL_OK_GRACE
# (0..60) and KILL_OK_MAX_AGE (60..1800) must be plain integers and are the only variables read; the kill payload is built
# from them and the pids alone. Paths derive from the login database's home (getent), never $HOME. Remote hosts: `ssh -n`
# with BatchMode through the ssh config's aliases, host-key checking untouched; a host-key failure is reported with its fix
# and nothing is killed. JSONL lines (time, qid, host, pids, comm, signal, result) go to
# <home>/.local/state/fleet-consent/kill-ok.jsonl: `claimed` before the first signal, then `killed` or `failed: …`; one
# `refused: …` line per refusal. Every python here runs with -I (no cwd module, no PYTHON* variable). Exit 0 killed, 1
# the kill was sent but a pid survived or ssh failed after it, 2 usage, 3 refused (nothing signalled).
# Known limit (review round 3): within the same uid the consent record has no integrity — a Write to
# <home>/.local/state/fleet-consent/answers.jsonl passes every hook (kill-guard's tripwire sees Bash alone), so this verb
# binds a kill to the user's recorded yes against a session that acts through Bash, not against one that forges the record.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _d in "$SCRIPT_DIR/../../global/hooks" "$HOME/.claude/hooks"; do
    [ -f "$_d/lib-portable.sh" ] && { source "$_d/lib-portable.sh"; break; }
done
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

MAX_AGE="${KILL_OK_MAX_AGE:-1800}"
GRACE="${KILL_OK_GRACE:-5}"
CC_RE='claude-code/(bin/|cli)|(^|/)claude([[:space:]]|$)'   # a Claude Code process, as session-lock.sh's _CC_PROC_RE
SSH_OPTS=(-n -o BatchMode=yes -o ConnectTimeout=25)
PS_BIN="$(type -P ps || true)"; KILL_BIN="$(type -P kill || true)"; SSH_BIN="$(type -P ssh || true)"
QID=""; HOST=""; SIGNAL="TERM"; PIDS=(); PROBE=""; RHOST=""; CONSENT=""; LOG=""

usage() {
    [ $# -eq 0 ] || echo "kill-ok: $*" >&2
    echo "usage: kill-ok <Q-ID> <host|local> <pid>… [--signal TERM|KILL]" >&2
    exit 2
}

validate_env() {  # CFG-1764: the kill payload is built from these — integers in range, or nothing runs
    [[ "$GRACE" =~ ^[0-9]+$ ]] && [ "$GRACE" -le 60 ] 2>/dev/null || usage "KILL_OK_GRACE must be an integer 0..60"
    [[ "$MAX_AGE" =~ ^[0-9]+$ ]] && [ "$MAX_AGE" -ge 60 ] 2>/dev/null && [ "$MAX_AGE" -le 1800 ] 2>/dev/null \
        || usage "KILL_OK_MAX_AGE must be an integer 60..1800"
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --signal) [ $# -ge 2 ] || usage; SIGNAL="$2"; shift 2 ;;
            --signal=*) SIGNAL="${1#--signal=}"; shift ;;
            -*) usage ;;
            *) if [ -z "$QID" ]; then QID="$1"; elif [ -z "$HOST" ]; then HOST="$1"; else PIDS+=("$1"); fi; shift ;;
        esac
    done
    [[ "$QID" =~ ^Q-[A-Za-z0-9-]+$ ]] || usage                      # the grammar kill-guard.sh lets through
    [[ "$HOST" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || usage          # never a word ssh could read as an option
    [ "${#PIDS[@]}" -ge 1 ] || usage
    local p; for p in "${PIDS[@]}"; do [[ "$p" =~ ^[1-9][0-9]*$ ]] || usage; done   # no 0, no leading zeros (00001 is 1 to kill(1))
    case "$SIGNAL" in TERM|KILL) ;; *) usage ;; esac
}

# The login database's home for this uid — never $HOME, a word the caller chooses. getent, else the shell's ~user.
home_dir() {
    local h u; h=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)
    if [ -z "$h" ]; then
        u=$(id -un 2>/dev/null)
        [[ "$u" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]] && h=$(eval "printf '%s' ~$u")
    fi
    [ -n "$h" ] && [ -d "$h" ] && printf '%s' "$h"
}

# The consent verdict: argv = record, log, qid, max age, host, host names allowed in the tail (csv; empty = the host
# itself), the Claude Code process above us ("pid start"), pids…  stdout line 1 "OK" or "REFUSED: <why>", line 2 the
# question (on OK).
CONSENT_PY='import datetime, json, re, sys
consent, log, qid, max_age, host, alts, cc = sys.argv[1:8]
pids = sys.argv[8:]
WORDS = {"yes", "ja", "ok", "okay", "kill", "them", "both", "all", "it", "please"}
TAIL = re.compile(r"\[kill-ok host=([A-Za-z0-9._-]+) pids=([1-9][0-9]*/[^\s,\]/]+(?:,[1-9][0-9]*/[^\s,\]/]+)*)\]\s*$")
def refuse(why):
    print("REFUSED: " + why); sys.exit(0)
def lines(path):
    try:
        with open(path) as f:
            for line in f:
                try:
                    r = json.loads(line)
                except Exception:
                    continue
                if isinstance(r, dict):
                    yield r
    except OSError:
        return
if not cc:
    refuse("no Claude Code process stands above this command — run it from the asking session'"'"'s Bash tool")
last = None
for r in lines(consent):
    h = str(r.get("header", "")).split()
    if h and h[0] == qid:
        last = r
if last is None:
    refuse("no answer recorded for %s in %s — ask the user first (AskUserQuestion, header %s, ending with the tail)" % (qid, consent, qid))
if "%s %s" % (last.get("cc_pid"), last.get("cc_start")) != cc:
    refuse("the answer to %s was given under another Claude Code process (or carries no process stamp) — ask in this session" % qid)
if last.get("mapped") is False:
    refuse("the answer to %s was a reply to a round of questions that could not be split (nobody'"'"'s yes) — ask that one question again, alone" % qid)
ans, q = str(last.get("answer", "")), str(last.get("question", "")).replace("\n", " ")
if "?" in ans:
    refuse("the answer to %s (%r) is a question, not a yes" % (qid, ans[:60]))
words = re.findall(r"[^\W_]+", re.sub(r"\(recommended\)", " ", ans.lower()))
bad = [w for w in words if w not in WORDS]
if not words or bad or len(words) > 4:
    refuse("the answer to %s (%r) is no plain yes — at most 4 words, each one of yes/ja/ok/okay/kill/them/both/all/it/please%s;"
           " ask again with a yes-option labelled e.g. Yes, kill them — stop can mean pause, so it never counts"
           % (qid, ans[:60], " (not: %s)" % " ".join(bad[:3]) if bad else ""))
try:
    age = (datetime.datetime.now() - datetime.datetime.fromisoformat(str(last.get("time", "")))).total_seconds()
except Exception:
    refuse("the answer to %s has no readable time" % qid)
if not -300 <= age <= float(max_age):
    refuse("the answer to %s is %d min old (limit %d min) — ask again" % (qid, age // 60, float(max_age) // 60))
if len(q) >= 300:
    refuse("the recorded question of %s is %d characters — the record keeps 300, so its tail may be cut; ask again, shorter" % (qid, len(q)))
if q.count("[kill-ok ") != 1:
    refuse("the question of %s must carry exactly one tail [kill-ok host=<host> pids=<pid>/<comm>,…] (found %d)" % (qid, q.count("[kill-ok ")))
m = TAIL.search(q)
if not m:
    refuse("the question of %s does not END with a well-formed tail [kill-ok host=<host> pids=<pid>/<comm>,…] — pids in the prose count for nothing" % qid)
thost, tpids = m.group(1).lower(), {e.split("/", 1)[0] for e in m.group(2).split(",")}
names = [n.lower() for n in alts.split(",") if n] or [host.lower()]
if thost not in names:
    refuse("the tail of %s names host %s, not %s" % (qid, thost, " / ".join(names)))
if tpids != set(pids):
    refuse("the tail of %s approves pids %s, the command names %s — they must match exactly" % (qid, ",".join(sorted(tpids, key=int)), ",".join(pids)))
for r in lines(log):   # claimed, killed or failed: the answer is used; a refusal is not a use
    if r.get("qid") == qid and not str(r.get("result", "")).startswith("refused"):
        refuse("%s was already used at %s (one kill per answer; the ledger holds a %s line) — ask again"
               % (qid, r.get("time"), str(r.get("result", ""))[:20]))
print("OK"); print(q)'

LOG_PY='import datetime, json, os, sys
out, qid, host, sig, result = sys.argv[1:6]
pids, comm = [], {}
for a in sys.argv[6:]:
    p, _, c = a.partition("="); pids.append(int(p)); comm[p] = c
os.makedirs(os.path.dirname(out), mode=0o700, exist_ok=True)
with open(out, "a") as f:
    f.write(json.dumps({"time": datetime.datetime.now().isoformat(timespec="seconds"), "qid": qid, "host": host,
                        "pids": pids, "comm": comm, "signal": sig, "result": result}) + "\n")'

# PROBE rows are "pid comm args…": only comm is ever printed or logged; args is matched in memory for the claude
# check (an npm-installed claude runs as `node …/cli.js`), never shown.
comm_of()   { awk -v p="$1" '$1 == p { print $2; exit }' <<<"$PROBE"; }
is_claude() { awk -v p="$1" '$1 == p { print tolower($0); exit }' <<<"$PROBE" | grep -q 'claude'; }
lower()     { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

tail_comm_of() {  # <question> <pid> → the command name the question's tail gives that pid
    printf '%s' "$1" | sed -nE 's/.*\[kill-ok host=[^ ]+ pids=([^]]+)\][[:space:]]*$/\1/p' \
        | tr ',' '\n' | awk -F/ -v p="$2" '$1 == p { print $2; exit }'
}

log_line() {  # <result> → 0 once the line is on disk
    local args=() p
    for p in "${PIDS[@]}"; do args+=("$p=$(comm_of "$p")"); done
    _python3 -I -c "$LOG_PY" "$LOG" "$QID" "$HOST" "$SIGNAL" "$1" "${args[@]}" 2>/dev/null \
        || { echo "kill-ok: could not write $LOG" >&2; return 1; }
}

refuse() {  # <why> — nothing has been signalled
    echo "kill-ok: REFUSED — $1" >&2
    log_line "refused: $1"
    exit 3
}

claim() {  # the one-use ledger fails closed (round 3): the claim is on disk before the first signal, or nothing is sent
    log_line "claimed" || refuse "the claim for $QID could not be written to the ledger — a kill that cannot be remembered is not sent"
}

this_host()   { uname -n 2>/dev/null; }
local_names() { local n; n=$(this_host); printf 'localhost,%s,%s' "$n" "${n%%.*}"; }   # never the bare adjective

ancestors() {  # this process and its parents, up to pid 1
    local p=$$ n=0
    while [ -n "$p" ] && [ "$p" != 0 ] && [ "$p" != 1 ] && [ "$n" -lt 64 ]; do
        printf '%s ' "$p"
        p=$("$PS_BIN" -o ppid= -p "$p" 2>/dev/null | tr -d ' '); n=$((n + 1))
    done
}

# "pid start" of the nearest Claude Code process above this command — cmdline against CC_RE, start time = /proc stat
# field 22 (launch-registry.sh's recycled-pid proof) — read from /proc alone; nothing when there is none.
cc_above() {
    local p=$$ n=0 st cmd
    while [ -n "$p" ] && [ "$p" != 0 ] && [ "$p" != 1 ] && [ "$n" -lt 64 ]; do
        st=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null); [ -n "$st" ] || return 1
        cmd=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)
        if [ "$p" != "$$" ] && printf '%s' "$cmd" | grep -Eq "$CC_RE"; then
            printf '%s %s' "$p" "$(printf '%s' "$st" | awk '{print $20}')"; return 0
        fi
        p=$(printf '%s' "$st" | awk '{print $2}'); n=$((n + 1))
    done
    return 1
}

consent_check() {  # → the question text; refuses otherwise
    local alts="" verdict=() cc
    [ "$HOST" = local ] && alts="$(local_names)"
    cc=$(cc_above) || cc=""
    mapfile -t verdict < <(_python3 -I -c "$CONSENT_PY" "$CONSENT" "$LOG" "$QID" "$MAX_AGE" "$HOST" "$alts" "$cc" \
                                     "${PIDS[@]}" 2>/dev/null)
    case "${verdict[0]:-}" in
        OK) printf '%s' "${verdict[1]:-}" ;;
        REFUSED:*) refuse "${verdict[0]#REFUSED: }" ;;
        *) refuse "the consent record could not be checked (python3 missing or failed) — refused, not guessed" ;;
    esac
}

on_host() {  # <sh command> — here, or on the host over ssh (BatchMode; host keys checked as ssh always does)
    if [ "$HOST" = local ]; then bash -c "$1"; else "$SSH_BIN" "${SSH_OPTS[@]}" "$HOST" "$1"; fi
}

probe_host() {  # fills PROBE ("pid comm args" rows) and RHOST (a remote host's uname -n); refuses an unreachable host or a missing pid
    local list cmd out rc=0 err p
    list=$(IFS=,; printf '%s' "${PIDS[*]}")
    cmd="ps -o pid=,comm=,args= -p $list"
    [ "$HOST" = local ] || cmd="echo __uname=\$(uname -n); $cmd"
    out=$(on_host "$cmd" 2>&1) || rc=$?
    PROBE=$(printf '%s\n' "$out" | grep -E '^[[:space:]]*[0-9]+[[:space:]]' || true)
    RHOST=$(printf '%s\n' "$out" | sed -n 's/^__uname=//p' | head -n 1)
    err=$(printf '%s\n' "$out" | grep -vE '^[[:space:]]*[0-9]+[[:space:]]|^__uname=|^$' | head -n 1)
    if [ "$HOST" != local ] && [ "$rc" = 255 ]; then
        case "$err" in *"Host key verification failed"*)
            refuse "ssh $HOST: Host key verification failed — add the host key after checking its fingerprint (ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub on the host, then: ssh-keyscan $HOST >> ~/.ssh/known_hosts); host-key checking stays on" ;;
        esac
        refuse "ssh $HOST failed (exit 255): ${err:-no message} — nothing killed"
    fi
    [ "$HOST" = local ] || [ -n "$RHOST" ] || refuse "could not read the name of $HOST (uname -n) — nothing killed"
    for p in "${PIDS[@]}"; do [ -n "$(comm_of "$p")" ] || refuse "pid $p does not exist on $HOST — nothing killed"; done
}

check_targets() {  # <question> — a self-alias, pid 1, our own shells, a reused pid (comm differs from the tail), claude unnamed
    local q anc="" p c t me; q=$(lower "$1")
    if [ "$HOST" != local ]; then
        me=$(lower "$(this_host)")
        case "$(lower "$RHOST")" in "$me"|"${me%%.*}"|"${me%%.*}".*)
            refuse "host $HOST is this machine ($RHOST) — use local, so the ancestor check applies" ;;
        esac
    fi
    [ "$HOST" = local ] && anc=" $(ancestors) "
    for p in "${PIDS[@]}"; do
        [ "$p" = 1 ] && refuse "pid 1 is never killed"
        case "$anc" in *" $p "*) refuse "pid $p is this command's own shell or one of its ancestors" ;; esac
        c=$(comm_of "$p"); t=$(tail_comm_of "$1" "$p")
        [ -n "$t" ] && [ "$c" = "$t" ] || refuse "pid $p now runs '$c', the tail of $QID approved '$t' — the pid may have been reused since"
        if is_claude "$p" && [[ "$q" != *claude* ]]; then
            refuse "pid $p runs claude ($c) and the question of $QID does not say so"
        fi
    done
}

kill_payload() {  # <kill command> → sh: signal, grace, KILL for survivors, then "<pid> gone|alive" per pid
    local k="$1" list="${PIDS[*]}" s   # GRACE and every pid were validated as plain integers
    s="$k -$SIGNAL $list 2>/dev/null; "
    [ "$SIGNAL" = KILL ] || s+="sleep $GRACE; for p in $list; do $k -0 \$p 2>/dev/null && $k -KILL \$p 2>/dev/null; done; "
    s+="sleep 0.2; for p in $list; do if $k -0 \$p 2>/dev/null; then echo \"\$p alive\"; else echo \"\$p gone\"; fi; done"
    printf '%s' "$s"
}

announce() {
    local p parts=""
    for p in "${PIDS[@]}"; do parts+="pid $p ($(comm_of "$p")), "; done
    echo "kill-ok: $HOST — ${parts%, }: sending $SIGNAL$([ "$SIGNAL" = KILL ] || printf ', then KILL after %s s for survivors' "$GRACE")"
}

fail() { log_line "failed: $1"; echo "kill-ok: $1" >&2; exit 1; }

do_kill() {
    local cmd out rc=0 alive p sent="$SIGNAL"
    [ "$SIGNAL" = KILL ] || sent="TERM, then KILL"
    cmd=$(kill_payload kill)
    if [ "$HOST" = local ]; then cmd=$(kill_payload "$KILL_BIN"); else cmd="sh -c '$cmd'"; fi   # a POSIX sh, whatever the login shell
    out=$(on_host "$cmd" 2>&1) || rc=$?
    [ "$HOST" != local ] && [ "$rc" = 255 ] && fail "ssh $HOST failed after the kill was sent (${out%%$'\n'*}) — check by hand"
    alive=$(printf '%s\n' "$out" | awk '$2 == "alive" { printf "%s ", $1 }')
    [ -z "$alive" ] || fail "still alive on $HOST after $sent: ${alive% }"
    for p in "${PIDS[@]}"; do
        printf '%s\n' "$out" | grep -qx "$p gone" || fail "no result for pid $p from $HOST — check by hand"
    done
    log_line "killed"
    echo "kill-ok: killed on $HOST: ${PIDS[*]} ($SIGNAL) — logged to $LOG"
}

main() {
    local home; home=$(home_dir) || { echo "kill-ok: REFUSED — no home directory in the login database for uid $(id -u)" >&2; exit 3; }
    CONSENT="$home/.local/state/fleet-consent/answers.jsonl"; LOG="$home/.local/state/fleet-consent/kill-ok.jsonl"
    validate_env
    parse_args "$@"
    [ -n "$PS_BIN" ] || refuse "no ps on PATH"
    if [ "$HOST" = local ]; then [ -n "$KILL_BIN" ] || refuse "no kill binary on PATH"
    else [ -n "$SSH_BIN" ] || refuse "no ssh on PATH"; fi
    local q; q=$(consent_check) || exit $?
    probe_host
    check_targets "$q"
    claim
    announce
    do_kill
}

main "$@"
