"""CFG-1449 in the AFOS server (aos/dock.py): docked websites side by side, never moved unless dragged, restored where they were.
The user, verbatim: "having two or more websites open side by side is something every user will expect to work"; "web pages
should NOT move between layout elements except if dragged by the user"; "we need to keep track of which website was opened in
which widget, taking into account the possibility of multiple browser widgets and multiple chat widgets and on a fresh start we
need to reconstruct what was open where it was open"; Q-1449-REMOVE "Close them" (removing a browser widget closes its sites).

Every docked window has a home — its desktop and its place there: the chat widget ("chat") or one of the desktop's browser
widgets (a pane id) — kept in state/dock-homes.json. Each place shows its own website at the same time as every other place:
a show steps aside only the window shown in the SAME place. A window moves only by his drag (op "home"). A window that leaves
the mirror is kept for a moment; one the extension still waits for after a browser restart (pending) sleeps, and once the
extension gave up on it, it can be reopened where it was (op open {restore}). The extension is a fake here (FakeHands)."""
import json
import os

from aos import dock
from test_dock import GEO, FakeHands, FakeOwner, FakeWindows, _dock

A = {"id": 41, "url": "https://a.example/", "title": "A", "active": True}
B = {"id": 51, "url": "https://b.example/", "title": "B", "active": True}
C = {"id": 61, "url": "https://c.example/", "title": "C", "active": True}
SLOT2 = {**GEO, "slot": {"left": 100, "top": 160, "width": 900, "height": 700}}


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def _homed(tmp_path, answers=(), panes=("pane-1",), desk="default", windows=None, owner=None):
    """A dock whose App says: the active desktop and its browser panes; a clock the test moves."""
    h = FakeHands(list(answers))
    h.since = 1.0
    clock, where = Clock(), {"desk": desk, "panes": list(panes)}
    d = dock.Dock(str(tmp_path), h, owner=owner, spawn=lambda f: f(), windows=windows, places=lambda: dict(where), clock=clock)
    d.settle_s = 0
    return d, h, clock, where


def _mirror(h, wins, current=None, **extra):
    h.on_dock({"type": "event", "event": "dock.tabs", "windows": wins, "current": current, **extra})


def _homes(d):
    return {w["id"]: (w["home"]["desk"], w["home"]["place"], w["front"]) for w in d.view()["windows"]}


def test_each_place_shows_its_own_website_at_the_same_time_a_show_steps_aside_only_its_own_places_window(tmp_path):
    """The chat shows a, the browser widget pane-1 shows b — both on the screen; a second website in pane-1 replaces b there
    (b hidden), a stays; a click on b's button in pane-1 brings b back and hides c, never a."""
    win = FakeWindows()
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0xa", "insets": [0, 0, 0, 0]})
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}], windows=win, owner=owner)
    assert d.open("https://a.example/", GEO, place="chat")["window"] == 3
    owner.answer = {"ok": True, "owner": "0x1", "popup": "0xb", "insets": [0, 0, 0, 0]}
    h.answers.append({"ok": True, "created": True, "tab": 51, "window": 4})
    n = len(win.calls)
    assert d.open("https://b.example/", SLOT2, place="pane-1")["window"] == 4
    print("opening b in pane-1 asked Windows:", win.calls[n:])
    assert {"cmd": "dockhide", "hwnd": "0xa"} not in win.calls[n:], "the chat's website stays on the screen"
    opened = [m for m in h.sent if m.get("cmd") == "dock.show"][-1]
    assert opened["keep"] is True and opened["slot"] == SLOT2["slot"], opened   # the extension steps nothing aside
    assert d.view()["shown"] == [3, 4]
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    assert _homes(d) == {3: ("default", "chat", True), 4: ("default", "pane-1", True)}
    owner.answer = {"ok": True, "owner": "0x1", "popup": "0xc", "insets": [0, 0, 0, 0]}
    h.answers.append({"ok": True, "created": True, "tab": 61, "window": 5})
    m = len(win.calls)
    d.open("https://c.example/", SLOT2, place="pane-1")
    print("opening c in pane-1 asked Windows:", win.calls[m:])
    assert win.calls[m] == {"cmd": "dockhide", "hwnd": "0xb"} and {"cmd": "dockhide", "hwnd": "0xa"} not in win.calls[m:]
    assert d.view()["shown"] == [3, 5]
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}, {"id": 5, "tabs": [C]}], current=5)
    assert _homes(d) == {3: ("default", "chat", True), 4: ("default", "pane-1", False), 5: ("default", "pane-1", True)}
    h.answers.append({"ok": True, "window": 4})
    k = len(win.calls)
    assert d.op({"op": "show", **SLOT2, "win": 4}) == (200, {"ok": True})
    print("his click on b's button asked Windows:", win.calls[k:])
    assert win.calls[k:] == [{"cmd": "dockhide", "hwnd": "0xc"}, {"cmd": "dockshow", "hwnd": "0xb"}], win.calls[k:]
    assert h.sent[-1]["win"] == 4 and h.sent[-1]["keep"] is True
    assert d.view()["shown"] == [3, 4] and _homes(d)[4][2] is True and _homes(d)[5][2] is False   # b is pane-1's front now
    # the page hides one window (its slot covered): only that one
    j = len(win.calls)
    assert d.op({"op": "hide", "win": 3}) == (200, {"ok": True})
    assert win.calls[j:] == [{"cmd": "dockhide", "hwnd": "0xa"}] and d.view()["shown"] == [4]
    assert h.sent[-1] == {"cmd": "dock.hide", "win": 3, "minimize": False}
    # AFOS's page goes away (pagehide): every window it shows is hidden
    d.op({"op": "hide"})
    assert d.view()["shown"] == [] and win.calls[-1] == {"cmd": "dockhide", "hwnd": "0xb"}


