"""The docked browser in the AFOS server (CFG-1328 Q-1328-9; fix round 2026-12-07; CFG-1401 part 2; CFG-1409). The DEV: "the
browser should keep its adress bar and the favorites bar, as well as the open tabs bar if any", "the plus website should just
open a blank chrome page", "the websites i already closed should not stay in the tabs"; since Q-1401-WINDOWS "One window per
AFOS tab" every website AFOS opens is a normal Chrome window of its own, docked over the chat, its tab strip the pages that
site opened; aos/dock.py relays open / show / hide / close to the afos-hands extension and keeps the extension's mirror of
the docked windows (memory only: a closed tab or window is simply gone). The page sends CSS pixels; the extension places the
window from Chrome's own zoom and window bounds and answers with the numbers, logged as one "dock-geom" line per placement
(state/hands/log.jsonl, numbers only). The Windows owner helper (tools/dock-owner.ps1) is a fake runner here; the extension is
a fake speaking the hands protocol (tests/test_hands_broker.py's FakeExtension)."""
import json
import os
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import dock, hands, office
from aos.version import TITLE
from test_hands_broker import FakeExtension

SLOT = {"left": 1700.5, "top": 160.25, "width": 1700, "height": 900}
INNER = {"width": 5120, "height": 1310}
AT = {"x": -8, "y": -8}
GEO = {"slot": SLOT, "inner": INNER, "at": AT}
GEOM = {"slot": SLOT, "zoom": 1, "afos": {"left": -8, "top": -8, "width": 5136, "height": 1416}, "inner": INNER,
        "target": {"left": 1701, "top": 250, "width": 1700, "height": 900}, "actual": {"left": 1701, "top": 250, "width": 1700, "height": 900}}
TABS = [{"id": 5, "url": "https://www.youtube.com/watch?v=a#t=1", "title": "A – YouTube", "active": False},
        {"id": 6, "url": "https://www.youtube.com/watch?v=b", "title": "B – YouTube", "active": True},
        {"id": 7, "url": "chrome://newtab/", "title": "New Tab", "active": False}]


class FakeHands:
    """The broker's side the dock uses: relay(dock.* command) → the extension's answer; connected(); log(); on_dock. The queued
    answers are the opens', shows' and marks' — a hide or a close (CFG-1449: told per window) is answered ok without taking one."""

    def __init__(self, answers=None, connected=True):
        self.sent, self.answers, self._connected, self.logged, self.on_dock = [], list(answers or []), connected, [], None

    def connected(self):
        return self._connected

    away = {"ok": False, "error": "unknown command"}   # dock.away (CFG-1409 reopened): as an extension before 0.14 answers it

    def relay(self, body):
        self.sent.append(body)
        if body.get("cmd") in ("dock.hide", "dock.close"):
            return {"ok": True}
        if body.get("cmd") == "dock.away":
            return self.away
        return self.answers.pop(0) if self.answers else {"ok": True}

    def log(self, rec):
        self.logged.append(rec)


class FakeOwner:
    def __init__(self, answer=None):
        self.calls, self.answer = [], answer or {"ok": True, "insets": [7, 0, 7, 7]}

    def adopt(self, marker, owner_title):
        self.calls.append((marker, owner_title))
        return self.answer


class FakeMeasurer:
    """Stands in for tools/afos-content.ps1: where the AFOS page itself starts inside the AFOS window (DIPs)."""

    def __init__(self, answers=None):
        self.calls = []
        self.answers = list(answers or [])

    def measure(self, owner_title, hint, dock=None):
        self.calls.append((owner_title, hint) if dock is None else (owner_title, hint, dock))
        return self.answers.pop(0) if self.answers else {"ok": True, "dx": 7, "dy": 85, "width": 2574, "height": 1399,
                                                          "rect": {"left": 1280, "top": 85, "width": 2318, "height": 1307}, "scale": 1}


class FakeWindows:
    """Stands in for the persistent Windows helper (tools/office-dock.ps1 through aos/office.Driver): every command recorded,
    answered as the real one does (per command: a dict, or a function of the command)."""

    def __init__(self, answers=None):
        self.calls, self.answers = [], dict(answers or {})

    def call(self, cmd):
        self.calls.append(cmd)
        a = self.answers.get(cmd.get("cmd"), {"ok": True})
        return a(cmd) if callable(a) else a

    def verbs(self):
        return [c["cmd"] for c in self.calls]


def _dock(tmp_path, h=None, owner=None, measurer=None, windows=None):
    h = h or FakeHands()
    d = dock.Dock(str(tmp_path), h, owner=owner, measurer=measurer, spawn=lambda f: f(), windows=windows)   # spawn: at once, so a test sees the order
    d.settle_s = 0
    return d, h


TOOLS = os.path.join(os.path.dirname(dock.__file__), "..", "tools")
LOCKED = ["minbox", "move"]   # CFG-1409: maximize is no longer taken away — AFOS's pseudo-maximize answers it


def test_cfg1389_on_windows_the_docked_window_is_hidden_and_shown_by_windows_never_minimized(tmp_path):
    """The DEV: "the bottom left of afos shows a strange gray box when chrome windows are in background that disappears when chrome
    windows are in forground". A minimized window AFOS owns has no taskbar button, so Windows drew its caption stub there. On
    Windows the helper hides it (SW_HIDE: a hidden window draws nothing at all) and shows it again without activating it
    (SW_SHOWNOACTIVATE) after the extension placed it; the extension only learns it is hidden (minimize: false). Without a handle,
    or when the helper finds it is no longer AFOS's docked window: minimized as before."""
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0x3c4d", "insets": [7, 0, 7, 7], "transitions": "off", "locked": LOCKED})
    win = FakeWindows()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}]), owner=owner, windows=win)
    d.open("https://example.org/", GEO, owner_title=TITLE)
    assert win.verbs() == ["alive"] and win.calls[0]["hwnds"] == ["0x3c4d"]   # the helper started now, not at his first tab switch
    _mirror(h, [{"id": 41, "url": "https://example.org/", "title": "Example", "active": True}], window=3)
    n = len(h.sent)
    assert d.op({"op": "hide"}) == (200, {"ok": True})
    assert win.calls[-1] == {"cmd": "dockhide", "hwnd": "0x3c4d"}
    assert h.sent[n:] == [{"cmd": "dock.hide", "win": 3, "minimize": False}], h.sent[n:]   # no minimize: no caption stub (CFG-1449: that window)
    assert d.op({"op": "show", **GEO}) == (200, {"ok": True})
    assert h.sent[-1]["cmd"] == "dock.show" and win.calls[-1] == {"cmd": "dockshow", "hwnd": "0x3c4d"}   # placed, then shown
    k = len(win.calls)
    d.op({"op": "show", **GEO, "at": {"x": 100, "y": 0}})   # AFOS moved while it is shown: the extension places it, Windows has nothing to do
    assert len(win.calls) == k
    win.answers["dockhide"] = {"ok": False, "gone": True, "error": "not AFOS's docked browser window"}
    win.answers["docked"] = {"ok": True, "windows": []}
    d.op({"op": "hide"})
    assert h.sent[-1] == {"cmd": "dock.hide", "win": 3} and d.hwnds.get(3) is None   # forgotten; minimized as before
    e, h2 = _dock(tmp_path / "x", FakeHands([{"ok": True}]), windows=FakeWindows())
    _mirror(h2, TABS)
    e.op({"op": "show", **GEO})
    assert e.windows.verbs() == ["docked"], e.windows.verbs()   # no handle known, and the lookup found no single window: nothing shown by Windows
    e.windows.answers["docked"] = {"ok": True, "windows": ["0x55"]}
    e.op({"op": "show", **GEO})
    assert e.windows.verbs() == ["docked"]   # looked up once per window


def test_cfg1409_reopened_a_covered_afos_page_hides_nothing_a_page_gone_hides_as_before(tmp_path):
    """CFG-1409 reopened (the DEV 2026-12-18: "maximizing still doesnt work"): on Windows Chrome's own maximize of a docked window
    covers the AFOS window, and Chrome reports AFOS's page hidden. The page's hide for that (why: hidden) is a question first: the
    extension says whether AFOS is gone (its tab no longer in front, its window minimized) or only covered; covered, nothing is
    hidden — Windows keeps it, the extension keeps watching it. An extension before 0.14 cannot say: hidden as before."""
    win = FakeWindows({"docked": {"ok": True, "windows": ["0x77"]}})
    d, h = _dock(tmp_path, windows=win)
    _mirror(h, TABS, window=3)
    d.op({"op": "show", **GEO})
    n, k = len(h.sent), len(win.calls)
    h.away = {"ok": True, "away": False}
    assert d.op({"op": "hide", "win": 3, "why": "hidden"}) == (200, {"ok": True, "kept": True})
    assert h.sent[n:] == [{"cmd": "dock.away"}] and win.calls[k:] == [] and 3 in d.shown, (h.sent[n:], win.calls[k:])
    h.away = {"ok": True, "away": True}   # AFOS gone: hidden by Windows as before
    assert d.op({"op": "hide", "win": 3, "why": "hidden"}) == (200, {"ok": True})
    assert h.sent[n + 1:] == [{"cmd": "dock.away"}, {"cmd": "dock.hide", "win": 3, "minimize": False}] and 3 not in d.shown, h.sent[n:]
    d.op({"op": "show", **GEO})
    h.away = FakeHands.away   # an older extension: hidden as before
    m = len(h.sent)
    d.op({"op": "hide", "win": 3, "why": "hidden"})
    assert h.sent[m:] == [{"cmd": "dock.away"}, {"cmd": "dock.hide", "win": 3, "minimize": False}], h.sent[m:]
    d.op({"op": "show", **GEO})
    m = len(h.sent)
    h.away = {"ok": True, "away": False}
    d.op({"op": "hide", "win": 3})   # his slot covered by AFOS's menu, another chat tab: no question, hidden
    assert h.sent[m:] == [{"cmd": "dock.hide", "win": 3, "minimize": False}], h.sent[m:]
    assert d.op({"op": "hide", "win": 3, "why": "bogus"})[0] == 400   # only "hidden" is a reason


