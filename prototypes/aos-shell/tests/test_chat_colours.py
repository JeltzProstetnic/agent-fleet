"""CFG-1396 — each persona's chat colours. The DEV 2026-12-09: "i want configurable chat colors per persona and (later, p3)
per real person. <the companion> goes dark pink like <her> persona label in the statusline. … legal advisors get light red,
more like orange, so it doesnt conflict with error text. <the coder> gets brown, <the designer> gets bright green"; then
"<a sub-persona> gets black on white background, we need background color also configurable per persona and person". The
answers: the name label and the text of a reply carry the text colour (backgrounds unchanged, except a persona whose
background is set); one setting, set in Settings › Personas and in the persona's own ▾; the Coordinator gold, a persona
without a colour keeps today's look.

Kept in the shell's state dir beside the other persona preferences (persona-names.json, persona-brains.json, voices.json):
state/chat-colours.json {"personas": {key: {"text", "bg"}}, "people": {}} — the people's half is CFG-1397's (P3, later) and is
carried untouched. Every default stays readable: WCAG contrast >= 4.5:1 against its own background — for the dark ones the
reply bubble the stylesheet draws today (--bg2) and the desk's darkest (--bg0)."""
import colorsys
import math
import os
import re

import server
from aos import chatcolours
from test_pstate import _get, _post, desk  # noqa: F401 — the offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
CSS = open(os.path.join(os.path.dirname(HERE), "static", "style.css"), encoding="utf-8").read()
TEAM_KEYS = [t["key"] for t in server.TEAM]
CAMPBELL_BRIGHT_PURPLE = "#b4009e"   # Windows Terminal's default scheme: what the statusline's 'pink' (ANSI 95) renders as
CAMPBELL_BRIGHT_YELLOW = "#f9f1a5"   # … and the Coordinator's 'bright-yellow' (ANSI 93); settings.json has no scheme of its own


def var(name):
    return re.search(r"--%s:\s*(#[0-9a-fA-F]{6})" % name, CSS).group(1).lower()


def rule(sel):
    return re.search(r"(?m)^%s\s*\{([^}]*)\}" % re.escape(sel), CSS).group(1)


def rgb(h):
    return [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]


def hls(h):
    hh, ll, ss = colorsys.rgb_to_hls(*rgb(h))
    return hh * 360, ll, ss


def lab(h):
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in rgb(h)]
    x = (0.4124 * lin[0] + 0.3576 * lin[1] + 0.1805 * lin[2]) / 0.95047
    y = 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]
    z = (0.0193 * lin[0] + 0.1192 * lin[1] + 0.9505 * lin[2]) / 1.08883
    f = lambda t: t ** (1 / 3) if t > 0.008856 else 7.787 * t + 16 / 116  # noqa: E731
    return 116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))


def delta_e(a, b):   # CIE76: ~2.3 is just noticeable, 20+ reads as a different colour
    return math.dist(lab(a), lab(b))


def test_the_theme_is_what_the_stylesheet_draws_a_reply_with_today():
    """The contrast below is measured against the real page: a reply is var(--ink) on var(--bg2), and every persona without
    colours of her own keeps exactly that."""
    assert "background: var(--bg2)" in rule(".msg.ai"), rule(".msg.ai")
    assert chatcolours.THEME == {"text": var("ink"), "bg": var("bg2")}, (chatcolours.THEME, var("ink"), var("bg2"))


def test_contrast_is_wcag_s_ratio():
    assert round(chatcolours.contrast("#000000", "#ffffff"), 2) == 21.0
    assert round(chatcolours.contrast("#ffffff", "#ffffff"), 2) == 1.0
    assert round(chatcolours.contrast("#767676", "#ffffff"), 2) == 4.54, "the classic 4.5:1 grey"
    assert chatcolours.contrast("#e8ecf2", "#1c2330") == chatcolours.contrast("#1c2330", "#e8ecf2"), "either order"


