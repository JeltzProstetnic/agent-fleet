"""Readers for the fleet's own files. Everything is read at runtime; nothing is copied into the repo."""
import json
import os
import re
import subprocess
import time

from aos import corrections, portraits

_STRIKE = re.compile(r"~~.*?~~")
_LINK = re.compile(r"\[([^\]]*)\]\([^)]*\)")
_TAG = re.compile(r"\[tag:[^\]]*\]", re.I)
_NOISE = re.compile(r"^\s*(auto-sync|cls\b|checkpoint|session rotation|rotate)", re.I)


def meaningful(subject):
    """False for the fleet's own bookkeeping commits (auto-sync, shutdown, checkpoints)."""
    return bool(subject) and not _NOISE.match(subject)


def clean(cell):
    s = _STRIKE.sub("", cell or "")
    s = _LINK.sub(r"\1", s)
    s = s.replace("**", "").replace("`", "").replace("\\|", "|")
    s = re.sub(r"\s+", " ", s).strip()
    return "" if s in ("—", "-", "–") else s


def _split_row(line):
    cells = re.split(r"(?<!\\)\|", line.strip())
    return [c.strip() for c in cells[1:-1]]


def parse_tables(text):
    """Every markdown table in the text, with the heading it sits under."""
    tables, section, lines = [], "", text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("#"):
            section = line.lstrip("#").strip()
        if line.lstrip().startswith("|") and i + 1 < len(lines) and re.match(r"^\s*\|[\s:|-]+\|\s*$", lines[i + 1]):
            cols = [clean(c) for c in _split_row(line)]
            rows, i = [], i + 2
            while i < len(lines) and lines[i].lstrip().startswith("|"):
                cells = _split_row(lines[i])
                rows.append({c: (cells[n] if n < len(cells) else "") for n, c in enumerate(cols)})
                i += 1
            tables.append({"section": section, "columns": cols, "rows": rows})
            continue
        i += 1
    return tables


def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")


def _expand(path, home):
    path = clean(path).split(" (")[0].strip()
    if path.startswith("~"):
        path = home.rstrip("/") + path[1:]
    return path


def load_projects(registry_text, home):
    out = []
    for t in parse_tables(registry_text):
        if t["columns"][:2] != ["Project", "Priority"]:
            continue
        for r in t["rows"]:
            name = clean(r.get("Project"))
            if not name:
                continue
            m = re.search(r"P(\d)", r.get("Priority", ""))
            out.append({
                "id": "project:" + name, "name": name,
                "priority": int(m.group(1)) if m else None,
                "parent": clean(r.get("Parent")) or None,
                "path": _expand(r.get("Path", ""), home),
                "type": clean(r.get("Type")), "phase": clean(r.get("Phase")),
                "notes": clean(_TAG.sub("", r.get("Notes", ""))),
            })
    return out


PEOPLE_SECTIONS = corrections.SECTIONS   # contacts.md's people sections; the overlay may name its own (corrections.people_sections)
# Explicit words only (relation, role, notes) — never a first name (CLAUDE.md: a name does not tell you someone's
# gender). Both kinds present = unknown; unknown = a neutral face the user can refine (UN-033).
_FEM = re.compile(r"\b(sister|mother|mom|mum|daughter|wife|aunt|niece|grandmother|girlfriend|she|her|hers|schwester|"
                  r"mutter|tochter|ehefrau|tante|nichte|oma|freundin)\b", re.I)
_MASC = re.compile(r"\b(brother|father|dad|son|husband|uncle|nephew|grandfather|boyfriend|he|his|him|bruder|vater|"
                   r"sohn|ehemann|onkel|neffe|opa)\b", re.I)


_DETECTOR = None
_TITLES = {"dr", "dr.", "prof", "prof.", "mag", "mag.", "dipl.-ing.", "ing.", "di", "mr", "mrs", "ms"}


def name_presentation(full_name):
    """The weakest signal (the DEV Q-AOS-NAMES): the first name, via the offline gender-guesser data; unsure = None."""
    global _DETECTOR
    try:
        if _DETECTOR is None:
            import gender_guesser.detector as gd
            _DETECTOR = gd.Detector(case_sensitive=False)
    except ImportError:
        return None
    first = next((t for t in clean(full_name).split() if t.lower() not in _TITLES), "")
    g = _DETECTOR.get_gender(first.split("-")[0]) if first else "unknown"
    return {"male": "masculine", "mostly_male": "masculine", "female": "feminine", "mostly_female": "feminine"}.get(g)


def _presentation(name, row):
    words = presentation_of(row.get("Relation"), row.get("Role"), row.get("Notes"))
    if words:
        return {"presentation": words, "presentation_from": "contact notes"}
    by_name = name_presentation(name)
    return {"presentation": by_name, "presentation_from": "first name" if by_name else None}


