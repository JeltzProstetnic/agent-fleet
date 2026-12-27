#!/usr/bin/env bash
# care-peer.sh — the fleet-care-to-fleet-care channel (CFG-1634 slice 2 A): one caretaker's message to another machine's.
#
# Design docs/design/care-cross-machine-cfg1634s2.md §2: no keystroke and no gate pass crosses the hop — a caretaker on A
# only ASKS B's fleet-care; what B does with it, B's own watch decides under B's own gate. This script moves the message
# and nothing else: it types nothing, starts nothing, arms and ends nothing.
#   care-peer.sh in --kind <kind> --id <id> --from <machine> [--text <t>] [--sessions "<labels>"] [--ordered <words>]
#        the receiving side, run by afos-remote.sh's `care.peer` verb (argv only, every field checked there and again here):
#        writes $CARE_PEER_DIR/in/<id> (lib-care-peer.sh's key=value lines) for the care watch and answers {"ok": true, "id"}.
#        The same message under the same id again is a no-op (idempotent: a resend after a lost answer is expected); a
#        DIFFERENT message under an id that exists is refused and never overwrites it; `going-down` is refused without
#        non-blank user words. Only these six options exist: a --caretaker, --self or marker option is refused (exit 2)
#   care-peer.sh out <machine> <kind> [--text <t>] [--ordered <words>] [--sessions '<json list>']
#        the sending side: writes the outbox file $CARE_PEER_DIR/out/<id> FIRST (id <this machine>-<epoch>-<pid>), then runs
#        the hop — `ssh -o BatchMode=yes -o ConnectTimeout=3 -o IdentitiesOnly=yes [-i <key>] [<user>@]<host> care.peer`
#        with the machine's host, user and key from AFOS's machines.json (~/.config/afos/machines.json, whose `this` is this
#        machine's id), the body as ONE JSON object on stdin, exactly as aos/machines.py hops — and removes the outbox file
#        only when the answer says delivered: the dispatcher's {"ok": true, "rc": 0} around in's {"ok": true}. Unreachable
#        (ssh 255, a timeout, no JSON answer): the file stays and is retried (below). Refused for good (the dispatcher's
#        {"ok": false}, or in's non-zero rc): the file becomes out/<id>.refused with error=, never retried
#   care-peer.sh retry           resend every outbox file (the care watch runs this once per poll, silently)
# Typed by a caretaker as `afx care peer <machine> <kind> [text…] [--ordered <words>] [--sessions <json>]` (care.sh peer).
# Answer: one JSON object on stdout — {"ok": true, "id"[, "to"]} or {"ok": false[, "id", "to"], "error"}. Exit: 0 done;
# 2 refused here (usage, a bad field, going-down without words); 3 refused by the other side (final); 4 cannot run (no lib,
# no machines.json or the machine is not in it, the dir cannot be written); 5 unreachable — kept in the outbox.
# Log: one line per in / out / sent / kept / refused in $CARE_PEER_LOG (~/.claude/logs/care-peer.log), the user words of a
# going-down included, as the typing gate logs them. Env: CARE_PEER_DIR (~/.afd-care.peer.d — outside ~/.afd-care.d on
# purpose, see the lib), CARE_PEER_LOG, CARE_PEER_MACHINES (the config), CARE_PEER_THIS (this machine's id, ahead of the
# config), CARE_PEER_RUNNER (tests: a stand-in for the hop, run as <runner> <machine> <verb> with the body on stdin,
# answering what ssh would), CARE_PEER_TIMEOUT (s per hop, 20), CARE_PEER_LIB (lib-care-peer.sh; default the repo's beside
# lib-care.sh, else ~/.claude/hooks/), CARE_PEER_PY3. Tests: setup/tests/test-care-peer.sh (fakes only — a recording
# stand-in, a fake ssh on PATH, a loopback through the real dispatcher), test-care-watch.sh (the watch's retry),
# test-care-cmd.sh (care.sh peer).

set -uo pipefail
umask 077
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEER_LIB=""
for _f in "${CARE_PEER_LIB:-}" "$SCRIPT_DIR/../../global/hooks/lib-care-peer.sh" "$HOME/.claude/hooks/lib-care-peer.sh"; do
    [[ -n "$_f" ]] && source "$_f" 2>/dev/null && { PEER_LIB="$_f"; break; }
done
if [[ -z "$PEER_LIB" ]] || ! source "$(dirname "$PEER_LIB")/lib-care-order.sh" 2>/dev/null; then
    echo '{"ok": false, "error": "CARE_PEER_BROKEN: lib-care-peer.sh or lib-care-order.sh not found beside lib-care.sh (redeploy: sync.sh deploy); nothing done"}'
    exit 4
