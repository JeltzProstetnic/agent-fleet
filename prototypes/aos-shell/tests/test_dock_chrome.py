"""The docked browser (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07; CFG-1401 part 2; CFG-1409) in a real Chromium, offline,
with the afos-hands extension: every website AFOS opens is a normal Chrome window of its own (the DEV Q-1401-WINDOWS "One window
per AFOS tab") and sits exactly where the chat's slot is — checked against what Chrome itself reports (the AFOS window's
bounds, the AFOS tab's zoom), also at 80 %; the docked windows are the chat's website buttons; the one shown steps aside
for another, is minimized and brought back as the chat changes; his maximize fills AFOS between its bars and the next one
puts it back; a tab or the window he closes takes its button along; every placement is a "dock-geom" line of numbers in the
hands log. The owner helper is a fake here (the real one acts on the user's Windows desktop only)."""
import json
import os
import shutil
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server
from aos import hands
from aos.version import TITLE

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


class _Site(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body = f"<title>Page {self.path.strip('/')}</title><p>a site in the docked browser</p>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(body)


class _Owner:
    """Stands in for tools/dock-owner.ps1: records what it was asked, answers as the real one does."""

    def __init__(self):
        self.calls = []

    def adopt(self, marker, title):
        self.calls.append((marker, title))
        time.sleep(0.3)   # PowerShell takes a moment; the window waits on its marker page meanwhile
        return {"ok": True, "owner": "0x1", "popup": "0x2", "insets": [0, 0, 0, 0]}


@pytest.fixture
def afos(tmp_path):
    for x in _afos(tmp_path):
        yield x[:5]


@pytest.fixture
def afos_favs(tmp_path):
    """…with two favourites in the browser's bookmarks bar (as aos/apps.py reads a Chrome Bookmarks file): the fixture site's."""
    for x in _afos(tmp_path):
        base, hands_dir, a, b, owner, app = x
        favs = [a + "fav-one", b + "fav-two"]
        marks = tmp_path / "Bookmarks"
        marks.write_text(json.dumps({"roots": {"bookmark_bar": {"children": [
            {"type": "url", "name": "Fav one", "url": favs[0]}, {"type": "folder", "name": "Work", "children": [
                {"type": "url", "name": "Fav two", "url": favs[1]}]}]}}}))
        app.apps.bookmark_file = str(marks)
        yield base, hands_dir, a, favs, owner, app


def _afos(tmp_path):
    site = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")
    state = tmp_path / "state"
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    owner = _Owner()
    app.dock.owner = owner
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    p = site.server_address[1]
    yield f"http://127.0.0.1:{httpd.server_address[1]}", str(state / "hands"), f"http://127.0.0.1:{p}/", f"http://localhost:{p}/", owner, app
    httpd.shutdown()
    site.shutdown()


class _Restarter(BaseHTTPRequestHandler):
    """The check's control port: POST /restart — the AFOS server goes down and comes back on the same port and state."""
    box = None

    def log_message(self, *a):
        pass

    def do_POST(self):
        self.box["restart"]()
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()


def test_cfg1449_websites_side_by_side_never_moved_unless_dragged_restored_where_they_were(tmp_path):
    """CFG-1449, the user verbatim: "having two or more websites open side by side is something every user will expect to work";
    "web pages should NOT move between layout elements except if dragged by the user"; "we need to keep track of which website
    was opened in which widget, taking into account the possibility of multiple browser widgets and multiple chat widgets and on a
    fresh start we need to reconstruct what was open where it was open"; Q-1449-REMOVE "Close them". The REAL extension, real
    windows, his real mouse drags, a real AFOS restart (same port, same state) and a real browser restart (tests/dock_multi.check.mjs)."""
    site = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")
    state = tmp_path / "state"
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    owner = _Owner()
    box = {}

    def start():
        httpd = server.make_server(cfg)
        httpd.RequestHandlerClass.app.dock.owner = owner
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        box["httpd"] = httpd

    def restart():   # as the process going down does: every connection closes — the extension's link too
        old = box["httpd"]
        link = old.RequestHandlerClass.app.hands.link
        old.shutdown()
        old.server_close()
        if link is not None:
            try:
                link.ws.close(1001, "AFOS restarts")
            except Exception:  # noqa: BLE001 — already closed
                pass
        box["restarts"] = box.get("restarts", 0) + 1
        start()
    start()
    box["restart"] = restart
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    ctl = ThreadingHTTPServer(("127.0.0.1", 0), type("Ctl", (_Restarter,), {"box": box}))
    threading.Thread(target=ctl.serve_forever, daemon=True).start()
    base, a = f"http://127.0.0.1:{cfg.port}", f"http://127.0.0.1:{site.server_address[1]}/"
    pairing = open(os.path.join(str(state / "hands"), "browsers", "pc", "pairing.token")).read().strip()
    try:
        r = subprocess.run(["node", os.path.join(HERE, "dock_multi.check.mjs")], capture_output=True, text=True, timeout=330,
                           env={**os.environ, "AOS_DOCK_BASE": base, "AOS_DOCK_PAIRING": pairing, "AOS_DOCK_A": a,
                                "AOS_DOCK_CONTROL": f"http://127.0.0.1:{ctl.server_address[1]}", "AOS_DOCK_SHOTS": os.environ.get("CFG1449_SHOTS", "")})
    finally:
        box["httpd"].shutdown()
        ctl.shutdown()
        site.shutdown()
    print(r.stderr[-1500:])
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["paired"] is True and box.get("restarts") == 1, box
    w, s = out["windows"], out["side"]
    # side by side: W1 in the browser widget made by his drag, W2 in the chat — both on the screen, each exactly on its slot
    assert out["drag_out"] and out["drag_out"]["kind"] in ("row", "col"), out["drag_out"]
    assert w["P1"] and s["w1"] == "shown" and s["w2"] == "shown" and s["w1_again"] == "shown", s
    assert [b[0] for b in s["chat"]] == [w["W2"]] and [b[0] for b in s["pane"]] == [w["W1"]], s
    p = out["pane_plus"]   # a website in P1 replaces P1's, never the chat's
    assert p["w3"] == "shown" and p["w1"] == "minimized" and p["w2"] == "shown", p
    sc = out["second"]   # his drag out of P1: a second browser widget — three websites on the screen at once
    assert out["drag_second"] and out["drag_second"]["kind"] in ("row", "col"), out["drag_second"]
    assert w["P2"] and w["P2"] != w["P1"] and (sc["w1"], sc["w2"], sc["w3"]) == ("shown", "shown", "shown"), sc
    assert sc["homes"] == {str(w["W1"]): [w["P1"], True], str(w["W2"]): ["chat", True], str(w["W3"]): [w["P2"], True]}, sc["homes"]
    assert out["follow"] == {"w1": "shown", "w2": "shown", "w3": "shown"}, out["follow"]
    c = out["covered"]   # a menu over the chat: only the chat's website steps aside
    assert c["w2"] == "minimized" and c["w1"] == "normal" and c["w3"] == "normal" and c["back"] == "shown" and c["w1_after"] == "shown", c
    t = out["typed"]   # each place names its own page
    assert t["sent"] == t["want"], t
    m = out["moved"]   # his drag of W1 onto the chat: it lives there now; the chat's other website steps aside there; P1 empty
    assert out["drag_back"] == {"kind": "strip", "id": None, "col": None}, out["drag_back"]
    assert m["w1"] == "shown" and m["w2"] == "minimized" and m["w3"] == "shown" and m["p1_idle"] is True and m["p1"] == [], m
    assert m["homes"] == {str(w["W1"]): ["chat", True], str(w["W2"]): ["chat", False], str(w["W3"]): [w["P2"], True]}, m["homes"]
    af = out["afos"]   # an AFOS restart: every button where it was, each place's website on its slot
    assert out["restart_status"] == 200 and sorted(af["panes"]) == sorted([w["P1"], w["P2"]]) and af["homes"] == m["homes"], af
    assert af["w1"] == "shown" and af["w3"] == "shown" and af["w2"] == "minimized" and af["p1_idle"] is True, af
    assert sorted(b[0] for b in af["chat"]) == sorted([w["W1"], w["W2"]]) and [b[0] for b in af["p2"]] == [w["W3"]], af
    b = out["browser"]   # a browser restart without its windows: each place's front reopened where it was, the rest sleeps there
    assert out["repaired"] is True
    print("sleeping right after the browser came back:", b["asleep_first"])
    assert sorted(b["windows"]) == sorted([["chat", ["w1"]], [w["P2"], ["w3"]]]), b["windows"]
    assert b["w1"] == "shown" and b["w3"] == "shown", b
    assert b["asleep"] == [["chat", "w2", True]] and b["chatSleepers"] == ["127.0.0.1"], b
    rm = out["removed"]   # P2's ✕ closes its website; nothing goes to the chat
    assert rm["gone"] is True and rm["panes"] == [w["P1"]] and rm["chatAfter"] == rm["chatBefore"] and rm["mirror"] == ["chat"], rm


def test_cfg1401_plus_website_reaches_the_servers_mirror_fresh_after_a_worker_restart_after_a_reload_and_two_connects(afos, monkeypatch):
    """The live fault of 2026-12-10 (afos-hands 0.10): his "+" › Website opened a window that was placed and owned, while GET
    /api/dock stayed {"tabs": [], "windows": [], "current": <that window>} — no website button, the page hid it at once; after
    his extension reload the hands log read unpaired → paired → pairing refused. The REAL extension in a real Chromium: after
    install, after its service worker was stopped and started again with a window docked, after his Reload with windows docked,
    and after two connects at once (what an install or a browser start does) whose first is answered last, "+" › Website must
    land in the server's mirror, the docked windows must stay in it, and no pairing is refused. The server here is a busy one:
    its welcome takes 300 ms (the live AFOS answers many polls; the worker meanwhile finds its docked windows again)."""
    base, hands_dir, _a, _b, _owner = afos
    welcome = hands.proof

    def busy(token, text):
        if text.startswith("server:"):
            time.sleep(0.3)
        return welcome(token, text)
    monkeypatch.setattr(hands, "proof", busy)
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    r = subprocess.run(["node", os.path.join(HERE, "dock_link.check.mjs")], capture_output=True, text=True, timeout=300,
                       env={**os.environ, "AOS_DOCK_BASE": base, "AOS_DOCK_PAIRING": pairing})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(r.stderr[-2000:])
    print(json.dumps(out))
    events = [x.get("event") for x in (json.loads(y) for y in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8")) if "event" in x]
    print("hands log events:", events)
    assert out["errors"] == [], out["errors"]
    assert out["paired"] is True
    assert out["race_reads"] == ["fast", "slow"], out["race_reads"]   # the two connects' reads came back the other way round
    for name in ("fresh", "restart", "reload", "race"):
        got = out.get(name) or {}
        assert got.get("window"), f"{name}: no docked window was made — measured worker {got.get('worker')}, /api/dock {got.get('api')}"
        assert got.get("listed") is True, f"{name}: window {got['window']} not in the server's mirror — measured /api/dock {got.get('api')}, worker {got.get('worker')}"
        assert got.get("button") is True and got.get("active") == "web:dock", f"{name}: no website button for it in the chat (active tab {got.get('active')}) — /api/dock {got.get('api')}"
    assert out["restart_stopped"] is True and out["restart_new_worker"] is True, (out["restart_stopped"], out["restart_new_worker"])
    assert out["restart_repaired"] is True and out["restart_kept"] is True, f"after the worker restart: measured /api/dock {out['restart_api']}"
    assert out["reload_new_worker"] is True, out["reload_new_worker"]
    assert out["reload_repaired"] is True, f"after the reload the link never showed connected: worker {out['reload_worker']}"
    assert out["reload_kept"] is True, f"after the reload the docked windows left the mirror: worker {out['reload_worker']}, /api/dock {out['final_api']}"
    assert out["reload_closed"] is True, f"a window closed after the reload stayed in the mirror: /api/dock {out['final_api']}"
    assert out["race_repaired"] is True, f"after two connects at once the link never showed connected: worker {out['race_worker']}"
    assert "pairing refused" not in events, events


def test_every_website_is_a_docked_window_of_its_own_at_the_slots_bounds(afos):
    base, hands_dir, a, b, owner = afos
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    shots = os.environ.get("CFG1401P2_SHOTS", "")   # screenshots of the AFOS page in the docked states, when the caller wants them
    r = subprocess.run(["node", os.path.join(HERE, "dock_ext.check.mjs")], capture_output=True, text=True, timeout=300,
                       env={**os.environ, "AOS_DOCK_BASE": base, "AOS_DOCK_PAIRING": pairing, "AOS_DOCK_A": a, "AOS_DOCK_B": b,
                            "AOS_DOCK_SHOTS": shots})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    assert out["paired"] is True
    # a NORMAL window (tab strip, address and bookmarks bar), first on its marker page, the helper asked, then the site
    assert out["type"] == "normal" and out["marker_seen"] is True, (out["type"], out["marker_seen"])
    assert owner.calls[0][0].startswith("AFOS dock ") and owner.calls[0][1] == TITLE, owner.calls
    assert out["hands_listed"] is True   # AFOS opened it: the hands may act there
    # exactly where Chrome's own numbers put the slot
    assert out["window"] == out["expected"] and out["window"]["width"] >= 200 and out["window"]["height"] >= 200, (out["window"], out["expected"])
    # CFG-1401 part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab"; his words: "the plus website ... should open a new tab, not
    # merge websites into the same chrome pseudo tab. the favorites also. chrome has its own control for sub-tabs"): every
    # website a window of its own — AFOS's window and three docked ones — each owned through its own marker page; one button
    # each, two of the same site two; the website shown before steps aside (minimized: no Windows helper here)
    assert out["normal_windows"] == 4, out["normal_windows"]
    assert out["docked_tabs"] == [["a1"], ["a2"], ["b"]], out["docked_tabs"]
    assert len(owner.calls) >= 3 and len({c[0] for c in owner.calls}) == len(owner.calls), owner.calls   # a fresh marker each
    assert out["states"] == ["minimized", "minimized", "normal"] and out["b_box"] == out["window"], (out["states"], out["b_box"])
    assert [x[:2] for x in out["buttons"]] == [["127.0.0.1", False], ["127.0.0.1", False], ["localhost", False]], out["buttons"]
    # a button shows its website's window over the slot; the one shown steps aside; its button is the lit one
    assert out["front"] and out["front"].endswith("/a1") and out["front_box"] == out["window"], (out["front"], out["front_box"])
    assert out["b_after"] == "minimized" and [x[2] for x in out["lit"]] == [True, False, False], (out["b_after"], out["lit"])
    # a page a site opens itself: a tab of its window, no chat tab of its own; its window's button stays the lit one
    assert out["sub_tabs"] == ["a1", "a1-popup"], out["sub_tabs"]
    assert out["sub_buttons"] == [["127.0.0.1", False, True], ["127.0.0.1", False, False], ["localhost", False, False]], out["sub_buttons"]
    # Q-1328-11-WHERE: the stopped tab's website button carries a red "stopped" mark and its Resume; the page its banner; his
    # click on Resume lifts the stop — the mark, the banner and the worker's stop go
    t = out["stopped_tab"]
    assert [m[:4] for m in out["mark"]] == [["127.0.0.1", "stopped", "Resume", str(t)]], out["mark"]
    red, green, blue = [int(x) for x in out["mark"][0][4].strip("rgba()").split(",")[:3]]
    assert red > 180 and green < 120 and blue < 120, out["mark"][0][4]   # red
    assert out["banner_on"] == "Fleet stopped here — Resume", out["banner_on"]
    # review F1: the AFOS Origin faked by a local process passes the server, the extension refuses it (no press of his)
    assert out["forged"]["status"] == 200 and out["forged"]["body"]["ok"] is False and "press" in out["forged"]["body"]["error"], out["forged"]
    assert out["mark_after_forged"] == 1, out["mark_after_forged"]
    assert out["mark_after"] == "none" and out["banner_after"] is None and out["worker_stopped"] == [], (out["mark_after"], out["banner_after"], out["worker_stopped"])
    log = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8")]
    assert any(x.get("event") == "resumed" and x.get("tab") == t and x.get("by") == "afos" for x in log), [x for x in log if "event" in x]
    assert out["after_coordinator"] == "minimized" and out["back"] == "normal" and out["back_box"] == out["window"], out
    assert out["back_front"].startswith(b), out["back_front"]
    assert out["menu_state"] == "minimized" and out["menu_closed_state"] == "normal", (out["menu_state"], out["menu_closed_state"])
    # at 80 % (Chrome's zoom of the AFOS tab) the page reflows and the window follows it to the slot's new screen spot
    assert out["zoomed"]["got"] == out["zoomed"]["want"] and out["zoomed"]["got"] != out["window"], out["zoomed"]
    # a covered AFOS page (hidden, its tab still in front, its window not minimized) keeps its window (CFG-1409 reopened); another
    # tab in front of AFOS's window minimizes it, AFOS's tab in front again brings it back
    assert out["covered_state"] == "normal", out["covered_state"]
    assert out["hidden_away"] is True and out["hidden_state"] == "minimized" and out["visible_again"] == "normal", out
    # measured, the reason hiding minimizes: Chromium refuses bounds that leave a window mostly off the screen
    print("measured — off-screen bounds:", out["offscreen"])
    assert out["offscreen"]["accepted"] is False and "50%" in out["offscreen"]["error"], out["offscreen"]
    # CFG-1399: his move and minimize — not AFOS's own placements — are put back at once
    assert (out["snap_move"], out["snap_min"]) == ("back", "back"), out
    # CFG-1409 (the DEV: "also maximizing (p3) should pseudo maximize the chrome tab ... within afos, so that only top and bottom bar
    # remain visible. restoring the window sends it back within the chat widget"): his maximize puts it exactly on AFOS's area
    # between its bars (Chrome's own numbers), AFOS learns it; a minimize then is put back there; the next maximize returns it
    # into the chat widget
    assert out["max_area"]["width"] > out["window"]["width"] and out["max_area"]["height"] > out["window"]["height"], (out["max_area"], out["window"])
    assert out["max_got"] == "area" and out["max_mirror"] is True and out["max_min"] == "area", (out["max_got"], out["max_mirror"], out["max_min"])
    print("measured — window events headless Chromium fired for a minimize after a maximize and restore:", out["max_min_events"])
    assert out["max_restored"] == "back" and out["max_mirror_after"] == "off", (out["max_restored"], out["max_mirror_after"])
    # CFG-1409 reopened (the DEV 2026-12-18: "maximizing still doesnt work"): his maximize covers AFOS's page for a moment — it
    # still ends exactly on the area between the bars and stays, AFOS learns it; the next maximize (covering again) puts it
    # back into the chat widget and it stays
    assert (out["cov_got"], out["cov_stays"], out["cov_max"], out["cov_mirror"]) == ("area", "area", True, True), out
    assert (out["cov_restored"], out["cov_restored_stays"], out["cov_mirror_after"]) == ("back", "back", "off"), out
    # CFG-1389: Windows' helper hid it (minimize: false) — nothing is minimized, and while hidden a move of it is left alone
    assert out["hide_nomin"] == {"ok": True} and out["hide_nomin_state"] == "normal", out
    assert (out["hidden_left"]["left"], out["hidden_left"]["top"]) == (60, 40) and out["reshown"] == "back", out
    # a tab he opens in a docked window himself (Chrome's own "+") is a tab of that window — no chat tab of its own (CFG-1401)
    # — and AFOS's for the hands; a website whose last tab he closes goes with its window and its button, the chat stays
    assert [x[0] for x in out["after_his_tab"]] == ["127.0.0.1", "127.0.0.1", "localhost"] and out["his_tab_afos"] is True, out
    assert [x[0] for x in out["after_tab_closed"]] == ["127.0.0.1", "localhost"] and out["active_after_close"] == "web:dock", out
    # CFG-1388: his Reload in the middle of a docked session — a new worker, paired again, the SAME windows with the same tabs
    # still linked: the buttons stay, the chat stays on the browser, his stop survives, the watch is back; a new website is
    # still a window of its own
    assert out["dev_mode"] is True and out["reloaded"] is True and out["repaired"] is True, out
    assert out["reload_after"] == out["reload_before"], (out["reload_before"], out["reload_after"])
    assert out["reload_buttons"] == "same" and out["reload_active"] == "web:dock", (out["reload_buttons"], out["reload_active"])
    assert out["reload_stop"] == [True, True] and out["reload_mark"] == ["localhost"], (out["reload_stop"], out["reload_mark"])
    assert out["reload_snap"] == "back", out["reload_snap"]
    assert out["reload_new_window"]["id"] not in out["reload_before"]["docked"] and out["reload_new_window"]["docked"] == 3, out["reload_new_window"]
    # the window shown closed: its button goes, the chat back on Home (the Coordinator), the other websites stay; all closed:
    # nothing left in the server's mirror
    assert out["after_window_closed"] == 2 and out["active_after"] == out["coordinator"] and out["state_after"] == "none", out
    # every placement one line of numbers in the hands log; what Chrome did is what was asked
    lines = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8") if '"dock-geom"' in x]
    print(len(lines), "dock-geom lines; first:", lines[0] if lines else None)
    assert len(lines) >= 3 and all(x["actual"] == x["target"] for x in lines), lines[:3]
    assert any(x["zoom"] == 0.8 for x in lines) and all(set(x) <= {"kind", "ts", "slot", "afos", "inner", "target", "actual", "zoom", "insets"} for x in lines)
    assert "http" not in json.dumps(lines) and "Page" not in json.dumps(lines)
    # CFG-1399: every window put back is one "dock-snap" line of numbers — his move and minimize, CFG-1409's maximize, the
    # minimize while maximized, the maximize back, and the move after the reload; AFOS's own placements (the zoom, the slot
    # moving, a show) never one
    snaps = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8") if '"dock-snap"' in x]
    print(len(snaps), "dock-snap lines:", snaps)
    assert [(s["state"], s.get("max")) for s in snaps] == [("normal", None), ("minimized", None), ("maximized", True), ("minimized", None),
                                                           ("maximized", False), ("maximized", True), ("maximized", False), ("normal", None)], snaps
    assert all(s["to"] == out["snap_want"] for s in snaps[:2]) and (snaps[0]["from"]["left"], snaps[0]["from"]["top"]) == (40, 30), snaps
    assert snaps[2]["to"] == out["max_area"] and snaps[4]["to"] == out["snap_want"], snaps
    assert snaps[5]["to"] == out["max_area"] and snaps[6]["to"] == out["snap_want"], snaps   # the two while AFOS's page was covered


def test_cfg1440_website_tabs_in_the_chat_and_in_the_pane_never_a_dead_tab(afos_favs):
    """CFG-1440, the user's reports verbatim: "closing the last browser in this tab made the whole tab unusable because it show no
    favorites and provides no other way to add new chrome windows"; "trying to open a new website in THIS (coordinator) tab, opens
    it in the stranded web browser widget instead ... BUT no more browser tabs can be opened in the chat tab, and the browsers in
    the web widget get no tab buttons so i cannot navigate between two sites open there". The REAL extension, real windows, a
    real close (tests/dock_pane.check.mjs): a new website from the chat is a tab of its own in the chat's tab row also while the
    browser is a pane; the pane's websites each have a button in its header that switches between them; a pane whose last window
    closed shows the favourites and "+ Website", and both open a website there; a pane removed through the API gives its websites
    back to the chat's tab row."""
    base, hands_dir, a, favs, owner, app = afos_favs
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    r = subprocess.run(["node", os.path.join(HERE, "dock_pane.check.mjs")], capture_output=True, text=True, timeout=330,
                       env={**os.environ, "AOS_DOCK_BASE": base, "AOS_DOCK_PAIRING": pairing, "AOS_DOCK_A": a, "AOS_DOCK_FAVS": ",".join(favs)})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["paired"] is True
    w = out["windows"]
    assert len({w[k] for k in ("W1", "W2", "W3", "W4", "W5")}) == 5, w   # five real windows, each its own
    # the chat with no pane: "+" › Website is a website tab of its own there
    c = out["chat"]
    assert c["active"] == "web:dock" and [x[0] for x in c["buttons"]] == [w["W1"]] and c["at"] == "shown", c
    # its button dragged out: the browser as a pane, that window on the pane's slot; its button in the pane's header, not the chat's
    p = out["pane"]
    assert p["at"] == "shown" and p["paneButtons"] == [[w["W1"], True]] and p["chatButtons"] == [], p
    assert list(p["server"].values()) == [{"tab": "web:dock"}], p["server"]
    # "+" › Website from the Coordinator's tab while the pane is there: a website tab of its own IN THE CHAT, never one more in the pane
    assert out["home_pane_at"] == "shown", out["home_pane_at"]   # the chat on Home: the pane's website on the screen
    h = out["from_home"]
    assert h["active"] == "web:dock" and [w["W2"], True] in h["chatButtons"] and h["at"] == "shown", h
    # CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"): the pane's
    # website stays on the screen beside the chat's — no longer steps aside for it
    assert h["paneButtons"] == [[w["W1"], True]] and h["w1"] == "shown" and h["paneIdle"] is None, h   # no launcher: it shows its website
    # the pane's own "+": a second website there (it replaces the pane's, never the chat's), a button for each in its header at once
    pa = out["pane_add"]
    assert sorted(pa["paneButtons"]) == sorted([[w["W1"], False], [w["W3"], True]]) and pa["at"] == "shown" and pa["w1"] == "minimized", pa
    assert pa["w2"] == "shown" and [x[0] for x in pa["chatButtons"]] == [w["W2"]] and pa["chatIdle"] is None, pa   # the chat's website stays on the screen (no launcher)
    # "about the page you are viewing": each line names its own place's page
    assert pa["sent"] == [["fill this form", {"tab": pa["w3tab"]}], ["and what about this", {"tab": pa["w2tab"]}]], (pa["sent"], pa["w3tab"], pa["w2tab"])
    # a button in the pane's header switches between its websites
    s = out["switch"]
    assert s["at"] == "shown" and s["w3"] == "minimized" and [w["W1"], True] in s["paneButtons"], s
    # the pane's last window closed for real: never a dead tab — the favourites and "+ Website", and a favourite opens there
    e = out["emptied"]
    assert e["pane"] is True and e["paneButtons"] == [] and e["idle"] and e["idle"]["favs"] == favs and e["idle"]["add"] is True, e
    assert e["w2"] == "shown", e   # nothing left in the pane: the chat's website is back on the screen
    f = out["fav"]
    assert f["url"] == favs[0] and f["at"] == "shown" and f["paneButtons"] == [[w["W4"], True]] and f["w2"] == "shown", f
    assert [x[0] for x in f["chatButtons"]] == [w["W2"]], f
    assert out["idle_again"] and out["idle_again"]["add"] is True, out["idle_again"]
    ia = out["idle_add"]
    assert ia["at"] == "shown" and ia["paneButtons"] == [[w["W5"], True]], ia
    # the pane removed through the API (as a session did it): CFG-1449 (Q-1449-REMOVE "Close them") its website closes and nothing
    # goes to the chat — replaces CFG-1440's "its websites back to the chat"; the page's look is not held off by a focused button
    assert out["look_ok"] is True, out["look_ok"]
    ar = out["api_remove"]
    assert ar["answer"] == {"ok": True, "tab": "web:dock", "closed": 1} and ar["server"] == {} and ar["mirror"] == [w["W2"]], ar
    af = out["after_remove"]
    assert af["pane"] is False and af["w5gone"] is True and [x[0] for x in af["chatButtons"]] == [w["W2"]], af
    # the chat's websites closed: back on Home, no button left
    cl = out["closed"]
    assert cl["active"] == out["coordinator"] and cl["chatButtons"] == [] and cl["mirror"] == 0, cl
