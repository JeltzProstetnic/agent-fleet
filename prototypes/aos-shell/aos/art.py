"""Procedural, seed-driven SVG icons and faces (UN-030, UN-031, UN-033, UN-034). No model, no GPU, no network."""
import random
import re
from xml.sax.saxutils import escape

from aos import overlay

HAIR_GREY = "#c9c7c2"

# Meaning first: the glyph comes from what the item is; the seed only varies colour and composition.
GLYPH_KEYWORDS = [
    ("orbit", ("research", "science", "consciousness", "neuro", "institute")),
    ("brackets", ("code", "app", "software", "dev", "tool")),
    ("gear", ("config", "fleet", "setup", "agent")),
    ("stack", ("infra", "server", "vps", "nuc", "network", "searx")),
    ("waves", ("marketing", "social", "media", "podcast", "linkedin")),
    ("bars", ("business", "pmo", "portfolio", "finance", "sim", "opt")),
    ("note", ("music", "audio", "voice", "sound")),
    ("spark", ("creative", "image", "art", "muse", "design", "film")),
    ("book", ("writing", "book", "author", "paper", "publication")),
    ("shield", ("legal", "regulatory", "security", "compliance", "chem", "safety")),
    ("leaf", ("life", "health", "medical", "therapy", "family", "personal")),
    ("globe", ("web", "site", "browser", "youtube", "video")),
]
GLYPHS = [g for g, _ in GLYPH_KEYWORDS] + ["hex"]
# The user's own picks, by exact project name, before any keyword (the DEV 2026-12-03: "<a project> icon should be a brain
# pictogram, <another> a speaker pictogram …"): the installation's overlay ("project_glyphs"), with extra keywords
# ("glyph_words") and glyphs of its own drawn by a function ("glyph_svgs": {name: label → svg}, e.g. a company's logo).
PROJECT_GLYPHS = {}


def _own(key):
    v = overlay.get(key, {})
    return v if isinstance(v, dict) else {}


def glyph_of(label, hint=""):
    return _own("project_glyphs").get((label or "").strip().lower()) or glyph_for(f"{hint} {label}")


def glyph_for(text):
    t = (text or "").lower()
    extra = _own("glyph_words")
    for glyph, words in GLYPH_KEYWORDS:
        if any(w in t for w in tuple(words) + tuple(extra.get(glyph) or ())):
            return glyph
    return GLYPHS[sum(map(ord, t)) % len(GLYPHS)]


def initials(label):
    parts = [p for p in re.split(r"[\s\-_./]+", label or "") if p]
    if not parts:
        return "?"
    if len(parts) >= 2:
        return (parts[0][0] + parts[1][0]).upper()
    w = parts[0]
    caps = [i for i, c in enumerate(w) if c.isupper() and i > 0]
    return (w[0] + w[caps[0]]).upper() if caps else w[:2].upper()


def _hsl(h, s, l):
    return f"hsl({int(h) % 360},{int(s)}%,{int(l)}%)"


def _thin(w, px):
    return w.replace('stroke-width="6"', f'stroke-width="{px}"')


