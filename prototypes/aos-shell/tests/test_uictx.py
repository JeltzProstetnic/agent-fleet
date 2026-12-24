"""CFG-1441 (the user 2026-12-10, after the Coordinator read "this tab" as a pane: "\"this tab\" is the tab right of yours" /
"obviousle that piece of context wasnt sent along"): a line the user writes in an AFOS chat carries what he is looking at — the
desktop, where he typed, the chat's active tab, the tabs that are panes, the widget he touched last — as one short machine line
at its end, "[AFOS view: …]", which the session reads and his chat never draws (static/attach.js splitLine). aos/uictx.py
formats and cleans it; the server adds the desktop from its own state and appends the line to every session and Coordinator
send that came with the page's view. The session layer is the fake fleet client of test_dialog_round's shell."""
import json

from aos import uictx
from test_dialog_round import _calls, _post, shell, write_round  # noqa: F401 — the fixture: fake driver, no real session


def test_the_view_line_names_the_desktop_where_he_typed_the_chats_tab_the_panes_and_the_last_widget():
    ui = {"typed": "pane Home (alpha)", "chat": "waity", "panes": ["Home (alpha)", "waity2"], "widget": "What's next"}
    assert uictx.line(ui, "Work") == ("[AFOS view: desktop Work · typed in pane Home (alpha) · chat tab waity · "
                                      "panes Home (alpha), waity2 · last widget What's next]")
    # what is not there is left out, in the same order every time
    assert uictx.line({"typed": "the chat", "chat": "waity"}, "Mixed") == "[AFOS view: desktop Mixed · typed in the chat · chat tab waity]"
    assert uictx.line({"chat": "waity"}, None) == "[AFOS view: chat tab waity]"
    assert uictx.line({"typed": "the chat", "panes": []}, "") == "[AFOS view: typed in the chat]"


def test_cfg1584_a_browser_pane_is_named_only_when_he_typed_in_it():
    """CFG-1584 (the user 2026-12-18: "the browser tab context should not go into sessions, ONLY if the typing happens IN the
    browser tab. this spams sessions with random out of context info at every single message"): a browser pane or a browser as
    the last widget is left out of the line, unless the line was typed in that very browser pane."""
    yt = "browser www.youtube.com: Update from Ukraine"
    ui = {"typed": "the chat", "chat": "Home (alpha)", "panes": [yt, "beta"], "widget": yt}
    assert uictx.line(ui, "Mixed") == "[AFOS view: desktop Mixed · typed in the chat · chat tab Home (alpha) · panes beta]"
    assert uictx.line({"typed": "the chat", "panes": ["browser"], "widget": "browser"}, None) == "[AFOS view: typed in the chat]"
    # typed in the browser pane: that browser is named; another browser pane still is not
    ui = {"typed": f"pane {yt}", "panes": [yt, "browser news.example: x", "beta"]}
    assert uictx.line(ui, None) == f"[AFOS view: typed in pane {yt} · panes {yt}, beta]"


def test_cfg1441_b3_a_named_site_document_and_sender_reach_the_session_whole():
    """CFG-1441 B3 (the user: "Name them"): the page names the browser by the page it shows (host, then title), a document by its
    name, a message by its sender — values long enough to say which, and a host first, so a cut keeps what tells it apart."""
    ui = {"typed": "pane browser mail.google.com: Inbox (12) – research@example.org", "chat": "document Q3 board paper v4.docx",
          "panes": ["browser mail.google.com: Inbox (12) – research@example.org", "message from Thomas Hirt"], "widget": "the chat"}
    s = uictx.line(ui, "Work")
    print(s)
    assert "typed in pane browser mail.google.com: Inbox (12) – research@example.org ·" in s, s
    assert "chat tab document Q3 board paper v4.docx" in s and "panes browser mail.google.com: Inbox (12) – research@example.org, message from Thomas Hirt" in s, s
    assert uictx.VALUE_MAX >= 72 and len(s) <= uictx.LINE_MAX, (uictx.VALUE_MAX, len(s))


def test_no_view_from_the_page_no_line():
    """A caller that sent no view (a tool posting to the API, an older page) gets no line — not even the desktop."""
    for ui in (None, "chat", [], 7, {}, {"typed": "", "chat": None, "panes": "x", "widget": 3}):
        assert uictx.line(ui, "Work") is None, ui


