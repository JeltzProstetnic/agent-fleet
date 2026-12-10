"""The personas' cloned voices (CFG-1238, UN-100): every line a persona speaks is rendered in her own voice by the voice
assistant's IndexTTS-2 worker (tts_worker.py, JSON lines) running on the Z8 under an AFD lease on card 1 — never a browser voice, unless
the user chose that fallback (Q-1238-FALLBACK: silence and a note by default).

Q-1238-WAIT: the worker is started with the shell and kept loaded; it steps aside when another job waits in AFD's queue for
its card (its quit frees the lease) and comes back by itself once the queue is empty and the card has room; each persona's
fixed line is rendered once the worker is ready and cached on disk, so a click plays at once even while the voices are away;
other text is rendered on demand. A crash restarts it with a backoff (30 s doubling to 10 min).

Rules from the voice assistant: we only ever talk to the child we spawned (the local ssh) and end it with {"op": "quit"} or
by closing its stdin — never a signal to a worker we did not start; nothing is written under the voice assistant's paths; GPU 0 stays untouched (lease-run
pins card 1). Consent: rendered audio goes to the local page only; voices are named by persona only.
"""
import base64
import hashlib
import io
import json
import os
import re
import shlex
import shutil
import subprocess
import threading
import time
import wave
from collections import deque

from aos import overlay
from aos.seeds import load_json, save_json

JOB, RESOURCE, NEED = "afos-voice", "gpu:z8-1", 8700          # the AFD lease: job name, the Z8's card 1, MiB
SETTINGS = {"engine": "indextts2", "seed": 4000, "num_beams": 1, "diffusion_steps": 12}   # as the command below sets them
TAG = json.dumps(SETTINGS, sort_keys=True)                   # part of every cache key: other settings = other renders
GAP_S = 0.15                                                 # silence between two sentences of one line
TEXT_MAX = 1200                                              # characters per request (a long reply is sent in parts)
RENDER_TIMEOUT, QUIT_TIMEOUT = 180, 15                       # s: one sentence; the worker's exit after quit
BACKOFF_MIN, BACKOFF_MAX = 30, 600
FALLBACKS = ("silent", "browser")
# The engine, as the voice assistant runs it, on the Z8 over SSH under the fleet's lease-run (it pins the card itself). The whole line is a
# server setting (Config.voice_cmd / AOS_VOICE_CMD), so tests and test copies run tests/fixtures/fake_tts_worker.py instead.
# The worker's command line and the voice map come from the installation's overlay (aos/overlay.py "voices"): the public
# AFOS ships no voices (UN-100: private voices never ship; Q-1327-4: the browser voice now) and starts no worker by itself.
# "command": the worker line the live shell runs ("auto"); "refs": persona key → reference WAV where the worker runs
# (state/voices.json {"refs": {...}} overrides or adds, a null removes); "fallback_ref": the voice of a persona without her
# own; "choices": persona key → her switchable voices (id, label, reference), the first the default (UN-125, remembered in
# state/voices.json "voice": {persona key: voice id}).
DEFAULT_REFS = {}
# A persona without its own voice speaks in the fallback voice: a legally clean one where a public install has a worker
# (Nelson, S5); state/voices.json "fallback_ref": a path replaces it, null = no fallback (the persona has no voice yet).
PUBLIC_FALLBACK_REF = "/models/afos/voices/nelson.wav"
FALLBACK_REF = PUBLIC_FALLBACK_REF
CHOICES = {}


def _own():
    v = overlay.get("voices", {})
    return v if isinstance(v, dict) else {}


def worker_command():
    """The worker line "auto" means on the live shell: the overlay's, else none (no voices)."""
    c = _own().get("command")
    return c if isinstance(c, str) else ""


def default_refs():
    r = _own().get("refs")
    return dict(r) if isinstance(r, dict) else dict(DEFAULT_REFS)


def default_fallback():
    r = _own().get("fallback_ref")
    return r if isinstance(r, str) and r else FALLBACK_REF


def choices():
    c = _own().get("choices")
    return dict(c) if isinstance(c, dict) else dict(CHOICES)
_SPLIT = re.compile(r"(?<=[.!?…])\s+")
_PHASE = re.compile(r"queued #(\d+)")


class RenderError(Exception):
    pass


def sentences(text):
    """One sentence at a time to the worker (the voice assistant's rule): split after . ! ? …; the rest stays together."""
    return [s for s in (p.strip() for p in _SPLIT.split((text or "").strip())) if s]


