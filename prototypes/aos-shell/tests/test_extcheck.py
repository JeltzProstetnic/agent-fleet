"""CFG-1443 (the user: "in the future, when afos has update, indicate also if the browser extension was included in the
update and which browser extension"): AFOS's two browser extensions as they ship (extension/<name>/) against the copies
the browser loads. The restart step (tools/serve.sh restart, which `afos restart` runs) prints ONE line naming each
extension and whether its loaded copy is behind; and while the paired browser runs an older afos-hands than ships, the
fleet-state poll carries the page's notice "afos-hands <loaded> is loaded, <shipped> ships — reload the extension". The
loaded copies are fixture folders here; Chrome's own _metadata/ and a .gitignore in them are not the extension's files."""
import json
import os
import shutil
import socket
import subprocess
import time
import urllib.request

import pytest

from aos import extcheck
from test_hands_broker import FakeExtension, _tokens, afos  # noqa: F401  (afos: the fixture, a test server)

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SERVE = os.path.join(ROOT, "tools", "serve.sh")
RELOAD = "chrome://extensions or edge://extensions"


def ext(root, name, version, files=None):
    """An unpacked extension folder: its manifest and its files."""
    d = root / name
    d.mkdir(parents=True, exist_ok=True)
    (d / "manifest.json").write_text(json.dumps({"manifest_version": 3, "name": name, "version": version}))
    for rel, text in (files or {"background.js": "// " + name + "\n"}).items():
        (d / rel).parent.mkdir(parents=True, exist_ok=True)
        (d / rel).write_text(text)
    return d


def shipped_and_loaded(tmp_path, hands_loaded="0.11", frames_loaded="0.1", hands_files=None):
    shipped, loaded = tmp_path / "shipped", tmp_path / "loaded"
    ext(shipped, "afos-hands", "0.12", {"background.js": "new\n", "page.js": "p\n"})
    ext(shipped, "afos-frames", "0.1", {"background.js": "f\n", "rules.json": "[]\n"})
    if hands_loaded is not None:
        ext(loaded, "afos-hands", hands_loaded, hands_files or {"background.js": "old\n", "page.js": "p\n"})
    if frames_loaded is not None:
        ext(loaded, "afos-frames", frames_loaded, {"background.js": "f\n", "rules.json": "[]\n"})
    loaded.mkdir(exist_ok=True)
    return str(shipped), str(loaded)


def test_the_line_names_each_extension_the_changed_one_first(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path)
    line = extcheck.line(shipped, loaded)
    print(line)
    assert line == (f"Extensions: afos-hands 0.11 -> 0.12 changed (copy and reload it in {RELOAD}); "
                    "afos-frames 0.1 unchanged")


