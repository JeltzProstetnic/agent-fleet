"""CFG-1238 (UN-100): the personas speak with their cloned voices, rendered by an IndexTTS-2 worker (tts_worker.py) on the Z8
under an AFD lease on card 1 — never the browser voice unless the user chose that fallback (Q-1238-FALLBACK, Q-1238-WAIT).
Everything here runs against tests/fixtures/fake_tts_worker.py (the protocol, no model, no GPU) and a fake AFD lease answer:
no SSH, no AFD, no card. Voices are referred to by persona name only. The public AFOS ships no voices (UN-100: private voices
never ship; Q-1327-4): an installation brings its own voice map through its overlay (aos/overlay.py "voices"), and these
tests give the engine one of their own (voice_map) — invented paths, nobody's voice."""
import io
import json
import os
import shlex
import sys
import threading
import time
import urllib.error
import urllib.request
import wave
from types import SimpleNamespace

import pytest

import server
from aos import overlay, voices

HERE = os.path.dirname(os.path.abspath(__file__))
FAKE = os.path.join(HERE, "fixtures", "fake_tts_worker.py")
LINES = [("coordinator", "Coordinator", "Coordinator here. I run the projects."), ("designer", "Iris", "I make things look right."),
         ("legal", "Legal advisor", "Legal advisor here, for your questions.")]
FREE = {"capacity": 24000, "used": 0, "free": 24000, "unit": "MiB", "active": [], "queue": []}
HELD = {"capacity": 24000, "used": 8700, "free": 15300, "unit": "MiB", "queue": [],
        "active": [{"project": "cfg-agent-fleet", "job": "afos-voice", "amount": 8700, "granted_at": 1}]}
CONTESTED = dict(HELD, queue=[{"project": "lab", "job": "lab-overnight", "amount": 20000, "position": 1}])
TAKEN = {"capacity": 24000, "used": 20000, "free": 4000, "unit": "MiB", "queue": [],
         "active": [{"project": "lab", "job": "lab-overnight", "amount": 20000, "granted_at": 2}]}
# The tests' own voice map, in the overlay's shape: persona key → reference WAV where the worker runs; the designer has two
# voices to switch between (UN-125), the first her default. The legal advisor's file name ("counsel") is no persona name, so
# a status that leaked references would show it.
REFS = {"coordinator": "/models/afos/voices/coordinator.wav", "companion": "/models/afos/voices/companion.wav",
        "coder": "/models/afos/voices/coder.wav", "legal": "/models/afos/voices/counsel.wav"}
CHOICES = {"designer": (("alto", "Alto", "/models/afos/voices/alto.wav"), ("soprano", "Soprano", "/models/afos/voices/soprano.wav"))}
# A worker line as an installation's overlay names it ("command"): the engine on the Z8 over SSH under the fleet's lease-run
LINE = ("ssh -o BatchMode=yes z8 'bash ~/fleet/setup/scripts/lease-run.sh --resource gpu:z8-1=8700 --job afos-voice "
        "--project fleet --wait-max 120 -- env PYTHONUTF8=1 bash -c \"cd ~/speech && exec .venv/bin/python ~/speech/tts_worker.py\"'")


@pytest.fixture
def voice_map(monkeypatch):
    """The tests' map as the engine's defaults (DEFAULT_REFS / CHOICES: what default_refs() / choices() give without an overlay
    map). Module constants, so they hold in a test server too — its App sets its own (empty) overlay."""
    monkeypatch.setattr(voices, "DEFAULT_REFS", dict(REFS))
    monkeypatch.setattr(voices, "CHOICES", dict(CHOICES))


def fake_cmd(**env):
    """The fake worker as the configured command: one string, as the live ssh line is (shlex-split by the module)."""
    pre = " ".join(f"{k}={v}" for k, v in env.items())
    return f"env {pre} {sys.executable} {FAKE}".strip()


def frames(wav):
    with wave.open(io.BytesIO(wav)) as w:
        return w.getnframes(), w.getframerate(), w.getnchannels(), w.getsampwidth()


def wait_for(pred, timeout=15, step=0.05):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        time.sleep(step)
    return False


def make(tmp_path, leases=None, command=None, lines=LINES, **kw):
    log = tmp_path / "worker.log"
    cmd = command if command is not None else fake_cmd(FAKE_TTS_LOG=str(log))
    v = voices.Voices(str(tmp_path / "state"), cmd, lambda: lines, leases or (lambda: FREE), now=kw.pop("now", None), **kw)
    return v, log


def requests_in(log):
    return [json.loads(l) for l in log.read_text().splitlines()] if log.exists() else []


# ---- the pure parts ----
def test_sentences_split_after_end_marks_and_keep_the_rest_together():
    assert voices.sentences("Hi. How are you? Fine!") == ["Hi.", "How are you?", "Fine!"]
    assert voices.sentences("One sentence without an end") == ["One sentence without an end"]
    assert voices.sentences("Coordinator here. I run the projects and the sessions; you say what you want done.") == \
        ["Coordinator here.", "I run the projects and the sessions; you say what you want done."]
    assert voices.sentences("  spaced…   out  ") == ["spaced…", "out"]
    assert voices.sentences("") == []


