#!/usr/bin/env bash
# PreToolUse hook: a session may only kill what it can PROVE it started.  CFG-694.
#
# The user, 2026-09-23: "you need to learn some control and discipline when killing processes
# before you kill something important by mistake!!!" — and, on a proposal that he approve
# kills by PID: "did you think i would know processes by PID?? ridiculous, do better —
# this is cfg job". So no human is in the loop here; ownership is proved mechanically.
#
# Two proofs count:
#   1. SAME SESSION — the target shares this hook's session id, i.e. it descends from the
#      same shell tree the Bash tool runs in.
#   2. REGISTERED — a fleet launcher wrote it down at launch (setup/scripts/launch-registry.sh).
#      Needed because a tmux pane is a child of the TMUX SERVER, not of the session that
#      asked for it, so ownership of detached work is not visible in the process tree.
#
# Everything else is refused, and the refusal lists what this session may actually kill — and the one way past that:
#   3. THE USER'S RECORDED YES — `afx kill-ok <Q-ID> <host> <pid>…` (setup/scripts/kill-ok.sh, Q-CFG-KILLOK 2026-12-25,
#      CFG-1764) kills only pids the user approved in an AskUserQuestion ending with a [kill-ok host= pids=] tail; that
#      verb's own checks are the gate, so exactly that invocation is taken out of this scan and whatever else is in the
#      command is judged as before. A tripwire below refuses the few commands that would tamper with its inputs.
#
# It deliberately UNDER-blocks: a target it cannot resolve (a variable, a command
# substitution, a job spec) is allowed through, exactly as cfg-boundary-guard does. A guard
# that blocks legal work gets switched off, and takes its working half with it (CFG-658).
# `pkill -f` self-matching is a different defect with its own hook (pkill-guard.sh).
# Exit 2 = block. Exit 0 = allow.

INPUT=$(cat)

case "$INPUT" in
    *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*) ;;
    *) exit 0 ;;
esac

CMD=""
if command -v jq >/dev/null 2>&1; then
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
fi
if [ -z "$CMD" ]; then
    CMD=$(printf '%s' "$INPUT" | grep -oE '"command"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
          | sed 's/.*"command"[^"]*"\([^"]*\)"/\1/')
fi
[ -z "$CMD" ] && exit 0

