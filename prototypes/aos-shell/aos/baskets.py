"""Baskets and the Drop area widget (CFG-1273). The DEV, Q-ATTACH-HOW 2026-12-04: "plus a widget type called drop area for
creating temporary collections of data for working with somehow"; his addenda: those collections are called **baskets**
("that's what we call the file and document collections"), the 📎's ▾ attaches one, and Documents gets a baskets tab that
comes forward while something is dragged, to drop into an existing basket or a new one.

- A basket holds files, text snippets and links, each an item with its own id. A file is a path AFOS listed or saved
  itself (aos/attachments.py), a snippet is saved as a .txt there too, a link is an http(s) address. Per desktop:
  state/desktops/<id>/baskets.json, kept until cleared — reloads, restarts and Reset layout leave it alone; a desktop copy
  brings its baskets along.
- A Drop area is a widget (drop-<n>, in the desktop's learned.json under __drop__) that shows one basket — the new one it
  made when it was picked. Several may exist. × closes the widget and keeps its basket (Documents › baskets still has it).
What a basket is for beyond collect, remove, clear and drag into a chat is left open ("somehow")."""
import copy
import re
import secrets

from aos.websites import valid_url

MAX_BASKETS, MAX_ITEMS, MAX_DROP = 24, 100, 12
NAME_MAX = 40
DROP_ID = re.compile(r"^drop-\d+$")
BASKET_ID = re.compile(r"^b-[0-9a-f]{8}$|^b-\d+$")
ITEM_ID = re.compile(r"^i-[0-9a-f]{8}$")
KINDS = ("file", "text", "link")
VIEW_KEYS = ("id", "kind", "name", "size", "type", "path", "url")


def empty():
    return {"order": [], "baskets": {}}


def _item_ok(i):
    if not isinstance(i, dict) or not isinstance(i.get("id"), str) or not ITEM_ID.match(i["id"]) or i.get("kind") not in KINDS:
        return False
    if not isinstance(i.get("name"), str):
        return False
    return valid_url(i.get("url")) if i["kind"] == "link" else isinstance(i.get("path"), str) and i["path"].startswith(("/", "\\\\"))


def clean(raw):
    """The file with every part valid (a hand edit or an older file never breaks the desk)."""
    raw = raw if isinstance(raw, dict) else {}
    bs = raw.get("baskets") if isinstance(raw.get("baskets"), dict) else {}
    out = {}
    for bid, b in bs.items():
        if isinstance(bid, str) and BASKET_ID.match(bid) and isinstance(b, dict):
            name = b.get("name") if isinstance(b.get("name"), str) and 0 < len(b["name"]) <= NAME_MAX else "Basket"
            items = [dict(i) for i in b.get("items") or [] if _item_ok(i)] if isinstance(b.get("items"), list) else []
            out[bid] = {"name": name, "items": items[:MAX_ITEMS]}
    order = [x for x in raw.get("order") or [] if x in out] if isinstance(raw.get("order"), list) else []
    return {"order": list(dict.fromkeys(order + list(out))), "baskets": out}


def new(d, name=None):
    """(d, id) with one more, empty basket — "Basket <the lowest free number>" — or (d, None) at the cap."""
    if len(d["baskets"]) >= MAX_BASKETS:
        return d, None
    taken = {b["name"] for b in d["baskets"].values()}
    if not (isinstance(name, str) and 0 < len(name) <= NAME_MAX):
        n = 1
        while f"Basket {n}" in taken:
            n += 1
        name = f"Basket {n}"
    out = copy.deepcopy(d)
    bid = "b-" + secrets.token_hex(4)
    out["baskets"][bid] = {"name": name, "items": []}
    out["order"].append(bid)
    return out, bid


def add(d, bid, items):
    """(d, the new items' ids): each item gets its own id; a full basket takes no more."""
    if bid not in d["baskets"]:
        return d, []
    out, ids = copy.deepcopy(d), []
    have = out["baskets"][bid]["items"]
    for it in items:
        if len(have) >= MAX_ITEMS:
            break
        rec = {k: it[k] for k in VIEW_KEYS[1:] if it.get(k) is not None}
        rec["id"] = "i-" + secrets.token_hex(4)
        if _item_ok(rec):
            have.append(rec)
            ids.append(rec["id"])
    return out, ids


def remove(d, bid, iid):
    b = d["baskets"].get(bid)
    if not b or not any(i["id"] == iid for i in b["items"]):
        return False, d
    out = copy.deepcopy(d)
    out["baskets"][bid]["items"] = [i for i in b["items"] if i["id"] != iid]
    return True, out


def clear(d, bid):
    if bid not in d["baskets"]:
        return False, d
    out = copy.deepcopy(d)
    out["baskets"][bid]["items"] = []
    return True, out


def delete(d, bid):
    if bid not in d["baskets"]:
        return False, d
    out = copy.deepcopy(d)
    del out["baskets"][bid]
    out["order"] = [x for x in out["order"] if x != bid]
    return True, out


def item(d, bid, iid):
    b = d["baskets"].get(bid) if isinstance(bid, str) else None
    return next((dict(i) for i in b["items"] if i["id"] == iid), None) if b else None


def view(d, drops=None):
    """What the page draws: every basket in order, its items, and the Drop area showing it (None: only under Documents)."""
    shown = {b: w for w, b in (drops or {}).items()}
    return [{"id": bid, "name": d["baskets"][bid]["name"], "drop": shown.get(bid),
             "items": [{k: i[k] for k in VIEW_KEYS if k in i} for i in d["baskets"][bid]["items"]]} for bid in d["order"]]


# ---- the Drop area widgets: learned.json __drop__ {drop-<n>: {"basket": id}} ----
def is_drop_id(k):
    return isinstance(k, str) and bool(DROP_ID.match(k))


def drops(learned):
    """{widget: the basket it shows}."""
    w = learned.get("__drop__") if isinstance(learned, dict) else None
    return {k: v["basket"] for k, v in w.items() if is_drop_id(k) and isinstance(v, dict) and isinstance(v.get("basket"), str)} \
        if isinstance(w, dict) else {}


def add_drop(learned, bid):
    """(learned, id) with one more Drop area showing basket `bid`, or (learned, None) at the cap."""
    have = drops(learned)
    if len(have) >= MAX_DROP:
        return learned, None
    n = 1
    while f"drop-{n}" in have:
        n += 1
    wid = f"drop-{n}"
    return dict(learned, __drop__={**{k: {"basket": v} for k, v in have.items()}, wid: {"basket": bid}}), wid


def without_drop(learned, wid):
    """learned without that Drop area's record (its places go with layout.forget_places); the basket is not touched."""
    return dict(learned, __drop__={k: {"basket": v} for k, v in drops(learned).items() if k != wid})