def join_wavs(parts, gap_s=GAP_S):
    """The sentences' WAVs as one, a short silence between them; one part is returned as it is."""
    if len(parts) == 1:
        return parts[0]
    out, params, w = io.BytesIO(), None, None
    for i, part in enumerate(parts):
        with wave.open(io.BytesIO(part)) as r:
            fmt = (r.getnchannels(), r.getsampwidth(), r.getframerate())
            if params is None:
                params, w = fmt, wave.open(out, "wb")
                w.setnchannels(fmt[0]), w.setsampwidth(fmt[1]), w.setframerate(fmt[2])
            elif fmt != params:
                raise RenderError("the sentences came back in different audio formats")
            if i:
                w.writeframes(b"\0" * (int(gap_s * params[2]) * params[0] * params[1]))
            w.writeframes(r.readframes(r.getnframes()))
    w.close()
    return out.getvalue()


# One loudness for every voice (the DEV 2026-12-05: "<one> voice is much louder than other voices on afos, make sure all have
# the same level"): each rendered line is measured (EBU R128) and brought to TARGET_LUFS by one gain plus a limiter under the
# true-peak ceiling; same rate, channels and width as the worker sent. Measured before: the loudest voice -15 LUFS, the
# others -22, -23, -25.5, -36 and -38.
TARGET_LUFS, TRUE_PEAK, LRA = -16.0, -1.5, 11.0                # the fleet's speech level (knowledge/tts-voice-cloning.md §5)
LEVEL_MARKER = ".loudness"                                   # in the cache root: the target + method the cached files are levelled to
LEVEL_STAMP = f"{TARGET_LUFS} gain+limiter"                 # a new method or target re-levels the cache once
_FFMPEG_TIMEOUT = 60


def _wav_format(wav):
    try:
        with wave.open(io.BytesIO(wav)) as r:
            return r.getnchannels(), r.getsampwidth(), r.getframerate()
    except (wave.Error, EOFError):
        return None


def _measure(wav):
    """ffmpeg loudnorm's first pass over a WAV: its JSON (input_i, input_tp, input_lra, input_thresh, target_offset), or None."""
    if not shutil.which("ffmpeg") or not _wav_format(wav):
        return None
    try:
        p = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", "pipe:0", "-af",
                            f"loudnorm=I={TARGET_LUFS}:TP={TRUE_PEAK}:LRA={LRA}:print_format=json", "-f", "null", "-"],
                           input=wav, capture_output=True, timeout=_FFMPEG_TIMEOUT)
        err = p.stderr.decode("utf-8", "replace")
        return json.loads(err[err.rindex("{"):err.rindex("}") + 1])
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def loudness(wav):
    """Integrated loudness of a WAV in LUFS (float), or None when it cannot be measured or is silent."""
    m = _measure(wav)
    try:
        v = float(m["input_i"])
    except (TypeError, KeyError, ValueError):
        return None
    return v if v > -70 else None


def normalize(wav):
    """The WAV at TARGET_LUFS in the worker's own format; silence, non-WAV or any ffmpeg failure → the input unchanged."""
    # One linear gain to the target, then a limiter 0.5 dB under the true-peak ceiling (tts-voice-cloning §5). Not loudnorm's
    # second pass: its linear mode cannot lift a line whose peak already sits at the ceiling (a live 2.9-s line stayed at
    # -19.6 LUFS), and below 3 s it falls back to dynamic mode. A second, smaller gain corrects what the limiter took.
    fmt = _wav_format(wav)
    if not fmt:
        return wav
    out = wav
    for _ in range(2):
        m = _measure(out)
        try:
            level = float(m["input_i"])
        except (TypeError, KeyError, ValueError):
            return out
        if level <= -70 or abs(level - TARGET_LUFS) <= 0.5:
            return out
        nxt = _gain_and_limit(out, TARGET_LUFS - level, fmt)
        if nxt is None:
            return out
        out = nxt
    return out


