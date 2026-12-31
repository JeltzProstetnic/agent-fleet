"""CFG-1715 S2 / CFG-1741 (the owner 2026-12-24, verbatim: "documents and programs should open in the centrt widget … we need a
flag for multi chat windows, no a label. the label for my center widget on my mixed desktop is now \"presentation\", the left and
right ones are agents"; Q-1715-ROLE "Widget ▾ menu"): each widget of a desktop is 'presentation' or 'agents' — a flag kept with
the desktop's layout, exactly one presentation widget per desktop (setting one moves the flag), set from the widget's ▾ menu.
Until he sets one, today's guess is the presentation widget: the desktop's first browser widget (the page takes the largest)."""
from test_desk_ghosts import _APP, _get, _post, live  # noqa: F401 — the same Columns desk over HTTP

from aos import layout, roles

BROWSERS = {"__panes__": {"pane-1": {"tab": "web:dock"}, "pane-3": {"tab": "web:dock"}, "pane-2": {"tab": "alpha"}},
            "__chatw__": {"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}}


def test_the_widgets_that_take_a_role_are_the_chat_its_chat_widgets_and_its_browser_widgets():
    assert roles.widgets(BROWSERS) == ["chat", "chatw-1", "pane-1", "pane-3"], "a session's pane (pane-2) is no widget of either role"
    assert roles.widgets({}) == ["chat"]


def test_until_he_sets_one_the_presentation_widget_is_the_first_browser_widget_else_none():
    assert roles.chosen(BROWSERS) is None
    assert roles.presentation(BROWSERS) == "pane-1"
    assert roles.presentation({"__chatw__": {"chatw-1": {"tabs": []}}}) is None, "no browser widget: today's places"


def test_setting_presentation_moves_the_flag_exactly_one_per_desktop():
    ok, l, why = roles.set_role(BROWSERS, "chatw-1", "presentation")
    assert ok and why is None and roles.chosen(l) == "chatw-1" and roles.presentation(l) == "chatw-1"
    ok, l2, _ = roles.set_role(l, "pane-3", "presentation")
    assert ok and roles.presentation(l2) == "pane-3" and roles.role_of(l2, "chatw-1") == "agents"
    assert [w for w in roles.widgets(l2) if roles.role_of(l2, w) == "presentation"] == ["pane-3"]
    ok, l3, _ = roles.set_role(l2, "chat", "presentation")
    assert ok and roles.presentation(l3) == "chat", "the main chat is a widget like any other"


def test_agents_on_the_presentation_widget_is_refused_the_flag_only_moves():
    ok, l, why = roles.set_role(BROWSERS, "pane-1", "agents")
    assert not ok and l == BROWSERS and "another widget" in why
    ok, l, why = roles.set_role(BROWSERS, "chatw-1", "agents")
    assert ok and l == BROWSERS and why is None, "already an agents widget: nothing changes"


def test_unknown_widgets_and_roles_change_nothing():
    for wid, role in (("pane-2", "presentation"), ("pane-9", "presentation"), ("chatw-7", "agents"), (None, "presentation"),
                      ("chat", "label"), ("chat", None)):
        ok, l, why = roles.set_role(BROWSERS, wid, role)
        assert not ok and l == BROWSERS and why, (wid, role)


def test_a_flag_on_a_widget_that_went_falls_back_to_the_guess():
    l = dict(BROWSERS, **{roles.KEY: "chatw-4"})
    assert roles.chosen(l) is None and roles.presentation(l) == "pane-1"
    assert roles.view(l) == {"presentation": None}
    assert roles.view(dict(BROWSERS, **{roles.KEY: "pane-3"})) == {"presentation": "pane-3"}


def test_the_flag_goes_with_a_browser_widget_that_becomes_a_chat_widget():
    ok, l, _ = roles.set_role(BROWSERS, "pane-3", "presentation")
    out, cid = layout.browser_to_chat(l, "pane-3")
    assert cid == "chatw-2" and roles.chosen(out) == "chatw-2", "the same widget, in its place, keeps its role"


def test_over_http_the_role_is_set_and_shown_in_the_state(live):  # noqa: F811
    r = _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"}, "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "pane-1"}
    assert _get(live + "/api/state")["roles"] == {"presentation": None}
    assert _post(live + "/api/role", {"id": "chat", "role": "presentation"}) == {"ok": True, "presentation": "chat"}
    assert _get(live + "/api/state")["roles"] == {"presentation": "chat"}
    r = _post(live + "/api/role", {"id": "chat", "role": "agents"})
    assert r["ok"] is False and "another widget" in r["error"]
    assert _post(live + "/api/role", {"id": "pane-1", "role": "presentation"}) == {"ok": True, "presentation": "pane-1"}
    assert _get(live + "/api/state")["roles"] == {"presentation": "pane-1"}