def test_cfg1389_after_an_afos_restart_the_docked_window_is_the_one_browser_window_afos_owns(tmp_path):
    """A restarted AFOS server has no handle, but Windows still has the owner link: the one Chrome browser frame (a resizing
    border — Chrome's own bubbles have none) that another Chrome window owns is it — looked up once per docked window; two of
    them: neither. Never by the AFOS window's title: that is its active tab's, and a hide comes when another tab is in front."""
    win = FakeWindows({"docked": {"ok": True, "windows": ["0x77", "; rm -rf /"]}})
    d, h = _dock(tmp_path, windows=win)
    _mirror(h, TABS, window=3)
    d.op({"op": "hide"})
    assert win.verbs() == ["docked", "dockhide"] and win.calls[0] == {"cmd": "docked"} and win.calls[1]["hwnd"] == "0x77"
    assert h.sent[-1] == {"cmd": "dock.hide", "win": 3, "minimize": False}
    d.op({"op": "show", **GEO})
    d.op({"op": "hide"})
    assert win.verbs().count("docked") == 1, win.verbs()
    two = FakeWindows({"docked": {"ok": True, "windows": ["0x77", "0x78"]}})
    e, h2 = _dock(tmp_path / "x", windows=two)
    _mirror(h2, TABS, window=3)
    e.op({"op": "hide"})
    e.op({"op": "hide"})
    assert two.verbs() == ["docked"] and h2.sent[-1] == {"cmd": "dock.hide", "win": 3}   # neither trusted: minimized as before
    _mirror(h2, TABS, window=4)   # another window: looked up again
    e.op({"op": "hide"})
    assert two.verbs() == ["docked", "docked"]
    _mirror(h2, [], window=None)   # he closed it: nothing to look for
    e.op({"op": "hide"})
    assert two.verbs() == ["docked", "docked"]


def test_cfg1388_a_window_relinked_after_a_browser_restart_is_owned_again_through_its_marker_page(tmp_path):
    """CFG-1388: after a browser restart the extension finds the docked window again by its tabs' addresses and says relinked —
    its Windows handle is new and unowned. The marker page comes to its front for a moment, the owner helper makes AFOS its
    owner again (and locks it, CFG-1399), and the marker page goes."""
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0x99", "insets": [7, 0, 7, 7], "transitions": "off", "locked": LOCKED})
    win = FakeWindows()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "tab": 77}, {"ok": True}]), owner=owner, windows=win)
    d.hwnds[4] = "0x3c4d"   # the browser's window before the restart
    h.on_dock({"type": "event", "event": "dock.tabs", "window": 4, "tabs": TABS, "relinked": True})
    mark = h.sent[0]
    assert mark["cmd"] == "dock.mark" and mark["marker"].startswith("AFOS dock ") and len(mark["marker"]) == len("AFOS dock ") + 12, h.sent
    assert mark["win"] == 4   # in that window (CFG-1401 part 2: there may be several)
    assert owner.calls == [(mark["marker"], TITLE)]
    assert h.sent[1] == {"cmd": "dock.unmark", "tab": 77}
    assert d.hwnds[4] == "0x99" and d.insets == [7, 0, 7, 7]
    d.op({"op": "hide"})
    assert win.calls[-1] == {"cmd": "dockhide", "hwnd": "0x99"}
    assert [x for x in h.logged if x.get("kind") == "dock-owner"] == [{"kind": "dock-owner", "transitions": "off", "locked": LOCKED}]
    e, h2 = _dock(tmp_path / "y")   # no owner helper (Linux, a test copy): nothing asked
    h2.on_dock({"type": "event", "event": "dock.tabs", "window": 4, "tabs": TABS, "relinked": True})
    assert h2.sent == [] and len(e.view()["tabs"]) == 3


def test_cfg1399_the_owner_step_locks_what_windows_lets_it_and_says_what_took(tmp_path):
    """The DEV: "tabbed chrome windows should not be moveable by the user, nor maximizable or minimizable". The owner helper drops the
    minimize box from the window's style and Move from its system menu (Minimize stays there: AFOS's own fallback minimize goes
    through the same Windows command); what Windows took is one "dock-owner" line, words only. CFG-1409 (the DEV: "maximizing (p3)
    should pseudo maximize the chrome tab ... within afos"): maximize is no longer taken away — Win+Up, a double-click on the
    caption and the menu's Maximize work again, and the extension turns each into AFOS's pseudo-maximize; a window an older
    owner step locked gets them back (the system menu reset, the maximize box set). Whether Chrome's own drawn title bar honours
    the style shows only live — the extension puts the window back either way."""
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0x3c4d", "insets": [7, 0, 7, 7], "transitions": "off",
                       "locked": LOCKED + ["maxbox", "maximize", "x\" ; Remove-Item"]})
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}]), owner=owner)
    d.open("https://example.org/", GEO, owner_title=TITLE)
    assert [x for x in h.logged if x.get("kind") == "dock-owner"] == [{"kind": "dock-owner", "transitions": "off", "locked": LOCKED}]
    src = open(os.path.join(TOOLS, "dock-owner.ps1"), encoding="utf-8").read()
    for needle in ("GWL_STYLE", "WS_MINIMIZEBOX", "WS_MAXIMIZEBOX", "SWP_FRAMECHANGED", "GetSystemMenu(h, true)", "RemoveMenu", "SC_MOVE", "locked"):
        assert needle in src, needle
    assert "RemoveMenu(m, SC_MINIMIZE" not in src   # the fallback minimize must keep working
    assert "RemoveMenu(m, SC_MAXIMIZE" not in src and "| WS_MAXIMIZEBOX" in src   # CFG-1409: maximize stays, AFOS makes it its own


def test_cfg1389_the_windows_helper_hides_and_shows_only_afos_s_docked_window_and_never_touches_the_system_wide_arrangement():
    src = open(os.path.join(TOOLS, "office-dock.ps1"), encoding="utf-8").read()
    for needle in ('"dockhide"', '"dockshow"', '"docked"', "SW_SHOWNOACTIVATE", "IsDocked", "WS_THICKFRAME", "Chrome_WidgetWin_1",
                   "GWLP_HWNDPARENT"):
        assert needle in src, needle
    # a hide comes when another tab of the AFOS window is in front — its title is then that tab's, so none is asked for
    body = src[src.index("public static bool IsDocked"):]
    assert "Read(o, false)" not in body[:body.index("\n    }")]
    for name in os.listdir(TOOLS):   # the DEV: never change the system-wide minimized-window arrangement
        if name.endswith(".ps1"):
            text = open(os.path.join(TOOLS, name), encoding="utf-8").read()
            assert "SystemParametersInfo" not in text and "MINIMIZEDMETRICS" not in text, name


def test_cfg1399_a_window_put_back_is_one_dock_snap_line_numbers_only(tmp_path):
    d, h = _dock(tmp_path)
    _mirror(h, TABS)
    box = {"left": 1701, "top": 250, "width": 1700, "height": 900}
    h.on_dock({"type": "event", "event": "dock.snap", "from": {"left": 40, "top": 30, "width": 1700, "height": 900, "url": "https://x/"},
               "state": "maximized", "to": box, "title": "Inbox (3)"})
    h.on_dock({"type": "event", "event": "dock.snap", "from": box, "state": "normal", "gaveUp": True})
    h.on_dock({"type": "event", "event": "dock.snap", "from": "x", "state": "<script>"})
    print(h.logged)
    assert h.logged == [{"kind": "dock-snap", "from": {"left": 40, "top": 30, "width": 1700, "height": 900}, "state": "maximized", "to": box},
                        {"kind": "dock-snap", "from": box, "state": "normal", "gave_up": True}]
    assert len(d.view()["tabs"]) == 3   # the mirror is untouched


def test_the_browser_and_the_documents_share_one_windows_helper(tmp_path, monkeypatch):
    """CFG-1389: one persistent powershell.exe for every docked window (the LibreOffice helper), never a second one."""
    made = server.window_helpers(True)
    assert isinstance(made["driver"], office.Driver) and made["driver"].script.endswith("office-dock.ps1")
    assert made["owner"].script.endswith("dock-owner.ps1") and made["measurer"].script.endswith("afos-content.ps1")
    assert server.window_helpers(False) == {"owner": None, "measurer": None, "driver": None}
    drv = FakeWindows()
    monkeypatch.setattr(server, "window_helpers", lambda win, pc=None: {"owner": None, "measurer": None, "driver": drv})   # pc: CFG-1302 S1
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    assert app.dock.windows is drv and app.office.driver is drv
    httpd.server_close()


