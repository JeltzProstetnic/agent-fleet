#!/usr/bin/env bash
# inbox-watch.sh — UserPromptSubmit hook (CFG-775): name this project's open
# cross-project inbox items on EVERY turn until they are dispatched.
#
# Startup reads the inbox once. Items filed later were only noticed by chance:
# 2026-10-19 a session told to wait for another project missed two items for ~1.5 h
# while reporting "still waiting". This is enforcement of startup step 1, not a rule.
#
# Silent when the project has no open items. Otherwise, every turn:
#   INBOX_PENDING: N open item(s) for <project> (M new since last turn) — ...
# M = items whose line hash is not in this session's seen-set, a hook-only marker
# ${TMPDIR:-/tmp}/cc-inbox-seen-<session_id> that the model never reads.
# stdout of a UserPromptSubmit hook is added to the model's context.
#
# CFG-1816: the other thing that arrives for this project between turns — fleet-care's answer to this session's `afx fc`
# request (lib-fc-request.sh): `FC_ANSWER <id>: …` once, or `FC_UNREACHABLE <id>` once when none came in 15 min; and in
# fleet-care's own session (a cwd in its dir) the new requests, `FC_REQUEST <id> <project>: …`, once each. Without the lib,
# or without a request dir on this machine, nothing is read (one directory test).

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)

SID="nosession"; CWD=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"
[[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && CWD="${BASH_REMATCH[1]}"
[[ -n "$CWD" ]] || CWD="$PWD"
PROJECT=$(basename "$CWD")   # same derivation as checks/03-inbox-services.sh

if source "$(dirname "${BASH_SOURCE[0]}")/lib-fc-request.sh" 2>/dev/null && declare -F fc_req_check >/dev/null; then
    _fc_is_care=0; fc_req_is_care_dir "$CWD" && _fc_is_care=1
    fc_req_check "" "$_fc_is_care" && printf '%s\n' "$FC_REQ_LINES"
fi

REPO="${INBOX_REPO:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}}"
LIB="$REPO/setup/scripts/inbox-lib.sh"
[[ -f "$LIB" ]] || exit 0
# shellcheck disable=SC1090
. "$LIB" 2>/dev/null || exit 0
command -v inbox_items_for >/dev/null 2>&1 || exit 0

ITEMS=$(inbox_items_for "$PROJECT" 2>/dev/null | grep -- '^- \[ \]' || true)
[[ -n "$ITEMS" ]] || exit 0
N=$(printf '%s\n' "$ITEMS" | grep -c .)

SEEN="${TMPDIR:-/tmp}/cc-inbox-seen-${SID//[^A-Za-z0-9_-]/_}"
HASHES=$(printf '%s\n' "$ITEMS" | while IFS= read -r l; do printf '%s' "$l" | cksum | cut -d' ' -f1; done)
M=0
while IFS= read -r h; do
    [[ -n "$h" ]] || continue
    grep -qxF -- "$h" "$SEEN" 2>/dev/null || M=$((M + 1))
done <<< "$HASHES"
printf '%s\n' "$HASHES" > "$SEEN" 2>/dev/null

echo "INBOX_PENDING: $N open item(s) for $PROJECT ($M new since last turn) — read $REPO/cross-project/inbox/$(basename "$(inbox_project_file "$PROJECT")") and dispatch per startup step 1 now"
exit 0