def _gain_and_limit(wav, gain_db, fmt):
    ceiling = 10 ** ((TRUE_PEAK - 0.5) / 20)
    f = f"volume={gain_db:.2f}dB,alimiter=limit={ceiling:.4f}:attack=1:release=50:level=disabled:latency=1"
    codec = {1: "pcm_u8", 2: "pcm_s16le", 3: "pcm_s24le", 4: "pcm_s32le"}.get(fmt[1], "pcm_s16le")
    try:
        p = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-loglevel", "error", "-i", "pipe:0", "-af", f,
                            "-ar", str(fmt[2]), "-ac", str(fmt[0]), "-c:a", codec, "-f", "wav", "pipe:1"],
                           input=wav, capture_output=True, timeout=_FFMPEG_TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        return None
    out = p.stdout
    if p.returncode != 0 or _wav_format(out) != fmt:
        return None
    return _fix_wav_sizes(out)


def _fix_wav_sizes(wav):
    """ffmpeg writing WAV to a pipe cannot seek back, so its RIFF/data sizes are placeholders; rewrite them from the bytes."""
    try:
        with wave.open(io.BytesIO(wav)) as r:
            params = r.getparams()
        data_at = wav.index(b"data") + 8
        pcm = wav[data_at:]
        out = io.BytesIO()
        with wave.open(out, "wb") as w:   # never setparams(): its nframes is ffmpeg's placeholder and overflows the header
            w.setnchannels(params.nchannels), w.setsampwidth(params.sampwidth), w.setframerate(params.framerate)
            w.writeframes(pcm[:len(pcm) - len(pcm) % (params.sampwidth * params.nchannels)])
        return out.getvalue()
    except (wave.Error, EOFError, ValueError):
        return wav


def level_cache(root):
    """Bring every cached line (rendered before the levelling existed) to TARGET_LUFS once; the marker file records the
    target, so later runs return at once. Returns how many files were rewritten."""
    marker = os.path.join(root, LEVEL_MARKER)
    try:
        with open(marker) as fh:
            if fh.read().strip() == LEVEL_STAMP:
                return 0
    except OSError:
        pass
    if not os.path.isdir(root) or not shutil.which("ffmpeg"):
        return 0
    done = 0
    for dirpath, _dirs, files in os.walk(root):
        for name in files:
            if not name.endswith(".wav"):
                continue
            p = os.path.join(dirpath, name)
            with open(p, "rb") as fh:
                old = fh.read()
            new = normalize(old)
            if new != old:
                with open(p + ".part", "wb") as fh:
                    fh.write(new)
                os.replace(p + ".part", p)
                done += 1
    with open(marker, "w") as fh:
        fh.write(LEVEL_STAMP + "\n")
    return done


def _settings(state_dir):
    v = load_json(os.path.join(state_dir, "voices.json"), {})
    return v if isinstance(v, dict) else {}


def choice(state_dir, key):
    """The voice id a persona with choices() speaks in now (the saved pick, else her first), or None for the others."""
    options = choices().get(key)
    if not options:
        return None
    picked = _settings(state_dir).get("voice")
    picked = picked.get(key) if isinstance(picked, dict) else None
    return picked if picked in [o[0] for o in options] else options[0][0]


def refs(state_dir):
    """The voice map: the defaults, then state/voices.json's "refs" (a path adds or replaces, null removes), then each
    persona's picked voice from choices()."""
    over = _settings(state_dir).get("refs")
    out = default_refs()
    for k, v in over.items() if isinstance(over, dict) else ():
        if v is None:
            out.pop(k, None)
        elif isinstance(v, str) and v.strip():
            out[k] = v.strip()
    for key, options in choices().items():
        out[key] = next(o[2] for o in options if o[0] == choice(state_dir, key))
    return out


def fallback_ref(state_dir):
    """The voice for a persona without her own: default_fallback(), or state/voices.json "fallback_ref" (a path, or null =
    none)."""
    s = _settings(state_dir)
    if "fallback_ref" not in s:
        return default_fallback()
    v = s["fallback_ref"]
    return v.strip() if isinstance(v, str) and v.strip() else None


def cache_slot(state_dir, key):
    """The cache folder of a persona's current voice: her key, or <key>@<voice> for an alternative voice — so one voice's
    renders can be deleted on their own (a consent withdrawal, docs/voice-artefact-register.md)."""
    picked, options = choice(state_dir, key), choices().get(key)
    return key if not options or picked == options[0][0] else f"{key}@{picked}"


_SSH_WITH_ARG = ("-o", "-i", "-p", "-l", "-F", "-J", "-b", "-c", "-D", "-E", "-e", "-I", "-L", "-m", "-O", "-Q", "-R", "-S", "-W", "-w")