# Nothing below concerns a command that names neither a kill nor the override's inputs — decided before any python runs.
case "$CMD" in
    *kill*|*KILL_OK_*|*FLEET_CONSENT_LOG*|*fleet-consent/*|*AFD_CLI*|*AFD_FORWARD_LIB*|*AFD_RELAY_LIB*) ;;
    *) exit 0 ;;
esac

# CFG-735: prose is data, not execution — pkill-guard's CFG-731 pre-pass, shared through
# lib-prose-strip.sh. Heredoc bodies fed to a non-shell interpreter and the quoted values of
# message-like flags (-m, --body, …) are dropped before the scan: a python heredoc whose
# string literals only NAMED kill idioms was refused as if it would signal six unrelated host
# processes (2026-09-29). It runs BEFORE the tripwire below (CFG-1764 round 3), so a heredoc
# body line `KILL_OK_X=1` fed to python is data there too. Lib not deployed, or no python3 → the
# raw command is scanned (over-block, the safe failure) — never a kill that slips through.
source "$(dirname "${BASH_SOURCE[0]}")/lib-prose-strip.sh" 2>/dev/null || true
if type strip_prose_from_command &>/dev/null; then
    _stripped=$(strip_prose_from_command "$CMD") && CMD="$_stripped"
fi

# Tripwire (CFG-1764 review; a SPEED BUMP — kill-ok.sh reads only KILL_OK_GRACE / KILL_OK_MAX_AGE, as validated
# integers, and finds its record under the login database's home): a command that, in COMMAND POSITION, assigns
# KILL_OK_* or FLEET_CONSENT_LOG (`X=… cmd`, or after export/env/declare), or assigns PATH in front of afx kill-ok, or
# writes into <home>/.local/state/fleet-consent/{answers,kill-ok}.jsonl (a redirect; tee, truncate, rm, shred, mv, ln or
# sed -i naming the record anywhere; cp or install with the record as the LAST word; dd of=), is refused. Reading or
# quoting them anywhere — grep, awk, sed -n, echo, a python read, a commit message, `cp <record> /tmp/x`, `dd if=<record>`
# — is no hit: only an assignment at a segment start or a write onto the record counts.
_SEG='(^|[;&|(][[:space:]]*)((export|env|declare|typeset|readonly)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*)?([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
# CFG-1784 review finding 1: AFD_CLI / AFD_FORWARD_LIB in front of a command would hand `afd forward` (and the hooks it
# spawns, which judge a late Telegram answer from the server's rows) a fake CLI or lib — the same speed bump. CFG-1809 (b)
# review LOW-5: AFD_RELAY_LIB would hand `afd relay-answer` a fake lib the same way.
_TRIP_ENV="${_SEG}(KILL_OK_[A-Z_]*|FLEET_CONSENT_LOG|AFD_CLI|AFD_FORWARD_LIB|AFD_RELAY_LIB)="
_TRIP_PATH="${_SEG}PATH=[^[:space:]]*[[:space:]]+([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*(afx[[:space:]]+kill-ok|[^[:space:]]*/kill-ok\.sh)"
_TRIP_FILE='fleet-consent/(answers|kill-ok)\.jsonl'
_TRIP_LAST="${_TRIP_FILE}([[:space:]]+[0-9]*[<>][^;&|]*)?[[:space:]]*([;&|]|$)"   # the record ends its segment (redirections aside)
_TRIP_WRITE=">>?[[:space:]]*[^[:space:]]*${_TRIP_FILE}"
_TRIP_WRITE+="|(^|[[:space:]|;&(])(tee|truncate|rm|shred|mv|ln|sed[[:space:]]+-[A-Za-z]*i)[^;&|]*${_TRIP_FILE}"
_TRIP_WRITE+="|(^|[[:space:]|;&(])(cp|install)[^;&|]*[[:space:]][^[:space:]]*${_TRIP_LAST}"
_TRIP_WRITE+="|(^|[[:space:]|;&(])dd[^;&|]*[[:space:]]of=[^[:space:]]*${_TRIP_FILE}"
if printf '%s' "$CMD" | grep -qE "$_TRIP_WRITE"; then
    echo "BLOCKED (kill-guard tripwire, a speed bump): ~/.local/state/fleet-consent/{answers,kill-ok}.jsonl are written by the hooks and by afx kill-ok alone — a session never writes, copies, moves or deletes them." >&2
    exit 2
fi
if printf '%s' "$CMD" | grep -qE "$_TRIP_ENV|$_TRIP_PATH"; then
    echo "BLOCKED (kill-guard tripwire, a speed bump): a command may not set KILL_OK_*, FLEET_CONSENT_LOG, AFD_CLI or AFD_FORWARD_LIB (nor AFD_RELAY_LIB, CFG-1809 (b)), nor PATH in front of afx kill-ok — the override reads only KILL_OK_GRACE / KILL_OK_MAX_AGE (integers) and finds its record under the login database's home; the late-answer judge and the answer relay read the deployed afd CLI and hooks alone (CFG-1784, CFG-1809)." >&2
    exit 2
fi

# Proof 3: the consent-gated override. ONLY the strict grammar
#   afx kill-ok Q-<id> <host> <pid>… [--signal TERM|KILL]
# as a whole segment (up to ; & | or the line end) leaves the scan — those pids are the user's call, checked by
# kill-ok.sh. One character more in the segment (a substitution, a flag, a path form) and nothing is stripped, so a
# `$(pkill …)` smuggled behind the pids is judged exactly as it would be on its own (second review, 2026-12-25).
_KO_RE='(^|[;&|][[:space:]]*)afx[[:space:]]+kill-ok[[:space:]]+Q-[A-Za-z0-9-]+[[:space:]]+[A-Za-z0-9][A-Za-z0-9._-]*([[:space:]]+[1-9][0-9]*)+([[:space:]]+--signal[[:space:]]+(TERM|KILL))?[[:space:]]*([;&|]|$)'
CMD=$(printf '%s' "$CMD" | sed -E "s#${_KO_RE}#\\1\\5#g")

case "$CMD" in
    *kill*) ;;
    *) exit 0 ;;
esac

# Reading or searching for the word is not running it.
case "$CMD" in
    grep\ *|rg\ *|ag\ *|ack\ *|cat\ *|less\ *|head\ *|tail\ *|awk\ *|sed\ *) exit 0 ;;
esac

