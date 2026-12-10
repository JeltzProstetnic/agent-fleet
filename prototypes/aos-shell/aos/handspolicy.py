"""The hands' policy, the broker's copy (CFG-1328 slice 1, Q-1328-4). The same rules run inside the page in
extension/afos-hands/page.js; both read extension/afos-hands/policy.json. Here they run AGAIN on everything the browser
sends back and on everything a caller asks for, so a leak needs both copies to fail at once:
- secret classes: type=password; an autocomplete token current-password / new-password / one-time-code / cc-number /
  cc-csc (prefixes such as "billing" or "section-login" do not hide it); a pin / tan / otp / passwort / kennwort / cvc /
  passcode / passphrase / Kartennummer … word, or a "security code" / "verification code" / "card number" … phrase, in
  the name, id, label, placeholder or aria label; German compounds by word ending (Authentifizierungscode,
  Kartenprüfnummer, chipTAN; …nummer only beside a card word); a bare "Code" that is numeric or at most 8 characters
  (zip / PLZ / promo / Gutschein … excepted); the page's own findings (masked text, a one-character box among others in
  its form, a part of a split card number); a run of three or more four-character fields, re-marked here (review N1);
- values: a Luhn-valid 13–19 digit value is a card number whatever the field says (review 2026-12-07, finding 1), and so
  are a caller's digits in neighbouring fields that join to one (round 3: 4×4 without maxlength, Amex 4-6-5);
- a never-stored origin (PayPal, ID Austria / A-Trust, the user's banks): its secret fields are not even reported as
  empty or filled; the other fields may be filled;
- no form.read reply ever carries a value read from the page (review round 3, by design): redact() forwards
  `filled: true|false` from the page's own flag and drops any value or checked state, whatever the extension sent. The
  secret classes decide what the fleet never FILLS (and what is outlined "type this yourself")."""
import json
import os
import re
import urllib.parse

POLICY_FILE = ("extension", "afos-hands", "policy.json")
WHY_SECRET, WHY_UNKNOWN, WHY_NOREF = "secret field: type this yourself", "unknown field: read the form first", "no ref"
WHY_NEVER = "never-stored site: type this yourself"
WHY_VALUE = "a value must be text, a number or true/false"
TEXT_KEYS = ("name", "id", "label", "placeholder", "aria", "autocomplete")
LISTS = ("never_stored", "secret_autocomplete", "secret_tokens", "secret_phrases", "secret_substrings", "secret_endings",
         "pin_tan_prefixes", "card_words", "code_excludes")
NUMERIC_MODES, NUMERIC_TYPES = ("numeric", "tel", "decimal"), ("tel", "number")
CODE_MAXLEN, CARD_PART_LENS, CARD_RUN_MIN = 8, (4, 5, 6), 3
_CAMEL = re.compile(r"(?<=[a-zäöüß])(?=[A-ZÄÖÜ])|(?<=[^\W\d_])(?=\d)|(?<=\d)(?=[^\W\d_])")
_HYPHEN = re.compile(r"([^\W\d_]+)-([^\W\d_]+)")
_ALLDIGITS = re.compile(r"[0-9]+")
_SPLIT = re.compile(r"[\W_]+")
_DIGITS = re.compile(r"[ \-]")


def default_path(root):
    return os.path.join(root, *POLICY_FILE)


def load(path):
    """policy.json as the broker uses it; a missing or broken file is the empty policy (type=password still counts)."""
    try:
        with open(path, encoding="utf-8") as fh:
            raw = json.load(fh)
    except (OSError, ValueError):
        raw = {}
    out = {}
    for key in LISTS:
        vals = raw.get(key) if isinstance(raw, dict) else None
        out[key] = [v.strip().lower() for v in vals if isinstance(v, str) and v.strip()] if isinstance(vals, list) else []
    return out


def extra_never_stored(path):
    """The user's own never-stored hosts (<state>/hands/never-stored.json, a JSON list): his banks and brokers."""
    try:
        with open(path, encoding="utf-8") as fh:
            vals = json.load(fh)
    except (OSError, ValueError):
        return []
    return [v.strip().lower() for v in vals if isinstance(v, str) and v.strip()] if isinstance(vals, list) else []