def test_join_wavs_concatenates_with_a_gap_and_keeps_the_format():
    sys.path.insert(0, os.path.dirname(FAKE))
    from fake_tts_worker import wav_bytes
    a, b = wav_bytes(0.1), wav_bytes(0.2)
    out = voices.join_wavs([a, b], gap_s=0.15)
    n, rate, ch, width = frames(out)
    print(f"joined {n} frames at {rate} Hz ({n / rate:.3f} s), {ch} ch, {width * 8} bit")
    assert (rate, ch, width) == (22050, 1, 2)
    assert abs(n / rate - (0.1 + 0.15 + 0.2)) < 0.002
    assert voices.join_wavs([a]) == a


# ---- one loudness for every voice (the DEV 2026-12-05: "<the designer's> voice is much louder than other voices on afos, make
# sure all have the same level"; measured then: the six voices spread from -15 LUFS down to -38) ----
needs_ffmpeg = pytest.mark.skipif(not __import__("shutil").which("ffmpeg"), reason="ffmpeg not installed")


def tone(seconds, amp, rate=22050, freq=220.0):
    import math
    import struct
    buf, n = io.BytesIO(), int(seconds * rate)
    with wave.open(buf, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(amp * math.sin(2 * math.pi * freq * i / rate))) for i in range(n)))
    return buf.getvalue()


@needs_ffmpeg
def test_loud_and_quiet_lines_come_out_at_the_same_level():
    loud, quiet = tone(3.0, 30000), tone(3.0, 200)
    before = (voices.loudness(loud), voices.loudness(quiet))
    after = [voices.normalize(w) for w in (loud, quiet)]
    levels = [voices.loudness(w) for w in after]
    print(f"before {before[0]:.1f} / {before[1]:.1f} LUFS, after {levels[0]:.1f} / {levels[1]:.1f} LUFS, target {voices.TARGET_LUFS}")
    assert before[0] - before[1] > 30, "the fixture really spans a wide range"
    assert all(abs(l - voices.TARGET_LUFS) <= 1.0 for l in levels)
    for src, out in zip((loud, quiet), after):
        n0, r0, c0, w0 = frames(src)
        n1, r1, c1, w1 = frames(out)
        assert (r1, c1, w1) == (r0, c0, w0), "same rate, channels and sample width as the worker's WAV"
        assert abs(n1 / r1 - n0 / r0) < 0.01, f"length kept: {n0 / r0:.3f} s → {n1 / r1:.3f} s"


@needs_ffmpeg
def test_short_lines_reach_the_level_too():
    # loudnorm's linear mode silently falls back to dynamic below 3 s and undershoots: a live 2.9-s line of the coder's stayed at
    # -19.5 LUFS while the 3.0-s one reached -16.1 (2026-12-05) — short fixed lines are the common case here.
    for seconds in (1.5, 2.9):
        for amp in (30000, 300):
            src = speechlike(seconds, amp)
            out = voices.normalize(src)
            level = voices.loudness(out)
            print(f"{seconds} s at amp {amp}: {voices.loudness(src):.1f} → {level:.1f} LUFS")
            assert level is not None and abs(level - voices.TARGET_LUFS) <= 1.0
            n0, r0, _, _ = frames(src)
            n1, r1, _, _ = frames(out)
            assert abs(n1 / r1 - n0 / r0) < 0.01


@needs_ffmpeg
def test_a_line_with_a_sharp_peak_still_reaches_the_level():
    # the coder's live 2.9-s line: -19.6 LUFS with its true peak already at the -1.5 dBTP ceiling, so a linear-only gain
    # (loudnorm linear) could not lift it. One gain to the target + a limiter under the ceiling (§5 of tts-voice-cloning).
    import struct
    src = bytearray(speechlike(2.9, 4000))
    data = src.index(b"data") + 8
    for i in range(3):                                   # three one-sample clicks at full scale
        struct.pack_into("<h", src, data + 2 * (5000 + 9000 * i), 32000)
    src = bytes(src)
    out = voices.normalize(src)
    m = voices._measure(out)
    print(f"{voices.loudness(src):.1f} LUFS → {float(m['input_i']):.1f} LUFS, true peak {m['input_tp']} dBTP")
    assert abs(float(m["input_i"]) - voices.TARGET_LUFS) <= 1.0
    assert float(m["input_tp"]) <= voices.TRUE_PEAK + 0.5


def speechlike(seconds, amp, rate=22050):
    """Syllable-like bursts (120-260 ms, varying pitch and level) with 60-200 ms pauses — speech's crest and gaps."""
    import math
    import random
    import struct
    rnd, out, t = random.Random(7), [], 0
    while len(out) < int(seconds * rate):
        n, f, a = int(rnd.uniform(0.12, 0.26) * rate), rnd.uniform(110, 260), amp * rnd.uniform(0.3, 1.0)
        out += [a * math.sin(math.pi * i / n) * (math.sin(2 * math.pi * f * i / rate) + 0.4 * math.sin(6 * math.pi * f * i / rate)) / 1.4
                for i in range(n)]
        out += [0.0] * int(rnd.uniform(0.06, 0.2) * rate)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(s)) for s in out[:int(seconds * rate)]))
    return buf.getvalue()


@needs_ffmpeg
def test_silence_and_non_wav_pass_through_unchanged():
    silent = tone(1.0, 0)
    assert voices.normalize(silent) == silent
    assert voices.normalize(b"RIFFfake") == b"RIFFfake"