fi
# order_ok <kind> <text> <sessions> — CFG-1793: an order names exactly one project and carries a text; its answers a text
order_ok() {
    case "$1" in
        order) [[ -n "${2//[[:space:]]/}" && -n "$3" && "$3" != *" "* ]] ;;
        order-taken|order-stale) [[ -n "${2//[[:space:]]/}" ]] ;;
        *) return 0 ;;
    esac
}
PY3="${CARE_PEER_PY3:-/usr/bin/python3}"; [[ -x "$PY3" ]] || PY3="$(command -v python3 || echo python3)"
MACHINES="${CARE_PEER_MACHINES:-$HOME/.config/afos/machines.json}"
HOP_TIMEOUT="${CARE_PEER_TIMEOUT:-20}"
HOP=()

# json_out true|false [key value]… — one JSON object on stdout: {"ok": <bool>, key: value, …}
json_out() {
    "$PY3" -I -c 'import json, sys
d = {"ok": sys.argv[1] == "true"}
for k, v in zip(sys.argv[2::2], sys.argv[3::2]): d[k] = v
print(json.dumps(d))' "$@"
}
# fail <exit> <message> [id] — {"ok": false, "error", "id"?} on stdout, then leave
fail() {
    if [[ -n "${3-}" ]]; then json_out false error "$2" id "$3"; else json_out false error "$2"; fi
    exit "$1"
}
usage() {
    echo 'usage: care-peer.sh in --kind <kind> --id <id> --from <machine> [--text <t>] [--sessions "<labels>"] [--ordered <words>] | out <machine> <kind> [--text <t>] [--ordered <words>] [--sessions <json list>] | retry' >&2
    fail 2 "usage: care-peer.sh in … | out <machine> <kind> [--text <t>] [--ordered <words>] [--sessions <json list>] | retry (see the header)"
}

# in_cmd <options> — the receiving side (header): strictly the six options, each with a value; the file written once
in_cmd() {
    local kind="" id="" from="" text="" sessions="" ordered="" f s
    while (( $# )); do
        (( $# >= 2 )) || fail 2 "in: $1 needs a value"
        case "$1" in
            --kind) kind="$2" ;; --id) id="$2" ;; --from) from="$2" ;; --text) text="$2" ;; --sessions) sessions="$2" ;; --ordered) ordered="$2" ;;
            *) fail 2 "in: option refused: ${1:0:24} — only --kind --id --from --text --sessions --ordered exist (no --caretaker, --self or marker passes here)" ;;
        esac
        shift 2
    done
    care_peer_kind_ok "$kind" || fail 2 "in: kind must be one of${CARE_PEER_KINDS% }"
    care_peer_id_ok "$id" || fail 2 "in: id must be a plain token (letters, digits, . _ -; at most 64)"
    care_peer_machine_ok "$from" || fail 2 "in: from must be a machine id (lower-case letters, digits, -; at most 16)"
    for s in $sessions; do care_peer_id_ok "$s" || fail 2 "in: sessions must be plain session labels" "$id"; done
    [[ "$kind" != going-down || -n "${ordered//[[:space:]]/}" ]] || fail 2 "in: going-down needs the user words (--ordered); refused" "$id"
    order_ok "$kind" "$text" "$sessions" || fail 2 "in: $kind needs a text (an order also exactly one project in sessions); refused" "$id"
    text="${text//$'\n'/ }"; text="${text//$'\r'/ }"; ordered="${ordered//$'\n'/ }"; ordered="${ordered//$'\r'/ }"
    care_peer_paths
    mkdir -p "$CARE_PEER_IN" 2>/dev/null || fail 4 "in: cannot create $CARE_PEER_IN" "$id"
    f="$CARE_PEER_IN/$id"
    if care_peer_kv "$f"; then
        if [[ "$P_kind" == "$kind" && "$P_from" == "$from" && "$P_text" == "$text" && "$P_sessions" == "$sessions" && "$P_ordered" == "$ordered" ]]; then
            care_peer_log "in: $kind $id from=$from again (the same message; kept as it is)"
            json_out true id "$id"; return 0
        fi
        care_peer_log "in: REFUSED $kind $id from=$from — the id already carries a different message"
        fail 2 "id $id already carries a different message here; nothing changed" "$id"
    fi
    P_id="$id" P_kind="$kind" P_from="$from" P_to="" P_text="$text" P_sessions="$sessions" P_ordered="$ordered" P_told="" P_error=""
    printf -v P_at '%(%s)T' -1
    care_peer_write "$f" || fail 4 "in: $f could not be written" "$id"
    care_peer_log "in: $kind $id from=$from${ordered:+ ordered=\"$ordered\"}"
    json_out true id "$id"
}