def test_the_docked_windows_visible_frame_from_dwm_or_from_its_own_page_whichever_is_thicker():
    """Live test 3: the frame [7,0,7,7] measured at the window's birth left the visible window 6/2/6/5 px inside the slot.
    The helper reports the docked window's rect, DWM's visible frame and its page child; the frame is DWM's, unless the
    page child shows a thicker right/bottom border (then the left mirrors the right) — physical px / scale → DIPs."""
    w = {"left": 799, "top": 233, "width": 1566, "height": 1050}
    assert dock.visible_insets(w, {"left": 812, "top": 235, "width": 1540, "height": 1036}, None, 1) == [13, 2, 13, 12]
    # DWM claims the thin frame, the page child sits 14 px from the right and 13 px from the bottom (1 px visible border)
    thin = {"left": 806, "top": 233, "width": 1552, "height": 1043}
    page = {"left": 1053, "top": 330, "width": 1298, "height": 940}   # a vertical tab strip on its left: the left mirrors the right
    assert dock.visible_insets(w, thin, page, 1) == [13, 0, 13, 12]
    assert dock.visible_insets(w, thin, {"left": 1053, "top": 330, "width": 1305, "height": 945}, 1) == [7, 0, 7, 7]
    big = {k: v * 1.25 for k, v in w.items()}   # 125 %: physical px back to DIPs
    assert dock.visible_insets(big, {"left": 812 * 1.25, "top": 235 * 1.25, "width": 1540 * 1.25, "height": 1036 * 1.25}, None, 1.25) == [13, 2, 13, 12]
    for bad in ((None, thin, None, 1), (w, None, None, 1), (w, {"left": 700, "top": 233, "width": 9999, "height": 1}, None, 1), (w, thin, None, 0)):
        assert dock.visible_insets(*bad) is None, bad


def test_after_the_window_settles_its_frame_is_measured_again_and_it_is_placed_by_that(tmp_path):
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0x3c4d", "insets": [7, 0, 7, 7]})
    m = FakeMeasurer([{"ok": True, "dx": 248, "dy": 84, "width": 3427, "height": 1399, "rect": {"left": 241, "top": 84, "width": 3171, "height": 1307}, "scale": 1},
                      {"ok": True, "dx": 248, "dy": 84, "width": 3427, "height": 1399, "rect": {"left": 241, "top": 84, "width": 3171, "height": 1307}, "scale": 1,
                       "insets": [13, 2, 13, 12]}])
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41}]), owner=owner, measurer=m)
    d.open("https://example.org/", GEO, owner_title=TITLE)
    print(m.calls, h.sent[1:])
    assert m.calls[1] == (TITLE, {"width": 5120, "height": 1310}, "0x3c4d")   # the settled window, by the handle the owner step found
    assert d.insets == [13, 2, 13, 12]
    assert h.sent[1] == {"cmd": "dock.go", "tab": 41, "url": "https://example.org/"}
    assert h.sent[2]["cmd"] == "dock.show" and h.sent[2]["insets"] == [13, 2, 13, 12] and "open" not in h.sent[2], h.sent[2]   # placed again
    n = len(h.sent)
    d.op({"op": "show", **GEO, "inner": {"width": 4800, "height": 1310}})   # a size change: the page and the frame measured again
    assert m.calls[-1][2] == "0x3c4d" and len(h.sent) == n + 1


def test_the_owner_step_switches_the_minimize_animation_off_and_the_helper_measures_the_docked_window():
    """The DEV: 'changing tab and reopening it shows the useless windows animation … if that is easy to hide or switch off, do
    it' — DWMWA_TRANSITIONS_FORCEDISABLED on the docked window, once, with the owner step (proven live only)."""
    src = open(os.path.join(os.path.dirname(dock.__file__), "..", "tools", "dock-owner.ps1"), encoding="utf-8").read()
    for needle in ("DwmSetWindowAttribute", "DWMWA_TRANSITIONS_FORCEDISABLED", "transitions"):
        assert needle in src, needle
    src2 = open(os.path.join(os.path.dirname(dock.__file__), "..", "tools", "afos-content.ps1"), encoding="utf-8").read()
    for needle in ("$Dock", "DwmGetWindowAttribute", "IsWindow"):
        assert needle in src2, needle
    seen = []

    def runner(argv, cwd, timeout):
        seen.append(argv)
        return 0, ('{"ok":true,"window":{"left":-7,"top":0,"width":3427,"height":1399},"content":{"left":241,"top":84,"width":3171,"height":1307},'
                   '"scale":1,"dock":{"window":{"left":799,"top":233,"width":1566,"height":1050},'
                   '"frame":{"left":812,"top":235,"width":1540,"height":1036},"content":null}}'), ""
    r = dock.Measurer("/x.ps1", runner=runner, winpath=lambda p: "C:\\x.ps1").measure(TITLE, {"width": 3171, "height": 1307}, dock="0x3c4d")
    assert seen[0][-2:] == ["-Dock", "0x3c4d"] and r["insets"] == [13, 2, 13, 12], (seen, r)
    r2 = dock.Measurer("/x.ps1", runner=runner, winpath=lambda p: "C:\\x.ps1").measure(TITLE, None, dock="; rm -rf /")
    assert "-Dock" not in seen[-1]   # only a handle the owner step returned (hex) reaches PowerShell


class FrameMeasurer(FakeMeasurer):
    """The real helper's answer: the docked window's frame comes only with its handle (-Dock)."""

    def measure(self, owner_title, hint, dock=None):
        r = super().measure(owner_title, hint, dock)
        return {**r, "insets": [7, 0, 7, 7]} if dock else r


def test_cfg1597_after_an_afos_restart_the_frame_is_measured_once_the_docked_windows_handle_is_known(tmp_path):
    """CFG-1597 (the user, after an AFOS restart: "the few pixels off frame is back for the browser"). A restarted server knows no
    docked window's handle: the first placement measures the page without the frame, the handle is looked up only when Windows
    shows the window. The frame is measured then — without waiting for the page's size to change — and the window placed by it."""
    m = FrameMeasurer()
    win = FakeWindows({"docked": {"ok": True, "windows": ["0x77"]}})
    d, h = _dock(tmp_path, measurer=m, windows=win)
    _mirror(h, TABS, window=3)
    assert d.op({"op": "show", **GEO}) == (200, {"ok": True})
    assert m.calls[0] == (TITLE, {"width": 5120, "height": 1310}), m.calls   # before the handle: no frame
    assert len(m.calls) == 2 and m.calls[1][2] == "0x77", m.calls   # measured again with the handle, the page's size unchanged
    assert d.insets == [7, 0, 7, 7] and d.view()["insets"] == [7, 0, 7, 7]
    assert h.sent[-1]["cmd"] == "dock.show" and h.sent[-1]["insets"] == [7, 0, 7, 7] and h.sent[-1].get("win") == 3, h.sent[-1]
    n = len(h.sent)
    d.op({"op": "show", **GEO})   # the next placement: by the frame, and measured no more
    assert len(m.calls) == 2 and h.sent[n]["insets"] == [7, 0, 7, 7], (m.calls, h.sent[n:])


def test_cfg1597_a_frame_the_helper_cannot_measure_is_tried_once_per_handle(tmp_path):
    m = FakeMeasurer()   # never a frame
    win = FakeWindows({"docked": {"ok": True, "windows": ["0x77"]}})
    d, h = _dock(tmp_path, measurer=m, windows=win)
    _mirror(h, TABS, window=3)
    d.op({"op": "show", **GEO})
    assert len(m.calls) == 2 and m.calls[-1][2] == "0x77", m.calls
    d.op({"op": "show", **GEO})
    d.op({"op": "show", **GEO})
    assert len(m.calls) == 2 and d.insets is None, m.calls   # no PowerShell run on every show


def test_cfg1597_with_no_handle_found_a_resize_never_measures_the_frame_the_one_measured_before_the_restart_is_kept(tmp_path):
    """The user, after the restart: resizing AFOS or zooming does not fix it either. A restarted server that finds no single docked
    window's handle (two docked browser windows on the screen, or none) measures the page without the frame on every size change —
    the frame is never measured again. The frame is the same for every docked window on that PC: the one measured before the
    restart is kept in the dock's state and places the windows from the first placement on; a live measurement replaces it."""
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0x3c4d", "insets": [7, 0, 7, 7]})
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}]), owner=owner, measurer=FrameMeasurer())
    d.open("https://example.org/", GEO, owner_title=TITLE)
    assert d.insets == [7, 0, 7, 7]
    m = FrameMeasurer()
    two = FakeWindows({"docked": {"ok": True, "windows": ["0x77", "0x78"]}})
    e, h2 = _dock(tmp_path, measurer=m, windows=two)   # restarted: the same state, no handle
    assert e.view()["insets"] == [7, 0, 7, 7]
    _mirror(h2, TABS, window=3)
    e.op({"op": "show", **GEO})
    e.op({"op": "show", **GEO, "inner": {"width": 4800, "height": 1310}})   # his resize: measured again — still no handle
    assert all(len(c) == 2 for c in m.calls) and len(m.calls) == 2, m.calls   # the frame itself never measured
    shows = [s for s in h2.sent if s["cmd"] == "dock.show"]
    assert shows and all(s.get("insets") == [7, 0, 7, 7] for s in shows), shows   # placed by the kept frame every time
    class Dpi(FakeMeasurer):
        def measure(self, owner_title, hint, dock=None):
            r = super().measure(owner_title, hint, dock)
            return {**r, "insets": [13, 2, 13, 12]} if dock else r

    m2 = Dpi()
    f, h3 = _dock(tmp_path, measurer=m2, windows=FakeWindows({"docked": {"ok": True, "windows": ["0x77"]}}))
    _mirror(h3, TABS, window=3)
    f.op({"op": "show", **GEO})   # one handle: the frame measured live (other DPI): it replaces the kept one, kept for the next start
    assert f.insets == [13, 2, 13, 12] and _dock(tmp_path)[0].insets == [13, 2, 13, 12]
    with open(tmp_path / "dock-homes.json", "w") as fh:
        json.dump({"v": 1, "homes": {}, "gone": [], "insets": [7, 0, "x", 7]}, fh)
    assert _dock(tmp_path)[0].insets is None   # anything odd kept is no frame


def _mirror(h, tabs, window=3):   # as the one-window extension (before 0.10) reported its window
    h.on_dock({"type": "event", "event": "dock.tabs", "window": window, "tabs": tabs})