@needs_ffmpeg
def test_a_render_is_cached_at_the_common_level(tmp_path):
    v, _log = make(tmp_path)
    v.start()
    assert wait_for(lambda: v.state == "ready"), v.status()
    code, body, _ = v.speak("designer", "Hello there, this line is long enough to measure its loudness properly.")
    assert code == 200, body
    level = voices.loudness(body)
    print(f"rendered line at {level:.1f} LUFS")
    assert abs(level - voices.TARGET_LUFS) <= 1.0
    v.stop()


@needs_ffmpeg
def test_lines_cached_before_the_fix_are_levelled_once(tmp_path):
    c = voices.Cache(str(tmp_path / "voice-cache"))
    c.put("designer", "a" * 24, tone(3.0, 30000))
    c.put("coordinator", "b" * 24, tone(3.0, 200))
    assert voices.level_cache(c.root) == 2
    for persona, key in (("designer", "a" * 24), ("coordinator", "b" * 24)):
        assert abs(voices.loudness(c.get(persona, key)) - voices.TARGET_LUFS) <= 1.0
    mtime = os.path.getmtime(c.path("designer", "a" * 24))
    assert voices.level_cache(c.root) == 0, "the marker makes the second run a no-op"
    assert os.path.getmtime(c.path("designer", "a" * 24)) == mtime


def test_the_cache_key_depends_on_text_reference_and_engine_settings(tmp_path):
    c = voices.Cache(str(tmp_path / "voice-cache"))
    k1 = c.key("Hello.", "/models/afos/voices/coordinator.wav")
    assert k1 == c.key("Hello.", "/models/afos/voices/coordinator.wav") and len(k1) == 24
    assert k1 != c.key("Hello!", "/models/afos/voices/coordinator.wav") and k1 != c.key("Hello.", "/models/afos/voices/alto.wav")
    assert k1 != c.key("Hello.", "/models/afos/voices/coordinator.wav", tag="other-engine")
    assert c.get("coordinator", k1) is None
    c.put("coordinator", k1, b"RIFFfake")
    assert c.get("coordinator", k1) == b"RIFFfake" and os.path.exists(os.path.join(tmp_path, "voice-cache", "coordinator", k1 + ".wav"))


def test_the_public_afos_ships_no_voices(tmp_path):
    # UN-100 (private voices never ship), Q-1327-4: no voice map, no choices, no worker line of its own; a persona speaks in
    # the public fallback voice only where an installation runs a worker (Nelson, S5)
    assert voices.default_refs() == {} and voices.choices() == {} and voices.worker_command() == ""
    assert voices.refs(str(tmp_path)) == {}
    assert voices.fallback_ref(str(tmp_path)) == voices.default_fallback() == voices.FALLBACK_REF == voices.PUBLIC_FALLBACK_REF
    assert voices.PUBLIC_FALLBACK_REF == "/models/afos/voices/nelson.wav"
    assert server.resolve_voice_cmd("auto", live=True) == "", "the live shell starts no worker without one named"
    assert voices.JOB == "afos-voice" and voices.RESOURCE == "gpu:z8-1" and voices.NEED == 8700


def test_an_installations_overlay_brings_its_voices(tmp_path):
    # aos/overlay.py "voices": the worker line "auto" means, the map, the fallback voice and the switchable voices
    overlay.use({"voices": {"command": LINE, "refs": {"coder": "/models/afos/voices/coder.wav"},
                            "fallback_ref": "/models/afos/voices/robot.wav", "choices": CHOICES}})
    assert voices.worker_command() == LINE and server.resolve_voice_cmd("auto", live=True) == LINE
    assert voices.default_refs() == {"coder": "/models/afos/voices/coder.wav"}
    assert voices.refs(str(tmp_path)) == {"coder": "/models/afos/voices/coder.wav", "designer": "/models/afos/voices/alto.wav"}
    assert voices.fallback_ref(str(tmp_path)) == "/models/afos/voices/robot.wav"
    assert [c[0] for c in voices.choices()["designer"]] == ["alto", "soprano"]
    overlay.use({"voices": "broken"})   # not a dict: the public defaults
    assert voices.default_refs() == {} and voices.worker_command() == "" and voices.fallback_ref(str(tmp_path)) == voices.FALLBACK_REF


def test_the_voice_map_is_one_place_and_the_state_dir_can_override_it(tmp_path, voice_map):
    refs = voices.refs(str(tmp_path))
    assert refs == dict(REFS, designer="/models/afos/voices/alto.wav"), "the map, the designer's default pick added"
    (tmp_path / "voices.json").write_text(json.dumps({"refs": {"legal": "/models/afos/voices/other.wav", "companion": None,
                                                               "guest": "/models/afos/voices/guest.wav", "coder": "  "}}))
    over = voices.refs(str(tmp_path))
    assert over["legal"] == "/models/afos/voices/other.wav" and "companion" not in over and over["coordinator"] == refs["coordinator"]
    assert over["guest"] == "/models/afos/voices/guest.wav", "a path adds a persona the map lacks"
    assert over["coder"] == refs["coder"], "a blank path changes nothing"
    (tmp_path / "voices.json").write_text("not json")
    assert voices.refs(str(tmp_path)) == refs


