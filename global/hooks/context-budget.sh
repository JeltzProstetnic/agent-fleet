#!/usr/bin/env bash
# UserPromptSubmit hook: inject context budget, checkpoint nudge, mobile data,
# and GPI completion notifications.
# Reads ~/.claude/.context-budget.json (written by statusline.sh every turn)
# Reads ~/.claude/.gpi-completed.json (written by gpi done / statusline log detection)
# Outputs plain text lines for injection (UserPromptSubmit uses stdout, not JSON)
# CFG-1242 S2: reads AFOS's automatic-cls flag for this session (lib-autocls.sh) — AUTO_CLS_DUE / AUTO_CLS_POSTPONED
# CFG-1459: the budget line carries the local time HH:MM after the context figures
# (CFG-1438's AFOS hold segment went with the "print it first" send-back it announced — CFG-1503, 2026-12-13.)

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
# _python3 (lib-portable, CFG-1087): on native Windows a bare python3 can be the Store stub. Fallback without the lib.
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
source "$(dirname "${BASH_SOURCE[0]}")/lib-hook-stdin.sh" 2>/dev/null || true  # hook_prompt_user_text

OUTPUT=""

# Read ALL of stdin ONCE, up front — the sidecar lookup needs session_id and
# the trigger detection below needs message. `read` fails on input without a
# trailing newline, so use IFS + -d '' to grab everything or fall back silently.
_hook_input=""
IFS= read -r -t 2 -d '' _hook_input 2>/dev/null || true
_session_id=$(printf '%s' "$_hook_input" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('session_id',''))" 2>/dev/null) || true

# Context budget from this session's statusline sidecar.
# Keyed by session id (CFG-458) — a shared sidecar is last-writer-wins across
# concurrent sessions, which silently injected another session's numbers.
# If this session has no sidecar yet, stay silent rather than guess.
SIDECAR="${CONTEXT_BUDGET_PATH:-}"
if [[ -z "$SIDECAR" && -n "$_session_id" ]]; then
    SIDECAR="${CONTEXT_BUDGET_DIR:-$HOME/.claude}/.context-budget-${_session_id}.json"
fi
if [[ -n "$SIDECAR" && -f "$SIDECAR" ]]; then
    read -r PCT USED_K SIZE_K 2>/dev/null <<< "$(_python3 -I -c "
