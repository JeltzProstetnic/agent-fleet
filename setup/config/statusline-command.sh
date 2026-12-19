#!/bin/bash
# Context usage statusline for Claude Code
# Shows: project [Model] ▓▓▓▓░░░░░░ 108k/200k (54%) $12.34 {persona} 5h ▓▓░░░░░░░░ 23% ↻14:05
# The 5h segment (rolling usage window) appears only when CC supplies rate_limits.five_hour.
# Color: green <50%, cyan 50-59%, orange 60-69%, yellow 70-79%, red 80%+
# Persona indicator reads from ~/.claude/.active-persona (written by Claude)
input=$(cat)
# The opt-in compact layout module (statusline_compact.py) is loaded from beside this script.
# Only when $0 is the script file itself (not 'bash -c' text), so the module is never looked up elsewhere.
STATUSLINE_DIR=''
[ -f "$0" ] && STATUSLINE_DIR="$(dirname "$(readlink -f "$0")")"
export STATUSLINE_DIR
python3 -c "
import json, sys, os

# Persona colors (ANSI), read from the Color field of each '### <Name>' block in
# foundation/personas.md and personas.local.md, so any configured persona is coloured.
COLOR_ANSI = {
    'black': '\033[30m', 'red': '\033[31m', 'green': '\033[32m', 'yellow': '\033[33m',
    'blue': '\033[34m', 'magenta': '\033[35m', 'cyan': '\033[36m', 'white': '\033[37m',
    'bright-red': '\033[91m', 'bright-green': '\033[92m', 'bright-yellow': '\033[93m',
    'bright-blue': '\033[94m', 'bright-magenta': '\033[95m', 'pink': '\033[95m',
    'bright-cyan': '\033[96m', 'bright-white': '\033[97m', 'orange': '\033[38;5;208m',
}
def load_persona_colors():
    colors, base = {}, os.path.expanduser('~/.claude/foundation')
    for fn in ('personas.md', 'personas.local.md'):
        name = None
        try:
            lines = open(os.path.join(base, fn)).read().splitlines()
        except Exception:
            continue
        for line in lines:
            t = line.strip()
            if t.startswith('### '):
                name = t[4:].strip()
            elif name and t.startswith('- **Color**:'):
                c = t.split(':', 1)[1].strip().lower()
                if c in COLOR_ANSI:
                    colors[name] = COLOR_ANSI[c]
    return colors
PERSONA_COLORS = load_persona_colors()

# GPI helpers (CFG-863). The state file is machine-global and written by gpi.sh under
# flock. A renderer that read it unlocked and wrote a whole dict back lost whatever gpi.sh
# changed in between (B); a plain open('w') showed readers a torn file (D).
def _atomic_json(path, obj):
    tmp = path + '.tmp.' + str(os.getpid())
    with open(tmp, 'w') as tf:
        tf.write(json.dumps(obj))
    os.replace(tmp, path)

def _gpi_commit(path, done_ids, now_ts):
    # Re-read UNDER the lock, apply only this renderer's two mutations to the fresh copy
    # (mark log-detected completions, drop completions older than 60 s), replace atomically.
    import fcntl as _fc
    with open(path + '.lock', 'w') as lk:
        _fc.flock(lk, _fc.LOCK_EX)
        with open(path) as sf:
            fresh = json.loads(sf.read())
        fops = fresh.get('ops', {})
        for k in done_ids:
            if k in fops and not fops[k].get('completed_at'):
                fops[k].update({'pct': 100, 'detail': 'DONE', 'completed_at': int(now_ts)})
        for k in [k for k, v in fops.items() if v.get('completed_at') and now_ts - v['completed_at'] > 60]:
            del fops[k]
        fresh['ops'] = fops
        fresh['updated'] = int(now_ts)
        _atomic_json(path, fresh)
        _fc.flock(lk, _fc.LOCK_UN)

