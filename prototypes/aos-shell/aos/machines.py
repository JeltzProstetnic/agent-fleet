"""Sessions from several machines (CFG-1321, UN-129 — the DEV: "the afos must be able to show sessions from multiple machines, when
during the transition sessions run here on the wsl machine and other sessions on the z8 simultaneously").

The ONE seam to another machine: a runner that does `ssh -i <dedicated key> <host> <verb>` with ONE JSON object on stdin
against that machine's setup/scripts/afos-remote.sh (the forced command of that key, CFG-1302 S0) and gets ONE JSON object back
— {"ok": true, "rc", "out", "err"} when the verb ran there, so the inner exit code and stderr are read exactly as a local
fleet-session.sh's are (fleet.refusal), {"ok": false, "error"} when the dispatcher refused. ssh's own 255 means the machine
did not answer. Tests replace the runner with a fake; nothing here is reached in single-machine mode.

Config (~/.config/afos/machines.json on the live shell, AOS_MACHINES / --machines elsewhere; absent = single-machine mode,
exactly as before): {"this": "wsl", "start_default": "wsl", "machines": [{"id": "wsl", "label": "WSL"}, {"id": "z8",
"label": "Z8", "host": "z8", "user": "user", "key": "~/.ssh/afos_z8_ed25519"}]}. When AFOS moves to the Z8 only this file
flips (design §2). The DEV's decisions (design §0): a chip on EVERY session, two tabs for the same project on two machines (the
key `project@machine`; a local session keeps its bare project key), an unreachable machine's sessions stay grey until it
answers (input off), typing as local (the gate on the target decides and logs), files copied to the target's inbox (`put`),
Start it offers both machines (default by config), a session outside tmux is read-only, the 3–5 warning counts both.
CFG-1511: a question of a session over there is answered as DATA into the slot its own hook holds — `ask.beat` keeps that
machine's heartbeat young so its hook holds, `ask.gone` forwards the pagehide beacon, `ask.answer` carries the card's body (beat,
gone, answer_slot) — never a key pressed there; the driver's `answer` verb stays for permission dialogs on its screen.
"""
import base64
import json
import os
import re
import subprocess
import threading
import time
from types import SimpleNamespace

from . import fleet, probe
from .dialog import DialogClient

DEFAULT_CONFIG = "~/.config/afos/machines.json"
SNAP_TTL = 4          # s between two snapshot reads of one machine (off the request thread)
VIEW_TTL = 3          # s a remote transcript view is kept
CALL_TIMEOUT = 20     # s for one hop (a send waits for the submit confirmation; a round has its own timeout)
ROUND_TIMEOUT = 250   # s for a whole answer round through the hop (dialog.ROUND_TIMEOUT + the hop)
BEAT_EVERY = 30       # s between two ask.beat hops to one machine (CFG-1511): its hooks read .afos as young for AFD_AFOS_WINDOW s
                      # (150, lib-afd-askslot.sh) — a hidden page beats its own machine once a minute, so 30 s is twice as often
V = 1
_ID = re.compile(r"^[a-z0-9][a-z0-9-]{0,15}$")


class Unreachable(Exception):
    pass


class PutError(Exception):
    pass


def split_key(key):
    """("alpha", "z8") for "alpha@z8"; ("alpha", None) for a bare project (this machine)."""
    if "@" not in (key or ""):
        return key, None
    p, _, m = key.rpartition("@")
    return p, m


def load_config(path):
    """The validated machines config, or None (single-machine mode): no file, unreadable, or not the shape above."""
    if not path:
        return None
    try:
        with open(os.path.expanduser(path), encoding="utf-8") as fh:
            c = json.load(fh)
    except (OSError, ValueError):
        return None
    if not isinstance(c, dict) or not isinstance(c.get("machines"), list) or not isinstance(c.get("this"), str):
        return None
    ms = []
    for m in c["machines"]:
        if not isinstance(m, dict) or not isinstance(m.get("id"), str) or not _ID.fullmatch(m["id"]) or not isinstance(m.get("label"), str) or not m["label"].strip():
            return None
        if m["id"] != c["this"] and not isinstance(m.get("host"), str):
            return None
        ms.append({k: m[k] for k in ("id", "label", "host", "user", "key") if isinstance(m.get(k), str)})
        if m.get("pc") is True:   # CFG-1302 S1: the Windows PC whose helpers AFOS on another machine calls over the key
            ms[-1]["pc"] = True
    ids = [m["id"] for m in ms]
    if c["this"] not in ids or len(set(ids)) != len(ids):
        return None
    start = c.get("start_default")
    out = {"this": c["this"], "start_default": start if start in ids else c["this"], "machines": ms}
    # the machine whose coordinator session the Home tab IS (AFOS on the Z8, the owner's coordinator on WSL); one of ours, else
    # dropped — absent means this machine's, as before
    if isinstance(c.get("coordinator"), str) and c["coordinator"] in ids:
        out["coordinator"] = c["coordinator"]
    return out