def _glyph(name, rnd):
    w = 'fill="none" stroke="#fff" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"'
    if name == "brackets":
        return f'<path d="M38 36 L22 56 L38 76 M82 36 L98 56 L82 76 M68 30 L52 82" {w}/>'
    if name == "orbit":
        r = rnd.choice([0, 30, 60])
        return (f'<g transform="rotate({r} 60 56)"><ellipse cx="60" cy="56" rx="38" ry="14" {w}/>'
                f'<ellipse cx="60" cy="56" rx="38" ry="14" transform="rotate(60 60 56)" {w}/>'
                f'<ellipse cx="60" cy="56" rx="38" ry="14" transform="rotate(120 60 56)" {w}/></g>'
                '<circle cx="60" cy="56" r="7" fill="#fff"/>')
    if name == "gear":
        teeth = "".join(f'<rect x="55" y="22" width="10" height="14" rx="2" fill="#fff" transform="rotate({a} 60 56)"/>'
                        for a in range(0, 360, 45))
        return teeth + f'<circle cx="60" cy="56" r="22" {w}/><circle cx="60" cy="56" r="8" fill="#fff"/>'
    if name == "stack":
        return "".join(f'<rect x="28" y="{y}" width="64" height="16" rx="5" {w}/><circle cx="40" cy="{y + 8}" r="3" fill="#fff"/>'
                       for y in (28, 50, 72))
    if name == "waves":
        return "".join(f'<path d="M{40 + 0} {56 - k} A{k} {k} 0 0 1 {40 + 0} {56 + k}" {w} transform="translate({k * 0.9} 0)"/>'
                       for k in (10, 22, 34)) + '<circle cx="34" cy="56" r="7" fill="#fff"/>'
    if name == "bars":
        hs = [rnd.randint(18, 50) for _ in range(4)]
        return "".join(f'<rect x="{26 + i * 18}" y="{84 - h}" width="12" height="{h}" rx="3" fill="#fff"/>'
                       for i, h in enumerate(hs)) + f'<path d="M22 86 H98" {w}/>'
    if name == "note":
        return (f'<path d="M50 78 V34 L84 28 V72" {w}/><ellipse cx="42" cy="78" rx="10" ry="8" fill="#fff"/>'
                '<ellipse cx="76" cy="72" rx="10" ry="8" fill="#fff"/>')
    if name == "spark":
        return ('<path d="M60 22 L68 48 L94 56 L68 64 L60 90 L52 64 L26 56 L52 48 Z" fill="#fff"/>'
                '<circle cx="88" cy="30" r="5" fill="#fff"/><circle cx="32" cy="82" r="4" fill="#fff"/>')
    if name == "book":
        return (f'<path d="M60 36 C48 28 34 28 24 32 V80 C34 76 48 76 60 84 C72 76 86 76 96 80 V32 C86 28 72 28 60 36 Z" {w}/>'
                f'<path d="M60 36 V84" {w}/>')
    if name == "shield":
        return f'<path d="M60 24 L90 34 V58 C90 74 76 86 60 92 C44 86 30 74 30 58 V34 Z" {w}/><path d="M46 58 L56 68 L76 46" {w}/>'
    if name == "leaf":
        return f'<path d="M30 84 C30 46 56 28 92 28 C92 64 72 86 36 86 Z" {w}/><path d="M34 82 L74 46" {w}/>'
    if name == "globe":
        return (f'<circle cx="60" cy="56" r="32" {w}/><ellipse cx="60" cy="56" rx="14" ry="32" {w}/>'
                f'<path d="M28 56 H92 M34 40 H86 M34 72 H86" {w}/>')
    if name == "brain":   # two hemispheres with a few gyri
        return (f'<path d="M57 28 C47 22 33 26 31 38 C23 41 21 53 27 59 C21 66 25 80 37 80 C41 88 53 88 57 82 Z" {w}/>'
                f'<path d="M63 28 C73 22 87 26 89 38 C97 41 99 53 93 59 C99 66 95 80 83 80 C79 88 67 88 63 82 Z" {w}/>'
                f'<path d="M39 46 C45 43 50 49 48 56 M37 67 C43 62 50 66 51 73 M81 46 C75 43 70 49 72 56 '
                f'M83 67 C77 62 70 66 69 73" {_thin(w, 4)}/>')
    if name == "speaker":
        return (f'<path d="M28 46 H42 L60 31 V81 L42 66 H28 Z" fill="#fff"/>'
                f'<path d="M71 45 C77 51 77 61 71 67" {w}/><path d="M80 36 C92 48 92 64 80 76" {w}/>')
    if name == "palm":    # a palm on a beach, sun and sea
        return ('<circle cx="30" cy="30" r="7" fill="#fff"/>'
                f'<path d="M62 78 C59 66 58 54 63 42" {w}/>'
                f'<path d="M63 42 C53 32 41 32 33 39 M63 42 C59 29 49 23 40 24 M63 42 C70 30 82 29 90 35 '
                f'M63 42 C73 38 85 42 89 51 M63 42 C53 43 44 48 40 56" {_thin(w, 5)}/>'
                f'<path d="M20 82 C40 75 82 75 100 82" {w}/><path d="M30 91 C38 88 46 88 54 91 C62 94 70 94 78 91" {_thin(w, 3)}/>')
    if name == "palette":   # a paint palette with its thumb hole and paints, a brush across it
        return (f'<path d="M58 26 C35 26 23 43 25 59 C27 76 42 84 56 83 C64 82 64 75 60 71 C56 67 60 61 68 61 H77 '
                f'C87 61 92 53 90 43 C86 32 73 26 58 26 Z" {w}/>'
                '<circle cx="43" cy="44" r="5" fill="#fff"/><circle cx="58" cy="37" r="5" fill="#fff"/>'
                '<circle cx="73" cy="42" r="5" fill="#fff"/><circle cx="39" cy="61" r="5" fill="#fff"/>'
                f'<path d="M66 96 L96 62" {w}/><path d="M96 62 L103 54" stroke="#fff" stroke-width="10" stroke-linecap="round"/>')
    return f'<path d="M60 24 L88 40 V72 L60 88 L32 72 V40 Z" {w}/><circle cx="60" cy="56" r="9" fill="#fff"/>'