def tokens(text):
    """Words of a name, id or label: camelCase, digits, hyphens and underscores all separate (cardPin → card, pin);
    letters beyond ASCII stay in their word (Prüfnummer)."""
    return [t for t in _SPLIT.split(_CAMEL.sub(" ", text or "").lower()) if t]


def joined_tokens(text):
    """The words with each hyphenated pair joined (Bestätigungs-Code → bestätigungscode, RSA-Token → rsatoken)."""
    return tokens(_HYPHEN.sub(lambda m: (m.group(1) + m.group(2)).lower(), text or ""))


def luhn_card(value):
    """A card number: 13–19 digits (spaces and hyphens allowed) that pass the Luhn check."""
    if not isinstance(value, str):
        return False
    digits = _DIGITS.sub("", value)
    if not digits.isdigit() or not 13 <= len(digits) <= 19:
        return False
    total = 0
    for i, ch in enumerate(reversed(digits)):
        d = int(ch)
        if i % 2:
            d = d * 2 - 9 if d > 4 else d * 2
        total += d
    return total % 10 == 0


def maxlength(field):
    try:
        n = int(field.get("maxlength") or 0)
    except (TypeError, ValueError):
        return 0
    return n if n > 0 else 0


def numeric_hint(field):
    """A field meant for digits: inputmode numeric/tel/decimal, type tel/number, or a digits pattern."""
    return str(field.get("inputmode") or "").lower() in NUMERIC_MODES or str(field.get("type") or "").lower() in NUMERIC_TYPES \
        or bool(re.search(r"\\d|0-9", str(field.get("pattern") or "")))


def _compound(tok, toks, field, policy):
    """A word ending in a secret word (Authentifizierungscode, Kartenprüfnummer, chipTAN) — with the exceptions that keep
    Gutscheincode, Telefonnummer and zeppelin readable."""
    for end in policy["secret_endings"]:
        if not tok.endswith(end) or len(tok) <= len(end):
            continue
        stem = tok[: -len(end)]
        if end == "code":
            return not any(stem == x or stem.endswith(x) for x in policy["code_excludes"])
        if end in ("pin", "tan"):
            return any(stem == x or stem.endswith(x) for x in policy["pin_tan_prefixes"])
        if end in ("nummer", "number"):
            return any(c in stem for c in policy["card_words"]) or any(t in policy["card_words"] for t in toks)
        return True
    return False


def _bare_code(toks, field, policy):
    """A field called just "Code" is a one-time code when it is numeric or short, unless a zip / promo / country word is near."""
    if "code" not in toks or any(t in policy["code_excludes"] for t in toks if t != "code"):
        return False
    return numeric_hint(field) or 0 < maxlength(field) <= CODE_MAXLEN


def is_secret(field, policy):
    if not isinstance(field, dict):
        return False
    if str(field.get("type") or "").lower() == "password" or any(field.get(k) is True for k in ("masked", "otp_box", "card_part")):
        return True
    if any(t in policy["secret_autocomplete"] for t in str(field.get("autocomplete") or "").lower().split()):
        return True
    text = " ".join(str(field.get(k) or "") for k in TEXT_KEYS)
    toks = tokens(text)
    more = toks + joined_tokens(text)
    if any(t in policy["secret_tokens"] for t in more):
        return True
    line = " " + " ".join(toks) + " "
    if any(" " + " ".join(tokens(p)) + " " in line for p in policy["secret_phrases"]):
        return True
    low = text.lower()
    if any(s in low for s in policy["secret_substrings"]):
        return True
    if any(_compound(t, toks, field, policy) for t in more):
        return True
    return _bare_code(toks, field, policy)


def card_groups(values):
    """Index lists of neighbouring all-digit values (two or more) that join to a Luhn-valid 13–19 digit number."""
    out = []
    digits = [isinstance(v, str) and bool(_ALLDIGITS.fullmatch(v.strip())) for v in values]
    for i in range(len(values)):
        s = ""
        for j in range(i, len(values)):
            if not digits[j] or len(s) >= 19:
                break
            s += values[j].strip()
            if j > i and 13 <= len(s) <= 19 and luhn_card(s):
                out.append(list(range(i, j + 1)))
    return out


