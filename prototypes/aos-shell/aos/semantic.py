"""Semantic layout (UN-003): "chat smaller", "people bigger and hide entertainment". Rules, no model."""
import re

AREAS = {
    "chat": ("chat", "conversation"),
    "team": ("team", "personas", "persona"),
    "projects": ("projects", "project"),
    "people": ("people", "contacts", "network", "faces"),
    "topics": ("files", "documents", "docs", "topics", "labels", "fms"),
    "next": ("next", "todo", "todos", "agenda", "plan"),
    "entertainment": ("entertainment", "music", "youtube", "videos", "video"),
    "suggestions": ("suggestions", "links", "learner", "habits"),
}
OPS = [
    ("grow", ("bigger", "larger", "grow", "enlarge", "increase", "more")),
    ("shrink", ("smaller", "shrink", "reduce", "tiny", "less")),
    ("show", ("show", "unhide", "back")),
    ("hide", ("hide", "remove", "close")),
    ("left", ("left",)),
    ("right", ("right",)),
]


def _find(words, table):
    for key, syns in table:
        if any(s in words for s in syns):
            return key
    return None


def parse(text):
    out = []
    for clause in re.split(r"\band\b|,|;|\bthen\b", (text or "").lower()):
        words = set(re.findall(r"[a-z]+", clause))
        area = _find(words, AREAS.items())
        op = _find(words, OPS)
        if area and op:
            out.append({"area": area, "op": op})
    return out
