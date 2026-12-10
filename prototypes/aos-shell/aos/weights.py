"""Tile weight = intensity of use x importance x what the user taught by dragging and resizing (UN-029)."""
import math

HALF_LIFE_DAYS = 7.0
IMPORTANCE = {0: 1.0, 1: 1.0, 2: 0.7, 3: 0.45, 4: 0.25, 5: 0.12}
DEFAULT_IMPORTANCE = 0.35
FLOOR = 0.15          # an important but unused item never vanishes
MAX_LEARNED, MIN_LEARNED, STEP = 6.0, 0.15, 1.3


def decay_usage(timestamps, now, half_life_days=HALF_LIFE_DAYS):
    lam = math.log(2) / (half_life_days * 86400.0)
    return float(sum(math.exp(-lam * max(0.0, now - t)) for t in timestamps))


def importance(priority):
    return IMPORTANCE.get(priority, DEFAULT_IMPORTANCE)


def compute_weights(items, learned):
    top = max((i["usage"] for i in items), default=0.0) or 1.0
    return {i["id"]: (FLOOR + i["usage"] / top) * i["importance"] * float(learned.get(i["id"], 1.0))
            for i in items}


def size_classes(weights):
    ranked = sorted(weights, key=lambda k: -weights[k])
    n = len(ranked)
    out = {}
    for r, k in enumerate(ranked):
        q = r / n
        out[k] = "xl" if q < 0.1 else "l" if q < 0.3 else "m" if q < 0.6 else "s"
    return out


SIZES = ["s", "m", "l", "xl"]


def apply_signal(learned, weights, item, op, before=None, size=None):
    """A pin keeps an item first and at the size it had (UN-057); + and − then step that size."""
    learned = dict(learned)
    cur = float(learned.get(item, 1.0))
    hidden = list(learned.get("__hidden__", []))
    pinned = dict(learned.get("__pinned__", {}))
    if op in ("grow", "shrink") and item in pinned:
        i = SIZES.index(pinned[item]) + (1 if op == "grow" else -1)
        pinned[item] = SIZES[max(0, min(len(SIZES) - 1, i))]
        learned["__pinned__"] = pinned
    if op == "pin":
        pinned[item] = size if size in SIZES else "m"
        learned["__pinned__"] = pinned
    elif op == "unpin":
        pinned.pop(item, None)
        learned["__pinned__"] = pinned
    elif op == "grow":
        learned[item] = min(MAX_LEARNED, cur * STEP)
    elif op == "shrink":
        learned[item] = max(MIN_LEARNED, cur / STEP)
    elif op == "place" and before in weights and item in weights:
        base = weights[item] / cur if cur else weights[item]
        learned[item] = min(MAX_LEARNED, max(MIN_LEARNED, weights[before] * 1.05 / (base or 1e-9)))
    elif op == "hide":
        learned["__hidden__"] = sorted(set(hidden) | {item})
    elif op == "show":
        learned["__hidden__"] = [h for h in hidden if h != item]
    return learned
