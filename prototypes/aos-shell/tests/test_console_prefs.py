"""CFG-1324 (UN-129, the DEV 2026-12-06: "i need font size IN the console to be the size of the font in the textbox i am writing
into and some controls/settings like colors, font sizes, background opacity and color"): the console view's look, kept per
user in the shell's state dir (console.json, beside logo.json and the persona brains — what survives reloads and other
machines), read by GET /api/console and /api/state, set by POST /api/console. Q-1324-COLOURS: a colour each for his lines, the
assistant's text, tool calls and tool results, a background colour and an opacity; `reset` returns everything to the theme.
The default text size is not stored at all (null): the page takes the input box's computed size (Q-1324-WHERE)."""
import server
from aos import console
from test_pstate import _get, _post, desk  # noqa: F401 — the offline test server

THEME = {"user": "#e8ecf2", "assistant": "#c9d3e2", "tool": "#6fc3c9", "result": "#7c879a", "bg": "#0a0c10", "opacity": 1}
NOTHING = {"size": None, "user": None, "assistant": None, "tool": None, "result": None, "bg": None, "opacity": None}


def test_the_store_starts_at_the_theme_and_keeps_every_setting(tmp_path):
    st = console.Store(str(tmp_path))
    v = st.view()
    assert {k: v[k] for k in NOTHING} == NOTHING and v["theme"] == THEME and v["custom"] is False, v
    assert st.set({"size": 16}) == (True, None)
    assert st.set({"user": "#FFaa00", "tool": "#00ff00"}) == (True, None), "hex colours, any case"
    assert st.set({"bg": "#101820", "opacity": 0.55}) == (True, None)
    v = st.view()
    assert v["size"] == 16 and v["user"] == "#ffaa00" and v["tool"] == "#00ff00" and v["assistant"] is None, v
    assert v["bg"] == "#101820" and v["opacity"] == 0.55 and v["custom"] is True, v
    assert (tmp_path / "console.json").is_file(), "kept in the shell's state dir"
    assert console.Store(str(tmp_path)).view()["size"] == 16, "a restart reads it back"
    assert st.set({"size": 12.5}) == (True, None) and st.view()["size"] == 12.5, "half sizes, as the old 12.5 px"
    assert st.set({"user": None}) == (True, None) and st.view()["user"] is None, "null: that one back to the theme"
    assert st.set({"reset": True}) == (True, None)
    assert {k: st.view()[k] for k in NOTHING} == NOTHING and st.view()["custom"] is False, "reset: everything back to the theme"


def test_the_store_refuses_what_is_not_a_size_a_colour_or_an_opacity(tmp_path):
    st = console.Store(str(tmp_path))
    for bad in ({"size": 3}, {"size": 90}, {"size": "big"}, {"user": "red"}, {"user": "#fff"}, {"bg": "#12345g"}, {"opacity": 1.5},
                {"opacity": -0.1}, {"opacity": "x"}, {"status": "#000000"}, {}, [], "x", {"reset": False}):
        ok, why = st.set(bad)
        assert ok is False and why, (bad, ok, why)
    assert {k: st.view()[k] for k in NOTHING} == NOTHING, "nothing of it was kept"


def test_the_console_settings_round_trip_through_the_api_and_the_state(desk):  # noqa: F811
    base, cfg = desk["base"], desk["cfg"]
    v = _get(base + "/api/console")
    assert {k: v[k] for k in NOTHING} == NOTHING and v["theme"] == THEME, v
    assert {k: _get(base + "/api/state")["console"][k] for k in NOTHING} == NOTHING, "the page gets it with the state"
    code, r = _post(base + "/api/console", {"size": 18, "user": "#ff8800", "result": "#888888", "bg": "#000000", "opacity": 0.4})
    assert (code, r["ok"]) == (200, True) and r["console"]["size"] == 18 and r["console"]["user"] == "#ff8800", r
    s = _get(base + "/api/state")["console"]
    assert (s["size"], s["user"], s["result"], s["bg"], s["opacity"], s["custom"]) == (18, "#ff8800", "#888888", "#000000", 0.4, True), s
    assert server.App(cfg).console.view()["size"] == 18, "a restart reads it back from state/console.json"
    for bad in ({"size": 2}, {"user": "orange"}, {"opacity": 7}, {}):
        code, r = _post(base + "/api/console", bad)
        assert code == 400 and r["ok"] is False and r["error"], (bad, code, r)
    assert _get(base + "/api/console")["size"] == 18, "a refused change left the rest alone"
    code, r = _post(base + "/api/console", {"reset": True})
    assert (code, r["ok"]) == (200, True) and {k: r["console"][k] for k in NOTHING} == NOTHING, r
    assert _get(base + "/api/state")["console"]["custom"] is False
