"""LM Studio on this PC, started and loaded by AFOS itself (UN-098, Q-1234-START, the DEV 2026-12-03: "Start and load it itself").

When Gemma is not served: take the AFD GPU lease (gpu:wsl-4090, 17818 MiB — the amount another project's queue leases for the
same model), and while another job holds the card say "waiting for the GPU"; start LM Studio's server, load Gemma with
--parallel 1 ("loading Gemma (about a minute)"), then answer. The lease is renewed while the model is loaded; after 15 min
idle the model is unloaded and the card freed — only if AFOS loaded it (a Gemma that another project's queue loaded is used and
left alone). A test copy (any port but 8431) never starts or loads anything (enabled=False).

Gemma 31B is 18.7 GB on the 24 GB card, so the context is kept small: 8192 tokens (AOS_LOCAL_CONTEXT), as that other
project's queue loads it. LM Studio's own --ttl is the safety net should the shell die with the model loaded.
"""
import json
import os
import subprocess
import threading
import time

LMS_EXE = ""   # LM Studio's CLI under the Windows profile: lms_exe() (server Config.lms_exe overrides it)


def lms_exe():
    """<the Windows profile>/.lmstudio/bin/lms.exe (aos/tree.py windows_profile: the overlay's, else %USERPROFILE%)."""
    from aos.tree import windows_profile
    return LMS_EXE or os.path.join(windows_profile(), ".lmstudio", "bin", "lms.exe")
MODEL = "gemma-4-31b-it-abliterated"
PORT = 1234
GPU, GPU_MIB = "gpu:wsl-4090", 17818
IDLE_S = 15 * 60
CONTEXT = 8192
POLL_S = 10
DISABLED_WHY = "this test copy never starts LM Studio; only the live :8431 does"
JOB, PROJECT = "afos-local", "afos"   # the AFD lease's job and project (the server: the overlay's "local_job", its Coordinator)
WAIT_S = 30 * 60   # a reply waits at most this long for the card and the load
LOADING = "loading Gemma (about a minute)"
# CFG-1299 (the DEV 2026-12-05: "we make a <medical> persona that can use it as fallback to Claude or perplexity"): MedGemma 2
# 26B-A4B (CFG-1298, UD-Q4_K_XL 17 GB + mmproj) for an installation's own medical member (its overlay), its own LocalModel under its own lease on the same card — AFD queues
# it behind Gemma, the two never share the 24 GB. ~18.2 GB of the card's 18420 MiB lease capacity (CFG-1298).
MEDGEMMA, MEDGEMMA_MIB, MEDGEMMA_JOB = "medgemma-2-26b-a4b-it", 18200, "afos-doctor"


