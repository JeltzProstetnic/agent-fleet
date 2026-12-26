#!/usr/bin/env python3
"""lib-rs-screen.py — a Claude Code screen from its terminal output, and the dialog on it (CFG-1023 slice 1).

  lib-rs-screen.py render   < log    the screen the log draws, one line per row, right-trimmed
  lib-rs-screen.py options  < log    the dialog's options; exit 1 when no dialog with a cursor is on screen
  lib-rs-screen.py questions < log   how many questions the AskUserQuestion on screen has; exit 1 when none is up
  lib-rs-screen.py question  < log   the text of the question that is up (Q-1023-PIN); exit 1 when none or unreadable
  lib-rs-screen.py norm      < text  <text> as `question` prints it: the one normaliser for a pin and the screen (trailing
                                     spinner glyphs ✢ ✳ ✶ ✻ ✽ · * and whitespace dropped, CFG-1377)
  lib-rs-screen.py pin       < text  the pin for a question (CFG-1390): norm, whole when it fits OPENING (200) characters,
                                     else its first 200 characters followed by … — what AFOS sends (aos/dialog.py pin)
  lib-rs-screen.py pinned <pin> < log  the question that is up against a pinned text (CFG-1377): exit 0 the same question —
                                     exactly, or read with an artifact (a trailing glyph, the wrap's spaces, up to 2 stale
                                     cells at a row's end); 3 near (the same opening, the rest differs: mid-redraw, read
                                     again); 1 another question; 2 none readable. Prints the screen's question with 0/1/3.
                                     A pin ending in … (or ...) is the question's OPENING (CFG-1390): the screen's question
                                     must START with it, read with the same tolerances — a question that differs inside the
                                     opening is refused as before; an opening with no visible text pins nothing
  lib-rs-screen.py dialog [size] < log  the Claude Code dialog that is UP, by name (folder-trust | external-imports |
                                     mcp-server | permission | auto-deny (COMPOSED) | auto-nudge | login | theme |
                                     usage-limit (UNVERIFIED) | selector | ask), with the input's length after `size`;
                                     exit 1 when none
  lib-rs-screen.py autodeny  < log   CFG-1768: exit 0 + one JSON line when Claude Code's auto-mode classifier refused a call —
                                     {"kind": "autodeny", "where": "turn" | "dialog", "tool", "reason", "detail", "what", "line"}:
                                     `turn` = the in-turn indicator right above the input box (a REAL 2.1.348 row:
                                     `bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…`,
                                     fixtures/cfg1768/autodeny-turn.txt), `dialog` = the end-of-turn approval prompt `dialog`
                                     names auto-deny (COMPOSED, fixtures/cfg1768/README.md); exit 1 otherwise
  lib-rs-screen.py workflow  < log   CFG-1752: exit 0 + the line when Claude Code waits for a dynamic workflow it has handed the
                                     prompt back from ("Waiting for N dynamic workflow(s) to finish" above an input box, no
                                     spinner hint "esc to interrupt" anywhere); exit 1 otherwise. Line 2 (CFG-1756): the wait
                                     as JSON — {"kind": "workflow", "count", "name", "phase", "phases", "runtime", "tokens"}
                                     from the wait line and the first progress row; a field the screen does not show is null

Input is a script(1) log (what remote-session reads on WSL, often only its tail) or already-rendered text (tmux
capture-pane, Konsole getAllDisplayedText), which passes through unchanged. Claude Code 2.1.280 draws with relative
cursor moves (CSI A/B/C/D/G), line erases (CSI K) and colours (CSI m), and redraws only the lines that change — so
the screen is replayed on a virtual terminal, never read as a byte stream. The width comes from the log's
`COLUMNS="…"` header when present (default 200). Real captures and findings:
setup/tests/fixtures/cfg1023/, docs/research/cfg1023-dialog-captures-2026-11-27.md.

options output — line 1: `kind=<single|checklist|numbered|ask-single|ask-multi|ask-review> n=<options> cursor=<1-based
option | action>`, then per option `<n>\\t<1 cursor on it | 0>\\t<1 ticked | 0 unticked | - no box>\\t<text>`.
`action` = the checklist's confirm line (`Enable selected`) or a multiSelect's `Submit` line. single/checklist are
Claude Code's own approval dialogs (unnumbered); numbered is any other numbered option run (a Claude Code picker, a
question read without its tab row) — listed, never answered as an approval dialog; ask-* is AskUserQuestion (numbered
on screen, the number printed is the screen's; the last line of a question is `Type something` / `Type something else`
— the automatic Other — followed on Claude Code 2.1.280 by `Chat about this` (gone since 2.1.339); ask-review is the
`Submit answers` / `Cancel` page). Library, not an afx verb (afx skips lib-*). No dependencies beyond the standard library.

Anchors (CFG-1542 S6, 2026-12-16): Claude Code 2.1.341 lower-cased every key hint and 2.1.348 composes them at runtime
("enter to confirm · esc to reject", "↑/↓ to navigate · enter to select · esc to cancel", "tab to amend · esc to cancel"),
and the 2.1.348 binary holds none of the five exact hints this lib once anchored on. A dialog is now known by its CONTENT
(its own words: `NAMED`; the picker's structure: `_ask`) and a hint row by its SHAPE (`HINT_RE`: a row opening with a key
word and "to <verb>"), never by an exact hint string. Both binaries' real screens: setup/tests/fixtures/cc348/, cc280/.

The terminal renderer — `render(text, cols)` and `read_input()` — lives in lib-rs-render.py beside this file (the fleet's 600-line
line, the CFG-1768 review) and is loaded by FILE below; both names stay this module's (tui_probe.py loads `render` from here).
"""
import importlib.util
import json
import os
import re
import sys
import unicodedata


