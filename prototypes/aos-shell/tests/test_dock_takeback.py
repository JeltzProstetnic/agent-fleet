"""CFG-1808 in the AFOS server (aos/dock.py): a window AFOS takes back is shown inside its source widget, never hidden.

The owner, verbatim (2026-12-29, Telegram #4145): "it would be nice for afos to take back it's old windows after a crash or new
windows started from the already pseudo-embedded browser, just not hide them"; asked how a taken-back window appears (#4150):
"Always inside it's source widget". Before, a window the extension found again after a browser restart (relinked) was owned again
and at once hidden by Windows (dockhide) when AFOS did not show it — the window he had just restored from inside a docked browser
showed briefly and vanished. Now: an old window found again lives in the widget it was docked in (its home, found by `was`); a new
window opened from a docked browser (`from`: the docked window it came from) lives in that window's widget; a widget that is no
longer on the desk: the chat. Either way it is owned again through its marker page, never hidden by that step, and the mirror
marks it `taken` (a number that grows) so the page shows it in that widget at once; the mark goes once it was shown or hidden
there. The extension is a fake here (FakeHands)."""
from test_dock import GEO, FakeOwner, FakeWindows
from test_dock_homes import A, B, C, _homed, _homes, _mirror


class Popups(FakeOwner):
    """The owner step for several windows: each adopt finds the next handle."""

    def __init__(self, *hwnds):
        super().__init__()
        self.left = list(hwnds)

    def adopt(self, marker, owner_title):
        self.calls.append((marker, owner_title))
        return {"ok": True, "owner": "0x1", "popup": self.left.pop(0), "insets": [7, 0, 7, 7]}


def _taken(d):
    return {w["id"]: w["taken"] for w in d.view()["windows"] if "taken" in w}


def _restart(h, clock):
    """The browser quits (its windows leave the mirror, the link drops) and starts again: a new pairing."""
    _mirror(h, [], current=None)
    h._connected = False
    clock.t += 3600
    h._connected, h.since = True, 2.0


def test_cfg1808_a_restored_window_matching_a_saved_dock_is_taken_back_into_its_source_widget_shown_never_hidden(tmp_path):
    win = FakeWindows()
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True},
                                       {"ok": True, "tab": 88}, {"ok": True}, {"ok": True, "window": 103}],
                            windows=win, owner=Popups("0xa3", "0xb3"))
    d.open("https://a.example/", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [A]}], current=3)
    _restart(h, clock)
    n = len(win.calls)
    # Chrome brings his old window back (a History restore, a session restore): the extension finds it by its addresses
    _mirror(h, [{"id": 103, "tabs": [{**A, "id": 701}], "relinked": True, "was": 3}], current=None, pending=[])
    print("after the restore:", _homes(d), _taken(d), h.sent[-2:], win.calls[n:])
    assert _homes(d)[103][:2] == ("default", "pane-1"), "inside the widget it was docked in"
    assert [m["win"] for m in h.sent if m["cmd"] == "dock.mark"] == [103], "owned again through its marker page"
    assert d.hwnds[103] == "0xb3"
    assert [c for c in win.calls[n:] if c["cmd"] == "dockhide"] == [], "never hidden by Windows"
    assert d.hidden[103] is False, "it is on the screen"
    assert list(_taken(d)) == [103], "the page is told to show it in its widget"
    # the page shows it there: placed on that widget's slot; the mark has done its work
    assert d.op({"op": "show", **GEO, "win": 103}) == (200, {"ok": True})
    assert [c for c in win.calls[n:] if c["cmd"] == "dockhide"] == []
    assert _homes(d)[103] == ("default", "pane-1", True) and _taken(d) == {}


def test_cfg1808_a_new_window_opened_from_a_docked_browser_is_taken_into_that_widget_visible(tmp_path):
    win = FakeWindows()
    d, h, clock, where = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True},
                                           {"ok": True, "tab": 89}, {"ok": True}],
                                windows=win, owner=Popups("0xa3", "0xc7"), panes=("pane-1", "pane-2"))
    d.open("https://a.example/", GEO, place="pane-2")
    _mirror(h, [{"id": 3, "tabs": [A]}], current=3)
    n = len(win.calls)
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 7, "tabs": [B], "from": 3}], current=3)
    print("after the new window:", _homes(d), _taken(d), win.calls[n:])
    assert _homes(d)[7][:2] == ("default", "pane-2"), "the widget whose browser opened it"
    assert [m["win"] for m in h.sent if m["cmd"] == "dock.mark"] == [7] and d.hwnds[7] == "0xc7"
    assert [c for c in win.calls[n:] if c["cmd"] == "dockhide"] == []
    assert list(_taken(d)) == [7]
    # the page hid it there (his widget shows another website now): the mark goes too
    d.op({"op": "hide", "win": 7})
    assert _taken(d) == {}
    # a window that names no docked window it came from, or one with no home: the active desktop's chat, as before
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 7, "tabs": [B]}, {"id": 8, "tabs": [C], "from": 99}], current=3)
    assert _homes(d)[8][:2] == ("default", "chat")


def test_cfg1808_a_source_widget_no_longer_on_the_desk_hands_the_taken_window_to_the_chat_still_shown(tmp_path):
    d, h, clock, where = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}])
    d.open("https://a.example/", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [A]}], current=3)
    _restart(h, clock)
    where["panes"] = []   # the browser widget is gone meanwhile
    _mirror(h, [{"id": 103, "tabs": [{**A, "id": 701}], "relinked": True, "was": 3}], current=None, pending=[])
    assert _homes(d)[103][:2] == ("default", "chat") and list(_taken(d)) == [103]
    where["panes"] = ["pane-1"]
    _mirror(h, [{"id": 103, "tabs": [{**A, "id": 701}]}, {"id": 9, "tabs": [B], "from": 103}], current=None)
    assert _homes(d)[9][:2] == ("default", "chat"), "its source window lives in the chat now"


def test_cfg1808_several_taken_into_one_widget_the_last_one_taken_has_the_newest_mark_one_shown_clears_them(tmp_path):
    d, h, clock, _ = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4},
                                       {"ok": True, "window": 104}])
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="chat")
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}], current=4)
    _restart(h, clock)
    _mirror(h, [{"id": 103, "tabs": [{**A, "id": 701}], "relinked": True, "was": 3},
                {"id": 104, "tabs": [{**B, "id": 702}], "relinked": True, "was": 4}], current=None, pending=[])
    t = _taken(d)
    assert set(t) == {103, 104} and t[104] > t[103], t
    assert d.op({"op": "show", **GEO, "win": 104}) == (200, {"ok": True})
    assert _taken(d) == {}, "shown in that widget: neither mark is needed any more"