def test_the_same_version_with_other_files_says_so(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12")   # the loaded background.js is the old one
    line = extcheck.line(shipped, loaded)
    print(line)
    assert line == "Extensions: afos-hands 0.12 same version but files differ (copy and reload); afos-frames 0.1 unchanged"


def test_a_file_only_one_side_has_is_a_difference_too(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12",
                                         hands_files={"background.js": "new\n", "page.js": "p\n", "stale.js": "x\n"})
    assert extcheck.compare("afos-hands", shipped, loaded)["state"] == "differs"


def test_chromes_metadata_and_a_gitignore_are_not_the_extensions_files(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12",
                                         hands_files={"background.js": "new\n", "page.js": "p\n", ".gitignore": "*\n",
                                                      "_metadata/verified_contents.json": "{}\n"})
    line = extcheck.line(shipped, loaded)
    print(line)
    assert line == "Extensions: afos-frames 0.1 unchanged; afos-hands 0.12 unchanged"


def test_an_absent_loaded_copy_is_not_installed(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12",
                                         hands_files={"background.js": "new\n", "page.js": "p\n"}, frames_loaded=None)
    line = extcheck.line(shipped, loaded)
    print(line)
    assert line == f"Extensions: afos-frames 0.1 not installed (looked in {loaded}); afos-hands 0.12 unchanged"


def test_without_a_known_loaded_folder_the_line_says_what_ships_and_how_to_check(tmp_path):
    shipped, _ = shipped_and_loaded(tmp_path)
    assert extcheck.line(shipped, None) == ("Extensions: afos-frames 0.1, afos-hands 0.12 — the browser's copies not checked "
                                            "(set AFOS_EXT_LOADED_DIR)")


def test_where_the_browsers_copies_are_looked_for():
    assert extcheck.loaded_root({"AFOS_EXT_LOADED_DIR": "/x/ext"}, wsl=False) == "/x/ext"
    assert extcheck.loaded_root({"AFOS_EXT_LOADED_DIR": "/x/ext"}, wsl=True) == "/x/ext"
    assert extcheck.loaded_root({}, wsl=True) == "/mnt/c/AFOS"      # C:\AFOS\<name> on the Windows side
    assert extcheck.loaded_root({"AFOS_EXT_LOADED_DIR": "  "}, wsl=True) == "/mnt/c/AFOS"
    assert extcheck.loaded_root({}, wsl=False) is None


def test_versions_compare_as_numbers():
    assert extcheck.version_key("0.9") < extcheck.version_key("0.10") < extcheck.version_key("0.11")
    assert extcheck.version_key("0.11") == extcheck.version_key("0.11.0")
    for good in ("0.1", "1.2.3.4", "12"):
        assert extcheck.valid_version(good), good
    for bad in ("", "1.2.3.4.5", "0.x", "<b>", None, 12, "1..2", " 0.1"):
        assert not extcheck.valid_version(bad), bad


STEP = "chrome://extensions → afos-hands → Reload"   # CFG-1443 reopened: the notice carries the reload step


def test_the_notice_while_the_browser_runs_an_older_afos_hands_names_the_reload_step():
    assert extcheck.notice("0.11", "0.12") == f"afos-hands 0.11 is loaded, 0.12 ships — reload it: {STEP}"
    assert extcheck.notice("0.9", "0.10") == f"afos-hands 0.9 is loaded, 0.10 ships — reload it: {STEP}"
    assert extcheck.notice("0.12", "0.12") is None
    assert extcheck.notice("0.13", "0.12") is None   # a newer copy (a test build) is nobody's problem here
    # paired, but no version in its hello: a copy from before the hello carried one
    assert extcheck.notice(None, "0.12") == f"afos-hands 0.11 or older is loaded, 0.12 ships — reload it: {STEP}"
    assert extcheck.notice("0.11", None) is None and extcheck.notice("junk", "0.12") is None


def test_the_notice_says_when_the_copy_the_browser_loads_from_is_behind_too():
    """A reload loads the folder's files: while the copy is older than what ships, a reload alone changes nothing."""
    where = "C:\\AFOS\\afos-hands"
    assert extcheck.notice("0.11", "0.12", copy="0.11", where=where) == \
        f"afos-hands 0.11 is loaded, 0.12 ships — its copy in {where} is 0.11: copy the new one there, then {STEP}"
    assert extcheck.notice("0.11", "0.12", copy="0.12", where=where) == f"afos-hands 0.11 is loaded, 0.12 ships — reload it: {STEP}"
    assert extcheck.notice("0.11", "0.12", copy=None, where=where) == f"afos-hands 0.11 is loaded, 0.12 ships — reload it: {STEP}"
    assert extcheck.notice("0.12", "0.12", copy="0.11", where=where) is None   # the browser runs what ships: nothing to say


def test_the_copys_place_as_the_user_knows_it():
    assert extcheck.copy_label("/mnt/c/AFOS", "afos-hands") == "C:\\AFOS\\afos-hands"
    assert extcheck.copy_label("/mnt/d/x/ext", "afos-hands") == "D:\\x\\ext\\afos-hands"
    assert extcheck.copy_label("/srv/ext", "afos-hands") == "/srv/ext/afos-hands"
    assert extcheck.copy_label(None, "afos-hands") is None


# ---- CFG-1443 reopened (the user: "and this time there was no visual indication that the extension needed updating"; the
# restart line said "afos-hands 0.13 unchanged" while Chrome still ran 0.12): the line names the version the browser RUNS ----
RUN_RELOAD = "reload it in chrome://extensions or edge://extensions"


@pytest.mark.parametrize("copy, running, want", [
    ("0.12", {"paired": True, "loaded": "0.11"},
     f"Extensions: afos-hands: ships 0.12, copy 0.12, browser runs 0.11 — {RUN_RELOAD}; afos-frames 0.1 unchanged"),
    ("0.11", {"paired": True, "loaded": "0.11"},
     f"Extensions: afos-hands: ships 0.12, copy 0.11, browser runs 0.11 — copy it and {RUN_RELOAD}; afos-frames 0.1 unchanged"),
    ("0.12", {"paired": True, "loaded": "0.12"},
     "Extensions: afos-frames 0.1 unchanged; afos-hands: ships 0.12, copy 0.12, browser runs 0.12 — up to date"),
    ("0.12", {"paired": True, "loaded": None},
     f"Extensions: afos-hands: ships 0.12, copy 0.12, browser runs 0.11 or older — {RUN_RELOAD}; afos-frames 0.1 unchanged"),
    ("0.12", {"paired": False},
     "Extensions: afos-frames 0.1 unchanged; afos-hands: ships 0.12, copy 0.12, browser not paired — the version it runs is not known"),
    ("0.11", {"paired": False},
     f"Extensions: afos-hands: ships 0.12, copy 0.11, browser not paired — copy it and {RUN_RELOAD}; afos-frames 0.1 unchanged"),
])
def test_the_line_names_what_ships_the_copy_and_what_the_browser_runs(tmp_path, copy, running, want):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded=copy,
                                         hands_files={"background.js": "new\n" if copy == "0.12" else "old\n", "page.js": "p\n"})
    line = extcheck.line(shipped, loaded, hands=running)
    print(line)
    assert line == want


