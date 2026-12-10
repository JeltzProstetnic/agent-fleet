import json

from aos import recent

RAW = json.dumps([
    {"target": "C:\\Users\\M\\Documents\\Buch\\Emergenz.odt", "folder": False, "when": "2026-11-30T22:26:00Z"},
    {"target": "C:\\Users\\M\\Downloads", "folder": True, "when": "2026-11-30T20:00:00Z"},
    {"target": "\\\\wsl.localhost\\Ubuntu\\home\\jeltz\\notes.md", "folder": False, "when": "2026-12-02T12:43:00Z"},
    {"target": "C:\\x\\clip.wav", "folder": False, "when": "2026-11-30T18:50:00Z"},
])


def test_parse_classifies_and_names():
    items = {i["name"]: i for i in recent.parse(RAW)}
    book = items["Emergenz.odt"]
    assert book["app"] == "Writer" and book["kind"] == "document"
    assert book["id"] == recent.item_id("C:\\Users\\M\\Documents\\Buch\\Emergenz.odt")
    assert items["Downloads"]["kind"] == "folder" and items["Downloads"]["app"] == "Explorer"
    assert items["notes.md"]["kind"] == "text"
    assert items["clip.wav"]["kind"] == "audio"


def test_parse_single_object_and_garbage():
    one = json.dumps({"target": "C:\\a.pdf", "folder": False, "when": "x"})
    assert [i["name"] for i in recent.parse(one)] == ["a.pdf"]
    assert recent.parse("") == [] and recent.parse("not json") == []


def test_item_id_is_stable_and_case_insensitive():
    assert recent.item_id("C:\\A.odt") == recent.item_id("c:\\a.odt")
    assert recent.item_id("C:\\A.odt").startswith("doc:")


def test_open_only_listed_targets_with_the_right_launcher():
    calls = []
    r = recent.Recent(lister=lambda: recent.parse(RAW), runner=lambda argv: calls.append(argv) or True)
    book = recent.item_id("C:\\Users\\M\\Documents\\Buch\\Emergenz.odt")
    assert r.open(book) is True
    assert calls[-1][:2] == ["powershell.exe", "-NoProfile"]
    assert "Start-Process -FilePath 'C:\\Users\\M\\Documents\\Buch\\Emergenz.odt'" in calls[-1][-1]
    md = recent.item_id("\\\\wsl.localhost\\Ubuntu\\home\\jeltz\\notes.md")
    assert r.open(md) is True
    assert calls[-1] == ["explorer.exe", "\\\\wsl.localhost\\Ubuntu\\home\\jeltz\\notes.md"]
    assert r.open("doc:000000000000") is False
    assert len(calls) == 2


def test_single_quotes_in_paths_are_escaped():
    raw = json.dumps([{"target": "C:\\it's.odt", "folder": False, "when": "x"}])
    calls = []
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: calls.append(argv) or True)
    r.open(recent.item_id("C:\\it's.odt"))
    assert "'C:\\it''s.odt'" in calls[-1][-1]


def test_what_the_agents_opened_for_their_work_is_not_recent():
    raw = json.dumps([
        {"target": "C:\\Temp\\cc-open", "folder": True, "when": "a"},
        {"target": "C:\\Temp\\cc-open\\README.md", "folder": False, "when": "a"},
        {"target": "c:\\temp\\CC-AUDIO\\sweep.wav", "folder": False, "when": "a"},
        {"target": "C:\\Temp\\cc-audio", "folder": True, "when": "a"},
        {"target": "C:\\Temp\\mine.txt", "folder": False, "when": "a"},
        {"target": "C:\\Users\\M\\Downloads\\bill.pdf", "folder": False, "when": "a"},
    ])
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: True)
    assert [i["name"] for i in r.list()] == ["mine.txt", "bill.pdf"]
    assert r.open(recent.item_id("C:\\Temp\\cc-open\\README.md")) is False


def test_open_also_reaches_pinned_documents_that_left_the_windows_list():
    calls = []
    r = recent.Recent(lister=lambda: [], runner=lambda argv: calls.append(argv) or True)
    gone = recent.parse(json.dumps([{"target": "C:\\Books\\Old.odt", "folder": False, "when": "x"}]))[0]
    assert r.open(gone["id"]) is False
    assert r.open(gone["id"], extra=[gone]) is True
    assert "C:\\Books\\Old.odt" in calls[-1][-1]


