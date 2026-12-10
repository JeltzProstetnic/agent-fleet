"""The console's status line (CFG-1271, UN-129 — the DEV: "its status line is not showing most of the info we show here (project
name is shown, then model is missing, exact session token use (gpi) is missing, exact account weekly token use is missing,
… exact 5h window numbers and bar and reset time is missing").

Two read-only sources, composed into the numbers a session's console shows at its bottom (static/constatus.js draws them in
the real statusline's order and words):
  ~/.claude/.context-budget-<sid>.json   the statusline's whole per-session sidecar — pct, used_k, size and, since CFG-1271,
                                         model, used_tokens, five_hour_pct/_reset/_resets_at, seven_day_pct/_resets_at,
                                         account (statusline-command.sh writes it on every refresh)
  ~/.local/state/cswap-fleet/status.json cswap's accounts: each one's weekly window and 5-hour window (nightcare.accounts)
Precedence: the session's own figures (the sidecar) over cswap's poll of the account; cswap adds the alias, the reset clock,
the countdown and the pace when the sidecar has none. An absent number stays None (the page shows a dash), a window nobody
reports is None (the page shows no segment) — never 0. Numbers only; nothing of a transcript."""
import json
import os
import re
import time

from . import nightcare

_SID = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def _int(v):
    return v if isinstance(v, int) and not isinstance(v, bool) else None


def _str(v):
    return v if isinstance(v, str) and v else None


def read_sidecar(d, sid):
    """The statusline's per-session sidecar, every key validated (an unusable value is None); None when there is no file,
    no usable context percentage, or the id is not a session id."""
    if not sid or not _SID.match(str(sid)):
        return None
    try:
        with open(os.path.join(d, f".context-budget-{sid}.json"), encoding="utf-8") as fh:
            j = json.load(fh)
    except (OSError, ValueError):
        return None
    if not isinstance(j, dict) or _int(j.get("pct")) is None:
        return None
    return {"pct": j["pct"], "used_k": _int(j.get("used_k")), "size": _int(j.get("size")), "used_tokens": _int(j.get("used_tokens")),
            "model": _str(j.get("model")), "five_hour_pct": _int(j.get("five_hour_pct")), "five_hour_reset": _str(j.get("five_hour_reset")),
            "five_hour_resets_at": _int(j.get("five_hour_resets_at")), "seven_day_pct": _int(j.get("seven_day_pct")),
            "seven_day_resets_at": _int(j.get("seven_day_resets_at")), "account": _str(j.get("account"))}


def _clock(epoch, fmt="%b %-d %H:%M"):
    """An epoch as the local clock cswap writes it ("Dec 8 21:59"; the 5-hour window's "07:33"), or None."""
    return time.strftime(fmt, time.localtime(epoch)) if isinstance(epoch, int) else None


def _accounts(status):
    if not isinstance(status, dict) or not isinstance(status.get("accounts"), list):
        return []
    return nightcare.accounts({**status, "accounts": [a for a in status["accounts"] if isinstance(a, dict)]})


# CFG-1380 (the DEV: "the afos console still doesnt show the afk shortcut in its statusline", "even though i did the switch via
# afos menu"): the marks statusline-command.sh shows after the context bar, read from the files the script reads, on every
# request — so a switch from any path (a console's `afk`, Telegram, the AFOS menu: all write ~/.afd-afk) shows at the next poll.
# A persona's colour is the Color of its personas.md block as the script maps it; the sixteen-colour index (or #rrggbb).
_PERSONA_FG = {"black": 0, "red": 1, "green": 2, "yellow": 3, "blue": 4, "magenta": 5, "cyan": 6, "white": 7, "bright-red": 9,
               "bright-green": 10, "bright-yellow": 11, "bright-blue": 12, "bright-magenta": 13, "pink": 13, "bright-cyan": 14,
               "bright-white": 15, "orange": "#ff8700"}
GPI_QUIET = 300   # the script dims the GPI segment when its state is older than this and no job's log moved in 10 min


def _persona_fg(home, name):
    for fn in ("personas.md", "personas.local.md"):
        cur = None
        try:
            with open(os.path.join(home, ".claude", "foundation", fn), encoding="utf-8") as fh:
                for raw in fh:
                    t = raw.strip()
                    if t.startswith("### "):
                        cur = t[4:].strip()
                    elif cur == name and t.startswith("- **Color**:"):
                        c = t.split(":", 1)[1].strip().lower()
                        if c in _PERSONA_FG:
                            return _PERSONA_FG[c]
        except OSError:
            continue
    return 6   # the script's default: cyan