def _sibling(name):
    """A module beside this file, by path: `python3 -I` puts neither the script's directory nor the cwd on sys.path, and a
    hyphenated file name cannot be imported by name."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name)
    spec = importlib.util.spec_from_file_location(name[:-3].replace("-", "_"), path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


_RENDER = _sibling("lib-rs-render.py")
render, read_input = _RENDER.render, _RENDER.read_input


# Key-hint rows by SHAPE (CFG-1542 S6): 2.1.280 "Enter to confirm · Esc to cancel", "Space to select · Esc to reject all",
# "Enter to select · ↑/↓ to navigate · Esc to cancel", "Esc to cancel · Tab to amend"; 2.1.348 "enter to confirm · esc to
# cancel|reject|disable|decline", "space to select · esc to reject all", "↑/↓ to navigate · ←/→ to switch · enter to select ·
# esc to cancel", "tab to amend · esc to cancel", "esc to cancel". Every hint is a key word and "to <verb>" at the row's start
# or after the `·` separator; a partial redraw that loses a letter elsewhere in the row (fixture 27: 'Esc  o cancel'), or a
# prompt `❯` drawn over its first letter ('❯pace to select · Esc to reject all', test-remote-session.sh), still matches.
HINT_RE = re.compile(r"(?:^\s*|·\s*)(?:enter|esc|space|tab|↑/↓|←/→|tab/arrow keys|arrow keys) to [a-z]+", re.I)
# A PICKER's hint — AskUserQuestion, the theme picker, 2.1.348's review page: navigation words no approval dialog's hint has
# (the MCP checklist's "space to select" is not one). A picker _ask cannot read is refused, never read as an approval dialog.
PICKER_HINT = re.compile(r"\bto (?:toggle|navigate|switch|continue)\b|\benter to select\b", re.I)
BOX = re.compile(r"^(\s*)(❯\s+)?\[(✔| )\]\s(.+)$")   # 2: the cursor marker, in front of the box only
TABROW = re.compile(r"^←\s.*→$")                      # 2.1.280's tab row of a round: `←  ☐ Single  ☐ Multi  ✔ Submit  →`
TABROW348 = re.compile(r"^Ask\s{2,}\S.*\sSubmit$")    # 2.1.348's: `Ask  Route ✔   Colours   Submit` (an answered tab carries ✔)
# A ONE-question single-select's lone header row (fixture 16: ` ☐ Pick`). Claude Code's tool schema HINTS a 12-character header,
# but the screen draws the header AS GIVEN: live 2026-12-12 (CFG-1476, fixture 29) a 15-character `☐ Q-AOS-REL-1212c` fell outside
# the `.{0,11}` that stood here, so the question had no anchor, read as "cannot be read", and answer / decline / chat-about all
# refused — the console was the only way out. Any text up to a row's width anchors now; a tab row (`← … →`) never matches.
HEADER1 = re.compile(r"^[☐☒] \S.{0,118}$")
HEADER348 = re.compile(r"^Ask · \S.{0,118}$")        # 2.1.348's one-question header: `Ask · Pick` (cc348/ask-single.txt)
# An option line, at the picker's own indent (0 on 2.1.280 `❯ 1. …`, 2 on 2.1.348 `  ❯ 1. …` — _ask_indent); its description
# sits deeper. ASK_CURSOR / ASK_NUMBERED find that indent.
ASK_ITEM_RE = r"^ {%d}(❯ |  )(\d+)\.\s(.*)$"
ASK_CURSOR = re.compile(r"^(\s*)❯ \d+\.\s")
ASK_NUMBERED = re.compile(r"^(\s*)\d+\.\s")
ASK_BOX = re.compile(r"^\[(✔| )\]\s(.*)$")
ASK_SUBMIT = re.compile(r"^\s*(❯\s+)?(Submit|Next)$")   # a multiSelect's action line: Submit; 2.1.348 draws `Next` mid-round
REVIEW_READY = "Ready to submit your answers?"           # 2.1.280's review page says so and has no hint row; 2.1.348's has neither
REVIEW_ITEMS = ("Submit answers", "Cancel")              # the review page's two numbered lines on both binaries (content anchor)
CHAT_ROW = "Chat about this"                             # 2.1.280's last line of a question; gone since 2.1.339
RULE = re.compile(r"^\s*[─]{8,}\s*$")
# A queued message Claude Code draws UNDER an open dialog's guide (`› Message from @<session>: …`, wrapped over further rows,
# "(ctrl+o to expand)" at the end) — measured 2026-12-06 under an open AskUserQuestion (CFG-1292): the dialog is still up.
NOTICE = re.compile(r"^\s*› ?Message from @\S+")
BANNERISH = re.compile(r"^\s*(?:[─]{8,}|❯|⏵⏵|▐▛|▝▜|Claude Code v)")   # the prompt box, the mode line, the banner: another screen


def _trailing_ok(rows):
    """True when the non-empty rows under a dialog's guide leave it up: none, or queued-message notices (NOTICE) and
    their wrapped continuation rows, never a prompt banner or any other text (BANNERISH, a row before the first notice)."""
    rows = [r for r in rows if r.strip()]
    if not rows:
        return True
    return bool(NOTICE.match(rows[0])) and not any(BANNERISH.match(r) for r in rows)


def options(rows):
    """(kind, entries, cursor) of the dialog whose hint row is the last one on screen, else None."""
    ask = _ask(rows)
    if ask:
        return ask
    gi = max((k for k, line in enumerate(rows) if HINT_RE.search(line)), default=None)
    if gi is None or PICKER_HINT.search(rows[gi]):   # a picker _ask could not read (or the theme picker): refused, never guessed
        return None
    block = [line for line in rows[:gi] if line.strip()]
    if any(BOX.match(line) for line in block[-12:]):
        return _checklist(block)
    return _single(block)


def _single(block):
    cur = max((k for k, line in enumerate(block) if line.lstrip().startswith("❯")), default=None)
    if cur is None:
        return None
    lead = block[cur].index("❯")
    m = re.match(r"❯\s+(?=\S)", block[cur][lead:])
    if not m:   # a bare `❯` (an empty prompt) is no option (re-review NIT 5)
        return None
    col = lead + len(m.group(0))
    start, k = cur, cur
    while k - 1 >= 0 and _text_col(block[k - 1]) == col and not block[k - 1].lstrip().startswith("❯"):
        k -= 1
        start = k
    end = cur
    while end + 1 < len(block) and _text_col(block[end + 1]) == col:
        end += 1
    entries = [(n + 1, 1 if j == cur else 0, "-", block[j].lstrip().lstrip("❯").strip())
               for n, j in enumerate(range(start, end + 1))]
    # No approval dialog numbers its options; AskUserQuestion and Claude Code's pickers do (review finding 1b).
    numbered = all(re.match(r"\d+\.\s", e[3]) for e in entries)
    return "numbered" if numbered else "single", entries, cur - start + 1


def _text_col(line):
    s = line.lstrip()
    if s.startswith("❯"):
        s = s[1:].lstrip()
    return len(line) - len(s) if s else -1


def _ask(rows):
    """An AskUserQuestion dialog that is up — (kind ask-single | ask-multi | ask-review, items, cursor) — else None."""
    p = _ask_parse(rows)
    return (p["kind"], p["items"], p["cursor"]) if p else None


def _ask_parse(rows):
    """The AskUserQuestion page that is up: {kind, items, cursor, anchor, item_re}, else None.

    Read below the LAST tab row or header only (an answered question above stays history). Up = its hint row (HINT_RE) is
    the screen's last line — or only queued-message notices follow it (_trailing_ok, CFG-1292) — or, 2.1.280's review
    page, which has no hint row, the numbered lines after `Ready to submit your answers?` end the screen. Options must be
    numbered 1..n in order at the picker's own indent; anything else is refused, never guessed. The rows under an option
    are its description; the rows under the Other item (`Type something` / `Type something else` until a text is typed —
    the last line, or on 2.1.280 the one before `Chat about this`) are its text wrapped — Claude Code's text input is at
    most 60 columns wide — and are joined into it (CFG-1322). The review page is known by its two lines `Submit answers` /
    `Cancel` (2.1.348 draws it with a hint row and without the `Ready to submit` line)."""
    a = _anchor(rows)
    if a is None:
        return None
    body = [line for line in rows[a + 1:] if line.strip()]
    gi = max((k for k, line in enumerate(body) if HINT_RE.search(line)), default=None)
    review = False
    if gi is not None:
        if not PICKER_HINT.search(body[gi]) or not _trailing_ok(body[gi + 1:]):   # the last hint must be the picker's own
            return None
        lines = body[:gi]
    else:
        ri = max((k for k, line in enumerate(body) if line.strip() == REVIEW_READY), default=None)
        if ri is None or ri == len(body) - 1 or not all(ASK_CURSOR.match(line) or ASK_NUMBERED.match(line) for line in body[ri + 1:]):
            return None
        lines, review = body[ri + 1:], True
    ind = _ask_indent(lines)
    if ind is None:
        return None
    item_re = re.compile(ASK_ITEM_RE % ind)
    items, cursor, boxed, trail = _ask_items(lines, item_re)
    if not items or cursor is None or [e[0] for e in items] != list(range(1, len(items) + 1)):
        return None
    review = review or [e[3] for e in items] == list(REVIEW_ITEMS)
    if not review:
        oi = len(items) - 2 if items[-1][3] == CHAT_ROW else len(items) - 1   # the Other item: last, or before 2.1.280's Chat row
        if oi >= 0 and trail.get(oi):
            items[oi][3] = " ".join([items[oi][3], *trail[oi]])   # the Other item's wrapped text
    kind = "ask-review" if review else "ask-multi" if boxed else "ask-single"
    return {"kind": kind, "items": [tuple(e) for e in items], "cursor": cursor, "anchor": a, "item_re": item_re}


def _ask_indent(lines):
    """The column the picker's option lines start at: 0 on 2.1.280 (`❯ 1. …` / `  2. …`), 2 on 2.1.348 (`  ❯ 1. …` /
    `    2. …`); from the cursor line when one is numbered, else from the least indented numbered line. None without one."""
    for line in lines:
        m = ASK_CURSOR.match(line)
        if m:
            return len(m.group(1))
    cols = [len(m.group(1)) - 2 for m in map(ASK_NUMBERED.match, lines) if m and len(m.group(1)) >= 2]
    return min(cols) if cols else None


def _ask_items(lines, item_re):
    """(items, cursor, boxed, trail) of a question page: items [n, on, box, text]; cursor the option number under `❯`, or
    `action` on the Submit / Next line; trail the non-option rows under each item (descriptions, a wrapped Other text)."""
    items, cursor, boxed, trail = [], None, False, {}
    for line in lines:
        m = item_re.match(line)
        if m:
            text, box = m.group(3).strip(), "-"
            b = ASK_BOX.match(text)
            if b:
                box, text, boxed = ("1" if b.group(1) == "✔" else "0"), b.group(2).strip(), True
            on = 1 if m.group(1) == "❯ " else 0
            items.append([int(m.group(2)), on, box, text])
            if on:
                cursor = int(m.group(2))
        elif boxed and ASK_SUBMIT.match(line):
            if "❯" in line:
                cursor = "action"
        elif items and not RULE.match(line):
            trail.setdefault(len(items) - 1, []).append(line.strip())
    return items, cursor, boxed, trail


def _anchor(rows):
    """The row of the last AskUserQuestion tab row (2.1.280 `← … →`, 2.1.348 `Ask  … Submit`) or one-question header
    (` ☐ Pick`, `Ask · Pick`), else None."""
    tabs = [k for k, line in enumerate(rows) if TABROW.match(line.strip()) or TABROW348.match(line.strip())]
    heads = [k for k, line in enumerate(rows) if (HEADER1.match(line.strip()) or HEADER348.match(line.strip()))
             and not any(0 < k - t <= 4 for t in tabs)]   # a ☐-led question text right under a tab row (Fable finding 3)
    return max(tabs + heads, default=None)


def questions(rows):
    """How many questions the AskUserQuestion that is up has: the ☐/☒ tabs of a 2.1.280 tab row, the tabs between `Ask`
    and `Submit` of a 2.1.348 one, 1 for a lone header."""
    p = _ask_parse(rows)
    if not p:
        return None
    line = rows[p["anchor"]].strip()
    if TABROW.match(line):
        return len(re.findall("[☐☒]", line))
    if TABROW348.match(line):
        return len(re.split(r"\s{2,}", line)) - 2
    return 1


BOX_EDGE = re.compile(r"^\s*[│┃║]\s?|\s?[│┃║]\s*$")   # one vertical border on either edge of a line
# CFG-1377 (live 2026-12-08, pid 1929096: "screen asks '… (Recommended: all four of the first options.) ✢', not the pinned
# '…'"): Claude Code 2.1.280's spinner frames, and the ASCII fallback — a run of them at the END of a text is the status
# glyph drawn after it (or a stale cell of one), never the question. Inside the text they are text.
SPINNER = "✢✳✶✻✽·*"
_TRAIL = re.compile(r"[\s" + re.escape(SPINNER) + r"]+$")
STALE_MAX = 2   # stale cells a redraw can leave at a wrapped row's end (live 2026-12-09, pid 3135544: 'must use s' / 'the run's')
NEAR = 16       # characters (whitespace removed) two texts share before a mismatch counts as "the same question, mid-redraw"
# CFG-1390 (live 2026-12-09 ~08:3x: AFOS's answer to a research session's ~1,500-character, several-paragraph question was refused — "answer
# question is longer than 1000 characters" — and the same screen read that question garbled deep inside: "… (M1s3of4). Eve What's
# known (raw): …"). The pin picks the RIGHT question, it does not hold all of it: a pin ending in a MARK is the question's OPENING,
# which the screen's question must start with. OPENING characters is what `pin` cuts a long question to — two sentences, enough to
# tell any two questions of a round apart (their first sentence differs in every round seen), at most two or three wrap points on an
# 80–120 column screen (so at most that many places for CFG-1377's stale cells), well under the driver's 1000-character cap, and
# short enough for a refusal message to stay readable. aos/dialog.py PIN_LEN is the same number.
MARKS = ("…", "...")
OPENING = 200


def _collapse(text):
    """Format characters (zero-width, BOM, soft hyphen) dropped, all Unicode whitespace collapsed to one space."""
    return " ".join("".join(ch for ch in text if unicodedata.category(ch) != "Cf").split())


def norm(text):
    """Text for comparison: _collapse, then trailing spinner glyphs and whitespace dropped (SPINNER, CFG-1377) — the same
    for the screen's question and a pin (Fable pin review finding 4: NBSP). Only the END of the whole text: a `**` or `·`
    where a wrapped row ends is the question's own text, so a row is never stripped on its own."""
    return _TRAIL.sub("", _collapse(text))