def test_the_fallback_voice_is_a_setting_a_path_or_none(tmp_path):
    # the DEV 2026-12-05 (UN-100): one fallback voice for a persona without her own; the public one is Nelson
    assert voices.fallback_ref(str(tmp_path)) == "/models/afos/voices/nelson.wav"
    (tmp_path / "voices.json").write_text(json.dumps({"fallback_ref": "/models/afos/voices/robot.wav"}))
    assert voices.fallback_ref(str(tmp_path)) == "/models/afos/voices/robot.wav"
    (tmp_path / "voices.json").write_text(json.dumps({"fallback_ref": None}))
    assert voices.fallback_ref(str(tmp_path)) is None


def test_a_persona_can_switch_to_her_alternative_voice_and_the_choice_is_remembered(tmp_path, voice_map):
    # UN-125 (Q-LINDA-SWITCH): a persona with several voices switches among them; the first stays the default
    assert [c[0] for c in voices.choices()["designer"]] == ["alto", "soprano"]
    assert voices.refs(str(tmp_path))["designer"] == "/models/afos/voices/alto.wav"
    v, _ = make(tmp_path)
    assert v.set_voice("designer", "soprano") == (200, {"ok": True, "persona": "designer", "voice": "soprano"})
    assert voices.refs(v.state_dir)["designer"] == "/models/afos/voices/soprano.wav"
    assert json.loads((tmp_path / "state" / "voices.json").read_text())["voice"] == {"designer": "soprano"}
    again, _ = make(tmp_path)   # a restart reads the same state
    assert voices.refs(again.state_dir)["designer"] == "/models/afos/voices/soprano.wav"
    assert v.set_voice("designer", "shout")[0] == 400 and v.set_voice("coordinator", "soprano")[0] == 400
    assert v.set_voice(None, "soprano")[0] == 400
    assert v.set_voice("designer", "alto")[0] == 200
    assert voices.refs(v.state_dir)["designer"] == "/models/afos/voices/alto.wav"
    assert v.set_fallback("browser")[0] == 200 and json.loads((tmp_path / "state" / "voices.json").read_text())["voice"] == {"designer": "alto"}


def test_without_choices_no_persona_can_switch(tmp_path):
    v, _ = make(tmp_path)
    assert v.set_voice("designer", "soprano") == (400, {"ok": False, "error": "this persona has no voices to choose from"})
    assert all("voices" not in p for p in v.status()["personas"].values())


def test_an_alternative_voices_renders_have_their_own_cache_folder(tmp_path, voice_map):
    # 2026-12-05: a consent withdrawal deletes one voice's material within 14 days — so an alternative voice's lines never mix
    # with the default voice's
    v, log = make(tmp_path)
    v.start()
    assert wait_for(lambda: v.state == "ready")
    assert v.speak("designer", "In alto.")[0] == 200
    v.set_voice("designer", "soprano")
    assert v.speak("designer", "In soprano.")[0] == 200
    assert [r["voice_ref"] for r in requests_in(log) if r.get("text") == "In soprano."] == ["/models/afos/voices/soprano.wav"]
    cache = tmp_path / "state" / "voice-cache"
    alt = {p.name for p in (cache / "designer@soprano").iterdir()}
    first = {p.name for p in (cache / "designer").iterdir()}
    assert v.cache.key("In soprano.", "/models/afos/voices/soprano.wav") + ".wav" in alt
    assert v.cache.key("In alto.", "/models/afos/voices/alto.wav") + ".wav" in first and not (alt & first)
    v.stop()


def test_status_lists_a_personas_voice_choices_and_the_one_on(tmp_path, voice_map):
    v, _ = make(tmp_path)
    s = v.status()["personas"]
    assert s["designer"]["voices"] == [{"id": "alto", "label": "Alto"}, {"id": "soprano", "label": "Soprano"}]
    assert s["designer"]["voice"] == "alto"
    assert "voices" not in s["coordinator"] and "voice" not in s["coordinator"]
    v.set_voice("designer", "soprano")
    assert v.status()["personas"]["designer"]["voice"] == "soprano"


# ---- the worker through the manager ----
def test_speak_renders_sentence_by_sentence_in_the_personas_voice_and_caches(tmp_path, voice_map):
    v, log = make(tmp_path)
    v.start()
    assert wait_for(lambda: v.state == "ready"), v.status()
    assert wait_for(lambda: all(v.status()["personas"][k]["line_cached"] for k in ("coordinator", "designer")), 10), "the fixed lines first"
    code, body, ctype = v.speak("designer", "Hello there. Second one!")
    assert (code, ctype) == (200, "audio/wav"), body
    reqs = [r for r in requests_in(log) if r["op"] == "render" and r["text"] in ("Hello there.", "Second one!")]
    assert [r["text"] for r in reqs] == ["Hello there.", "Second one!"]
    assert all(r["voice_ref"] == "/models/afos/voices/alto.wav" and r["inline"] is True and r["seed"] == voices.SETTINGS["seed"] for r in reqs)
    n, rate, _, _ = frames(body)
    expect = (0.05 + 0.01 * len("Hello there.")) + voices.GAP_S + (0.05 + 0.01 * len("Second one!"))
    print(f"{n / rate:.3f} s of audio, expected {expect:.3f}")
    assert abs(n / rate - expect) < 0.01
    before = len(requests_in(log))
    assert v.speak("designer", "Hello there. Second one!")[:1] == (200,)
    assert len(requests_in(log)) == before, "the second ask came from the cache"
    v.stop()
    assert requests_in(log)[-1] == {"op": "quit"} and wait_for(lambda: not v.worker_alive())