def test_the_line_with_the_running_version_and_a_copy_that_differs_or_is_missing(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12")   # same version, the old background.js
    assert extcheck.line(shipped, loaded, hands={"paired": True, "loaded": "0.12"}) == (
        f"Extensions: afos-hands: ships 0.12, copy 0.12 (files differ), browser runs 0.12 — copy it and {RUN_RELOAD}; "
        "afos-frames 0.1 unchanged")
    shipped, loaded = shipped_and_loaded(tmp_path / "b", hands_loaded=None)
    assert extcheck.line(shipped, loaded, hands={"paired": True, "loaded": "0.11"}) == (
        f"Extensions: afos-hands: ships 0.12, no copy in {loaded}, browser runs 0.11 — copy it and {RUN_RELOAD}; "
        "afos-frames 0.1 unchanged")
    assert extcheck.line(shipped, None, hands={"paired": True, "loaded": "0.11"}) == (
        f"Extensions: afos-hands: ships 0.12, browser runs 0.11 — {RUN_RELOAD}; afos-frames 0.1 — the browser's copies not "
        "checked (set AFOS_EXT_LOADED_DIR)")


def test_the_command_line_takes_the_servers_answer_about_the_paired_browser(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path, hands_loaded="0.12",
                                         hands_files={"background.js": "new\n", "page.js": "p\n"})
    ans = json.dumps({"paired": True, "loaded": "0.11", "shipped": "0.12", "notice": "x"})
    r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "aos", "extcheck.py"), shipped, loaded, "--hands", ans],
                       capture_output=True, text=True, timeout=30)
    print(r.stdout, r.stderr)
    assert r.returncode == 0 and r.stdout.strip() == extcheck.line(shipped, loaded, hands={"paired": True, "loaded": "0.11"})
    assert "browser runs 0.11" in r.stdout
    for junk in ("not json", "[1,2]", "{}"):   # an answer it cannot read: the line without the browser's part
        r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "aos", "extcheck.py"), shipped, loaded, "--hands", junk],
                           capture_output=True, text=True, timeout=30)
        assert r.returncode == 0 and r.stdout.strip() == extcheck.line(shipped, loaded), (junk, r.stdout, r.stderr)


