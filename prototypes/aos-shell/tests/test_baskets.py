"""Baskets and the Drop area widget (CFG-1273; the DEV Q-ATTACH-HOW: "a widget type called drop area for creating temporary
collections of data for working with somehow"; the DEV's addenda: the collections are called baskets, the 📎's ▾ attaches a
basket, Documents gets a Baskets tab that comes forward while something is dragged, to drop into a basket or a new one).
A basket holds files, text snippets and links; it lives per desktop (state/desktops/<id>/baskets.json) until cleared,
survives reloads, restarts and Reset layout; several Drop areas may exist, each showing its own basket; × on a Drop area
closes the widget and keeps its basket. A file in a basket is a path AFOS listed or saved itself — the page never sends one."""
import json
import os
import stat
import threading
import urllib.error
import urllib.parse
import urllib.request

import pytest

import server
from aos import baskets, layout
from aos.recent import Recent


# ---- the collections ----
def test_a_new_basket_takes_the_lowest_free_number_and_the_number_of_baskets_is_capped():
    d, a = baskets.new(baskets.empty())
    d, b = baskets.new(d)
    assert [x["name"] for x in baskets.view(d)] == ["Basket 1", "Basket 2"] and a != b
    ok, d = baskets.delete(d, a)
    d, c = baskets.new(d)
    assert ok and [x["name"] for x in baskets.view(d)] == ["Basket 2", "Basket 1"] and c not in (a, b)
    for _ in range(baskets.MAX_BASKETS - 2):
        d, x = baskets.new(d)
        assert x
    assert baskets.new(d) == (d, None)


def test_items_are_added_with_their_own_ids_removed_one_by_one_and_cleared():
    d, bid = baskets.new(baskets.empty())
    d, ids = baskets.add(d, bid, [{"kind": "file", "name": "a.pdf", "path": "/x/a.pdf", "size": 3, "type": "pdf"},
                                  {"kind": "link", "name": "x.org/y", "url": "https://x.org/y"}])
    v = baskets.view(d)[0]
    assert len(ids) == 2 and len(set(ids)) == 2 and [i["id"] for i in v["items"]] == ids
    assert v["items"][0] == {"id": ids[0], "kind": "file", "name": "a.pdf", "size": 3, "type": "pdf", "path": "/x/a.pdf"}
    assert baskets.item(d, bid, ids[1])["url"] == "https://x.org/y"
    ok, d = baskets.remove(d, bid, ids[0])
    assert ok and [i["id"] for i in baskets.view(d)[0]["items"]] == [ids[1]]
    assert baskets.remove(d, bid, "i-nothere") == (False, d) and baskets.clear(d, "b-none") == (False, d)
    ok, d = baskets.clear(d, bid)
    assert ok and baskets.view(d)[0]["items"] == []


def test_a_basket_holds_at_most_max_items():
    d, bid = baskets.new(baskets.empty())
    d, ids = baskets.add(d, bid, [{"kind": "link", "name": str(i), "url": f"https://x.org/{i}"} for i in range(baskets.MAX_ITEMS + 5)])
    assert len(ids) == baskets.MAX_ITEMS and len(baskets.view(d)[0]["items"]) == baskets.MAX_ITEMS


def test_a_broken_file_is_an_empty_set_of_baskets_and_bad_items_are_dropped():
    assert baskets.clean(None) == baskets.empty() and baskets.clean({"baskets": 7}) == baskets.empty()
    raw = {"order": ["b-1", "b-gone"], "baskets": {"b-1": {"name": "Basket 1", "items": [
        {"id": "i-00000001", "kind": "file", "name": "a", "path": "/a"}, {"id": "x", "kind": "file"}, "junk",
        {"id": "i-00000002", "kind": "link", "name": "l", "url": "javascript:alert(1)"}]}}}
    d = baskets.clean(raw)
    assert d["order"] == ["b-1"] and [i["id"] for i in d["baskets"]["b-1"]["items"]] == ["i-00000001"]