def squash(text):
    """norm, then every space removed: the screen wraps a question where it likes (a space at the join, or none)."""
    return "".join(norm(text).split())


def question_rows(rows):
    """The open question's rows (ask-single / ask-multi): the lines between its tab row or header and option 1, each
    whitespace-collapsed (not glyph-stripped), rows with nothing but a spinner glyph dropped. None when none is up, on the
    review page, or no text stands there."""
    p = _ask_parse(rows)
    if not p or p["kind"] == "ask-review":
        return None
    text = []
    for line in rows[p["anchor"] + 1:]:
        if p["item_re"].match(line):
            break
        text.append(_collapse(BOX_EDGE.sub("", line)))   # a long question wraps inside a box: '│ … │' is frame, not text (MG live, Q-N-DAY)
    return [t for t in text if norm(t)] or None


def question(rows):
    """The text of the open question: its rows joined, whitespace collapsed (norm). None as question_rows."""
    qrows = question_rows(rows)
    return norm(" ".join(qrows)) if qrows else None


def opening(pin):
    """(text, True) for a pin that ends in a MARK — the question's OPENING, as `pin` cuts a long question (CFG-1390) — else
    (pin, False): the whole question."""
    for m in MARKS:
        if pin.endswith(m):
            return pin[:-len(m)], True
    return pin, False


