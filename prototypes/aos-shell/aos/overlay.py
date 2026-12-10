"""The owner overlay (CFG-1327 S1, Q-1327-13): what one installation adds to the public AFOS.

The public core carries the five role personas (Coordinator, Companion, Designer, Coder, Legal advisor — Q-1327-1/-2:
renamable role names, five roles) and neutral defaults. An installation may add an `owner` package beside `server.py`
(prototypes/aos-shell/owner/, tracked only in the owner's own repository, never in the public template) whose OVERLAY
dict adds team members, default names and lines, the work family's word and label, desk presets and aliases, the voice
map, the agif map, URLs, labels and paths. Every caller reads what it needs through get(); an absent package, an absent
key or a broken overlay means the public default.

Which overlay is in force is decided once per App (server.Config.owner): the live server loads the package when it is
present; a test copy builds its App without it unless the test asks (FORCE, set by tests/conftest.py for tests marked
`owner`). The public template has no owner package, so there both ways give the public defaults.
"""
import importlib

FORCE = False   # tests: a test marked `owner` builds its servers with the overlay (tests/conftest.py)
_ACTIVE = {}    # the overlay the newest App runs with — module functions that have no App at hand read it here


def load():
    """The owner package's OVERLAY, or {} when there is none (the public template) or it is not a dict."""
    try:
        mod = importlib.import_module("owner")
    except ImportError:
        return {}
    ov = getattr(mod, "OVERLAY", None)
    return dict(ov) if isinstance(ov, dict) else {}


def present():
    """Whether this checkout carries an owner package at all (the public template: never)."""
    return bool(load())


def use(ov):
    """The overlay an App runs with from now on ({} = the public defaults); returns it."""
    global _ACTIVE
    _ACTIVE = dict(ov or {})
    return _ACTIVE


def active():
    return _ACTIVE


def get(key, default=None, ov=None):
    """One part of the overlay in force (or of ov), else default."""
    src = _ACTIVE if ov is None else ov
    v = src.get(key) if isinstance(src, dict) else None
    return default if v is None else v