def test_the_command_line_prints_the_line_under_python_isolated_mode(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path)
    r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "aos", "extcheck.py"), shipped, loaded],
                       capture_output=True, text=True, timeout=30)
    print(r.stdout, r.stderr)
    assert r.returncode == 0 and r.stdout.strip() == extcheck.line(shipped, loaded), r.stderr


def _free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def test_serve_sh_prints_the_line_for_the_shipped_extensions(tmp_path):
    loaded = tmp_path / "loaded"
    ext(loaded, "afos-frames", "0.0.1")
    env = dict(os.environ, AFOS_EXT_LOADED_DIR=str(loaded), AFOS_EXT_PAIR_WAIT="0")
    # a port nothing listens on (never the live 8431): no server to ask about the paired browser, the line without it
    r = subprocess.run(["bash", SERVE, "extensions", str(_free_port())], capture_output=True, text=True, env=env, timeout=30)
    print(r.stdout, r.stderr)
    want = extcheck.line(os.path.join(ROOT, "extension"), str(loaded))
    assert r.returncode == 0 and r.stdout.strip() == want, r.stderr
    assert "afos-frames 0.0.1 -> " in want and "afos-hands" in want and "not installed" in want


def test_serve_sh_names_the_version_the_paired_browser_runs(afos, tmp_path):  # noqa: F811
    """CFG-1443 reopened: the restart line said "afos-hands 0.13 unchanged" (the copy) while Chrome still ran 0.12. Asked of
    the server it just started (GET /api/hands/ext), the line names what the browser runs beside the copy."""
    port, app, hands_dir = afos
    loaded = tmp_path / "loaded"
    shutil.copytree(os.path.join(ROOT, "extension", "afos-hands"), loaded / "afos-hands")   # the copy is current — only the browser is behind
    env = dict(os.environ, AFOS_EXT_LOADED_DIR=str(loaded), AFOS_EXT_PAIR_WAIT="3")
    fake = FakeExtension(port, _tokens(hands_dir)[1], version="0.1")
    assert fake.pair()["type"] == "ready"
    r = subprocess.run(["bash", SERVE, "extensions", str(port)], capture_output=True, text=True, env=env, timeout=60)
    print(r.stdout, r.stderr)
    assert r.returncode == 0, r.stderr
    assert f"afos-hands: ships {_shipped()}, copy {_shipped()}, browser runs 0.1 — {RUN_RELOAD}" in r.stdout, r.stdout


def test_serve_sh_waits_for_the_browser_to_pair_and_then_says_it_did_not(afos, tmp_path):  # noqa: F811
    port, app, hands_dir = afos
    loaded = tmp_path / "loaded"
    shutil.copytree(os.path.join(ROOT, "extension", "afos-hands"), loaded / "afos-hands")
    env = dict(os.environ, AFOS_EXT_LOADED_DIR=str(loaded), AFOS_EXT_PAIR_WAIT="2")
    t0 = time.monotonic()
    r = subprocess.run(["bash", SERVE, "extensions", str(port)], capture_output=True, text=True, env=env, timeout=60)
    took = time.monotonic() - t0
    print(r.stdout, r.stderr, f"took {took:.1f} s")
    assert r.returncode == 0 and "browser not paired — the version it runs is not known" in r.stdout, r.stdout
    assert 1.5 <= took < 20, f"waited {took:.1f} s for a pairing (AFOS_EXT_PAIR_WAIT=2)"


def test_the_servers_answer_about_the_paired_afos_hands(afos, tmp_path, monkeypatch):  # noqa: F811
    port, app, hands_dir = afos
    monkeypatch.setenv("AFOS_EXT_LOADED_DIR", str(tmp_path / "none-here"))
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/hands/ext", timeout=10) as r:
        assert json.loads(r.read()) == {"paired": False}
    fake = FakeExtension(port, _tokens(hands_dir)[1], version="0.1")   # kept: a collected one closes its socket and unpairs
    assert fake.pair()["type"] == "ready"
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/hands/ext", timeout=10) as r:
        got = json.loads(r.read())
    print(got)
    assert got == {"paired": True, "loaded": "0.1", "shipped": _shipped(), "copy": None,
                   "notice": f"afos-hands 0.1 is loaded, {_shipped()} ships — reload it: {STEP}"}


