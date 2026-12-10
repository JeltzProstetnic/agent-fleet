from aos import insight, semantic

DAY = 86400.0


def test_summarize_markdown_headings_only():
    s = insight.summarize_markdown("# Top\ntext closed\n## Sub one\nmore\n### Deep\n")
    assert s["headings"] == ["Top", "Sub one", "Deep"]
    assert s["lines"] == 5
    assert "closed" not in str(s)


def test_sources_respect_permission(tmp_path):
    f = tmp_path / "career.md"
    f.write_text("# Career\n## Employer\n")
    defs = [{"id": "career", "label": "Career", "path": str(f)},
            {"id": "missing", "label": "Missing", "path": str(tmp_path / "nope.md")}]
    out = {s["id"]: s for s in insight.insight_sources(defs, permissions={})}
    assert out["career"]["state"] == "ask"
    assert "summary" not in out["career"]
    assert out["career"]["persisted"] and out["career"]["processed"]
    assert out["missing"]["exists"] is False
    out = {s["id"]: s for s in insight.insight_sources(defs, permissions={"career": "granted"})}
    assert out["career"]["summary"]["headings"] == ["Career", "Employer"]
    out = {s["id"]: s for s in insight.insight_sources(defs, permissions={"career": "declined"})}
    assert "summary" not in out["career"]


def _pending(action, nxt, due=None, status="open"):
    return {"action": action, "work": {"next": nxt, "status": status} if nxt else {}, "due": due,
            "title": "T", "file": "pending-x.md"}


def test_whats_next_ranks_due_soon_first_and_hides_confidential_text():
    now = 1000 * DAY
    projects = [{"name": "a", "priority": 1}, {"name": "b", "priority": 2}, {"name": "closed", "priority": 1}]
    pending = {
        "a": [_pending("act", "build the prototype")],
        "b": [_pending("act", "renew the token", due="1970-01-01")],
        "closed": [_pending("act", "confidential plan")],
    }
    import time as _t
    today = _t.strftime("%Y-%m-%d", _t.localtime(now))
    pending["b"][0]["due"] = today
    activity = {"a": [(now - 3600, "did a thing")], "b": [], "closed": [(now - 60, "closed subject")]}
    items = insight.whats_next(projects, pending, activity, answers={}, now=now, confidential={"closed"})
    assert items[0]["project"] == "b"
    texts = " ".join(i["title"] + i["why"] for i in items)
    assert "confidential plan" not in texts and "closed subject" not in texts
    assert any(i["project"] == "closed" for i in items)


def test_whats_next_confidential_items_collapse_to_one_per_project():
    projects = [{"name": "closed", "priority": 2}]
    pending = {"closed": [_pending("act", "x1"), _pending("await-user-decision", "x2"), _pending("act", "x3")]}
    for n, p in enumerate(pending["closed"]):
        p["file"] = f"pending-{n}.md"
    items = insight.whats_next(projects, pending, {}, {}, 1000 * DAY, {"closed"})
    assert len(items) == 1
    assert "3 open items" in items[0]["title"]


def test_whats_next_drops_reference_done_and_answered_no():
    now = 1000 * DAY
    projects = [{"name": "a", "priority": 1}]
    pending = {"a": [_pending("reference", "old"), _pending("act", "done thing", status="done"),
                     _pending("act", "real next")]}
    items = insight.whats_next(projects, pending, {}, answers={}, now=now, confidential=set())
    assert [i["title"] for i in items] == ["real next"]
    nid = items[0]["id"]
    assert insight.whats_next(projects, pending, {}, answers={nid: "no"}, now=now, confidential=set()) == []
    later = insight.whats_next(projects, pending, {}, answers={nid: "later"}, now=now, confidential=set())
    assert later[0]["answer"] == "later"


def test_whats_next_name_date_today_or_past_is_a_creation_date_not_a_due_date():
    now = 1000 * DAY
    import time as _t
    today = _t.strftime("%Y-%m-%d", _t.localtime(now))
    past = _t.strftime("%Y-%m-%d", _t.localtime(now - 5 * DAY))
    projects = [{"name": "a", "priority": 1}]
    p1, p2, p3 = _pending("act", "made today", due=today), _pending("act", "made earlier", due=past), _pending("act", "line due", due=past)
    p1["due_from"] = p2["due_from"] = "name"
    p3["due_from"] = "line"
    items = {i["title"]: i for i in insight.whats_next(projects, {"a": [p1, p2, p3]}, {}, {}, now, set())}
    assert items["made today"]["source"] == "handover" and items["made earlier"]["source"] == "handover"
    assert items["line due"]["source"] == "overdue"


def test_whats_next_older_handover_ranks_below_newer():
    old, new = _pending("act", "old handover"), _pending("act", "new handover")
    old["age_days"], new["age_days"] = 80, 1
    items = insight.whats_next([{"name": "a", "priority": 1}], {"a": [old, new]}, {}, {}, 1000 * DAY, set())
    assert [i["title"] for i in items] == ["new handover", "old handover"]


def test_pending_items_carry_age(tmp_path):
    from aos import sources
    (tmp_path / "docs").mkdir()
    (tmp_path / "docs" / "pending-x.md").write_text("<!-- Action: act -->\n# X\n")
    items = sources.pending_items(str(tmp_path))
    assert items[0]["age_days"] < 1


def test_whats_next_future_scheduled_far_away_is_later():
    now = 1000 * DAY
    import time as _t
    far = _t.strftime("%Y-%m-%d", _t.localtime(now + 40 * DAY))
    projects = [{"name": "a", "priority": 1}]
    pending = {"a": [_pending("act", "far thing", due=far), _pending("act", "near thing")]}
    items = insight.whats_next(projects, pending, {}, answers={}, now=now, confidential=set())
    assert [i["title"] for i in items] == ["near thing", "far thing"]


def test_semantic_layout_commands():
    assert semantic.parse("chat smaller") == [{"area": "chat", "op": "shrink"}]
    assert semantic.parse("make the people bigger and hide entertainment") == [
        {"area": "people", "op": "grow"}, {"area": "entertainment", "op": "hide"}]
    assert semantic.parse("show music") == [{"area": "entertainment", "op": "show"}]
    assert semantic.parse("files larger") == [{"area": "topics", "op": "grow"}]
    assert semantic.parse("put the team on the left") == [{"area": "team", "op": "left"}]
    assert semantic.parse("what is the weather") == []
