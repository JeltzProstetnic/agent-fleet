"""CFG-1443 (the user: "in the future, when afos has update, indicate also if the browser extension was included in the
update and which browser extension"): AFOS's two browser extensions as they ship (extension/<name>/) against the copies
the browser loads. The restart step (tools/serve.sh restart, which `afos restart` runs) prints ONE line naming each
extension and whether its loaded copy is behind; and while the paired browser runs an older afos-hands than ships, the
fleet-state poll carries the page's notice "afos-hands <loaded> is loaded, <shipped> ships — reload the extension". The
loaded copies are fixture folders here; Chrome's own _metadata/ and a .gitignore in them are not the extension's files."""
import json
import os
import subprocess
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


def test_the_notice_while_the_browser_runs_an_older_afos_hands():
    assert extcheck.notice("0.11", "0.12") == "afos-hands 0.11 is loaded, 0.12 ships — reload the extension"
    assert extcheck.notice("0.9", "0.10") == "afos-hands 0.9 is loaded, 0.10 ships — reload the extension"
    assert extcheck.notice("0.12", "0.12") is None
    assert extcheck.notice("0.13", "0.12") is None   # a newer copy (a test build) is nobody's problem here
    # paired, but no version in its hello: a copy from before the hello carried one
    assert extcheck.notice(None, "0.12") == "afos-hands 0.11 or older is loaded, 0.12 ships — reload the extension"
    assert extcheck.notice("0.11", None) is None and extcheck.notice("junk", "0.12") is None


def test_the_command_line_prints_the_line_under_python_isolated_mode(tmp_path):
    shipped, loaded = shipped_and_loaded(tmp_path)
    r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "aos", "extcheck.py"), shipped, loaded],
                       capture_output=True, text=True, timeout=30)
    print(r.stdout, r.stderr)
    assert r.returncode == 0 and r.stdout.strip() == extcheck.line(shipped, loaded), r.stderr


def test_serve_sh_prints_the_line_for_the_shipped_extensions(tmp_path):
    loaded = tmp_path / "loaded"
    ext(loaded, "afos-frames", "0.0.1")
    env = dict(os.environ, AFOS_EXT_LOADED_DIR=str(loaded))
    r = subprocess.run(["bash", SERVE, "extensions"], capture_output=True, text=True, env=env, timeout=30)
    print(r.stdout, r.stderr)
    want = extcheck.line(os.path.join(ROOT, "extension"), str(loaded))
    assert r.returncode == 0 and r.stdout.strip() == want, r.stderr
    assert "afos-frames 0.0.1 -> " in want and "afos-hands" in want and "not installed" in want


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


def test_an_older_paired_afos_hands_gets_the_notice(afos):  # noqa: F811
    port, app, hands_dir = afos
    assert app.hands_ext() is None   # nothing paired: no notice
    ext_ = FakeExtension(port, _tokens(hands_dir)[1], version="0.1")
    assert ext_.pair()["type"] == "ready"
    want = {"loaded": "0.1", "shipped": _shipped(), "notice": f"afos-hands 0.1 is loaded, {_shipped()} ships — reload the extension"}
    assert app.hands_ext() == want
    assert _fleet_state(port)["hands_ext"] == want
    paired = [json.loads(x) for x in open(os.path.join(hands_dir, "log.jsonl"), encoding="utf-8") if '"paired"' in x]
    assert paired[-1]["version"] == "0.1", paired   # the log says which copy paired


def test_the_shipped_version_paired_has_no_notice(afos):  # noqa: F811
    port, app, hands_dir = afos
    FakeExtension(port, _tokens(hands_dir)[1], version=_shipped()).pair()
    assert app.hands_ext() == {"loaded": _shipped(), "shipped": _shipped(), "notice": None}


@pytest.mark.parametrize("version", [None, "1.2.3.4.5", "<b>0.1</b>", 7])
def test_a_hello_without_a_readable_version_is_a_copy_from_before_it_said_one(afos, version):  # noqa: F811
    port, app, hands_dir = afos
    FakeExtension(port, _tokens(hands_dir)[1], version=version).pair()
    h = app.hands_ext()
    assert h["loaded"] is None and h["notice"] == f"afos-hands 0.11 or older is loaded, {_shipped()} ships — reload the extension"
