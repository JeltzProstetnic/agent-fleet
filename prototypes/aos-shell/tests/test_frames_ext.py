"""The AFOS frames extension (CFG-1229, the DEV 2026-12-03: "i need embedded websites asap"): inside AFOS every site embeds,
also after a click inside the frame; outside AFOS Chrome's protection stays. Runs a real headless Chrome, offline."""
import json
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")


def _run(*flags):
    r = subprocess.run(["node", os.path.join(HERE, "frames_ext.check.mjs"), *flags], capture_output=True, text=True,
                       timeout=90)
    assert r.returncode == 0, r.stderr[-800:]
    return json.loads(r.stdout.strip().splitlines()[-1])


pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_without_the_extension_a_frame_refusing_site_stays_blocked():
    r = _run("--no-extension")
    assert r["afos_first"] is None and r["non_afos"] is None, r


def test_with_the_extension_it_embeds_in_afos_also_after_a_click_and_nowhere_else():
    r = _run()
    assert r["afos_first"] == "framed page", r
    assert r["afos_after_click"] == "next page", r
    assert r["non_afos"] is None, r


# CFG-1341: the check bound the fixed port 8436, so two AFOS suites at once failed both with EADDRINUSE (and 8436 is taken
# on the Windows side). It now serves its AFOS page on a free port and loads a test copy of the extension whose AFOS port
# pattern also accepts that port; the two tests below keep that copy honest.
def test_two_checks_at_once_do_not_collide():
    cmd = ["node", os.path.join(HERE, "frames_ext.check.mjs")]
    procs = [subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for _ in range(2)]
    outs = [p.communicate(timeout=90) for p in procs]
    for p, (out, err) in zip(procs, outs):
        assert p.returncode == 0, err[-800:]
        r = json.loads(out.strip().splitlines()[-1])
        assert r["afos_first"] == "framed page" and r["afos_after_click"] == "next page" and r["non_afos"] is None, r
    ports = [json.loads(out.strip().splitlines()[-1])["afos_port"] for out, _ in outs]
    assert ports[0] != ports[1] and not any(8430 <= p <= 8440 for p in ports), ports


def test_the_shipped_extension_still_covers_the_live_afos_ports():
    src = open(os.path.join(HERE, "..", "extension", "afos-frames", "background.js"), encoding="utf-8").read()
    m = re.search(r"^const AFOS = /(.+)/;$", src, re.M)
    assert m, "background.js no longer declares `const AFOS = /…/;` — frames_ext.check.mjs patches that line"
    afos = re.compile(m.group(1))
    for url in ("http://127.0.0.1:8431/", "http://localhost:8431/", "http://127.0.0.1:8439/x"):
        assert afos.search(url), url
    for url in ("http://127.0.0.1:9431/", "http://127.0.0.2:8431/", "https://example.com:8431/", "http://127.0.0.1:84310/"):
        assert not afos.search(url), url