def test_every_persona_has_its_colour_and_each_stays_readable_on_its_own_background():
    d, theme = chatcolours.DEFAULTS, chatcolours.THEME
    assert set(d) == set(TEAM_KEYS), "every persona of the team has a colour (the DEV named them all; the Coordinator gold)"
    report = {}
    for key, c in d.items():
        bg = c["bg"] or theme["bg"]
        ratio = chatcolours.contrast(c["text"], bg)
        report[key] = (c["text"], c["bg"], round(ratio, 2))
        assert ratio >= 4.5, f"{key}: {c['text']} on {bg} is {ratio:.2f}:1"
        if not c["bg"]:   # on today's bubble — and on the desk's darkest, should a reply ever sit on it
            assert chatcolours.contrast(c["text"], var("bg0")) >= 4.5, (key, c["text"], var("bg0"))
    print("CFG-1396 defaults (text, bg, contrast):", report)


def test_the_companion_is_the_statusline_s_pink_lightened_only_as_far_as_reading_needs():
    pink, label = hls(chatcolours.DEFAULTS["companion"]["text"]), hls(CAMPBELL_BRIGHT_PURPLE)
    assert chatcolours.contrast(CAMPBELL_BRIGHT_PURPLE, var("bg2")) < 4.5, "the label's own shade is too dark for a reply"
    assert abs(pink[0] - label[0]) <= 5 and pink[2] >= 0.95, ("the label's hue and saturation", pink, label)
    assert pink[1] <= 0.52, ("lightened no further than the contrast needs", pink)
    assert chatcolours.DEFAULTS["companion"]["bg"] is None


def test_the_coordinator_is_the_statusline_gold():
    assert chatcolours.DEFAULTS["coordinator"] == {"text": CAMPBELL_BRIGHT_YELLOW, "bg": None}


def test_the_legal_advisor_is_light_red_leaning_orange_never_the_error_red():
    c = chatcolours.DEFAULTS["legal"]["text"]
    assert c == chatcolours.LEGAL, "the one colour every legal advisor wears"
    hue, light, sat = hls(c)
    assert 15 <= hue <= 30 and light >= 0.6 and sat >= 0.8, ("light red, more like orange", c, hue, light, sat)
    for red in ("#e5534b", var("warn")):   # the error red (dots, failed tiles) and the warning colour
        assert hue >= hls(red)[0] + 10 and delta_e(c, red) >= 20, ("never read as an error", c, red, delta_e(c, red))


def test_the_coder_is_brown_and_the_designer_bright_green():
    coder, designer, legal = (chatcolours.DEFAULTS[k]["text"] for k in ("coder", "designer", "legal"))
    hue, light, sat = hls(coder)
    assert 20 <= hue <= 40 and sat <= 0.6 and light <= 0.6, ("brown, not orange", coder, hue, light, sat)
    assert delta_e(coder, legal) >= 20, "told apart from the legal advisors' orange"
    hue, light, sat = hls(designer)
    assert 100 <= hue <= 150 and sat >= 0.6 and light >= 0.5, ("bright green", designer, hue, light, sat)


def team():
    return [{"key": t["key"], "name": t["name"], "role": t["role"], "sub_of": t.get("sub_of")} for t in server.TEAM]


def test_the_store_starts_at_the_defaults_and_keeps_text_and_background_per_persona(tmp_path):
    st = chatcolours.Store(str(tmp_path))
    v = st.view(team())
    assert v["theme"] == chatcolours.THEME and v["people"] == {}
    her = v["personas"]["companion"]
    assert (her["name"], her["text"], her["bg"], her["custom"]) == ("Companion", chatcolours.DEFAULTS["companion"]["text"], None, False), her
    assert her["default"] == chatcolours.DEFAULTS["companion"]
    # the names a session reply opens with (**Companion** — …) → whose it is; a sub-persona never speaks in a session
    assert v["speakers"] == {"coordinator": "coordinator", "companion": "companion", "designer": "designer", "coder": "coder",
                             "legal advisor": "legal"}, v["speakers"]
    sub = st.view(team() + [{"key": "helper", "name": "Helper", "role": "", "sub_of": "persona:coordinator"}])
    assert "helper" in sub["personas"] and "helper" not in sub["speakers"].values()
    assert st.set({"persona": "companion", "text": "#AA2288"}) == (True, None), "any case"
    assert st.set({"persona": "companion", "bg": "#101010"}) == (True, None)
    her = st.view(team())["personas"]["companion"]
    assert (her["text"], her["bg"], her["custom"]) == ("#aa2288", "#101010", True), her
    assert (tmp_path / "chat-colours.json").is_file(), "kept in the shell's state dir, beside the other persona preferences"
    assert chatcolours.Store(str(tmp_path)).view(team())["personas"]["companion"]["text"] == "#aa2288", "a restart reads it back"
    assert st.set({"persona": "companion", "text": None}) == (True, None), "null: that one back to her default"
    her = st.view(team())["personas"]["companion"]
    assert (her["text"], her["bg"]) == (chatcolours.DEFAULTS["companion"]["text"], "#101010"), her
    assert st.set({"persona": "companion", "reset": True}) == (True, None)
    assert st.view(team())["personas"]["companion"]["custom"] is False


