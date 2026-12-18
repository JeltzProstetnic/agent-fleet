#!/usr/bin/env bash
# SessionStart hook: check for config sync failures, symlink health, and inbox tasks.
# Outputs JSON with additionalContext so Claude sees the warning in context (invisible to user).
# Every invocation also appends a START record (before any check module runs)
# and a DONE record (payload chars + sha256) to ~/.claude/logs/session-start.log
# — see the GH#12 blocks below.
#
# Check modules live in checks/ subdirectory and are sourced in filename order
# (01-sync-state.sh through 20-user-needs.sh) — adding a file there registers it.
# Each module reads/modifies the shared variables below.

# Source portable wrappers (provides _readlink_f for macOS compat, _python3 / _link_file for native Windows)
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
# Fallbacks when lib-portable.sh is absent (deployed hooks always carry it): plain python3, plain ln -s.
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
type _fleet_python >/dev/null 2>&1 || _fleet_python() { command -v python3 >/dev/null 2>&1 && echo python3; }
type _have_python3 >/dev/null 2>&1 || _have_python3() { command -v python3 >/dev/null 2>&1; }
type _link_file >/dev/null 2>&1 || _link_file() { ln -s "$1" "$2"; }

# Config repo detection — canonical source in lib-detect-repo.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null || true

# CC session id from hook stdin (CFG-452) — binds lock ownership to this session
source "$(dirname "${BASH_SOURCE[0]}")/lib-hook-stdin.sh" 2>/dev/null || true

# ── Shared state (used by all check modules) ──
CONFIG_REPO="$(_detect_config_repo)"
FAIL_MARKER="$CONFIG_REPO/.sync-failed"
WARNINGS=""
INBOX_MSG=""
# This project's capped inbox block (checks/03b-inbox-typing.sh, CFG-1091 D6). Its own
# variable so the assembly below can place it right after identity, ahead of the
# unbounded WARNING field — the kept 80 % head then always carries it.
INBOX_DELIVERY=""
# Identity fields a session cannot start without (HOSTNAME/TIME/PERSONA/
# SESSION_CONTEXT/HANDOFF/PENDING_FILES, written by checks/06a-session-state.sh).
# Kept in a DEDICATED variable so the payload can lead with them — see the
# assembly comment below for why ordering is load-bearing.
IDENTITY_MSG=""

