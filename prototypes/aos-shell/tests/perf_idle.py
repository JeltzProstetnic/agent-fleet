"""CFG-1392 (the DEV 2026-12-09: "thats a lot of gpu for a few animated spinners and gifs... is this normal or do we have a
performance issue?"): what AFOS costs while nobody touches it — a repeatable measurement, NOT part of the normal suite (it runs
for a minute or more; the file name keeps pytest from collecting it).

A test server on a realistic fixture desk (never the user's sessions or files): eight live sessions (busy, idle, one at a
question, one waiting for the GPU), the Coordinator's chat with a page of conversation and two running subagents, three tmux
jobs with progress, a lit meeting in the calendar, the docked browser with three sites (its mirror faked in the page, the
extension is not here), and the live projects' animated GIFs under the fixture's own map (every desk project, the Start button
and the Companion's face, onto the GIF files in turn). tests/perf.check.mjs loads it in headless Chrome at the DEV's screen
(5120 x 1440 physical px at Chrome zoom 80 %: a 6400 x 1800 CSS viewport at device scale 0.8), lets it settle, then records for N seconds:
the CDP Performance metrics' deltas (layouts, style recalcs and their durations, script and task time), a trace's counts of
paints, raster tasks, layer-tree updates and frames drawn, and the DOM nodes each poll touched (a MutationObserver). It prints
one JSON line of the measured counts.

Usage: /usr/bin/python3 tests/perf_idle.py [--seconds 60] [--tab coordinator|dock] [--layout columns|mosaic]
                                            [--view chat|console] [--hidden] [--churn S] [--agif-dir DIR] [--trace FILE]
  --agif-dir: the animated GIFs to serve (default: assets/agif of this checkout, else of ~/cfg-agent-fleet, read only;
  without either, no GIFs — the line says so). --churn 20: the busy sessions' context grows every 20 s, as real ones do.
The key counts: trace.ImageDecodeTask / RasterTask (ms of decoding and rastering — the GIFs), trace.DrawFrame (frames
drawn), perf.* (the main thread), mutations.total (DOM nodes the polls touched), polls (fetches while recording).
"""
import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

HERE =os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path[:0] = [HERE, ROOT]

import server  # noqa: E402
from aos import calendar  # noqa: E402
from test_agents import ISO, agent_call, launched, line, tool_step  # noqa: E402
from test_pstate import STUB, hook, reply, user  # noqa: E402

# name: (pid, status) — the Coordinator busy, a mix of busy and idle, lab at a question, simopt in the GPU queue
SESSIONS = {"cfg-agent-fleet": (11, "busy"), "alpha": (21, "busy"), "eMotion": (31, "idle"), "life": (41, "busy"),
            "work": (51, "idle"), "lab": (61, "busy"), "simopt": (71, "idle"), "voice": (81, "busy")}
IDLE = ["social", "institute", "music", "scifi", "pdp", "infrastructure"]   # projects without a session
WD = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]


def agif_dir(given=None):
    for d in (given, os.path.join(ROOT, "assets", "agif"), os.path.expanduser("~/cfg-agent-fleet/prototypes/aos-shell/assets/agif")):
        if d and os.path.isdir(d) and any(f.endswith(".gif") for f in os.listdir(d)):
            return d
    return None


def agenda_for(today, now_hm):
    """schedule.py agenda's text: today a meeting running now (lit), one later, the rest of the week a few each day."""
    h = now_hm[0]
    today_ev = [f"{max(0, h - 1):02d}:00–{min(23, h + 1):02d}:00  Running review (Teams)", f"{min(22, h + 2):02d}:00–{min(23, h + 3):02d}:00  Vendor call",
                "all day      Holiday somewhere"]

    def run(argv):
        n = int(argv[argv.index("--days") + 1]) if "--days" in argv else 7
        first = datetime.date.fromisoformat(argv[argv.index("--from") + 1]) if "--from" in argv else today
        out = []
        for i in range(n):
            d = first + datetime.timedelta(days=i)
            out.append(f"{WD[d.weekday()]} {d:%d.%m.%Y}")
            ev = today_ev if d == today else ([f"09:00–10:00  Standup {d.day}", f"13:00–14:30  Workshop {d.day}"] if d.weekday() < 5 else [])
            out += [f"  {e}" for e in ev] or ["  (nothing)"]
        return 0, "\n".join(out) + "\n", ""
    return run


