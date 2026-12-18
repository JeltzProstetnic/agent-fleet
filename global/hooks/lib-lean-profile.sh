#!/usr/bin/env bash
# lib-lean-profile.sh — the SessionStart payload filter for AFLEET_LOCAL_PROFILE=lean (CFG-1534).
# Sourced by config-check.sh; applied to the WARNINGS and INBOX_MSG channels after every check ran.
#
# A local-model session (afleet's `af <project> <lm-alias>`, the Z8's z8-session.sh) gets only its
# own project's fields. Fresh Qwen4 sessions on the Z8 spent their first turns on cfg's
# TEMPLATE_PUSH_FAILING (2026-12-14) — fleet warnings are none of a project session's business.
# IDENTITY_MSG and INBOX_DELIVERY are never filtered: by construction they hold only this
# session's identity, handoff, pending files and its own capped inbox block.
#
# Fields in a channel are joined by " | " (11/12/19 use ";"). A segment opens a new field when it
# starts with an uppercase letter or "[" (KEY:, "[WARN]", free-text warnings); any other segment
# ("file: …", "3d left …", a child project's name) continues the field before it and shares its
# fate. A field is kept only when its head is on the allow list below; everything else is dropped.
# Kept fields are re-joined with " | ".

# lean_keep_field <segment> — 0 when the field belongs to the session's own project.
lean_keep_field() {
    case "$1" in
        "INBOX TASKS for CHILD"*) return 1 ;;
        HOSTNAME:*|TIME:*|PERSONA:*|SESSION_CONTEXT:*|HANDOFF:*) return 0 ;;
        PENDING_FILES:*|ACT_PENDING:*|STALE_PENDING:*|UNTRACKED_PENDING:*|DANGLING_PENDING:*) return 0 ;;
        WORK_MALFORMED:*|WORK_DONE_CONFLICT:*|"INBOX TASKS for "*|PROJECT_KNOWLEDGE:*|UN_PRESENT:*) return 0 ;;
        SESSION_LOCKED*|SESSION_LOCK_*|SIBLING_SESSION:*) return 0 ;;
        "Previous session may have ended unexpectedly"*) return 0 ;;   # the own project's crash note (checks/02)
        AFK*|DND_*|CARE_*|LOOP_*|AUTO_CLS_*) return 0 ;;
    esac
    return 1
}

# lean_filter — stdin: one channel's text; stdout: its kept fields joined by " | ".
lean_filter() {
    local _seg _keep=1 _out=""
    while IFS= read -r _seg || [ -n "$_seg" ]; do
        [ -n "$_seg" ] || continue
        case "$_seg" in
            [A-Z]*|"["*) if lean_keep_field "$_seg"; then _keep=0; else _keep=1; fi ;;
        esac
        [ "$_keep" -eq 0 ] && _out="${_out:+$_out | }$_seg"
    done < <(tr '\n' ' ' | sed -E 's/ \| /\n/g; s/; ?([A-Z[])/\n\1/g')
    printf '%s' "$_out"
}

# lean_profile_apply — filter WARNINGS and INBOX_MSG in place when AFLEET_LOCAL_PROFILE=lean.
lean_profile_apply() {
    [ "${AFLEET_LOCAL_PROFILE:-}" = lean ] || return 0
    WARNINGS="$(printf '%s' "$WARNINGS" | lean_filter)"
    INBOX_MSG="$(printf '%s' "$INBOX_MSG" | lean_filter)"
}