def presentation_of(*texts):
    t = " ".join(clean(x) for x in texts if x)
    f, m = bool(_FEM.search(t)), bool(_MASC.search(t))
    return "feminine" if f and not m else "masculine" if m and not f else None
_ROLE_COLS = ("Role", "Relation", "Affiliation")


def load_people(contacts_text):
    out = []
    for t in parse_tables(contacts_text):
        if t["section"] not in corrections.people_sections() or "Name" not in t["columns"]:
            continue
        for r in t["rows"]:
            name = clean(r.get("Name"))
            if not name:
                continue
            role = next((clean(r[c]) for c in _ROLE_COLS if clean(r.get(c, ""))), "")
            out.append({
                "id": "person:" + slug(name), "name": name, "group": t["section"], "role": role,
                "relationship": clean(r.get("Relationship")),
                "non_trusted": "non-trusted" in r.get("Notes", "").lower(),
                # the words that may name a project (UN-079): contacts.md has no project column, only these two cells
                "text": " ".join(x for x in (clean(r.get("Relationship")), clean(r.get("Notes"))) if x),
                **_presentation(name, r),
            })
    return out


def wa_phone(value):
    """'+<digits>' from a WhatsApp number ('4369912345678@c.us', '+43 699 …'); a '@lid' id is no phone number: ''."""
    local, at, domain = str(value or "").partition("@")
    if at and domain != "c.us":
        return ""
    digits = re.sub(r"[\s()/.+-]", "", local)
    return "+" + digits if re.fullmatch(r"[0-9]{6,15}", digits) else ""