def pin_text(text):
    """The pin for a question (aos/dialog.py pin is the same rule): norm, whole when it fits OPENING characters, else its first
    OPENING characters (a cut on a space stripped) followed by … — what the screen's question must then start with."""
    t = norm(text)
    return t if len(t) <= OPENING else t[:OPENING].rstrip() + MARKS[0]


def pin_match(pin, qrows):
    """The screen's question rows against a pinned text (CFG-1377): "match" when they are the same question — the same
    text with whitespace removed (a glyph after the text and the wrap's spaces aside), or row by row the pin's text in
    order with at most STALE_MAX extra cells at a row's end (a stale cell of an earlier, longer frame: 'must use s' /
    'the run's own layout' read as 'use s the run's'); "near" when the two agree on their first NEAR characters but not
    beyond (the right question mid-redraw, or a half-drawn one — worth another read, never a key); "differs" otherwise.
    A character changed INSIDE the text ("Which model?" / "Which models?", "CRU-291" / "CRU-292") is never a match.
    A pin that is an OPENING (CFG-1390, `opening`) must be what the screen's question STARTS with — read with the same
    tolerances up to where the opening ends; the rows beyond it are not compared (a long question reads garbled deep inside).
    A pin without the mark is the whole question, as before; an opening with no visible text matches nothing."""
    text, partial = opening(norm(pin))
    want, got = squash(text), squash(" ".join(qrows))
    if not want:
        return "differs"
    if want == got or (partial and got.startswith(want)):
        return "match"
    rest = want
    for row in qrows:
        s = "".join(row.split())   # the row's own text, every character (a trailing `**` is text here, not a glyph to drop)
        if not s:
            continue
        if partial and len(s) > len(rest) and s.startswith(rest):   # the opening ends inside this row: the rest is beyond the pin
            rest = ""
            break
        for drop in range(0, min(STALE_MAX, len(s) - 1) + 1):
            cand = s[:len(s) - drop]
            if cand and rest.startswith(cand):
                rest = rest[len(cand):]
                break
        else:
            rest = None
            break
        if partial and not rest:   # the opening ends with this row: the rows below are beyond the pin
            break
    if rest == "":
        return "match"
    return "near" if want[:NEAR] and want[:NEAR] == got[:NEAR] else "differs"