def pc_of(cfg):
    """The id of the OTHER machine flagged `"pc": true` — the Windows PC whose helpers the remote-windows platform calls over
    the key (CFG-1302 S1) — or None (no config, no flag, or the flag on this machine itself)."""
    if not cfg:
        return None
    return next((m["id"] for m in cfg["machines"] if m.get("pc") is True and m["id"] != cfg["this"]), None)


def ssh_argv(m, verb):
    """The hop: BatchMode (no prompt ever), 3 s connect, only the dedicated key, the verb as the whole remote command."""
    argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "IdentitiesOnly=yes"]
    if m.get("key"):
        argv += ["-i", os.path.expanduser(m["key"])]
    return argv + [f"{m['user']}@{m['host']}" if m.get("user") else m["host"], verb]


def hop_timeout(verb, payload):
    """How long one hop may take: a round through the driver has its own waits, a put grows with the file, the rest is short."""
    if verb == "answer":
        return ROUND_TIMEOUT
    if verb == "put" or (verb == "win.file" and "data" in payload):   # win.file write (CFG-1507 C4): a document back to the PC
        return max(CALL_TIMEOUT, len(str(payload.get("data", ""))) // 200_000 + 10)
    if verb == "win.apps":   # apps.ps1 reads every shortcut and icon: up to 90 s (aos/apps.py)
        return 100
    if verb == "win.recent":   # recent.ps1: up to 40 s
        return 45
    if verb.startswith("win."):   # a helper with its own PowerShell start (dock-owner, afos-content, office-dock compiles C#)
        return 30
    return CALL_TIMEOUT


def ssh_runner():
    def run(m, verb, payload):
        timeout = hop_timeout(verb, payload)
        try:
            r = subprocess.run(ssh_argv(m, verb), input=json.dumps(payload), capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            return None, "", f"{m['label']} did not answer within {timeout} s"
        except OSError as e:
            return None, "", f"ssh could not run ({e})"
        return r.returncode, r.stdout, r.stderr
    return run


def list_failure(data):
    """(why, seconds | None) when a snapshot says its own `fleet-session.sh list` failed or timed out (CFG-1766: `probe.ok`
    false; a snapshot from before it: no session and the list's own error first), else None."""
    pr = data.get("probe")
    if isinstance(pr, dict):
        if pr.get("ok") is not False:
            return None
        took = pr.get("s") if isinstance(pr.get("s"), (int, float)) else None
        return str(pr.get("why") or "the session list failed"), took
    errs = [str(e) for e in data.get("errors") or [] if str(e).startswith("fleet-session.sh list")]
    return (errs[0][:probe.WHY_MAX], None) if errs and not data.get("sessions") else None


class Machines:
    def __init__(self, config, runner=None, now=time.time, log=None):
        self.cfg, self.run, self.now = config, runner or (lambda m, v, p: (None, "", "no runner")), now
        self.log = log   # CFG-1766: where a failed snapshot's line goes (None: the server log, aos/probe.py)
        self._probes = {}   # machine id → probe.Probe: a failed or slow snapshot keeps that machine's last sessions, marked
        self.enabled = bool(config)
        self.this = config["this"] if config else None
        self._snap = {}   # machine id → {"data": the last good snapshot | None, "up": True | False | None, "since": epoch down | None, "why"}
        self._beat_at = {}   # machine id → when ask.beat last went there (CFG-1511)
        self._hop_locks, self._hop_seq, self._beat_issued = {}, {}, {}   # one ask.* hop at a time per machine, in the order issued
        self._lock = threading.Lock()

    # ---- the config ----
    @property
    def remote(self):
        return [m for m in (self.cfg or {}).get("machines", []) if m["id"] != self.this]

    def machine(self, mid):
        return next((m for m in (self.cfg or {}).get("machines", []) if m["id"] == mid), None)

    def label(self, mid):
        m = self.machine(mid)
        return m["label"] if m else (mid or "")

    def is_remote(self, key):
        mid = split_key(key)[1]
        return bool(self.enabled and mid and mid != self.this and self.machine(mid))

    def key(self, project, mid):
        return project if mid in (None, self.this) or not self.enabled else f"{project}@{mid}"

    def start_target(self, want):
        """The machine a Start it goes to: the page's pick when it is one of ours, else the config's default."""
        return want if want and self.machine(want) else (self.cfg or {}).get("start_default", self.this)

    # ---- the hop ----
    def call(self, mid, verb, payload):
        """The dispatcher's answer as a dict. Unreachable when the machine does not answer (ssh 255, a timeout, no ssh);
        RuntimeError when it answered something that is not the dispatcher's JSON."""
        m = self.machine(mid)
        if not m:
            raise RuntimeError(f"no machine {mid!r} in the config")
        rc, out, err = self.run(m, verb, payload)
        if rc is None or rc == 255:
            raise Unreachable((err or "").strip().splitlines()[-1] if (err or "").strip() else f"{m['label']} did not answer")
        try:
            j = json.loads(out)
        except ValueError:
            raise RuntimeError(f"{m['label']} answered something that is not afos-remote.sh's JSON (rc {rc}): {(err or out).strip()[:120]}")
        if not isinstance(j, dict) or "ok" not in j:
            raise RuntimeError(f"{m['label']}: malformed answer")
        return j

    def result(self, mid, verb, payload):
        """(rc, stdout, stderr) of the implementation on the other machine, as a local subprocess would give them: 255 when
        unreachable, 1 with the dispatcher's reason when it refused the call."""
        try:
            j = self.call(mid, verb, payload)
        except Unreachable as e:
            return 255, "", f"{self.label(mid)} is unreachable ({e})"
        except RuntimeError as e:
            return 1, "", str(e)
        if not j.get("ok"):
            return 1, "", f"{self.label(mid)} refused the call: {j.get('error')}"
        return int(j.get("rc", 1)), str(j.get("out") or ""), str(j.get("err") or "")

    # ---- the snapshot ----
    def refresh(self, mid, names):
        """One snapshot read of a machine, recorded: up (and its sessions) or down since when (the last sessions kept)."""
        rec = self._snap.setdefault(mid, {"data": None, "up": None, "since": None, "why": None})
        t0 = time.monotonic()
        try:
            j = self.call(mid, "snapshot", {"names": names or {}})
            if not j.get("ok") or int(j.get("rc", 1)) != 0:
                raise RuntimeError(j.get("error") or f"snapshot exited {j.get('rc')}: {(j.get('err') or '')[-120:]}")
            data = json.loads(j["out"])
            if not isinstance(data, dict) or not isinstance(data.get("sessions"), list):
                raise RuntimeError("snapshot is not the envelope")
            if data.get("v") != V:
                raise RuntimeError(f"{self.label(mid)}: update cfg-agent-fleet there (snapshot v{data.get('v')}, this AFOS reads v{V})")
        except (Unreachable, RuntimeError, ValueError) as e:
            with self._lock:
                if rec["up"] is not False:
                    rec["since"] = self.now()
                rec.update(up=False, why=str(e))
            self._probe(mid).failed(self._why(mid, str(e)), time.monotonic() - t0)   # its last sessions stay (grey), marked
            return rec
        secs, listed = time.monotonic() - t0, list_failure(data)
        if listed:   # CFG-1766: the machine answered, its own session list did not — that says nothing about its sessions
            why, took = listed
            self._probe(mid).failed(self._why(mid, why), took if took is not None else secs)
            data = dict(data, sessions=(rec["data"] or {}).get("sessions") or [])   # the last good ones; its night and jobs are new
        else:
            self._probe(mid).ok(data["sessions"], secs)
        with self._lock:
            rec.update(data=data, up=True, since=None, why=None)
        return rec

    def _probe(self, mid):
        with self._lock:
            if mid not in self._probes:
                self._probes[mid] = probe.Probe(f"{self.label(mid)} snapshot", log=self.log, now=self.now)
            return self._probes[mid]

    def _why(self, mid, why):
        lab = self.label(mid)
        return why if why.startswith(lab + ":") else f"{lab}: {why}"

    def stale(self, mid):
        """CFG-1766: None while that machine's last snapshot read answered with its list; else the mark (aos/probe.py) its kept
        sessions carry — "status unknown — probe slow (<why>)"."""
        p = self._probes.get(mid)
        return p.mark() if p else None

    def snapshot(self, mid):
        return self._snap.get(mid) or {"data": None, "up": None, "since": None, "why": None}

    def remote_tasks(self):
        """Every other machine's GPI jobs from its last good snapshot, each tagged with its machine (CFG-1654)."""
        return [dict(j, machine=m["id"]) for m in self.remote for j in (self.night(m["id"]) or {}).get("tasks") or [] if isinstance(j, dict)]

    def night(self, mid):
        """That machine's care line, DND and AFK from its last good snapshot (CFG-1654); None when it has none (unread yet, or a
        session_snapshot.py from before CFG-1654) — then care reads off, never an error."""
        n = (self.snapshot(mid)["data"] or {}).get("night")
        return n if isinstance(n, dict) else None

    def session(self, mid, project):
        """The last snapshot's entry of that project on that machine, or None."""
        data = self.snapshot(mid)["data"] or {}
        return next((s for s in data.get("sessions", []) if s.get("project") == project), None)

    def question_now(self, mid, project):
        """The open AskUserQuestion of that session read AGAIN now (one hop), so an answer is typed only to the round that is up."""
        try:
            j = self.call(mid, "snapshot", {"names": {}})
            data = json.loads(j["out"]) if j.get("ok") and int(j.get("rc", 1)) == 0 else {}
        except (Unreachable, RuntimeError, ValueError, KeyError):
            return None
        s = next((s for s in (data.get("sessions") or []) if s.get("project") == project), None)
        return (s or {}).get("dialog") or None

    # ---- the ask slot over the hop (CFG-1511): a question HELD there is answered from here as data, never typed ----
    def beat_due(self, mid):
        """True when another machine of ours has not had ask.beat for BEAT_EVERY s."""
        if mid in (None, self.this) or not self.machine(mid):
            return False
        with self._lock:
            return self.now() - self._beat_at.get(mid, 0.0) >= BEAT_EVERY

    def _hop_lock(self, mid):
        """The one lock the ask.* hops to a machine take: a beat and a gone issued close together never land reordered."""
        with self._lock:
            return self._hop_locks.setdefault(mid, threading.Lock())

    def _issue(self, mid):
        """The next issue number for a machine's ask.* hops — what tells a stale gone from a current one."""
        with self._lock:
            self._hop_seq[mid] = self._hop_seq.get(mid, 0) + 1
            return self._hop_seq[mid]

    def beat(self, mid):
        """The AFOS page's heartbeat for THAT machine's hooks: `ask.beat` touches their .afos there, so a question asked there is
        HELD for this card (afd-ask.sh reads the same file there as here). At most every BEAT_EVERY s per machine; True when a beat
        went and the machine took it, False when none was due or it did not answer (never a raise). The hop waits for any gone or
        beat to that machine still in flight."""
        if not self.beat_due(mid):
            return False
        with self._lock:
            self._beat_at[mid] = self.now()
            self._hop_seq[mid] = self._beat_issued[mid] = self._hop_seq.get(mid, 0) + 1
        with self._hop_lock(mid):
            return self.result(mid, "ask.beat", {})[0] == 0

    def gone(self, mid):
        """The page's pagehide beacon, forwarded (`ask.gone`): "no viewer" there, as here — a held question stays held (CFG-1503).
        The next poll beats again at once. Serialised with the beats: a gone that a beat was issued AFTER (a reloaded page polled
        before this hop ran) is dropped, never sent — otherwise it would undo that beat and leave the machine without a heartbeat
        for BEAT_EVERY s while a page is open."""
        issued = self._issue(mid)
        with self._hop_lock(mid):
            if self._beat_issued.get(mid, 0) > issued:
                return False
            with self._lock:
                self._beat_at.pop(mid, None)
            return self.result(mid, "ask.gone", {})[0] == 0

    def answer_slot(self, mid, sid, qid, body, verb="ask.answer"):
        """The card's answer for a question HELD on that machine, as data: `ask.answer` with the sid, the id and the body (answers |
        decline | chat) — or `perm.answer` for a permission request held there (CFG-1542 S4: {"permission": {allow | deny}}). The
        askslot CLI there checks it against the slot and waits for the hook's take exactly as the local card's answer is checked
        (aos/askslot.AskSlots.answer), and its JSON comes back as it is: {"ok": true} | {"ok": false, "why", "error"} —
        "unreachable" when the machine did not answer, "hop" when the dispatcher or the CLI refused or gave no JSON."""
        rc, out, err = self.result(mid, verb, {"sid": sid, "id": qid, **body})
        if rc == 255:
            return {"ok": False, "why": "unreachable", "error": (err or "").strip() or f"{self.label(mid)} is unreachable — nothing sent"}
        try:
            j = json.loads(out)
        except ValueError:
            j = None
        if not isinstance(j, dict) or "ok" not in j:
            last = next((l for l in reversed((err or out or "").splitlines()) if l.strip()), f"{self.label(mid)} gave no answer for the slot")
            return {"ok": False, "why": "hop", "error": last.strip()}
        if not j.get("ok"):
            return {"ok": False, "why": j.get("why") or "hop", "error": j.get("error") or "the answer did not reach the session"}
        return {"ok": True}

    def remote_sessions(self, names, background, default_persona="persona:coordinator"):
        """{project@machine: entry} for every session of every other machine, each entry shaped like a local one in
        fleet_state (plus machine, reachable, drivable and the snapshot's own fields). `background` is App._background: the
        read runs off the request thread, the page gets the last answer."""
        out = {}
        for m in self.remote:
            background(f"snap-{m['id']}", SNAP_TTL, lambda mid=m["id"]: self.refresh(mid, names))
            rec, stale = self.snapshot(m["id"]), self.stale(m["id"])
            for s in (rec["data"] or {}).get("sessions", []):
                out[f"{s['project']}@{m['id']}"] = self._entry(m["id"], s, rec["up"] is True, default_persona, stale)
        return out

    @staticmethod
    def _entry(mid, s, up, default_persona, stale=None):
        # CFG-1766: `stale` — kept from the last good snapshot while that machine's probe fails
        return {"live": True, "stale": stale, "loop": None, "care": s.get("care") is True, "caretaker": s.get("caretaker") is True, "ctx": s.get("ctx"), "parked": [], "autocls": None,
                "idle_s": s.get("idle_s"), "question": bool(s.get("question")),
                "persona": f"persona:{s['persona']}" if s.get("persona") else default_persona, "state": "off", "asked_at": s.get("asked_at"),
                "sid": s.get("sid"), "_status": s.get("status"), "machine": mid, "reachable": up, "drivable": bool(s.get("drivable")),
                "project": s.get("project"), "pid": s.get("pid"), "status": s.get("status"), "context": s.get("context"),
                "confidential": bool(s.get("confidential")), "dialog": s.get("dialog"), "statusline": s.get("statusline"),
                "worktree": s.get("worktree"),   # CFG-1531: runs in a worktree of its project there
                "wait": s.get("wait") if isinstance(s.get("wait"), dict) else None}   # CFG-1756: its workflow wait, as read there

    @staticmethod
    def remote_live(entries):
        """{key: {status, pid, context}} — the remote entries as the session list has local ones."""
        return {k: {"status": e["status"], "pid": e["pid"], "context": e["context"]} for k, e in entries.items() if e.get("machine")}

    def live_counts(self, sessions):
        """(live sessions on every machine together, {machine: its count}) — the 3–5 warning counts both (Q-1321-10)."""
        live = [s for s in sessions.values() if s.get("live")]
        by = {}
        if self.enabled:
            for s in live:
                mid = s.get("machine") or self.this
                by[mid] = by.get(mid, 0) + 1
        return len(live), by

    def view(self):
        if not self.enabled:
            return {"multi": False}
        rows = []
        for m in self.cfg["machines"]:
            if m["id"] == self.this:
                rows.append({"id": m["id"], "label": m["label"], "up": True, "since": None})
                continue
            rec = self.snapshot(m["id"])
            row = {"id": m["id"], "label": m["label"], "up": rec["up"], "since": rec["since"]}
            if rec.get("why") and rec["up"] is False:
                row["why"] = rec["why"]
            rows.append(row)
        return {"multi": True, "this": self.this, "start_default": self.cfg["start_default"], "list": rows}

    # ---- views and files ----
    def transcript_view(self, mid, project, pid, kind):
        """The messages of a remote session (the `view` verb), [] when the machine has none to give."""
        rc, out, _ = self.result(mid, "view", {"project": project, **({"pid": pid} if pid else {}), "kind": kind})
        if rc != 0:
            return None
        try:
            j = json.loads(out)
        except ValueError:
            return None
        return j.get("messages") if isinstance(j, dict) and isinstance(j.get("messages"), list) else None

    def put(self, mid, name, path):
        """Copy one local file into that machine's AFOS inbox (the `put` verb); the path there. PutError says why not."""
        try:
            with open(path, "rb") as fh:
                data = fh.read()
        except OSError as e:
            raise PutError(f"{name} could not be read here ({e.strerror or e})")
        try:
            j = self.call(mid, "put", {"name": name, "data": base64.b64encode(data).decode("ascii")})
        except Unreachable as e:
            raise PutError(f"{self.label(mid)} is unreachable — {name} was not copied ({e})")
        except RuntimeError as e:
            raise PutError(str(e))
        if not j.get("ok") or not isinstance(j.get("path"), str):
            raise PutError(f"{self.label(mid)} did not take {name}: {j.get('error') or 'no path given'}")
        return j["path"]

    def remote_files(self, mid, files):
        """The message's attachments as the remote session will find them: every file copied to that machine's inbox (its path
        there), a link as it is. None when the machine is unreachable (nothing copied); PutError for a folder or a refusal."""
        out = []
        for f in files or []:
            if f.get("url") and not f.get("path"):
                out.append(f)
                continue
            if f.get("kind") == "folder":
                raise PutError(f"a folder ({f.get('name')}) cannot be copied to {self.label(mid)} — attach its files")
            try:
                out.append({**f, "path": self.put(mid, f.get("name") or os.path.basename(f["path"]), f["path"])})
            except PutError as e:
                if "unreachable" in str(e):
                    return None
                raise
        return out


class RemoteFleetClient(fleet.FleetClient):
    """fleet.FleetClient over the hop: the same deliver() / start() contract, the inner rc and stderr from the other machine;
    ssh 255 → why "unreachable" (design §4.6), never "not-running"."""
    def __init__(self, machines, mid, project):
        super().__init__("", project)
        self.m, self.mid = machines, mid

    def _call(self, *args, late=None):   # late: the hop has its own timeout (CALL_TIMEOUT → "unreachable"), no late verdict yet
        if args[:1] == ("send",) and len(args) == 5 and args[3] == "--ordered":
            return self.m.result(self.mid, "send", {"project": args[1], "text": args[2], "ordered": args[4]})
        if args[:1] == ("start",) and len(args) == 4 and args[2] == "--ordered":
            return self.m.result(self.mid, "start", {"project": args[1], "ordered": args[3]})
        if args[:1] == ("stop",) and len(args) == 4 and args[2] == "--ordered":
            return self.m.result(self.mid, "stop", {"project": args[1], "ordered": args[3]})
        return None, "", f"{args[0] if args else '?'} is not done over the hop (the snapshot carries it)"

    def deliver(self, text, ordered=None):
        r = super().deliver(text, ordered)
        if r["rc"] == 255:
            r["why"] = "unreachable"
        return r


class RemoteDialogClient(DialogClient):
    """dialog.DialogClient over the hop: every driver call (`<pid> dialog`, `answer`, `answer-all`, `decline`, `chat-about`,
    `answer-dialog`) goes as the `answer` verb; the words stay pinned to their question as locally."""
    def __init__(self, machines, mid):
        super().__init__("")
        self.m, self.mid = machines, mid

    def _run(self, *args, timeout=None):
        if len(args) < 2:
            return None
        rc, out, err = self.m.result(self.mid, "answer", {"pid": int(args[0]), "action": str(args[1]), "args": [str(a) for a in args[2:]]})
        if rc == 255:
            return None
        return SimpleNamespace(returncode=rc, stdout=out, stderr=err)