def localize(cmd, host):
    """CFG-1302 S1: a worker line that is an ssh hop to `host` (the Z8), run ON that host — the remote command under a local
    shell (`bash -c '…'`, so ~ and $HOME expand as the remote login shell expanded them). Any other line is left as it is:
    another host, no remote command, not ssh at all, or no host given. The voice assistant's speech.sock is reached this way locally:
    `ssh -T z8 'exec socat - UNIX-CONNECT:/…/speech.sock'` → `bash -c 'exec socat - UNIX-CONNECT:/…/speech.sock'`."""
    if not cmd or not host:
        return cmd
    try:
        argv = shlex.split(cmd)
    except ValueError:
        return cmd
    if not argv or argv[0] != "ssh":
        return cmd
    i, target = 1, None
    while i < len(argv):
        a = argv[i]
        if a in _SSH_WITH_ARG:
            i += 2
            continue
        if a.startswith("-"):
            i += 1
            continue
        target = a
        i += 1
        break
    if target is None or target.rpartition("@")[2] != host or i >= len(argv):
        return cmd
    return "bash -c " + shlex.quote(" ".join(argv[i:]))


def worker_override(state_dir):
    """state/voices.json "worker": "off" or a command that replaces the "auto" worker on the live shell, else None.
    The DEV 2026-12-05 ("Share voice, Q8_0 now"): one shared speech worker on Z8 card 0 for the voice assistant and the
    personas — AFOS's own card-1 worker is switched off (or pointed at the shared one) here, in its state."""
    v = load_json(os.path.join(state_dir, "voices.json"), {})
    v = v.get("worker") if isinstance(v, dict) else None
    return v.strip() if isinstance(v, str) and v.strip() else None


def resource_override(state_dir, default):
    """state/voices.json "resource": the AFD resource whose queue makes the worker step aside; "" = never (a client of
    the voice assistant's shared worker on card 0 holds no lease and must not yield to card 1's LLM); absent = the default."""
    v = load_json(os.path.join(state_dir, "voices.json"), {})
    if isinstance(v, dict) and isinstance(v.get("resource"), str):
        return v["resource"].strip()
    return default


class Cache:
    """state/voice-cache/<persona>/<hash of text + reference + engine settings>.wav (the register's row for derived artefacts)."""

    def __init__(self, root):
        self.root = root

    def key(self, text, ref, tag=TAG):
        return hashlib.sha256(f"{text}\0{ref}\0{tag}".encode()).hexdigest()[:24]

    def path(self, persona, key):
        return os.path.join(self.root, re.sub(r"[^a-z0-9@-]", "_", persona.lower()), key + ".wav")   # @: <key>@<voice>

    def has(self, persona, key):
        return os.path.isfile(self.path(persona, key))

    def get(self, persona, key):
        try:
            with open(self.path(persona, key), "rb") as fh:
                return fh.read()
        except OSError:
            return None

    def put(self, persona, key, data):
        p = self.path(persona, key)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p + ".part", "wb") as fh:
            fh.write(data)
        os.replace(p + ".part", p)


