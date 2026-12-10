#!/usr/bin/env python3
"""A stand-in for the voice engine's tts_worker.py (CFG-1238): speaks its JSON-lines protocol, never loads a model, never touches
a GPU. First line out {"ready": true, "load_s"} (or {"ready": false, "error"} with FAKE_TTS_FAIL_LOAD); a render answers a
tiny valid WAV (22,050 Hz mono 16-bit, 0.05 s + 0.01 s per character, so joined lengths can be checked) as "wav_b64";
"boom" is a failed sentence (the worker lives on), "crash" ends the process like a dying worker; {"op": "quit"} or EOF ends
it cleanly. FAKE_TTS_DELAY: seconds before ready. FAKE_TTS_STDERR: a line printed to stderr before ready (lease-run's
"queued #2 for …" in the tests). FAKE_TTS_LOG: every request appended as a JSON line. FAKE_TTS_CHECK_REF: a voice_ref that
is no file answers FileNotFoundError, as the real worker does."""
import base64
import io
import json
import math
import os
import struct
import sys
import time
import wave

RATE = 22050


def wav_bytes(seconds, freq=440.0):
    n = int(RATE * seconds)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * freq * i / RATE))) for i in range(n)))
    return buf.getvalue()


def log(obj):
    if os.environ.get("FAKE_TTS_LOG"):
        with open(os.environ["FAKE_TTS_LOG"], "a", encoding="utf-8") as fh:
            fh.write(json.dumps(obj) + "\n")


def reply(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    if os.environ.get("FAKE_TTS_STDERR"):
        sys.stderr.write(os.environ["FAKE_TTS_STDERR"] + "\n")
        sys.stderr.flush()
    time.sleep(float(os.environ.get("FAKE_TTS_DELAY", "0")))
    if os.environ.get("FAKE_TTS_FAIL_LOAD"):
        reply({"ready": False, "error": "load failed: RuntimeError('fake load failure')"})
        return 1
    reply({"ready": True, "load_s": 0.1})
    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        req = json.loads(raw)
        log(req)
        if req.get("op") == "quit":
            break
        if req.get("op") != "render":
            reply({"id": req.get("id"), "ok": False, "error": f"unknown op {req.get('op')!r}"})
            continue
        text = req.get("text", "")
        if text == "crash":
            sys.stderr.write("Traceback: the card went away\n")
            sys.stderr.flush()
            os._exit(3)
        if text == "boom":
            reply({"id": req.get("id"), "ok": False, "error": "RuntimeError('engine exploded')"})
            continue
        if os.environ.get("FAKE_TTS_CHECK_REF") and not os.path.exists(req.get("voice_ref") or ""):
            reply({"id": req.get("id"), "ok": False, "error": f"FileNotFoundError({req.get('voice_ref')!r})"})
            continue
        seconds = (0.05 + 0.01 * len(text)) * float(os.environ.get("FAKE_TTS_STRETCH", "1"))   # STRETCH: longer lines for a browser check
        reply({"id": req.get("id"), "ok": True, "synth_s": 0.01, "audio_s": round(seconds, 3),
               "wav_b64": base64.b64encode(wav_bytes(seconds)).decode()})
    return 0


if __name__ == "__main__":
    sys.exit(main())