def _chat(n, now):
    """a page of conversation: the hook, then n exchanges with a table and code now and then"""
    ev = [hook("Coordinator")]
    for i in range(n):
        t = now - (n - i) * 90
        ev.append(dict(user(f"question {i}: what about item CFG-{1300 + i}?"), timestamp=ISO(t)))
        body = f"**Coordinator** — answer {i}. The `thing` is done; next is item {i + 1}."
        if i % 4 == 0:
            body += "\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
        ev.append(reply(body, ts=ISO(t + 30)))
    return "".join(line(e) for e in ev)


# what the fixture's own GIF map names (an installation's assets/active-gifs.json names its own projects): every desk
# project, the Start button, and the Companion — a persona whose face is an animated GIF
GIF_KEYS = [*SESSIONS, *IDLE, "ui:start", "persona:companion"]


def tiny_gifs(folder):
    """small two-frame GIFs, one for every key the fixture's map names (tests: no files of the user's needed)"""
    from PIL import Image
    os.makedirs(folder, exist_ok=True)
    for i in range(len(GIF_KEYS)):
        a, b = Image.new("RGB", (24, 24), (200, 80, 40)), Image.new("RGB", (24, 24), (40, 80, 200))
        a.save(os.path.join(folder, f"g{i:02d}.gif"), "GIF", save_all=True, append_images=[b], duration=[200, 200], loop=0)
    return folder


def gif_map(tmp, folder):
    """the fixture's map key → GIF file, written into tmp: GIF_KEYS onto the folder's .gif files in turn (none: an empty map)"""
    files = sorted(f for f in os.listdir(folder) if f.endswith(".gif")) if folder and os.path.isdir(folder) else []
    path = Path(tmp) / "active-gifs.json"
    path.write_text(json.dumps({k: files[i % len(files)] for i, k in enumerate(GIF_KEYS)} if files else {}))
    return str(path)