# ---- the Drop area: a widget kind, each one showing its own basket ----
def test_a_drop_area_is_a_widget_the_layout_knows_and_x_closes_it_for_good():
    learned, w = baskets.add_drop({"__mode__": "columns"}, "b-1")
    assert w == "drop-1" and baskets.drops(learned) == {"drop-1": "b-1"} and w in layout.widgets(server.AREA_BASE, learned)
    ok, out = layout.apply(learned, {"order": ["people", w], "sides": {w: "left"}}, server.AREA_BASE)
    assert ok and out["__side__"] == {w: "left"}
    learned = dict(learned, __order__=["projects", w], __side__={w: "left"}, __heights__={w: 1.2}, **{"area:" + w: 1.3})
    ok, out, eid = layout.close_widget(learned, {"key": w, "order": ["projects", w], "side": "left"}, server.AREA_BASE, "d-1")
    assert ok and eid == "empty-1" and baskets.drops(out) == {} and "area:" + w not in out
    assert out["__order__"] == ["projects", eid] and out["__heights__"] == {eid: 1.2} and "area:" + w not in out.get("__hidden__", [])


def test_the_picker_puts_a_drop_area_in_an_empty_widgets_place_and_the_count_is_capped():
    learned, eid = layout.add_empty({})
    learned = dict(learned, __mosaic__={"order": ["chat", eid], "ratios": {eid: 1.5}, "hover": {}})
    learned, w = baskets.add_drop(learned, "b-1")
    ok, out = layout.fill_widget(learned, {"id": eid, "key": w, "order": ["chat", eid]}, server.AREA_BASE)
    assert ok and out["__mosaic__"]["order"] == ["chat", w] and out["__mosaic__"]["ratios"] == {w: 1.5}
    learned = {}
    for i in range(baskets.MAX_DROP):
        learned, w = baskets.add_drop(learned, f"b-{i}")
        assert w
    assert baskets.add_drop(learned, "b-x") == (learned, None)


# ---- through the server ----
STUB = """#!/usr/bin/env bash
case "$1" in
  list) printf 'cfg-agent-fleet: busy, pid 11, context 40 %%\\nalpha: busy, pid 12, context 10 %%\\n' ;;
  send) printf '%s\\x1f' "$@" >> "$STUB_SENT"; printf '\\n' >> "$STUB_SENT"; exit 0 ;;
  *) exit 2 ;;
esac
"""


def _serve(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    sent = tmp_path / "sent.log"
    if not sent.exists():
        sent.write_text("")
    monkeypatch.setenv("STUB_SENT", str(sent))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True, exist_ok=True)
    (fleet / "setup" / "config").mkdir(parents=True, exist_ok=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "busy", "sessionId": "alpha"} if pid == 12 else None   # CFG-1705: a line to alpha is mail in its outbox
    app.transcript_for = lambda pid: None
    app.recent = Recent(lister=lambda: [{"id": "doc:0000aaaa1111", "target": "C:\\Users\\M\\plan.docx", "name": "plan.docx",
                                         "kind": "document", "app": "Writer", "when": ""}])
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, f"http://127.0.0.1:{httpd.server_address[1]}", app, cfg, sent


@pytest.fixture
def live(tmp_path, monkeypatch):
    httpd, base, app, cfg, sent = _serve(tmp_path, monkeypatch)
    yield {"base": base, "app": app, "cfg": cfg, "sent": sent, "tmp": tmp_path, "monkeypatch": monkeypatch}
    httpd.shutdown()


