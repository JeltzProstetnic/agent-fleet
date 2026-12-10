"""CFG-1380 (the DEV 2026-12-08: "the afos console still doesnt show the afk shortcut in its statusline", "even though i did the
switch via afos menu"): the console's status line carries the marks Claude Code's statusline (setup/config/statusline-command.sh)
shows after the context bar — the active persona in its colour (~/.claude/.active-persona, the Color of its personas.md block),
[AFK] in bright red while ~/.afd-afk exists (`afd afk on` and the AFOS night control both write it), cswap's pending switch
proposal "→ <alias>?" (pending.json beside status.json) and the GPI job "[label pct detail +N]" ranked as the statusline ranks
it, dim when quiet. Read from the same files the script reads, on every request: a switch from any path shows at the next poll."""
import json

from aos import constatus
from test_night_server import _exe, _get, _post, _state, night  # noqa: F401  (the fixture)

PERSONAS = "# Default Personas\n\n### Coordinator\n- **Name**: Coordinator\n- **Color**: bright-yellow\n\n### Companion\n- **Name**: Companion\n- **Color**: pink\n"


def _home(tmp):
    (tmp / ".claude" / "foundation").mkdir(parents=True, exist_ok=True)
    (tmp / ".claude" / "foundation" / "personas.md").write_text(PERSONAS)
    return tmp


def test_marks_from_the_statuslines_own_files(tmp_path):
    h = _home(tmp_path)
    (h / ".claude" / ".active-persona").write_text("Coordinator\n")
    (h / ".afd-afk").write_text("2026-12-08T22:01:00.000Z\n")
    st = h / ".local" / "state" / "cswap-fleet"
    st.mkdir(parents=True)
    (st / "status.json").write_text(json.dumps({"accounts": [{"number": 1, "alias": "ultra", "active": True}, {"number": 2, "alias": "max"}]}))
    (st / "pending.json").write_text(json.dumps({"number": 2}))
    (h / ".claude" / ".gpi-state.json").write_text(json.dumps({"updated": 1000, "ops": {
        "svc": {"label": "aos-shell :8431", "kind": "service", "started": 1},
        "a": {"label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "started": 2},
        "b": {"label": "restic copy", "pct": 40, "started": 3}}}))
    m = constatus.marks(str(h), now=1100, live=None)
    print(json.dumps(m, indent=1))
    assert m["persona"] == {"name": "Coordinator", "fg": 11}, "Coordinator's Color is bright-yellow: the sixteen-colour index 11"
    assert m["afk"] is True
    assert m["pending"] == "max"
    assert m["gpi"] == {"text": "[restic copy 40% +1]", "done": False, "stale": False}, "the most progressed job, the others counted"


def test_marks_off_absent_and_stale(tmp_path):
    h = _home(tmp_path)
    m = constatus.marks(str(h), now=1000, live=None)
    assert m == {"persona": None, "afk": False, "pending": None, "gpi": None}, m
    (h / ".claude" / ".active-persona").write_text("Companion")
    (h / ".claude" / ".gpi-state.json").write_text(json.dumps({"updated": 100, "ops": {
        "a": {"label": "rsync nas", "pct": 7, "detail": "40MB/s", "started": 2, "seq_index": 2, "seq_total": 5}}}))
    m = constatus.marks(str(h), now=1000, live=None)
    assert m["persona"] == {"name": "Companion", "fg": 13} and m["afk"] is False
    assert m["gpi"] == {"text": "[2/5 rsync nas 7%]", "done": False, "stale": True}, "a sequence step; quiet for over 5 min: dim"
    (h / ".claude" / ".active-persona").write_text("Nobody")
    assert constatus.marks(str(h), now=1000, live=None)["persona"] == {"name": "Nobody", "fg": 6}, "a persona without a Color: cyan"


def test_the_console_status_line_shows_afk_as_soon_as_the_afos_night_control_switches_it(night):
    """The ▾'s AFK switch runs `afd afk on|off`, which writes or removes ~/.afd-afk — the stub does the same in the temp HOME.
    The status line reads the flag on every request, so the next poll of the console shows it."""
    _exe(night["tmp"] / "afd", '#!/usr/bin/env bash\nprintf \'%s\\n\' "$*" >> "$STUB/afd.log"\n'
         'if [ "$2" = on ]; then date -u +%FT%TZ > "$STUB/.afd-afk"; else rm -f "$STUB/.afd-afk"; fi\necho "AFK mode $2"\n')
    url = night["base"] + "/api/session/alpha?view=console"
    assert _get(url)["statusline"]["afk"] is False, "AFK off: no mark"
    code, r = _post(night["base"] + "/api/night", {"op": "afk", "on": True})
    assert code == 200 and r["ok"], r
    assert (night["tmp"] / ".afd-afk").exists()
    assert _get(url)["statusline"]["afk"] is True, "switched through the AFOS menu: the mark at the next poll"
    code, r = _post(night["base"] + "/api/night", {"op": "afk", "on": False})
    assert code == 200 and r["ok"] and _get(url)["statusline"]["afk"] is False
    (night["tmp"] / ".afd-afk").write_text("2026-12-08T22:01:00.000Z\n")   # switched from a console or Telegram: the same file
    assert _get(url)["statusline"]["afk"] is True


def test_the_session_view_carries_every_mark(night):
    _state(night["tmp"])   # AFK on, GPI: a service and the voice batch at 5 %
    _home(night["tmp"])
    (night["tmp"] / ".claude" / ".active-persona").write_text("Coordinator")
    st = _get(night["base"] + "/api/session/alpha?view=console")["statusline"]
    print(json.dumps(st, indent=1))
    assert st["afk"] is True and st["persona"] == {"name": "Coordinator", "fg": 11} and st["pending"] is None
    assert st["gpi"]["text"] == "[Voice batch alpha 5% IndexTTS-2]", st["gpi"]