NEW = LINES + [("guest", "Guest", "A guest persona with no voice of her own.")]   # a persona key without a DEFAULT_REFS entry


def test_a_persona_without_its_own_voice_speaks_in_the_fallback_voice(tmp_path):
    v, log = make(tmp_path, lines=NEW)
    v.start()
    assert wait_for(lambda: v.state == "ready")
    code, body, ctype = v.speak("guest", "Anything.")
    assert (code, ctype) == (200, "audio/wav"), body
    assert [r["voice_ref"] for r in requests_in(log) if r.get("text") == "Anything."] == [voices.FALLBACK_REF]
    v.stop()


def test_without_a_fallback_voice_a_persona_without_a_voice_is_a_note_not_a_tin_can(tmp_path):
    (tmp_path / "state").mkdir()
    (tmp_path / "state" / "voices.json").write_text(json.dumps({"fallback_ref": None}))
    v, _ = make(tmp_path, lines=NEW)
    v.start()
    assert wait_for(lambda: v.state == "ready")
    code, body, ctype = v.speak("guest", "Anything.")
    assert code == 503 and ctype == "application/json"
    assert body == {"why": "Guest has no voice yet", "state": "none", "fallback": "silent"}
    assert v.status()["personas"]["guest"]["state"] == "none"
    assert v.speak("nobody", "x")[0] == 404
    v.stop()


def test_a_failed_sentence_is_a_note_and_the_worker_lives_on(tmp_path):
    v, _ = make(tmp_path)
    v.start()
    assert wait_for(lambda: v.state == "ready")
    code, body, _ = v.speak("coordinator", "boom")
    assert code == 503 and "Coordinator's voice failed" in body["why"] and "engine exploded" in body["why"], body
    assert v.worker_alive() and v.state == "ready"
    assert v.speak("coordinator", "And again.")[0] == 200
    v.stop()


def test_while_the_worker_loads_the_note_says_so_and_names_the_queue(tmp_path):
    v, _ = make(tmp_path, command=fake_cmd(FAKE_TTS_DELAY=3, FAKE_TTS_STDERR="'lease-run: queued #2 for gpu:z8-1 (job afos-voice; waiting)'"))
    v.start()
    assert v.state == "starting"
    assert wait_for(lambda: v.status()["worker"]["phase"] == "queued #2", 5), v.status()
    code, body, _ = v.speak("designer", "Hello.")
    assert code == 503 and body["why"] == "Iris's voice is waiting for the Z8 card (queue #2) — try again in a moment", body
    assert body["state"] == "loading"
    assert wait_for(lambda: v.state == "ready", 10)
    v.stop()


def test_a_plain_load_is_loading_on_the_z8(tmp_path):
    v, _ = make(tmp_path, command=fake_cmd(FAKE_TTS_DELAY=2))
    v.start()
    code, body, _ = v.speak("designer", "Hello.")
    assert (code, body["why"]) == (503, "Iris's voice is loading on the Z8 — try again in a moment"), body
    v.stop()


def test_fixed_lines_are_rendered_once_ready_and_play_while_the_voices_are_away(tmp_path, voice_map):
    lease = {"raw": HELD}
    (tmp_path / "state").mkdir()
    (tmp_path / "state" / "voices.json").write_text(json.dumps({"fallback_ref": None}))   # the guest: no voice at all
    v, log = make(tmp_path, leases=lambda: lease["raw"], lines=NEW)
    v.start()
    assert wait_for(lambda: v.state == "ready")
    assert wait_for(lambda: all(p["line_cached"] for k, p in v.status()["personas"].items() if k in ("coordinator", "designer", "legal")), 10), v.status()
    st = v.status()
    assert st["personas"]["guest"] == {"name": "Guest", "state": "none", "why": "Guest has no voice yet", "line_cached": False}
    assert st["personas"]["coordinator"]["state"] == "ready" and st["worker"]["state"] == "ready"
    texts = [r["text"] for r in requests_in(log) if r["op"] == "render"]
    assert "Coordinator here." in texts and "I run the projects." in texts and "I make things look right." in texts
    assert "Legal advisor here, for your questions." in texts
    assert not any("guest persona" in t for t in texts), "no voice, nothing rendered"
    # another job waits for the card: the worker steps aside (its quit frees the lease) and the status names who
    lease["raw"] = CONTESTED
    v.tick()
    assert v.state == "away" and wait_for(lambda: not v.worker_alive()), v.status()
    assert requests_in(log)[-1] == {"op": "quit"}
    assert v.status()["worker"]["why"] == "voices are away: lab (lab-overnight) is waiting for the Z8 card"
    code, body, ctype = v.speak("coordinator", "Coordinator here. I run the projects.")   # the fixed line: from the cache, at once
    assert (code, ctype) == (200, "audio/wav")
    code, body, _ = v.speak("coordinator", "Something new.")
    assert code == 503 and body == {"why": "voices are away: lab (lab-overnight) is waiting for the Z8 card", "state": "away", "fallback": "silent"}
    lease["raw"] = TAKEN
    v.tick()
    assert v.state == "away" and v.status()["worker"]["why"] == "voices are away: lab (lab-overnight) is using the Z8 card"
    assert v.status()["personas"]["coordinator"]["state"] == "away"
    # the card has room again and nobody waits: back by itself
    lease["raw"] = FREE
    v.tick()
    assert v.state == "starting" and wait_for(lambda: v.state == "ready"), v.status()
    v.stop()