def icon_hue(label, seed, hint=""):
    """The hue a project's tile gradient starts with (icon_svg's first draw from the same seed) — the project's colour where
    AFOS has one (CFG-1329: the pinned question's title). None for an overlay's own glyph (fixed brand colours) or without
    a seed."""
    if seed is None or glyph_of(label, hint) in _own("glyph_svgs"):
        return None
    return random.Random(seed).randrange(360)


def icon_svg(label, seed, hint=""):
    name = glyph_of(label, hint)
    own = _own("glyph_svgs").get(name)
    if callable(own):
        return own(label)
    rnd = random.Random(seed)
    h1 = rnd.randrange(360)
    h2 = h1 + rnd.choice([28, 46, 64, 140])
    angle = rnd.choice([0, 45, 90, 135])
    blobs = "".join(
        f'<circle cx="{rnd.randint(0, 120)}" cy="{rnd.randint(0, 120)}" r="{rnd.randint(14, 46)}" '
        f'fill="#fff" opacity="{rnd.choice([0.05, 0.08, 0.12])}"/>' for _ in range(rnd.randint(2, 5)))
    glyph = _glyph(name, rnd)
    ini = escape(initials(label))
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120">'
        f'<title>{escape(label or "")}</title>'
        f'<defs><linearGradient id="g" gradientTransform="rotate({angle} .5 .5)">'
        f'<stop offset="0" stop-color="{_hsl(h1, 62, 46)}"/><stop offset="1" stop-color="{_hsl(h2, 70, 34)}"/>'
        '</linearGradient><clipPath id="c"><rect width="120" height="120" rx="28"/></clipPath></defs>'
        f'<g clip-path="url(#c)"><rect width="120" height="120" fill="url(#g)"/>{blobs}</g>'
        f'<g opacity="0.95" data-glyph="{name}">{glyph}</g>'
        f'<text x="60" y="110" text-anchor="middle" font-family="Segoe UI,Helvetica,Arial,sans-serif" '
        f'font-size="13" font-weight="700" letter-spacing="2" fill="#fff" opacity="0.85">{ini}</text></svg>')


SKIN = ["#f6d7c3", "#eac0a0", "#d9a57f", "#c68863", "#a8694a", "#8a5236", "#6b3d27", "#f1c9a5"]
HAIR = ["#2b1d14", "#4a3020", "#6e4a2a", "#a0703f", "#c8a165", "#1c1c1c", "#7a2f1e", "#3d3a36"]
CLOTH_S, CLOTH_L = 48, 42


STYLES = {"feminine": ["long", "bun", "curly", "side", "long"], "masculine": ["short", "side", "none", "curly", "short"]}
NEUTRAL_STYLES = ["short", "curly", "side", "none"]


def face_traits_used(name, seed, traits=None):
    """The visible cues: gendered ones (long hair, bun, beard) only when the presentation is known (UN-033)."""
    t = dict(traits or {})
    rnd = random.Random(seed)
    pres = t.get("presentation")
    skin = t.get("skin") or rnd.choice(SKIN)
    hair_col = t.get("hair_color") or rnd.choice(HAIR)
    hair = t.get("hair") or rnd.choice(STYLES.get(pres, NEUTRAL_STYLES))
    glasses = t.get("glasses", rnd.random() < 0.22)
    beard_roll = rnd.random() < 0.35
    beard = t.get("beard", beard_roll if pres == "masculine" else False)
    return {"skin": skin, "hair_color": hair_col, "hair": hair, "glasses": glasses, "beard": beard,
            "age": t.get("age"), "presentation": pres}


