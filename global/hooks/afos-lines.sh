#!/usr/bin/env bash
# afos-lines.sh — UserPromptSubmit + PostToolUse hook: the chat lines the user sent from AFOS, delivered as DATA (CFG-1705 S2,
# the owner's Q-1705-REDESIGN). AFOS writes each line into this session's outbox ($AFD_MSG_DIR/.lines/<session id>/, the
# shape of the ask slot of CFG-1395); this hook — at a prompt, or at a busy session's next tool step — drains it in order,
# renames each file .delivered (the acknowledgement AFOS reads) and hands the lines to the model as additionalContext under
# `=== AFOS from <who> (send <id>) ===`, which global/CLAUDE.md names as the user's own words. Nothing is typed, nothing is
# read off the transcript to guess. Never while the session is at a question held for the user or at its own picker: the
# lines wait for the step after the answer (lib-afos-lines.sh). Registered through safe-run.sh in setup/config/settings.json.
# CRITICAL: it runs on EVERY prompt and tool step — the common case (no outbox) is a few pure-bash tests, nothing spawned.
# Hardening (risk review 2026-12-24): a SUBAGENT's call (payload with `agent_id`, the check of subagent-box.sh) is never a
# delivery — the owner's lines reach the main session only; the session id must be a plain token (^[A-Za-z0-9_-]{1,128}$)
# before it names a directory; the wake word (`afos`, AFOS_WAKE_WORD — the nudge's RS_NUDGE_WORD default) is explained to the model
# as no order, with the lines or alone at a held question; at an EMPTY outbox the word is a stray (a second wake for a line already
# drained, CFG-1765) and the prompt is BLOCKED — Claude Code erases it, no model turn, the one-line reason shows in the console alone.
# CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): AFOS no longer types the word —
# a FREE session gets his whole line typed as its prompt (remote-session-nudge.sh --line), so the outbox and this hook serve a
# session mid-turn (its next tool step) and a line parked while the box was not free; the word still comes from an older AFOS, a
# caretaker or a hand, and the rules above keep holding for it.
# Protocol: exit 0 with no output = nothing; exit 0 with the JSON envelope = the lines (and/or the wake note); exit 0 with
# {"decision":"block","reason":…} = the stray wake word; exit 1 with the reason on stderr = the outbox could not be read
# (safe-run.sh shows HOOK FAILED). Never exit 2.

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
case "$INPUT" in *'"agent_id"'*) exit 0 ;; esac   # a subagent's tool call: not this session's turn — nothing drained, nothing printed
SID=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"
[[ -n "$SID" ]] || exit 0
if [[ ! "$SID" =~ ^[A-Za-z0-9_-]{1,128}$ ]]; then
    echo "afos-lines: session_id '${SID:0:48}' is not a plain token (^[A-Za-z0-9_-]{1,128}\$) — no outbox is read for this payload" >&2
    exit 1
fi
WAKE=""
if [[ "$INPUT" =~ \"hook_event_name\"[[:space:]]*:[[:space:]]*\"UserPromptSubmit\" ]]; then
    WORD="${AFOS_WAKE_WORD:-afos}"; [[ "$WORD" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || WORD=afos
    [[ "$INPUT" =~ \"prompt\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" && "${BASH_REMATCH[1]}" == "$WORD" ]] && WAKE="$WORD"
fi
[[ -n "$WAKE" || -d "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.lines/$SID" ]] || exit 0   # the common case: no outbox, nothing to do
source "$(dirname "${BASH_SOURCE[0]}")/lib-afos-lines.sh" 2>/dev/null \
    || { echo "afos-lines: lib-afos-lines.sh is missing beside the hook — the outbox is not read" >&2; exit 1; }
declare -F afos_lines_drain >/dev/null || { echo "afos-lines: lib-afos-lines.sh has no afos_lines_drain — the outbox is not read" >&2; exit 1; }
AFOS_LINES_WAKE="$WAKE" afos_lines_drain "$SID" "$INPUT" && exit 0
exit 1
