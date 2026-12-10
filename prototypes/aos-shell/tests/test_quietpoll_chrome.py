"""CFG-1392 (the DEV 2026-12-09: "thats a lot of gpu for a few animated spinners and gifs... is this normal or do we have a
performance issue?") in a real headless Chrome, offline, on tests/perf_idle.py's fixture desk with small generated GIFs:

- a poll with nothing changed touches no DOM node (every periodic poll and redraw, twice), a changed session is redrawn in
  its own tab marks only;
- the taskbar has no backdrop blur (it was re-blurred on every repaint beneath it, over an already 94 %-opaque bar);
- the chat's tab buttons show the project's static icon, the tiles keep the animated GIF (the DEV: "the tab buttons on the
  chat dont need a downscaled versino of their animated gifs, they can use the non animated icon");
- no background-work count or spinner on a tab button, the open tab's strip still lists them (the DEV: "the background jobs
  with their spinners dont need to be shown in the tab button at all");
- hidden (the DEV: "is there a way to save on compute while afos window is minimized or tab in background"): a minute of
  the page's timers fetches nothing and touches no node; shown again, one refresh of each poll that fell due; the docked
  browser's window is hidden once when the page hides and shown once when it comes back (its one exception: dock-ui.js's
  visibilitychange listener — the window would otherwise stay over whatever the user switched to).
Measured by tests/quietpoll.check.mjs (Playwright's clock: the page's timers run only when it says)."""
import json
import os
import shutil
import subprocess

import pytest

import perf_idle

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    d = perf_idle.start(tmp_path, "tiny", monkeypatch)
    yield d
    d["stop"]()


@pytest.mark.parametrize("view", ["chat", "console"])
def test_quiet_polls_static_tab_icons_no_taskbar_blur_and_nothing_while_hidden(desk, view):
    r = subprocess.run(["node", os.path.join(HERE, "quietpoll.check.mjs"), desk["base"], desk["list"], view],
                       capture_output=True, text=True, timeout=420)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    # every poll with nothing changed: no node touched (the list names what was, per poll and round)
    assert out["quiet"] == {}, out["quiet"]
    # the timers of an idle minute (the DEV: '"250 ms auto-cls tick" WHAT? you check if cls is needed 4 times per second??? and
    # the calendar every second???'): none runs more often than every 4 s with nothing docked, no countdown, no pane and no
    # panel open (before: 250 ms auto-cls, 1 s calendar, 2 s docked-browser look — ~440 callbacks a minute); the calendar
    # waits for the next whole minute; a minute fires few callbacks (the network polls, the minute ones)
    im = out["idleMinute"]
    assert im["periods"] and min(im["periods"]) >= 4000, im
    assert im["calTimer"] is True and im["fired"] <= 60, im
    # the automatic cls's countdown: its 1-s tick runs while one is shown (the seconds count down) and stops after it
    cd = out["countdown"]
    assert cd["before"] == [] and cd["during"] == [1000] and cd["ended"] == [], cd
    assert cd["text"] == "cls 9" and cd["after2s"] == "cls 7", cd
    # a session whose context moved: its tab's ring says so, and only that tab's marks were touched
    c = out["changed"]
    assert c and "61" in c["ring"] and out["before"] and "61" not in out["before"], (out["before"], c)
    assert c["touched"] and all("tab:alpha" in t for t in c["touched"]), c["touched"]
    lk = out["look"]
    assert lk["taskbarBackdrop"] == "none", lk
    # the tab buttons: the projects' static icons, never their GIFs; the tiles keep theirs
    assert len(lk["tabImgs"]) >= 7 and all(s.startswith("/api/art/") for s in lk["tabImgs"]), lk["tabImgs"]
    assert lk["tileGifs"] >= 5, lk
    # no background-work mark on any tab button; the Coordinator's strip lists its two agents and its job
    assert lk["tabBg"] == 0 and len(lk["stripRows"]) >= 2, lk
    # the DEV's pick "Animate only while busy": the working sessions' tiles move (their GIF), the idle one, the one in the GPU
    # queue stand still (the GIF's first frame, a PNG); alpha stops working → its picture changes once (one src write) and
    # stays, the still loads
    an = out["animate"]
    b = an["before"]
    assert all(b[p].endswith(".gif") for p in ("cfg-agent-fleet", "alpha", "life", "voice")), b
    assert all(b[p].endswith(".png") for p in ("eMotion", "work", "simopt")), b
    assert an["swapped"] and an["swapped"]["src"] == "/api/agif/alpha.png", an
    assert an["swapped"]["touched"] == ["attributes[src] area:projects > img"], an["swapped"]["touched"]
    assert an["after"] == [], an["after"]
    assert an["still"] and an["still"]["complete"] and an["still"]["w"] > 0, an["still"]
    # the DEV: "The Start button animates only on mouse over, otherwise it shows the first frame. <the coordinator's> face
    # blinks only while he has a session open, or on mouse over." — any persona whose face is an animated GIF; the fixture's
    # map gives the Companion one (her session: her own chat open as a tab)
    f = out["faces"]
    assert f["start"] == "/api/agif/ui:start.png" and f["startHover"] == "/api/agif/ui:start.gif" and f["startLeft"] == f["start"], f
    still, moving = "/api/agif/persona:companion.png", "/api/agif/persona:companion.gif"
    assert (f["local"], f["localHover"], f["localLeft"]) == (still, moving, still), f
    assert (f["localOpen"], f["localClosed"]) == (moving, still), f
    # hidden: nothing when it hides, nothing for a minute; shown: each poll that fell due once (the fleet state, the open
    # tab's transcript, the desk, the taskbar's apps, the services, the docked browser's tabs), none twice
    # … except the one heartbeat a minute CFG-1395 needs ("AFOS is running"): exactly one request in 65 s hidden, GET
    # /api/afos-alive, from the one timer that runs while hidden
    assert out["atHide"] == [] and out["hiddenReqs"] == ["GET /api/afos-alive"] and out["hiddenMut"] == [0], (out["atHide"], out["hiddenReqs"], out["hiddenMut"])
    assert out["hiddenFired"] == 1, f"timer callbacks in a hidden minute: {out['hiddenFired']} (only the heartbeat runs while hidden)"
    # closing the page: one beacon saying so
    assert out["beacons"] == ['{"gone":true}'], out["beacons"]
    sh = out["shown"]
    assert all(n == 1 for n in sh.values()), sh
    assert {"/api/fleet-state", "/api/state", "/api/apps", "/api/services", "/api/dock"} <= set(sh) and any(p.startswith("/api/session/") for p in sh), sh
    # the docked browser: hidden once when the page hides, nothing else while hidden, shown once when it is back
    assert out["dockHidden"] == ["hide"] and out["dockHiddenOther"] == [] and out["dockShown"] == ["show"], (out["dockHidden"], out["dockHiddenOther"], out["dockShown"])