# ── UN-059: ordered opens make agent-dir items visible ──────────────────

def test_agent_dir_hidden_without_ordered_log(tmp_path):
    """An agent-dir entry is hidden when there is no ordered-opens log."""
    raw = json.dumps([
        {"target": "C:\\Temp\\cc-open\\report.pdf", "folder": False, "when": "a"},
        {"target": "C:\\Users\\M\\bill.pdf", "folder": False, "when": "a"},
    ])
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: True,
                       ordered_log=str(tmp_path / "ordered-opens.jsonl"))
    names = [i["name"] for i in r.list()]
    assert names == ["bill.pdf"]


def test_agent_dir_shown_with_matching_ordered_log(tmp_path):
    """An agent-dir entry is shown when its win path matches a log line (case-insensitive, normalised slashes)."""
    log = tmp_path / "ordered-opens.jsonl"
    # Log uses forward slashes and uppercase — the Recent entry uses backslashes and mixed case
    log.write_text(json.dumps({"ts": 1, "path": "/home/user/report.pdf",
                               "win": "C:/TEMP/CC-OPEN/Report.pdf", "words": "show report"}) + "\n")
    raw = json.dumps([
        {"target": "C:\\Temp\\cc-open\\report.pdf", "folder": False, "when": "a"},
        {"target": "C:\\Users\\M\\bill.pdf", "folder": False, "when": "a"},
    ])
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: True,
                       ordered_log=str(log))
    names = [i["name"] for i in r.list()]
    assert "report.pdf" in names
    assert "bill.pdf" in names


def test_malformed_log_line_skipped(tmp_path):
    """A malformed JSON line in the log is silently skipped — no extra items shown, no crash."""
    log = tmp_path / "ordered-opens.jsonl"
    log.write_text("not valid json\n{}\n" +
                   json.dumps({"ts": 1, "path": "/x", "win": "C:/Temp/cc-open/a.txt", "words": "x"}) + "\n")
    raw = json.dumps([
        {"target": "C:\\Temp\\cc-open\\a.txt", "folder": False, "when": "a"},
        {"target": "C:\\Temp\\cc-open\\b.txt", "folder": False, "when": "a"},
    ])
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: True,
                       ordered_log=str(log))
    names = [i["name"] for i in r.list()]
    assert "a.txt" in names      # has a matching log line
    assert "b.txt" not in names  # no matching log line, still hidden


def test_the_same_item_appears_once(tmp_path):
    """UN-059, the DEV: "agif had a duplicate in recent documents" — Windows keeps two shortcuts (AGIF.lnk, AGIF (2).lnk)
    to one folder; both are the same item, so it is listed once, at its newest place."""
    raw = json.dumps([
        {"target": "\\\\MYCLOUDEX2ULTRA\\Public\\__FMS__\\Media\\Images\\AGIF", "folder": True, "when": "2026-12-03T20:13:02Z"},
        {"target": "C:\\Temp\\mine.txt", "folder": False, "when": "2026-12-03T20:05:00Z"},
        {"target": "\\\\MYCLOUDEX2ULTRA\\Public\\__FMS__\\Media\\Images\\agif", "folder": True, "when": "2026-12-03T19:59:18Z"},
    ])
    r = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: True, ordered_log=str(tmp_path / "none.jsonl"))
    got = [(i["name"], i["when"]) for i in r.list()]
    print("listed:", got)
    assert got == [("AGIF", "2026-12-03T20:13:02Z"), ("mine.txt", "2026-12-03T20:05:00Z")]


def test_a_windows_1252_byte_in_the_powershell_output_does_not_empty_the_list(monkeypatch):
    """The apps list fell over on one 0xe1 byte on 2026-12-03 (apps.decode); Windows' Recent Items is read the same way."""
    good = json.dumps([{"target": "C:\\Users\\M\\Gr\u00e1fico.odt", "folder": False, "when": "2026-12-03T20:00:00Z"}],
                      ensure_ascii=False)
    raw = good.encode("cp1252")

    class R:
        def __init__(self, stdout): self.stdout = stdout
    monkeypatch.setattr(recent.subprocess, "run", lambda argv, **kw: R(b"C:\\x\\recent.ps1\n" if argv[0] == "wslpath" else raw))
    names = [i["name"] for i in recent._powershell_list()]
    print("names:", names)
    assert names == ["Gr\u00e1fico.odt"]
