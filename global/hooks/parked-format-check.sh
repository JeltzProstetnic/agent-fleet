#!/usr/bin/env bash
# CFG-1430 (e), the owner 2026-12-11: "the parked decisions number (number on chat tab button) and list (in Moon menu)
# must be kept updated, i had to remind you of this several times already, this should be automated or enforced".
# PostToolUse hook (matcher Write|Edit|MultiEdit): when the edited .md file has a `## Parked decisions` section, every
# item there — a bullet at column 0 or a sub-heading deeper than the section — must START with its stable ID (`Q-…`,
# the shape lib-parked.sh, parked-answer-record.sh and AFOS nightcare.py read), or be `(none)`, or be struck through
# (`~~…~~`: settled). Anything else — today "- (none open — Q-1430-B8 answered …)", which AFOS counted as ONE open
# decision without an ID that no answer could remove; an item whose ID sits in a continuation line; an option or an
# annotation written as its own bullet — is named with its line number and text on stderr with exit 2, the one
# PostToolUse feedback measured to reach the model (knowledge/hook-behavior.md: `PostToolUse:Edit hook error: …`).
# An answered decision is settled by parked-answer-record.sh itself (struck through, the answer appended): the agent
# does not annotate or reword it. Only .md files up to 2 MB are read; nothing is written; without python3 nothing
# is checked. Every other case exits 0 silently. One python start per Write/Edit of any file, like auto-lint.sh.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
[[ "$INPUT" == *'"PostToolUse"'* ]] || exit 0
[[ "$INPUT" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"(Write|Edit|MultiEdit)\" ]] || exit 0

# The payload on stdin, the script as -c (a heredoc would take stdin away from the payload); no apostrophe inside.
BAD=$(printf '%s' "$INPUT" | _python3 -I -c '
import json, os, re, stat, sys
cwd = sys.argv[1]
try:
    d = json.load(sys.stdin)
    path = (d.get("tool_input") or {}).get("file_path")
    if d.get("hook_event_name") != "PostToolUse" or d.get("tool_name") not in ("Write", "Edit", "MultiEdit"):
        sys.exit()
    if not isinstance(path, str) or not path.lower().endswith(".md"):
        sys.exit()
    st = os.stat(path)
    if not stat.S_ISREG(st.st_mode) or st.st_size > 2_000_000:
        sys.exit()
    with open(path, "rb") as fh:
        text = fh.read().decode("utf-8", "replace")
except Exception:
    sys.exit()
HEAD = re.compile(r"^(#{2,6})\s+Parked decisions\b", re.I)
if not re.search(r"(?im)^#{2,6}\s+Parked decisions\b", text):
    sys.exit()
ID = re.compile(r"^[^A-Za-z0-9]*(Q-[A-Za-z0-9-]*[A-Za-z0-9])")     # starts with its stable ID
NONE = re.compile(r"^[\s*_`]*\(?\s*(none|nothing|n/a|—|-)\s*\)?\.?[\s*_`]*$", re.I)
STRUCK = re.compile(r"^[\s*_`]*~~")                                  # settled by the recorder
ANY_HEAD = re.compile(r"^(#{1,6})\s")
BULLET = re.compile(r"^[-*+]\s")
bad, level = [], None
for n, raw in enumerate(text.split("\n"), 1):
    line = raw.rstrip("\r")
    h = ANY_HEAD.match(line)
    if level is not None and h and len(h.group(1)) <= level:
        level = None
    if level is None:
        m = HEAD.match(line)
        if m:
            level = len(m.group(1))
        continue
    if h:
        item = line[h.end():]
    elif BULLET.match(line):
        item = line[2:]
    else:
        continue
    if not item.strip() or ID.match(item) or NONE.match(item) or STRUCK.match(item):   # any ID length (the owner, Q-1430-C2)
        continue
    shown = line.strip()
    bad.append("  line %d: %s" % (n, shown if len(shown) <= 160 else shown[:157] + "..."))
if bad:
    root = cwd.rstrip("/") + "/"
    print(path[len(root):] if path.startswith(root) else path)
    print("\n".join(bad))
' "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null)
[[ -n "$BAD" ]] || exit 0
REL="${BAD%%$'\n'*}"; LINES="${BAD#*$'\n'}"
{
  echo "PARKED_FORMAT: $REL — every item under ## Parked decisions starts with its stable ID (\`- Q-<PROJECT>-<n>: the question, 2-4 options, your recommendation first\`), or the section holds \`- (none)\`; an answered one is settled by parked-answer-record.sh (struck through, the answer appended) — do not annotate, reword or replace it. Fix these lines now:"
  echo "$LINES"
} >&2
exit 2
