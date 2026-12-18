#!/usr/bin/env bash
# CFG-1430 (the owner 2026-12-11, Q-1430-B3 + Q-1430-C2). PreToolUse hook (matcher AskUserQuestion): a question whose TEXT
# names an OPEN parked decision of this project must carry that ID as its HEADER — exactly the ID, nothing else.
#
# parked-answer-record.sh records the answer against the header only (B3: "the clean solution"). A live transcript
# showed the failure mode: Q-PORTFOLIO-HOME in the question text with header "Home" — that answer would never be
# recorded, AFOS would keep counting it, and the user would be asked again at the next return. The owner on a short-ID rule
# instead: "why would longer IDs lead to answers not being recorded??? Sounds like 90ies technology...." — so IDs
# have any length, and this hook refuses (exit 2 + stderr, the PreToolUse block) the call with "put <ID> as this
# question's header", naming the header it found; the model calls AskUserQuestion again with the ID as header.
#   - open = listed as an item under `## Parked decisions` in the project's handover files, not struck through, not
#     in a settled file, without a record (lib-parked.sh parked_scan — the same reader as USER_BACK and the recorder);
#   - the ID in the text is a whole token (Q-PROJ-2 is not Q-PROJ-20, FAQ-PROJ-2 is no ID); a header that IS an open
#     ID passes whatever else the text mentions (decoration around it tolerated, as the recorder tolerates it);
#   - a question naming two open IDs is told to ask them separately, one ID per question.
# Pure bash until the project holds an open parked decision; one python start only then. Nothing is written. Every
# other case (another tool or event, no cwd, no handover, garbage) exits 0 silently; without lib-parked.sh nothing is checked.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
[[ "$INPUT" == *'"PreToolUse"'* ]] || exit 0
[[ "$INPUT" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"AskUserQuestion\" ]] || exit 0
CWD=""
[[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && CWD="${BASH_REMATCH[1]}"
[[ -n "$CWD" && -d "$CWD" ]] || exit 0
source "$(dirname "${BASH_SOURCE[0]}")/lib-parked.sh" 2>/dev/null && declare -F parked_scan >/dev/null || exit 0
parked_scan "$CWD" || exit 0
[[ -n "$PARKED_OPEN" ]] || exit 0

# one python start: the questions against the open IDs; a line "<ids,>\x1f<header>\x1f<question>" per refused question
BAD=$(printf '%s' "$INPUT" | _python3 -I -c '
import json, re, sys
open_ids = sys.argv[1].split()
try:
    d = json.load(sys.stdin)
    qs = (d.get("tool_input") or {}).get("questions") or []
except Exception:
    sys.exit()
HID = re.compile(r"^[\s*`_]*(Q-[A-Za-z0-9-]*[A-Za-z0-9])[\s*`_]*[:?.!,;]?[\s*`_]*$")   # the header IS an ID (as the recorder reads it)
for q in qs if isinstance(qs, list) else []:
    if not isinstance(q, dict) or not isinstance(q.get("question"), str):
        continue
    header = q.get("header") if isinstance(q.get("header"), str) else ""
    m = HID.match(header)
    if m and m.group(1) in open_ids:
        continue
    named = [i for i in open_ids if re.search(r"(?<![A-Za-z0-9-])%s(?![A-Za-z0-9-])" % re.escape(i), q["question"])]
    if named:
        print("\x1f".join([",".join(named), header.replace("\x1f", " "), q["question"][:80].replace("\x1f", " ").replace("\n", " ")]))
' "$PARKED_OPEN" 2>/dev/null)
[[ -n "$BAD" ]] || exit 0
{
  while IFS=$'\x1f' read -r ids header qtext; do
    [[ -n "$ids" ]] || continue
    first="${ids%%,*}"; extra=""
    [[ "$ids" == *,* ]] && extra=" A question carries one parked decision: ask ${ids#*,} separately, each with its own ID as header."
    echo "PARKED_HEADER: the question \"$qtext\" names the open parked decision $first in its text, but its header is \"$header\" — put $first as this question's header (exactly that ID, nothing else: parked-answer-record.sh reads the header only, so any other header loses the answer) and call AskUserQuestion again with the same questions.$extra"
  done <<< "$BAD"
} >&2
exit 2
