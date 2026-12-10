"""Terminal output as the console shows it (CFG-1378, inside CFG-1380 — the DEV: "some code excerpts that the original console
shows diff colored are shown black and white in the afos console"). Claude Code keeps the SGR colours of a tool's output
(pytest, git, ls …) and draws them; every other escape moves a cursor or sets a title and shows nothing. parse(text) turns
output into lines of styled runs: [[text, style | None], …] per line, where style is a dict of
  fg / bg: 0–15 (the sixteen named colours; the page maps them to classes) or "#rrggbb" (256-colour and truecolour),
  b (bold), d (dim), i (italic), u (underline), s (strikethrough), inv (inverse) — each 1 when set.
Every other escape is dropped (CSI cursor moves; ESC[nC becomes n spaces, as a terminal shows it; OSC titles; an OSC 8 link
keeps its text), a carriage return keeps what was drawn last on its line, other control characters go. No run ever holds an
ESC. Measured 2026-12-08 over 400 real transcripts: SGR 0/1/2/3/4/9/22–24/30–37/38;5/38;2/39/40–49/90–97, CSI h l C H B G r J
K u c, OSC 8 and OSC 0."""
import re

_TOKEN = re.compile(r"\x1b\[([0-9;:?<=>]*)([ -/]*)([@-~])"          # CSI: params, intermediates, final
                    r"|\x1b\](\d*);?([^\x07\x1b]*)(?:\x07|\x1b\\)"     # OSC, ended by BEL or ST
                    r"|\x1b[@-Z\\-_]"                                    # any other two-byte escape
                    r"|\x1b")                                            # a stray ESC
_CTRL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")   # control characters a terminal does not print (\t stays, \r is _overwrite's)
_CUBE = (0, 95, 135, 175, 215, 255)


def _hex(r, g, b):
    return "#%02x%02x%02x" % (max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))


def colour256(n):
    """A 256-colour index as the page shows it: 0–15 stay named (a class), the cube and the greys become #rrggbb."""
    if n < 16:
        return n
    if n < 232:
        n -= 16
        return _hex(_CUBE[n // 36], _CUBE[(n // 6) % 6], _CUBE[n % 6])
    v = 8 + (n - 232) * 10
    return _hex(v, v, v)


def _sgr(params, st):
    """Apply one SGR's parameters to the style dict `st` (in place)."""
    ps = [int(p) if p.isdigit() else 0 for p in re.split(r"[;:]", params)] if params else [0]
    i = 0
    while i < len(ps):
        p = ps[i]
        if p == 0:
            st.clear()
        elif p in (1, 2, 3, 4, 9, 7):
            st[{1: "b", 2: "d", 3: "i", 4: "u", 9: "s", 7: "inv"}[p]] = 1
        elif p == 22:
            st.pop("b", None), st.pop("d", None)
        elif p in (23, 24, 29, 27):
            st.pop({23: "i", 24: "u", 29: "s", 27: "inv"}[p], None)
        elif 30 <= p <= 37 or 90 <= p <= 97:
            st["fg"] = p - 30 if p < 90 else p - 90 + 8
        elif 40 <= p <= 47 or 100 <= p <= 107:
            st["bg"] = p - 40 if p < 100 else p - 100 + 8
        elif p in (39, 49):
            st.pop("fg" if p == 39 else "bg", None)
        elif p in (38, 48) and i + 1 < len(ps):
            key = "fg" if p == 38 else "bg"
            if ps[i + 1] == 5 and i + 2 < len(ps):
                st[key] = colour256(ps[i + 2])
                i += 2
            elif ps[i + 1] == 2 and i + 4 < len(ps):
                st[key] = _hex(ps[i + 2], ps[i + 3], ps[i + 4])
                i += 4
        i += 1


def _push(line, text, st):
    if not text:
        return
    text = _CTRL.sub("", text)
    if not text:
        return
    style = dict(st) or None
    if line and line[-1][1] == style:
        line[-1][0] += text
    else:
        line.append([text, style])


def _overwrite(line):
    """A carriage return inside a line: what a terminal ends up showing is what was drawn after the last one."""
    out = []
    for text, style in line:
        if "\r" in text:
            out = []
            text = text.rsplit("\r", 1)[1]
        if text:
            out.append([text, style])
    return out


def parse(text):
    """Lines of styled runs. The style carries over line breaks, as a terminal's does."""
    text = str(text or "").replace("\r\n", "\n")
    lines, st = [[]], {}

    def put(chunk):
        parts = chunk.split("\n")
        _push(lines[-1], parts[0], st)
        for p in parts[1:]:
            lines.append([])
            _push(lines[-1], p, st)

    pos = 0
    for m in _TOKEN.finditer(text):
        put(text[pos:m.start()])
        csi, inter, final = m.group(1), m.group(2), m.group(3)
        if final == "m" and not inter and not (csi or "").startswith(("?", "<", "=", ">")):
            _sgr(csi, st)
        elif final == "C" and not inter:   # cursor forward: the gap a terminal leaves
            put(" " * (int(csi) if (csi or "").isdigit() else 1))
        pos = m.end()   # everything else (cursor moves, modes, OSC titles, the OSC 8 brackets of a link) shows nothing
    put(text[pos:])
    return [_overwrite(l) for l in lines]


def plain(text):
    """The output without any escape — what a text-only reader gets."""
    return "\n".join("".join(t for t, _ in l) for l in parse(text))