def _gpi(state, now, live):
    """The GPI segment as the script writes it: one job "[label pct detail]" (a sequence "[i/n label pct]"), several the
    most progressed "[label pct detail +N]"; green when done, dim when quiet."""
    entries = nightcare.gpi_entries(state, now, live)
    if not entries:
        return None
    job, op = entries[0]
    p = "DONE" if job["done"] else f"{job['pct']}%" if job["pct"] is not None else "..."
    dtl = f" {job['detail']}" if job["detail"] else ""
    if len(entries) == 1 and job["seq"]:
        text = f"[{job['seq']} {job['label']} {p}]"
    else:
        text = f"[{job['label']} {p}{dtl}{' +' + str(len(entries) - 1) if len(entries) > 1 else ''}]"
    fresh = False
    for o in ((state or {}).get("ops") or {}).values():
        lp = o.get("log_path") if isinstance(o, dict) else None
        try:
            fresh = fresh or bool(lp and now - os.path.getmtime(lp) < 600)
        except OSError:
            pass
    updated = (state or {}).get("updated") if isinstance(state, dict) else None
    stale = isinstance(updated, (int, float)) and now - updated > GPI_QUIET and not fresh
    return {"text": text, "done": job["done"], "stale": bool(stale)}


def marks(home, now=None, live=None, env=None):
    """{persona: {name, fg} | None, afk: bool, pending: alias | None, gpi: {text, done, stale} | None} — the marks of
    statusline-command.sh, from the same files (nightcare.paths: ~/.afd-afk, cswap's state dir, ~/.claude/.gpi-state.json)."""
    now = time.time() if now is None else now
    p = nightcare.paths(home, env or {})
    persona = None
    try:
        with open(os.path.join(home, ".claude", ".active-persona"), encoding="utf-8") as fh:
            name = fh.read().strip()[:40]
        if name:
            persona = {"name": name, "fg": _persona_fg(home, name)}
    except OSError:
        pass
    pending, status = None, nightcare.read_json(p["cswap"])
    pd = nightcare.read_json(os.path.join(os.path.dirname(p["cswap"]), "pending.json"))
    if isinstance(pd, dict):
        accs = {a.get("number"): a for a in (status or {}).get("accounts") or [] if isinstance(a, dict)} if isinstance(status, dict) else {}
        a = accs.get(pd.get("number")) or pd
        pending = str(a.get("alias") or str(a.get("email") or "?").split("@")[0])[:40]
    return {"persona": persona, "afk": nightcare.read_flag(p["afk"])["on"], "pending": pending,
            "gpi": _gpi(nightcare.read_json(p["gpi"]), now, live)}


def line(project, live, sidecar, status):
    """{project, status, model, context: {pct, used_k, size, used_tokens}, week: {account, pct, reset, countdown, expected,
    ahead} | None, five: {pct, reset, resets_at, countdown} | None} for one live session."""
    sc, live = sidecar or {}, live or {}
    accs = _accounts(status)
    acc = next((a for a in accs if sc.get("account") and a["alias"] == sc["account"]), None) or next((a for a in accs if a["active"]), None) or {}
    ctx = {"pct": sc["pct"] if sc else int(live.get("context") or 0), "used_k": sc.get("used_k"), "size": sc.get("size"),
           "used_tokens": sc.get("used_tokens")}
    week = None
    if sc.get("seven_day_pct") is not None or acc:
        week = {"account": acc.get("alias") or sc.get("account"),
                "pct": sc["seven_day_pct"] if sc.get("seven_day_pct") is not None else acc.get("pct"),
                "reset": _clock(sc.get("seven_day_resets_at")) or acc.get("clock"),
                "countdown": acc.get("countdown"), "expected": acc.get("expected"), "ahead": acc.get("ahead")}
    five, af = None, acc.get("five")
    if sc.get("five_hour_pct") is not None:
        five = {"pct": sc["five_hour_pct"], "reset": sc.get("five_hour_reset") or _clock(sc.get("five_hour_resets_at"), "%H:%M"),
                "resets_at": sc.get("five_hour_resets_at"), "countdown": (af or {}).get("countdown")}
    elif af:
        five = {"pct": af.get("pct"), "reset": af.get("clock"), "resets_at": None, "countdown": af.get("countdown")}
    return {"project": project, "status": live.get("status"), "model": sc.get("model"), "context": ctx, "week": week, "five": five}
