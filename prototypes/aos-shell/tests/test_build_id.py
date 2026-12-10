"""CFG-1342 (Q-1342-RELOAD, the DEV: "Show a Reload button"): the server's build id — a short hash over the code it serves
(static/*, server.py, aos/*.py), computed once at start — rides on the page's 5 s fleet-state poll and is stamped into
the index.html the page was loaded from, so an open page from before a restart can tell it runs old code. Content, not
mtimes: a checkout that only touches files is the same build. Everything here runs on temp trees or a test server."""
import json
import os
import threading
import urllib.request

import pytest

import server
from aos import build


def _tree(root):
    for rel, text in {"static/app.js": "let a = 1;\n", "static/index.html": "<head></head>\n", "static/style.css": "a{}\n",
                      "aos/__init__.py": "", "aos/x.py": "X = 1\n", "server.py": "print(1)\n"}.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    return root


def test_the_same_code_is_the_same_build_and_touching_files_changes_nothing(tmp_path):
    root = _tree(tmp_path / "a")
    first = build.build_id(str(root))
    assert len(first) == 12 and all(c in "0123456789abcdef" for c in first), first
    for p in root.rglob("*"):
        if p.is_file():
            os.utime(p, (1, 1))   # a checkout: every mtime moved, no byte changed
    assert build.build_id(str(root)) == first
    other = _tree(tmp_path / "b")   # another copy of the same code, elsewhere
    assert build.build_id(str(other)) == first


@pytest.mark.parametrize("rel", ["static/app.js", "static/style.css", "static/index.html", "aos/x.py", "server.py"])
def test_a_change_to_any_served_file_is_a_new_build(tmp_path, rel):
    root = _tree(tmp_path)
    before = build.build_id(str(root))
    (root / rel).write_text((root / rel).read_text() + "// changed\n")
    after = build.build_id(str(root))
    print(f"{rel}: {before} -> {after}")
    assert after != before


def test_a_new_static_file_is_a_new_build_but_caches_and_non_python_files_in_aos_are_not(tmp_path):
    root = _tree(tmp_path)
    before = build.build_id(str(root))
    (root / "aos" / "__pycache__").mkdir()
    (root / "aos" / "__pycache__" / "x.cpython-312.pyc").write_bytes(b"\0compiled")
    (root / "aos" / "notes.txt").write_text("not served\n")
    assert build.build_id(str(root)) == before
    (root / "static" / "new.js").write_text("const N = 1;\n")
    assert build.build_id(str(root)) != before


def test_an_unreadable_tree_has_no_build_rather_than_failing_the_start(tmp_path):
    assert build.build_id(str(tmp_path / "missing")) == ""


def test_stamp_fills_the_pages_placeholder_and_leaves_other_html_alone():
    html = b'<head>\n<meta name="afos-build" content="">\n</head>'
    assert build.stamp(html, "abc123def456") == b'<head>\n<meta name="afos-build" content="abc123def456">\n</head>'
    assert build.stamp(b"<p>no placeholder</p>", "abc") == b"<p>no placeholder</p>"
    assert build.stamp(html, "") == html


def test_the_real_page_carries_the_placeholder_and_loads_build_js_before_app_js():
    with open(os.path.join(server.STATIC, "index.html"), encoding="utf-8") as fh:
        html = fh.read()
    assert html.count('<meta name="afos-build" content="">') == 1
    assert 0 < html.index('<script src="/build.js"></script>') < html.index('<script src="/build-ui.js"></script>') \
        < html.index('<script src="/app.js"></script>')
    # Q-1342-POS (the DEV: "In the header"): the notice sits in the header row, right after the brand, before the top line
    head = html[html.index('<header id="bar">'):html.index("</header>")]
    assert 0 < head.index('class="brand"') < head.index('<span id="buildnote" class="buildnote"') < head.index('id="focus"'), head[:600]
    assert "buildtoast" not in html


@pytest.fixture
def base(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")   # no fleet session is ever asked
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", httpd.RequestHandlerClass.app
    httpd.shutdown()


def test_the_server_computes_its_build_at_start_and_serves_it_on_the_poll_and_in_the_page(base):
    url, app = base
    expect = build.build_id(server.HERE)
    print(f"build of this checkout: {expect!r}, the app's: {app.build!r}")
    assert expect and app.build == expect
    with urllib.request.urlopen(url + "/api/fleet-state", timeout=30) as r:
        fs = json.loads(r.read())
    assert fs["build"] == expect
    for path in ("/", "/index.html"):
        with urllib.request.urlopen(url + path, timeout=30) as r:
            page = r.read().decode()
        assert f'<meta name="afos-build" content="{expect}">' in page, path
        assert '<meta name="afos-build" content="">' not in page