def _wins(h, wins, current=None):   # CFG-1401 part 2: every docked window, as the extension reports them
    h.on_dock({"type": "event", "event": "dock.tabs", "current": current, "windows": wins})


AREA = {"left": 0, "top": 44, "width": 5120, "height": 1218}   # CFG-1409: AFOS between its top bar and its bottom bar


def test_cfg1401_part2_every_website_is_a_window_of_its_own_and_the_one_shown_steps_aside_hidden_by_windows(tmp_path):
    """The DEV Q-1401-WINDOWS "One window per AFOS tab" (his words: "the plus website in the top row of the coordinator menu should
    open a new tab, not merge websites into the same chrome pseudo tab. the favorites also. chrome has its own control for
    sub-tabs"): every open is a new docked window, owned through its own marker page; the website shown before is hidden by
    Windows first (CFG-1389: no minimize, no caption stub) and the extension told so (minimize: false). A show naming another
    website's window hides the one shown, the extension places the named one, Windows shows it."""
    owner = FakeOwner({"ok": True, "owner": "0x1", "popup": "0xa1", "insets": [7, 0, 7, 7], "transitions": "off", "locked": LOCKED})
    win = FakeWindows()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}]), owner=owner, windows=win)
    assert d.open("https://www.youtube.com/", GEO, owner_title=TITLE) == {"ok": True, "created": True, "tab": 41, "window": 3}
    assert d.hwnds == {3: "0xa1"} and d.view()["current"] == 3
    owner.answer = {"ok": True, "owner": "0x1", "popup": "0xb2", "insets": [7, 0, 7, 7], "transitions": "off", "locked": LOCKED}
    h.answers.append({"ok": True, "created": True, "tab": 51, "window": 4})
    n = len(win.calls)
    assert d.open("https://www.youtube.com/watch?v=b", GEO, owner_title=TITLE)["window"] == 4   # a favourite of the same site: its own
    assert win.calls[n] == {"cmd": "dockhide", "hwnd": "0xa1"}, win.calls[n:]   # first the one shown steps aside, hidden by Windows
    show = [m for m in h.sent if m.get("cmd") == "dock.show"][-1]
    assert show["minimize"] is False and show["marker"].startswith(dock.MARK) and show["open"] == "https://www.youtube.com/watch?v=b"
    assert d.hwnds == {3: "0xa1", 4: "0xb2"} and d.view()["current"] == 4
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}], current=4)
    h.answers.append({"ok": True, "window": 3})
    k = len(win.calls)
    assert d.op({"op": "show", **GEO, "win": 3}) == (200, {"ok": True})   # his click on the first website's AFOS tab
    print(win.calls[k:], h.sent[-1])
    assert win.calls[k:] == [{"cmd": "dockhide", "hwnd": "0xb2"}, {"cmd": "dockshow", "hwnd": "0xa1"}]
    # keep (CFG-1449): the extension steps nothing aside itself — AFOS hid the one shown in that place
    assert h.sent[-1] == {"cmd": "dock.show", **GEO, "win": 3, "keep": True, "minimize": False, "insets": [7, 0, 7, 7]}
    assert d.view()["current"] == 3
    assert d.op({"op": "hide"}) == (200, {"ok": True}) and win.calls[-1] == {"cmd": "dockhide", "hwnd": "0xa1"}   # only the one shown
    j = len(win.calls)
    h.answers.append({"ok": True, "window": 3})
    d.op({"op": "show", **GEO})   # no window named: the one AFOS shows — nothing else stepped aside
    assert win.calls[j:] == [{"cmd": "dockshow", "hwnd": "0xa1"}]
    e, h2 = _dock(tmp_path / "x", FakeHands([{"ok": True, "created": True, "tab": 1, "window": 3}, {"ok": True, "created": True, "tab": 2, "window": 4}]))
    e.open("https://a.example/", GEO)
    e.open("https://b.example/", GEO)   # no Windows helper (Linux, a test copy): the extension minimizes the one shown
    assert "minimize" not in h2.sent[-1] and e.view()["current"] == 4


def test_cfg1401_part2_the_mirror_is_one_entry_per_docked_window(tmp_path):
    d, h = _dock(tmp_path)
    _wins(h, [{"id": 3, "tabs": TABS[:2]}, {"id": 4, "tabs": [TABS[2]], "max": True, "relinked": "x"}, {"id": "5", "tabs": []},
              {"id": 6, "tabs": "x"}, {"id": True, "tabs": []}, "junk"], current=4)
    v = d.view()
    print(v)
    assert [(w["id"], [t["id"] for t in w["tabs"]], w["max"]) for w in v["windows"]] == [(3, [5, 6], False), (4, [7], True)]
    assert set(v["windows"][0]) == {"id", "tabs", "max", "home", "front"}   # CFG-1449: where it lives, whether it is its place's front
    assert v["windows"][0]["home"] == {"desk": "default", "place": "chat"}   # a window no home knew: the active desktop's chat
    assert v["windows"][0]["tabs"][0]["url"] == "https://www.youtube.com/watch?v=a"   # no #fragment, as before
    assert v["current"] == 4 and v["window"] is True and [t["id"] for t in v["tabs"]] == [5, 6, 7]   # every docked tab, flat
    _wins(h, [{"id": 3, "tabs": TABS[:1]}], current=99)   # a current that is none of them: none
    assert d.view()["current"] is None
    _mirror(h, TABS, window=7)   # an extension before 0.10: its one window
    assert [(w["id"], len(w["tabs"])) for w in d.view()["windows"]] == [(7, 3)] and d.view()["current"] == 7
    _wins(h, [], current=None)
    assert d.view()["windows"] == [] and d.view()["tabs"] == [] and d.view()["window"] is False


def test_cfg1401_part2_a_closed_website_window_takes_only_its_own_button(tmp_path):
    d, h = _dock(tmp_path, FakeHands([{"ok": False, "gone": True, "error": "the docked window is closed"}]))
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}], current=4)
    st, r = d.op({"op": "show", **GEO, "win": 4})   # he closed it while nothing was listening: gone, never a new window
    assert (st, r["ok"], r.get("gone")) == (200, False, True), r
    assert [w["id"] for w in d.view()["windows"]] == [3] and d.view()["current"] is None


def test_cfg1401_part2_windows_found_again_after_a_browser_restart_are_each_owned_again_and_none_hidden_by_that_step(tmp_path):
    """CFG-1388 with several windows: Chrome restores them all on the screen with new, unowned handles. Each is owned again
    through a marker page in that very window. CFG-1808 (the owner 2026-12-29: "take back it's old windows after a crash ... just not
    hide them"; "Always inside it's source widget"): the owner step no longer hides the ones AFOS does not show — was: hidden by
    Windows at once (that hid the window he had just restored); the page shows each in its widget (tests/test_dock_takeback.py)."""
    popups = iter(["0xc1", "0xc2"])

    class Owner2(FakeOwner):
        def adopt(self, marker, owner_title):
            self.calls.append((marker, owner_title))
            return {"ok": True, "owner": "0x1", "popup": next(popups), "insets": [7, 0, 7, 7]}
    owner, win = Owner2(), FakeWindows()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "tab": 90}, {"ok": True}, {"ok": True, "tab": 91}, {"ok": True}]), owner=owner, windows=win)
    _wins(h, [{"id": 30, "tabs": TABS[:1], "relinked": True}, {"id": 31, "tabs": TABS[1:2], "relinked": True}], current=31)
    marks = [m for m in h.sent if m["cmd"] == "dock.mark"]
    print(h.sent, win.calls)
    assert [m["win"] for m in marks] == [30, 31] and [o[0] for o in owner.calls] == [m["marker"] for m in marks]
    assert d.hwnds == {30: "0xc1", 31: "0xc2"}
    assert [c for c in win.calls if c["cmd"] == "dockhide"] == [], win.calls


def test_cfg1401_part2_after_an_afos_restart_with_several_windows_each_handle_is_found_by_its_marker_page(tmp_path):
    """CFG-1389's lookup after a server restart took the one docked browser window Windows knows — with several, which handle
    is which window cannot be told that way: the window's own marker page tells it (the owner step finds it even hidden)."""
    popups = iter(["0xd3", "0xd4"])

    class Owner2(FakeOwner):
        def adopt(self, marker, owner_title):
            self.calls.append((marker, owner_title))
            return {"ok": True, "owner": "0x1", "popup": next(popups)}
    owner, win = Owner2(), FakeWindows({"docked": {"ok": True, "windows": ["0xd3", "0xd4"]}})
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "tab": 92}, {"ok": True}, {"ok": True, "window": 4}, {"ok": True, "tab": 93}, {"ok": True}]),
                 owner=owner, windows=win)
    _wins(h, [{"id": 3, "tabs": TABS[:1]}, {"id": 4, "tabs": TABS[1:2]}], current=3)
    assert d.op({"op": "show", **GEO, "win": 4}) == (200, {"ok": True})
    print(h.sent, win.calls)
    assert [m["win"] for m in h.sent if m["cmd"] == "dock.mark"] == [3, 4]
    assert "docked" not in win.verbs()
    assert [c for c in win.calls if c["cmd"] in ("dockhide", "dockshow")] == [{"cmd": "dockhide", "hwnd": "0xd3"}, {"cmd": "dockshow", "hwnd": "0xd4"}]
    assert d.hwnds == {3: "0xd3", 4: "0xd4"}