# CFG-1768 (review F1): the auto-mode refusal prompt's HEADER row — `<Tool> command blocked by auto mode`, the whole row and nothing
# else on it. The one shape that names the dialog: the words "blocked by auto mode" inside prose (the model's answer about a refusal
# at an idle prompt, a question that mentions auto mode) never do, nor does the in-turn indicator row, which carries "· /permissions".
DENY_HEAD = re.compile(r"^\s*(?P<tool>\S+)(?: command| tool| call)? blocked by auto mode\s*$")
# Content anchors — each dialog's OWN words, the same on 2.1.280 and 2.1.348 (fixtures cc280/ + cc348/ of that name):
NAMED = (("folder-trust", re.compile(r"Is this a project you created or one you trust|Yes, I trust this folder")),   # trust, nested-trust, worktree-trust
         ("external-imports", re.compile(r"Allow external CLAUDE\.md file imports")),                                 # external-imports
         ("mcp-server", re.compile(r"MCP servers? found in this project")),                                           # mcp-server, mcp-checklist
         ("permission", re.compile(r"Do you want to proceed\?")),                                                      # permission-bash
         ("auto-nudge", re.compile(r"Make auto mode your default permission mode")),                                   # cc348/auto-nudge
         # CFG-1768, COMPOSED (fixtures/cfg1768/README.md): the end-of-turn approval prompt for a call the auto-mode classifier
         # refused, by its header row's SHAPE (DENY_HEAD) — a running turn is no dialog (autodeny-turn.txt). "Do you want to
         # proceed?" under it wins (max by row): that is Claude Code's permission dialog, which afd-permission.sh holds for AFOS.
         ("auto-deny", DENY_HEAD),
         ("login", re.compile(r"Select login method")),                                                               # login
         ("theme", re.compile(r"Choose the text style that looks best with your terminal")),                          # theme
         # UNVERIFIED (CFG-1542 S6): the usage-limit menu — these words are in the 2.1.348 binary's strings; no screen fixture
         # exists (it needs an account at its limit). Named so the verbs can treat it as Q-1542-6's exception once seen.
         ("usage-limit", re.compile(r"You've hit your (?:usage |monthly spend )?limit|out of usage credits")))
