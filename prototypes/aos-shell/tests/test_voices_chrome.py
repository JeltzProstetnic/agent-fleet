"""CFG-1238 (UN-100) in a real headless Chrome, offline: a test server whose voices come from tests/fixtures/fake_tts_worker.py
(the protocol, no model, no GPU, lines stretched to a few seconds). Measured by tests/voices.check.mjs: a click on a face
plays her line from the server as WAV (the face glows meanwhile, then stops), a second click stops it, a persona without a
voice is a note and no tin can, Settings › Voices (engine, switch, a row per persona), the browser fallback once chosen, the
drawer, a persona's ▾ Voice section. The public AFOS ships no voices (UN-100, Q-1327-4), so this copy gets the voice map of
test_voices.py (invented paths, nobody's voice). No real session, file or voice of the user's is touched; the screenshots land
in shots/ (gitignored)."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import voices
from test_voices import CHOICES, REFS, fake_cmd, wait_for

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
needs_chrome = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
pytestmark = needs_chrome
# who plays which part in voices.check.mjs (its defaults): a voice, no voice, two voices to choose between
CAST = {"speaker": "coordinator", "mute": "legal", "chooser": "designer", "alt": "soprano"}


def open_desk(tmp_path, names, voice_settings, speaker):
    """A throwaway server on port 0 whose voices are the fake worker, its lines stretched to a few seconds; names: the user's
    persona names, voice_settings: state/voices.json. Ready once the worker is and the speaker's fixed line is cached."""
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    state = tmp_path / "state"
    state.mkdir()
    (state / "persona-names.json").write_text(json.dumps(names))
    (state / "voices.json").write_text(json.dumps(voice_settings))
    open(state / "onboarded", "w").close()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0, model_url="http://127.0.0.1:9",
                        brain="openai", voice_cmd=fake_cmd(FAKE_TTS_STRETCH=3))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    assert wait_for(lambda: app.voices.state == "ready"), app.voices.status()
    assert wait_for(lambda: app.voices.status()["personas"][speaker]["line_cached"], 15)
    return {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": app, "httpd": httpd}


def close_desk(d):
    d["app"].voices.stop()
    d["httpd"].shutdown()


def run_check(base, cast=None):
    """tests/voices.check.mjs against the copy (cast: its parts by persona key, None = its defaults) → what it measured."""
    shots = os.path.join(os.path.dirname(HERE), "shots")
    argv = ["node", os.path.join(HERE, "voices.check.mjs"), base, shots] + ([json.dumps(cast)] if cast else [])
    r = subprocess.run(argv, capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    return out


def verify(out, app, cast, names, labels):
    """Every measurement of one run. cast: the parts by persona key; names: persona key → the name the page must show for the
    speaker, the mute and the chooser; labels: the chooser's two voices [(id, label), (id, label)], her default first."""
    sp, mu, ch = cast["speaker"], cast["mute"], cast["chooser"]
    team = app.team()
    line = {t["key"]: t["line"] for t in team}
    assert out["errors"] == [], out["errors"]
    # 1. the click: the face glows, the line comes from the server as WAV and plays to its end (~2.7 s stretched), nothing else
    assert "speaking" in out["glowing"], out["glowing"]
    assert 1500 <= out["playedMs"] <= 15000, out["playedMs"]
    ap = out["afterPlay"]
    assert "speaking" not in ap["cls"] and "waiting" not in ap["cls"] and ap["toast"] is None, ap
    assert ap["media"] and ap["media"][0]["ended"] is True and ap["media"][0]["src"] == "blob:", ap["media"]
    first = next(x for x in out["responses"] if x["path"] == f"/api/voice/{sp}")
    assert first["status"] == 200 and first["type"] == "audio/wav", first
    # 2. a second click stops it
    st = out["stopped"]
    assert "speaking" not in st["cls"] and st["media"][1]["paused"] is True and st["media"][1]["ended"] is False, st
    # 3. no voice: the note, no glow, no tin can (Q-1238-FALLBACK)
    assert out["mute"] == {"toast": f"{names[mu]} has no voice yet", "cls": ["persona"], "spoke": []}, out["mute"]
    mute = next(x for x in out["responses"] if x["path"] == f"/api/voice/{mu}")
    assert mute["status"] == 503 and mute["type"] == "application/json", mute
    # 4. Settings › Voices
    p = out["panel"]
    assert p["head"] == "Voices" and p["engine"].startswith("Voice engine: ready on the Z8"), p
    assert p["sw"] == {"on": False, "label": "When a cloned voice is unavailable: stay silent"}, p["sw"]
    rows = {r[0]: r[1:] for r in p["rows"]}
    assert rows[sp] == ["ready", names[sp], "ready"] and rows[ch] == ["ready", names[ch], "ready"] and rows[mu] == ["none", names[mu], "no voice yet"], rows
    assert list(rows) == [t["key"] for t in team]
    # 5. the browser voice, only once chosen (Q-1238-WAIT): the mute persona's line goes to speechSynthesis; back to silent
    assert out["panelBrowser"]["sw"] == {"on": True, "label": "When a cloned voice is unavailable: use the browser voice"}, out["panelBrowser"]
    assert out["muteBrowser"]["spoke"] == [line[mu]], out["muteBrowser"]
    assert out["panelSilent"] == {"on": False, "label": "When a cloned voice is unavailable: stay silent"}
    # 5b. the voice assistant's hush (CFG-1318): before every line plays, the assistant ignores its wake word for the line's
    # length + 1 s; a line stopped early ends the hush (0); a persona without a voice asks for none; the browser voice gets
    # ~2.5 words/s + 1 s first. The page asks even when the installation has no assistant (the server answers "off").
    log = out["hushLog"]
    print("hush timeline:", log)
    evs = [e["ev"] for e in log]
    assert evs == ["hush", "play", "hush", "play", "hush", "hush", "speak"], log
    first, second = log[1]["dur"], log[3]["dur"]
    assert log[0]["seconds"] == round(first + 1, 1) and log[2]["seconds"] == round(second + 1, 1), log
    assert 1.5 <= first <= 15, log
    assert log[4]["seconds"] == 0, log   # the second line was stopped by the second click
    assert log[5]["seconds"] == max(2, min(120, round(len(line[mu].split()) / 2.5 + 1, 1))), (log, line[mu])
    # 6. the drawer
    assert out["drawer"]["hear"] == f"▶ Hear {names[ch]}" and out["drawer"]["vline"] == "Voice: cloned, rendered on the Z8 — ready", out["drawer"]
    # 7. the chooser's ▾: a Voice section with her default on, a pick of the other switches and is remembered (UN-125)
    (a_id, a_label), (b_id, b_label) = labels
    mv = out["chooserVoice"]
    assert mv["before"] == {"head": "Voice", "opts": [[a_label, True], [b_label, False]]}, mv
    assert mv["toast"] == f"{names[ch]} speaks as {b_label} now" and mv["saved"] == b_id == cast["alt"], mv
    assert mv["after"] == {"head": "Voice", "opts": [[a_label, False], [b_label, True]]}, mv
    assert out["soloVoice"] == [], "a persona with one voice has no Voice section"
    with open(os.path.join(app.voices.state_dir, "voices.json")) as fh:
        assert json.load(fh)["voice"] == {ch: b_id}


@pytest.fixture
def desk(tmp_path, monkeypatch):
    monkeypatch.setattr(voices, "DEFAULT_REFS", dict(REFS))   # the tests' voice map (test_voices.voice_map)
    monkeypatch.setattr(voices, "CHOICES", dict(CHOICES))
    # the legal advisor is kept without any voice (and no fallback voice) for the note path
    d = open_desk(tmp_path, {"designer": "Iris"}, {"refs": {"legal": None}, "fallback_ref": None}, CAST["speaker"])
    yield d
    close_desk(d)


def test_the_personas_speak_in_chrome(desk):
    out = run_check(desk["base"])   # the script's default cast: the public team's
    assert [t["key"] for t in desk["app"].team()] == [t["key"] for t in server.TEAM], "the public team: the five roles"
    verify(out, desk["app"], CAST, {"coordinator": "Coordinator", "legal": "Legal advisor", "designer": "Iris"},
           [("alto", "Alto"), ("soprano", "Soprano")])
