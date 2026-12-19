"""Compact one-line statusline layout (opt-in).

Loaded by statusline-command.sh when ~/.claude/.statusline-layout reads "compact" (or env
STATUSLINE_LAYOUT=compact, which wins over the file). Any exception here makes the caller keep
the classic line, so a broken module can never blank the statusline.

  <project> [<model>] <ctx bar> <used/total k> (<pct>) <persona>     ↻ HH:MM 5h <bar> <pct>  7d <bar> <pct>

One line only: Claude Code draws its own mode line below, so the footer stays two rows high; a
two-line variant pushes the mode line to a third row. Bars use U+1FB86 (upper 7/8 block) for filled
and empty cells: 87.5% of the cell height, top-anchored, so a gap separates them from the row below.

When line 1 does not fit, the steps below are applied cumulatively until it does:
  0 drop cost, claude-swap and GPI   1 drop the bars   2 drop the 5h reset time
  3 drop the token count             4 model -> initial+version (Opus 5.5 -> O5.5)
  5 persona -> initial (colour kept) 6 project -> initials (agent-fleet -> af)
"""
import hashlib
import os
import re
import unicodedata

R = '\033[0m'
BAR_W = 10
# Reserved for the fleet's own project, so a session that can change every other project's
# configuration is recognisable at a glance.
AMBER = 214
# Colours for all other projects. No warm hues, so none can be mistaken for the fleet's amber or for
# the yellow/red context warnings; spaced far enough apart that neighbouring projects stay distinct.
CALM = (33, 44, 78, 141, 176, 153)
ANSI_RE = re.compile(r'\x1b\[[0-9;]*m')


def fleet_dir():
    """The fleet's config repository: $CONFIG_REPO (set in settings env by the installer), else ~/agent-fleet."""
    return os.path.expanduser(os.environ.get('CONFIG_REPO') or '~/agent-fleet')


def fleet_name():
    return os.path.basename(fleet_dir().rstrip('/'))


def vis(s):
    return sum(2 if unicodedata.east_asian_width(c) in 'WF' else 1 for c in ANSI_RE.sub('', s))


def initials(name):
    parts = [p for p in re.split(r'[-_. ]+|(?<=[a-z0-9])(?=[A-Z])', name) if p]
    if len(parts) >= 2:
        return ''.join(p[0] for p in parts).lower()
    return name[:3].lower()


def short_model(name):
    m = re.match(r'([A-Za-z]+)\s+(\d+(?:\.\d+)*)', name)
    return f'{m.group(1)[0].upper()}{m.group(2)}' if m else name


def registered_projects(path):
    """Project names from registry.md's first table (header '| Project |'), in file order; [] if unreadable."""
    names, inside = [], False
    try:
        with open(path) as f:
            lines = f.readlines()
    except OSError:
        return []
    for line in lines:
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if not line.startswith('|'):
            if inside:
                break
            continue
        if cells[0] == 'Project':
            inside = True
        elif inside and cells[0] and not set(cells[0]) <= set('-: '):
            names.append(cells[0])
    return names


def project_colour(name, overrides_path, registry_path=None):
    """Overrides file > fleet amber > registry order (the fleet takes no slot) > md5 hash."""
    try:
        with open(overrides_path) as f:
            for line in f:
                k, _, v = line.strip().partition('=')
                if k == name and v.strip().isdigit():
                    return int(v)
    except OSError:
        pass
    fleet = fleet_name()
    if name == fleet:
        return AMBER
    order = [n for n in registered_projects(registry_path or os.path.join(fleet_dir(), 'registry.md')) if n != fleet]
    if name in order:
        return CALM[order.index(name) % len(CALM)]
    return CALM[int(hashlib.md5(name.encode(), usedforsecurity=False).hexdigest(), 16) % len(CALM)]


CELL = '\U0001FB86'
# Empty cells reuse the filled glyph so both have the same height; only the colour tells them apart.
EMPTY_COLOUR = '\033[38;5;238m'