def test_without_a_windows_helper_the_extension_hides_the_named_window_itself(tmp_path):
    d, h, _, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4}])
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="chat")   # the same place: a steps aside, minimized by the extension
    hides = [m for m in h.sent if m["cmd"] == "dock.hide"]
    assert hides == [{"cmd": "dock.hide", "win": 3}], hides
    assert "minimize" not in [m for m in h.sent if m["cmd"] == "dock.show"][-1]


def test_a_website_moves_only_by_his_drag_and_every_home_is_kept_across_an_afos_restart(tmp_path):
    d, h, _, where = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4}],
                            panes=("pane-1", "pane-2"))
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    assert d.op({"op": "home", "win": 3, "place": "pane-2"}) == (200, {"ok": True})   # dragged onto the other browser widget
    assert _homes(d) == {3: ("default", "pane-2", True), 4: ("default", "pane-1", True)}
    for bad in ({"op": "home", "win": 99, "place": "chat"}, {"op": "home", "win": 3, "place": "pane-9"}, {"op": "home", "win": 3, "place": 7},
                {"op": "home", "win": "3", "place": "chat"}, {"op": "home", "win": 3}):
        st, r = d.op(bad)
        assert r["ok"] is False, (bad, st, r)
    assert _homes(d)[3] == ("default", "pane-2", True)
    saved = json.load(open(os.path.join(str(tmp_path), dock.HOMES), encoding="utf-8"))
    print("state/dock-homes.json:", json.dumps(saved))
    assert set(saved) == {"v", "homes", "gone"} and saved["homes"]["3"]["place"] == "pane-2"
    assert saved["homes"]["3"]["urls"] == ["https://a.example/"] and saved["homes"]["3"]["title"] == "A"
    # an AFOS restart: the same windows (the same ids) come back where they were — on another desktop than is active now, too
    where["desk"] = "work"
    e, h2, _, _ = _homed(tmp_path, panes=())
    e.places = lambda: {"desk": "work", "panes": []}
    _mirror(h2, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    assert _homes(e) == {3: ("default", "pane-2", True), 4: ("default", "pane-1", True)}
    # a window that is no one's home (a live window from before CFG-1449): the active desktop's chat, as it was
    _mirror(h2, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}, {"id": 7, "tabs": [C]}], current=4)
    assert _homes(e)[7] == ("work", "chat", False)


def test_cfg1440s_pane_record_is_taken_up_as_the_browser_widget_of_the_active_desktop(tmp_path):
    with open(os.path.join(str(tmp_path), "dock-panes.json"), "w", encoding="utf-8") as fh:
        json.dump([4], fh)
    d, h, _, _ = _homed(tmp_path, panes=("pane-3",))
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    assert _homes(d) == {3: ("default", "chat", False), 4: ("default", "pane-3", False)}
    assert not os.path.exists(os.path.join(str(tmp_path), "dock-panes.json"))


def test_a_browser_widget_removed_closes_its_websites_and_a_desktop_deleted_closes_its_own(tmp_path):
    """Q-1449-REMOVE "Close them": nothing goes back to the chat. Its windows' tabs are closed through the extension; their homes
    and any sleeping website of that place go. Dragged onto the chat instead (his drag): its websites move into the chat."""
    d, h, _, where = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4},
                                       {"ok": True, "created": True, "tab": 61, "window": 5}], panes=("pane-1", "pane-2"))
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="pane-1")
    d.open("https://c.example/", GEO, place="pane-2")
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B, {**A, "id": 42, "active": False}]}, {"id": 5, "tabs": [C]}], current=5)
    assert d.close_place("default", "pane-1") == 1
    assert h.sent[-1] == {"cmd": "dock.close", "tabs": [51, 42]}, h.sent[-1]
    assert sorted(_homes(d)) == [3, 5]
    assert d.move_place("default", "pane-2", "chat") == 1   # the widget dragged onto the chat: its website is the chat's
    assert _homes(d) == {3: ("default", "chat", True), 5: ("default", "chat", False)}
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 5, "tabs": [C]}], current=5)
    n = len(h.sent)
    assert d.close_desk("work") == 0 and len(h.sent) == n   # another desktop's: nothing of this one
    assert d.close_desk("default") == 2 and sorted(h.sent[-1]["tabs"]) == [41, 61] and _homes(d) == {}