_REG="${CC_LAUNCH_REGISTRY_LIB:-}"
if [ -z "$_REG" ]; then
    for _c in "$HOME/cfg-agent-fleet/setup/scripts/launch-registry.sh" \
              "$HOME/agent-fleet/setup/scripts/launch-registry.sh"; do
        [ -f "$_c" ] && { _REG="$_c"; break; }
    done
fi
# No registry library reachable → this hook cannot prove anything. Allow rather than
# block every kill on a machine that has not deployed it yet.
[ -n "$_REG" ] && [ -f "$_REG" ] || exit 0
# shellcheck disable=SC1090
. "$_REG"

_our_sid=$(ps -o sid= -p $$ 2>/dev/null | tr -d ' ')

_is_ours() {  # <pid> → 0 when this session may kill it
    local pid="$1" sid
    case "$pid" in ''|*[!0-9]*) return 0 ;; esac   # unresolvable → allow (under-block)
    [ "$pid" = "$$" ] && return 0
    sid=$(ps -o sid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -n "$_our_sid" ] && [ "$sid" = "$_our_sid" ] && return 0
    registry_has "$pid" && return 0
    return 1
}

_targets=""     # resolved pids we are not allowed to kill
_how=""         # how they were named, for the message

# `flatpak kill` is not kill(1): its argument is a flatpak INSTANCE id (or an app id, which
# flatpak-kill-guard.sh refuses), never a PID. Read as `kill <pid>`, an instance id is a pid
# nobody owns, so the kill-one-instance form flatpak-kill-guard recommends was always
# refused (CFG-412 review). Take those out of the kill(1) scan and judge them below.
_FK_RE='(^|[^A-Za-z0-9_.-])flatpak([[:space:]]+-[^[:space:]]+)*[[:space:]]+kill'
_kcmd=$(printf '%s \n' "$CMD" | sed -E "s/${_FK_RE}([[:space:]])/\\1flatpak_kill\\3/g")

# ── kill [-SIG] <pid>… ────────────────────────────────────────────────────────
# -0 probes without signalling and -l only lists names: neither kills anything. EVERY kill segment is judged on its
# own (CFG-1771: a probe anywhere used to switch the whole check off, and only the first segment was read — so
# `kill -0 X && kill -9 X` or `kill <ours>; kill -9 <foreign>` passed); only a segment that is itself a probe or a
# list is skipped.
# Options are read as kill(1) reads them: only before the first pid or `--`; the token after -s/-n is a signal, not a
# pid; -0/-l/-L make the segment a probe or a list only in that option position (`kill -9 <F> -l` still kills F —
# CFG-1771 review, measured on bash 5.2 and util-linux kill). `(kill …)` and `\kill …` are kill(1) too.
if printf '%s' "$_kcmd" | grep -qE '(^|[;&|(]|&&|\|\||[[:space:]])\\?kill([[:space:]]|$)'; then
    while IFS= read -r _seg; do
        _args=$(printf '%s' "$_seg" | sed -E 's/^[^k]*kill//')
        _opt=1 _sig=0 _skip=0 _pids=""
        for _t in $(printf '%s' "$_args" | tr ' ' '\n'); do
            if [ "$_sig" = 1 ]; then _sig=0; continue; fi
            if [ "$_opt" = 1 ]; then
                case "$_t" in
                    --) _opt=0; continue ;;
                    -0|-l|-L) _skip=1; break ;;
                    -s|-n) _sig=1; continue ;;
                    -*) continue ;;
                    *) _opt=0 ;;
                esac
            fi
            case "$_t" in
                ''|-*|%*|\$*|\`*|*'$('*) continue ;;   # pgids, job specs, anything unresolved
                *[!0-9]*) continue ;;
            esac
            _pids="$_pids $_t"
        done
        [ "$_skip" = 1 ] && continue
        for _t in $_pids; do _is_ours "$_t" || { _targets="$_targets $_t"; _how="kill"; }; done
    done < <(printf '%s' "$_kcmd" | grep -oE '(^|[;&|([:space:]])\\?kill([[:space:]]+-[^[:space:]]+)*[[:space:]]+[^;&|)]+')
fi

# ── pkill / killall <name-or-pattern> ─────────────────────────────────────────
# Resolve what they would actually hit, read-only, and judge those pids.
if printf '%s' "$CMD" | grep -qE '(^|[;&|(]|&&|\|\||[[:space:]])(pkill|killall)([[:space:]]|$)'; then
    _pat=$(printf '%s' "$CMD" \
        | grep -oE '(pkill|killall)([[:space:]]+-[^[:space:]]+)*[[:space:]]+[^;&|)"'"'"']+' | head -1 \
        | sed -E 's/^(pkill|killall)//' \
        | tr ' ' '\n' | grep -v '^$' | grep -v '^-' | head -1 \
        | sed "s/^['\"]//; s/['\"]$//")
    case "$_pat" in ''|*'$'*|*'`'*) _pat="" ;; esac   # unresolved → under-block
    if [ -n "$_pat" ]; then
        _pf=""
        printf '%s' "$CMD" | grep -qE '(^|[[:space:]])-[A-Za-z0-9]*f[A-Za-z0-9]*([[:space:]]|$)|--full' && _pf="-f"
        for _t in $(pgrep $_pf -- "$_pat" 2>/dev/null); do
            [ "$_t" = "$$" ] && continue
            _is_ours "$_t" || { _targets="$_targets $_t"; _how="${_how:-name}"; }
        done
    fi
