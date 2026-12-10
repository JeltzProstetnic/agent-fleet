import os

import pytest

from aos import voice

FIXTURE = os.path.join(os.path.dirname(__file__), "fixtures", "people-bigger.wav")   # Windows SAPI, "Please make the people area bigger."


class FakeModel:
    def __init__(self):
        self.calls = []

    def transcribe(self, path, **kw):
        self.calls.append((path, kw, os.path.getsize(path)))
        segs = [type("S", (), {"text": " Show me "})(), type("S", (), {"text": "the people. "})()]
        return iter(segs), type("I", (), {"language": "en"})()


def test_transcribe_joins_segments_detects_language_and_keeps_no_recording(tmp_path):
    m = FakeModel()
    t = voice.Transcriber(factory=lambda: m, tmpdir=str(tmp_path), decoder=lambda p: p)   # the fake reads the file itself
    assert t.transcribe(b"RIFF1234", "audio/webm;codecs=opus") == {"text": "Show me the people.", "language": "en"}
    path, kw, size = m.calls[0]
    assert path.endswith(".webm") and size == 8
    assert kw["vad_filter"] is True and kw.get("language") is None          # English or German, the model decides
    assert list(tmp_path.iterdir()) == []


def test_the_model_is_loaded_once():
    loads = []
    t = voice.Transcriber(factory=lambda: loads.append(1) or FakeModel(), decoder=lambda p: p)
    t.transcribe(b"x", "audio/wav")
    t.transcribe(b"x", "audio/wav")
    assert len(loads) == 1


def test_audio_types_only():
    assert voice.suffix("audio/webm;codecs=opus") == ".webm"
    assert voice.suffix("audio/ogg") == ".ogg" and voice.suffix("audio/wav") == ".wav"
    assert voice.suffix("audio/mp4") == ".m4a" and voice.suffix("audio/mpeg") == ".mp3"
    assert voice.suffix("text/plain") is None and voice.suffix("") is None


def test_a_missing_model_is_an_answer_not_a_crash():
    def boom():
        raise RuntimeError("no model here")
    r = voice.Transcriber(factory=boom, decoder=lambda p: p).transcribe(b"x", "audio/wav")
    assert r["text"] == "" and "no model here" in r["error"]


def test_ffmpeg_decodes_to_16k_mono_float_without_pyav():
    a = voice.decode(FIXTURE)
    print(f"decoded {a.size} samples = {a.size / 16000:.2f} s, peak {abs(a).max():.3f}, dtype {a.dtype}")
    assert a.dtype.name == "float32" and 1.5 < a.size / 16000 < 6 and 0.05 < abs(a).max() <= 1.0


def test_an_undecodable_recording_is_an_answer(tmp_path):
    r = voice.Transcriber(factory=FakeModel, tmpdir=str(tmp_path)).transcribe(b"not audio at all", "audio/webm")
    assert r["text"] == "" and "error" in r and list(tmp_path.iterdir()) == []


@pytest.mark.skipif(not voice.model_cached(), reason="faster-whisper 'small' is not in the local cache")
def test_the_real_local_model_hears_a_spoken_sentence():
    with open(FIXTURE, "rb") as fh:
        r = voice.Transcriber().transcribe(fh.read(), "audio/wav")
    print("heard:", r)
    assert r["language"] == "en"
    assert {"people", "area", "bigger"} <= set(r["text"].lower().replace(".", "").split())


def test_a_trigger_word_is_a_persona_name_at_the_start():
    names = ["Hans", "Companion", "Legal advisor"]                      # a renamed Coordinator, two default names
    assert voice.trigger("Hans, make the people area bigger.", names) == ("Hans", "make the people area bigger.")
    assert voice.trigger("Hey Companion what's next?", names) == ("Companion", "what's next?")
    assert voice.trigger("hallo hans: zeig mir die Woche", names) == ("Hans", "zeig mir die Woche")
    assert voice.trigger("Legal advisor, what does the contract say", names) == ("Legal advisor", "what does the contract say")
    assert voice.trigger("make it bigger", names) is None
    assert voice.trigger("Hansens idea was good", names) is None
    assert voice.trigger("Hans.", names) is None                       # a name alone is no message
    assert voice.trigger("", names) is None