def test_a_window_he_closed_is_gone_for_good_one_lost_in_a_browser_restart_comes_back_under_its_new_id(tmp_path):
    """After a browser restart Chrome gives every window a new id. The extension (0.13) says which old window each one it found
    again was (was), or — an older one — the server finds it by its tabs' addresses; either way it keeps its home. A window he
    closed while the link stayed up is forgotten once GONE_HOLD passed."""
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4},
                                       {"ok": True, "created": True, "tab": 61, "window": 5}])
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="pane-1")
    d.open("https://c.example/", GEO, place="chat")
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}, {"id": 5, "tabs": [C]}], current=5)
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)   # he closed c
    clock.t += dock.GONE_HOLD + 1
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    assert d.view()["asleep"] == [] and len(d.gone) == 0, d.gone
    # the browser quits: its windows leave the mirror, the link drops; it starts again: new ids, a new pairing
    _mirror(h, [], current=None)
    h._connected = False
    clock.t += 3600
    assert len(d.gone) == 2, d.gone   # undecided while no browser is paired
    h._connected, h.since = True, 2.0
    _mirror(h, [{"id": 103, "tabs": [{**A, "id": 701}], "relinked": True, "was": 3},
                {"id": 104, "tabs": [{**B, "id": 702}], "relinked": True}], current=None, pending=[])
    print("after the browser restart:", _homes(d))
    # a: the chat's, no longer its front (c was, and he closed c); b: pane-1's front
    assert _homes(d) == {103: ("default", "chat", False), 104: ("default", "pane-1", True)}
    assert d.gone == []


def test_a_window_chrome_did_not_restore_sleeps_where_it_was_and_reopens_there(tmp_path):
    """The extension still waits for a window of its record (pending): it sleeps — its button stays in its place, not ready.
    Once the extension gave up (no longer pending) it is ready: the page reopens it in its place (op open {restore}), with its
    other tabs, and it is that place's front again. His × on a sleeping one forgets it."""
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4}])
    d.open("https://a.example/", GEO, place="pane-1")
    d.open("https://b.example/", GEO, place="chat")
    _mirror(h, [{"id": 3, "tabs": [{**A, "active": False}, {"id": 43, "url": "https://a.example/two", "title": "A two", "active": True}]},
                {"id": 4, "tabs": [B]}], current=4)
    _mirror(h, [], current=None)
    h._connected = False
    clock.t += 50
    h._connected, h.since = True, 2.0
    _mirror(h, [], current=None, pending=[3, 4])
    sl = d.view()["asleep"]
    print("sleeping:", sl)
    assert [(s["place"], s["ready"], s["front"], s["title"]) for s in sl] == [("pane-1", False, True, "A two"), ("chat", False, True, "B")]
    assert sl[0]["url"] == "https://a.example/two" and sl[0]["desk"] == "default" and isinstance(sl[0]["key"], str)
    _mirror(h, [], current=None, pending=[])   # the extension gave up on both
    assert [s["ready"] for s in d.view()["asleep"]] == [True, True]
    key = d.view()["asleep"][0]["key"]
    h.answers.append({"ok": True, "created": True, "tab": 81, "window": 9})
    r = d.open("https://a.example/two", GEO, place="chat", restore=key)   # the page names the place; the sleeping one's wins
    assert r["window"] == 9
    show = [m for m in h.sent if m["cmd"] == "dock.show"][-1]
    assert show["open"] == "https://a.example/two" and show["tabs"] == ["https://a.example/"], show   # its other tab comes too
    _mirror(h, [{"id": 9, "tabs": [{**A, "id": 81}]}], current=9, pending=[])
    assert _homes(d) == {9: ("default", "pane-1", True)} and [s["place"] for s in d.view()["asleep"]] == ["chat"]
    other = d.view()["asleep"][0]["key"]
    assert d.op({"op": "forget", "key": other}) == (200, {"ok": True}) and d.view()["asleep"] == []
    assert d.op({"op": "forget", "key": "nope"})[1]["ok"] is False
    st, r = d.op({"op": "open-nothing"})
    assert r["ok"] is False


