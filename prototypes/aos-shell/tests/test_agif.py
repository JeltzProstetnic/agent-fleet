"""A live session shows its project as an animated GIF, only while live (UN-099, CFG-1236, the DEV 2026-12-03). The GIF map
and the files are an installation's own (the public AFOS ships none); these tests bring their own."""
import json
import os
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos.agif import Agif

STUB = """#!/usr/bin/env bash
case "$1" in
  list) printf 'demo: busy, pid 13, context 20 %%\\n' ;;
  *) exit 2 ;;
esac
"""
GIF = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"


def _agif(tmp_path, mapping, files):
    (tmp_path / "agif").mkdir(exist_ok=True)
    for f in files:
        (tmp_path / "agif" / f).write_bytes(GIF)
    (tmp_path / "map.json").write_text(json.dumps(mapping))
    return str(tmp_path / "map.json"), str(tmp_path / "agif")


def test_a_mapped_gif_that_exists_gets_a_url_and_its_bytes(tmp_path):
    a = Agif(*_agif(tmp_path, {"demo": "d.gif", "gone": "missing.gif"}, ["d.gif"]))
    assert a.url_for("demo") == "/api/agif/demo.gif" and a.read("demo") == GIF
    assert a.url_for("gone") is None and a.read("gone") is None        # mapped, but the file is not here
    assert a.url_for("other") is None and a.read("other") is None      # not mapped


@pytest.mark.parametrize("bad", ["../secret.gif", "x/y.gif", "a.png", "", ".gif"])
def test_only_plain_gif_names_in_the_folder_are_served(tmp_path, bad):
    a = Agif(*_agif(tmp_path, {"demo": bad}, []))
    assert a.url_for("demo") is None and a.read("demo") is None


def test_a_missing_or_broken_map_means_no_gifs(tmp_path):
    assert Agif(str(tmp_path / "none.json"), str(tmp_path)).url_for("demo") is None
    (tmp_path / "bad.json").write_text("{not json")
    assert Agif(str(tmp_path / "bad.json"), str(tmp_path)).url_for("demo") is None


@pytest.fixture
def live(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n"
        "| idle | P3 | — | `~/i` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    amap, adir = _agif(tmp_path, {"demo": "d.gif", "idle": "i.gif", "ui:start": "s.gif", "persona:coordinator": "s.gif"}, ["d.gif", "i.gif", "s.gif"])
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script), agif_map=amap, agif_dir=adir)
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=20) as r:
        return r.status, r.headers.get("Content-Type"), r.read()


def test_only_the_live_project_carries_its_gif_and_the_route_serves_it(live):
    st = json.loads(_get(live + "/api/state")[2])
    by = {p["name"]: p for p in st["items"]["projects"]}
    assert by["demo"]["live"] and by["demo"]["agif"] == "/api/agif/demo.gif"
    assert not by["idle"]["live"] and by["idle"]["agif"] is None        # mapped and present, but not live
    status, ctype, body = _get(live + "/api/agif/demo.gif")
    assert status == 200 and ctype == "image/gif" and body == GIF
    with pytest.raises(urllib.error.HTTPError) as e:
        _get(live + "/api/agif/nothing.gif")
    assert e.value.code == 404


# CFG-1281 (the DEV 2026-12-04): the taskbar's Start button shows a GIF, cut to a square, instead of the Windows logo
def test_the_start_button_gets_its_gif_from_the_map_and_the_route_serves_it(live):
    st = json.loads(_get(live + "/api/state")[2])
    assert st["start_gif"] == "/api/agif/ui:start.gif"
    status, ctype, body = _get(live + st["start_gif"])
    assert status == 200 and ctype == "image/gif" and body == GIF


