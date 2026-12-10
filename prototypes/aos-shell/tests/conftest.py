import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from aos import overlay  # noqa: E402


def pytest_configure(config):
    config.addinivalue_line("markers", "owner: runs with the installation's owner overlay (aos/overlay.py, CFG-1327 S1)")


@pytest.fixture(autouse=True)
def _overlay(request, monkeypatch):
    """Every test runs the public AFOS unless it is marked `owner` (CFG-1327 S1): its servers are then built with the owner
    overlay, and module code reads it from the first line on. The public template has no owner package and no owner test."""
    on = request.node.get_closest_marker("owner") is not None
    monkeypatch.setattr(overlay, "FORCE", on)
    overlay.use(overlay.load() if on else {})
    yield
    overlay.use({})