def test_cfg1626_a_single_docked_window_nobody_owns_is_owned_again_through_its_marker_page(tmp_path):
    """2026-12-20 12:4x live: Windows listed NO docked window owned by AFOS (office-dock 'docked' -> []) — the windows had been
    opened while the owner helper could not run (\\\\wsl.localhost unreachable, 26e8ea9f), so they stayed unowned and fell
    behind AFOS on every click. With one docked window the restarted server only looked for an OWNED frame and gave up; now it
    owns that window again through its marker page, as after a browser restart (CFG-1388)."""
    owner, win = FakeOwner(), FakeWindows({"docked": {"ok": True, "windows": []}})
    owner.answer = {"ok": True, "owner": "0x1", "popup": "0xe5"}
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "tab": 95, "window": 3}] * 4), owner=owner, windows=win)
    _mirror(h, TABS)
    assert d.op({"op": "show", **GEO}) == (200, {"ok": True})
    assert [m["cmd"] for m in h.sent if m["cmd"] in ("dock.mark", "dock.unmark")] == ["dock.mark", "dock.unmark"], h.sent
    assert len(owner.calls) == 1 and d.hwnds.get(3) == "0xe5", (owner.calls, d.hwnds)
    assert win.verbs()[0] == "docked" and {"cmd": "dockshow", "hwnd": "0xe5"} in win.calls, win.calls


def test_cfg1409_the_area_between_afos_bars_travels_with_every_placement_and_a_toggle_is_one_dock_snap_line(tmp_path):
    """The DEV: "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos, so that
    only top and bottom bar remain visible. restoring the window sends it back within the chat widget." The page sends AFOS's
    area between its bars (CSS px) beside the slot; the extension places a maximized window there and the next maximize back.
    Its "dock-snap" line says which way it went (max: true / false), numbers only."""
    assert dock.valid_geo({**GEO, "area": AREA}) == {**GEO, "area": AREA}
    assert dock.valid_geo(GEO) == GEO   # without it (an older page): as before
    for bad in ({"left": 0, "top": 44}, {**AREA, "width": "x"}, {**AREA, "height": 5}, "x"):
        assert dock.valid_geo({**GEO, "area": bad}) is None, bad
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "window": 3}]))
    d.open("https://orf.at/", {**GEO, "area": AREA})
    assert h.sent[-1]["area"] == AREA
    d.op({"op": "show", **GEO, "area": AREA})
    assert h.sent[-1] == {"cmd": "dock.show", **GEO, "area": AREA, "keep": True}
    box = {"left": 0, "top": 134, "width": 5120, "height": 1218}
    h.on_dock({"type": "event", "event": "dock.snap", "from": {"left": -8, "top": -8, "width": 5136, "height": 1416}, "state": "maximized", "to": box, "max": True})
    h.on_dock({"type": "event", "event": "dock.snap", "from": box, "state": "maximized", "to": {"left": 1, "top": 2, "width": 3, "height": 4}, "max": "no"})
    assert [x.get("max") for x in h.logged if x["kind"] == "dock-snap"] == [True, None]


def test_cfg1440_a_website_opened_in_a_browser_widget_lives_there_kept_across_a_restart(tmp_path):
    """CFG-1440 (the user: "trying to open a new website in THIS (coordinator) tab, opens it in the stranded web browser widget
    instead ... the browsers in the web widget get no tab buttons"), kept by CFG-1449's homes: every docked window lives in the
    chat, or — opened from a browser widget, or its button dragged there — in that widget; the mirror names each one's home. An
    AFOS restart keeps that; a window just opened, not in the mirror yet, keeps its home when a mirror from before it comes in
    first; a closed window leaves the record (an id that comes back later is a new window). What CFG-1440 did when the widget left
    the desk — its websites back into the chat — is replaced by Q-1449-REMOVE "Close them" (tests/test_dock_homes.py)."""
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4},
                                      {"ok": True, "created": True, "tab": 61, "window": 5}]))
    d.places = lambda: {"desk": "default", "panes": ["pane-1"]}
    place = lambda v: [(w["id"], w["home"]["place"]) for w in v["windows"]]   # noqa: E731
    d.open("https://a.example/", GEO)                     # "+" › Website in the chat
    d.open("https://b.example/", GEO, place="pane-1")     # the browser widget's own "+"
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}], current=4)
    assert place(d.view()) == [(3, "chat"), (4, "pane-1")], d.view()["windows"]
    e, h2 = _dock(tmp_path)   # an AFOS restart: the extension reports the same windows again
    _wins(h2, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}], current=4)
    assert place(e.view()) == [(3, "chat"), (4, "pane-1")]
    assert d.op({"op": "home", "win": 3, "place": "pane-1"}) == (200, {"ok": True})   # his drag
    assert d.op({"op": "home", "win": 4, "place": "chat"}) == (200, {"ok": True})
    assert place(d.view()) == [(3, "pane-1"), (4, "chat")]
    d.open("https://c.example/", GEO, place="pane-1")
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}], current=5)
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}, {"id": 5, "tabs": [TABS[2]]}], current=5)
    assert place(d.view()) == [(3, "pane-1"), (4, "chat"), (5, "pane-1")]
    _wins(h, [{"id": 4, "tabs": [TABS[1]]}, {"id": 5, "tabs": [TABS[2]]}], current=5)   # he closed 3: gone from the record
    _wins(h, [{"id": 3, "tabs": [TABS[0]]}, {"id": 4, "tabs": [TABS[1]]}, {"id": 5, "tabs": [TABS[2]]}], current=5)   # (an id never comes back)
    assert place(d.view()) == [(3, "chat"), (4, "chat"), (5, "pane-1")]


def test_cfg1449_the_page_opens_in_a_place_and_a_browser_widget_removed_through_the_api_closes_its_websites(afos):
    """POST /api/dock {op: open, place} opens it in that place (a browser widget the desk does not have: the chat — aos/dock.py);
    a browser widget removed through POST /api/panes (his ✕, or a session) closes its websites (Q-1449-REMOVE "Close them"), and
    {keep: "chat"} — his drag of the widget onto the chat — hands them to the chat; a session's pane removed that way puts its tab
    back into the desktop's tab list on the server (it was left out of it: after a reload it had no entry). Several browser
    widgets at once (CFG-1449); "Reset layout" keeps them (only their places go); a deleted desktop's websites close."""
    port, app, hands_dir = afos
    asked = []
    app.dock.open = lambda url, geo, owner_title=None, place="chat", restore=None: asked.append((url, place, restore)) or {"ok": True, "created": True, "window": 7}
    assert _post(port, "/api/dock", {"op": "open", "blank": True, **GEO, "place": "pane-2"})[0] == 200
    assert _post(port, "/api/dock", {"op": "open", "blank": True, **GEO})[0] == 200
    assert _post(port, "/api/dock", {"op": "open", "blank": True, **GEO, "place": 3, "restore": "z4"})[0] == 200
    assert asked == [("", "pane-2", None), ("", "chat", None), ("", "chat", "z4")], asked
    gone = []
    app.dock.close_place = lambda desk, pid: gone.append(("close", desk, pid)) or 2
    app.dock.move_place = lambda desk, pid, to: gone.append(("move", desk, pid, to)) or 1
    st, r = _post(port, "/api/panes", {"op": "add", "tab": "web:dock"})
    st2, r2 = _post(port, "/api/panes", {"op": "add", "tab": "web:dock"})
    assert (st, r["ok"], st2, r2["ok"]) == (200, True, 200, True) and r["id"] != r2["id"], (r, r2)   # two browser widgets
    assert app.dock_places() == {"desk": "default", "panes": [r["id"], r2["id"]]}
    assert _post(port, "/api/panes", {"op": "remove", "id": r["id"]}) == (200, {"ok": True, "tab": "web:dock", "closed": 2})
    assert _post(port, "/api/panes", {"op": "remove", "id": r2["id"], "keep": "chat"}) == (200, {"ok": True, "tab": "web:dock", "moved": 1})
    assert gone == [("close", "default", r["id"]), ("move", "default", r2["id"], "chat")], gone
    assert "web:dock" not in app.desks.view()["tabs"]   # the browser is no hand tab: its websites are its buttons
    assert _post(port, "/api/desktops/tabs", {"tabs": ["waity", "alpha"], "active": "waity"})[1]["ok"] is True
    st, r = _post(port, "/api/panes", {"op": "add", "tab": "alpha"})   # CFG-1494: a session's tab dragged out is a chat widget holding it
    assert st == 200 and r["id"].startswith("chatw-"), r
    assert _post(port, "/api/desktops/tabs", {"tabs": ["waity"], "active": "waity"})[1]["ok"] is True   # the page took it out (paneOut)
    gone_before = list(gone)
    assert _post(port, "/api/widget", {"op": "close", "key": r["id"], "order": [r["id"]]})[1]["ok"] is True   # its ✕ (the page ended its session first)
    assert app.desks.view()["tabs"] == ["waity"], "the tab goes with the widget, not back into the row (the user: 'just like close in main chat tab')"
    assert gone == gone_before + [("close", "default", r["id"])]   # a chat widget's websites close with it, as a browser widget's
    gone[:] = gone_before
    st, r = _post(port, "/api/panes", {"op": "add", "tab": "web:dock"})
    _, ra = _post(port, "/api/panes", {"op": "add", "tab": "alpha"})   # a chat widget (CFG-1494): Reset layout lets it go, its websites to the chat (CFG-1455)
    _post(port, "/api/reset-layout", {})
    print("after Reset layout:", _get(port, "/api/state")["panes"])
    assert _get(port, "/api/state")["panes"] == {r["id"]: {"tab": "web:dock"}}   # the browser widget stays, its websites in it
    assert gone == gone_before + [("move", "default", ra["id"], "chat")], gone
    closed = []
    app.dock.close_desk = lambda did: closed.append(did) or 0
    st, f = _post(port, "/api/desktops/fork", {"name": "Spare", "icon": app.desks.view()["list"][0]["icon"]})
    did = app.desks.active()
    assert _post(port, "/api/desktops/delete", {"id": did}) == (200, {"ok": True}) and closed == [did], (f, closed)