DIALOG_SPAN = 40   # rows: a named header this far above its hint row (or above the screen's end) belongs to the dialog


def dialog(rows):
    """The name of the Claude Code dialog that is UP on the rendered screen, else None (remote-session-lib.sh
    rs_screen_dialog, CFG-1022/1023): `ask` when an AskUserQuestion page parses (_ask: the picker's structure, any page of
    a round incl. the review page); else the row with the LAST hint row (HINT_RE), with nothing under it but queued-message
    notices (_trailing_ok — CFG-1292: notices drawn under an open question read as 'no question', and a hint row that lost
    a letter in a partial redraw ('Esc  o cancel') counted its own words as foreign), named by the content anchor (NAMED)
    drawn within DIALOG_SPAN rows above it, else `ask` for a picker's hint _ask could not read (PICKER_HINT — the way out is
    Decline from the transcript, CFG-1476), else `selector`. A content anchor drawn AFTER the last hint row — or with no
    hint row drawn yet, a partial frame — names the dialog while it stands within DIALOG_SPAN rows of the screen's end."""
    if _ask(rows):
        return "ask"
    gi = max((k for k, r in enumerate(rows) if HINT_RE.search(r)), default=None)
    ni = max(((k, name) for name, pat in NAMED for k, r in enumerate(rows) if pat.search(r)), default=None)
    if ni is not None and (gi is None or ni[0] > gi):
        return ni[1] if len(rows) - ni[0] <= DIALOG_SPAN else None
    if gi is None or not _trailing_ok(rows[gi + 1:]):
        return None
    if ni is not None and gi - ni[0] <= DIALOG_SPAN:
        return ni[1]
    return "ask" if PICKER_HINT.search(rows[gi]) else "selector"


def _checklist(block):
    items, cursor = [], None
    for line in block:
        m = BOX.match(line)
        if m:   # a ❯ inside a server's name is text (review finding 4)
            items.append((len(items) + 1, 1 if m.group(2) else 0, "1" if m.group(3) == "✔" else "0", m.group(4).strip()))
            if m.group(2):
                cursor = len(items)
        elif items and line.lstrip().startswith("❯"):
            cursor = "action"
    if not items or cursor is None:
        return None
    return "checklist", items, cursor


