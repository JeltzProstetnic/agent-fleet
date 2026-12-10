from aos import tree


def _fs(tmp_path):
    home = tmp_path / "Users" / "M"
    (home / "Downloads" / "Sub").mkdir(parents=True)
    (home / "Downloads" / "b.pdf").write_text("x")
    (home / "Downloads" / "A.odt").write_text("x")
    (home / "Downloads" / ".hidden").write_text("x")
    (home / "Downloads" / "desktop.ini").write_text("x")
    (home / "Downloads" / "Sub" / "deep.txt").write_text("x")
    (home / "Music").mkdir()
    return home


def test_roots_grouped_like_explorer_missing_ones_left_out(tmp_path):
    home = _fs(tmp_path)
    t = tree.Tree([("Quick access", "Downloads", str(home / "Downloads")), ("Quick access", "Music", str(home / "Music")),
                   ("Quick access", "Videos", str(home / "Videos")), ("This PC", "C:", str(tmp_path))])
    r = t.roots()
    assert [(x["group"], x["name"]) for x in r] == [("Quick access", "Downloads"), ("Quick access", "Music"), ("This PC", "C:")]
    assert all(x["id"].startswith("fs:") and "path" not in x for x in r)


def test_children_folders_first_sorted_hidden_skipped_and_reachable_only_by_listing(tmp_path):
    home = _fs(tmp_path)
    t = tree.Tree([("Quick access", "Downloads", str(home / "Downloads"))])
    dl = t.roots()[0]["id"]
    c = t.children(dl)
    assert [d["name"] for d in c["dirs"]] == ["Sub"]
    assert [(f["name"], f["kind"]) for f in c["files"]] == [("A.odt", "document"), ("b.pdf", "pdf")]
    sub = t.children(c["dirs"][0]["id"])
    assert [f["name"] for f in sub["files"]] == ["deep.txt"] and sub["dirs"] == []
    assert t.children("fs:0000000000000000") is None and t.children(c["files"][0]["id"]) is None
    assert tree.Tree([("x", "x", str(home))]).children(dl) is None    # an id means nothing to a tree that never listed it


def test_windows_paths():
    assert tree.win_path("/mnt/c/Users/M/Downloads/a b.pdf") == "C:\\Users\\M\\Downloads\\a b.pdf"
    assert tree.win_path("/mnt/d") == "D:\\"
    assert tree.win_path("/mnt/nas/__FMS__/x.pdf") == "\\\\MYCLOUDEX2ULTRA\\Public\\__FMS__\\x.pdf"
    assert tree.win_path("/home/user/n.md", distro="Ubuntu") == "\\\\wsl.localhost\\Ubuntu\\home\\user\\n.md"


def test_open_folders_in_explorer_files_in_their_app_unknown_ids_never(tmp_path, monkeypatch):
    home = _fs(tmp_path)
    monkeypatch.setattr(tree, "win_path", lambda p, distro=None: "C:\\" + p.replace("/", "\\").lstrip("\\"))
    calls = []
    t = tree.Tree([("Quick access", "Downloads", str(home / "Downloads"))], runner=lambda argv: calls.append(argv) or True)
    dl = t.roots()[0]["id"]
    c = t.children(dl)
    assert t.open(dl) is True and calls[-1][0] == "explorer.exe"
    odt = next(f for f in c["files"] if f["name"] == "A.odt")
    assert t.open(odt["id"]) is True
    assert calls[-1][:3] == ["powershell.exe", "-NoProfile", "-Command"] and calls[-1][-1].startswith("Start-Process -FilePath 'C:\\")
    assert t.open("fs:0000000000000000") is False and len(calls) == 2


def test_unc_files_open_through_explorer(tmp_path, monkeypatch):
    home = _fs(tmp_path)
    monkeypatch.setattr(tree, "win_path", lambda p, distro=None: "\\\\wsl.localhost\\Ubuntu" + p.replace("/", "\\"))
    calls = []
    t = tree.Tree([("Linux", "home", str(home / "Downloads"))], runner=lambda argv: calls.append(argv) or True)
    f = t.children(t.roots()[0]["id"])["files"][0]
    t.open(f["id"])
    assert calls[-1][0] == "explorer.exe" and calls[-1][1].startswith("\\\\wsl.localhost\\")