# CFG-1392, the DEV: "The Start button animates only on mouse over, otherwise it shows the first frame. <the coordinator's>
# face blinks only while he has a session open, or on mouse over." — the page needs to know which faces are GIFs, and both
# have a still
def test_the_state_names_the_gif_faces_and_both_stills_are_served(live):
    st = json.loads(_get(live + "/api/state")[2])
    assert st["agif_faces"] == {"persona:coordinator": "/api/agif/persona:coordinator.gif"}, st.get("agif_faces")
    for key in ("ui:start", "persona:coordinator"):
        status, ctype, body = _get(live + f"/api/agif/{key}.png")
        assert status == 200 and ctype == "image/png" and body.startswith(b"\x89PNG"), (key, status, ctype)
        status, ctype, body = _get(live + f"/api/agif/{key}.gif")
        assert status == 200 and ctype == "image/gif", (key, status, ctype)


def test_no_start_gif_when_it_is_not_mapped_or_not_synced(tmp_path):
    assert Agif(*_agif(tmp_path, {"ui:start": "tron.gif"}, [])).url_for("ui:start") is None   # mapped, not synced
    assert Agif(*_agif(tmp_path, {}, [])).url_for("ui:start") is None                          # not mapped


# ---- CFG-1392 (the DEV 2026-12-09: "thats a lot of gpu for a few animated spinners and gifs"): the user's GIFs are 300–540 px
# at ~30 frames a second, drawn at 16–92 px; Chrome decodes every frame at full size (measured: ~9 s of image decoding per
# minute on a fixture desk). The page gets each one shrunk to at most server.AGIF_PX, its frames, timing and loop kept, made
# once and kept on disk until the file changes.
def _big_gif(path, size=(400, 300), durations=(40, 60, 80)):
    from PIL import Image
    frames = [Image.new("RGB", size, (40 * i, 120, 200 - 40 * i)) for i in range(len(durations))]
    for i, f in enumerate(frames):   # something that moves, so no frame is a copy of the one before
        f.paste((255, 255, 255), (20 * i, 10, 20 * i + 60, 70))
    frames[0].save(path, "GIF", save_all=True, append_images=frames[1:], duration=list(durations), loop=0, disposal=2)


def _info(data):
    import io
    from PIL import Image
    im = Image.open(io.BytesIO(data))
    durs = []
    for i in range(im.n_frames):
        im.seek(i)
        durs.append(im.info.get("duration"))
    return {"size": im.size, "frames": im.n_frames, "durations": durs, "loop": im.info.get("loop")}


def test_a_large_gif_is_shrunk_with_its_frames_timing_and_loop(tmp_path):
    amap, adir = _agif(tmp_path, {"demo": "d.gif"}, [])
    _big_gif(os.path.join(adir, "d.gif"))
    a = Agif(amap, adir, cache=str(tmp_path / "cache"), px=96)
    out = _info(a.read("demo"))
    assert out == {"size": (96, 72), "frames": 3, "durations": [40, 60, 80], "loop": 0}, out


def test_a_small_gif_is_served_as_it_is(tmp_path):
    a = Agif(*_agif(tmp_path, {"demo": "d.gif"}, ["d.gif"]), cache=str(tmp_path / "cache"), px=96)
    assert a.read("demo") == GIF   # 1 x 1: nothing to shrink


def test_the_shrunk_gif_is_made_once_and_again_only_when_the_file_changes(tmp_path, monkeypatch):
    from aos import agif as agif_mod
    amap, adir = _agif(tmp_path, {"demo": "d.gif"}, [])
    src = os.path.join(adir, "d.gif")
    _big_gif(src)
    made = []
    real = agif_mod.shrink
    monkeypatch.setattr(agif_mod, "shrink", lambda data, px: made.append(px) or real(data, px))
    cache = tmp_path / "cache"
    first = Agif(amap, adir, cache=str(cache), px=96).read("demo")
    again = Agif(amap, adir, cache=str(cache), px=96).read("demo")   # a restarted server: from the disk
    assert first == again and made == [96] and len(os.listdir(cache)) == 1
    _big_gif(src, size=(300, 300), durations=(50, 50))
    os.utime(src, (os.path.getmtime(src) + 5,) * 2)
    third = _info(Agif(amap, adir, cache=str(cache), px=96).read("demo"))
    assert made == [96, 96] and third["size"] == (96, 96) and third["frames"] == 2
    assert len(os.listdir(cache)) == 1, "the copy of the old file is gone"