def test_every_value_is_one_clean_short_piece_and_the_line_stays_short():
    """No bracket (the line must end at its own "]"), no "·" (its separator), no comma in a pane's name (the list's), no
    control character or line break; each value cut to VALUE_MAX, at most PANES_MAX panes, the whole line at most LINE_MAX."""
    ui = {"typed": "pane [x]\nnew·line", "chat": "a\tb\x00c", "panes": ["one, two", "[three]"], "widget": "w" * 200}
    s = uictx.line(ui, "My [desk]")
    assert s.startswith("[AFOS view: ") and s.endswith("]") and s.count("[") == 1 and s.count("]") == 1, s
    assert "typed in pane x new line ·" in s, s
    assert "chat tab a b c" in s and "panes one two, three" in s and "desktop My desk" in s, s
    assert "\n" not in s and "\t" not in s and "\x00" not in s, s
    widget = s.split("last widget ", 1)[1][:-1]
    assert len(widget) == uictx.VALUE_MAX and widget.endswith("…"), widget
    many = uictx.line({"panes": [f"p{i}" for i in range(20)]}, None)
    assert many == "[AFOS view: panes " + ", ".join(f"p{i}" for i in range(uictx.PANES_MAX)) + "]", many
    big = uictx.line({"typed": "t" * 99, "chat": "c" * 99, "panes": ["p" * 99] * 9, "widget": "w" * 99}, "d" * 99)
    assert len(big) <= uictx.LINE_MAX and big.endswith("…]") and big.count("[") == 1, (len(big), big)
    print(f"VALUE_MAX {uictx.VALUE_MAX}, PANES_MAX {uictx.PANES_MAX}, LINE_MAX {uictx.LINE_MAX}; longest line {len(big)}")


def _sends(tmp, project):
    """The lines the session got: its outbox (CFG-1705 — nothing is typed; the fake driver's `send` is never called)."""
    from test_mailbox_server import outbox_texts
    assert not any(c[:1] == ["send"] for c in _calls(tmp)), "nothing typed"
    return outbox_texts(tmp, {"waity": "waity", "cfg-agent-fleet": "coord"}[project])


def test_a_session_send_with_the_pages_view_carries_the_view_line_at_its_very_end(shell):
    base, tmp = shell["base"], shell["tmp"]
    # waity's open round answered: since CFG-1471 a line to a session waiting at a question is held, and this test is about the
    # view line reaching the session (the held line carries it too, but the fake driver must see it)
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    ui = {"typed": "the chat", "chat": "waity", "panes": ["alpha"], "widget": "Projects"}
    r = _post(base + "/api/session/waity/send", {"text": "close this tab", "ui": ui})
    want = "close this tab [AFOS view: desktop Mixed · typed in the chat · chat tab waity · panes alpha · last widget Projects]"
    assert r["why"] == "queued" and r["sent"] == want, r
    assert _sends(tmp, "waity")[-1] == want
    # without the page's view (an older page, a tool): the line as before
    r = _post(base + "/api/session/waity/send", {"text": "plain"})
    assert r["sent"] == "plain" and _sends(tmp, "waity")[-1] == "plain", r
    # only a view, no words and no files: nothing is sent
    r = _post(base + "/api/session/waity/send", {"text": "  ", "ui": ui})
    assert r["ok"] is False and _sends(tmp, "waity")[-1] == "plain", r


def test_a_coordinator_send_puts_the_view_line_after_the_attachments_and_the_docked_pages_line(shell):
    app, base, tmp = shell["app"], shell["base"], shell["tmp"]
    shell["trs"][11] = tmp / "coord.jsonl"   # the Coordinator's session id: its lines are mail (CFG-1705)
    write_round(shell["trs"][11], answered=True)
    app._cache.pop("sessions", None)
    app.dock.event({"event": "dock.tabs", "windows": [{"id": 10, "tabs": [{"id": 101, "url": "https://example.org/a", "title": "A", "active": True}]}],
                    "current": 10})
    ui = {"typed": "the chat", "chat": "browser"}
    r = _post(base + "/api/chat", {"text": "fill the rest of this form", "page": {"tab": 101}, "ui": ui})
    assert r["why"] == "queued", r
    line = _sends(tmp, "cfg-agent-fleet")[-1]
    page = "[AFOS: he is looking at https://example.org/a (the docked browser's tab 101 — the hands act there: tools/hands.py read 101)]"   # no title (CFG-1441)
    assert line == f"fill the rest of this form {page} [AFOS view: desktop Mixed · typed in the chat · chat tab browser]", line
    assert r["sent"] == line, r   # what the page's queue matches against the transcript (static/sendq.js confirm)
    print(json.dumps({"sent": r["sent"]}))
