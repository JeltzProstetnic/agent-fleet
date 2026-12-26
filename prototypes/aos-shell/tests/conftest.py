import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from aos import overlay  # noqa: E402


def _live_afos_outside_box():
    """CFG-1677: the suite once ran on the Z8 HOST beside the live afos.service (2026-12-22; decision 2026-12-21: tests
    only in the testbox). True when this is no fleet-testbox (/etc/fleet-testbox + FLEET_TESTBOX=1) and a live AFOS runs
    on this host (systemctl --user is-active afos.service). AFOS_HOST_GUARD_PROBE / _BOXMARK are for the guard's tests."""
    import os
    import shlex
    import subprocess
    if os.environ.get("AFOS_TESTS_ON_HOST") == "1":
        return False
    mark = os.environ.get("AFOS_HOST_GUARD_BOXMARK", "/etc/fleet-testbox")
    if os.environ.get("FLEET_TESTBOX") == "1" and os.path.exists(mark):
        return False
    probe = os.environ.get("AFOS_HOST_GUARD_PROBE", "systemctl --user is-active --quiet afos.service")
    try:
        return subprocess.run(shlex.split(probe), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def pytest_configure(config):
    config.addinivalue_line("markers", "owner: runs with the installation's owner overlay (aos/overlay.py, CFG-1327 S1)")
    if _live_afos_outside_box():
        pytest.exit("CFG-1677: a live AFOS runs on this host — run the AFOS suite in a fleet-testbox "
                    "(afx z8-gate <tree> afos, or setup/scripts/testbox.sh run <tree> -- …), "
                    "or set AFOS_TESTS_ON_HOST=1 to run it here on purpose", returncode=3)


@pytest.fixture(autouse=True)
def _overlay(request, monkeypatch):
    """Every test runs the public AFOS unless it is marked `owner` (CFG-1327 S1): its servers are then built with the owner
    overlay, and module code reads it from the first line on. The public template has no owner package and no owner test."""
    on = request.node.get_closest_marker("owner") is not None
    monkeypatch.setattr(overlay, "FORCE", on)
    overlay.use(overlay.load() if on else {})
    yield
    overlay.use({})
