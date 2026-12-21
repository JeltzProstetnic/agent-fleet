#!/usr/bin/env bash
# cc-account-store.sh — per-session Claude account store (CFG-922). Design + lineage argument:
# docs/pending-cfg917-parallel-accounts.md, "CFG-922 design" (+ the adversarial-review fixes).
#
# Every account has exactly ONE live token lineage directory: the mclaude mirror config dir while it is
# claude-swap's active default login, claude-swap's own session profile dir
# (~/.local/share/claude-swap/sessions/<N>-<email>) otherwise. A session's credential store is the symlink
# $XDG_STATE_HOME/cswap-fleet/stores/sess-<id> → one of those, exported by af as CLAUDE_SECURESTORAGE_CONFIG_DIR
# (Claude Code resolves credentials + OAuth locks through it, settings/history stay on CLAUDE_CONFIG_DIR).
# `pin` retargets the link under Claude Code's own three locks on the OLD store (a refresh or a store rewrite
# in flight writes temp+rename through the store path and would otherwise land in the new account's dir),
# and a lease record in the profile's sessions/ (CC's own <pid>.json shape, pid = the af shell that owns the
# session) makes claude-swap treat the slot as live: usage read-only, no refresh, no re-seed, no activation.
#   init <id> --owner <pid> [--account <acct>]   af, before exec: link → default (or <acct>); prints the link (also localva brain.sh, LVA-37: tell localva if args/stdout/prune change)
#   pin <acct>              inside a session (AFLEET_ACCOUNT_STORE set): hot-swap this session, nobody else
#   pin-pid <pid> <acct>    hot-swap ANOTHER session by its Claude Code pid (its environ names the store; owner = it/ancestor)
#   unpin-all <acct> [--ids] sessions pinned to <acct> join the default lineage (cswap-fleet.sh switch/confirm
#                            run this first); --ids prints the moved session ids for `repin`
#   repin <acct> <id>...    put those sessions back on <acct> (a switch that failed after the unpin)
#   pinned [--long]         "<id> <alias>" per session off the default lineage; --long adds its project dir
#   holders <acct>|--any    "<pid> <slot> <cwd>" per live Claude Code whose CLAUDE_CONFIG_DIR is <acct>'s (any) profile
#                            dir — a bare `cswap run` session (`af --account` too until CFG-1635; af now pins the store on
#                            the mirror): the lineage itself, nothing to unpin, so cswap-fleet.sh refuses the switch. Scan: cc-account-holders.py (exe + environ + CC records)
#   release <id> [--force]  drop link, sidecar, leases — af's post_session_cleanup, after Claude Code exited
#   status | prune | resolve <acct>
# Exit codes: 2 usage/unknown account or pid, 3 no per-session store, 4 default disagreement, 5 no live owner,
# 6 profile unusable, 7 store locked by Claude Code, 8 release refused (owner still running).
# Never prints a credential value.  Tests: setup/tests/test-cc-account-store.sh
set -uo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
source "$HERE/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "swap: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }   # CFG-1174 D17
REAL_HOME="${CSWAP_REAL_HOME:-$HOME}"
MIRROR="$(readlink -f "${CC_STORE_MIRROR:-$REAL_HOME/.cc-mirror/mclaude/config}" 2>/dev/null || echo "$REAL_HOME/.cc-mirror/mclaude/config")"
DATA="${XDG_DATA_HOME:-$REAL_HOME/.local/share}/claude-swap"
DATA_REAL="$(readlink -f "$DATA" 2>/dev/null || echo "$DATA")"
STATE="${XDG_STATE_HOME:-$REAL_HOME/.local/state}/cswap-fleet/stores"
LOCK_TIMEOUT="${CC_STORE_LOCK_TIMEOUT:-10}"   # seconds to wait for Claude Code's locks (tests shorten it)
if [ -n "${CC_STORE_CSWAP:-}" ]; then CSWAP=("$CC_STORE_CSWAP"); else CSWAP=(bash "$HERE/cswap-fleet.sh"); fi
WHO="this session"   # the subject of pin_link's messages; pin-pid names the other session
# ── small helpers ────────────────────────────────────────────────────────────
ticks() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | awk '{print $20}'; }   # field 22 = start ticks, as CC/cswap stamp it
alive() { [ -n "${1:-}" ] && [ -d "/proc/$1" ] || return 1; [ -z "${2:-}" ] && return 0; [ "$(ticks "$1")" = "$2" ]; }
profile_of() { echo "$DATA/sessions/$1"; }
is_profile() { case "$(readlink -m "$1")" in "$DATA_REAL/sessions/"*) return 0;; esac; return 1; }   # -m: fresh machine, no sessions/ (CFG-1301)
stale_marked() { [ -e "$DATA/sessions/.$(basename "$1").cswap-stale-credentials" ] || [ -e "$1/.cswap-stale-credentials" ]; }
envof() { tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null | sed -n "s/^$2=//p" | head -1; }   # pid NAME (same user: readable)

