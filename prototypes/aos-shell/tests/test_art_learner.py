import xml.etree.ElementTree as ET

from aos import art, learner, overlay


def parse(svg):
    return ET.fromstring(svg)


def test_icon_is_valid_deterministic_and_seed_sensitive():
    a = art.icon_svg("rover", 42, "research + code")
    assert a == art.icon_svg("rover", 42, "research + code")
    assert a != art.icon_svg("rover", 43, "research + code")
    root = parse(a)
    assert root.tag.endswith("svg")
    assert "RO" in a or "R" in a


def test_icon_escapes_label():
    svg = art.icon_svg('<b>&"x', 1, "")
    parse(svg)
    assert "<b>" not in svg


def test_glyph_follows_meaning():
    assert art.glyph_for("code") == "brackets"
    assert art.glyph_for("research + writing") == "orbit"
    assert art.glyph_for("infra") == "stack"
    assert art.glyph_for("marketing") == "waves"
    assert art.glyph_for("zzz") in art.GLYPHS


def test_initials():
    assert art.initials("cfg-agent-fleet") == "CA"
    assert art.initials("myApp") == "MA"
    assert art.initials("Ada Lovelace") == "AL"
    assert art.initials("x") == "X"
    assert art.initials("") == "?"


def test_face_valid_deterministic_seed_sensitive_and_traits_apply():
    f = art.face_svg("Ada Lovelace", 7)
    assert f == art.face_svg("Ada Lovelace", 7)
    assert f != art.face_svg("Ada Lovelace", 8)
    parse(f)
    old = art.face_svg("Ada Lovelace", 7, {"age": 80})
    assert old != f
    assert art.HAIR_GREY in old
    parse(art.face_svg("A&B <c>", 3, {"glasses": True, "beard": True}))


def test_face_presentation_drives_the_cues_and_unknown_stays_neutral():
    for seed in range(60):
        neutral = art.face_traits_used("X", seed, {})
        assert neutral["beard"] is False and neutral["hair"] not in ("long", "bun")
        fem = art.face_traits_used("X", seed, {"presentation": "feminine"})
        assert fem["beard"] is False
        masc = art.face_traits_used("X", seed, {"presentation": "masculine"})
        assert masc["hair"] not in ("long", "bun")
    assert any(art.face_traits_used("X", s, {"presentation": "feminine"})["hair"] in ("long", "bun") for s in range(30))
    assert any(art.face_traits_used("X", s, {"presentation": "masculine"})["beard"] for s in range(30))
    assert art.face_traits_used("X", 1, {"presentation": "masculine", "beard": False})["beard"] is False


def test_cooccurrence_counts_pairs_in_windows():
    H = 3600
    events = []
    for day in range(5):
        base = day * 86400
        events += [(base + 10, "write"), (base + 600, "music")]
    events += [(9 * 86400, "write"), (20 * 86400, "code")]
    links = learner.cooccurrence(events, window_s=H)
    pair = next(l for l in links if {l["a"], l["b"]} == {"write", "music"})
    assert pair["together"] == 5
    assert abs(pair["conf_a_b"] - (5 / 6 if pair["a"] == "write" else 1.0)) < 1e-9
    assert not any({l["a"], l["b"]} == {"write", "code"} for l in links)


def test_suggestions_filter_and_text():
    events = []
    for day in range(4):
        events += [(day * 86400, "project:a"), (day * 86400 + 60, "project:b")]
    events += [(50 * 86400, "project:a"), (50 * 86400 + 5, "project:c")]
    events += [(d * 86400, "project:z") for d in range(60, 70)]
    s = learner.suggestions(learner.cooccurrence(events), labels={"project:a": "A", "project:b": "B"})
    assert len(s) == 1
    assert {s[0]["a"], s[0]["b"]} == {"project:a", "project:b"}
    assert "A" in s[0]["text"] and "B" in s[0]["text"]


def test_suggestions_ignore_an_always_on_activity():
    events = []
    for h in range(40):
        events.append((h * 3600, "cfg"))
        if h < 6:
            events += [(h * 3600 + 5, "write"), (h * 3600 + 9, "music")]
        elif h < 12:
            events.append((h * 3600 + 5, "code"))
    links = learner.cooccurrence(events)
    s = learner.suggestions(links)
    assert {s[0]["a"], s[0]["b"]} == {"write", "music"}
    assert not any("cfg" in (x["a"], x["b"]) for x in s)
    pair = next(l for l in links if {l["a"], l["b"]} == {"write", "music"})
    assert abs(pair["lift"] - 6 * 40 / (6 * 6)) < 1e-9


def test_sweep_hours_do_not_link_anything():
    events = [(5, f"p{i}") for i in range(8)]  # one hour in which 8 projects changed: a fleet sweep
    events += [(3600 * 2, "p0"), (3600 * 2 + 9, "p1")]
    links = learner.cooccurrence(events, sweep_k=6)
    assert [(l["a"], l["b"], l["together"]) for l in links] == [("p0", "p1", 1)]


def test_related_for_item():
    events = []
    for day in range(4):
        events += [(day * 86400, "x"), (day * 86400 + 60, "y")]
    rel = learner.related(learner.cooccurrence(events), "x")
    assert rel and rel[0]["id"] == "y"


def test_without_an_overlay_every_project_gets_the_glyph_of_its_meaning():
    assert art.PROJECT_GLYPHS == {}
    assert art.glyph_of("alpha", "research") == "orbit" and art.glyph_of("notes", "writing") == "book"
    assert art.glyph_of("life", "") == "leaf"   # by its keyword, not by a pick
    assert art.icon_hue("alpha", 7, "research") is not None


def test_named_projects_get_the_pictogram_the_user_chose():
    # the DEV 2026-12-03 ~15:4x: "<a project's> icon should be a brain pictogram, <another> a speaker pictogram, life should
    # show the palm beach icon, <another> a paint palette with brush pictogram, <the employer's> the company's i" — an
    # installation's picks (its overlay "project_glyphs"), extra keywords ("glyph_words") and glyphs of its own ("glyph_svgs")
    def logo(label):
        return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120"><title>{label}</title><g data-glyph="logo"/></svg>'
    overlay.use({"project_glyphs": {"alpha": "brain", "voice": "speaker", "life": "palm", "studio": "palette", "work": "logo"},
                 "glyph_words": {"orbit": ("rover",)}, "glyph_svgs": {"logo": logo}})
    want = {"alpha": "brain", "voice": "speaker", "life": "palm", "studio": "palette", "work": "logo"}
    for name, glyph in want.items():
        assert art.glyph_of(name, "research personal code music") == glyph, name
        svg = art.icon_svg(name, 7, "research personal code music")
        assert f'data-glyph="{glyph}"' in svg, name
        parse(svg)
    assert art.icon_svg("work", 7) == logo("work") and art.icon_hue("work", 7) is None   # its own colours, not a seed's
    # sub-projects and others keep the keyword glyphs; an extra keyword names its glyph
    assert art.glyph_of("work-sub", "") != "logo"
    assert art.glyph_of("rover", "") == "orbit"
