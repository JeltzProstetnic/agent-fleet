"""LM Studio started and loaded by AFOS itself (Q-1234-START, the DEV: "Start and load it itself"): when Gemma is not served,
AFOS takes the GPU lease (and says it waits while another job holds the card), starts LM Studio's server, loads Gemma,
then answers; after 15 min idle it unloads and frees the card — only if AFOS loaded it. Everything here runs on fakes:
no real lms.exe, no real AFD lease."""
import os
import stat

from aos import lmstudio

MODEL = lmstudio.MODEL


class FakeLms:
    def __init__(self, loaded=False, server=True, load_rc=0, loaded_after_lease=False):
        self.calls, self.loaded, self.server, self.load_rc = [], loaded, server, load_rc
        self.loaded_after_lease = loaded_after_lease

    def __call__(self, *args):
        self.calls.append(args)
        if args[0] == "ps":
            return 0, f"LOADED MODELS\n{MODEL}  18.7 GB" if self.loaded else "No models are currently loaded."
        if args[:2] == ("server", "start"):
            self.server = True
            return 0, "Success! Server is now running on port 1234"
        if args[0] == "load":
            if self.load_rc == 0:
                self.loaded = True
                return 0, "Model loaded successfully"
            return self.load_rc, "Error: not enough memory to load the model"
        if args[0] == "unload":
            self.loaded = False
            return 0, "Model unloaded."
        return 1, "unknown"

    def verbs(self):
        return [c[0] if c[0] != "server" else "server " + c[1] for c in self.calls]


class FakeLease:
    def __init__(self, claim_rc=0, polls=(), renew_rc=0, lms=None):
        self.calls, self.claim_rc, self.polls, self.renew_rc, self.lms = [], claim_rc, list(polls), renew_rc, lms

    def claim(self):
        self.calls.append(("claim",))
        state = {0: "active", 10: "queued"}.get(self.claim_rc)
        if self.lms is not None and self.lms.loaded_after_lease:
            self.lms.loaded = True   # another project's queue loaded Gemma while we asked for the card
        return self.claim_rc, ({"id": "L1", "secret": "LEASE_KEY", "term": 1, "ttl_s": 300, "state": state, "position": 2}
                               if state else {})

    def poll(self, lid):
        self.calls.append(("poll", lid))
        rc = self.polls.pop(0) if self.polls else 0
        return rc, {"id": lid, "state": {0: "active", 10: "queued"}.get(rc, "ended"), "term": 2, "position": 1}

    def renew(self, lid, term, secret):
        self.calls.append(("renew", lid, term, secret))
        return self.renew_rc

    def release(self, lid, secret):
        self.calls.append(("release", lid, secret))
        return 0


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def _model(lms, lease, clock=None, **kw):
    clock = clock or Clock()
    m = lmstudio.LocalModel(lms=lms, lease=lease, probe=lambda: lms.server, clock=clock,
                            spawn=lambda f: f(), sleep=kw.pop("sleep", lambda s: None), **kw)
    return m, clock


def test_an_already_loaded_gemma_is_used_and_left_alone():
    """The DEV: unload "only if AFOS loaded it" — another project's queue may have loaded it; then AFOS uses it and leaves it."""
    lms, lease = FakeLms(loaded=True), FakeLease()
    m, clock = _model(lms, lease)
    st = m.ensure()
    clock.t += 3600
    m.tick()
    assert st["state"] == "ready", st
    assert lease.calls == [] and "load" not in lms.verbs() and "unload" not in lms.verbs(), (lease.calls, lms.calls)
    assert m.status()["state"] == "ready"


def test_not_served_takes_the_lease_starts_the_server_and_loads_gemma_with_parallel_1():
    lms, lease = FakeLms(loaded=False, server=False), FakeLease(claim_rc=0)
    m, _ = _model(lms, lease, context=8192)
    st = m.ensure()
    load = next(c for c in lms.calls if c[0] == "load")
    assert st["state"] == "ready", st
    assert lease.calls[0] == ("claim",), lease.calls
    assert lms.verbs().index("server start") < lms.verbs().index("load"), lms.calls
    assert load[1] == MODEL and load[load.index("--parallel") + 1] == "1" and load[load.index("-c") + 1] == "8192", load
    assert "-y" in load, load


def test_a_running_server_is_not_started_again():
    lms, lease = FakeLms(loaded=False, server=True), FakeLease()
    m, _ = _model(lms, lease)
    m.ensure()
    assert "server start" not in lms.verbs() and "load" in lms.verbs(), lms.calls


def test_a_queued_lease_says_it_waits_for_the_gpu_then_loads_once_granted():
    """Q-1234-START: "showing that it waits if another job holds the card"."""
    lms, lease = FakeLms(), FakeLease(claim_rc=10, polls=[10, 10, 0])
    seen = []
    m, _ = _model(lms, lease, sleep=lambda s: seen.append(m.status()))
    st = m.ensure()
    assert seen and seen[0]["state"] == "waiting" and "waiting for the GPU" in seen[0]["detail"], seen
    assert [c[0] for c in lease.calls] == ["claim", "poll", "poll", "poll"], lease.calls
    assert st["state"] == "ready" and "load" in lms.verbs(), (st, lms.calls)


