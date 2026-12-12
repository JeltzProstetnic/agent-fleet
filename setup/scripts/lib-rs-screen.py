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
                                     mcp-server | selector | ask), with the input's length after `size`; exit 1 when none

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
on screen, the number printed is the screen's; the last two of a question are `Type something` — the automatic Other —
and `Chat about this`; ask-review is the `Ready to submit your answers?` page). Library, not an afx verb (afx skips
lib-*). No dependencies beyond the standard library.
"""
import re
import sys
import unicodedata

GUIDES = ("Enter to confirm", "Esc to cancel", "Space to select", "Esc to reject all")
CSI = re.compile(r"\x1b\[([0-?]*)([ -/]*)([@-~])")
OSC = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")


def _width(ch):
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def _num(params, default=1):
    p = params.split(";")[0].lstrip("?<>=")
    return int(p) if p.isdigit() and int(p) > 0 else default


def render(text, cols=200):
    """Replay terminal output on a virtual screen; returns the rows top to bottom, right-trimmed."""
    screen, r, c, saved = {}, 0, 0, (0, 0)
    i, n = 0, len(text)

    def put(ch):
        nonlocal r, c
        w = _width(ch)
        if c + w > cols:
            r, c = r + 1, 0
        row = screen.setdefault(r, {})
        row[c] = ch
        if w == 2:
            row.pop(c + 1, None)
        c += w

    while i < n:
        ch = text[i]
        if ch == "\x1b":
            m = OSC.match(text, i)
            if m:
                i = m.end(); continue
            m = CSI.match(text, i)
            if m:
                params, final = m.group(1), m.group(3)
                if final == "A": r -= _num(params)
                elif final == "B": r += _num(params)
                elif final == "C": c += _num(params)
                elif final == "D": c = max(0, c - _num(params))
                elif final == "G": c = _num(params) - 1
                elif final in "Hf":
                    parts = (params.split(";") + ["1", "1"])[:2]
                    r = (int(parts[0]) if parts[0].isdigit() else 1) - 1
                    c = (int(parts[1]) if parts[1].isdigit() else 1) - 1
                elif final == "K":
                    row, mode = screen.setdefault(r, {}), _num(params, 0) if params else 0
                    for k in [k for k in row if (mode == 0 and k >= c) or (mode == 1 and k <= c) or mode == 2]:
                        del row[k]
                elif final == "J":   # erase in display: 0 (none) cursor → end, 1 start → cursor, 2/3 all (CFG-1377: a shorter
                    mode = _num(params, 0) if params else 0   # redraw that erased below left stale cells before this knew 0/1)
                    if mode in (2, 3):
                        screen.clear()
                    elif mode in (0, 1):
                        row = screen.setdefault(r, {})
                        for k in [k for k in row if (mode == 0 and k >= c) or (mode == 1 and k <= c)]:
                            del row[k]
                        for rr in [rr for rr in screen if (mode == 0 and rr > r) or (mode == 1 and rr < r)]:
                            del screen[rr]
                i = m.end(); continue
            nxt = text[i + 1:i + 2]
            if nxt == "7": saved = (r, c)
            elif nxt == "8": r, c = saved
            i += 3 if nxt in "()*+" and nxt else 2
            continue
        if ch == "\r": c = 0
        elif ch == "\n": r, c = r + 1, 0   # a tty's onlcr logs every LF as CR LF; a bare LF is rendered text
        elif ch == "\b": c = max(0, c - 1)
        elif ch == "\t": c = (c // 8 + 1) * 8
        elif ch >= " " and ch != "\x7f": put(ch)
        i += 1
    if not screen:
        return []
    out = []
    for row_no in range(min(screen), max(screen) + 1):
        row = screen.get(row_no, {})
        line = "".join(row.get(k, " ") for k in range(max(row) + 1)) if row else ""
        out.append(line.rstrip())
    return out


def read_input():
    raw = sys.stdin.buffer.read().decode("utf-8", "replace")
    cols = 200
    m = re.search(r'COLUMNS="(\d+)"', raw[:2000])
    if m:
        cols = int(m.group(1))
    lines = raw.split("\n")
    if lines and lines[0].startswith("Script started on"):
        raw = "\n".join(lines[1:])
    return raw, cols


BOX = re.compile(r"^(\s*)(❯\s+)?\[(✔| )\]\s(.+)$")   # 2: the cursor marker, in front of the box only
TABROW = re.compile(r"^←\s.*→$")
# A ONE-question single-select's lone header row (fixture 16: ` ☐ Pick`). Claude Code's tool schema HINTS a 12-character header,
# but the screen draws the header AS GIVEN: live 2026-12-12 (CFG-1476, fixture 29) a 15-character `☐ Q-AOS-REL-1212c` fell outside
# the `.{0,11}` that stood here, so the question had no anchor, read as "cannot be read", and answer / decline / chat-about all
# refused — the console was the only way out. Any text up to a row's width anchors now; a tab row (`← … →`) never matches.
HEADER1 = re.compile(r"^[☐☒] \S.{0,118}$")
ASK_ITEM = re.compile(r"^(❯ |  )(\d+)\.\s(.*)$")   # an option line; its description sits deeper, never at col 0-2
ASK_BOX = re.compile(r"^\[(✔| )\]\s(.*)$")
ASK_SUBMIT = re.compile(r"^\s*(❯\s+)?Submit$")
ASK_READY = "Ready to submit your answers?"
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
    """(kind, entries, cursor) of the dialog whose guide is the last one on screen, else None."""
    ask = _ask(rows)
    if ask:
        return ask
    gi = max((k for k, line in enumerate(rows) if any(g in line for g in GUIDES)), default=None)
    if gi is None:
        return None
    if "Enter to select" in rows[gi]:   # only AskUserQuestion says this; unread by _ask → refused, never guessed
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
    """An AskUserQuestion dialog that is up — kind ask-single | ask-multi | ask-review — else None.

    Read below the LAST tab row only (an answered question above stays history). Up = its `Enter to select` guide is
    the screen's last line — or only queued-message notices follow it (_trailing_ok, CFG-1292) — or, the review page,
    which has no guide, the numbered lines after `Ready to submit your answers?` end the screen. Options must be
    numbered 1..n in order; anything else is refused, never guessed. The rows under an option are its description;
    the rows under the Other item (the one before `Submit` / the rule, `Type something` until a text is typed) are its
    text wrapped — Claude Code's text input is at most 60 columns wide — and are joined into it (CFG-1322)."""
    a = _anchor(rows)
    if a is None:
        return None
    body = [line for line in rows[a + 1:] if line.strip()]
    gi = max((k for k, line in enumerate(body) if "Enter to select" in line), default=None)
    review = False
    if gi is not None:
        if not _trailing_ok(body[gi + 1:]):
            return None
        lines = body[:gi]
    else:
        ri = max((k for k, line in enumerate(body) if line.strip() == ASK_READY), default=None)
        if ri is None or ri == len(body) - 1 or not all(ASK_ITEM.match(line) for line in body[ri + 1:]):
            return None
        lines, review = body[ri + 1:], True
    items, cursor, boxed, trail = [], None, False, {}
    for line in lines:
        m = ASK_ITEM.match(line)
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
    if not items or cursor is None or [e[0] for e in items] != list(range(1, len(items) + 1)):
        return None
    if not review and len(items) >= 2 and items[-1][3] == "Chat about this" and trail.get(len(items) - 2):
        items[-2][3] = " ".join([items[-2][3], *trail[len(items) - 2]])   # the Other item's wrapped text
    return ("ask-review" if review else "ask-multi" if boxed else "ask-single"), [tuple(e) for e in items], cursor


