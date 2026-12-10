"""CFG-1362 (the DEV 2026-12-08, verbatim: "track: font size settings in console view should be stored per machine, not global") in a
real headless Chrome, offline: three browser profiles — the PC, a Steam Deck, the phone — on one test server (test_console_chrome's
desk) whose state/console.json already holds a look, the value AFOS kept before CFG-1362. Measured by tests/conlocal.check.mjs:
each device starts from the server's value once and keeps it as its own (localStorage on that browser); a size set on one
device shows on that device only, survives its reloads and leaves the server's copy alone; a later change of the server's copy
reaches only a device with nothing of its own; a device reset to the theme stays reset."""
import json
import os
import subprocess

from aos import console
from test_console_chrome import desk, pytestmark  # noqa: F401 — the fixture (waity's console log) and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))
ORANGE, NAVY = "rgb(255, 136, 0)", "rgba(16, 24, 32, 0.4)"
THEME_USER, THEME_BG = "rgb(232, 236, 242)", "rgb(10, 12, 16)"


def test_console_settings_are_kept_per_device_starting_from_the_servers(desk):
    ok, why = console.Store(desk["cfg"].state_dir).set({"size": 18, "user": "#ff8800", "bg": "#101820", "opacity": 0.4})
    assert ok, why
    r = subprocess.run(["node", os.path.join(HERE, "conlocal.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:7000])
    assert out["errors"] == [], out["errors"]
    kept = {"size": 18, "user": "#ff8800", "bg": "#101820"}
    assert out["serverAtStart"] == kept, out["serverAtStart"]
    # the PC: the server's look at first, kept on the PC (the migration); its own size from then on, the server's copy untouched
    assert out["pcFirst"] == {"size": "18px", "user": ORANGE, "bg": NAVY, "kept": kept}, out["pcFirst"]
    assert out["pcSet"] == {"size": "22px", "user": ORANGE, "bg": NAVY, "kept": dict(kept, size=22)}, out["pcSet"]
    assert out["serverAfterPc"] == kept, "a device's change stays on that device"
    # the Deck: the server's look — never the PC's 22 — and its own 12 after
    assert out["deckFirst"] == {"size": "18px", "user": ORANGE, "bg": NAVY, "kept": kept}, out["deckFirst"]
    assert out["deckSet"]["size"] == "12px" and out["deckSet"]["kept"] == dict(kept, size=12), out["deckSet"]
    # back on the PC: its own 22, through reloads, and after the server's copy changed
    assert out["pcReload"]["size"] == "22px" and out["pcReload"]["kept"]["size"] == 22, out["pcReload"]
    assert out["serverChanged"]["ok"] is True and out["serverChanged"]["console"]["size"] == 30, out["serverChanged"]
    assert out["pcAfterServer"]["size"] == "22px", out["pcAfterServer"]
    # the phone, new: the server's current value is its starting point
    assert out["phoneFirst"] == {"size": "30px", "user": ORANGE, "bg": NAVY, "kept": dict(kept, size=30)}, out["phoneFirst"]
    # Settings › Console says where it is kept; reset on the Deck: the theme there (the input box's size), and it stays reset
    assert "this device" in out["settingsNote"] and "across reloads and machines" not in out["settingsNote"], out["settingsNote"]
    want_reset = {"size": out["deckInput"], "user": THEME_USER, "bg": THEME_BG, "kept": {"size": None, "user": None, "bg": None}}
    assert out["deckReset"] == want_reset and out["deckResetReload"] == want_reset, (out["deckReset"], out["deckResetReload"])
    assert out["pcEnd"]["size"] == "22px" and out["pcEnd"]["user"] == ORANGE, out["pcEnd"]
    assert out["serverEnd"] == {"size": 30, "user": "#ff8800", "bg": "#101820"}, "no device wrote the server's copy"
