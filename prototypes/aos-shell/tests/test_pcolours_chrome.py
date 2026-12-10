"""CFG-1396 in a real headless Chrome, offline, on the question-card test server (test_qcard_chrome's desk) with the user's names
for the coder and the designer (Hans, Iris) and the designer's colours set to black on white: each persona's chat colours.
Measured by tests/pcolours.check.mjs — every reply that opens with a persona's bold name is drawn in her text colour on today's
bubble (on her own where she has one), a reply that names nobody exactly as before, the own chat of the persona with a light
bubble black on white; Settings › Personas lists every persona with her name in her colours and two swatches showing them; a
swatch recolours every reply of hers while it moves, the server keeps it when let go, Reset brings her defaults back; the Colour
section of her ▾ is the same setting. Screenshots: cfg1396-chat.png, -settings.png, -chat-settings.png, -menu.png, -light.png in
$CFG1396_SHOTS (default /tmp/claude-1000)."""
import json
import os
import subprocess

import pytest

import server
from aos import chatcolours
from test_qcard_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))
THEME = chatcolours.THEME
BLACK_ON_WHITE = {"text": "#000000", "bg": "#ffffff"}


def css_rgb(h):
    return "rgb({}, {}, {})".format(*(int(h[i:i + 2], 16) for i in (1, 3, 5)))


def run_check(base, who, light):
    """pcolours.check.mjs against a test server: who = {key: the name her replies open with}, light = the persona whose own
    chat is drawn on a light bubble. Its one JSON line."""
    os.makedirs(os.environ.get("CFG1396_SHOTS", "/tmp/claude-1000"), exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "pcolours.check.mjs"), base, json.dumps(who), light],
                       capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps({k: v for k, v in out.items() if k != "view"}, indent=1)[:8000])
    return out


def check_colours(out, who, colours, keys, names, light, custom=()):
    """The page as measured against what each persona should wear: colours = {key: {"text", "bg"}} (bg None: today's bubble),
    keys = the team's keys in its order, names = {key: the name the user gave her}, custom = the personas the user coloured."""
    wear = {k: (c["text"], c["bg"] or THEME["bg"]) for k, c in colours.items()}
    assert out["errors"] == [], out["errors"]
    c = out["chat"]
    for key in who:
        got = c[f"assistant:a-{key}"]
        assert got["pc"] == key, (key, got)
        assert (got["text"], got["bg"]) == tuple(css_rgb(x) for x in wear[key]), (key, got, "her text on her bubble (today's unless set)")
        if not colours[key]["bg"]:
            assert got["code"] == "rgb(14, 17, 22)", (key, got, "code on a dark bubble keeps today's background")
    assert c["assistant:a-none"] == {"pc": None, "text": css_rgb(THEME["text"]), "bg": css_rgb(THEME["bg"]), "code": None}, "today's look"
    # Settings › Personas: every persona, her name drawn in her colours, the swatches showing them, Reset greyed unless set
    rows = {x["key"]: x for x in out["rows"]}
    assert list(rows) == list(keys), ("every persona, in the team's order", list(rows))
    for key, x in rows.items():
        assert (x["text"], x["bg"]) == wear[key], (key, x)
        assert (x["sampleText"], x["sampleBg"]) == tuple(css_rgb(v) for v in wear[key]), (key, x)
        assert x["reset"] is (key in custom) and ":1 contrast" in x["title"], (key, x)
    assert {k: rows[k]["name"] for k in names} == names, "the names the user gave them"
    # a swatch moving: her replies follow at once, nothing kept yet; let go: kept, everything follows; Reset: her defaults
    her = colours["companion"]["text"]
    assert out["moving"]["text"] == "rgb(0, 255, 170)" and out["movingStored"] == her, (out["moving"], out["movingStored"])
    a = out["afterSave"]
    assert a["chat"]["text"] == "rgb(0, 255, 170)" and (a["stored"]["text"], a["stored"]["custom"]) == ("#00ffaa", True), a
    assert a["row"]["text"] == "#00ffaa" and a["row"]["reset"] is True and a["row"]["sampleText"] == "rgb(0, 255, 170)", a["row"]
    z = out["afterReset"]
    assert z["chat"]["text"] == css_rgb(her) and z["stored"]["custom"] is False and z["row"]["reset"] is False, z
    # her ▾: Colour, the same setting — a background picked there is her bubble everywhere, Reset there too
    m = out["menu"]
    assert "Colour" in m["heads"] and (m["text"], m["bg"], m["reset"]) == (her, THEME["bg"], False), m
    s = out["menuSaved"]
    assert s["chat"]["bg"] == "rgb(42, 10, 36)" and s["stored"]["bg"] == "#2a0a24" and s["open"] and s["reset"], s
    assert out["menuReset"]["bg"] == css_rgb(THEME["bg"]) and out["menuReset"]["text"] == css_rgb(her), out["menuReset"]
    # the own chat of the persona on a light bubble: black on white, her code readable on it
    assert colours[light] == BLACK_ON_WHITE, (light, colours[light])
    assert len(out["light"]) == 2 and all(x["pc"] == light for x in out["light"]), out["light"]
    for x in out["light"]:
        assert (x["text"], x["bg"]) == ("rgb(0, 0, 0)", "rgb(255, 255, 255)"), x
    assert out["light"][1]["code"] == "rgba(0, 0, 0, 0.1)", "code on a white bubble: a light tint, not the dark box"
    for p in out["shots"]:
        assert os.path.getsize(p) > 10000, p


@pytest.fixture
def named(desk):  # noqa: F811
    st = desk["tmp"] / "state"
    st.mkdir(exist_ok=True)
    (st / "persona-names.json").write_text(json.dumps({"coder": "Hans", "designer": "Iris"}))
    (st / "chat-colours.json").write_text(json.dumps({"personas": {"designer": BLACK_ON_WHITE}, "people": {}}))
    return desk


def test_each_persona_s_replies_wear_her_colours_and_both_places_set_them(named):
    who = {"coordinator": "Coordinator", "companion": "Companion", "legal": "Legal advisor", "coder": "Hans", "designer": "Iris"}
    out = run_check(named["base"], who, "designer")
    colours = dict(chatcolours.DEFAULTS, designer=BLACK_ON_WHITE)
    check_colours(out, who, colours, [t["key"] for t in server.TEAM], {"designer": "Iris", "coder": "Hans"}, "designer",
                  custom={"designer"})