def test_while_loading_it_says_loading_gemma_about_a_minute():
    lms, lease = FakeLms(), FakeLease()
    seen = []
    m, _ = _model(lms, lease)

    def spy(*args):
        if args[0] == "load":
            seen.append(m.status())
        return lms(*args)
    m.lms = spy
    m.ensure()
    assert seen and seen[0]["state"] == "loading" and seen[0]["detail"] == "loading Gemma (about a minute)", seen


def test_afd_unreachable_says_so_and_starts_nothing():
    lms, lease = FakeLms(server=False), FakeLease(claim_rc=20)
    m, _ = _model(lms, lease)
    st = m.ensure()
    assert st["state"] == "unreachable" and "AFD" in st["detail"], st
    assert "load" not in lms.verbs() and "server start" not in lms.verbs(), lms.calls


def test_idle_for_15_minutes_unloads_and_releases_what_afos_loaded():
    lms, lease = FakeLms(), FakeLease()
    m, clock = _model(lms, lease)
    m.ensure()
    clock.t += 899
    m.tick()
    still = m.status()["state"]
    clock.t += 2
    m.tick()
    assert still == "ready" and "unload" in lms.verbs() and ("release", "L1", "LEASE_KEY") in lease.calls, (lms.calls, lease.calls)
    assert m.status()["state"] == "off" and not lms.loaded


def test_use_keeps_it_loaded():
    lms, lease = FakeLms(), FakeLease()
    m, clock = _model(lms, lease)
    m.ensure()
    clock.t += 800
    m.touch()
    clock.t += 800
    m.tick()
    assert m.status()["state"] == "ready" and "unload" not in lms.verbs(), lms.calls


def test_the_lease_is_renewed_while_loaded():
    lms, lease = FakeLms(), FakeLease()
    m, clock = _model(lms, lease)
    m.ensure()
    clock.t += 101   # a third of the lease's 300-s TTL
    m.tick()
    assert ("renew", "L1", 1, "LEASE_KEY") in lease.calls, lease.calls


def test_a_failed_load_releases_the_lease_and_says_why():
    lms, lease = FakeLms(load_rc=1), FakeLease()
    m, _ = _model(lms, lease)
    st = m.ensure()
    assert st["state"] == "error" and "not enough memory" in st["detail"], st
    assert ("release", "L1", "LEASE_KEY") in lease.calls, lease.calls


def test_someone_else_loading_it_meanwhile_means_we_use_theirs_and_free_the_card():
    lms = FakeLms(loaded_after_lease=True)
    lease = FakeLease(lms=lms)
    m, clock = _model(lms, lease)
    st = m.ensure()
    clock.t += 3600
    m.tick()
    assert st["state"] == "ready" and "load" not in lms.verbs() and "unload" not in lms.verbs(), lms.calls
    assert ("release", "L1", "LEASE_KEY") in lease.calls, lease.calls


def test_a_test_copy_never_touches_lm_studio_or_the_lease():
    lms, lease = FakeLms(server=False), FakeLease()
    m, _ = _model(lms, lease, enabled=False)
    st = m.ensure()
    m.tick()
    assert st["state"] == "disabled" and lms.calls == [] and lease.calls == [], (st, lms.calls, lease.calls)


def test_afd_lease_claims_gpu_wsl_4090_with_17818_mib_through_the_lease_library():
    seen = []

    def run(argv):
        seen.append(argv)
        return 10, '{"id": "L9", "secret": "x", "state": "queued", "position": 3, "ttl_s": 300}\n'
    lease = lmstudio.AfdLease("/fleet/afd/lib/afd-res-lib.sh", run=run)
    rc, info = lease.claim()
    argv = seen[0]
    assert rc == 10 and info["id"] == "L9" and info["position"] == 3, (rc, info)
    assert argv[:2] == ["bash", "-c"] and "/fleet/afd/lib/afd-res-lib.sh" in argv, argv
    i = argv.index("afd_res_claim")
    assert argv[i + 1:i + 3] == ["gpu:wsl-4090", "17818"] and "--job" in argv and "--project" in argv, argv


def test_afd_lease_passes_the_typed_exit_codes_through():
    lease = lmstudio.AfdLease("/lib.sh", run=lambda argv: (20, ""))
    assert lease.claim() == (20, {})
    assert lease.renew("L1", 2, "k") == 20
    lease = lmstudio.AfdLease("/lib.sh", run=lambda argv: (0, '{"state": "active"}'))
    assert lease.poll("L1") == (0, {"state": "active"}) and lease.release("L1", "k") == 0


def test_lms_runner_runs_from_a_windows_cwd_with_stdin_closed(tmp_path):
    """Windows exes from WSL: stdin from /dev/null (lms.exe once read a loop's stdin, 2026-11-13), cwd on /mnt/c."""
    exe = tmp_path / "lms"
    exe.write_text('#!/usr/bin/env bash\nprintf "args=%s cwd=%s stdin=%s\\r\\n" "$*" "$PWD" "$(cat)"\n')
    exe.chmod(exe.stat().st_mode | stat.S_IEXEC)
    run = lmstudio.lms_runner(str(exe), cwd=str(tmp_path))
    rc, out = run("ps")
    assert rc == 0 and out.strip() == f"args=ps cwd={tmp_path} stdin=", out
    assert "\r" not in out
    assert lmstudio.lms_runner(os.path.join(str(tmp_path), "missing"))("ps")[0] != 0