def test_the_first_builds_per_site_record_is_retired_its_closed_sites_never_come_back(tmp_path):
    with open(os.path.join(str(tmp_path), "dock.json"), "w", encoding="utf-8") as fh:   # as the live state/dock.json is today
        json.dump({"next": 4, "sites": {"site-1": {"url": "https://www.meteoswiss.admin.ch/", "title": "MeteoSwiss"},
                                        "site-2": {"url": "https://www.youtube.com/"}, "site-3": {"url": "https://www.linkedin.com/"}}}, fh)
    d, _ = _dock(tmp_path)
    assert not os.path.exists(os.path.join(str(tmp_path), "dock.json"))
    assert d.view() == {"tabs": [], "windows": [], "current": None, "window": False, "paired": True, "insets": None, "shown": [], "asleep": []}


def test_open_adds_a_tab_to_the_one_window_or_creates_it_placed_over_the_slot(tmp_path):
    # CFG-1401: the answer names the new Chrome tab, so the page makes it a chat tab of its own (static/dock.js buttons)
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41}, {"ok": True, "created": False, "tab": 42}]))
    assert d.open("https://www.youtube.com/", GEO) == {"ok": True, "created": True, "tab": 41}
    # no marker without the Windows helper; keep (CFG-1449): the extension steps no other place's website aside
    assert h.sent[-1] == {"cmd": "dock.show", "open": "https://www.youtube.com/", **GEO, "keep": True}
    _mirror(h, [{"id": 41, "url": "https://www.youtube.com/", "title": "YouTube", "active": True}])
    assert d.open("", GEO) == {"ok": True, "created": False, "tab": 42}                     # "+" › Website: his new-tab page
    assert h.sent[-1] == {"cmd": "dock.show", "open": "", **GEO, "keep": True}
    assert h.sent[-2] == {"cmd": "dock.hide", "win": 3}   # CFG-1449: the chat's website shown (its window) steps aside in its place
    n = len(h.sent)
    for bad in ("javascript:alert(1)", "file:///etc/passwd", None, "ftp://x"):
        assert d.open(bad, GEO)["ok"] is False, bad
    assert d.open("https://x.example/", {**GEO, "slot": {"left": 1}})["ok"] is False
    assert len(h.sent) == n   # nothing odd went to the browser
    for odd in ({"ok": True, "created": False}, {"ok": True, "created": False, "tab": "43"}, {"ok": True, "created": False, "tab": True}):
        h.answers.append(odd)   # an older extension, or an odd answer: no tab named, nothing else changes
        assert d.open("https://orf.at/", GEO) == {"ok": True, "created": False}, odd


def test_on_windows_a_new_window_opens_on_the_marker_page_the_helper_adopts_it_then_the_site_loads(tmp_path):
    owner = FakeOwner()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 41}]), owner=owner)
    r = d.open("https://www.youtube.com/", GEO, owner_title=TITLE)
    assert r["ok"] is True
    show = h.sent[0]
    assert show["marker"].startswith("AFOS dock ") and len(show["marker"]) == len("AFOS dock ") + 12
    assert owner.calls == [(show["marker"], TITLE)]
    assert h.sent[1] == {"cmd": "dock.go", "tab": 41, "url": "https://www.youtube.com/"}   # after the helper, never before
    assert d.view()["insets"] == [7, 0, 7, 7]
    _mirror(h, [{"id": 41, "url": "https://www.youtube.com/", "title": "YouTube", "active": True}])
    # CFG-1401 part 2: the next website is a window of its own — on its own marker page, owned through the helper too
    h.answers.append({"ok": True, "created": True, "tab": 43, "window": 4})
    d.open("", GEO, owner_title=TITLE)
    second = [m for m in h.sent if m.get("cmd") == "dock.show"][-1]
    assert second["marker"] != show["marker"] and second["insets"] == [7, 0, 7, 7] and len(owner.calls) == 2
    assert owner.calls[1] == (second["marker"], TITLE) and h.sent[-1] == {"cmd": "dock.go", "tab": 43, "url": ""}
    h.answers.append({"ok": True, "created": False, "tab": 44, "window": 4})   # an extension before 0.10: a tab in its one window
    d.open("https://orf.at/", GEO, owner_title=TITLE)
    assert len(owner.calls) == 2 and h.sent[-1]["cmd"] == "dock.show"   # nothing to own
    odd = FakeOwner({"ok": False, "error": "no AFOS window"})
    e, h2 = _dock(tmp_path / "x", FakeHands([{"ok": True, "created": True, "tab": 9}]), owner=odd)
    e.open("", GEO, owner_title="AFOS\" ; Remove-Item C:\\ -Recurse")
    assert odd.calls[0][1] == TITLE and h2.sent[-1] == {"cmd": "dock.go", "tab": 9, "url": ""}   # loads also when it failed


def test_show_places_and_activates_hide_and_close_relay(tmp_path):
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": False}, {"ok": True, "created": False}]))
    _mirror(h, TABS)
    assert d.op({"op": "show", **GEO}) == (200, {"ok": True})
    assert h.sent[-1] == {"cmd": "dock.show", **GEO, "keep": True}
    d.op({"op": "show", **GEO, "tab": 5})   # a click on a website button: that Chrome tab comes to the front
    assert h.sent[-1] == {"cmd": "dock.show", **GEO, "tab": 5, "keep": True}
    assert d.op({"op": "hide"}) == (200, {"ok": True}) and h.sent[-1] == {"cmd": "dock.hide", "win": 3}   # the one it shows (CFG-1449: named)
    assert d.op({"op": "close", "tabs": [5, 6]}) == (200, {"ok": True}) and h.sent[-1] == {"cmd": "dock.close", "tabs": [5, 6]}
    n = len(h.sent)
    for bad in ({"op": "show", **GEO, "slot": {**SLOT, "width": "900"}}, {"op": "show", **GEO, "slot": {**SLOT, "left": float("nan")}},
                {"op": "show", **GEO, "slot": {"left": 1, "top": 2, "width": 3}}, {"op": "show", **GEO, "slot": {**SLOT, "height": 99999}},
                {"op": "show", **GEO, "slot": {**SLOT, "left": True}}, {"op": "show", **GEO, "inner": {"width": 5120}},
                {"op": "show", **GEO, "at": {"x": "0", "y": 0}}, {"op": "show", "slot": SLOT, "inner": INNER},
                {"op": "show", **GEO, "tab": "5"}, {"op": "show", **GEO, "win": "3"}, {"op": "show", **GEO, "win": True},
                {"op": "show", **GEO, "area": {"left": 0, "top": 44}}, {"op": "close", "tabs": ["x"]}, {"op": "close", "tabs": 5},
                {"op": "nope"}, "x"):
        assert d.op(bad)[0] == 400, bad
    assert len(h.sent) == n   # nothing odd went to the browser


def test_a_closed_window_takes_every_website_button_along(tmp_path):
    d, h = _dock(tmp_path, FakeHands([{"ok": False, "gone": True, "error": "the docked window is closed"}]))
    _mirror(h, TABS)
    assert len(d.view()["tabs"]) == 3 and d.view()["window"] is True
    _mirror(h, [], window=None)   # he closed the window (or its last tab)
    assert d.view()["tabs"] == [] and d.view()["window"] is False
    _mirror(h, TABS)
    st, r = d.op({"op": "show", **GEO})   # gone while nothing was listening: told so, never a new window
    assert (st, r["ok"], r.get("gone")) == (200, False, True), r
    assert d.view()["tabs"] == []


def test_the_mirror_keeps_what_the_buttons_need_and_nothing_odd(tmp_path):
    d, h = _dock(tmp_path)
    _mirror(h, TABS + [{"id": "8", "url": "https://x.example/", "title": "x", "active": False},
                       {"id": 9, "url": "chrome-extension://abc/dock.html#AFOS%20dock%20x", "title": "AFOS dock x", "active": False},
                       {"id": 10, "url": "https://y.example/", "title": 5, "active": False}, "junk"])
    v = d.view()["tabs"]
    print(v)
    assert v == [{"id": 5, "url": "https://www.youtube.com/watch?v=a", "title": "A – YouTube", "active": False},   # no #fragment
                 {"id": 6, "url": "https://www.youtube.com/watch?v=b", "title": "B – YouTube", "active": True},
                 {"id": 7, "url": "", "title": "New Tab", "active": False},        # his new-tab page: no address
                 {"id": 9, "url": "", "title": "", "active": False},               # the marker page: neither
                 {"id": 10, "url": "https://y.example/", "title": "", "active": False}]
    for junk in ({"event": "dock.tabs", "window": 3, "tabs": "x"}, {"event": "dock.nope"}, "x", None):
        h.on_dock(junk)
    assert len(d.view()["tabs"]) == 5


def test_cfg1444_edges_new_tab_page_is_his_new_tab_page_too(tmp_path):
    """Corporate devices may have Edge only: its new-tab page (edge://newtab/) keeps its title, as Chrome's does."""
    d, h = _dock(tmp_path)
    _mirror(h, [{"id": 7, "url": "edge://newtab/", "title": "New tab", "active": True},
                {"id": 8, "url": "edge://settings/", "title": "Settings", "active": False}])
    assert d.view()["tabs"] == [{"id": 7, "url": "", "title": "New tab", "active": True},
                                {"id": 8, "url": "", "title": "", "active": False}]   # any other browser page: neither