class Worker:
    """One spawned worker: its ready line, one render at a time, its stderr tail (lease-run's queued / granted lines tell where
    the start is). Ended only through quit() — the child we spawned, by its handle."""

    def __init__(self, argv, on_exit=None):
        self.proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     text=True, encoding="utf-8", errors="replace", bufsize=1)
        self.ready, self.ready_event, self.on_exit = None, threading.Event(), on_exit
        self.replies, self.cv, self.eof, self.quitting = {}, threading.Condition(), False, False
        self.err, self.phase, self.lock, self._n = deque(maxlen=30), None, threading.Lock(), 0
        threading.Thread(target=self._read_out, daemon=True).start()
        threading.Thread(target=self._read_err, daemon=True).start()

    def _read_out(self):
        for line in self.proc.stdout:
            try:
                obj = json.loads(line)
            except ValueError:
                continue   # an engine's own chatter
            if not isinstance(obj, dict):
                continue
            if self.ready is None and "ready" in obj:
                self.ready = obj
                self.ready_event.set()
                continue
            with self.cv:
                self.replies[obj.get("id")] = obj
                self.cv.notify_all()
        self.eof = True
        self.ready_event.set()
        with self.cv:
            self.cv.notify_all()
        if self.on_exit:
            self.on_exit(self)

    def _read_err(self):
        for line in self.proc.stderr:
            line = line.rstrip()
            if not line:
                continue
            self.err.append(line)
            m = _PHASE.search(line)
            if m:
                self.phase = f"queued #{m.group(1)}"
            elif re.search(r"\bgranted\b", line):
                self.phase = "granted"

    def alive(self):
        return self.proc.poll() is None

    def last_err(self):
        return self.err[-1] if self.err else ""

    def render(self, text, voice_ref, seed, timeout=RENDER_TIMEOUT):
        with self.lock:   # one request at a time per worker
            self._n += 1
            rid = self._n
            req = {"op": "render", "id": rid, "text": text, "seed": seed, "inline": True, "voice_ref": voice_ref}
            try:
                self.proc.stdin.write(json.dumps(req) + "\n")
                self.proc.stdin.flush()
            except (OSError, ValueError) as e:
                raise RenderError(f"the worker is gone ({e})") from None
            end = time.monotonic() + timeout
            with self.cv:
                while rid not in self.replies and not self.eof:
                    left = end - time.monotonic()
                    if left <= 0:
                        raise RenderError(f"no answer within {timeout} s")
                    self.cv.wait(left)
                rep = self.replies.pop(rid, None)
        if rep is None:
            raise RenderError(self.last_err() or "the worker ended")
        if not rep.get("ok"):
            raise RenderError(str(rep.get("error")))
        try:
            return base64.b64decode(rep["wav_b64"])
        except (KeyError, TypeError, ValueError) as e:
            raise RenderError(f"no audio in the answer ({e})") from None

    def quit(self, timeout=QUIT_TIMEOUT):
        """{"op": "quit"}, then stdin closed; the process is ended by force only if it ignores both."""
        self.quitting = True
        got = self.lock.acquire(timeout=5)   # a render in flight may finish first
        try:
            self.proc.stdin.write(json.dumps({"op": "quit"}) + "\n")
            self.proc.stdin.flush()
            self.proc.stdin.close()
        except (OSError, ValueError):
            pass
        finally:
            if got:
                self.lock.release()
        try:
            self.proc.wait(timeout)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()