def test_the_restart_step_prints_the_line_whether_or_not_the_start_worked():
    src = open(SERVE, encoding="utf-8").read()
    branch = next(x for x in src.splitlines() if x.strip().startswith("start)"))
    print(branch)
    assert "restart) stop || true; rc=0; start || rc=$?; extensions; exit \"$rc\" ;;" in branch
    assert '-I "$HERE/aos/extcheck.py" "$HERE/extension"' in src


# ---- the page's notice: what the paired afos-hands says it is (its hello since 0.12) against what ships ----
def _fleet_state(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/fleet-state", timeout=30) as r:
        return json.loads(r.read())


def _shipped():
    return extcheck.manifest_version(os.path.join(ROOT, "extension", "afos-hands"))


def test_the_shipped_afos_hands_reports_its_version_since_it_is_newer_than_unreported():
    assert extcheck.version_key(_shipped()) > extcheck.version_key("0.11")


@pytest.fixture
def no_copy(tmp_path, monkeypatch):   # the browser's copies: a folder of the test's, never the real C:\AFOS
    monkeypatch.setenv("AFOS_EXT_LOADED_DIR", str(tmp_path / "copies"))
    return tmp_path / "copies"


def test_an_older_paired_afos_hands_gets_the_notice(afos, no_copy):  # noqa: F811
    port, app, hands_dir = afos
    assert app.hands_ext() is None   # nothing paired: no notice
    ext_ = FakeExtension(port, _tokens(hands_dir)[1], version="0.1")
    assert ext_.pair()["type"] == "ready"
    want = {"loaded": "0.1", "shipped": _shipped(), "copy": None, "notice": f"afos-hands 0.1 is loaded, {_shipped()} ships — reload it: {STEP}"}
    assert app.hands_ext() == want
    assert _fleet_state(port)["hands_ext"] == want
    paired = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8") if '"paired"' in x]
    assert paired[-1]["version"] == "0.1", paired   # the log says which copy paired


def test_a_copy_behind_too_is_named_in_the_notice(afos, no_copy):  # noqa: F811
    port, app, hands_dir = afos
    ext(no_copy, "afos-hands", "0.1")
    keep = FakeExtension(port, _tokens(hands_dir)[1], version="0.1")   # kept: a collected one closes its socket and unpairs
    keep.pair()
    h = app.hands_ext()
    print(h)
    where = extcheck.copy_label(str(no_copy), "afos-hands")
    assert h == {"loaded": "0.1", "shipped": _shipped(), "copy": "0.1",
                 "notice": f"afos-hands 0.1 is loaded, {_shipped()} ships — its copy in {where} is 0.1: copy the new one there, then {STEP}"}


def test_the_shipped_version_paired_has_no_notice(afos, no_copy):  # noqa: F811
    port, app, hands_dir = afos
    keep = FakeExtension(port, _tokens(hands_dir)[1], version=_shipped())   # kept: a collected one closes its socket and unpairs
    keep.pair()
    assert app.hands_ext() == {"loaded": _shipped(), "shipped": _shipped(), "copy": None, "notice": None}


@pytest.mark.parametrize("version", [None, "1.2.3.4.5", "<b>0.1</b>", 7])
def test_a_hello_without_a_readable_version_is_a_copy_from_before_it_said_one(afos, no_copy, version):  # noqa: F811
    port, app, hands_dir = afos
    keep = FakeExtension(port, _tokens(hands_dir)[1], version=version)   # kept: a collected one closes its socket and unpairs
    keep.pair()
    h = app.hands_ext()
    assert h["loaded"] is None and h["notice"] == f"afos-hands 0.11 or older is loaded, {_shipped()} ships — reload it: {STEP}"