# sessions_of <json> — a JSON list of up to 64 plain session labels as one space-joined line; 1 otherwise
sessions_of() {
    "$PY3" -I -c 'import json, re, sys
try:
    s = json.loads(sys.argv[1])
except ValueError:
    sys.exit(1)
if not (isinstance(s, list) and len(s) <= 64 and all(isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", x) for x in s)):
    sys.exit(1)
print(" ".join(s))' "$1" 2>/dev/null
}

# this_machine — this machine's id: CARE_PEER_THIS, else machines.json's `this`; 1 when neither names it
this_machine() {
    if [[ -n "${CARE_PEER_THIS:-}" ]]; then echo "$CARE_PEER_THIS"; return 0; fi
    [[ -f "$MACHINES" ]] || return 1
    "$PY3" -I -c 'import json, sys
t = json.load(open(sys.argv[1])).get("this")
if not isinstance(t, str): sys.exit(1)
print(t)' "$MACHINES" 2>/dev/null
}

# hop_argv <machine> — HOP = the ssh argv (without the verb) for that machine from machines.json, as aos/machines.py
# ssh_argv builds it: BatchMode (no prompt ever), 3 s connect, only the dedicated key; 1 when the machine is not reachable there
hop_argv() {
    HOP=()
    [[ -f "$MACHINES" ]] || return 1
    mapfile -d '' -t HOP < <("$PY3" -I -c 'import json, os, sys
c = json.load(open(sys.argv[1]))
m = next((x for x in c.get("machines", []) if isinstance(x, dict) and x.get("id") == sys.argv[2] and isinstance(x.get("host"), str)), None)
if m is None: sys.exit(1)
a = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "IdentitiesOnly=yes"]
if m.get("key"): a += ["-i", os.path.expanduser(m["key"])]
a.append(m["user"] + "@" + m["host"] if m.get("user") else m["host"])
sys.stdout.write("\0".join(a) + "\0")' "$MACHINES" "$1" 2>/dev/null)
    (( ${#HOP[@]} ))
}

# hop <machine> <verb> — the body on stdin to that machine's dispatcher: the CARE_PEER_RUNNER stand-in, else ssh; its exit
# code (254: the machine is not in machines.json)
hop() {
    if [[ -n "${CARE_PEER_RUNNER:-}" ]]; then timeout "$HOP_TIMEOUT" "$CARE_PEER_RUNNER" "$1" "$2"; return; fi
    hop_argv "$1" || return 254
    timeout "$HOP_TIMEOUT" "${HOP[@]}" "$2"
}

# body_of — the loaded P_* message as the care.peer body: kind, id, from, and text / sessions / ordered when present
body_of() {
    "$PY3" -I -c 'import json, sys
k, i, f, t, s, o = sys.argv[1:7]
d = {"kind": k, "id": i, "from": f}
if t: d["text"] = t
if s: d["sessions"] = s.split(" ")
if o: d["ordered"] = o
print(json.dumps(d))' "$P_kind" "$P_id" "$P_from" "$P_text" "$P_sessions" "$P_ordered"
}

# judge <hop rc> <answer> — "sent" | "refused <why>" | "unreachable <why>": the dispatcher's envelope around in's answer
judge() {
    "$PY3" -I -c 'import json, sys
rc, ans = int(sys.argv[1]), sys.argv[2]
def out(s): print(s); sys.exit(0)
if rc in (124, 254, 255) or not ans.strip(): out("unreachable no answer (exit %d)" % rc)
try:
    d = json.loads(ans)
except ValueError:
    out("unreachable not a JSON answer (exit %d)" % rc)
if not isinstance(d, dict): out("unreachable not a JSON object")
if d.get("ok") is not True: out("refused " + str(d.get("error") or "?")[:200])
try:
    inner = json.loads(d.get("out") or "")
except ValueError:
    inner = {}
if d.get("rc") == 0 and isinstance(inner, dict) and inner.get("ok") is True: out("sent")
why = (inner.get("error") if isinstance(inner, dict) else None) or (d.get("err") or "").strip() or ("care-peer.sh in exited %s" % d.get("rc"))
out("refused " + str(why)[:200])' "$1" "$2"
}

# send_file <outbox file> — one hop for it: removed on sent (exit 0), renamed .refused on a final refusal (3), kept (5)
send_file() {
    local f="$1" ans rc=0 verdict
    care_peer_kv "$f" && [[ -n "$P_id" && -n "$P_to" && -n "$P_kind" ]] || { fail 4 "the outbox file ${f##*/} is malformed; left alone"; }
    ans=$(body_of | hop "$P_to" care.peer 2>/dev/null) || rc=$?
    verdict=$(judge "$rc" "$ans")
    case "$verdict" in
        sent)
            rm -f "$f" 2>/dev/null
            care_peer_log "sent: $P_kind $P_id to=$P_to"
            json_out true id "$P_id" to "$P_to"; return 0 ;;
        refused\ *)
            P_error="${verdict#refused }"
            care_peer_write "$f.refused" && rm -f "$f" 2>/dev/null
            care_peer_log "refused: $P_kind $P_id to=$P_to — $P_error (kept as ${f##*/}.refused)"
            json_out false id "$P_id" to "$P_to" error "$P_to refused it: $P_error — kept as $f.refused, not retried"; return 3 ;;
        *)
            care_peer_log "kept: $P_kind $P_id to=$P_to — $verdict"
            json_out false id "$P_id" to "$P_to" error "$P_to did not answer ($verdict) — kept in the outbox $CARE_PEER_OUT; the care watch retries it every poll (or: care-peer.sh retry)"; return 5 ;;
    esac
}

# out_cmd <machine> <kind> [options] — the sending side (header): the outbox file first, then one hop
out_cmd() {
    local to="${1-}" kind="${2-}" text="" sessions="" ordered="" this id now n=1
    (( $# >= 2 )) || usage
    shift 2
    while (( $# )); do
        (( $# >= 2 )) || fail 2 "out: $1 needs a value"
        case "$1" in
            --text) text="$2" ;; --ordered) ordered="$2" ;;
            --sessions) sessions=$(sessions_of "$2") || fail 2 "out: --sessions must be a JSON list of up to 64 plain session labels" ;;
            *) fail 2 "out: option refused: ${1:0:24} — only --text --ordered --sessions exist" ;;
        esac
        shift 2
    done
    care_peer_machine_ok "$to" || fail 2 "out: <machine> must be a machine id as machines.json has it (lower-case letters, digits, -)"
    care_peer_kind_ok "$kind" || fail 2 "out: kind must be one of${CARE_PEER_KINDS% }"
    [[ "$kind" != going-down || -n "${ordered//[[:space:]]/}" ]] || fail 2 "out: going-down needs the user words: --ordered \"<what the user said>\"; nothing sent"
    order_ok "$kind" "$text" "$sessions" || fail 2 "out: $kind needs --text and (for order) exactly one project: afx care peer <machine> order <project> \"<text>\"; nothing sent"
    this=$(this_machine) && care_peer_machine_ok "$this" || fail 4 "out: this machine's id is unknown — no \`this\` in $MACHINES (CARE_PEER_THIS names it); nothing sent"
    [[ -n "${CARE_PEER_RUNNER:-}" ]] || hop_argv "$to" || fail 4 "out: $to is not a reachable machine in $MACHINES (needs id, host and the key); nothing sent"
    care_peer_paths
    mkdir -p "$CARE_PEER_OUT" 2>/dev/null || fail 4 "out: cannot create $CARE_PEER_OUT"
    printf -v now '%(%s)T' -1
    id="$this-$now-$$"
    while [[ -e "$CARE_PEER_OUT/$id" || -e "$CARE_PEER_OUT/$id.refused" ]]; do n=$(( n + 1 )); id="$this-$now-$$-$n"; done
    P_id="$id" P_at="$now" P_kind="$kind" P_from="$this" P_to="$to" P_text="$text" P_sessions="$sessions" P_ordered="$ordered" P_told="" P_error=""
    care_peer_write "$CARE_PEER_OUT/$id" || fail 4 "out: $CARE_PEER_OUT/$id could not be written; nothing sent" "$id"
    care_peer_log "out: $kind $id to=$to${ordered:+ ordered=\"$ordered\"} queued"
    [[ "$kind" != order ]] || care_order_sent_add "$id" "$to" "$sessions" "$text" || care_peer_log "out: order $id — the sent record could not be written (no stale line for it)"
    send_file "$CARE_PEER_OUT/$id"
}

# retry_cmd — every outbox file once (oldest id first), one answer line each; exit 0 when none is left waiting, else 5
retry_cmd() {
    local f rc left=0
    care_peer_paths
    for f in "$CARE_PEER_OUT"/*; do
        [[ -f "$f" && "$f" != *.tmp.* && "$f" != *.refused ]] || continue
        rc=0; send_file "$f" || rc=$?
        (( rc == 5 )) && left=1
    done
    (( left )) && return 5
    return 0
}

main() {
    case "${1-}" in
        in)    shift; in_cmd "$@" ;;
        out)   shift; out_cmd "$@" ;;
        retry) retry_cmd ;;
        *)     usage ;;
    esac
}

main "$@"