def mark_card_runs(fields):
    """A card number split into short fields: a run of CARD_RUN_MIN or more consecutive text fields four to six characters
    long (4×4, Amex 4-6-5) is marked card_part (every part, so parts 2–4 hide too). Returns the same list, flags set."""
    run = []
    for f in list(fields) + [None]:
        is_part = isinstance(f, dict) and maxlength(f) in CARD_PART_LENS and str(f.get("type") or "text").lower() in ("text", "tel", "number")
        if is_part:
            run.append(f)
            continue
        if len(run) >= CARD_RUN_MIN:
            for part in run:
                part["card_part"] = True
        run = []
    return fields


def host_in(host, domains):
    host = (host or "").lower().rstrip(".")
    return bool(host) and any(host == d or host.endswith("." + d) for d in domains)


def never_stored(url, policy, extra=()):
    try:
        host = urllib.parse.urlsplit(url if isinstance(url, str) else "").hostname
    except ValueError:
        return False
    return host_in(host, list(policy["never_stored"]) + list(extra))


def _field(raw, policy, never):
    """One field as a caller may see it: attributes, the secret verdict and `filled` — never a value or a checked state
    (whitelisted keys; a value a lying extension sent only ever makes the field MORE secret)."""
    f = {k: raw.get(k) for k in ("ref", "id", "name", "label", "type", "autocomplete", "required", "disabled", "readonly",
                                 "options", "masked", "otp_box", "card_part", "maxlength", "inputmode") if k in raw}
    hidden = bool(raw.get("secret")) or is_secret(raw, policy) or luhn_card(raw.get("value"))   # the page's verdict, ours, the value
    f["secret"], f["never_stored"] = hidden, bool(never)
    if not (hidden and never):   # a never-stored site's secret field: not even whether it is filled
        f["filled"] = raw.get("filled") is True
    return f


def redact(frames, policy, extra_never=()):
    """The frames of a form.read as a caller may see them: no field value at all (round 3), whatever came back; a
    never-stored origin marks its frame and its secret fields; junk from the browser becomes empty frames."""
    out = []
    for fr in frames if isinstance(frames, list) else []:
        if not isinstance(fr, dict):
            continue
        url = fr.get("url") if isinstance(fr.get("url"), str) else ""
        never = never_stored(url, policy, extra_never)
        raw = [dict(x) for x in fr.get("fields") if isinstance(x, dict)] if isinstance(fr.get("fields"), list) else []
        fields = [_field(x, policy, never) for x in mark_card_runs(raw)]
        out.append({"frame": fr.get("frame", 0), "url": url, "title": str(fr.get("title") or "")[:200], "fields": fields,
                    "never_stored": never})
    return out


def _split_card_refs(items):
    """The refs of a fill request whose values, in ref order (f3, f4, f5 …), join to a card number."""
    by_index = {}
    for it in items:
        ref = it.get("ref") if isinstance(it, dict) else None
        if isinstance(ref, str) and re.fullmatch(r"f\d+", ref) and isinstance(it.get("value"), str):
            by_index[int(ref[1:])] = it["value"]
    if not by_index:
        return set()
    values = [by_index.get(i) for i in range(max(by_index) + 1)]
    return {f"f{i}" for g in card_groups(values) for i in g}


def screen_fill(fields, known):
    """A caller's fill list against the fields the broker read: (forwarded, refused). Secret and unknown refs never reach
    the browser; a value is text, a number or true/false — and never a card number, also not one split across
    neighbouring fields (round 3)."""
    ok, refused = [], []
    items = fields if isinstance(fields, list) else []
    split = _split_card_refs(items)
    for item in items:
        if not isinstance(item, dict) or not isinstance(item.get("ref"), str):
            refused.append({"ref": "?", "why": WHY_NOREF})
            continue
        ref, value = item["ref"], item.get("value")
        if ref not in known:
            refused.append({"ref": ref, "why": WHY_UNKNOWN})
        elif known[ref].get("secret"):
            refused.append({"ref": ref, "why": WHY_NEVER if known[ref].get("never_stored") else WHY_SECRET})
        elif ref in split:
            refused.append({"ref": ref, "why": WHY_SECRET})
        elif not isinstance(value, (str, bool, int, float)) or isinstance(value, str) and (len(value) > 20000 or luhn_card(value)):
            refused.append({"ref": ref, "why": WHY_VALUE if not luhn_card(value) else WHY_SECRET})
        else:
            ok.append({"ref": ref, "value": value, **({"overwrite": True} if item.get("overwrite") is True else {})})
    return ok, refused