def test_a_session_open_he_did_not_ask_for_is_parked_as_a_background_website_and_touches_nothing_shown(tmp_path):
    """CFG-1753, the user 2026-12-24: "open your tabs withoput focusing them, not disturbing youtube. as a matter of fact: always
    do it in the background except if told explicitly sth like open xy for me" (Q-1753-BG). op park: the website's button in its
    place, ready, never its place's front — the browser is not asked anything (no window, no focus, the shown one stays); his
    click reopens it there (op open {restore}) and only then is it shown. The same address parked twice in a place is one button;
    the park survives an AFOS restart."""
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}])
    d.open("https://www.youtube.com/watch?v=a", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [{**A, "url": "https://www.youtube.com/watch?v=a"}]}], current=3)
    sent, shown, current = len(h.sent), d.view()["shown"], d.view()["current"]
    st, r = d.op({"op": "park", "text": "http://127.0.0.1:8431/open/ab12/report.pdf", "place": "pane-1", "title": "report.pdf"})
    print("park:", st, r, "sent:", h.sent[sent:])
    assert st == 200 and r["ok"] is True and isinstance(r["key"], str), r
    assert h.sent[sent:] == [], "the browser is asked nothing: no window opens, nothing takes focus"
    v = d.view()
    assert (v["shown"], v["current"]) == (shown, current) == ([3], 3), "the website shown there (YouTube) stays shown"
    assert _homes(d) == {3: ("default", "pane-1", True)}, "the shown one stays its place's front"
    assert [(s["place"], s["ready"], s["front"], s["bg"], s["url"], s["title"]) for s in v["asleep"]] == \
        [("pane-1", True, False, True, "http://127.0.0.1:8431/open/ab12/report.pdf", "report.pdf")], v["asleep"]
    assert d.op({"op": "park", "text": "http://127.0.0.1:8431/open/ab12/report.pdf", "place": "pane-1"})[1]["key"] == r["key"]
    assert len(d.view()["asleep"]) == 1, "the same address parked again there: one button"
    clock.t += 3600
    _mirror(h, [{"id": 3, "tabs": [{**A, "url": "https://www.youtube.com/watch?v=a"}]}], current=3, pending=[])
    assert [s["key"] for s in d.view()["asleep"]] == [r["key"]], "it waits for his click, however long"
    d2, _, _, _ = _homed(tmp_path)
    assert [(s["key"], s["bg"], s["ready"]) for s in d2.view()["asleep"]] == [(r["key"], True, True)], "kept across a restart"
    # a place not on the desk: the chat; a bad address or place: refused
    assert d.op({"op": "park", "text": "https://x.example/", "place": "pane-9"})[1]["ok"] is True
    assert [s["place"] for s in d.view()["asleep"] if s["url"] == "https://x.example/"] == ["chat"]
    for bad in ({"op": "park", "text": "javascript:alert(1)", "place": "pane-1"}, {"op": "park", "place": "pane-1"},
                {"op": "park", "text": "https://x.example/", "place": 7}):
        st, rr = d.op(bad)
        assert st == 400 and rr["ok"] is False, (bad, rr)
    # his click: reopened in its place, shown there now (the one shown there steps aside then — he asked)
    h.answers.append({"ok": True, "created": True, "tab": 81, "window": 9})
    assert d.open("", GEO, place="pane-1", restore=r["key"])["window"] == 9
    assert [m for m in h.sent if m["cmd"] == "dock.show"][-1]["open"] == "http://127.0.0.1:8431/open/ab12/report.pdf"
    assert r["key"] not in [s["key"] for s in d.view()["asleep"]]


def test_an_older_extension_that_says_nothing_of_pending_keeps_a_lost_window_long_enough_to_be_found_by_its_addresses(tmp_path):
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}])
    d.open("https://a.example/", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [A]}], current=3)
    _mirror(h, [], current=None)
    h.since = 2.0   # a new pairing (0.12: no pending in its mirror)
    _mirror(h, [], current=None)
    clock.t += 100   # Chrome restores the window late; the 0.12 extension relinks it within its two minutes
    _mirror(h, [{"id": 300, "tabs": [{**A, "id": 900}], "relinked": True}], current=None)
    assert _homes(d) == {300: ("default", "pane-1", True)}


def test_the_mirror_names_each_windows_home_and_its_places_front(tmp_path):
    d, h, _, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}])
    d.open("https://a.example/", GEO, place="chat")
    _mirror(h, [{"id": 3, "tabs": [A], "max": True}], current=3)
    v = d.view()
    assert v["windows"] == [{"id": 3, "tabs": [{"id": 41, "url": "https://a.example/", "title": "A", "active": True}], "max": True,
                             "home": {"desk": "default", "place": "chat"}, "front": True}], v["windows"]
    assert set(v) >= {"tabs", "windows", "current", "window", "paired", "insets", "shown", "asleep"}
