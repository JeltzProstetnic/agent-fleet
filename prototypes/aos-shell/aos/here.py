"""Where the PC's AFOS is served from — the fallback switch (CFG-1302 S2, design §1 and §3; Q-1302-7, the DEV: "auto after 60 s,
back by click, no copy-back").

Normally the PC's Windows Chrome reads http://127.0.0.1:8431 through an ssh forward to the Z8's AFOS (tools/afos-forward.sh).
When the Z8 stops answering, the PC moves to a local AFOS on the same address within about 60 s by itself (tools/serve.sh on
the nightly snapshot of the state); when the Z8 is back, ONE click in the header returns to it — never the clock, so no
flip-flopping while he types. Whatever he changed in the fallback stays there and is overwritten by the next nightly
snapshot (tools/afos-snapshot.sh): no copy-back.

The pieces:
- the state file, ~/.local/state/afos/here.json on the PC (0600; OUTSIDE AFOS's state dir, so neither the migration nor the
  snapshot moves it): mode z8|local, since, reason (cli|auto|click), lost_since (when the Z8 fell silent), z8_up (the last
  probe), z8_checked, want (the page's click, consumed by the watcher), error (why the last switch failed);
- `Switcher`, the pure state machine — one step takes the clock and two probes and returns the new state and an action;
- `watch`, the loop glue (probes through the forward and over ssh, the actor = `afos-here.sh <mode> --reason <r>`);
- the CLI: `python3 -m aos.here get|set|request|watch` (afos-here.sh writes the state through `set`, so there is one writer).
The server reads the file for GET /api/here (the watcher's beat-free probe and the page's word) and `here` in
/api/fleet-state; POST /api/here {"to": "z8"} is the click (`request`). Tested with fakes only (tests/test_here.py)."""
import argparse
import json
import os
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request

GRACE = 60.0        # seconds without the Z8 before the PC falls back (Q-1302-7)
TICK = 5.0          # the watcher's step
Z8_EVERY = 15.0     # in local mode: how often the Z8 is asked whether it is back
STATE_FILE = os.path.join(".local", "state", "afos", "here.json")
MODES = ("z8", "local")
FIELDS = ("mode", "since", "reason", "lost_since", "z8_up", "z8_checked", "want", "want_at", "error", "answering")


def default_path(home):
    return os.path.join(home, STATE_FILE)


def fresh():
    return dict({"v": 1}, **{k: None for k in FIELDS})


def exists(path):
    """Whether this host has a switch at all: afos-here.sh has written the file (the Z8's own AFOS never has one)."""
    return bool(path) and os.path.isfile(path)


def read_state(path):
    """The file's state over the defaults; a missing or broken file is a fresh state."""
    st = fresh()
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except (OSError, ValueError):
        return st
    if isinstance(d, dict):
        st.update(d)
    return st