def _anchor(rows):
    """The row of the last AskUserQuestion tab row or one-question header (`☐ Pick`), else None."""
    tabs = [k for k, line in enumerate(rows) if TABROW.match(line.strip())]
    heads = [k for k, line in enumerate(rows) if HEADER1.match(line.strip())
             and not any(0 < k - t <= 4 for t in tabs)]   # a ☐-led question text right under a tab row (Fable finding 3)
    return max(tabs + heads, default=None)


def questions(rows):
    """How many questions the AskUserQuestion that is up has: the ☐/☒ tabs of its tab row, 1 for a lone header."""
    if not _ask(rows):
        return None
    line = rows[_anchor(rows)].strip()
    return len(re.findall("[☐☒]", line)) if TABROW.match(line) else 1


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
    ask = _ask(rows)
    if not ask or ask[0] == "ask-review":
        return None
    text = []
    for line in rows[_anchor(rows) + 1:]:
        if ASK_ITEM.match(line):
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


GUIDE_RE = re.compile(r"Enter to confirm|Esc to cancel|Space to select|Esc to reject all|Enter to select")
NAMED = (("folder-trust", re.compile(r"Is this a project you created or one you trust|Yes, I trust this folder")),
         ("external-imports", re.compile(r"Allow external CLAUDE\.md file imports")),
         ("mcp-server", re.compile(r"MCP servers? found in this project")))
DIALOG_SPAN = 40   # rows: a named header this far above its guide (or above the screen's end) belongs to the dialog


def dialog(rows):
    """The name of the Claude Code dialog that is UP on the rendered screen, else None (remote-session-lib.sh
    rs_screen_dialog, CFG-1022/1023): the row with the LAST guide, with nothing under it but queued-message notices
    (_trailing_ok — CFG-1292: notices drawn under an open question read as 'no question', and a guide row that lost a
    letter in a partial redraw ('Esc  o cancel') counted its own words as foreign). `ask` when that guide is
    AskUserQuestion's (`Enter to select`), else the named header drawn within DIALOG_SPAN rows above it (folder-trust,
    external-imports, mcp-server), else `selector`. A named header drawn AFTER the last guide — or with no guide drawn
    yet, a partial frame — names the dialog while it stands within DIALOG_SPAN rows of the screen's end."""
    gi = max((k for k, r in enumerate(rows) if GUIDE_RE.search(r)), default=None)
    ni = max(((k, name) for name, pat in NAMED for k, r in enumerate(rows) if pat.search(r)), default=None)
    if ni is not None and (gi is None or ni[0] > gi):
        return ni[1] if len(rows) - ni[0] <= DIALOG_SPAN else None
    if gi is None or not _trailing_ok(rows[gi + 1:]):
        return None
    if "Enter to select" in rows[gi]:
        return "ask"
    return ni[1] if ni is not None and gi - ni[0] <= DIALOG_SPAN else "selector"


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


def main(argv):
    size, pinned = argv[1:] == ["dialog", "size"], len(argv) == 3 and argv[1] == "pinned"
    if not size and not pinned and (len(argv) != 2 or argv[1] not in ("render", "options", "questions", "question", "norm", "pin", "dialog")):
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