def _gpi_tmux_sessions():
    # Live tmux session names; None when tmux cannot be asked. No server at all means every
    # recorded session is gone; any other failure proves nothing (treated as unknown).
    try:
        import subprocess as _sp
        r = _sp.run(['tmux', 'list-sessions', '-F', '#{session_name}'],
                    capture_output=True, text=True, timeout=2)
    except Exception:
        return None
    if r.returncode == 0:
        return set(r.stdout.split('\n'))
    if 'no server running' in r.stderr or 'No such file or directory' in r.stderr:
        return set()
    return None

# Model → context-window override. CC has two SKUs per model: the 200k
# default (e.g., 'Opus 4.7') and the 1M opt-in variant (display_name
# 'Opus 4.7 (1M context)', model ID '...[1m]'). Plain names are 200k —
# trust CC's reported value there. Only override when CC's value looks
# wrong for the 1M variants.
MODEL_WINDOWS = {
    'Opus 5 (1M context)':     1000000,
    'Opus 4.7 (1M context)':   1000000,
    'Opus 4.6 (1M context)':   1000000,
    'Sonnet 4.6 (1M context)': 1000000,
    'Sonnet 4.5 (1M context)': 1000000,
}

try:
    d = json.loads(sys.stdin.read())
    model = d.get('model', {}).get('display_name', '?')
    cw = d.get('context_window') or {}
    pct = cw.get('used_percentage') or 0
    win_override = MODEL_WINDOWS.get(model)
    # Local-model mode (afleet CFG-506). CC reports the alias as the model name and
    # no context_window_size, so the fallback below would size a 16k session against
    # 1,000,000 and show it as 2% used when it is nearly exhausted. afleet exports the
    # PINNED context from local-models.conf — that is the only trustworthy number.
    _lm = os.environ.get('AFLEET_LOCAL_MODEL') or ''
    _lctx = os.environ.get('AFLEET_LOCAL_CTX') or ''
    if _lm:
        model = 'LOCAL ' + _lm
        if _lctx.isdigit() and int(_lctx) > 0:
            win_override = int(_lctx)
    win_size = win_override or cw.get('context_window_size') or 1000000
    cu = cw.get('current_usage') or {}
    input_tokens = (cu.get('input_tokens') or 0) + (cu.get('cache_creation_input_tokens') or 0) + (cu.get('cache_read_input_tokens') or 0)
    # CC's used_percentage is not a full-window figure: with a window override it is computed
    # against CC's (wrong) reported window, and since CC 2.1.336 it counts against the AUTO-COMPACT
    # window (about 400K on 1M models when that is active). So whenever token counts exist, the fill
    # is tokens / win_size on every runtime; CC's pct is only the fallback without token counts.
    cc_pct = pct
    if input_tokens > 0:
        used_k = input_tokens // 1000
        pct = (input_tokens / win_size) * 100
    elif pct > 0:
        used_k = int(win_size * pct / 100000)
    else:
        used_k = 0
    # Implied compaction point = tokens / CC's pct. Shown as a ⇣ marker only when it is
    # clearly below the full window, and only from 5% CC pct up: below that the integer pct makes
    # the estimate too coarse (2% ± 0.5 spans 320k-533k at 8k tokens).
    compact_k = None
    if input_tokens > 0 and cc_pct >= 5:
        _implied = input_tokens * 100 / cc_pct
        if _implied < 0.9 * win_size:
            compact_k = int(round(_implied / 10000.0)) * 10 or None
    # Round half-up and fill from the rounded value, as for the 5h bar: floor division
    # left the bar empty below 10%.
    pct_int = int(pct + 0.5)
    total_k = win_size // 1000
    bar_w = 10
    filled = min(bar_w, (pct_int * bar_w + 50) // 100)
    empty = bar_w - filled
    def band_colour(p):
        if p >= 80:
            return '\033[31m'        # red
        if p >= 70:
            return '\033[93m'        # bright yellow
        if p >= 60:
            return '\033[38;5;208m'  # orange (256-color)
        if p >= 50:
            return '\033[36m'        # cyan (first warning)
        return '\033[32m'            # green
    c = band_colour(pct_int)
    r = '\033[0m'
    dim = '\033[2m'
    bar = '\u2593' * filled + '\u2591' * empty

    # 5-hour rolling usage window. CC passes rate_limits.five_hour.{used_percentage,
    # resets_at} for claude.ai plan sessions only (null/absent for API key, Bedrock,
    # Vertex), so the segment is omitted when there is nothing to show. Same bar and
    # colour bands as the context bar; reset time shown as local HH:MM. Rendered as the
    # rightmost segment. CC sends one decimal (round(utilization*1000)/10): round it
    # half-up, and fill from the rounded value so bar and number agree (floor division
    # left the bar empty below 10%).
    five_str = ''
    five_pct = None
    five_reset_hm = ''
    rl = d.get('rate_limits')
    fh = (rl.get('five_hour') if isinstance(rl, dict) else None) or {}
    if not isinstance(fh, dict): fh = {}
    try:
        five_pct = max(0, min(100, int(float(fh['used_percentage']) + 0.5)))
    except Exception:
        five_pct = None  # absent or malformed: omit the segment, keep the context bar
    if five_pct is not None:
        f_filled = (five_pct * bar_w + 50) // 100
        reset_str = ''
        ra = fh.get('resets_at')
        try:
            import datetime as _dt
            ts = None
            if isinstance(ra, (int, float)):
                ts = _dt.datetime.fromtimestamp(ra)
            elif isinstance(ra, str) and ra:
                ts = _dt.datetime.fromisoformat(ra.replace('Z', '+00:00')).astimezone()
            if ts:
                five_reset_hm = ts.strftime('%H:%M')
                reset_str = ' ' + dim + '\u21bb ' + five_reset_hm + r
        except Exception:
            pass
        five_str = (' 5h ' + band_colour(five_pct) + '\u2593' * f_filled + '\u2591' * (bar_w - f_filled)
                    + ' ' + str(five_pct) + '%' + r + reset_str)

    # Terminal width for right-aligning the 5h segment. The JSON payload has no width, but
    # CC sets COLUMNS for the statusline command (measured live on 2.1.303: 209). Order:
    # STATUSLINE_WIDTH override (0 disables alignment), then COLUMNS, then the controlling
    # terminal. The source is recorded in the sidecar as cols_src.
    def term_width():
        v = (os.environ.get('STATUSLINE_WIDTH') or '').strip()
        if v:
            return (int(v) if v.isdigit() else 0), 'STATUSLINE_WIDTH'
        v = (os.environ.get('COLUMNS') or '').strip()
        if v.isdigit() and int(v) > 0:
            return int(v), 'COLUMNS'
        try:
            fd = os.open('/dev/tty', os.O_RDONLY)
            try:
                return os.get_terminal_size(fd).columns, 'tty'
            finally:
                os.close(fd)
        except Exception:
            return 0, 'none'
    cols, cols_src = term_width()
    try:
        right_margin = int(os.environ.get('STATUSLINE_RIGHT_MARGIN') or 4)
    except ValueError:
        right_margin = 4

    # Project name from workspace
    project_dir = d.get('workspace', {}).get('project_dir', '')
    project = os.path.basename(project_dir) if project_dir else '?'
    project_str = f'{dim}{project}{r}'

    # Cost — opt-in only (subscription users don't need it). Set STATUSLINE_SHOW_COST=1 for API billing.
    cost_str = ''
    if os.environ.get('STATUSLINE_SHOW_COST') == '1':
        cost = d.get('cost', {}).get('total_cost_usd', 0)
        cost_str = f' \${cost:.2f}' if cost and cost > 0 else ''

    # Read active persona
    persona_str = ''
    persona_name, persona_col = '', ''
    persona_file = os.path.expanduser('~/.claude/.active-persona')
    try:
        with open(persona_file) as f:
            name = f.read().strip()
        if name:
            pc = PERSONA_COLORS.get(name, '\033[36m')  # default cyan
            persona_str = f' {pc}{name}{r}'
            persona_name, persona_col = name, pc
    except FileNotFoundError:
        pass

    # AFK mode indicator
    afk_str = ''
    afk_marker = os.path.expanduser('~/.afd-afk')
    if os.path.exists(afk_marker):
        afk_str = f' \033[91m[AFK]\033[0m'

    # claude-swap account segment. setup/scripts/cswap-poll.sh writes the state every minute:
    # active account alias + its 7-day %, and a pending switch proposal as ' → <alias>?'.
    cswap_str = ''
    try:
        _cs = os.path.join(os.environ.get('XDG_STATE_HOME') or os.path.expanduser('~/.local/state'), 'cswap-fleet')
        with open(os.path.join(_cs, 'status.json')) as f:
            _st = json.load(f)
        _acc = {a.get('number'): a for a in _st.get('accounts', [])}
        def _label(a): return a.get('alias') or (a.get('email') or '?').split('@')[0]
        _act = _acc.get(_st.get('activeAccountNumber'))
        # A cswap session (CLAUDE_CONFIG_DIR = .../claude-swap/sessions/<n>-<slug>) runs on account n.
        # A hot-swap store (CLAUDE_SECURESTORAGE_CONFIG_DIR, CFG-922) decides the account when present.
        _store = os.environ.get('CLAUDE_SECURESTORAGE_CONFIG_DIR') or ''
        _sess = os.path.realpath(_store) if _store else (os.environ.get('CLAUDE_CONFIG_DIR') or '')
        _sn = os.path.basename(_sess.rstrip('/')).split('-', 1)[0] if '/claude-swap/sessions/' in _sess else ''
        if _sn.isdigit():
            _act = _acc.get(int(_sn)) or _act
        if _act:
            _w = ((_act.get('usage') or {}).get('sevenDay') or {}).get('pct')
            _p = int(float(_w) + 0.5) if _w is not None else None
            cswap_str = (' ⇄ ' + (band_colour(_p) if _p is not None else '') + _label(_act)
                         + (' ' + str(_p) + '%' if _p is not None else '')
                         + (' (session)' if _sn.isdigit() else '') + r)
            try:
                if _sn.isdigit():
                    raise LookupError  # a default-switch proposal does not concern this session
                with open(os.path.join(_cs, 'pending.json')) as f:
                    _pd = json.load(f)
                cswap_str += ' \033[93m→ ' + _label(_acc.get(_pd.get('number')) or _pd) + '?' + r
            except Exception:
                pass
    except Exception:
        cswap_str = ''

    # 7-day weekly usage from CC's own data. CC passes rate_limits.seven_day.{used_percentage,
    # resets_at} for plan sessions; shown as ' 7d NN%' only when no claude-swap segment is, so a
    # machine without claude-swap still sees the weekly figure (2026-11-24).
    week_str = ''
    if not cswap_str:
        try:
            sd = rl.get('seven_day') if isinstance(rl, dict) else None
            if isinstance(sd, dict):
                wp = max(0, min(100, int(float(sd['used_percentage']) + 0.5)))
                week_str = ' ' + band_colour(wp) + '7d ' + str(wp) + '%' + r
        except Exception:
            week_str = ''

    # GPI (Grind Progress Indicator) — reads state file from gpi.sh
    gpi_str = ''
    gpi_path = os.path.expanduser('~/.claude/.gpi-state.json')
    gpi_completed_path = os.path.expanduser('~/.claude/.gpi-completed.json')
    if os.path.exists(gpi_path):
        try:
            import time as _t, re as _re
            with open(gpi_path) as f:
                gpi = json.loads(f.read())
            ops = gpi.get('ops', {})
            gpi_updated = gpi.get('updated', 0)
            now = _t.time()
            age = now - gpi_updated
            # Staleness: also check log file mtimes — active logs prevent dimming
            log_fresh = False
            for opv in ops.values():
                lp = opv.get('log_path')
                if lp and os.path.exists(lp):
                    try:
                        log_age = now - os.path.getmtime(lp)
                        if log_age < 600:
                            log_fresh = True
                    except Exception:
                        pass
            # CFG-863 (display): no age gate. An unfinished op stays visible (dimmed when quiet)
            # until it completes or its recorded tmux session is gone — before, every op
            # vanished after 600 s of quiet while still registered, and a long quiet job read
            # as 'nothing running'.
            if ops:
                dp = '\033[2m' if (age > 300 and not log_fresh) else ''
                done_ids = []
                # Enrich ops that have log_path — parse live progress from log file
                for opk, opv in list(ops.items()):
                    lp = opv.get('log_path')
                    if lp and os.path.exists(lp) and not opv.get('completed_at'):
                        try:
                            with open(lp, 'rb') as lf:
                                lf.seek(0, 2)
                                sz = lf.tell()
                                lf.seek(max(0, sz - 2000))
                                chunk = lf.read().decode('utf-8', errors='ignore')
                            lines = chunk.replace('\r', '\n').strip().split('\n')
                            last = lines[-1].strip() if lines else ''
                            if 'RSYNC COMPLETE' in last or 'RSYNC DONE' in last:
                                opv['pct'] = 100
                                opv['detail'] = 'DONE'
                                # Mark as completed in state for auto-cleanup (committed below)
                                opv['completed_at'] = int(now)
                                done_ids.append(opk)
                                # Write notification sidecar
                                notif = [{'id': opk, 'label': opv.get('label', opk), 'completed_at': int(now)}]
                                try:
                                    if os.path.exists(gpi_completed_path):
                                        with open(gpi_completed_path) as nf:
                                            existing = json.loads(nf.read())
                                        notif = existing + notif
                                    _atomic_json(gpi_completed_path, notif)
                                except Exception:
                                    pass
                            else:
                                # Parse ir-chk=M/T from any recent line for overall progress
                                irchk_m = None
                                for ln in reversed(lines):
                                    m = _re.search(r'ir-chk=(\d+)/(\d+)', ln)
                                    if m:
                                        remaining, total = int(m.group(1)), int(m.group(2))
                                        if total > 0:
                                            opv['pct'] = int((total - remaining) * 100 / total)
                                        irchk_m = m
                                        break
                                # Extract speed — last token matching */s pattern, integer precision
                                spd = ''
                                for ln in reversed(lines):
                                    parts_l = ln.split()
                                    speeds = [x for x in parts_l if '/s' in x]
                                    if speeds:
                                        raw_spd = speeds[-1]
                                        sm = _re.match(r'([\d.]+)(.*)', raw_spd)
                                        if sm:
                                            spd = str(int(float(sm.group(1)))) + sm.group(2)
                                        else:
                                            spd = raw_spd
                                        break
                                # Detail: only speed (no raw bytes, no duplicate pct)
                                opv['detail'] = spd if spd else None
                        except Exception:
                            pass
                # Filter: hide completed ops older than 60 s, and unfinished ops whose recorded
                # tmux session no longer exists (one tmux call, exact names — CFG-863). The
                # renderer only hides those; 'gpi clear --dead' (SessionEnd) removes them.
                # 10 s grace after 'started': tmux-launch registers the op before the session exists.
                live = None
                if any(v.get('tmux_session') and not v.get('completed_at') for v in ops.values()):
                    live = _gpi_tmux_sessions()
                visible_ops = {}
                expired = False
                for opk, opv in ops.items():
                    ca = opv.get('completed_at')
                    ts = opv.get('tmux_session')
                    young = (now - (opv.get('started') or now)) <= 10
                    if ca and (now - ca) > 60:
                        expired = True
                    elif opv.get('kind') == 'service':
                        pass  # CFG-1100: a server is not a job; gpi status still lists it
                    elif not ca and ts and live is not None and ts not in live and not young:
                        pass
                    else:
                        visible_ops[opk] = opv
                # Write back (log-detected completions, expired entries): re-read under the
                # lock and replace atomically — never this unlocked snapshot (CFG-863 B/D).
                if done_ids or expired:
                    try:
                        _gpi_commit(gpi_path, done_ids, now)
                    except Exception:
                        pass
                active = list(visible_ops.values())
                count = len(active)
                if count == 1:
                    op = active[0]
                    si, st = op.get('seq_index'), op.get('seq_total')
                    is_done = op.get('completed_at') is not None
                    if is_done:
                        p = 'DONE'
                    elif op.get('pct') is not None:
                        p = str(op.get('pct')) + '%'
                    else:
                        p = '...'
                    lbl = op.get('label', '?')
                    dtl = ' ' + op['detail'] if op.get('detail') else ''
                    done_c = '\033[32m' if is_done else '\033[36m'
                    if si and st:
                        gpi_str = ' ' + dp + done_c + '[' + str(si) + '/' + str(st) + ' ' + lbl + ' ' + p + ']' + r
                    else:
                        gpi_str = ' ' + dp + done_c + '[' + lbl + ' ' + p + dtl + ']' + r
                elif count > 1:
                    # Show only the single largest/slowest op with +N suffix
                    # Rank by pct (highest first), tie-break by started (oldest first = longest running)
                    def _sort_key(o):
                        p = o.get('pct') if o.get('pct') is not None else 0
                        s = o.get('started') or 0
                        return (-p, s)
                    ranked = sorted(active, key=_sort_key)
                    op = ranked[0]
                    others = count - 1
                    is_done = op.get('completed_at') is not None
                    if is_done:
                        p = 'DONE'
                    elif op.get('pct') is not None:
                        p = str(op.get('pct')) + '%'
                    else:
                        p = '...'
                    lbl = op.get('label', '?')
                    dtl = ' ' + op['detail'] if op.get('detail') else ''
                    done_c = '\033[32m' if is_done else '\033[36m'
                    suffix = ' +' + str(others) if others > 0 else ''
                    gpi_str = ' ' + dp + done_c + '[' + lbl + ' ' + p + dtl + suffix + ']' + r
        except Exception:
            pass

    # Send heartbeat to AFD server if session lock is active (CFG-101)
    session_id = os.environ.get('AFLEET_SESSION_ID', '')
    afd_token = os.environ.get('AFD_TOKEN', '')
    if session_id and afd_token and project != '?':
        try:
            import subprocess
            # No default server: a bearer token goes only where AFD_URL points.
            afd_url = os.environ.get('AFD_URL', '')
            if afd_url:
                subprocess.Popen(
                    ['curl', '-sf', '-X', 'PATCH',
                     f'{afd_url}/api/locks/{project}',
                     '-H', 'Content-Type: application/json',
                     '-H', f'Authorization: Bearer {afd_token}',
                     '-d', '{\"heartbeat\":true}'],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
                )
        except Exception:
            pass

    # Write context budget sidecar for agent self-awareness.
    # Keyed by session id (CFG-458): a single shared path is last-writer-wins
    # across concurrent sessions, so the hook would inject another session's
    # numbers. No sidecar at all is better than someone else's.
    cc_session = d.get('session_id') or ''
    sidecar_dir = os.environ.get('CONTEXT_BUDGET_DIR', os.path.expanduser('~/.claude'))
    sidecar_path = os.environ.get('CONTEXT_BUDGET_PATH', '')
    if not sidecar_path and cc_session:
        sidecar_path = os.path.join(sidecar_dir, '.context-budget-' + cc_session + '.json')
    if sidecar_path:
        try:
            import json as j2, glob as _glob, time as _time
            # Prune sidecars from dead sessions — only on this session's first
            # write, so the scan costs nothing on subsequent statusline refreshes.
            if not os.path.exists(sidecar_path):
                cutoff = _time.time() - 2 * 86400
                for old in _glob.glob(os.path.join(sidecar_dir, '.context-budget-*.json')):
                    try:
                        if os.path.getmtime(old) < cutoff:
                            os.remove(old)
                    except Exception:
                        pass
            budget = {'pct': pct_int, 'remaining': 100 - pct_int, 'size': win_size, 'used_k': used_k}
            if compact_k is not None:
                budget['compact_pct'] = int(cc_pct + 0.5)
            if five_pct is not None:
                budget['five_hour_pct'] = five_pct
            budget['cols'] = cols
            budget['cols_src'] = cols_src
            j2.dump(budget, open(sidecar_path, 'w'))
        except Exception:
            pass

    compact_str = f' {dim}⇣{compact_k}k{r}' if compact_k is not None else ''
    core = f'{project_str} [{model}] {c}{bar} {used_k}k/{total_k}k ({pct_int}%){r}{compact_str}'
    tail = f'{cost_str}{persona_str}{afk_str}{cswap_str}{week_str}{gpi_str}'
    left = core + tail
    line = left
    if five_str:
        import re as _re2
        right = five_str.lstrip(' ')
        import unicodedata as _ud
        vis = lambda s: sum(2 if _ud.east_asian_width(c) in 'WF' else 1 for c in _re2.sub(r'\x1b\[[0-9;]*m', '', s))
        # Too long for the terminal: CC would truncate the END and drop the 5h segment (a long GPI
        # label did, 2026-11-07). Shorten the optional tail (cost, persona, AFK, account, GPI) instead,
        # keeping its ANSI codes intact; the core (project, model, context bar) is never cut.
        def _vis_cut(s, n):
            out, w, i = [], 0, 0
            while i < len(s):
                m = _re2.match(r'\x1b\[[0-9;]*m', s[i:])
                if m:
                    out.append(m.group(0)); i += len(m.group(0)); continue
                cw = 2 if _ud.east_asian_width(s[i]) in 'WF' else 1
                if w + cw > n:
                    break
                out.append(s[i]); w += cw; i += 1
            return ''.join(out)
        avail = cols - right_margin - vis(right) - 2 if cols > 0 else 0
        if cols > 0 and vis(left) > avail:
            room = avail - vis(core) - 1
            left = core + (_vis_cut(tail, room) + r + '…' if room >= 4 else '')
        pad = cols - right_margin - vis(left) - vis(right) if cols > 0 else 0
        line = left + (' ' * pad if pad >= 2 else ' ') + right  # too narrow or no width: one space
    # Opt-in compact layout (statusline_compact.py): switched on by the file
    # ~/.claude/.statusline-layout reading compact; env STATUSLINE_LAYOUT wins over the file.
    # Any failure keeps the classic line built above.
    try:
        _lay = os.environ.get('STATUSLINE_LAYOUT', '').strip()
        if not _lay:
            try:
                with open(os.path.expanduser('~/.claude/.statusline-layout')) as _lf:
                    _lay = _lf.read().strip()
            except OSError:
                _lay = ''
        # The module is loaded only from the script's own directory, never from a relative path
        # (that would resolve against the working directory, i.e. the project).
        _sdir = os.environ.get('STATUSLINE_DIR', '')
        if _lay == 'compact' and os.path.isabs(_sdir):
            import importlib.util as _iu
            _sd = (rl.get('seven_day') if isinstance(rl, dict) else None) or {}
            _wp = None
            if isinstance(_sd, dict) and _sd.get('used_percentage') is not None:
                try:  # a bad seven_day value drops only the 7d segment
                    _wp = max(0, min(100, int(float(_sd['used_percentage']) + 0.5)))
                except (TypeError, ValueError):
                    pass
            # This process lives for one render, so a bytecode cache saves nothing; writing one would
            # leave a __pycache__ directory in the user's config directory.
            sys.dont_write_bytecode = True
            _spec = _iu.spec_from_file_location('statusline_compact', os.path.join(_sdir, 'statusline_compact.py'))
            _mod = _iu.module_from_spec(_spec)
            _spec.loader.exec_module(_mod)
            line = _mod.render({
                'project': project, 'model': model, 'pct': pct_int, 'used_k': used_k, 'total_k': total_k,
                'compact_k': compact_k,
                'ctx_colour': c, 'persona': persona_name, 'persona_colour': persona_col, 'afk': afk_str,
                'extras': cost_str + cswap_str + gpi_str,
                'five_pct': five_pct, 'five_colour': band_colour(five_pct) if five_pct is not None else '',
                'five_reset': five_reset_hm,
                'week_pct': _wp, 'week_colour': band_colour(_wp) if _wp is not None else '',
            }, cols, right_margin)
    except Exception:
        pass
    sys.stdout.write(line + '\n')
except Exception:
    sys.stdout.write('[?] ...\n')
" <<< "$input"