sidecar_put() {  # id key value [key value]...
    local f="$STATE/sess-$1.json"; shift
    python3 -I - "$f" "$@" <<'PY'
import json, os, sys, time
f, kv = sys.argv[1], sys.argv[2:]
try: d = json.load(open(f))
except Exception: d = {}
d.update(dict(zip(kv[::2], kv[1::2]))); d["ts"] = int(time.time())
tmp = f + ".tmp"; json.dump(d, open(tmp, "w")); os.chmod(tmp, 0o600); os.replace(tmp, f)
PY
}
sidecar_get() {  # id key
    python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception: print("")' "$STATE/sess-$1.json" "$2"
}

# Resolve <ident> (alias | slot | email) against cswap's registry and read which slot the mirror's login
# is. Sets R_NUM R_EMAIL R_ALIAS R_DIR (profile dir name, cswap's slug) R_DEFAULT (slot of the mirror login)
# R_REG (cswap's recorded activeAccountNumber). Empty R_NUM = unknown account.
resolve_account() {
    eval "$(python3 -I - "$DATA/sequence.json" "$MIRROR/.claude.json" "${1:-}" <<'PY'
import json, shlex, sys, unicodedata
seq_p, cfg_p, ident = sys.argv[1:4]
try: seq = json.load(open(seq_p))
except Exception: seq = {}
acc = seq.get("accounts", {})
def slug(e):  # claude_swap.session.slugify_email
    return "".join(c if (c.isascii() and (c.isalnum() or c in "._-")) else "_" for c in unicodedata.normalize("NFC", e))
num = next((n for n, a in acc.items() if ident and (ident == n or ident == a.get("alias") or ident.lower() == a.get("email", "").lower())), "")
try: oa = json.load(open(cfg_p)).get("oauthAccount", {}) or {}
except Exception: oa = {}
default = next((n for n, a in acc.items() if oa.get("emailAddress") and a.get("email") == oa.get("emailAddress")
                and (a.get("organizationUuid") or "") == (oa.get("organizationUuid") or "")), "")
out = {"R_NUM": num, "R_DEFAULT": default, "R_REG": str(seq.get("activeAccountNumber", "")), "R_EMAIL": "", "R_ALIAS": "", "R_DIR": ""}
if num:
    a = acc[num]; out.update(R_EMAIL=a.get("email", ""), R_ALIAS=a.get("alias") or a.get("email", ""), R_DIR=f"{num}-{slug(a.get('email', ''))}")
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in out.items()))
PY
)"
}
default_drifted() { [ -z "$R_DEFAULT" ] || [ "$R_DEFAULT" != "$R_REG" ]; }
check_default() {  # the mirror's login and cswap's registry must name the same slot before anything moves
    default_drifted || return 0
    echo "swap: the mirror's login identity (slot '${R_DEFAULT:-none}') and claude-swap's registry (active slot '$R_REG') disagree — not touching anything; run 'swap' to inspect" >&2
    return 4
}