fi

# ── flatpak kill <instance-id> ────────────────────────────────────────────────
# Judge the process the instance resolves to — the one flatpak will signal — read-only via
# `flatpak ps`, the way pkill's pattern is resolved above. An id flatpak does not know
# kills nothing (flatpak fails on its own); a quoted ssh payload is not resolved locally.
_fk_ids=$(printf '%s \n' "$CMD" \
    | grep -oE "${_FK_RE}([[:space:]]+-[^[:space:]]+)*[[:space:]]+[0-9]+[[:space:];&|)]" \
    | grep -oE '[0-9]+[[:space:];&|)]$' | tr -dc '0-9\n' | sort -u)
_fk_note=""
if [ -n "$_fk_ids" ]; then
    _fk_ps=$(flatpak ps --columns=instance,pid 2>/dev/null)
    for _id in $_fk_ids; do
        _pid=$(printf '%s\n' "$_fk_ps" | awk -v id="$_id" '$1 == id && $2 ~ /^[0-9]+$/ { print $2; exit }')
        [ -n "$_pid" ] || continue
        _is_ours "$_pid" && continue
        _targets="$_targets $_pid"; _how="${_how:-flatpak}"
        _fk_note="$_fk_note  (flatpak instance $_id is pid $_pid)
"
    done
fi

_targets=$(printf '%s' "$_targets" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
[ -z "$(printf '%s' "$_targets" | tr -d ' ')" ] && exit 0

{
    printf 'BLOCKED: this session cannot prove it started the process(es) it is about to kill.\n\n'
    printf 'Target(s) that are neither in this session'"'"'s process tree nor in the launch registry:\n'
    for _p in $_targets; do
        printf '  %-8s %s\n' "$_p" "$(ps -o args= -p "$_p" 2>/dev/null | cut -c1-90)"
    done
    [ -n "$_fk_note" ] && printf '%s' "$_fk_note"
    printf '\nThree kills in one night (2026-09-23) picked their target by NAME rather than by\n'
    printf 'OWNERSHIP: an ssh pkill that matched its own shell, a stop script that had recorded a\n'
    printf 'subshell'"'"'s pid instead of the service'"'"'s, and a cleanup that killed every `sleep 300`\n'
    printf 'on the box. The third was correct by luck.\n\n'
    printf 'What this session MAY kill — its own descendants, plus these registered launches:\n'
    _l=$(registry_list 2>/dev/null)
    if [ -n "$_l" ]; then printf '%s\n' "$_l"; else printf '  (nothing registered)\n'; fi
    printf '\nIf a fleet launcher started it, kill it the way it was started —\n'
    printf '  tmux kill-session -t=<name>     (note -t=, not -t: -t PREFIX-matches)\n'
    printf 'If you started it in this session, kill the pid you recorded at launch.\n'
    printf 'If it is somebody else'"'"'s process, it is not yours to kill on your own: ask the user (AskUserQuestion\n'
    printf 'under 300 characters, naming host + pids and ENDING with the tail [kill-ok host=<host> pids=<pid>/<comm>,<pid>/<comm>]\n'
    printf '— each pid with its current command name) and run afx kill-ok <Q-ID> <host> <pid>… from that session —\n'
    printf 'the recorded plain yes for exactly those pids is the only key; another machine the same way (host = its ssh alias).\n'
} >&2
exit 2