def face_svg(name, seed, traits=None):
    u = face_traits_used(name, seed, traits)
    rnd = random.Random(seed ^ 0x5BD1E995)
    bg = rnd.randrange(360)
    skin, hair_col, style, age, glasses, beard = u["skin"], u["hair_color"], u["hair"], u["age"], u["glasses"], u["beard"]
    if isinstance(age, (int, float)) and age >= 60:
        hair_col = HAIR_GREY
    cloth = _hsl(rnd.randrange(360), CLOTH_S, CLOTH_L)
    eye_dx, eye_y = rnd.choice([11, 12, 13]), rnd.choice([56, 57, 58])
    smile = rnd.choice([3, 5, 7])
    brow = rnd.choice([-3, 0, 3])
    hair_back = hair_front = ""
    if style == "long":
        hair_back = f'<path d="M30 52 C30 26 90 26 90 52 V96 H30 Z" fill="{hair_col}"/>'
    if style == "bun":
        hair_back = f'<circle cx="60" cy="20" r="11" fill="{hair_col}"/>'
    if style in ("short", "long", "bun", "side"):
        tilt = 6 if style == "side" else 0
        hair_front = f'<path d="M34 52 C32 {28 - tilt} 88 {24 + tilt} 86 52 C78 40 50 {36 + tilt} 34 52 Z" fill="{hair_col}"/>'
    if style == "curly":
        hair_front = "".join(f'<circle cx="{x}" cy="{y}" r="9" fill="{hair_col}"/>'
                             for x, y in ((38, 40), (48, 32), (60, 29), (72, 32), (82, 40), (35, 50), (85, 50)))
    lines = ""
    if isinstance(age, (int, float)) and age >= 50:
        lines = '<path d="M50 41 H70 M52 45 H68" stroke="#000" stroke-opacity=".18" stroke-width="1.5"/>'
    eyes = "".join(f'<ellipse cx="{60 + s * eye_dx}" cy="{eye_y}" rx="3.2" ry="3.6" fill="#2a2320"/>'
                   f'<path d="M{60 + s * eye_dx - 6} {eye_y - 8 + (brow if s < 0 else -brow) * 0.4} '
                   f'L{60 + s * eye_dx + 6} {eye_y - 8 - (brow if s < 0 else -brow) * 0.4}" stroke="{hair_col}" '
                   'stroke-width="2.6" stroke-linecap="round"/>' for s in (-1, 1))
    glass = ""
    if glasses:
        glass = "".join(f'<circle cx="{60 + s * eye_dx}" cy="{eye_y}" r="8" fill="none" stroke="#222" stroke-width="2"/>'
                        for s in (-1, 1)) + f'<path d="M{60 - eye_dx + 8} {eye_y} H{60 + eye_dx - 8}" stroke="#222" stroke-width="2"/>'
    beard_svg = ""
    if beard:
        beard_svg = f'<path d="M38 64 C40 92 80 92 82 64 C76 78 44 78 38 64 Z" fill="{hair_col}" opacity=".92"/>'
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120">'
        f'<title>{escape(name or "")}</title>'
        f'<defs><radialGradient id="b" cx=".5" cy=".35" r=".8"><stop offset="0" stop-color="{_hsl(bg, 55, 72)}"/>'
        f'<stop offset="1" stop-color="{_hsl(bg + 40, 45, 38)}"/></radialGradient>'
        '<clipPath id="c"><circle cx="60" cy="60" r="60"/></clipPath></defs>'
        f'<g clip-path="url(#c)"><rect width="120" height="120" fill="url(#b)"/>{hair_back}'
        f'<path d="M18 120 C22 96 40 88 60 88 C80 88 98 96 102 120 Z" fill="{cloth}"/>'
        f'<rect x="52" y="74" width="16" height="16" rx="6" fill="{skin}"/>'
        f'<ellipse cx="60" cy="58" rx="24" ry="28" fill="{skin}"/>'
        f'<ellipse cx="36" cy="60" rx="4" ry="6" fill="{skin}"/><ellipse cx="84" cy="60" rx="4" ry="6" fill="{skin}"/>'
        f'{hair_front}{lines}{eyes}{glass}'
        '<path d="M60 60 C58 66 58 68 62 68" fill="none" stroke="#000" stroke-opacity=".25" stroke-width="2" stroke-linecap="round"/>'
        f'{beard_svg}<path d="M52 74 Q60 {74 + smile} 68 74" fill="none" stroke="#7a3b32" stroke-width="2.6" stroke-linecap="round"/>'
        '</g></svg>')