# ── leases: cswap's live-session protocol (process_detection.scan_sessions) ──
profile_live_except() {  # dir [pid] — 0 when a live session record other than <pid> exists
    python3 -I - "$1" "${2:-0}" <<'PY'
import glob, json, os, sys
def ticks(p):
    try: return open(f"/proc/{p}/stat").read().rpartition(")")[2].split()[19]
    except Exception: return None
for f in glob.glob(os.path.join(sys.argv[1], "sessions", "*.json")):
    try: r = json.load(open(f)); p = int(r["pid"])
    except Exception: continue
    if str(p) == sys.argv[2]: continue
    t = ticks(p)
    if t and (not str(r.get("procStart", "")).isdigit() or t == str(r["procStart"])): sys.exit(0)
sys.exit(1)
PY
}
lease_write() {  # profile id pid — atomic, 0600; fleetLease marks it as ours
    mkdir -p "$1/sessions"
    python3 -I - "$1/sessions/$3.json" "$2" "$3" "$PWD" <<'PY'
import json, os, sys, time
f, sid, pid, cwd = sys.argv[1:5]
try: ps = open(f"/proc/{pid}/stat").read().rpartition(")")[2].split()[19]
except Exception: ps = ""
rec = {"pid": int(pid), "procStart": ps, "sessionId": sid, "cwd": cwd, "startedAt": int(time.time() * 1000),
       "kind": "fleet", "entrypoint": "af", "fleetLease": sid}
tmp = f + ".tmp"; json.dump(rec, open(tmp, "w")); os.chmod(tmp, 0o600); os.replace(tmp, f)
PY
}
lease_drop() {  # profile id — only records carrying our fleetLease tag; CC's own records are never touched
    python3 -I - "$1" "$2" <<'PY'
import glob, json, os, sys
for f in glob.glob(os.path.join(sys.argv[1], "sessions", "*.json")):
    try:
        if json.load(open(f)).get("fleetLease") == sys.argv[2]: os.unlink(f)
    except Exception: pass
PY
}
lease_drop_all() { local p; for p in "$DATA"/sessions/*/; do [ -d "$p" ] && lease_drop "${p%/}" "$1"; done; return 0; }

# ── Claude Code's lock protocol: proper-lockfile mkdir locks, per-lock staleness, takeover serialized ──
lock_takeover() {  # dir stale — remove a stale lock under <dir>.takeover (claude_locks.py:94-125); 0 = removed
    local t="$1.takeover" age rc=1
    if ! mkdir "$t" 2>/dev/null; then
        age=$(( $(date +%s) - $(stat -c %Y "$t" 2>/dev/null || echo 0) ))
        [ "$age" -gt 5 ] && rmdir "$t" 2>/dev/null   # its holder died mid-takeover
        return 1
    fi
    age=$(( $(date +%s) - $(stat -c %Y "$1" 2>/dev/null || echo 0) ))
    if [ "$age" -gt "$2" ]; then rmdir "$1" 2>/dev/null && rc=0; fi
    rmdir "$t" 2>/dev/null
    return "$rc"
}
lock_take() {  # dir stale_s
    local n=0 max age; max=$(awk -v t="$LOCK_TIMEOUT" 'BEGIN{print int(t*10)+1}')
    while ! mkdir "$1" 2>/dev/null; do
        age=$(( $(date +%s) - $(stat -c %Y "$1" 2>/dev/null || echo 0) ))
        if [ "$age" -gt "$2" ] && lock_takeover "$1" "$2"; then continue; fi
        n=$((n + 1)); [ "$n" -ge "$max" ] && return 1
        sleep 0.1
    done
}
# CC's order: <store>/.oauth_refresh.lock (60 s), <realpath(store)>.lock (60 s), <store>/.storage-write.lock
# (15 s, every store rewrite: binary Fwr()). Taking all three excludes a refresh AND a whole-file rewrite.
store_lock() {  # resolved store dir
    lock_take "$1/.oauth_refresh.lock" 60 || return 1
    lock_take "$1.lock" 60 || { rmdir "$1/.oauth_refresh.lock" 2>/dev/null; return 1; }
    lock_take "$1/.storage-write.lock" 15 || { rmdir "$1.lock" "$1/.oauth_refresh.lock" 2>/dev/null; return 1; }
}
store_unlock() { rmdir "$1/.storage-write.lock" "$1.lock" "$1/.oauth_refresh.lock" 2>/dev/null; return 0; }
retarget() { local tmp="$1.tmp.$$"; ln -s "$2" "$tmp" && mv -T "$tmp" "$1"; }   # rename over the link: atomic
nudge_if_same_mtime() {  # old new — CC notices a store change by mtimeMs alone
    [ -f "$1/.credentials.json" ] && [ -f "$2/.credentials.json" ] || return 0
    [ "$(stat -c %.9Y "$1/.credentials.json")" = "$(stat -c %.9Y "$2/.credentials.json")" ] && touch "$2/.credentials.json"
    return 0
}

# A pinned account's lineage dir is its cswap profile. Usable = credential file present and not presumed
# stale (a stale marker counts only while nothing else runs on it). Missing or stale-and-quiescent → cswap's
# own setup_session re-seeds it WITHOUT our lease (it refuses to re-seed under a live record); then lease,
# then re-check: the per-minute poller may consume a dormant profile at any time before the lease (S4).
profile_usable() {  # dir [excludepid]
    [ -f "$1/.credentials.json" ] || return 1
    stale_marked "$1" || return 0
    profile_live_except "$1" "${2:-0}"
}
bootstrap_profile() {  # dir slot alias
    echo "swap: preparing the $3 session profile (claude-swap bootstrap, one token refresh)..." >&2
    env -u CLAUDE_SECURESTORAGE_CONFIG_DIR "${CSWAP[@]}" run "$2" --require-session -- --version >/dev/null 2>&1
    [ -d "$1" ]
}
prepare_profile() {  # dir slot alias id owner → 0 with the lease in place
    local dir="$1" slot="$2" alias="$3" id="$4" owner="$5"
    profile_usable "$dir" || bootstrap_profile "$dir" "$slot" "$alias" || return 6
    lease_write "$dir" "$id" "$owner"
    [ -n "${CC_STORE_TEST_AFTER_LEASE:-}" ] && eval "$CC_STORE_TEST_AFTER_LEASE"   # test seam: the poller strikes here
    profile_usable "$dir" "$owner" && return 0
    lease_drop "$dir" "$id"
    bootstrap_profile "$dir" "$slot" "$alias" && lease_write "$dir" "$id" "$owner" && profile_usable "$dir" "$owner" && return 0
    lease_drop "$dir" "$id"
    echo "swap: no usable session profile for $alias — log in as $alias once, then 'cswap add --slot $slot'" >&2
    return 6
}

# Move one session's store from wherever it is to <newdir>: lease first (prepare_profile), retarget under the
# old store's locks, old lease last — at every instant the account the link names is leased. A refused or
# failed move leaves the link untouched and withdraws the new lease. Caller has run resolve_account.
move_session() {  # link newdir id
    local link="$1" new="$2" id="$3" old owner rc
    old=$(readlink -f "$link") || return 1
    [ "$old" = "$(readlink -f "$new")" ] && return 0
    if is_profile "$new"; then
        owner=$(sidecar_get "$id" owner)
        alive "$owner" "$(sidecar_get "$id" ownerStart)" || { echo "swap: no live owner process recorded for session $id — cannot lease the account" >&2; return 5; }
        prepare_profile "$new" "$R_NUM" "$R_ALIAS" "$id" "$owner" || return $?
    fi
    if ! store_lock "$old"; then
        is_profile "$new" && lease_drop "$new" "$id"
        echo "swap: Claude Code is refreshing or rewriting the credential store of $WHO right now (lock held) — retry in a few seconds" >&2
        return 7
    fi
    retarget "$link" "$new"; rc=$?
    store_unlock "$old"
    if [ "$rc" -ne 0 ]; then is_profile "$new" && lease_drop "$new" "$id"; return "$rc"; fi
    is_profile "$old" && lease_drop "$old" "$id"
    nudge_if_same_mtime "$old" "$new"
}

pin_link() {  # link id acct
    local link="$1" id="$2" new
    resolve_account "$3"
    [ -n "$R_NUM" ] || { echo "swap: no claude-swap account '$3' (see: swap)" >&2; return 2; }
    check_default || return 4
    if [ "$R_NUM" = "$R_DEFAULT" ]; then new="$MIRROR"; else new=$(profile_of "$R_DIR"); fi
    if [ "$(readlink -f "$link")" = "$(readlink -f "$new")" ]; then echo "swap: $WHO is already on $R_ALIAS"; return 0; fi
    move_session "$link" "$new" "$id" || return $?
    sidecar_put "$id" account "$R_ALIAS" target "$new"
    if [ "$new" = "$MIRROR" ]; then
        echo "swap: $WHO is on $R_ALIAS ($R_EMAIL) — the default lineage; it follows 'swap global'"
    else
        echo "swap: $WHO is on $R_ALIAS ($R_EMAIL) — pinned; 'swap global' leaves it alone. Do not /login in $WHO (it would rewrite the shared identity file)."
    fi
}

# ── commands ─────────────────────────────────────────────────────────────────
cmd_init() {  # id --owner pid [--account acct]
    local id="${1:-}" owner="" acct="" link; shift || true
    while [ $# -gt 0 ]; do case "$1" in
        --owner) owner="${2:-}"; shift 2 ;; --account) acct="${2:-}"; shift 2 ;;
        *) echo "init: unknown argument $1" >&2; return 2 ;; esac; done
    [ -n "$id" ] && [ -n "$owner" ] || { echo "usage: cc-account-store.sh init <id> --owner <pid> [--account <acct>]" >&2; return 2; }
    mkdir -p "$STATE" && chmod 700 "$STATE"
    cmd_prune >/dev/null 2>&1
    link="$STATE/sess-$id"
    sidecar_put "$id" owner "$owner" ownerStart "$(ticks "$owner")" account "" target "$MIRROR"
    [ -L "$link" ] || retarget "$link" "$MIRROR"   # nobody reads a brand-new link yet: no lock needed
    if [ -n "$acct" ]; then pin_link "$link" "$id" "$acct" >&2 || return $?; fi
    echo "$link"
}
cmd_pin() {
    local link="${AFLEET_ACCOUNT_STORE:-}" id
    [ -n "${1:-}" ] || { echo "usage: swap <account>" >&2; return 2; }
    if [ -z "$link" ] || [ ! -L "$link" ]; then
        echo "swap: this session has no per-session account store (not started by af --hotswap) — /exit, then in this terminal: swap $1" >&2; return 3
    fi
    # CC honours the link only if it received it as CLAUDE_SECURESTORAGE_CONFIG_DIR at launch; otherwise a retarget
    # would change nothing for this session while reporting success.
    if [ "${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}" != "$link" ]; then
        echo "swap: this session's store ($link) is not active in Claude Code (CLAUDE_SECURESTORAGE_CONFIG_DIR=${CLAUDE_SECURESTORAGE_CONFIG_DIR:-unset}) — /exit, then in this terminal: swap $1" >&2; return 3
    fi
    id=$(basename "$link"); pin_link "$link" "${id#sess-}" "$1"
}
cmd_pin_pid() {  # pid acct — ANOTHER session (night supervisor): its own environ names the store; same lock-safe pin_link
    local pid="${1:-}" acct="${2:-}" a0="" link sec own p
    [[ "$pid" =~ ^[0-9]+$ ]] && [ -n "$acct" ] || { echo "usage: cc-account-store.sh pin-pid <pid> <acct>" >&2; return 2; }
    { IFS= read -r -d '' a0 < "/proc/$pid/cmdline"; } 2>/dev/null
    case "${a0##*/}" in claude | claude.exe) ;; *) echo "swap: pid $pid is not a live Claude Code session" >&2; return 2 ;; esac
    link=$(envof "$pid" AFLEET_ACCOUNT_STORE); sec=$(envof "$pid" CLAUDE_SECURESTORAGE_CONFIG_DIR); p=$(envof "$pid" PWD); WHO="session $pid (${p##*/})"
    [ -n "$link$sec" ] || { echo "swap: $WHO is not hot-swappable (not started by af --hotswap) — restart it onto $acct: remote-session.sh ${p##*/} relaunch --account $acct [--caretaker <pid>] (care shift or the user's explicit order only)" >&2; return 3; }
    [ "$link" = "$sec" ] && [[ "${link##*/}" == sess-* ]] && [ -L "$link" ] && [ "$(dirname "$link")" -ef "$STATE" ] && [ -f "$link.json" ] || {
        echo "swap: $WHO: AFLEET_ACCOUNT_STORE (${link:-unset}) and CLAUDE_SECURESTORAGE_CONFIG_DIR (${sec:-unset}) do not name one fleet store link — not touching it" >&2; return 3; }
    own=$(sidecar_get "${link##*/sess-}" owner); p=$pid   # the store's owner (af's shell) must be this claude or above it
    while [ "${p:-0}" -gt 1 ] && [ "$p" != "$own" ]; do p=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | awk '{print $2}'); done
    [ "$p" = "$own" ] && alive "$own" "$(sidecar_get "${link##*/sess-}" ownerStart)" || {
        echo "swap: $WHO: its store's recorded owner (pid ${own:-none}) is not this process or a live ancestor — stale or borrowed environment, not touching it" >&2; return 5; }
    pin_link "$link" "${link##*/sess-}" "$acct"
}
cmd_unpin_all() {  # acct [--ids] — sessions pinned to <acct> join the default lineage; --ids prints their ids
    local ids_only="" sc id link target n=0 rc=0 moved=""
    [ "${2:-}" = --ids ] && ids_only=1
    [ -f "$DATA/sequence.json" ] || return 0   # no cswap registry at all: nothing can be pinned
    resolve_account "${1:-}"
    [ -n "$R_NUM" ] || { echo "swap: no claude-swap account '${1:-}'" >&2; return 2; }
    check_default || return 4
    [ "$R_NUM" = "$R_DEFAULT" ] && { echo "swap: $R_ALIAS is the default already — nothing pinned to move" >&2; return 0; }
    target=$(profile_of "$R_DIR")
    for sc in "$STATE"/sess-*.json; do
        [ -f "$sc" ] || continue
        id=$(basename "$sc" .json); id="${id#sess-}"; link="$STATE/sess-$id"
        [ -L "$link" ] && [ "$(readlink -f "$link")" = "$(readlink -f "$target")" ] || continue
        if move_session "$link" "$MIRROR" "$id"; then n=$((n + 1)); moved="${moved:+$moved }$id"; sidecar_put "$id" account "" target "$MIRROR"; else rc=$?; fi
    done
    if [ -n "$ids_only" ]; then echo "$moved"; echo "swap: moved $n session(s) off $R_ALIAS onto the default lineage" >&2
    else echo "swap: moved $n session(s) off $R_ALIAS onto the default lineage"; fi
    return "$rc"
}
cmd_repin() {  # acct id... — put sessions back on <acct>'s profile (a switch that failed after unpin-all)
    local acct="${1:-}" id link target rc=0; shift || true
    resolve_account "$acct"
    [ -n "$R_NUM" ] || { echo "swap: no claude-swap account '$acct'" >&2; return 2; }
    check_default || return 4
    [ "$R_NUM" != "$R_DEFAULT" ] || { echo "swap: $R_ALIAS is the default; nothing to re-pin" >&2; return 0; }
    target=$(profile_of "$R_DIR")
    for id in "$@"; do
        link="$STATE/sess-$id"; [ -L "$link" ] || continue
        if move_session "$link" "$target" "$id"; then sidecar_put "$id" account "$R_ALIAS" target "$target"; else rc=$?; fi
    done
    return "$rc"
}
cmd_pinned() {  # "<id> <alias>" for every session whose link points at a profile; --long adds the owner's cwd
    local sc id link dir long="${1:-}" cwd
    for sc in "$STATE"/sess-*.json; do
        [ -f "$sc" ] || continue
        id=$(basename "$sc" .json); id="${id#sess-}"; link="$STATE/sess-$id"
        [ -L "$link" ] && is_profile "$link" || continue
        dir=$(basename "$(readlink -f "$link")"); resolve_account "${dir%%-*}"
        if [ "$long" = --long ]; then
            cwd=$(readlink "/proc/$(sidecar_get "$id" owner)/cwd" 2>/dev/null)
            echo "$id ${R_ALIAS:-$dir} ${cwd:-?}"
        else
            echo "$id ${R_ALIAS:-$dir}"
        fi
    done
    return 0
}
# A `cswap run` claude (an `af --account` one too before CFG-1635, 2026-12-21) has the account's PROFILE DIR as its
# CLAUDE_CONFIG_DIR — the lineage itself, which no store link can fold (2026-11-11: a session lost its login 5 min after
# `swap global` copied its refresh generation into the mirror). cswap-fleet.sh refuses a switch while one lives. CC_STORE_PROC is a TEST seam only.
cmd_holders() {  # <acct> | --any — "<pid> <slot> <cwd>" per live claude on <acct>'s profile dir / on any profile dir
    local scope; [ -f "$DATA/sequence.json" ] || return 0   # no cswap registry: nothing can be held
    if [ "${1:-}" = --any ]; then scope=(--under "$DATA/sessions")
    else resolve_account "${1:-}"; [ -n "$R_NUM" ] || { echo "swap: no claude-swap account '${1:-}'" >&2; return 2; }; scope=(--dir "$(profile_of "$R_DIR")"); fi
    [ -n "${CC_STORE_PROC:-}" ] && echo "holders: scanning CC_STORE_PROC=$CC_STORE_PROC instead of /proc — a test seam; never set it in production" >&2
    python3 "$HERE/cc-account-holders.py" --proc "${CC_STORE_PROC:-/proc}" --state "$STATE" "${scope[@]}"
}
cmd_prune() {  # drop sessions whose owner is gone: link, sidecar, leases; and links without a sidecar
    local sc id owner start link
    for sc in "$STATE"/sess-*.json; do
        [ -f "$sc" ] || continue
        id=$(basename "$sc" .json); id="${id#sess-}"
        owner=$(sidecar_get "$id" owner); start=$(sidecar_get "$id" ownerStart)
        alive "$owner" "$start" && continue
        cmd_release "$id" --force
    done
    for link in "$STATE"/sess-*; do
        [ -L "$link" ] && [ ! -f "$link.json" ] && rm -f "$link"
    done
    return 0
}
# Deleting the link under a running Claude Code logs it out (ENOENT) and CC's mkdir(_S()) then recreates
# the path as a stray real dir — so release refuses while the owner lives, unless the caller IS the owner
# (af's post_session_cleanup, after Claude Code exited) or forces it.
cmd_release() {  # id [--force]
    local id="${1:-}" owner start
    [ -n "$id" ] || { echo "usage: cc-account-store.sh release <id> [--force]" >&2; return 2; }
    owner=$(sidecar_get "$id" owner); start=$(sidecar_get "$id" ownerStart)
    if [ "${2:-}" != --force ] && alive "$owner" "$start" && [ "$PPID" != "$owner" ]; then
        echo "release: session $id is still running (owner pid $owner) — releasing now would log it out; --force to override" >&2
        return 8
    fi
    rm -f "$STATE/sess-$id" "$STATE/sess-$id.json"
    lease_drop_all "$id"
}
cmd_status() {
    local link="${AFLEET_ACCOUNT_STORE:-}" target dir
    resolve_account ""
    if [ -n "$R_REG" ] && default_drifted; then
        echo "WARNING: the mirror's login identity (.claude.json, slot '${R_DEFAULT:-none}') and claude-swap's registry (active slot '$R_REG') disagree — a /login or a startup profile populate in a pinned session rewrote the shared identity file. Repair: /login as the default account in a session on the default lineage, then 'cswap add --slot $R_REG'. Until then every swap/switch refuses." >&2
    fi
    [ -n "$R_DEFAULT" ] && resolve_account "$R_DEFAULT"
    if [ -z "$link" ] || [ ! -L "$link" ]; then echo "account: ${R_ALIAS:-?} (plain session, default lineage)"; return 0; fi
    target=$(readlink -f "$link")
    if [ "$target" = "$MIRROR" ]; then echo "account: ${R_ALIAS:-?} (default lineage — follows 'swap global')"; return 0; fi
    dir=$(basename "$target"); resolve_account "${dir%%-*}"
    echo "account: ${R_ALIAS:-$dir} (pinned — 'swap global' leaves this session alone)"
}
cmd_resolve() {
    resolve_account "${1:-}"
    echo "num=$R_NUM email=$R_EMAIL alias=$R_ALIAS dir=$R_DIR default=$R_DEFAULT registry=$R_REG"
}

case "${1:-}" in
    init) shift; cmd_init "$@" ;;
    pin) cmd_pin "${2:-}" ;;
    pin-pid) cmd_pin_pid "${2:-}" "${3:-}" ;;
    unpin-all) cmd_unpin_all "${2:-}" "${3:-}" ;;
    repin) shift; cmd_repin "$@" ;;
    pinned) cmd_pinned "${2:-}" ;;
    holders) cmd_holders "${2:-}" ;;
    prune) cmd_prune ;;
    release) cmd_release "${2:-}" "${3:-}" ;;
    status) cmd_status ;;
    resolve) cmd_resolve "${2:-}" ;;
    *) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