# CFG-1752: Claude Code waiting for a dynamic workflow it has already handed the prompt back from (2.1.348, measured 2026-12-24
# ~18:5x): the line `✻ Waiting for 1 dynamic workflow to finish` (a progress row under it) above the empty input box, no spinner.
# The spinner's hint — "esc to interrupt" — means a turn runs (the model or a tool), whatever else the screen says. The fixture is
# composed from that measurement (setup/tests/fixtures/cfg1752/README.md); replace it with a real capture when one is taken.
WORKFLOW_WAIT = re.compile(r"Waiting for \d+ dynamic workflows? to finish")
SPINNER_HINT = re.compile(r"\besc to interrupt\b", re.I)   # 2.1.348's status row while a turn runs: "… · esc to interrupt · ↓ to manage"
# the spinner line of a running turn (M2, the CFG-1752 review): a frame glyph (busy.js FRAMES), Claude Code's verb ("Orchestrating…",
# "Cogitating…") and its running timer in parentheses — "(23m 23s · ↓ 13.5k tokens · thought for 5s)", "(4s)"; the wait line has none
SPINNER_LINE = re.compile(r"^\s*[·✢*✶✻✽]\s+[A-Z][A-Za-z'’ -]*(?:…|\.\.\.)\s*\((?:\d+h\s*)?(?:\d+m\s*)?\d+s\b")
BOXROW = re.compile(r"^❯(\s|$)")
WAIT_SPAN = 6   # rows: the wait line stands this close above the box it vouches for; one scrolled further up is an old line


def workflow_wait(rows):
    """The row saying Claude Code waits for a dynamic workflow while its prompt is back — or None: a spinner hint or a spinner
    line with a running timer anywhere on the screen (a turn runs), no input box (a `❯` row right under a rule) drawn, or no
    wait line within WAIT_SPAN rows above a box."""
    if any(SPINNER_HINT.search(r) or SPINNER_LINE.match(r) for r in rows):
        return None
    for k, r in enumerate(rows):
        if BOXROW.match(r) and k and RULE.match(rows[k - 1]):
            hit = next((x for x in rows[max(0, k - WAIT_SPAN):k] if WORKFLOW_WAIT.search(x)), None)
            if hit:
                return hit.strip()
    return None


# CFG-1756: what the screen says about the wait, for AFOS's label ("waiting on workflow <name> · <phase>/<n> · <runtime>"). The
# progress row Claude Code 2.1.348 draws under the status row, one per running workflow: `◯ <name>  ▰▰▰▱▱ 1/2 · 55m50s · ↓
# 340.3k tokens` — a state glyph, the name (two spaces before the bar), the bar, phase/phases, the runtime, the tokens (optional).
WORKFLOW_COUNT = re.compile(r"Waiting for (\d+) dynamic workflows? to finish")
WORKFLOW_ROW = re.compile(r"^\s*\S\s+(?P<name>\S(?:.*?\S)?)\s{2,}[▰▱]+\s+(?P<phase>\d+)/(?P<phases>\d+)"
                          r"(?:\s*·\s*(?P<runtime>(?:\d+h\s*)?(?:\d+m\s*)?\d+s))?(?:\s*·\s*↓\s*(?P<tokens>[\d.]+[kKmM]?)\s*tokens)?\s*$")


def workflow_detail(rows, wait_line):
    """{kind, count, name, phase, phases, runtime, tokens} for a wait `workflow_wait` found: the count from its line, the rest
    from the first progress row on the screen; a field the screen does not show is None."""
    m = WORKFLOW_COUNT.search(wait_line or "")
    out = {"kind": "workflow", "count": int(m.group(1)) if m else None, "name": None, "phase": None, "phases": None,
           "runtime": None, "tokens": None}
    row = next((r for r in (WORKFLOW_ROW.match(x) for x in rows) if r), None)
    if row:
        out.update(name=row.group("name"), phase=int(row.group("phase")), phases=int(row.group("phases")),
                   runtime=(row.group("runtime") or "").replace(" ", "") or None, tokens=row.group("tokens"))
    return out


# CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): Claude Code's auto-mode
# classifier refused a call. The in-turn indicator — a REAL 2.1.348 row right above the input box while the spinner runs
# (fixtures/cfg1768/autodeny-turn.txt): `<tool> blocked by auto mode · /permissions · Auto mode: [<reason>` with the reason cut by
# the terminal's width (`…`) — and, COMPOSED (README.md there), the approval prompt `dialog` names auto-deny: its header row
# `<Tool> command blocked by auto mode` (DENY_HEAD, above NAMED), its reason row `Auto mode: [<reason>] <detail>`, the call between `╌` rules.
DENY_ROW = re.compile(r"^\s*(?P<tool>\S+) blocked by auto mode\s*·\s*/permissions\s*·\s*Auto mode:\s*\[(?P<reason>[^\]]*?)(?P<cut>…)?\]?\s*$")
DENY_REASON = re.compile(r"Auto mode:\s*\[(?P<reason>[^\]]*)\]\s*(?P<detail>.*?)\s*$")
BOXRULE = re.compile(r"^\s*[╌]{8,}\s*$")   # the permission dialog's inner rule around the command (cc348/permission-bash.txt)
DENY_SPAN = 6   # rows: the indicator stands this close above the box; one scrolled further up is an old line


def _deny(where, tool, reason, line, detail=None, what=None):
    return {"kind": "autodeny", "where": where, "tool": tool, "reason": reason, "detail": detail or None, "what": what or None, "line": line}


def autodeny(rows):
    """The auto-mode refusal on the rendered screen, or None: the approval prompt when `dialog` names auto-deny (where "dialog":
    the tool from its header, the reason and detail from its `Auto mode: [...]` row, the call from the first `╌` box); else the
    in-turn indicator within DENY_SPAN rows above an input box (where "turn": the tool, the reason as the terminal cut it)."""
    if dialog(rows) == "auto-deny":
        hi = max((k for k, r in enumerate(rows) if DENY_HEAD.match(r)), default=None)
        if hi is not None:
            tool, reason, detail, what = DENY_HEAD.match(rows[hi]).group("tool"), None, None, None
            for r in rows[hi:]:
                m = DENY_REASON.search(r)
                if m:
                    reason, detail = m.group("reason").strip(), m.group("detail").strip()
                    break
            for k in range(hi, len(rows) - 1):
                if BOXRULE.match(rows[k]):
                    what = next((x.strip() for x in rows[k + 1:] if x.strip() and not BOXRULE.match(x)), None)
                    break
            return _deny("dialog", tool, reason, rows[hi].strip(), detail, what)
    for k, r in enumerate(rows):
        if BOXROW.match(r) and k and RULE.match(rows[k - 1]):
            for x in rows[max(0, k - DENY_SPAN):k]:
                m = DENY_ROW.match(x)
                if m:
                    return _deny("turn", m.group("tool"), m.group("reason").strip() + (m.group("cut") or ""), x.strip())
    return None


def main(argv):
    size, pinned = argv[1:] == ["dialog", "size"], len(argv) == 3 and argv[1] == "pinned"
    if not size and not pinned and (len(argv) != 2 or argv[1] not in ("render", "options", "questions", "question", "norm", "pin", "dialog", "workflow", "autodeny")):
        sys.stderr.write(__doc__.split("\n\n")[0] + "\n")
        return 2
    if argv[1] in ("norm", "pin"):
        text = sys.stdin.buffer.read().decode("utf-8", "replace")
        print(norm(text) if argv[1] == "norm" else pin_text(text))
        return 0
    raw, cols = read_input()
    rows = render(raw, cols)
    if argv[1] == "render":
        sys.stdout.write("\n".join(rows) + ("\n" if rows else ""))
        return 0
    if argv[1] == "workflow":   # CFG-1752: 0 + the wait line when Claude Code waits for a workflow at an idle input box; 1 otherwise
        hit = workflow_wait(rows)
        if hit is None:
            return 1
        print(hit)
        print(json.dumps(workflow_detail(rows, hit), ensure_ascii=False))   # CFG-1756: line 2, what the screen says about it
        return 0
    if argv[1] == "autodeny":   # CFG-1768: 0 + one JSON line for an auto-mode refusal on screen (the indicator or its prompt); 1 otherwise
        hit = autodeny(rows)
        if hit is None:
            return 1
        print(json.dumps(hit, ensure_ascii=False))
        return 0
    if pinned:   # CFG-1377: the screen's question against the pin — 0 match, 3 near (read again), 1 another question, 2 none
        qrows = question_rows(rows)
        if not qrows:
            return 2
        print(norm(" ".join(qrows)))
        return {"match": 0, "near": 3, "differs": 1}[pin_match(argv[2], qrows)]
    if argv[1] == "dialog":
        name = dialog(rows)
        if name is None:
            return 1
        print(f"{name} {len(raw)}" if size else name)   # the length: rs_stuck_claude's "did the screen change" (CFG-1022)
        return 0
    if argv[1] in ("questions", "question"):
        q = questions(rows) if argv[1] == "questions" else question(rows)
        if q is None:
            return 1
        print(q)
        return 0
    found = options(rows)
    if not found:
        return 1
    kind, entries, cursor = found
    print(f"kind={kind} n={len(entries)} cursor={cursor}")
    for e in entries:
        print("\t".join(str(x) for x in e))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