def test_no_yield_while_only_we_are_queued_or_afd_is_silent(tmp_path):
    ours = dict(FREE, queue=[{"project": "cfg-agent-fleet", "job": "afos-voice", "amount": 8700, "position": 1}])
    lease = {"raw": ours}
    v, _ = make(tmp_path, leases=lambda: lease["raw"])
    v.start()
    assert wait_for(lambda: v.state == "ready")
    v.tick()
    assert v.state == "ready", "our own queue entry is not another job"
    lease["raw"] = None
    v.tick()
    assert v.state == "ready", "AFD silent: nothing is known, the voices stay"
    lease["raw"] = CONTESTED
    v.tick()
    assert v.state == "away"
    lease["raw"] = None
    v.tick()
    assert v.state == "away" and "AFD" in v.status()["worker"]["why"], "away and AFD silent: wait for an answer"
    v.stop()


def test_a_crash_restarts_with_a_doubling_backoff(tmp_path):
    clock = {"t": 1000.0}
    v, log = make(tmp_path, now=lambda: clock["t"])
    v.start()
    assert wait_for(lambda: v.state == "ready")
    code, body, _ = v.speak("coordinator", "crash")
    assert code == 503 and "Coordinator's voice failed" in body["why"], body
    assert wait_for(lambda: not v.worker_alive())
    v.tick()
    st = v.status()["worker"]
    assert v.state == "error" and st["retry_in"] == 30 and "the card went away" in st["why"], st
    v.tick()
    assert v.state == "error", "not before the backoff ran out"
    clock["t"] += 31
    v.tick()
    assert v.state == "starting" and wait_for(lambda: v.state == "ready")
    assert v.status()["worker"]["retry_in"] is None
    # a worker that cannot load: error with its own words, the wait doubles each time, capped at ten minutes
    v.command = fake_cmd(FAKE_TTS_FAIL_LOAD=1)
    v.speak("coordinator", "crash")
    wait_for(lambda: not v.worker_alive())
    waits = []
    for _ in range(7):
        v.tick()
        assert v.state == "error"
        waits.append(v.status()["worker"]["retry_in"])
        clock["t"] += waits[-1] + 1
        v.tick()
        wait_for(lambda: v.state == "error", 5)
    print("retry_in after each failure:", waits)
    assert waits == [30, 60, 120, 240, 480, 600, 600], waits
    assert "fake load failure" in v.status()["worker"]["why"]
    v.stop()


def test_the_fallback_is_a_saved_setting_silent_by_default(tmp_path):
    v, _ = make(tmp_path, command="")
    assert v.status()["fallback"] == "silent"
    assert v.set_fallback("browser") == (200, {"ok": True, "fallback": "browser"})
    assert json.load(open(tmp_path / "state" / "voices.json"))["fallback"] == "browser"
    assert voices.Voices(str(tmp_path / "state"), "", lambda: LINES, lambda: None).status()["fallback"] == "browser"
    assert v.set_fallback("loud")[0] == 400 and v.set_fallback(None)[0] == 400
    code, body, _ = v.speak("legal", "x")
    assert code == 503 and body["fallback"] == "browser"
    assert v.set_fallback("silent")[0] == 200


def test_without_a_command_the_voices_are_off(tmp_path):
    v, _ = make(tmp_path, command="")
    v.start()
    assert v.state == "off" and not v.worker_alive()
    code, body, _ = v.speak("coordinator", "Hi.")
    assert code == 503 and body["why"] == "cloned voices are off on this copy" and body["state"] == "off"
    assert v.status()["personas"]["coordinator"]["state"] == "off"
    v.tick()
    assert v.state == "off"


# ---- the server ----
def serve(tmp_path, names=None):
    """A throwaway server on port 0 whose voices are the fake worker (its requests in tmp/worker.log); names: the user's
    persona names (state/persona-names.json). Returns {"base", "app", "log", "tmp", "httpd"}; the caller stops it."""
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    state = tmp_path / "state"
    state.mkdir()
    if names:
        (state / "persona-names.json").write_text(json.dumps(names))
    log = tmp_path / "worker.log"
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0, model_url="http://127.0.0.1:9",
                        brain="openai", voice_cmd=fake_cmd(FAKE_TTS_LOG=str(log)))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": app, "log": log, "tmp": tmp_path, "httpd": httpd}


@pytest.fixture
def live(tmp_path, voice_map):
    s = serve(tmp_path, {"designer": "Iris"})
    yield s
    s["app"].voices.stop()
    s["httpd"].shutdown()