def build(tmp, gifs=None, mp=None, calm=False):
    """the fixture desk in tmp; returns (Config, the patches the App needs) — start() serves it. gifs: a folder of GIFs,
    "tiny" for generated ones, None for the installation's own (assets/agif) when there; mp: a pytest MonkeyPatch for the environment; calm:
    no agents, no jobs, no GPU queue, no question (with every session idle: nothing works or waits)."""
    tmp = Path(tmp)
    mp.setenv("STUB", str(tmp))
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        mp.delenv(k, raising=False)
    fs = tmp / "fs.sh"
    fs.write_text(STUB)
    fs.chmod(0o755)
    (tmp / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context {20 + 7 * i} %\n" for i, (n, (pid, st)) in enumerate(SESSIONS.items())))
    fleet = tmp / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True, exist_ok=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n\n| Name | Notes |\n|---|---|\n| Anna Test | friend |\n| Bert Test | cousin |\n")
    names = [*SESSIONS, *IDLE]
    rows = "".join(f"| {n} | P{1 + i % 3} | — | `~/{n}` | x | w | code | active | n |\n" for i, n in enumerate(names))
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in names:
        (tmp / n).mkdir(exist_ok=True)
    now = int(time.time())
    cc = tmp / "cc" / "projects"
    trs = {}
    for n, (pid, _) in SESSIONS.items():
        d = cc / f"-{n}"
        d.mkdir(parents=True, exist_ok=True)
        trs[pid] = d / "sid.jsonl"
        trs[pid].write_text("".join(line(e) for e in (hook("Coordinator"), user("go"), reply("**Coordinator** — on it.", ts=ISO(now - 120)))))
    # the Coordinator: a page of conversation and two subagents running (written to a second ago, so they stay running)
    co = trs[11]
    body = _chat(14, now)
    sub = co.parent / "sid" / "subagents"
    sub.mkdir(parents=True, exist_ok=True)
    for aid, kind, label, tid in () if calm else (("aaa", "fable", "CFG-1392 AFOS idle GPU", "toolu_A"), ("bbb", "Explore", "find the poll timers", "toolu_B")):
        body += agent_call(tid, label, kind, now - 600) + launched(tid, aid, now - 600)
        (sub / f"agent-{aid}.meta.json").write_text(json.dumps({"agentType": kind, "description": label, "toolUseId": tid, "spawnDepth": 1}))
        j = sub / f"agent-{aid}.jsonl"
        j.write_text(line({"type": "user", "timestamp": ISO(now - 599), "message": {"role": "user", "content": "brief"}}) + tool_step("pytest -q", now - 5))
    co.write_text(body)
    # lab at a question (the pinned card in every tab, the ? on its tab and tile)
    q = {"type": "assistant", "timestamp": ISO(now - 300), "message": {"content": [{"type": "tool_use", "id": "toolu_cru", "name": "AskUserQuestion",
         "input": {"questions": [{"question": "Run the long sweep tonight?", "header": "Sweep", "multiSelect": False,
                                  "options": [{"label": "Yes", "description": "tonight"}, {"label": "No", "description": "later"}]}]}}]}}
    if not calm:
        trs[61].write_text("".join(line(e) for e in (hook("Coordinator"), user("go"), q)))
    # three tmux jobs with progress, one GPU lease running and simopt waiting for the card
    (tmp / ".claude").mkdir(exist_ok=True)
    (tmp / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "voice": {"label": "Voice batch alpha", "pct": 35, "detail": "IndexTTS-2", "tmux_session": "voice", "started": now - 900},
        "lane": {"label": "lab sweep", "pct": 70, "tmux_session": "lane", "started": now - 2000},
        "svc": {"label": "aos-shell prototype :8441", "kind": "service", "tmux_session": "svc", "started": now - 99}}}))
    table = {"voice": {"project": "alpha", "path": str(tmp / "alpha")}, "lane": {"project": "lab", "path": str(tmp / "lab")},
             "svc": {"project": "cfg-agent-fleet", "path": str(tmp / "cfg-agent-fleet")}}
    lease = {"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": now * 1000,
             "active": [{"project": "alpha", "job": "voice", "amount": 8700, "granted_at": (now - 900) * 1000}],
             "queue": [{"project": "simopt", "job": "sweep", "amount": 18420, "position": 1}]}
    if calm:   # nothing works, nothing waits: no lease, no queue, no job
        lease = {"capacity": 18420, "used": 0, "free": 18420, "unit": "MiB", "server_now": now * 1000, "active": [], "queue": []}
        table = {}
    gdir = tiny_gifs(str(tmp / "agif")) if gifs == "tiny" else agif_dir(gifs)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp), state_dir=str(tmp / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs), agif_dir=gdir or str(tmp / "no-gifs"),
                        agif_map=gif_map(tmp, gdir))
    # the records as Claude Code writes them: an idle one says since when (statusUpdatedAt), so its idle_s grows every poll
    # (the page shows it in whole minutes: 600 s ago, so a test of a minute or less stays inside one); the status is the
    # list's at that moment, so a test (or --idle) can change it by rewriting list.txt
    def status_of(pid):
        for ln in (tmp / "list.txt").read_text().splitlines():
            m = re.match(r"^\S+: (\w+), pid (\d+),", ln)
            if m and int(m.group(2)) == pid:
                return m.group(1)
        return "idle"
    patches = {"session_record": lambda pid: {"status": status_of(pid), "sessionId": f"s-{pid}",
                                              "startedAt": (now - 3600) * 1000, "statusUpdatedAt": (now - 600) * 1000},
               "transcript_for": lambda pid: str(trs[pid]) if pid in trs else None,
               "tmux_live": lambda: set(table), "tmux_projects": lambda: table, "lease_raw": lambda: lease}
    return cfg, patches, gdir