class Voices:
    """States: off (no command: a test copy), stopped, starting (lease-run queued or the model loading), ready, away (another
    job has or waits for the card), error (a crash; retried with backoff). `lines()` → [(key, name, fixed line)] of every
    persona; `leases()` → AFD's answer for the card (nightcare.read_leases) or None."""

    def __init__(self, state_dir, command, lines, leases, now=None, job=JOB, resource=RESOURCE, need=NEED):
        self.state_dir, self.command, self.lines, self.leases = state_dir, command or "", lines, leases
        self.now, self.job, self.resource, self.need = now or time.time, job, resource, need
        os.makedirs(state_dir, exist_ok=True)
        self.cache = Cache(os.path.join(state_dir, "voice-cache"))
        threading.Thread(target=level_cache, args=(self.cache.root,), daemon=True, name="voices-level").start()
        self.lock = threading.RLock()
        self.worker, self.why, self.load_s, self.retry_at, self.fails = None, None, None, None, 0
        self._state, self.since = ("off" if not self.command else "stopped"), self.now()

    # ---- state ----
    @property
    def state(self):
        return self._state

    @property
    def enabled(self):
        return bool(self.command)

    def _set(self, state, why=None):
        self._state, self.why, self.since = state, why, self.now()

    def worker_alive(self):
        w = self.worker
        return w is not None and w.alive()

    def start(self):
        if not self.command:
            self._set("off")
            return
        with self.lock:
            if self.worker is None:
                self._spawn()

    def stop(self):
        with self.lock:
            w, self.worker = self.worker, None
            self._set("stopped")
        if w:
            w.quit()

    def _spawn(self):
        try:
            w = Worker(shlex.split(self.command), on_exit=self._died)
        except (OSError, ValueError) as e:
            self._fail(f"cannot start the voices' worker: {e}")
            return
        self.worker, self.load_s = w, None
        self._set("starting")
        threading.Thread(target=self._await_ready, args=(w,), daemon=True).start()

    def _await_ready(self, w):
        w.ready_event.wait()
        with self.lock:
            if self.worker is not w:
                return
            if not (w.ready or {}).get("ready"):
                self._died(w)
                return
            self.load_s, self.fails, self.retry_at = w.ready.get("load_s"), 0, None
            self._set("ready")
        self._prerender(w)

    def _died(self, w):
        """The worker ended on its own (its stdout closed, or its first line said not ready): away if another job has or
        waits for the card, else an error retried with a doubling backoff."""
        with self.lock:
            if self.worker is not w or w.quitting:
                return
            self.worker = None
            others = self._others(self.leases())
            if others:
                self._set("away", self._describe(others))
                return
            err = (w.ready or {}).get("error") if w.ready and not w.ready.get("ready") else w.last_err()
            self._fail(f"the voices' worker failed: {err or 'it ended without a word'}")

    def _fail(self, why):
        self.fails += 1
        self.retry_at = self.now() + min(BACKOFF_MAX, BACKOFF_MIN * 2 ** (self.fails - 1))
        self._set("error", why)

    def _others(self, raw):
        """(active, queued) leases of other jobs on the card; None when AFD did not answer."""
        if not isinstance(raw, dict):
            return None
        mine = lambda x: isinstance(x, dict) and x.get("job") == self.job   # noqa: E731
        active = [x for x in raw.get("active") or [] if isinstance(x, dict) and not mine(x)]
        queued = [x for x in raw.get("queue") or [] if isinstance(x, dict) and not mine(x)]
        return (active, queued) if active or queued else []

    @staticmethod
    def _describe(others):
        active, queued = others
        x, verb = (active[0], "is using") if active else (queued[0], "is waiting for")
        return f"voices are away: {x.get('project') or '?'} ({x.get('job') or 'job'}) {verb} the Z8 card"

    def tick(self):
        """Every ~30 s (the server's ticker): step aside, come back, retry."""
        with self.lock:
            st, w = self._state, self.worker
            if st in ("off", "stopped"):
                return
            if w and not w.alive():
                self._died(w)
                return
            raw = self.leases()
            others = self._others(raw)
            if st in ("starting", "ready"):
                if others and not (st == "starting" and (w.phase or "").startswith("queued")):
                    self.worker = None
                    self._set("away", self._describe(others))
                else:
                    return
            elif st == "away":
                if others is None:
                    self._set("away", "voices are away: AFD is not answering, waiting for its word on the Z8 card")
                elif others:
                    self._set("away", self._describe(others))
                elif (raw.get("free") if isinstance(raw.get("free"), (int, float)) else self.need) >= self.need:
                    self._spawn()
                return
            elif st == "error":
                if self.retry_at is not None and self.now() >= self.retry_at:
                    self._spawn()
                return
        w.quit()   # outside the lock: the quit frees the card for the job that waits

    # ---- rendering ----
    def _voice(self, key, refs_now=None):
        """(reference, cache folder) a persona speaks with now: her own voice or her pick, else the fallback; (None, key)
        when there is none."""
        ref = (refs(self.state_dir) if refs_now is None else refs_now).get(key)
        if ref:
            return ref, cache_slot(self.state_dir, key)
        return fallback_ref(self.state_dir), key

    def _render(self, w, slot, text, ref):
        parts = [w.render(s, ref, SETTINGS["seed"]) for s in sentences(text)]
        if not parts:
            raise RenderError("nothing to say")
        wav = normalize(join_wavs(parts))   # one level for every voice (the DEV 2026-12-05)
        self.cache.put(slot, self.cache.key(text, ref), wav)
        return wav

    def _prerender(self, w):
        """Every persona's fixed line into the cache once the worker is ready: a click plays at once, also while away."""
        refs_now = refs(self.state_dir)
        for key, _name, line in self.lines():
            ref, slot = self._voice(key, refs_now)
            if not ref or not line or self.worker is not w or self.cache.has(slot, self.cache.key(line, ref)):
                continue
            try:
                self._render(w, slot, line, ref)
            except RenderError as e:
                print(f"voices: {key}'s line was not pre-rendered: {e}", flush=True)

    def fallback(self):
        v = load_json(os.path.join(self.state_dir, "voices.json"), {})
        v = v.get("fallback") if isinstance(v, dict) else None
        return v if v in FALLBACKS else FALLBACKS[0]

    def set_fallback(self, value):
        """POST /api/voice/settings {"fallback": "silent" | "browser"} → (status, body)."""
        if value not in FALLBACKS:
            return 400, {"ok": False, "error": "fallback must be silent or browser"}
        p = os.path.join(self.state_dir, "voices.json")
        cur = load_json(p, {})
        save_json(p, dict(cur if isinstance(cur, dict) else {}, fallback=value))
        return 200, {"ok": True, "fallback": value}

    def set_voice(self, persona, voice):
        """POST /api/voice/settings {"persona": key, "voice": id} → (status, body): a persona's pick among her CHOICES,
        remembered in state/voices.json "voice" (UN-125, Q-LINDA-SWITCH)."""
        options = choices().get(persona) if isinstance(persona, str) else None
        if not options:
            return 400, {"ok": False, "error": "this persona has no voices to choose from"}
        if voice not in [o[0] for o in options]:
            return 400, {"ok": False, "error": "voice must be one of " + ", ".join(o[0] for o in options)}
        p = os.path.join(self.state_dir, "voices.json")
        cur = _settings(self.state_dir)
        picked = cur.get("voice") if isinstance(cur.get("voice"), dict) else {}
        save_json(p, dict(cur, voice=dict(picked, **{persona: voice})))
        return 200, {"ok": True, "persona": persona, "voice": voice}

    def _note(self, name, state, w):
        if state == "starting":
            if (w.phase if w else "") and w.phase.startswith("queued"):
                return f"{name}'s voice is waiting for the Z8 card (queue {w.phase[7:]}) — try again in a moment"
            return f"{name}'s voice is loading on the Z8 — try again in a moment"
        if state == "error":
            return f"{self.why} — retrying in {self._retry_in()} s"
        if state == "off":
            return "cloned voices are off on this copy"
        if state == "stopped":
            return "cloned voices are stopped"
        return self.why

    def _retry_in(self):
        return max(0, int(round(self.retry_at - self.now()))) if self.retry_at is not None and self._state == "error" else None

    @staticmethod
    def _pstate(state):
        return "loading" if state == "starting" else state

    def speak(self, key, text=None):
        """GET /api/voice/<persona>[?text=…] → (status, body, content type): WAV from the cache or a render; 503 + {"why",
        "state", "fallback"} when the persona cannot speak now (Q-1238-FALLBACK: the page shows the note, or the browser
        voice only when the user chose it)."""
        key = key.removeprefix("persona:")
        persona = next((p for p in self.lines() if p[0] == key), None)
        if not persona:
            return 404, {"error": "unknown persona"}, "application/json"
        _, name, line = persona
        text = (line if text is None else text).strip()
        if not text:
            return 400, {"error": "nothing to say"}, "application/json"
        if len(text) > TEXT_MAX:
            return 413, {"error": f"more than {TEXT_MAX} characters — send it in parts"}, "application/json"
        (ref, slot), fb = self._voice(key), self.fallback()
        if not ref:
            return 503, {"why": f"{name} has no voice yet", "state": "none", "fallback": fb}, "application/json"
        hit = self.cache.get(slot, self.cache.key(text, ref))
        if hit:
            return 200, hit, "audio/wav"
        with self.lock:
            st, w = self._state, self.worker
            if st != "ready" or w is None:
                return 503, {"why": self._note(name, st, w), "state": self._pstate(st), "fallback": fb}, "application/json"
        try:
            return 200, self._render(w, slot, text, ref), "audio/wav"
        except RenderError as e:
            return 503, {"why": f"{name}'s voice failed: {e}", "state": "failed", "fallback": fb}, "application/json"

    def status(self):
        """GET /api/voice/status: the worker, the fallback setting, each persona's voice state (persona names only)."""
        with self.lock:
            st, w = self._state, self.worker
            worker = {"state": st, "why": self.why if st in ("away", "error") else None, "phase": w.phase if w else None,
                      "since": self.since, "load_s": self.load_s if st == "ready" else None, "retry_in": self._retry_in(),
                      "last": w.last_err() if w else None}
        refs_now, out = refs(self.state_dir), {}
        for key, name, line in self.lines():
            ref, slot = self._voice(key, refs_now)
            if not ref:
                out[key] = {"name": name, "state": "none", "why": f"{name} has no voice yet", "line_cached": False}
            else:
                out[key] = {"name": name, "state": self._pstate(st), "why": None if st == "ready" else self._note(name, st, w),
                            "line_cached": bool(line) and self.cache.has(slot, self.cache.key(line, ref))}
            if key in choices():   # her ▾ menu's Voice section (Q-LINDA-SWITCH)
                out[key].update(voices=[{"id": o[0], "label": o[1]} for o in choices()[key]], voice=choice(self.state_dir, key))
        return {"worker": worker, "fallback": self.fallback(), "personas": out}