def _get(url):
    try:
        with urllib.request.urlopen(url, timeout=30) as r:
            return r.status, r.headers.get("Content-Type"), r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Content-Type"), e.read()


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_the_page_gets_wav_for_a_persona_and_a_note_when_it_cannot(live):
    base, app = live["base"], live["app"]
    assert wait_for(lambda: app.voices.state == "ready"), app.voices.status()
    code, ctype, body = _get(base + "/api/voice/coordinator?text=" + urllib.request.quote("Hello from the page."))
    assert (code, ctype) == (200, "audio/wav") and body[:4] == b"RIFF"
    code, ctype, body = _get(base + "/api/voice/persona:designer")   # no text: her fixed line, as the strip speaks it
    assert (code, ctype) == (200, "audio/wav")
    assert wait_for(lambda: any(r.get("text", "").startswith("Writing, music, UX and design") for r in requests_in(live["log"])))
    assert _get(base + "/api/voice/legal")[:2] == (200, "audio/wav"), "the legal advisor speaks in its own voice (UN-100)"
    assert any(r.get("voice_ref") == REFS["legal"] for r in requests_in(live["log"]))
    with open(os.path.join(app.voices.state_dir, "voices.json"), "w") as fh:   # the advisor without a voice and no fallback voice
        json.dump({"refs": {"legal": None}, "fallback_ref": None}, fh)
    code, ctype, body = _get(base + "/api/voice/legal")
    assert code == 503 and json.loads(body) == {"why": "Legal advisor has no voice yet", "state": "none", "fallback": "silent"}
    assert _get(base + "/api/voice/nobody")[0] == 404
    assert _get(base + "/api/voice/coordinator?text=" + "x" * 1300)[0] == 413


def test_status_and_the_fallback_setting_over_http(live):
    base, app = live["base"], live["app"]
    assert wait_for(lambda: app.voices.state == "ready")
    code, _, body = _get(base + "/api/voice/status")
    st = json.loads(body)
    print(json.dumps(st, indent=1))
    assert code == 200 and st["fallback"] == "silent" and st["worker"]["state"] == "ready" and st["worker"]["load_s"] == 0.1
    assert st["personas"]["designer"]["name"] == "Iris" and st["personas"]["designer"]["state"] == "ready"
    assert st["personas"]["legal"]["state"] == "ready" and st["personas"]["companion"]["state"] == "ready"
    assert set(st["personas"]) == {t["key"] for t in server.TEAM}
    # voices are named by persona name only — the designer's picks read "Alto" / "Soprano" (Q-LINDA-SWITCH) — never by reference
    assert "/models/" not in json.dumps(st) and ".wav" not in json.dumps(st) and "counsel" not in json.dumps(st)
    assert _post(base + "/api/voice/settings", {"fallback": "browser"}) == (200, {"ok": True, "fallback": "browser"})
    assert json.loads(_get(base + "/api/voice/status")[2])["fallback"] == "browser"
    assert _post(base + "/api/voice/settings", {"fallback": "shout"})[0] == 400
    with open(os.path.join(app.voices.state_dir, "voices.json")) as fh:
        cur = json.load(fh)
    with open(os.path.join(app.voices.state_dir, "voices.json"), "w") as fh:   # the advisor without a voice and no fallback voice
        json.dump(dict(cur, refs={"legal": None}, fallback_ref=None), fh)
    code, _, body = _get(base + "/api/voice/legal")
    assert code == 503 and json.loads(body)["fallback"] == "browser"


def test_a_personas_voice_is_switched_over_http(live):
    base, app = live["base"], live["app"]
    assert _post(base + "/api/voice/settings", {"persona": "designer", "voice": "soprano"}) == (
        200, {"ok": True, "persona": "designer", "voice": "soprano"})
    st = json.loads(_get(base + "/api/voice/status")[2])["personas"]["designer"]
    assert st["voice"] == "soprano" and [v["label"] for v in st["voices"]] == ["Alto", "Soprano"]
    assert _post(base + "/api/voice/settings", {"persona": "designer", "voice": "shout"})[0] == 400
    assert _post(base + "/api/voice/settings", {"persona": "legal", "voice": "soprano"})[0] == 400
    assert app.voices.fallback() == "silent", "a voice pick leaves the fallback setting alone"


def test_a_copy_without_a_voice_command_has_them_off(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, model_url="http://127.0.0.1:9", brain="openai")
    assert cfg.voice_cmd == "auto"
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    try:
        assert app.voices.state == "off"
        code, _, body = _get(f"http://127.0.0.1:{httpd.server_address[1]}/api/voice/coordinator")
        assert code == 503 and json.loads(body)["state"] == "off"
    finally:
        httpd.shutdown()


def test_the_command_setting_comes_from_the_environment(monkeypatch):
    monkeypatch.delenv("AOS_VOICE_CMD", raising=False)
    assert server.config_from_args(["--port", "8441"]).voice_cmd == "auto"
    monkeypatch.setenv("AOS_VOICE_CMD", "python3 fake.py")
    assert server.config_from_args(["--port", "8441"]).voice_cmd == "python3 fake.py"
    assert server.config_from_args(["--port", "8441", "--voice-cmd", "off"]).voice_cmd == "off"
    assert server.resolve_voice_cmd("auto", live=True) == "", "the public AFOS names no worker line"
    overlay.use({"voices": {"command": LINE}})   # an installation's overlay names one: "auto" is that line, on the live shell only
    assert server.resolve_voice_cmd("auto", live=True) == LINE
    assert server.resolve_voice_cmd("auto", live=False) == ""
    assert server.resolve_voice_cmd("off", live=True) == "" and server.resolve_voice_cmd("", live=True) == ""
    assert server.resolve_voice_cmd("python3 fake.py", live=False) == "python3 fake.py"