def _req(url, data=None, headers=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method="POST" if data is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def _post(base, path, body):
    return _req(base + path, json.dumps(body).encode(), {"Content-Type": "application/json"})


def _state(base):
    return _req(base + "/api/state")[1]


def _pick_drop(base):
    eid = _post(base, "/api/empty", {"op": "add"})[1]["id"]
    order = [k for k in _state(base)["drops"]] + [eid]
    return _post(base, "/api/widget", {"op": "fill", "id": eid, "key": "drop", "order": order, "side": "right"})[1]


def _upload(base, name, data):
    return _req(base + "/api/attach", data, {"Content-Type": "application/octet-stream", "X-File-Name": urllib.parse.quote(name)})[1]


def test_the_picker_makes_a_drop_area_with_its_own_new_basket(live):
    a, b = _pick_drop(live["base"]), _pick_drop(live["base"])
    st = _state(live["base"])
    assert a == {"ok": True, "key": "drop-1"} and b == {"ok": True, "key": "drop-2"}, (a, b)
    assert {"drop-1", "drop-2"} <= set(st["areas"]) and st["layout"]["empty"] == []
    bs = {x["id"]: x for x in st["baskets"]}
    assert st["drops"]["drop-1"] != st["drops"]["drop-2"] and set(st["drops"].values()) == set(bs)
    assert [bs[st["drops"][k]]["name"] for k in ("drop-1", "drop-2")] == ["Basket 1", "Basket 2"]
    assert bs[st["drops"]["drop-1"]]["drop"] == "drop-1"


def test_files_snippets_and_links_go_into_a_basket_and_a_made_up_path_never_does(live):
    base = live["base"]
    _pick_drop(base)
    bid = _state(base)["drops"]["drop-1"]
    up = _upload(base, "shot.png", b"\x89PNG\r\n\x1a\nxx")
    code, r = _post(base, "/api/basket", {"op": "add", "id": bid, "items": [
        up["ref"], {"doc": "doc:0000aaaa1111"}, {"text": "remember the milk and the eggs, both"}, {"url": "https://x.org/a?b=1"}]})
    items = next(x for x in _state(base)["baskets"] if x["id"] == bid)["items"]
    assert code == 200 and r["ok"] and len(r["added"]) == 4, r
    assert [(i["kind"], i["name"]) for i in items] == [("file", "shot.png"), ("file", "plan.docx"),
                                                       ("text", "remember the milk and the eggs, both"), ("link", "x.org/a?b=1")]
    assert items[1]["path"] == "/mnt/c/Users/M/plan.docx" and items[3]["url"] == "https://x.org/a?b=1"
    snippet = items[2]["path"]
    root = os.path.realpath(os.path.join(live["cfg"].state_dir, "attachments"))
    assert snippet.startswith(root + os.sep) and open(snippet).read() == "remember the milk and the eggs, both"
    for bad in ({"path": "/etc/passwd"}, {"doc": "doc:ffffffffffff"}, {"url": "javascript:alert(1)"}, {"text": ""}, "x"):
        code, r = _post(base, "/api/basket", {"op": "add", "id": bid, "items": [up["ref"], bad]})
        assert code == 400 and r["ok"] is False, bad
    assert len(next(x for x in _state(base)["baskets"] if x["id"] == bid)["items"]) == 4


def test_a_basket_item_goes_into_a_chat_with_its_path_and_a_link_with_its_address(live):
    base = live["base"]
    _pick_drop(base)
    bid = _state(base)["drops"]["drop-1"]
    _post(base, "/api/basket", {"op": "add", "id": bid, "items": [{"doc": "doc:0000aaaa1111"}, {"url": "https://x.org/a"}]})
    items = next(x for x in _state(base)["baskets"] if x["id"] == bid)["items"]
    code, r = _post(base, "/api/session/alpha/send", {"text": "use these", "files": [{"basket": bid, "item": i["id"]} for i in items]})
    assert code == 200 and r["sent"] == "use these [attached: `/mnt/c/Users/M/plan.docx`, https://x.org/a]", r


def test_dropping_on_new_basket_makes_one_and_an_item_copies_from_basket_to_basket(live):
    base = live["base"]
    code, r = _post(base, "/api/basket", {"op": "add", "id": "new", "items": [{"url": "https://x.org/a"}]})
    a = r["id"]
    item = _state(base)["baskets"][0]["items"][0]["id"]
    code2, r2 = _post(base, "/api/basket", {"op": "add", "id": "new", "items": [{"basket": a, "item": item}]})
    bs = {x["id"]: x for x in _state(base)["baskets"]}
    assert code == 200 and code2 == 200 and bs[a]["name"] == "Basket 1" and bs[r2["id"]]["name"] == "Basket 2"
    assert bs[a]["drop"] is None and [i["url"] for i in bs[r2["id"]]["items"]] == ["https://x.org/a"] and len(bs[a]["items"]) == 1


def test_remove_clear_and_delete_and_a_basket_outlives_its_drop_area(live):
    base = live["base"]
    _pick_drop(base)
    bid = _state(base)["drops"]["drop-1"]
    _, r = _post(base, "/api/basket", {"op": "add", "id": bid, "items": [{"url": "https://x.org/1"}, {"url": "https://x.org/2"}]})
    assert _post(base, "/api/basket", {"op": "remove", "id": bid, "item": r["added"][0]})[1] == {"ok": True}
    assert [i["url"] for i in _state(base)["baskets"][0]["items"]] == ["https://x.org/2"]
    code, refused = _post(base, "/api/basket", {"op": "delete", "id": bid})
    assert code == 400 and "Drop area" in refused["error"]   # shown in a Drop area: close that first
    assert _post(base, "/api/widget", {"op": "close", "key": "drop-1", "order": ["drop-1"]})[1]["ok"] is True
    st = _state(base)
    assert st["drops"] == {} and st["baskets"][0]["id"] == bid and st["baskets"][0]["drop"] is None   # the basket stays
    assert _post(base, "/api/basket", {"op": "clear", "id": bid})[1] == {"ok": True}
    assert _state(base)["baskets"][0]["items"] == []
    assert _post(base, "/api/basket", {"op": "delete", "id": bid})[1] == {"ok": True} and _state(base)["baskets"] == []


def test_baskets_are_per_desktop_and_survive_a_restart_and_reset_layout(live):
    base, tmp, mp = live["base"], live["tmp"], live["monkeypatch"]
    _pick_drop(base)
    bid = _state(base)["drops"]["drop-1"]
    _post(base, "/api/basket", {"op": "add", "id": bid, "items": [{"url": "https://x.org/1"}]})
    new = _post(base, "/api/desktops/fork", {"name": "Second", "icon": "home"})[1]["id"]   # a copy brings its baskets along
    _post(base, "/api/basket", {"op": "add", "id": bid, "items": [{"url": "https://x.org/2"}]})
    assert len(_state(base)["baskets"][0]["items"]) == 2
    _post(base, "/api/desktops/switch", {"id": "default"})
    assert [i["url"] for i in _state(base)["baskets"][0]["items"]] == ["https://x.org/1"] and new
    _post(base, "/api/reset-layout", {})
    st = _state(base)
    assert st["drops"] == {"drop-1": bid} and len(st["baskets"][0]["items"]) == 1
    httpd, base2, *_ = _serve(tmp, mp)   # the same state dir: a restart
    try:
        st = _state(base2)
        assert st["drops"] == {"drop-1": bid} and [i["url"] for i in st["baskets"][0]["items"]] == ["https://x.org/1"]
    finally:
        httpd.shutdown()


def test_shift_click_copies_a_drop_area_with_a_copy_of_its_basket_onto_another_desktop(live):
    base = live["base"]
    new = _post(base, "/api/desktops/fork", {"name": "Second", "icon": "home"})[1]["id"]
    _post(base, "/api/desktops/switch", {"id": "default"})
    _pick_drop(base)
    bid = _state(base)["drops"]["drop-1"]
    _post(base, "/api/basket", {"op": "add", "id": bid, "items": [{"url": "https://x.org/1"}]})
    code, r = _post(base, "/api/desktops/widget", {"id": new, "widget": "drop-1"})
    st = _state(base)   # that desktop opened
    assert code == 200 and r == {"ok": True} and st["desktops"]["active"] == new, r
    (w, nb), = st["drops"].items()
    assert [i["url"] for i in next(x for x in st["baskets"] if x["id"] == nb)["items"]] == ["https://x.org/1"]
    _post(base, "/api/basket", {"op": "clear", "id": nb})
    _post(base, "/api/desktops/switch", {"id": "default"})
    assert len(_state(base)["baskets"][0]["items"]) == 1   # the copy is its own