def test_a_gif_pillow_cannot_read_is_served_as_it_is(tmp_path):
    amap, adir = _agif(tmp_path, {"demo": "d.gif"}, [])
    junk = b"GIF89a" + b"\x00" * 40
    with open(os.path.join(adir, "d.gif"), "wb") as fh:
        fh.write(junk)
    assert Agif(amap, adir, cache=str(tmp_path / "cache"), px=96).read("demo") == junk


# ---- CFG-1392, the DEV's pick "Animate only while busy": a tile's GIF moves only while its session works; otherwise the page
# shows its first frame, still — served as a PNG (shrunk like the GIF, made once, kept on disk next to it)
def test_the_still_is_the_first_frame_as_a_png_shrunk_and_kept(tmp_path, monkeypatch):
    import io
    from PIL import Image
    from aos import agif as agif_mod
    amap, adir = _agif(tmp_path, {"demo": "d.gif"}, [])
    _big_gif(os.path.join(adir, "d.gif"))
    cache = tmp_path / "cache"
    a = Agif(amap, adir, cache=str(cache), px=96)
    gif = a.read("demo")   # the moving one first: both stay in the cache, neither removes the other
    png = a.still("demo")
    im = Image.open(io.BytesIO(png))
    assert im.format == "PNG" and im.size == (96, 72) and getattr(im, "n_frames", 1) == 1, (im.format, im.size)
    first = Image.open(os.path.join(adir, "d.gif")).convert("RGB").resize((96, 72))
    assert im.convert("RGB").getpixel((5, 40)) == first.getpixel((5, 40)), "the first frame's colour"
    made = []
    monkeypatch.setattr(agif_mod, "first_frame", lambda data, px: made.append(px) or None)
    assert Agif(amap, adir, cache=str(cache), px=96).still("demo") == png and made == [], "from the disk, not made again"
    assert sorted(f.rsplit(".", 1)[1] for f in os.listdir(cache)) == ["gif", "png"] and a.read("demo") == gif
    assert a.still("nothing") is None


def test_a_small_gif_still_becomes_a_png(tmp_path):
    a = Agif(*_agif(tmp_path, {"demo": "d.gif"}, ["d.gif"]), cache=str(tmp_path / "cache"), px=96)
    assert a.still("demo").startswith(b"\x89PNG")


def test_the_route_serves_the_shrunk_gif(tmp_path):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    amap, adir = _agif(tmp_path, {"demo": "d.gif", "persona:coordinator": "d.gif"}, [])
    _big_gif(os.path.join(adir, "d.gif"), size=(540, 540))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script), agif_map=amap, agif_dir=adir)
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    try:
        base = f"http://127.0.0.1:{httpd.server_address[1]}"
        for path in ("/api/agif/demo.gif", "/api/art/persona%3Acoordinator.svg"):   # a tile's GIF, a persona's GIF face
            status, ctype, body = _get(base + path)
            out = _info(body)
            assert status == 200 and ctype == "image/gif" and max(out["size"]) == server.AGIF_PX and out["frames"] == 3, (path, out)
        assert 128 <= server.AGIF_PX <= 256
        status, ctype, body = _get(base + "/api/agif/demo.png")   # the same GIF, still (the DEV: "Animate only while busy")
        assert status == 200 and ctype == "image/png" and body.startswith(b"\x89PNG"), (status, ctype)
        with pytest.raises(urllib.error.HTTPError) as e:
            _get(base + "/api/agif/nothing.png")
        assert e.value.code == 404
    finally:
        httpd.shutdown()