def lms_runner(exe=None, cwd="/mnt/c", timeout=240):
    """(exit code, output) of `lms <args>`: a Windows exe from WSL runs from a /mnt/c cwd with stdin closed (lms.exe once
    read a loop's stdin, 2026-11-13); Windows line ends are dropped. exe None: lms_exe(), found on the first call."""
    def run(*args):
        try:
            r = subprocess.run([exe or lms_exe(), *args], cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
        except (OSError, subprocess.TimeoutExpired) as e:
            return 1, f"lms did not run ({type(e).__name__})"
        return r.returncode, ((r.stdout or "") + (r.stderr or "")).replace("\r", "")
    return run


class AfdLease:
    """AFD's resource leases through the fleet's own library (afd/lib/afd-res-lib.sh) and its typed exit codes:
    0 granted · 10 queued · 20 AFD unreachable · 30 auth · 40 unknown · 41 too large · 50 ended · 60 renew refused."""

    def __init__(self, lib, resource=GPU, amount=GPU_MIB, job=JOB, project=PROJECT, run=None):
        self.lib, self.resource, self.amount, self.job, self.project = lib, resource, amount, job, project
        self.run = run or self._run

    @staticmethod
    def _run(argv):
        try:
            r = subprocess.run(argv, capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            return 20, ""
        return r.returncode, r.stdout

    def _call(self, fn, *args):
        rc, out = self.run(["bash", "-c", 'source "$0" && "$@"', self.lib, fn, *map(str, args)])
        try:
            info = json.loads((out or "").strip().splitlines()[-1]) if (out or "").strip() else {}
        except ValueError:
            info = {}
        return rc, info if isinstance(info, dict) else {}

    def claim(self):
        return self._call("afd_res_claim", self.resource, self.amount, "--job", self.job, "--project", self.project)

    def poll(self, lid):
        return self._call("afd_res_poll", lid)

    def renew(self, lid, term, secret):
        return self._call("afd_res_renew", lid, term, secret)[0]

    def release(self, lid, secret):
        return self._call("afd_res_release", lid, secret)[0]


class LocalModel:
    """One model on LM Studio — Gemma, shared by every persona whose brain is "LM Studio (this PC)", or MedGemma for the
    Doctor (name= is what the status says). States: off, starting, waiting (the lease is queued), loading, ready,
    unreachable (AFD does not answer), error, disabled (a test copy)."""

    def __init__(self, lms, lease, probe, model=MODEL, port=PORT, context=CONTEXT, idle_s=IDLE_S, clock=time.time,
                 spawn=None, sleep=time.sleep, enabled=True, poll_s=POLL_S, name="Gemma", disabled_why=DISABLED_WHY):
        self.lms, self.lease, self.probe, self.model, self.port, self.name = lms, lease, probe, model, port, name
        self.context, self.idle_s, self.clock, self.sleep, self.enabled, self.poll_s = context, idle_s, clock, sleep, enabled, poll_s
        self.disabled_why = disabled_why   # what the status says while enabled is False (a test copy; AFOS on the Z8, CFG-1302 S1)
        self.spawn = spawn or (lambda f: threading.Thread(target=f, daemon=True).start())
        self._lock = threading.Lock()
        self._state, self._detail, self.owned, self._held = "off", "", False, None
        self.last_used = self.renewed = 0.0

    def status(self):
        return {"state": self._state, "detail": self._detail}

    def _set(self, state, detail=""):
        self._state, self._detail = state, detail

    def loaded(self):
        rc, out = self.lms("ps")
        return rc == 0 and self.model in (out or "")

    def touch(self):
        self.last_used = self.clock()

    def ensure(self):
        """Ready now, or on the way there: the bring-up runs on its own thread and the status says where it is."""
        if not self.enabled:
            self._set("disabled", self.disabled_why)
            return self.status()
        with self._lock:
            if self._state in ("starting", "waiting", "loading"):
                return self.status()
            if self.probe() and self.loaded():
                if self._state != "ready":   # someone else's Gemma (another project's queue): use it, leave it
                    self.owned = False
                self._set("ready")
                self.touch()
                return self.status()
            if self._held:   # our Gemma is gone (LM Studio's own --ttl, a crash): the card we hold goes back first
                self._free()
                self.owned = False
            self._set("starting", "asking AFD for the GPU")
        self.spawn(self._bring_up)
        return self.status()

    def wait_ready(self, timeout=WAIT_S):
        end = time.monotonic() + timeout
        while self._state in ("starting", "waiting", "loading") and time.monotonic() < end:
            time.sleep(0.5)
        return self.status()

    def _hold(self, info):
        # the lease's own secret is kept as "key" (lease-run.sh: L_KEY); it is never shown or logged
        self._held = dict(id=info.get("id"), key=info.get("secret"), term=info.get("term"), ttl=float(info.get("ttl_s") or 300))
        self.renewed = self.clock()

    def _free(self):
        if self._held:
            self.lease.release(self._held["id"], self._held["key"])
        self._held = None

    def _queue(self, rc, info):
        """Wait in AFD's queue until the card is ours: (granted, lease info)."""
        lid = info.get("id")
        while rc == 10 or rc == 20 and lid:
            self._set("waiting", f"waiting for the GPU — another job holds the card (queue #{info.get('position', '?')})"
                      if rc == 10 else "waiting for the GPU — AFD does not answer right now; keeping the place in the queue")
            self.sleep(self.poll_s)
            rc, polled = self.lease.poll(lid)
            info = {**info, **polled}
            if rc == 50:
                rc, info = self.lease.claim()
                lid = info.get("id")
        return rc == 0, info

    def _bring_up(self):
        rc, info = self.lease.claim()
        if rc == 20:
            return self._set("unreachable", "the GPU lease service (AFD) does not answer, so " + self.name + " was not loaded")
        if rc == 10:
            self._hold(info)
            ok, info = self._queue(rc, info)
            if not ok:
                self._free()
                return self._set("error", "the GPU lease was refused")
        elif rc != 0:
            return self._set("error", f"the GPU lease was refused (AFD code {rc})")
        self._hold(info)
        if self.loaded():   # another project's queue loaded it meanwhile: use theirs, free the card we took
            self._free()
            self.owned = False
            self.touch()
            return self._set("ready")
        self._set("loading", LOADING if self.name == "Gemma" else f"loading {self.name} (about a minute)")
        if not self.probe():
            rc, out = self.lms("server", "start", "--port", str(self.port))
            if rc != 0:
                self._free()
                return self._set("error", "LM Studio's server did not start: " + _last(out))
        rc, out = self.lms("load", self.model, "--gpu", "max", "-c", str(self.context), "--parallel", "1",
                           "--ttl", str(self.idle_s), "-y")
        if rc != 0 or not self.loaded():
            self._free()
            return self._set("error", f"{self.name} did not load: " + _last(out))
        self.owned = True
        self.touch()
        self._set("ready")

    def tick(self):
        """Every half minute on the live shell: renew the lease while loaded; unload and free the card after 15 min idle
        — only what AFOS loaded."""
        if not self.enabled or self._state != "ready" or not self.owned:
            return
        now = self.clock()
        if now - self.last_used >= self.idle_s:
            self.lms("unload", self.model)
            self._free()
            self.owned = False
            return self._set("off")
        if self._held and now - self.renewed >= self._held["ttl"] / 3:
            rc = self.lease.renew(self._held["id"], self._held["term"], self._held["key"])
            if rc in (50, 60):   # the lease lapsed (e.g. the PC slept): claim it again while the model holds the card
                rc, info = self.lease.claim()
                if rc == 0:
                    self._hold(info)
            self.renewed = now


def _last(out):
    lines = [x.strip() for x in (out or "").splitlines() if x.strip()]
    return lines[-1][:200] if lines else "no message"