def _wa_number(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0 else None


def load_whatsapp(path):
    """The user's saved WhatsApp contacts (tools/whatsapp_contacts.mjs → state/whatsapp-contacts.json) as people in
    load_people's shape, group WhatsApp (UN-077, the DEV: "add whatsapp contacts to my people"). One person per id, keeping
    any phone and picture; two different pictures under one name give none. Missing or broken file: no people."""
    try:
        with open(path, encoding="utf-8") as fh:
            rows = json.load(fh)
    except (OSError, ValueError):
        return []
    out, pics = {}, {}
    for r in rows if isinstance(rows, list) else []:
        if not isinstance(r, dict):
            continue
        name, phone = re.sub(r"\s+", " ", str(r.get("name") or "")).strip(), wa_phone(r.get("phone"))
        key = slug(name) or ("wa-" + phone[1:] if phone else "")   # a name without latin letters keys on the number
        if not name or not key:
            continue
        p = out.setdefault("person:" + key, {
            "id": "person:" + key, "name": name, "group": "WhatsApp", "role": "", "relationship": "", "text": "",
            "non_trusted": False, **_presentation(name, {}), "channels": {}, "last_chat": None, "unread": 0})
        if phone:
            p["channels"].setdefault("whatsapp", phone)
        if _wa_number(r.get("last_chat")):
            p["last_chat"] = max(p["last_chat"] or 0, r["last_chat"])
        p["unread"] += int(_wa_number(r.get("unread")) or 0)
        if portraits.is_whatsapp_avatar(r.get("avatar")):
            pics.setdefault(p["id"], {}).setdefault(portraits.avatar_key(r["avatar"]), r["avatar"])
    for p in out.values():
        found = list(pics.get(p["id"], {}).values())
        p["avatar"] = found[0] if len(found) == 1 else ""   # a wrong face on a name is worse than none
    return list(out.values())


def merge_whatsapp(people, wa):
    """contacts.md's people, then WhatsApp's (UN-077). A WhatsApp contact who pairs with one of them (portraits.
    whatsapp_pairs: the same id, or a name only they two carry) only adds the channel; everyone else joins as group
    WhatsApp — a shared name included, so nobody is folded into the wrong person."""
    out = [dict(p, channels=dict(p.get("channels") or {})) for p in people]
    by_id, known = {p["id"]: p for p in out}, {}
    for pid, c in portraits.whatsapp_pairs(out, wa)[0].items():
        known.setdefault(c["id"], by_id[pid])
    for w in wa:
        if w["id"] in known:
            for ch, v in w["channels"].items():
                known[w["id"]]["channels"].setdefault(ch, v)
        else:
            out.append(dict(w, channels=dict(w["channels"])))
    return out


def _folder(storage):
    storage = clean(storage)
    if not storage or "UNKNOWN" in storage.upper():
        return "(location unknown)"
    return storage.rsplit("/", 1)[0] if "/" in storage else storage


def load_topics(catalog_texts):
    docs = []
    for fname, text in sorted(catalog_texts.items()):
        h1 = next((l[2:].strip() for l in text.splitlines() if l.startswith("# ")), fname)
        category = h1.replace(" Documents", "").strip()
        for t in parse_tables(text):
            if "Tags" not in t["columns"]:
                continue
            for r in t["rows"]:
                docs.append({"id": clean(r.get("ID")), "name": clean(r.get("Name")), "date": clean(r.get("Date")),
                             "type": clean(r.get("Type")), "category": category,
                             "tags": [slug(x) for x in clean(r.get("Tags")).split(",") if x.strip()],
                             "folder": _folder(r.get("Storage", ""))})
    return topics_view(docs)


def topics_view(docs):
    """Labels (tags), categories and folders of these documents — the whole catalog, or a desktop's share (UN-079)."""
    topics, folders = {}, {}
    for doc in docs:
        folders[doc["folder"]] = folders.get(doc["folder"], 0) + 1
        for tag in doc["tags"]:
            e = topics.setdefault(tag, {"label": tag, "count": 0, "categories": [], "doc_ids": []})
            e["count"] += 1
            e["doc_ids"].append(doc["id"])
            if doc["category"] not in e["categories"]:
                e["categories"].append(doc["category"])
    cats = {}
    for d in docs:
        c = cats.setdefault(d["category"], {"name": d["category"], "count": 0, "_l": {}})
        c["count"] += 1
        for tag in d["tags"]:
            c["_l"][tag] = c["_l"].get(tag, 0) + 1
    categories = [{"name": c["name"], "count": c["count"],
                   "labels": [t for t, _ in sorted(c["_l"].items(), key=lambda x: (-x[1], x[0]))][:8]}
                  for c in sorted(cats.values(), key=lambda c: (-c["count"], c["name"]))]
    return {
        "documents": docs,
        "categories": categories,
        "topics": sorted(topics.values(), key=lambda x: (-x["count"], x["label"])),
        "folders": [{"folder": f, "count": n} for f, n in sorted(folders.items(), key=lambda x: (-x[1], x[0]))],
    }


def confidential_projects(conf_text, projects, home):
    roots, parents = [], []
    for line in (conf_text or "").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = (x.strip() for x in line.split("=", 1))
        if k == "confidential_root":
            roots.append(os.path.normpath(_expand(v, home)))
        elif k == "confidential_parent":
            parents.append(v)
    out = set()
    for p in projects:
        path = os.path.normpath(p["path"]) if p["path"] else ""
        if p["name"] in parents or (p["parent"] in parents):
            out.add(p["name"])
        elif path and any(path == r or path.startswith(r + os.sep) for r in roots):
            out.add(p["name"])
    return out


def parse_pending_header(text, filename):
    head = text.splitlines()[:8]
    flat = [re.sub(r"^\s*<!--\s*|\s*-->\s*$", "", l) for l in head]
    action, work, due, due_from = "triage", {}, None, None
    for l in flat:
        if l.startswith("Action:"):
            action = l.split(":", 1)[1].strip().split()[0]
        elif l.startswith("Work:"):
            for part in l.split(":", 1)[1].split(";"):
                if "=" in part:
                    k, v = part.split("=", 1)
                    work[k.strip()] = v.strip()
        elif l.startswith("Due:"):
            m = re.search(r"\d{4}-\d{2}-\d{2}", l)
            due, due_from = (m.group(0), "line") if m else (None, None)
    if not due:
        m = re.search(r"(\d{4}-\d{2}-\d{2})$", filename[:-3] if filename.endswith(".md") else filename)
        due, due_from = (m.group(1), "name") if m else (None, None)
    title = next((l.lstrip("#").strip() for l in text.splitlines() if l.startswith("# ")), filename)
    return {"action": action, "work": work, "due": due, "due_from": due_from, "title": title, "file": filename}


def pending_items(project_path):
    d = os.path.join(project_path or "", "docs")
    if not os.path.isdir(d):
        return []
    out = []
    for f in sorted(os.listdir(d)):
        if f.startswith("pending-") and f.endswith(".md"):
            try:
                full = os.path.join(d, f)
                with open(full, encoding="utf-8", errors="replace") as fh:
                    h = parse_pending_header(fh.read(4000), f)
                h["age_days"] = max(0.0, (time.time() - os.path.getmtime(full)) / 86400)
                out.append(h)
            except OSError:
                pass
    return out


def git_activity(path, since_days=60):
    if not path or not os.path.isdir(os.path.join(path, ".git")) and not os.path.isfile(os.path.join(path, ".git")):
        return []
    try:
        r = subprocess.run(["git", "-C", path, "log", f"--since={since_days}.days", "--format=%ct\t%s"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return []
    out = []
    for line in r.stdout.splitlines():
        ts, _, subj = line.partition("\t")
        if ts.isdigit():
            out.append((int(ts), subj))
    return out


def load_youtube(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return []
    tabs = data.get("tabs", []) if isinstance(data, dict) else data
    return [{"url": t.get("url", ""), "title": t.get("title", ""), "saved_at": t.get("saved_at", "")}
            for t in tabs if isinstance(t, dict)]