DEFAULT_BRANCH=$(git -C "$CONFIG_REPO" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||')
[ -z "$DEFAULT_BRANCH" ] && DEFAULT_BRANCH="main"

CC_MIRROR_DIR="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}"
SETTINGS_FILE="$CC_MIRROR_DIR/config/settings.json"
PROJECT_DIR="$(pwd)"
PROJECT_ROOT="$(git -C "$CONFIG_REPO" rev-parse --show-toplevel 2>/dev/null || echo "$CONFIG_REPO")"

# ── CC session id (CFG-452) ──
# Read the session_id from this hook's stdin JSON and export it so the lock
# check (checks/07c-session-lock.sh) can bind the lock to a unique CC session,
# closing the F1 env-inheritance spoof. Empty on any failure → legacy behaviour.
# TTY-guarded + 2s-bounded read (see lib-hook-stdin.sh) — cannot hang startup.
CC_SESSION_ID=""
if command -v read_cc_session_id >/dev/null 2>&1; then
    CC_SESSION_ID="$(read_cc_session_id)"
fi
export CC_SESSION_ID

# ── Per-invocation log: START record (agent-fleet GH#12) ──
# Six sessions started with NONE of this payload reaching the model while a manual re-run
# of the hook was healthy, and nothing could tell "hook never invoked" from "invoked, output
# discarded". Two records per run, OUTSIDE the repo, sharing the pid:
#   START — written HERE, before any check module is sourced;
#   DONE  — written after the payload is emitted (end of file), with its size and hash.
# Reading it:  no record at all → the hook was never invoked (or could not write the log);
#   START without DONE → invoked, then killed or hung before emitting (a Claude Code hook
#   timeout, a stalled module) — the payload never left the hook;
#   START + DONE for a session that received nothing → emitted, and delivery dropped it.
# Never affects the output: every step is guarded, exit stays 0. Path override for tests.
_SS_LOG="${CONFIG_CHECK_LOG:-$HOME/.claude/logs/session-start.log}"
{
    mkdir -p "$(dirname "$_SS_LOG")"
    printf '%s start session=%s cwd=%s pid=%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CC_SESSION_ID:--}" "$PROJECT_DIR" "$$" >> "$_SS_LOG"
} 2>/dev/null || true

# ── Resolve checks directory ──
_HOOK_DIR="$(cd "$(dirname "$(_readlink_f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")" && pwd)"
_CHECKS_DIR="${CONFIG_CHECK_DIR:-${_HOOK_DIR}/checks}"

# ── First-run mode: suppress non-critical checks when .setup-pending exists ──
# First-run mode suppresses 21 of 23 checks, and NOTHING used to remove the
# marker — deleting it existed only as prose in first-run-refinement.md, so a
# machine stayed suppressed from install onwards and "everything was skipped"
# looked exactly like "nothing to report" (agent-fleet GH#6 defect 2; the same
# silent-empty signature as CFG-503 / CFG-527 / CFG-530).
#
# The marker now has a definite lifetime of exactly ONE session: the first
# startup arms a `.seen` sibling and runs suppressed, so first-run refinement
# gets its full session; the next startup finds the sibling and clears both.
# The asymmetry justifies erring toward clearing — one session too early costs
# a re-run of refinement, never clearing costs every check, forever.
FIRST_RUN_MODE=0
_SETUP_MARKER=""
if [ -f "$PROJECT_ROOT/.setup-pending" ]; then
    _SETUP_MARKER="$PROJECT_ROOT/.setup-pending"
elif [ -f "$CONFIG_REPO/.setup-pending" ]; then
    _SETUP_MARKER="$CONFIG_REPO/.setup-pending"
fi

if [ -n "$_SETUP_MARKER" ]; then
    if [ -f "$_SETUP_MARKER.seen" ]; then
        rm -f "$_SETUP_MARKER" "$_SETUP_MARKER.seen" 2>/dev/null || true
        INBOX_MSG="${INBOX_MSG:+$INBOX_MSG | }[INFO] First-run mode complete — .setup-pending cleared, all checks re-armed."
    else
        FIRST_RUN_MODE=1
        : > "$_SETUP_MARKER.seen" 2>/dev/null || true
        INBOX_MSG="${INBOX_MSG:+$INBOX_MSG | }[INFO] First-run mode — skipping non-essential checks (.setup-pending detected). This is the ONLY suppressed session; the marker clears at the next startup."
    fi
else
    # Marker removed by hand — do not leave the sibling behind to confuse the next run.
    rm -f "$PROJECT_ROOT/.setup-pending.seen" "$CONFIG_REPO/.setup-pending.seen" 2>/dev/null || true
fi

# ── Source and execute check modules (alphabetical order) ──
if [ -d "$_CHECKS_DIR" ]; then
    for _check_file in "$_CHECKS_DIR"/*.sh; do
        [ -f "$_check_file" ] || continue
        # In first-run mode, only load critical checks
        if [ "$FIRST_RUN_MODE" -eq 1 ]; then
            _check_basename="$(basename "$_check_file")"
            case "$_check_basename" in
                01-sync-state.sh|04-auto-fix.sh|06a-session-state.sh) ;;
                *) continue ;;
            esac
        fi
        source "$_check_file" 2>/dev/null || true
    done
fi

# ── Lean profile (CFG-1534): a local-model session gets only its own project's fields ──
# AFLEET_LOCAL_PROFILE=lean drops fleet warnings and other projects' lines from WARNINGS and
# INBOX_MSG (allow list in lib-lean-profile.sh). Without the profile nothing is touched.
if [ "${AFLEET_LOCAL_PROFILE:-}" = lean ]; then
    source "$_HOOK_DIR/lib-lean-profile.sh" 2>/dev/null && lean_profile_apply
fi

# ── Output JSON ──
# Assembly order is LOAD-BEARING (2026-09-17 spill incident): Claude Code saves a
# SessionStart additionalContext over ~10K chars to a file and injects only a 2 KB
# HEAD preview (measured 2026-10-08, knowledge/hook-behavior.md). Our own cap keeps
# 80% head / 20% tail, so in both cases the HEAD is what survives, so the identity block leads: a session that loses
# warnings can still read the spilled file, but a session that does not know what
# machine it is on cannot start correctly. Identity first, then this project's capped
# inbox block (CFG-1091 D6 — it is bounded, WARNING is not, so bounded-first keeps
# both in the head), then warnings and the rest of the inbox channel.
SYSTEM_MSG=""
if [ -n "$IDENTITY_MSG" ]; then
    SYSTEM_MSG="$(printf '%s' "$IDENTITY_MSG" | tr '\n' ' ')"
elif ! printf '%s' "$INBOX_MSG" | grep -q "HOSTNAME:"; then
    # 06a always emits HOSTNAME (with an "unknown" fallback), so identity being
    # absent from BOTH channels means 06a failed to run or a version skew between
    # config-check.sh and checks/ ate its output. Say so loudly — a silently
    # missing identity block is this file's signature failure (CFG-503/527/530).
    SYSTEM_MSG="IDENTITY_MISSING: the session-state check (checks/06a-session-state.sh) emitted no identity fields — module failure or config-check.sh/checks version skew. Determine machine identity manually (CLAUDE.md identity table + ~/.claude/machines/) and report this to the user."
fi
if [ -n "$INBOX_DELIVERY" ]; then
    SYSTEM_MSG="${SYSTEM_MSG:+$SYSTEM_MSG | }$(printf '%s' "$INBOX_DELIVERY" | tr '\n' ' ')"
fi
if [ -n "$WARNINGS" ]; then
    if [ "$FIRST_RUN_MODE" -eq 1 ]; then
        SYSTEM_MSG="${SYSTEM_MSG:+$SYSTEM_MSG | }$(printf '%s' "$WARNINGS" | tr '\n' ' ')"
    else
        SYSTEM_MSG="${SYSTEM_MSG:+$SYSTEM_MSG | }WARNING: $(printf '%s' "$WARNINGS" | tr '\n' ' ') Tell the user about this issue immediately before doing any other work."
    fi
fi
if [ -n "$INBOX_MSG" ]; then
    SYSTEM_MSG="${SYSTEM_MSG:+$SYSTEM_MSG | }$(printf '%s' "$INBOX_MSG" | tr '\n' ' ')"
fi

# ── Cap the payload (CFG-527, tightened after the 2026-09-17 spill) ──
# Three independent reasons, and all matter:
#  1. A single argv entry is capped at MAX_ARG_STRLEN = 32 pages = 131,072 bytes (NOT ARG_MAX,
#     which is ~2 MB and is not what bites). Passing the payload as argv past that returns E2BIG,
#     the encoder never runs, stdout is empty — and this script still exits 0. Silent, unlogged.
#     The encoder below now reads stdin, so that limit no longer applies; the cap is defence in depth.
#  2. Even when it fits, a 176 KB additionalContext is ~45k tokens injected into every session of
#     the affected project. Uncapped, fixing (1) alone trades a silent failure for a context bomb.
#  3. Claude Code SPILLS a SessionStart additionalContext over ~10,000 chars to a file, injecting
#     only a 2 KB head preview. Measured 2026-10-08 over 155 transcripts: inline max 9,823 chars,
#     spilled min 10,019 (knowledge/hook-behavior.md). The earlier 60,000 and 45,000 caps were
#     built on the changelog's "50K" and sat above it, so 35% of sessions got only the preview.
#     9,000 + the ~400-char marker stays under 9,500. Overridable via CONFIG_CHECK_MAX_CONTEXT.
# Truncation drops the MIDDLE: the identity block leads (see assembly above) so the kept head
# carries it, and the kept tail preserves the later checks' fields (PROJECT_KNOWLEDGE, services).
_MAX_CTX="${CONFIG_CHECK_MAX_CONTEXT:-9000}"
# Budget in BYTES as well as chars: whether CC counts bytes is undecidable from the data,
# and a CJK-heavy inbox item would triple the byte size (review 2026-10-08, fix A).
_bytes=0; [ -n "$SYSTEM_MSG" ] && _bytes=$(printf '%s' "$SYSTEM_MSG" | wc -c)
if [ "$_bytes" -gt "$_MAX_CTX" ]; then
    _total=${#SYSTEM_MSG}
    # Fix C: keep the whole payload recoverable — the spill left a file, so must we.
    _FULL="$(dirname "$_SS_LOG")/session-start-payload-$(basename "$PROJECT_DIR").txt"
    mkdir -p "$(dirname "$_FULL")" 2>/dev/null && printf '%s' "$SYSTEM_MSG" > "$_FULL" 2>/dev/null || _FULL="(could not write)"
    _budget=$(( _MAX_CTX * _total / _bytes ))
    _orig="$SYSTEM_MSG"
    for _try in 1 2 3; do
        # Fix B: 80/20 — the WARNING block follows identity and was lost under 60/40.
        _head=$(( _budget * 8 / 10 ))
        _tail=$(( _budget * 2 / 10 ))
        _dropped=$(( _total - _head - _tail ))
        _kept="${_orig:0:$_head}${_orig: -$_tail}"
        [ "$(printf '%s' "$_kept" | wc -c)" -le "$_MAX_CTX" ] && break
        _budget=$(( _budget * 9 / 10 ))
    done
    SYSTEM_MSG="${_orig:0:$_head} … [TRUNCATED: $_dropped of $_total chars dropped — payload exceeded $_MAX_CTX (CONFIG_CHECK_MAX_CONTEXT). full payload: $_FULL — read it for the dropped middle. Claude Code spills a SessionStart payload over ~10K chars to a disk file with only a 2 KB preview injected, so the cap must stay below that. Usual cause: many or long WARNING fields; this project's inbox block is capped (INBOX_ITEM_MAX, INBOX_BLOCK_MAX_ITEMS) and placed before WARNING, full items in cross-project/inbox/<project>.md; see CFG-515, CFG-527, CFG-617, CFG-1091] … ${_orig: -$_tail}"
fi

_EMIT="empty"
if [ -n "$SYSTEM_MSG" ]; then
    # Payload goes in on STDIN, never as argv. The Python branch is guarded by its own exit
    # status so a runtime failure falls through to node — `command -v` alone only proves the
    # binary exists, which is how the argv failure stayed invisible. The interpreter comes from
    # _python3 (lib-portable): on Git Bash a bare python3 can be the Microsoft Store stub, which
    # EXITS 0 with "Python was not found…" — that text would have become the hook's output.
    # CFG-530: the payload MUST be nested under hookSpecificOutput with an explicit
    # hookEventName. A TOP-LEVEL {"additionalContext": …} is accepted, logged as
    # hook_success, and then SILENTLY DISCARDED — measured against the real binary,
    # not inferred, and contrary to the published docs which present both forms as
    # valid. See setup/tests/test-hook-output-format.sh for the three-variant probe.
    _EMIT="none"
    if { _fleet_python >/dev/null 2>&1 &&
           printf '%s' "$SYSTEM_MSG" | _python3 -I -c \
             "import json,sys; print(json.dumps({'hookSpecificOutput': {'hookEventName': 'SessionStart', 'additionalContext': sys.stdin.read()}}))"; }; then
        _EMIT="${_FLEET_PYTHON:-python3}"; _EMIT="${_EMIT// /}"
    elif command -v node >/dev/null 2>&1; then
        printf '%s' "$SYSTEM_MSG" | node -e \
          "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>console.log(JSON.stringify({hookSpecificOutput:{hookEventName:'SessionStart',additionalContext:s}})))" \
          && _EMIT="node"
    fi
fi

# ── Per-invocation log: DONE record (agent-fleet GH#12) ──
# Pairs with the START record above (same pid). Compare chars/sha256 against what the
# session actually got to spot truncation. Bounded: trimmed to the last 500 lines once it
# passes 1000 (a per-process temp name, so two sessions trimming at once cannot clobber
# each other's copy).
{
    _hash=$(printf '%s' "$SYSTEM_MSG" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cksum; } | cut -d' ' -f1 | cut -c1-12)
    printf '%s done session=%s cwd=%s chars=%s sha256=%s emit=%s pid=%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CC_SESSION_ID:--}" "$PROJECT_DIR" "${#SYSTEM_MSG}" "${_hash:--}" "$_EMIT" "$$" >> "$_SS_LOG"
    if [ "$(wc -l < "$_SS_LOG" 2>/dev/null | tr -d ' ')" -gt 1000 ] 2>/dev/null; then
        tail -500 "$_SS_LOG" > "$_SS_LOG.tmp.$$" 2>/dev/null && mv -f "$_SS_LOG.tmp.$$" "$_SS_LOG"
        rm -f "$_SS_LOG.tmp.$$" 2>/dev/null
    fi
} 2>/dev/null || true

exit 0
