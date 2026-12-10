"""Real portraits for real people (UN-046, UN-061, UN-064, UN-065, UN-077): a face only where the match is certain.

The employee directory first, for work colleagues (the DEV Q-AOS-EMPDIR: "where you have <work> portraits, you dont have to
search linkedin"); LinkedIn and WhatsApp for the rest. A wrong face on a name is worse than none, so every match must
be unique.
"""
import re
import unicodedata
from urllib.parse import urlsplit

UMLAUT = {"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"}
TITLES = {"dr", "prof", "mag", "ing", "dipl", "phd", "msc", "bsc", "mba", "md", "dds", "med", "dent", "mr", "mrs", "ms"}


def norm(name):
    s = (name or "").lower()
    for a, b in UMLAUT.items():   # Müller and Mueller are one name; a plain accent strip would make it Muller
        s = s.replace(a, b)
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    s = re.sub(r"\(.*?\)", " ", s)
    words = [w for w in re.split(r"[^a-z]+", s) if w and w not in TITLES]
    return " ".join(words)


def _work(p):
    """A colleague: in the work group (the overlay's "work_group"), or the work word in the role."""
    from aos import facets, overlay
    return p.get("group") == overlay.get("work_group", "Colleagues") or facets.work_word() in (p.get("role") or "").lower()


def directory_matches(people, users):
    """{matched: {person id: userId}, unsure: {person id: [userIds]}} for work colleagues still without a photo."""
    by = {}
    for u in users:
        if u.get("photo"):
            by.setdefault(norm(u.get("defaultFullName") or u.get("displayName")), []).append(u)
    matched, unsure = {}, {}
    for p in people:
        if p.get("photo") or not _work(p):
            continue
        hits = by.get(norm(p["name"]), [])
        active = [u for u in hits if u.get("status") == "t"]
        pick = active if active else hits
        if len(pick) == 1:
            matched[p["id"]] = pick[0]["userId"]
        elif len(pick) > 1:
            unsure[p["id"]] = [u["userId"] for u in pick]
    return {"matched": matched, "unsure": unsure}


def linkedin_pick(name, results):
    """The one search result whose name is exactly this person's name, else None (the user decides)."""
    n = norm(name)
    hits = [r for r in results if norm(r.get("name")) == n]
    exact = [r for r in hits if (r.get("name") or "").strip().lower() == (name or "").strip().lower()]
    if len(hits) == 1:
        return hits[0]
    return exact[0] if len(exact) == 1 and len(hits) == len(exact) else None


def linkedin_uploads(scan, done=()):
    """Turn a LinkedIn scan (tools/linkedin_portraits.mjs) into uploads: a unique name match with a real LinkedIn photo
    only; everything else is reported for the user (unsure = several of that name, no_photo = none or not LinkedIn's)."""
    out = {"upload": [], "unsure": [], "no_photo": [], "not_found": []}
    for row in scan:
        if row["id"] in done:
            continue
        pick = linkedin_pick(row["name"], row.get("candidates") or [])
        same = [c for c in row.get("candidates") or [] if norm(c.get("name")) == norm(row["name"])]
        if pick is None:
            out["unsure" if len(same) > 1 else "not_found"].append(row["id"])
        elif str(pick.get("photo") or "").startswith("https://media.licdn.com/dms/image/"):
            out["upload"].append((row["id"], pick["photo"]))
        else:
            out["no_photo"].append(row["id"])
    return out


def avatar_key(url):
    """WhatsApp's own picture servers only (https, a *.whatsapp.net host); the key drops the expiring signature, so one
    picture fetched twice is one picture. Anything else: ''."""
    if not isinstance(url, str):
        return ""
    try:
        u = urlsplit(url)
    except ValueError:
        return ""
    host = (u.hostname or "").lower()
    return f"https://{host}{u.path}" if u.scheme == "https" and host.endswith(".whatsapp.net") and u.path else ""


def is_whatsapp_avatar(url):
    return bool(avatar_key(url))


def _by_name(items):
    out = {}
    for x in items:
        if norm(x.get("name")):
            out.setdefault(norm(x.get("name")), []).append(x)
    return out


def whatsapp_pairs(people, contacts):
    """({person id: WhatsApp contact}, [person ids left open]) — one rule for joining WhatsApp's contacts to the people
    (sources.merge_whatsapp) and for their pictures (whatsapp_uploads), UN-077. A person pairs with the contact of the
    same id, else with the contact of the same name when exactly one person and exactly one contact carry that name;
    a shared name pairs with nobody and is left open for the user."""
    ids, names, pnames = {c.get("id"): c for c in contacts}, _by_name(contacts), _by_name(people)
    pairs, unsure = {}, []
    for p in people:
        n = norm(p.get("name"))
        hits = names.get(n, []) if n else []
        if p["id"] in ids:
            pairs[p["id"]] = ids[p["id"]]
        elif len(hits) == 1 and len(pnames[n]) == 1:
            pairs[p["id"]] = hits[0]
        elif hits:
            unsure.append(p["id"])
    return pairs, unsure


def whatsapp_uploads(people, contacts):
    """(person id, picture) for every person without a photo who pairs with a WhatsApp contact that has a WhatsApp
    picture (UN-077, the DEV: "<a contact's> portrait from whatsapp"); unsure = a shared name, the user decides; no_avatar = the
    contact shows no picture."""
    pairs, unsure = whatsapp_pairs(people, contacts)   # a name is shared or not among everyone, photo or none
    todo = [p for p in people if not p.get("photo")]
    out = {"upload": [], "unsure": [i for i in unsure if i in {p["id"] for p in todo}], "no_avatar": []}
    for p in todo:
        c = pairs.get(p["id"])
        if c and is_whatsapp_avatar(c.get("avatar")):
            out["upload"].append((p["id"], c["avatar"]))
        elif c:
            out["no_avatar"].append(p["id"])
    return out