import json, sys
try:
    d = json.load(open('$SIDECAR'))
    print(d['pct'], d['used_k'], d['size'] // 1000)
except Exception:
    sys.exit(1)
" 2>/dev/null)" || true
    if [[ -n "$PCT" ]]; then
        # CFG-1400: the measured AFK/DND state, so a peer's "the user is away" never stands unchecked
        _afk=off; [[ -f "$HOME/.afd-afk" ]] && _afk=on
        _dnd=off; [[ -f "$HOME/.afd-dnd" ]] && _dnd=on
        # CFG-1459: the local time, so a session reads the clock instead of guessing it (pure bash; CONTEXT_BUDGET_NOW = an
        # epoch, for tests)
        printf -v _hhmm '%(%H:%M)T' "${CONTEXT_BUDGET_NOW:--1}" 2>/dev/null || _hhmm=$(date +%H:%M 2>/dev/null)   # bash < 4.2
        OUTPUT="CONTEXT_BUDGET: ${PCT}% used (${USED_K}k/${SIZE_K}k)${_hhmm:+ | $_hhmm} | AFK: ${_afk}, DND: ${_dnd}"
    fi
fi
# One-shot nudges, banded like the statusline CRI (CFG-1242, the owner's Q-1242-HOOK "50 / 60 / 80"):
# CLS_DUE once at 50 % — not for a session under an active care shift, whose caretaker gave it its own limit
# (Q-1242-CARENUM) — and CHECKPOINT_NEEDED once at 60 % and once more at 80 % (one line when a turn jumps both).
# Markers per session (base + .cls50/.ckpt60/.ckpt80; CHECKPOINT_MARKER overrides the base); all reset below 50 %
# (compaction keeps the session id).
ONESHOT_BASE="${CHECKPOINT_MARKER:-$HOME/.claude/.ctx-oneshot-${_session_id:-nosid}}"
_CARE_T="" _CARE_PROJECT=""
_under_care() {   # pure bash: the care state file is "<state> <epoch> <owner> <project> <sid> <threshold> [scope…]"
    local f="${CARE_FILE:-$HOME/.afd-care}" s e o p sid t scope label
    [[ -f "$f" ]] || return 1
    read -r s e o p sid t scope < "$f" 2>/dev/null || [[ -n "$s" ]] || return 1
    [[ "$s" == active ]] || return 1
    [[ -n "$_session_id" && "$sid" == "$_session_id" ]] && return 1   # the caretaker itself
    _CARE_T="$t" _CARE_PROJECT="$p"                                     # CFG-1638: for the CARETAKER_LIMIT line
    [[ -z "$scope" ]] && return 0                                       # no scope = every live session
    label="${CLAUDE_PROJECT_DIR:-$PWD}"; label="${label%/}"; label="${label##*/}"
    [[ " $scope " == *" $label "* ]]
}
_uc=0; [[ -n "$PCT" ]] && _under_care && _uc=1
# CFG-1257: a LOOPING session (lib-loop.sh, state ~/.afd-loop.d/<claude pid>) gets LOOP_CLS_DUE once per round at
# its own threshold instead of CLS_DUE — or LOOP_END when its restart count or the account's tokens are used up;
# under an active care shift the caretaker gives the limit (no LOOP_CLS_DUE). No loop state: pure bash, nothing said.
_LOOPING=0
if [[ -n "$PCT" ]] && source "$(dirname "${BASH_SOURCE[0]}")/lib-loop.sh" 2>/dev/null && declare -F loop_ctx_check >/dev/null; then
    loop_ctx_check "$_session_id" "$PCT" "$_uc"; _LOOPING="${LOOP_LOOPING:-0}"
    [[ -n "${LOOP_CTX_LINE:-}" ]] && OUTPUT="${OUTPUT:+$OUTPUT | }$LOOP_CTX_LINE"
fi
# CFG-1638: under an active care shift the caretaker briefs nobody — this hook gives the session its limit (Q-1242-CARENUM:
# care "lets the session under care know … what the limit is"), once per session id at the care threshold: finish, push the
# handover, go idle; the caretaker's watch restarts it by cls after CARE_RESTART_IDLE_MIN idle minutes, or at its next idle
# moment after `afx care ask restart`. A new session id (after the cls) starts clean.
if (( _uc )) && [[ "$_CARE_T" =~ ^[0-9]+$ && "$PCT" -ge "$_CARE_T" && ! -f "$ONESHOT_BASE.carelimit" ]]; then
    OUTPUT="${OUTPUT:+$OUTPUT | }CARETAKER_LIMIT: context at ${PCT}% — the care threshold is ${_CARE_T} %: finish the step in flight, commit and push your handover, then run \`afx care ask restart\` and go idle — the caretaker's (${_CARE_PROJECT}) watch restarts you by cls at your next idle moment, or after ${CARE_RESTART_IDLE_MIN:-15} idle minutes if you never ask"
    touch "$ONESHOT_BASE.carelimit"
fi
# CFG-1242 S2: AFOS's automatic cls reaches the session through its own hooks (lib-autocls.sh, flag ~/.afd-autocls.d/<claude
# pid>): a due flag → AUTO_CLS_DUE once (the model runs the full cls itself), a postponed one → AUTO_CLS_POSTPONED and the
# turn stamped, a woken one → running. AFOS types nothing (the typing gate takes no advance consent). No flag: pure bash.
if source "$(dirname "${BASH_SOURCE[0]}")/lib-autocls.sh" 2>/dev/null && declare -F autocls_prompt_check >/dev/null; then
    autocls_prompt_check "$_session_id"
    [[ -n "${AUTOCLS_LINE:-}" ]] && OUTPUT="${OUTPUT:+$OUTPUT | }$AUTOCLS_LINE"
fi
if [[ -n "$PCT" ]]; then
    if [[ "$PCT" -ge 50 ]]; then
        if [[ ! -f "$ONESHOT_BASE.cls50" ]] && (( ! _uc )) && (( ! _LOOPING )); then
            OUTPUT="${OUTPUT:+$OUTPUT | }CLS_DUE: context at ${PCT}%, tell the user once, at your next natural stop, that cls is due"
            touch "$ONESHOT_BASE.cls50"
            # once per session: sweep other sessions' markers older than 7 days
            [[ -z "${CHECKPOINT_MARKER:-}" ]] && find "$HOME/.claude" -maxdepth 1 -name '.ctx-oneshot-*' -mtime +7 -delete 2>/dev/null
        fi
        _ckpt=""
        if [[ "$PCT" -ge 60 && ! -f "$ONESHOT_BASE.ckpt60" ]]; then _ckpt=1; touch "$ONESHOT_BASE.ckpt60"; fi
        if [[ "$PCT" -ge 80 && ! -f "$ONESHOT_BASE.ckpt80" ]]; then _ckpt=1; touch "$ONESHOT_BASE.ckpt80"; fi
        [[ -n "$_ckpt" ]] && OUTPUT="${OUTPUT:+$OUTPUT | }CHECKPOINT_NEEDED: context at ${PCT}%, update session-context.md"
    else
        rm -f "$ONESHOT_BASE.cls50" "$ONESHOT_BASE.ckpt60" "$ONESHOT_BASE.ckpt80" "$ONESHOT_BASE.carelimit"
    fi
fi

# Mid-session mobile branch check (timer-gated, default 10 min)
MOBILE_REPO="${MOBILE_REPO:-$HOME/agent-fleet-mobile}"
MOBILE_CHECK_MARKER="${MOBILE_CHECK_MARKER:-$HOME/.claude/.mobile-last-check}"
MOBILE_CHECK_INTERVAL="${MOBILE_CHECK_INTERVAL:-600}"  # seconds
if [[ -d "$MOBILE_REPO/.git" ]]; then
    _do_mobile_check=false
    if [[ ! -f "$MOBILE_CHECK_MARKER" ]]; then
        _do_mobile_check=true
    elif [[ "$MOBILE_CHECK_INTERVAL" -eq 0 ]]; then
        _do_mobile_check=true
    else
        _marker_age=$(( $(date +%s) - $(_stat_mtime "$MOBILE_CHECK_MARKER" 2>/dev/null || echo 0) ))
        [[ "$_marker_age" -ge "$MOBILE_CHECK_INTERVAL" ]] && _do_mobile_check=true
    fi
    if [[ "$_do_mobile_check" == "true" ]]; then
        touch "$MOBILE_CHECK_MARKER"
        # Check for unmerged claude/* branches (local only — no network fetch mid-session)
        _claude_branches=$(git -C "$MOBILE_REPO" branch --list 'claude/*' 2>/dev/null | wc -l)
        if [[ "$_claude_branches" -gt 0 ]]; then
            OUTPUT="${OUTPUT:+$OUTPUT | }MOBILE_DATA: ${_claude_branches} unmerged claude/* branch(es) in agent-fleet-mobile. Run mobile-collect or start new session to ingest."
        fi
    fi
fi

# GPI completion notifications — one-shot, consumed after reading
GPI_COMPLETED="${GPI_COMPLETED_PATH:-$HOME/.claude/.gpi-completed.json}"
if [[ -f "$GPI_COMPLETED" ]]; then
    GPI_NOTIF=$(_python3 -I -c "
import json, sys, os
try:
    d = json.load(open('$GPI_COMPLETED'))
    if d:
        labels = [e.get('label', e.get('id', '?')) for e in d]
        print('GPI_COMPLETED: ' + ', '.join(labels) + ' finished')
        os.remove('$GPI_COMPLETED')
except Exception:
    pass
" 2>/dev/null) || true
    if [[ -n "$GPI_NOTIF" ]]; then
        OUTPUT="${OUTPUT:+$OUTPUT | }$GPI_NOTIF"
    fi
fi

# LRN skill trigger detection — safety net for skill invocation
# Live-issue capture trigger detection (CFG-389) — injects LIVE_ISSUE_DETECTED
#   when user reports a real-time failure; agent loads knowledge/live-issue-capture.md.
# stdin was consumed at the top of this script — reuse the captured payload.
if [[ -n "$_hook_input" ]]; then
    # CFG-911: subagent hand-backs, task notifications, cross-session messages and scheduled
    # fires run UserPromptSubmit too; their text is a report or a task, never the user's. The
    # detectors read only the user's own words: typed text, or the Telegram lines of a CFG-777
    # idle wake. A partial deploy keeps what it can: an older lib-hook-stdin.sh still drops
    # framed turns (prompt_user_text); without the lib every prompt is read, as before CFG-911.
    if declare -F hook_prompt_user_text >/dev/null; then
        _user_msg=$(hook_prompt_user_text "$_hook_input")
    else
        _user_msg=$(printf '%s' "$_hook_input" | _python3 -I -c "import sys,json; d=json.load(sys.stdin); print(d.get('prompt') or d.get('message',''))" 2>/dev/null) || true  # CC sends .prompt
        if declare -F prompt_user_text >/dev/null; then
            _user_msg=$(prompt_user_text "$_user_msg")
        fi
    fi
    if [[ "$_user_msg" =~ (^|[[:space:]])(lrn|LRN)($|[[:space:]]) ]]; then
        OUTPUT="${OUTPUT:+$OUTPUT | }LRN_TRIGGERED: Invoke the lrn skill via Skill tool. Load SKILL.md + references/known-faulty-patterns.md before responding."
    fi
    # Live-issue trigger phrases — present-tense failure reports
    # `bug`, `no media`, `broke it`, `broken again` need [^a-z] word boundaries to avoid false matches in "debug", "no medians", etc.
    # AGAIN (all-caps) checked separately on original-case message — the lowercase "again" is too common to trigger on.
    _lc_msg=$(printf '%s' "$_user_msg" | tr '[:upper:]' '[:lower:]')
    _lc_msg_padded=" ${_lc_msg} "
    _live_re='([^a-z]bug[^a-z]|[^a-z]no media[^a-z]|[^a-z]broke it[^a-z]|[^a-z]broken again[^a-z]|invisible media|keeps showing no media|is stuck|got stuck|is hanging|is hung|wont respond|won'"'"'t respond|isnt responding|isn'"'"'t responding|cant dismiss|can'"'"'t dismiss|cant close|can'"'"'t close|failed to load|fails to load|wont load|won'"'"'t load|just crashed|popup error|error popup)'
    if [[ "$_lc_msg_padded" =~ $_live_re ]] || [[ "$_user_msg" =~ (^|[^A-Z])AGAIN([^A-Z]|$) ]]; then
        OUTPUT="${OUTPUT:+$OUTPUT | }LIVE_ISSUE_DETECTED: user reports a real-time failure. Capture live state synchronously (ps/logs/curl/pid files — whatever applies) in this same turn, then delegate deep investigation to a subagent with captured state in the prompt. Load knowledge/live-issue-capture.md for the protocol. Do NOT defer with 'capture if it recurs'."
    fi
fi

[[ -n "$OUTPUT" ]] && echo "$OUTPUT"
exit 0