def start(tmp, gifs=None, mp=None, calm=False):
    """serve the fixture desk; returns {"base", "stop", "gifs", "list"} (list: the session list file the stub reads). mp: a
    pytest MonkeyPatch (a test's own); without one, this makes one and stop() undoes it"""
    own = mp is None
    mp = mp or pytest.MonkeyPatch()
    cfg, patches, gdir = build(tmp, gifs, mp, calm)
    today = datetime.date.today()
    hm = (datetime.datetime.now().hour, datetime.datetime.now().minute)
    mp.setattr(server, "Agenda", lambda *a, **k: calendar.Agenda(runner=agenda_for(today, hm), script="/fixture/schedule.py"))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    for k, v in patches.items():
        setattr(app, k, v)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()

    def stop():
        httpd.shutdown()
        if own:
            mp.undo()
    return {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "stop": stop, "gifs": gdir, "list": str(Path(tmp) / "list.txt")}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--seconds", type=int, default=60)
    ap.add_argument("--tab", choices=("coordinator", "dock"), default="coordinator")
    ap.add_argument("--layout", choices=("columns", "mosaic"), default="columns")
    ap.add_argument("--view", choices=("chat", "console"), default="chat")
    ap.add_argument("--hidden", action="store_true", help="the page hidden (minimized / another tab) for the whole recording")
    ap.add_argument("--idle", action="store_true", help="every session idle (none works): the tiles' GIFs stand still")
    ap.add_argument("--calm", action="store_true", help="--idle, and no agents, jobs, GPU queue or question: nothing works or waits")
    ap.add_argument("--churn", type=int, default=0, metavar="S",
                    help="every S seconds the busy sessions' context grows by 1 %% (as real ones do): the desk's tiles and the tabs' "
                         "rings change, so the 60-s reload redraws")
    ap.add_argument("--agif-dir", default=None)
    ap.add_argument("--trace", default="", help="also write the raw trace JSON here")
    a = ap.parse_args(argv)
    if not shutil.which("node"):
        sys.exit("node is needed")
    tmp = tempfile.mkdtemp(prefix="afos-perf-")
    d = start(tmp, a.agif_dir, calm=a.calm)
    if a.idle or a.calm:
        Path(d["list"]).write_text(Path(d["list"]).read_text().replace(": busy,", ": idle,"))
    stop = threading.Event()

    def churn():   # the busy sessions' context grows, as a working session's does
        while not stop.wait(a.churn):
            lines = Path(d["list"]).read_text().splitlines()
            Path(d["list"]).write_text("".join(
                (re.sub(r"context (\d+) %", lambda m: f"context {int(m.group(1)) + 1} %", ln) if ": busy," in ln else ln) + "\n" for ln in lines))
    if a.churn:
        threading.Thread(target=churn, daemon=True).start()
    try:
        r = subprocess.run(["node", os.path.join(HERE, "perf.check.mjs"), d["base"], str(a.seconds), a.tab, a.layout, a.view,
                            "hidden" if a.hidden else "visible", a.trace],
                           capture_output=True, text=True, timeout=a.seconds + 240)
        sys.stderr.write(r.stderr[-4000:])
        if r.returncode:
            sys.exit(r.returncode)
        out = json.loads(r.stdout.strip().splitlines()[-1])
        out["gifs"] = d["gifs"] or "none (no assets/agif found)"
        print(json.dumps(out))
    finally:
        stop.set()
        d["stop"]()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
