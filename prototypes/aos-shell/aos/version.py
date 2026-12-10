"""The AFOS version — the single source of truth for the window title that docking uses to find the AFOS Chrome window.

CFG-1327 (UN-131): the public release is "alpha 0.1"; the header shows VERSION, the page title is TITLE, and every docking
helper's default owner title is TITLE (tests/test_version.py keeps them in step)."""
VERSION = "alpha 0.1"
TITLE = f"AFOS {VERSION}"