def test_a_persona_without_a_colour_keeps_today_s_look_and_the_names_the_user_gave_count(tmp_path):
    st = chatcolours.Store(str(tmp_path))
    mine = [dict(t, name="Iris") if t["key"] == "designer" else t for t in team()]
    mine += [{"key": "scout", "name": "Scout", "role": "Research", "sub_of": None}]
    v = st.view(mine)
    assert (v["personas"]["scout"]["text"], v["personas"]["scout"]["bg"], v["personas"]["scout"]["default"]) == (None, None, {"text": None, "bg": None})
    assert v["speakers"]["iris"] == "designer" and "designer" not in v["speakers"], "the name she has now"
    assert st.set({"persona": "scout", "text": "#00ff00"}) == (True, None), "once the user picks one, it is hers"
    assert st.view(mine)["personas"]["scout"]["text"] == "#00ff00"


def test_the_store_refuses_what_is_not_a_persona_or_a_colour_and_carries_the_people(tmp_path):
    (tmp_path / "chat-colours.json").write_text('{"personas": {"companion": {"text": "#123456", "bg": "red"}, "x": 3}, "people": {"person:a": {"text": "#010203"}}}')
    st = chatcolours.Store(str(tmp_path))
    assert st.view(team())["personas"]["companion"]["text"] == "#123456" and st.view(team())["personas"]["companion"]["bg"] is None, "a broken value is the default"
    keys = set(TEAM_KEYS)
    for bad in ({"persona": "nobody", "text": "#000000"}, {"persona": "companion", "text": "pink"}, {"persona": "companion", "bg": "#fff"},
                {"persona": "companion"}, {"persona": "companion", "size": 3}, {"persona": "companion", "reset": False}, {"text": "#000000"},
                {"persona": "companion", "reset": True, "text": "#000000"}, {}, [], "x"):
        ok, why = st.set(bad, keys)
        assert ok is False and why, (bad, ok, why)
    assert st.set({"persona": "companion", "text": "#654321"}, keys) == (True, None)
    import json
    d = json.loads((tmp_path / "chat-colours.json").read_text())
    assert d["people"] == {"person:a": {"text": "#010203"}}, "the people's colours (CFG-1397, later) are carried untouched"
    assert d["personas"]["companion"] == {"text": "#654321"}, d


def test_the_colours_round_trip_through_the_api_and_the_state(desk):  # noqa: F811
    base, cfg = desk["base"], desk["cfg"]
    v = _get(base + "/api/chat-colours")
    assert v["personas"]["companion"]["text"] == chatcolours.DEFAULTS["companion"]["text"] and v["theme"] == chatcolours.THEME, v
    assert _get(base + "/api/state")["chat_colours"] == v, "the page gets them with the state"
    code, r = _post(base + "/api/chat-colours", {"persona": "designer", "text": "#00aaff", "bg": "#000000"})
    assert (code, r["ok"]) == (200, True) and r["chat_colours"]["personas"]["designer"]["text"] == "#00aaff", r
    s = _get(base + "/api/state")["chat_colours"]["personas"]["designer"]
    assert (s["text"], s["bg"], s["custom"]) == ("#00aaff", "#000000", True), s
    assert server.App(cfg).colours.view(server.App(cfg).team())["personas"]["designer"]["bg"] == "#000000", "a restart reads it back"
    for bad in ({"persona": "designer", "text": "blue"}, {"persona": "ghost", "text": "#000000"}, {}):
        code, r = _post(base + "/api/chat-colours", bad)
        assert code == 400 and r["ok"] is False and r["error"], (bad, code, r)
    assert _get(base + "/api/chat-colours")["personas"]["designer"]["text"] == "#00aaff", "a refused change left the rest alone"
    code, r = _post(base + "/api/chat-colours", {"persona": "designer", "reset": True})
    assert (code, r["ok"]) == (200, True) and r["chat_colours"]["personas"]["designer"]["custom"] is False, r