def write_state(path, st):
    """0600 in a 0700 dir, written whole (temp + rename)."""
    d = os.path.dirname(path) or "."
    os.makedirs(d, mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(st, fh, indent=1, sort_keys=True)
        fh.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def request(path, to):
    """The click (or the CLI's word): the watcher switches at its next tick."""
    if to not in MODES:
        raise ValueError(f"to must be one of {MODES}")
    st = read_state(path)
    st.update(want=to, want_at=time.time(), error=None)
    write_state(path, st)
    return st


def view(st, machine, switch):
    """The page's and the probe's word: which machine answers, whether it has a switch at all, and the switch's state."""
    return {"machine": machine, "switch": switch, "mode": st.get("mode"), "since": st.get("since"), "reason": st.get("reason"),
            "lost_since": st.get("lost_since"), "z8_up": st.get("z8_up"), "want": st.get("want"), "error": st.get("error")}


def this_machine(machines):
    """machines.json's id for this host when it has one, else the host name — the Z8 and the PC always differ."""
    return getattr(machines, "this", None) or socket.gethostname()


class Switcher:
    """The state machine. `step(state, now, probe_local, probe_z8)` → (state, action): action is None or (mode, reason).
    probe_local asks the PC's own :8431 (the forward while in mode z8); probe_z8 asks the Z8 directly (over ssh) while in
    mode local. A probe returns the answer dict (or {}) when AFOS answered, None when it did not."""

    def __init__(self, grace=GRACE, z8_every=Z8_EVERY):
        self.grace, self.z8_every = float(grace), float(z8_every)

    def step(self, st, now, probe_local, probe_z8):
        st = dict(st)
        want, mode = st.get("want"), st.get("mode")
        if want in MODES and want != mode:
            return st, (want, "click")
        if want is not None:
            st["want"] = None   # already where he asked to be
        if mode == "z8":
            ans = probe_local()
            if ans is not None:
                st.update(lost_since=None, z8_up=True)
                if isinstance(ans, dict) and ans.get("machine"):
                    st["answering"] = ans["machine"]
            else:
                st["lost_since"] = st.get("lost_since") or now
                if now - st["lost_since"] >= self.grace:
                    st["z8_up"] = False
                    return st, ("local", "auto")
        elif mode == "local":
            if st.get("z8_checked") is None or now - st["z8_checked"] >= self.z8_every:
                st.update(z8_up=probe_z8() is not None, z8_checked=now)
        return st, None


def http_probe(url, timeout=5.0):
    """GET url → the JSON answer (a dict) or None. Any HTTP status is an answer ({} when not 200 JSON): a Z8 still on the
    code before this route says 404 and is there all the same — only no connection, or none in time, is silence."""
    def probe():
        try:
            with urllib.request.urlopen(url, timeout=timeout) as r:
                d = json.loads(r.read().decode("utf-8") or "{}")
            return d if isinstance(d, dict) else {}
        except urllib.error.HTTPError:
            return {}
        except Exception:   # noqa: BLE001 — any other failure is "did not answer"
            return None
    return probe


# the Z8's AFOS asked on the Z8 itself (over ssh): python3 is there (AFOS runs on it), curl may not be; any status = answered
Z8_PROBE_CMD = ("/usr/bin/python3 -c \"import http.client;c=http.client.HTTPConnection('127.0.0.1',8431,timeout=5);"
                "c.request('GET','/api/here');r=c.getresponse();print(r.read().decode() if r.status==200 else '{}')\"")


def ssh_probe(ssh, host, command, timeout=12.0):
    """`ssh host command` → its JSON (a dict, {} when not JSON) or None when it failed. BatchMode, no ControlMaster (a forked
    master under tmux-launch is the trap of wsl-known-issues), a short connect timeout: a dead Z8 costs seconds, not minutes."""
    argv = [ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ControlMaster=no", "-o", "ControlPath=none", host, command]

    def probe():
        try:
            r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode != 0:
            return None
        try:
            d = json.loads(r.stdout.strip() or "{}")
        except ValueError:
            return {}
        return d if isinstance(d, dict) else {}
    return probe


def script_actor(script, env=None):
    """The actor: `bash <script> <mode> --reason <reason>` (afos-here.sh does the switch and writes the state). Returns rc."""
    def act(to, reason, st):
        try:
            return subprocess.run(["bash", script, to, "--reason", reason], env=env, timeout=180).returncode
        except (OSError, subprocess.TimeoutExpired):
            return 1
    return act


def watch(path, probe_local, probe_z8, act, clock=time.time, sleep=time.sleep, tick=TICK, grace=GRACE, z8_every=Z8_EVERY,
          steps=None, log=print):
    """The loop: read the file, one step, write what changed, act when told, sleep a tick. `steps` bounds it (tests);
    None runs until killed. A failed action is written as the state's error and want is cleared (no endless retry)."""
    sw = Switcher(grace, z8_every)
    n = 0
    while steps is None or n < steps:
        n += 1
        st = read_state(path)
        st2, action = sw.step(st, clock(), probe_local, probe_z8)
        if st2 != st:
            write_state(path, st2)   # before acting: a watcher restarted mid-outage keeps the count
        if action:
            to, reason = action
            log(f"afos-here: → {to} ({reason})")
            rc = act(to, reason, st2)
            if rc != 0:
                st3 = read_state(path)
                st3.update(want=None, error=st3.get("error") or f"could not switch to {to} (rc {rc})")
                write_state(path, st3)
                log(f"afos-here: switch to {to} failed (rc {rc})")
                sleep(max(tick, 30.0))
                continue
        if steps is None or n < steps:
            sleep(tick)


def _value(text):
    if text == "null":
        return None
    if text == "now":
        return time.time()
    if text in ("true", "false"):
        return text == "true"
    try:
        return float(text) if "." in text else int(text)
    except ValueError:
        return text


def main(argv=None):
    ap = argparse.ArgumentParser(prog="aos.here", description="the fallback switch's state (CFG-1302 S2)")
    ap.add_argument("verb", choices=("get", "set", "request", "watch"))
    ap.add_argument("args", nargs="*")
    ap.add_argument("--state", default=os.environ.get("AFOS_HERE_STATE") or default_path(os.path.expanduser("~")))
    ap.add_argument("--local-url", default="http://127.0.0.1:8431/api/here")
    ap.add_argument("--ssh", default="ssh")
    ap.add_argument("--host", default="z8")
    ap.add_argument("--z8-cmd", default=Z8_PROBE_CMD)
    ap.add_argument("--script", default=os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "tools", "afos-here.sh"))
    ap.add_argument("--tick", type=float, default=TICK)
    ap.add_argument("--grace", type=float, default=GRACE)
    ap.add_argument("--once", action="store_true")
    a = ap.parse_intermixed_args(argv)   # `set --state p mode=z8 …`: the assignments after the options
    if a.verb == "get":
        print(json.dumps(read_state(a.state), indent=1, sort_keys=True))
    elif a.verb == "set":
        st = read_state(a.state)
        for kv in a.args:
            if "=" not in kv:
                ap.error(f"expected key=value, got {kv!r}")
            k, v = kv.split("=", 1)
            st[k] = _value(v)
        write_state(a.state, st)
        print(json.dumps(st, indent=1, sort_keys=True))
    elif a.verb == "request":
        if len(a.args) != 1 or a.args[0] not in MODES:
            ap.error("request z8|local")
        print(json.dumps(request(a.state, a.args[0]), indent=1, sort_keys=True))
    else:
        watch(a.state, http_probe(a.local_url), ssh_probe(a.ssh, a.host, a.z8_cmd), script_actor(a.script),
              tick=a.tick, grace=a.grace, steps=1 if a.once else None, log=lambda *x: print(*x, flush=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
