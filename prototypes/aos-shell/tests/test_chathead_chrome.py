"""The chat widget's header, its "+" and the docked browser's buttons in a real headless Chromium, offline (UN-093 CFG-1228;
UN-090 CFG-1219; CFG-1328 fix round 2026-12-07): 3-letter short names with the DEV's rule for clashes ("Initials of the
parts"), the Coordinator tab without "<name> · "; on hover the user's bookmarks bar as icons only, in its order, folders with
drop-downs and nested sub-folders, the rest under a ▾ (the DEV: "use my bar order for now and include the folders"); the chat input below the
browser, its line carrying the tab he views; a bookmark, "+" › Website (a blank tab: "the plus website should just open a blank chrome
page") and the YouTube button each add a website to the docked browser (POST /api/dock open); the docked windows, seeded into
the server's mirror as the extension would report them, are one button per website AFOS opened — each a window of its own,
never merged by site, a page a site opened itself a tab of its window (CFG-1401 and its part 2, the DEV: "chrome has its own
control for sub-tabs", Q-1401-WINDOWS "One window per AFOS tab") — and "+N ▾" for what does not fit (the DEV: "open tabs show up
to a certain number")."""
import json
import os
import shutil
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server
from aos import apps

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
PROJECTS = ["cfg-agent-fleet", "eMotion", "eMotion.implementation", "agent-fleet", "agent-fleet-pro", "agent-fleet-mobile", "alpha"]
# the docked windows as the extension reports them (CFG-1401 part 2: one per website AFOS opened — "+" › Website, a bookmark,
# the YouTube button): YouTube (with a page YouTube opened itself, 101, in front), YouTube again, ORF, and fourteen other sites
# (more than fit); the window AFOS shows is the first
TAB = lambda i, url, title, active: {"id": i, "url": url, "title": title, "active": active}   # noqa: E731
WINS = ([{"id": 10, "tabs": [TAB(100, "https://www.youtube.com/watch?v=0", "Video 0 – YouTube", False),
                             TAB(101, "https://www.youtube.com/watch?v=1", "Video 1 – YouTube", True)]},
         {"id": 11, "tabs": [TAB(102, "https://www.youtube.com/watch?v=2", "Video 2 – YouTube", True)]},
         {"id": 12, "tabs": [TAB(200, "https://orf.at/", "ORF", True)]}]
        + [{"id": 30 + i, "tabs": [TAB(300 + i, f"https://site{i}.example/", f"Site {i}", True)]} for i in range(14)])
KEYS = [w["id"] for w in WINS]


class _Site(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"<title>Fixture site</title>")


EXTRA = [{"type": "url", "name": f"Extra {i}", "url": f"https://extra{i}.example/"} for i in range(60)]


@pytest.fixture
def afos(tmp_path):
    site = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    site_url = f"http://127.0.0.1:{site.server_address[1]}/"
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config"):
        (fleet / d).mkdir(parents=True)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in PROJECTS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in PROJECTS:
        (tmp_path / n).mkdir()
    bookmarks = tmp_path / "Bookmarks"   # Chrome's own file format (aos/apps.py bookmarks()); more than the header holds
    bookmarks.write_text(json.dumps({"roots": {"bookmark_bar": {"children": [
        {"type": "url", "name": "GitHub", "url": "https://github.com/"},
        {"type": "folder", "name": "News", "children": [
            {"type": "url", "name": "ORF", "url": "https://orf.at/"},
            {"type": "folder", "name": "Tech", "children": [{"type": "url", "name": "Heise", "url": "https://www.heise.de/"}]}]},
        {"type": "url", "name": "Fixture", "url": site_url}] + EXTRA}}}))
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.apps = apps.Apps(lister=lambda: [], bookmark_file=str(bookmarks))
    app.dock.event({"event": "dock.tabs", "windows": WINS, "current": 10})   # as the paired extension would report its windows
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", site_url
    httpd.shutdown()
    site.shutdown()