def test_voice_command_resolution_on_the_voice_host_itself():
    """CFG-1302 S1: AFOS on the Z8 reaches the speech worker's socket locally — the ssh hop in a worker line that targets this
    very machine is taken off and the remote command runs here through a local shell (so ~ and $HOME still expand)."""
    overlay.use({"voices": {"command": LINE}})   # the installation's worker line ("auto")
    shared = "ssh -T z8 'exec socat - UNIX-CONNECT:/home/user/speech/run/speech.sock'"
    assert voices.localize(shared, "z8") == "bash -c 'exec socat - UNIX-CONNECT:/home/user/speech/run/speech.sock'"
    assert voices.localize(shared, "wsl") == shared, "another host's line is left alone"
    assert voices.localize(shared, None) == shared and voices.localize("", "z8") == ""
    own = voices.localize(LINE, "z8")
    assert own.startswith("bash -c ") and "ssh" not in shlex.split(own)[2].split()[0] and "lease-run.sh --resource gpu:z8-1=8700" in own
    assert shlex.split(own)[:2] == ["bash", "-c"] and shlex.split(own)[2].startswith("bash ~/fleet/setup/scripts/lease-run.sh"), "the remote command, verbatim, under a local shell"
    assert voices.localize("ssh -o BatchMode=yes -i ~/.ssh/k user@z8 'exec socat - UNIX-CONNECT:/x'", "z8") == "bash -c 'exec socat - UNIX-CONNECT:/x'", "user@host and options are understood"
    assert voices.localize("ssh z8", "z8") == "ssh z8", "an ssh with no remote command stays what it is"
    assert voices.localize("python3 fake.py", "z8") == "python3 fake.py"
    # the server's resolution: the same on WSL as before; on the Z8 (machines.json this == the voice host) the local form
    assert server.resolve_voice_cmd("auto", live=True) == LINE
    assert server.resolve_voice_cmd("auto", live=True, local_host="z8") == voices.localize(LINE, "z8")
    assert server.resolve_voice_cmd(shared, live=True, local_host="z8") == voices.localize(shared, "z8")
    assert server.resolve_voice_cmd(shared, live=True, local_host=None) == shared
    assert server.resolve_voice_cmd("auto", live=False, local_host="z8") == "" and server.resolve_voice_cmd("off", live=True, local_host="z8") == ""
    assert server.voice_local_host(server.Config(fleet_root="/f", home="/h", state_dir="/s", voice_host="z8"), SimpleNamespace(this="z8")) == "z8"
    assert server.voice_local_host(server.Config(fleet_root="/f", home="/h", state_dir="/s", voice_host="z8"), SimpleNamespace(this="wsl")) is None
    assert server.voice_local_host(server.Config(fleet_root="/f", home="/h", state_dir="/s", voice_host="z8"), SimpleNamespace(this=None)) is None, "no machines config: the hop as before"


def test_state_voices_json_worker_overrides_auto(tmp_path):
    # the DEV 2026-12-05 (via infrastructure, "Share voice, Q8_0 now"): one shared speech worker on Z8 card 0 for the voice
    # assistant and the personas; AFOS's own card-1 worker stops so the LLM gets card 1. The live shell is switched by its state,
    # without a restart flag: voices.json "worker" = "off" or the shared worker's command replaces "auto"; a flag/env still wins.
    st = tmp_path / "state"
    st.mkdir()
    assert voices.worker_override(str(st)) is None, "no file: auto stays auto"
    (st / "voices.json").write_text(json.dumps({"fallback": "silent", "worker": "off"}))
    assert voices.worker_override(str(st)) == "off"
    assert server.resolve_voice_cmd(voices.worker_override(str(st)), live=True) == ""
    (st / "voices.json").write_text(json.dumps({"worker": "ssh z8 shared-tts-client"}))
    assert server.resolve_voice_cmd(voices.worker_override(str(st)), live=True) == "ssh z8 shared-tts-client"
    (st / "voices.json").write_text(json.dumps({"worker": 3}))
    assert voices.worker_override(str(st)) is None, "a non-string is ignored"


def test_state_voices_json_resource_turns_the_card_1_yield_off(tmp_path):
    # With a shared speech worker (card 0, its own project holds the lease) AFOS is a client: it must not step aside when a job
    # queues for card 1 — that card is the LLM's now. voices.json "resource": "" = no yield; absent = the default card 1.
    st = tmp_path / "state"
    st.mkdir()
    assert voices.resource_override(str(st), "gpu:z8-1") == "gpu:z8-1"
    (st / "voices.json").write_text(json.dumps({"worker": "ssh z8 client", "resource": ""}))
    assert voices.resource_override(str(st), "gpu:z8-1") == ""
    (st / "voices.json").write_text(json.dumps({"resource": "gpu:z8-0"}))
    assert voices.resource_override(str(st), "gpu:z8-1") == "gpu:z8-0"


def test_the_live_wiring_reads_card_1s_leases_from_homes_afd_env(tmp_path, monkeypatch):
    """The yield check asks AFD for gpu:z8-1 (not the WSL card) with the token from HOME's .afd-env (CFG-1284's path)."""
    import http.server
    seen = []

    class AFD(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            seen.append((self.path, self.headers.get("Authorization")))
            body = json.dumps(FREE).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)

    afd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), AFD)
    threading.Thread(target=afd.serve_forever, daemon=True).start()
    (tmp_path / ".afd-env").write_text(f"AFD_URL=http://127.0.0.1:{afd.server_address[1]}\nAFD_TOKEN=fixture-token\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, model_url="http://127.0.0.1:9", brain="openai")
    app = server.App(cfg)
    try:
        assert app.voices.leases() == FREE
        assert seen == [("/api/resources/gpu%3Az8-1", "Bearer fixture-token")], seen
    finally:
        afd.shutdown()
