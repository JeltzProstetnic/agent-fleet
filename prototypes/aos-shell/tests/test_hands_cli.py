"""tools/hands.py — the console session's way to the hands broker (CFG-1328 slice 1): reads the caller key from the
server's state dir, prints the broker's JSON, never a token's value."""
import json
import os
import subprocess
import sys
import threading

import pytest

from test_hands_broker import FakeExtension, afos  # noqa: F401  (the fixture)

HERE = os.path.dirname(os.path.abspath(__file__))
CLI = os.path.join(HERE, "..", "tools", "hands.py")


def _cli(*args, state=None, env_extra=None):
    env = {**os.environ, **(env_extra or {})}
    env.pop("AOS_STATE", None)
    if state:
        env["AOS_STATE"] = state
    r = subprocess.run([sys.executable, CLI, *args], capture_output=True, text=True, timeout=30, env=env)
    return r.returncode, r.stdout, r.stderr


def test_status_tabs_and_fill_through_the_cli(afos):
    port, app, hands_dir = afos
    state = os.path.dirname(hands_dir)
    code, out, err = _cli("--port", str(port), "status", state=state)
    assert code == 0 and json.loads(out) == {"extension": False, "browsers": [], "stopped": [], "z8_stopped": []}, (out, err)
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    ext = FakeExtension(port, pairing)
    ext.pair()
    seen = []

    def extension_side():
        for reply in ({"ok": True, "tabs": [{"id": 3, "title": "T", "url": "http://x/", "active": True, "afos": False}]},
                      {"ok": True, "frames": [{"frame": 0, "url": "http://x/", "title": "T", "fields": [
                          {"ref": "f0", "type": "text", "name": "a", "value": ""}, {"ref": "f1", "type": "text", "name": "b", "value": ""}]}]},
                      {"ok": True, "filled": ["f0", "f1"], "kept": [], "refused": [], "stopped": False},
                      {"ok": True}):
            m = ext.next()
            seen.append(m)
            ext.reply(m, **reply)
    t = threading.Thread(target=extension_side)
    t.start()
    code, out, _ = _cli("--port", str(port), "tabs", state=state)
    assert code == 0 and json.loads(out)["tabs"][0]["id"] == 3
    code, out, _ = _cli("--port", str(port), "read", "3", state=state)
    assert code == 0 and json.loads(out)["frames"][0]["fields"][1]["ref"] == "f1"
    code, out, _ = _cli("--port", str(port), "fill", "3", "0", "--field", "f0=Dorn=birn", "--field", "f1=true", "--who", "Companion",
                        "--pace", "100", state=state)
    assert code == 0 and json.loads(out)["filled"] == ["f0", "f1"], out
    code, out, _ = _cli("--port", str(port), "release", "3", state=state)
    t.join()
    assert code == 0 and json.loads(out) == {"ok": True}
    fill = seen[2]
    assert fill["fields"] == [{"ref": "f0", "value": "Dorn=birn"}, {"ref": "f1", "value": True}] and fill["who"] == "Companion" and fill["pace"] == 100


def test_a_refusal_is_exit_1_and_a_missing_key_file_exit_2(afos, tmp_path):
    port, app, hands_dir = afos
    state = os.path.dirname(hands_dir)
    code, out, _ = _cli("--port", str(port), "tabs", state=state)   # no extension connected
    assert code == 1 and json.loads(out)["ok"] is False
    code, out, err = _cli("--port", str(port), "tabs", state=str(tmp_path / "nowhere"))
    assert code == 2 and "caller.token" in err and out == ""


def test_pair_names_the_token_file_and_never_prints_the_token(afos):
    port, app, hands_dir = afos
    state = os.path.dirname(hands_dir)
    pairing = open(os.path.join(hands_dir, "browsers", "pc", "pairing.token")).read().strip()
    z8 = open(os.path.join(hands_dir, "browsers", "z8", "pairing.token")).read().strip()
    code, out, err = _cli("--port", str(port), "pair", state=state)
    assert code == 0 and os.path.join(hands_dir, "browsers", "pc", "pairing.token") in out and pairing not in out + err
    assert os.path.join(hands_dir, "browsers", "z8", "pairing.token") in out and z8 not in out + err, "the Z8 browser's token file is named too (CFG-1302 S3)"
    assert "ws://127.0.0.1:%d/api/hands" % port in out   # the server address the options page wants