def test_chat_header_short_names_bookmark_favicons_and_the_docked_browsers_buttons(afos):
    base, site = afos
    r = subprocess.run(["node", os.path.join(HERE, "chathead.check.mjs")], capture_output=True, text=True, timeout=180,
                       env={**os.environ, "AOS_CH_BASE": base, "AOS_CH_SITE": site,
                            # CFG-1401's tab row, when the caller wants the screenshots (as tests/test_homequeue_chrome.py)
                            "AOS_CH_SHOT": os.path.join(os.environ["CFG1407_SHOTS"], "cfg1401-website-tabs.png") if os.environ.get("CFG1407_SHOTS") else ""})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    names = {k: label for k, label, _ in out["tabs"]}
    # the Coordinator's tab is titled "Home" (CFG-1407, the DEV: "it should be titled HOME in that case", "not in capitals though")
    assert names == {"cfg-agent-fleet": "Home", "eMotion": "emo", "eMotion.implementation": "emi", "agent-fleet": "af",
                     "agent-fleet-pro": "afp", "agent-fleet-mobile": "afm", "alpha": "alp"}, names
    assert all(title.startswith(k) for k, _, title in out["tabs"]), out["tabs"]
    assert out["coord_name"] not in out["coord_text"], (out["coord_name"], out["coord_text"])   # the tab without "<name> · "
    # the header: "Coordinator" until hovered; then the user's bar — icons only, its order, News a folder with ORF and the
    # nested Tech › Heise, as many as fit, the rest under ▾ (the DEV: "use my bar order for now and include the folders")
    assert out["before"] == {"title": "Coordinator", "bar": "none"}, out["before"]
    h = out["hover"]
    assert h["title"] == "none" and h["bar"] != "none", h
    assert h["order"][:4] == ["https://github.com/", "folder:News", site, "https://extra0.example/"] and len(h["order"]) == 63, h["order"][:5]
    assert h["text"] == "" and all(h["icons"]) and h["tips"] == ["GitHub", "News", "Fixture", "Extra 0"], h
    assert 4 <= h["shown"] < 63 and h["more"] is True and h["fits"] is True, h
    assert out["news"] == ["ORF", "Tech ▸"] and out["tech"] == ["Heise"] and out["bar_while_menu"] != "none" and out["menu_closed"] is True, out
    assert out["overflow"] == [f"Extra {i}" for i in range(h["shown"] - 3, 60)], (h["shown"], out["overflow"][:3])
    # every way in adds a tab to the docked browser through POST /api/dock open, with the slot in CSS pixels
    assert out["bookmark_open"]["text"] == site and out["geo_ok"] is True, out["bookmark_open"]
    assert "AFOS hands" in out["slot_note"], out["slot_note"]   # no extension in this browser: the slot says so
    # CFG-1469: "Office document ▸" with its kinds folded below it (Writer, Calc, Impress, Draw), between Website and Project session…
    # CFG-1713: Scratchpad is real — the last row, where its placeholder was
    assert out["menu"] == ["New tab", "website", "office", "office-kinds", "session", "Person chat", "Mixed chat", "scratchpad"], out["menu"]
    assert out["menu_nyi"] == ["newtab-person", "newtab-mixed"], out["menu_nyi"]
    assert out["website_open"]["blank"] is True and "text" not in out["website_open"] and out["menu_after"] is True, out["website_open"]
    assert out["session_tab"] == "alpha" and "not yet implemented" in out["person_toast"], (out["session_tab"], out["person_toast"])
    assert out["youtube_opens"] == ["https://www.youtube.com/", "https://www.youtube.com/"], out["youtube_opens"]
    assert out["youtube_active"] == "web:dock"
    # the docked windows (CFG-1401, the DEV: "the plus website ... should open a new tab, not merge websites into the same chrome
    # pseudo tab. the favorites also. chrome has its own control for sub-tabs"; part 2, Q-1401-WINDOWS "One window per AFOS
    # tab"): one button per website AFOS opened, each its own window — YouTube's two are two, never one with a ▾; the page
    # YouTube opened itself (101) is a tab of its window, no button of its own; the rest under "+N ▾"
    b = out["buttons"]
    assert b["keys"] == KEYS, b["keys"]
    assert b["sites"][:3] == ["youtube.com", "youtube.com", "orf.at"] and len(b["sites"]) == 17, b["sites"]
    assert b["labels"][0] == b["labels"][1], b["labels"]   # the same site twice: two tabs with the same name
    assert b["site_menus"] == 0, b   # no site ▾: the window's own tab strip holds its sub-tabs
    assert b["on"] == [] and out["on_browser"] == [10], (b["on"], out["on_browser"])   # lit only while the browser is the chat's tab
    assert "1 more tab" in b["titles"][0] and "more tab" not in b["titles"][1], b["titles"]
    assert 2 <= len(b["shown"]) < 17 and b["more"] == f"+{17 - len(b['shown'])} ▾" and b["fits"] is True, b
    assert b["shown"] == b["keys"][:len(b["shown"])], b   # the first ones he opened are the ones shown
    assert out["more_menu"] == b["keys"][len(b["shown"]):], (out["more_menu"], b)   # one entry per hidden website, never its sub-tabs
    # a click shows that website's window (show {win}); its button is the lit one at once
    assert out["activate"] and out["activate"]["win"] == out["more_menu"][0] and "tab" not in out["activate"], out["activate"]
    assert out["active_after"] == "web:dock" and out["on_after"] == [out["more_menu"][0]], (out["active_after"], out["on_after"])
    # the chat input below the browser (the slot ends above it); its line goes to the Coordinator with the tab he views: the
    # active tab of the website shown (YouTube's own page, in front in its window)
    lay = out["layout"]
    assert lay and lay["bar_height"] > 20 and lay["slot_bottom"] <= lay["bar_top"], lay
    # … and his view (CFG-1441: typed in the chat, the browser its tab; tests/test_websend_chrome.py covers the rest)
    assert {k: v for k, v in out["chat"].items() if k not in ("ui", "send")} == {"text": "fill the rest of this form", "page": {"tab": 101}}, out["chat"]   # send: the page's id (CFG-1705)
    # CFG-1441 B3 (the user: "Name them"): the browser by the page it shows — its host, then its title
    assert out["chat"]["ui"]["typed"] == "the chat" and out["chat"]["ui"]["chat"] == "browser www.youtube.com: Video 1 – YouTube", out["chat"]
    # CFG-1409: AFOS's area between its bars travels with every placement (CSS px, full width)
    assert all(d.get("area") and d["area"]["left"] == 0 and d["area"]["height"] > 100 for d in out["opens_and_shows"]), out["opens_and_shows"][:2]
    # CFG-1454 (the user: "the normal website widget still missing the favorites in the title bar (should be equivalent to coordinator
    # title bar)"): a Website widget's and a chat widget's header show his bar on hover in place of the site or the name, in the
    # chat's order, at the same height (CFG-1372: nothing below moves); a bookmark opens in that widget
    f = out["fav"]
    print("favourites:", {k: (v["title"], v["bar"], v["height"]) for k, v in f.items() if isinstance(v, dict) and "bar" in v})
    for before, hover in (("webBefore", "webHover"), ("chatwBefore", "chatwHover")):
        assert f[before]["bar"] == "none" and f[before]["title"] != "none", f[before]
        assert f[hover]["bar"] == "flex" and f[hover]["title"] == "none", f[hover]
        assert f[hover]["order"] == h["order"], (hover, f[hover]["order"][:4])
        assert f[hover]["height"] == f[before]["height"], f"{hover}: the header jumped {f[before]['height']} -> {f[hover]['height']} px"
    assert f["webGo"] == {"op": "go", "id": f["ids"]["web"], "text": "https://github.com/"}, f["webGo"]
    assert f["chatwOpen"] and f["chatwOpen"]["text"] == "https://github.com/" and f["chatwOpen"]["place"] == f["ids"]["cw"], f["chatwOpen"]