def bar_cell():
    """The bar glyph: STATUSLINE_BAR_GLYPH (one character, e.g. set per machine in its settings env)
    for a terminal/font without U+1FB86 (e.g. macOS Terminal.app; '▇' is the usual fallback), else CELL."""
    g = os.environ.get('STATUSLINE_BAR_GLYPH', '')
    return g if len(g) == 1 else CELL


def _bar(pct, colour):
    f = min(BAR_W, (pct * BAR_W + 50) // 100)
    c = bar_cell()
    return f'{colour}{c * f}{R}{EMPTY_COLOUR}{c * (BAR_W - f)}{R}'


def _usage_block(s, bars, reset):
    """Right-hand block, one line: '↻ HH:MM 5h <bar> pct  7d <bar> pct'. '' when CC sent no windows."""
    parts = []
    for label, pct, col, rst in (('5h', s.get('five_pct'), s.get('five_colour', ''), s.get('five_reset', '')),
                                 ('7d', s.get('week_pct'), s.get('week_colour', ''), '')):
        if pct is None:
            continue
        txt = ''
        if reset and rst:
            # The reset time goes before the label so that the percentages, the values read most often,
            # stay at fixed positions at the right edge whether or not a reset time is shown.
            txt += f'\033[2m↻ {rst}{R} '
        txt += f'{label} '
        if bars:
            txt += _bar(pct, col) + ' '
        # A one-digit percentage gets one extra blank in every form, so the block keeps the common two-digit
        # width and does not shift when the percentage crosses 10 %; only 100 % is wider.
        if pct < 10:
            txt += ' '
        txt += f'{col}{pct}%{R}'
        parts.append(txt)
    return '  '.join(parts)


def plain_model(name):
    """Drop CC's trailing qualifier: 'Opus 5.5 (1M context)' -> 'Opus 5.5'."""
    return re.sub(r'\s*\([^)]*\)\s*$', '', name) or name


def _left(s, step):
    proj = s['project'] if step < 6 else initials(s['project'])
    if s['project'] == fleet_name():
        # A fixed background keeps the badge readable in both light and dark terminal themes. The text
        # is white because bold ANSI black renders as gray in some terminals (e.g. Windows Terminal).
        badge = f'\033[1;38;2;255;255;255;48;5;{s["project_colour"]}m {proj} {R}'
    else:
        badge = f'\033[1;38;5;{s["project_colour"]}m{proj}{R}'
    model = f'[{plain_model(s["model"])}]' if step < 4 else short_model(plain_model(s['model']))
    c = s['ctx_colour']
    ctx = ''
    if step < 1:
        ctx += _bar(s['pct'], c) + ' '
    ctx += f'{c}{s["used_k"]}k/{s["total_k"]}k ({s["pct"]}%){R}' if step < 3 else f'{c}{s["pct"]}%{R}'
    if s.get('compact_k') is not None and step < 3:
        ctx += f' \033[2m⇣{s["compact_k"]}k{R}'   # implied auto-compaction point
    out = f'{badge} {model} {ctx}'
    if s.get('persona'):
        out += f' {s["persona_colour"]}{s["persona"] if step < 5 else s["persona"][0]}{R}'
    out += s.get('afk', '')
    if step < 0:
        out += s.get('extras', '')
    return out


def render(s, cols, margin=4):
    """s: segment values from statusline-command.sh. Returns the one line to print."""
    s = dict(s)
    s['project_colour'] = project_colour(s['project'], os.path.expanduser('~/.claude/.statusline-colors'))
    avail = cols - margin if cols > 0 else 0
    for step in range(-1, 7):
        left = _left(s, step)
        right = _usage_block(s, bars=step < 1, reset=step < 2)
        need = vis(left) + (2 + vis(right) if right else 0)
        if not avail or need <= avail or step == 6:
            break
    if not right:
        return left
    gap = avail - vis(left) - vis(right) if avail else 1
    return left + ' ' * max(gap, 2) + right
