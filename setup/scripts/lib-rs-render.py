#!/usr/bin/env python3
"""lib-rs-render.py — a Claude Code screen replayed from its terminal output (CFG-1023 slice 1; split out of lib-rs-screen.py at the
fleet's 600-line line, the CFG-1768 review).

  render(text, cols=200)  the rows the output draws, top to bottom, right-trimmed. Claude Code 2.1.280 draws with relative cursor
                          moves (CSI A/B/C/D/G), absolute moves (CSI H/f), line and display erases (CSI K/J) and colours (CSI m), and
                          redraws only the lines that change — so the output is replayed on a virtual terminal, never read as a
                          byte stream. OSC sequences (titles) are dropped; a tty's onlcr logs every LF as CR LF, a bare LF is text.
  read_input()            (raw, cols) from stdin: a script(1) log (its "Script started on" line dropped, the width from its
                          COLUMNS="…" header, default 200) or already-rendered text, which passes through `render` unchanged.

Loaded BY FILE from lib-rs-screen.py (python3 -I puts neither the script's directory nor the cwd on sys.path), whose `render` and
`read_input` stay this code; not a verb of its own. Standard library only. Real captures: setup/tests/fixtures/cfg1023/ (test-rs-screen.sh).
"""
import re
import sys
import unicodedata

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
