"""Single voice messages to the model (UN-042): the browser records, this transcribes locally with faster-whisper.

The multilingual 'small' model on the CPU (int8): English or German, detected per message; nothing leaves the PC and
no recording is kept. CPU on purpose — no GPU lease to wait for, and CTranslate2's CUDA build does not match this
box's CUDA 13 (wsl-known-issues).
"""
import glob
import os
import subprocess
import tempfile
import threading

MODEL = "small"
TYPES = {"audio/webm": ".webm", "audio/ogg": ".ogg", "audio/wav": ".wav", "audio/x-wav": ".wav", "audio/wave": ".wav",
         "audio/mp4": ".m4a", "audio/mpeg": ".mp3"}


def suffix(ctype):
    return TYPES.get((ctype or "").split(";")[0].strip().lower())


def model_cached(name=MODEL):
    hub = os.path.join(os.environ.get("HF_HOME", os.path.expanduser("~/.cache/huggingface")), "hub")
    return bool(glob.glob(os.path.join(hub, f"models--Systran--faster-whisper-{name}", "snapshots", "*", "model.bin")))


def _load():
    from faster_whisper import WhisperModel
    return WhisperModel(MODEL, device="cpu", compute_type="int8", cpu_threads=4, local_files_only=True)


def decode(path):
    """16 kHz mono float32 via ffmpeg. faster-whisper's own decoder (PyAV) breaks on PyAV 19: it passes
    `metadata_errors`, which av.open no longer takes (measured 2026-12-03, faster-whisper 1.2.1 / av 19.0.2)."""
    import numpy as np
    r = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", path, "-f", "s16le", "-ac", "1", "-ar", "16000", "-"],
                       capture_output=True, timeout=60)
    if r.returncode or not r.stdout:
        raise ValueError("the recording could not be decoded: " + (r.stderr.decode(errors="replace").strip()[-160:] or "no audio"))
    return np.frombuffer(r.stdout, dtype=np.int16).astype(np.float32) / 32768.0


class Transcriber:
    def __init__(self, factory=_load, tmpdir=None, decoder=decode):
        self.factory, self.tmpdir, self.decoder = factory, tmpdir, decoder
        self._model, self._lock = None, threading.Lock()

    def transcribe(self, data, ctype):
        fd, path = tempfile.mkstemp(suffix=suffix(ctype) or ".bin", dir=self.tmpdir)
        try:
            with os.fdopen(fd, "wb") as fh:
                fh.write(data)
            audio = self.decoder(path)
            with self._lock:   # one message at a time; the model is loaded on first use and kept
                if self._model is None:
                    self._model = self.factory()
                segs, info = self._model.transcribe(audio, vad_filter=True, beam_size=5, language=None)
                text = " ".join(s.text.strip() for s in segs).strip()
            return {"text": text, "language": getattr(info, "language", "")}
        except Exception as e:   # a missing model or an undecodable recording is an answer for the user, not a crash
            return {"text": "", "error": f"speech recognition is not available: {e}"}
        finally:
            if os.path.exists(path):
                os.remove(path)


GREETINGS = r"(?:hey|hi|ok|okay|hallo|servus|hello)[\s,]+"


def trigger(text, names):
    """(persona, the rest) when a transcript starts with a persona's name — Listen mode's trigger word (UN-042); else None."""
    import re
    t = (text or "").strip()
    for name in sorted(names, key=len, reverse=True):
        m = re.match(rf"^(?:{GREETINGS})?{re.escape(name)}(?![\w'])[\s,.:;!?-]*(.*)$", t, re.IGNORECASE | re.DOTALL)
        if m and m.group(1).strip():
            return name, m.group(1).strip()
    return None
