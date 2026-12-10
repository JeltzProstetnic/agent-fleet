"""Concept learner v0 (UN-036): which activities happen in the same time window. Statistics only, no model."""
import math
from itertools import combinations


def cooccurrence(events, window_s=3600, sweep_k=6):
    """Hours in which sweep_k or more activities changed are fleet sweeps, not the user, and are left out."""
    buckets = {}
    for ts, act in events:
        buckets.setdefault(int(ts // window_s), set()).add(act)
    buckets = {k: v for k, v in buckets.items() if len(v) < sweep_k}
    support, together = {}, {}
    for acts in buckets.values():
        for a in acts:
            support[a] = support.get(a, 0) + 1
        for a, b in combinations(sorted(acts), 2):
            together[(a, b)] = together.get((a, b), 0) + 1
    total = len(buckets) or 1
    return [{"a": a, "b": b, "together": n, "support_a": support[a], "support_b": support[b],
             "conf_a_b": n / support[a], "conf_b_a": n / support[b],
             "lift": n * total / (support[a] * support[b])}
            for (a, b), n in sorted(together.items(), key=lambda x: -x[1])]


def _rank(x):
    return -(x["lift"] * x["confidence"] * math.log2(1 + x["together"]))


def suggestions(links, labels=None, min_together=3, min_conf=0.35, min_lift=1.3, limit=8):
    """Lift, not confidence: an activity that is on almost all the time (cfg's auto-sync) links to nothing."""
    labels = labels or {}
    out = []
    for l in links:
        conf = max(l["conf_a_b"], l["conf_b_a"])
        if l["together"] < min_together or conf < min_conf or l["lift"] < min_lift:
            continue
        src, dst = (l["a"], l["b"]) if l["conf_a_b"] >= l["conf_b_a"] else (l["b"], l["a"])
        la, lb = labels.get(src, src), labels.get(dst, dst)
        out.append({"a": src, "b": dst, "together": l["together"], "confidence": round(conf, 2),
                    "lift": round(l["lift"], 2),
                    "text": f"When you are on {la}, {lb} is usually open too ({l['together']}× together)."})
    out.sort(key=_rank)
    return out[:limit]


def related(links, item, min_together=2, limit=5):
    out = []
    for l in links:
        if l["together"] < min_together or item not in (l["a"], l["b"]) or l["lift"] < 1.0:
            continue
        other, conf = (l["b"], l["conf_a_b"]) if l["a"] == item else (l["a"], l["conf_b_a"])
        out.append({"id": other, "together": l["together"], "confidence": round(conf, 2), "lift": round(l["lift"], 2)})
    out.sort(key=_rank)
    return out[:limit]