def test_every_placement_is_one_dock_geom_line_numbers_only(tmp_path):
    junk = dict(GEOM, url="https://secret.example/?code=1", title="Inbox (3) – private", zoom=0.8,
                inner={"width": 6400, "height": 1637.5, "url": "x"}, actual={**GEOM["actual"], "title": "t"})
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 1, "geom": junk}, {"ok": True}]))
    d.open("https://secret.example/?code=1", GEO)
    d.op({"op": "show", **GEO})   # nothing moved (no geom): no line
    assert len(h.logged) == 1
    line = h.logged[0]
    print(line)
    assert line["kind"] == "dock-geom" and line["zoom"] == 0.8 and line["afos"] == GEOM["afos"]
    assert line["target"] == GEOM["target"] and line["actual"] == GEOM["target"] and line["slot"] == SLOT
    assert line["inner"] == {"width": 6400, "height": 1637.5}
    text = json.dumps(line)
    assert "secret" not in text and "Inbox" not in text and "http" not in text and "title" not in text


def test_where_the_page_starts_is_measured_on_windows_and_measured_again_only_when_a_size_changes(tmp_path):
    """The DEV's live test 2: the inferred frame put the window ~100 px left and ~90 px high. On Windows the helper measures where
    the AFOS page itself starts in its window; the extension places from that. Measured again when the page's inner size
    changes, or when the extension finds the AFOS window's size changed since (stale) — never on a pure move."""
    m = FakeMeasurer()
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 1, "geom": GEOM}, {"ok": True}, {"ok": True},
                                      {"ok": True, "geom": {**GEOM, "stale": True}}, {"ok": True, "geom": GEOM}]), measurer=m)
    d.open("https://example.org/", GEO, owner_title=TITLE)
    assert m.calls == [(TITLE, {"width": 5120, "height": 1310})]   # the page's inner size × zoom (1 until known)
    assert h.sent[0]["content"] == {"dx": 7, "dy": 85, "width": 2574, "height": 1399}
    line = h.logged[0]
    assert line["content"] == {"dx": 7, "dy": 85, "rect": {"left": 1280, "top": 85, "width": 2318, "height": 1307}, "scale": 1}, line
    moved = {**GEO, "at": {"x": 100, "y": 0}}   # a pure move: the same inner size
    d.op({"op": "show", **moved})
    assert len(m.calls) == 1 and h.sent[-1]["content"]["dx"] == 7
    d.op({"op": "show", **GEO, "inner": {"width": 4800, "height": 1310}})   # a side panel opened: the page got narrower
    assert len(m.calls) == 2 and m.calls[-1][1] == {"width": 4800, "height": 1310}
    n = len(h.sent)
    d.op({"op": "show", **GEO, "inner": {"width": 4800, "height": 1310}})   # the extension finds the window resized since
    assert len(m.calls) == 3 and len(h.sent) == n + 2 and "open" not in h.sent[-1], h.sent[n:]   # measured again, shown again


def test_a_failed_measurement_leaves_the_inference_and_the_helper_reads_child_windows(tmp_path):
    m = FakeMeasurer([{"ok": False, "error": "no AFOS window"}])
    d, h = _dock(tmp_path, FakeHands([{"ok": True, "created": True, "tab": 1}]), measurer=m)
    d.open("https://example.org/", GEO)
    assert "content" not in h.sent[0]
    seen = []

    def runner(argv, cwd, timeout):   # 125 %: the helper answers in physical pixels; the server turns them into DIPs
        seen.append((argv, cwd))
        return 0, '{"ok":true,"window":{"left":1591,"top":0,"width":3218,"height":1749},"content":{"left":1600,"top":106,"width":2898,"height":1634},"scale":1.25,"candidates":2}\r\n', ""
    r = dock.Measurer("/x/tools/afos-content.ps1", runner=runner, winpath=lambda p: "C:\\x\\tools\\afos-content.ps1").measure(TITLE, {"width": 2318, "height": 1307})
    print(r)
    assert seen[0][0] == ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                          "C:\\x\\tools\\afos-content.ps1", "-Owner", TITLE, "-Width", "2318", "-Height", "1307"] and seen[0][1] == "/mnt/c"
    assert r == {"ok": True, "dx": 7.2, "dy": 84.8, "width": 2574.4, "height": 1399.2,
                 "rect": {"left": 1280.0, "top": 84.8, "width": 2318.4, "height": 1307.2}, "scale": 1.25}
    bad = dock.Measurer("/x.ps1", runner=lambda a, cwd, timeout: (0, '{"ok": false, "error": "no AFOS window"}', ""), winpath=lambda p: "C:\\x.ps1")
    assert bad.measure(TITLE, None)["ok"] is False
    src = open(os.path.join(os.path.dirname(dock.__file__), "..", "tools", "afos-content.ps1"), encoding="utf-8").read()
    for needle in ("Chrome_RenderWidgetHostHWND", "EnumChildWindows", "GetWindowRect", "GetDpiForWindow", "IsWindowVisible",
                   "ConvertTo-Json", "param(", "$Owner", "$Width"):
        assert needle in src, needle


def test_without_a_paired_browser_open_and_show_say_so_and_hide_is_quiet(tmp_path):
    h = FakeHands(connected=False)
    d, _ = _dock(tmp_path, h)
    assert "AFOS hands" in d.open("https://example.org/", GEO)["error"]
    st, r = d.op({"op": "show", **GEO})
    assert st == 200 and r["ok"] is False and "AFOS hands" in r["error"]
    assert d.op({"op": "hide"}) == (200, {"ok": True}) and h.sent == []
    assert d.view()["paired"] is False


def test_the_owner_helper_runs_powershell_from_a_windows_cwd_and_reads_its_json(tmp_path):
    seen = []

    def runner(argv, cwd, timeout):
        seen.append((argv, cwd, timeout))
        return 0, 'Add-Type noise\r\n{"ok":true,"owner":"0x1a2b","popup":"0x3c4d","insets":[7,0,7,7]}\r\n', ""
    o = dock.Owner("/x/tools/dock-owner.ps1", runner=runner, winpath=lambda p: "C:\\x\\tools\\dock-owner.ps1")
    assert o.adopt("AFOS dock 0123456789ab", TITLE) == {"ok": True, "owner": "0x1a2b", "popup": "0x3c4d", "insets": [7, 0, 7, 7]}
    argv, cwd, timeout = seen[0]
    assert argv == ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                    "C:\\x\\tools\\dock-owner.ps1", "-Popup", "AFOS dock 0123456789ab", "-Owner", TITLE]
    assert cwd == "/mnt/c" and 5 <= timeout <= 60   # never a \\wsl.localhost cwd
    for out in ((1, "", "boom"), (0, "not json", ""), (0, '{"ok": false, "error": "no AFOS window"}', "")):
        o2 = dock.Owner("/x.ps1", runner=lambda a, cwd, timeout, out=out: out, winpath=lambda p: "C:\\x.ps1")
        r2 = o2.adopt("AFOS dock 0123456789ab", TITLE)
        assert r2["ok"] is False and isinstance(r2.get("error"), str), r2

    def broken(argv, cwd, timeout):
        raise OSError("powershell.exe not found")
    assert dock.Owner("/x.ps1", runner=broken, winpath=lambda p: "C:\\x.ps1").adopt("AFOS dock 0123456789ab", TITLE)["ok"] is False


def test_a_helper_falls_back_to_the_wsl_dollar_share_when_wsl_localhost_is_unreachable():
    # 2026-12-19 21:4x live: Windows could not see \\wsl.localhost\Ubuntu\... (\\wsl$\Ubuntu\... worked) after WSL had
    # been restarted from an elevated script; every helper failed, so no window was measured or owned (25 px off, hidden).
    from aos import winshare
    winshare.reset()   # the share name is process-wide state
    seen = []
    missing = ("The argument '\\\\wsl.localhost\\Ubuntu\\x\\tools\\dock-owner.ps1' to the -File parameter does not exist. "
               "Provide the path to an existing '.ps1' file as an argument to the -File parameter.")

    def runner(argv, cwd, timeout):
        path = argv[argv.index("-File") + 1]
        seen.append(path)
        if path.startswith("\\\\wsl.localhost\\"):
            return 0, missing, ""   # measured live: PowerShell exits 0 when the -File script is not there
        return 0, '{"ok":true,"owner":"0x1a2b","popup":"0x3c4d"}\r\n', ""
    win = lambda p: "\\\\wsl.localhost\\Ubuntu\\x\\tools\\dock-owner.ps1"   # noqa: E731
    o = dock.Owner("/x/tools/dock-owner.ps1", runner=runner, winpath=win)
    r = o.adopt("AFOS dock 0123456789ab", TITLE)
    assert r.get("ok") is True, (r, seen)
    assert seen == ["\\\\wsl.localhost\\Ubuntu\\x\\tools\\dock-owner.ps1", "\\\\wsl$\\Ubuntu\\x\\tools\\dock-owner.ps1"], seen
    seen.clear()   # learned: the next call (any helper) goes to \\wsl$ first, no failing round trip each time
    m = dock.Measurer("/x/tools/afos-content.ps1", runner=runner, winpath=lambda p: "\\\\wsl.localhost\\Ubuntu\\x\\tools\\afos-content.ps1")
    m._call(["-Owner", TITLE])
    assert seen == ["\\\\wsl$\\Ubuntu\\x\\tools\\afos-content.ps1"], seen
    seen.clear()   # another failure (not the missing-file one) is not retried
    bad = dock.Owner("/y.ps1", runner=lambda a, cwd, timeout: (seen.append(a[a.index("-File") + 1]) or (1, "", "boom")),
                     winpath=lambda p: "C:\\y.ps1")
    assert bad.adopt("AFOS dock 0123456789ab", TITLE)["ok"] is False and seen == ["C:\\y.ps1"], seen
    winshare.reset()


