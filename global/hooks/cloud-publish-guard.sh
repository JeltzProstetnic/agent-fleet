#!/usr/bin/env bash
# Approved by the owner 2026-08-24 as P0, fleet-wide. Consent hardening CFG-847 (2026-10-27).
# Reads free, creates only on the user's yes: CFG-1416 (owner 2026-12-10).
# PreToolUse hook (matcher Artifact): no user content goes to claude.ai without the user's yes.
#
# Incident 2026-08-24: the Artifact tool published a user's unpublished cover art and book
# positioning to claude.ai without consent, while the user owned self-hosted targets that were
# the correct place. For employer or client content the same call is egress to a third-party
# processor — a compliance breach.
#
# Per-installation settings (env, e.g. in settings.json "env"):
#   CLOUD_PUBLISH_ALTERNATIVES   extra lines listing the user's own hosting (one per line)
#   CLOUD_PUBLISH_PROTECTED_ORG  organisation whose content must never be published this way
#
# A prose rule cannot win this. The Artifact tool description states "Publishing proactively is
# fine for your own work-product" at the point of action, every turn, on every machine, and
# cannot be edited. Only a hard block outranks it.
#
# The matcher "Artifact" also fires for the family tools ArtifactComments, ArtifactData and
# ArtifactCheck: Claude Code matches a hook on a tool's family parent (2.1.280). Until CFG-1416
# this guard waved every family tool through, database writes and comment replies included.
#
# Allowed without consent — reading, listing and downloading EXISTING artifacts sends none of the
# user's content out, and a new user must be able to take back what he made before (CFG-1416):
#   Artifact          list, read, list_types, list_files, list_assets, read_file, read_asset,
#                     describe_type, read_page_data, get_endpoints, open, quickstart, comments,
#                     status, verify, preview, and read_db with db_op get / list / query
#   ArtifactComments  read, status, watch without url / on / replies (that is status)
#   ArtifactData      get, list, query, and read_db with db_op get / list / query
#   ArtifactCheck     verify, preview
#   Action names from the Claude Code 2.1.280 binary; list, read, read_db, status and list_types
#   were measured in a template user's install (2026-12-10).
# Allowed: everything, once the USER picked the yes option (YES_LABEL below) in an AskUserQuestion
#   that showed the vendor lock-in warning: artifact-consent-record.sh (PostToolUse) writes the
#   marker, which holds the session id; SessionEnd removes it (CFG-847). The block message tells
#   the session to ask — it no longer tells it how to write the marker itself.
# Blocked: everything else — publish (also a call with no action), sync, room_send, delete,
#   pin/unpin, asset uploads and copies, endpoints and scripts, database writes, replies, watches,
#   and any action or family tool not named above. If python3 cannot evaluate the call, it is
#   blocked. The protected organisation's content stays blocked even with a yes: the question
#   says so, and the guard cannot tell whose content a call carries.
# Exit 2 = block with message. Exit 0 = allow.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=$(cat)
CONSENT="${CLAUDE_PROJECT_DIR:-$PWD}/.claude/.artifact-consent"
YES_LABEL="Yes, use a claude.ai artifact (vendor lock-in)"   # artifact-consent-record.sh accepts exactly this

VERDICT=$(printf '%s' "$INPUT" | CONSENT="$CONSENT" _python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
tool = str(d.get("tool_name") or "")
inp = d.get("tool_input")
inp = inp if isinstance(inp, dict) else {}
if not tool.startswith("Artifact"):
    print("allow"); sys.exit()
a = inp.get("action")
reads_db = ("get", "list", "query")
if tool == "Artifact":
    free = a in ("list", "read", "list_types", "list_files", "list_assets", "read_file",
                 "read_asset", "describe_type", "read_page_data", "get_endpoints", "open",
                 "quickstart", "comments", "status", "verify", "preview") \
        or (a == "read_db" and inp.get("db_op") in reads_db)
elif tool == "ArtifactComments":
    free = a in ("read", "comments", "status") or (a == "watch" and "url" not in inp
           and inp.get("on") is not False and inp.get("replies") is not True)
elif tool == "ArtifactData":
    free = a in reads_db or (a == "read_db" and inp.get("db_op") in reads_db)
elif tool == "ArtifactCheck":
    free = a in ("verify", "preview")
else:
    free = False
if free:
    print("allow"); sys.exit()
# Consent counts only for the session it was given in: a marker left behind by a crash,
# a changed cwd, or a git sync from another machine carries a different id (CFG-847).
sid = str(d.get("session_id") or "")
try:
    mark = open(os.environ["CONSENT"]).read().strip()
except OSError:
    mark = ""
print("allow" if sid and mark == sid else "block")
' 2>/dev/null)

[ "$VERDICT" = "allow" ] && exit 0

if [ "$VERDICT" != "block" ]; then
  echo "BLOCKED: cloud-publish-guard could not evaluate this call (python3 missing or failed). Fix python3; the guard fails closed." >&2
  exit 2
fi

_org="${CLOUD_PUBLISH_PROTECTED_ORG:-}"
if [ -n "$_org" ]; then _prohibit="$_org content must NEVER be published this way under any circumstances."
  _orgq="$_org content stays blocked even with a yes."
else _prohibit="Employer or client content must NEVER be published this way under any circumstances."
  _orgq="Employer or client content stays blocked even with a yes."; fi
{
  echo "BLOCKED: cloud-publish-guard — this call would create, change or publish content on claude.ai, which needs the user's yes in this session."
  echo
  echo "Reading, listing and downloading existing artifacts needs no yes (read, list, read_db get/list/query, comments, status, verify, preview, open)."
  echo
  echo "Prefer the user's own files and hosting:"
  echo "  - local     : write the .html, then open it locally"
  [ -n "${CLOUD_PUBLISH_ALTERNATIVES:-}" ] && printf '%s\n' "$CLOUD_PUBLISH_ALTERNATIVES"
  echo
  echo "$_prohibit"
  echo
  echo "If the user wants a claude.ai artifact anyway, ask him with AskUserQuestion (header \"Artifact\"), this question and these two options:"
  echo "  question: \"Vendor lock-in: an artifact lives on claude.ai, not in your files, and is gone if you leave the vendor or lose the account. $_orgq Use claude.ai artifacts for the rest of this session?\""
  echo "  option:   \"$YES_LABEL\""
  echo "  option:   \"No, keep it in my own files\""
  echo "Only his pick of the first option unlocks this session; a hook records it. Do not unlock it any other way."
} >&2
exit 2