def test_the_helper_script_finds_windows_by_title_and_sets_the_owner():
    src = open(os.path.join(os.path.dirname(dock.__file__), "..", "tools", "dock-owner.ps1"), encoding="utf-8").read()
    for needle in ("EnumWindows", "GetWindowText", "SetWindowLongPtr", "-8", "DwmGetWindowAttribute", "GetDpiForWindow",
                   "ConvertTo-Json", "param(", "$Popup", "$Owner"):
        assert needle in src, needle


# ---- the server's door: POST /api/dock, GET /api/dock, the state the page reads, the log ----------------------------------
@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    state = tmp_path / "state"
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    app = httpd.RequestHandlerClass.app
    app.hands.timeout = 3.0
    yield httpd.server_address[1], app, str(state / "hands")
    httpd.shutdown()


def _post(port, path, body):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _get(port, path):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=10) as r:
        return json.loads(r.read())


def test_the_page_opens_websites_into_the_one_window_and_reads_its_tabs(afos):
    port, app, hands_dir = afos
    assert app.dock.owner is None   # a test copy never runs the Windows helper
    st, r = _post(port, "/api/dock", {"op": "open", "text": "youtube.com", **GEO})
    assert st == 200 and r["ok"] is False and "AFOS hands" in r["error"]   # no browser paired yet
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    ext = FakeExtension(port, pairing)
    ext.pair()

    def extension_side():
        m = ext.next()
        assert m == {"id": m["id"], "cmd": "dock.show", "open": "https://youtube.com", **GEO, "keep": True}, m
        ext.reply(m, ok=True, created=True, tab=4, geom=GEOM)
        m = ext.next()
        assert m == {"id": m["id"], "cmd": "dock.show", "open": "", **GEO, "keep": True}, m   # "+" › Website
        ext.reply(m, ok=True, created=False, tab=5)
        ext.ws.send_text(json.dumps({"type": "event", "event": "dock.tabs", "window": 3, "tabs": [
            {"id": 4, "url": "https://www.youtube.com/", "title": "YouTube", "active": False},
            {"id": 5, "url": "chrome://newtab/", "title": "New Tab", "active": True}]}))
    t = threading.Thread(target=extension_side)
    t.start()
    assert _post(port, "/api/dock", {"op": "open", "text": "youtube.com", **GEO, "owner": TITLE}) == (200, {"ok": True, "created": True, "tab": 4})
    assert _post(port, "/api/dock", {"op": "open", "blank": True, **GEO}) == (200, {"ok": True, "created": False, "tab": 5})
    t.join()
    for _ in range(50):
        if len(_get(port, "/api/dock")["tabs"]) == 2:
            break
        threading.Event().wait(0.05)
    v = _get(port, "/api/dock")
    assert [(x["id"], x["url"], x["active"]) for x in v["tabs"]] == [(4, "https://www.youtube.com/", False), (5, "", True)]
    assert v == _get(port, "/api/state")["dock"]
    events = open(app._dp("events.jsonl"), encoding="utf-8").read()
    assert '"how": "docked"' in events and "youtube.com" in events   # logged like a Website widget's address (UN-110)
    geo = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8") if '"dock-geom"' in x]
    assert len(geo) == 1 and geo[0]["target"] == GEOM["target"] and "youtube" not in json.dumps(geo)
    ext.ws.send_text(json.dumps({"type": "event", "event": "dock.tabs", "window": None, "tabs": []}))   # he closed the window
    for _ in range(50):
        if not _get(port, "/api/dock")["tabs"]:
            break
        threading.Event().wait(0.05)
    assert _get(port, "/api/dock")["tabs"] == [] and _get(port, "/api/dock")["window"] is False


def test_a_line_typed_on_the_browser_tab_tells_the_coordinator_which_page_he_is_viewing(afos):
    """The DEV: "there is no chat control below, so how would i tell you in afos that you should fill out a form on the page i am
    viewing right now?" — the chat input stays below the docked browser; its line goes to the Coordinator session as usual,
    with the docked Chrome tab he is viewing (its id — the hands broker's tab id — and its host), so "fill the rest of this
    form" has its target. The tab must be one of the docked window's; the host comes from the mirror, not from the page."""
    port, app, hands_dir = afos
    from test_mailbox_server import outbox_texts
    app.cfg.brain = "fleet"
    # CFG-1705: the Coordinator is a busy session with a known id; its lines are mail in its outbox — what the session gets is read there
    app.fleet_client = type("F", (), {"read": lambda self: "", "_call": lambda self, *a, **kw: (0, "cfg-agent-fleet: busy, pid 11, context 40 %\n", ""),
                                      "at": lambda self, p: self})()
    app.session_record = lambda pid: {"status": "busy", "sessionId": "coord"}
    app.transcript_for = lambda pid: None
    lines = type("L", (), {"__getitem__": lambda self, i: outbox_texts(app.cfg.home, "coord")[i]})()
    app.dock.event({"event": "dock.tabs", "window": 3, "tabs": [
        {"id": 5, "url": "https://www.example.org/form?step=2", "title": "Order – Example", "active": True},
        {"id": 6, "url": "https://orf.at/", "title": "ORF", "active": False}]})
    st, r = _post(port, "/api/chat", {"text": "fill the rest of this form", "page": {"tab": 5}})
    assert st == 200 and r.get("why") == "queued", r
    print(lines[-1])
    # CFG-1441 (the user: "also when i tell the chat to look at a paper or page and close the tab afterwards, if i see that correctly
    # it would be gone and unfindable because you seem to put internal id into the context instead of url"): the page's full address,
    # so it stays findable after he closed the tab — and the tab id for the hands. Its follow-up (the user: "full url yes, title no,
    # why would the title be required to identify an url??? why make wasteful choices with no benefit at all???"): no title
    assert lines[-1] == ("fill the rest of this form [AFOS: he is looking at https://www.example.org/form?step=2 "
                         "(the docked browser's tab 5 — the hands act there: tools/hands.py read 5)]"), lines[-1]
    assert "Order" not in lines[-1], f"the page's title is no part of the line: {lines[-1]}"
    app.dock.event({"event": "dock.tabs", "window": 3, "tabs": [   # an address that would end the line early: made harmless
        {"id": 7, "url": "https://x.example/a[1]?q=\"b\"", "title": "Paper [v2] \"draft\"\nsecond", "active": True}]})
    _post(port, "/api/chat", {"text": "read this", "page": {"tab": 7}})
    print(lines[-1])
    assert lines[-1] == ("read this [AFOS: he is looking at https://x.example/a%5B1%5D?q=%22b%22 "
                         "(the docked browser's tab 7 — the hands act there: tools/hands.py read 7)]"), lines[-1]
    app.dock.event({"event": "dock.tabs", "window": 3, "tabs": [{"id": 8, "url": "chrome://newtab/", "title": "New Tab", "active": True}]})
    _post(port, "/api/chat", {"text": "open orf", "page": {"tab": 8}})
    assert lines[-1] == ("open orf [AFOS: he is looking at his new-tab page (the docked browser's tab 8 — the hands act there: "
                         "tools/hands.py read 8)]"), lines[-1]
    for page in ({"tab": 99}, {"tab": "5"}, {"tab": True}, "x", None):   # not a tab of the docked window: no context
        _post(port, "/api/chat", {"text": "hello", "page": page})
        assert lines[-1] == "hello", (page, lines[-1])


def test_the_callers_door_cannot_drive_the_dock(afos):
    port, app, hands_dir = afos
    caller = open(os.path.join(hands_dir, "caller.token")).read().strip()
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/hands/call", data=json.dumps({"cmd": "dock.show"}).encode(),
                                 headers={"Content-Type": "application/json", "X-Hands-Key": caller})
    with pytest.raises(urllib.error.HTTPError) as e:
        urllib.request.urlopen(req, timeout=10)
    assert e.value.code == 400
    assert app.hands.relay({"cmd": "form.fill", "tab": 1})["ok"] is False   # relay carries dock.* only
    assert hands.COMMANDS == ("tabs", "open", "form.read", "form.fill", "highlight", "release")


def test_cfg1630_every_close_afos_sends_is_one_dock_close_line_naming_its_route(tmp_path):
    """CFG-1630 (2026-12-20 15:39: a docked Outlook window closed and nothing said who closed it): every dock.close AFOS relays is
    one "dock-close" hands-log line — the route (button: a website button's ×; place: a browser or chat widget removed; desk: a
    desktop deleted) and how many tabs. No line for a close means AFOS did not close it (Chrome, the site, or his own click)."""
    d, h = _dock(tmp_path, FakeHands([{"ok": True}] * 4))
    _mirror(h, TABS)
    assert d.op({"op": "close", "tabs": [5, 6]}) == (200, {"ok": True})
    closes = [x for x in h.logged if x.get("kind") == "dock-close"]
    assert closes == [{"kind": "dock-close", "route": "button", "tabs": 2}], h.logged
    n = len(h.logged)
    d.op({"op": "close", "tabs": ["x"]})   # refused: nothing relayed, nothing logged
    assert len(h.logged) == n
    assert d.close_desk(dock.DEFAULT_DESK) == 1   # the mirrored window lives in the default desktop's chat
    assert [x for x in h.logged if x.get("kind") == "dock-close"][-1] == {"kind": "dock-close", "route": "desk", "tabs": len(TABS)}


def test_cfg1630_a_window_that_leaves_the_mirror_is_one_dock_lost_line(tmp_path):
    """…and the moment the extension stops listing a docked window is on record too ("dock-lost", the window id)."""
    d, h = _dock(tmp_path)
    _mirror(h, TABS)
    assert not [x for x in h.logged if x.get("kind") == "dock-lost"]
    _mirror(h, [], window=None)
    assert [x for x in h.logged if x.get("kind") == "dock-lost"] == [{"kind": "dock-lost", "win": 3}], h.logged
