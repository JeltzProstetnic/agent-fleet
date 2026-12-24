import json
import sqlite3

from aos import apps

RAW = json.dumps([
    {"group": "pinned", "name": "Chrome", "lnk": "C:\\P\\Chrome.lnk", "target": "C:\\c\\chrome.exe", "folder": "", "icon": "aaaa"},
    {"group": "pinned", "name": "Writer", "lnk": "C:\\P\\Writer.lnk", "target": "C:\\lo\\swriter.exe", "folder": "", "icon": ""},
    {"group": "start", "name": "Calc", "lnk": "C:\\S\\LO\\Calc.lnk", "target": "C:\\lo\\scalc.exe", "folder": "LibreOffice", "icon": "bbbb"},
    {"group": "running", "name": "chrome", "pid": 42, "title": "Tab", "target": "C:\\C\\CHROME.EXE", "icon": "aaaa"},
    {"group": "running", "name": "evil", "pid": "1; rm", "title": "x", "target": "", "icon": ""},
])


def make(calls=None, **kw):
    return apps.Apps(lister=lambda: apps.parse(RAW), runner=lambda argv: (calls.append(argv) if calls is not None else None) or True, **kw)


def test_view_groups_marks_running_pinned_and_sends_no_paths():
    v = make().view()
    assert [(x["name"], x["running"]) for x in v["pinned"]] == [("Chrome", True), ("Writer", False)]
    assert [x["win"] for x in v["pinned"]] == ["win:42", None]                # a click brings the open window forward
    assert [(x["name"], x["folder"]) for x in v["start"]] == [("Calc", "LibreOffice")]
    assert [x["title"] for x in v["running"]] == ["Tab"]                      # a pid that is not a number is dropped
    assert v["running"][0]["pinned"] is True
    for g in ("pinned", "start", "running"):
        for x in v[g]:
            assert "lnk" not in x and "target" not in x and x["id"].split(":")[0] in ("app", "win")


FRONT = "C:\\aos\\tools\\app-front.ps1"
PS_FILE = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", FRONT]


def test_launch_only_listed_ids_with_the_right_command():
    """CFG-1729: a shortcut starts through tools/app-front.ps1, which waits for the new window and brings it to the foreground;
    a running window's entry is brought to the foreground by its process id through the same script (no AppActivate)."""
    calls = []
    a = make(calls, front_script=FRONT)
    chrome = a.view()["pinned"][0]["id"]
    assert a.launch(chrome) is True
    assert calls[-1] == PS_FILE + ["-Path", "C:\\P\\Chrome.lnk", "-Exe", "C:\\c\\chrome.exe"]
    assert a.launch("win:42") is True
    assert calls[-1] == PS_FILE + ["-ProcessId", "42"]
    assert not any("AppActivate" in " ".join(c) for c in calls)
    assert a.launch("win:43") is False and a.launch("app:000000000000") is False and a.launch("") is False
    assert len(calls) == 2


def test_a_shortcut_without_a_target_starts_without_the_exe_argument():
    raw = json.dumps([{"group": "pinned", "name": "Store app", "lnk": "C:\\P\\Store.lnk", "target": "", "folder": "", "icon": ""}])
    calls = []
    a = apps.Apps(lister=lambda: apps.parse(raw), runner=lambda argv: calls.append(argv) or True, front_script=FRONT)
    assert a.launch(a.view()["pinned"][0]["id"]) is True
    assert calls[-1] == PS_FILE + ["-Path", "C:\\P\\Store.lnk"], "an empty argument would not survive Windows' command line"


def test_the_front_script_waits_for_the_new_window_and_takes_the_foreground_lock():
    """tools/app-front.ps1 (CFG-1729), read as text — it only runs on Windows: Start-Process, then the new top-level window of the
    started program (its process id, else its exe), then AttachThreadInput to the foreground thread + SetForegroundWindow, a
    minimized window restored; a process id alone fronts that program's window."""
    import os
    src = open(os.path.join(apps.HERE, "tools", "app-front.ps1"), encoding="utf-8").read()
    assert "param(" in src and "$Path" in src and "$Exe" in src and "$ProcessId" in src
    for api in ("AttachThreadInput", "SetForegroundWindow", "GetForegroundWindow", "GetWindowThreadProcessId", "GetCurrentThreadId", "BringWindowToTop"):
        assert api in src, api
    assert "SW_RESTORE = 9" in src and "IsIconic" in src
    start = src.index("Start-Process -FilePath $Path")
    assert "Start-Sleep" in src[start:] and start < src.rindex("[AfosFront]::Front($hit)"), "the window is fronted after the start, once it exists"
    assert "AttachThreadInput(me, fgt, false)" in src, "the input queues are detached again"
    assert "AppActivate" not in src


# ---- CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our duplicated taskbar should also launch the
# windows in the primary chat widget"): which taskbar entries are Chrome or a LibreOffice app, and what Chrome's own "On startup"
# setting opens (Q-1469-CHROME) ----
def test_kind_tells_chrome_and_the_libreoffice_apps_apart_from_every_other_app():
    a = make()
    v = a.view()
    chrome, writer, calc = v["pinned"][0]["id"], v["pinned"][1]["id"], v["start"][0]["id"]
    assert a.kind(chrome) == ("chrome", None) and a.kind(writer) == ("office", "writer") and a.kind(calc) == ("office", "calc")
    assert a.kind("win:42") == ("chrome", None), "a running Chrome window's entry is Chrome too"
    assert a.kind("win:43") is None and a.kind("") is None and a.kind(None) is None
    for target, kind in (("C:\\Program Files\\LibreOffice\\program\\soffice.exe", ("office", "start")), ("C:\\lo\\soffice.bin", ("office", "start")),
                         ("C:\\lo\\simpress.exe", ("office", "impress")), ("C:\\lo\\sdraw.exe", ("office", "draw")), ("C:\\lo\\smath.exe", None),
                         ("C:\\Users\\x\\AppData\\Local\\Google\\Chrome\\Application\\chrome.exe", ("chrome", None)),
                         ("C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe", None), ("C:\\W\\notepad.exe", None), ("", None)):
        assert apps.kind(target) == kind, target


def test_startup_is_chromes_own_on_startup_setting_pages_or_the_new_tab_page(tmp_path):
    urls = {"session": {"restore_on_startup": 4, "startup_urls": ["https://mail.google.com/", "https://calendar.google.com/", "javascript:x", ""]}}
    assert apps.startup(json.dumps(urls)) == {"urls": ["https://mail.google.com/", "https://calendar.google.com/"]}
    assert apps.startup(json.dumps({"session": {"restore_on_startup": 5}})) == {"blank": True}, "the new-tab page"
    assert apps.startup(json.dumps({"session": {"restore_on_startup": 1}})) == {"blank": True}, "continue where you left off: Chrome restores only at its own start — a new window is a new tab"
    assert apps.startup(json.dumps({"session": {"restore_on_startup": 4, "startup_urls": []}})) == {"blank": True}
    assert apps.startup(json.dumps({})) == {"blank": True} and apps.startup("nope") == {"blank": True} and apps.startup("") == {"blank": True}
    p = tmp_path / "Preferences"
    p.write_text(json.dumps(urls))
    assert make(prefs_file=str(p)).startup() == {"urls": ["https://mail.google.com/", "https://calendar.google.com/"]}
    assert make(prefs_file=str(tmp_path / "missing")).startup() == {"blank": True} and make().startup() == {"blank": True}


def test_kinds_name_every_chrome_and_libreoffice_entry_for_the_remote_shell():
    """CFG-1729: the PC's helper sends these with the taskbar list, so AFOS on the Z8 docks the same entries the PC's own AFOS does."""
    a = make()
    v = a.view()
    chrome, writer, calc = v["pinned"][0]["id"], v["pinned"][1]["id"], v["start"][0]["id"]
    assert a.kinds() == {chrome: ["chrome", None], writer: ["office", "writer"], calc: ["office", "calc"], "win:42": ["chrome", None]}
    assert apps.Apps(lister=lambda: []).kinds() == {}


def test_a_shortcut_path_with_a_quote_travels_as_one_argument():
    raw = json.dumps([{"group": "pinned", "name": "It", "lnk": "C:\\it's.lnk", "target": "", "folder": "", "icon": ""}])
    calls = []
    a = apps.Apps(lister=lambda: apps.parse(raw), runner=lambda argv: calls.append(argv) or True, front_script=FRONT)
    a.launch(a.view()["pinned"][0]["id"])
    assert calls[-1][-2:] == ["-Path", "C:\\it's.lnk"], "an argument of its own: no command text to quote"


def test_lister_failure_and_garbage_give_empty_groups():
    assert apps.parse("") == [] and apps.parse("nope") == []
    single = apps.parse(json.dumps({"group": "pinned", "name": "One", "lnk": "C:\\o.lnk", "icon": ""}))
    assert [x["name"] for x in single] == ["One"]

    def boom():
        raise OSError("no windows here")
    v = apps.Apps(lister=boom, runner=lambda a: True).view()
    assert {k: x for k, x in v.items() if k != "system"} == {"pinned": [], "start": [], "running": [], "favourites": [], "tray": [], "overflow": []}
    assert [s["kind"] for s in v["system"]] == ["network", "volume", "bluetooth"]   # shell icons, there without a lister


def test_bookmark_bar_flattened_web_links_only():
    bm = {"roots": {"bookmark_bar": {"children": [
        {"type": "url", "name": "GH", "url": "https://github.com/"},
        {"type": "folder", "name": "News", "children": [
            {"type": "url", "name": "ORF", "url": "https://orf.at"},
            {"type": "url", "name": "js", "url": "javascript:alert(1)"},
            {"type": "folder", "name": "Deep", "children": [{"type": "url", "name": "BBC", "url": "http://bbc.com"}]}]}]},
        "other": {"children": [{"type": "url", "name": "Elsewhere", "url": "https://x.org"}]}}}
    favs = apps.bookmarks(json.dumps(bm))
    assert [(f["name"], f["url"], f["folder"]) for f in favs] == [
        ("GH", "https://github.com/", ""), ("ORF", "https://orf.at", "News"), ("BBC", "http://bbc.com", "News / Deep")]
    assert all(f["id"].startswith("fav:") for f in favs)
    assert apps.bookmarks("") == [] and apps.bookmarks("{}") == []


def _favicon_db(path):
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE icon_mapping (page_url TEXT, icon_id INTEGER)")
    db.execute("CREATE TABLE favicon_bitmaps (icon_id INTEGER, image_data BLOB, width INTEGER)")
    db.execute("INSERT INTO icon_mapping VALUES ('https://github.com/', 1)")
    db.executemany("INSERT INTO favicon_bitmaps VALUES (1, ?, ?)", [(b"PNG16", 16), (b"PNG32", 32), (b"PNG256", 256)])
    db.commit()
    db.close()


def test_favicons_read_from_a_copy_of_chromes_database(tmp_path):
    _favicon_db(tmp_path / "Favicons")
    assert apps.favicons(str(tmp_path / "Favicons"), ["https://github.com/", "https://none.example"]) == \
        {"https://github.com/": b"PNG32"}
    assert apps.favicons(str(tmp_path / "missing"), ["https://github.com/"]) == {}


def test_icons_by_id_only(tmp_path):
    (tmp_path / "icons").mkdir()
    (tmp_path / "icons" / "aaaa.png").write_bytes(b"\x89PNGchrome")
    _favicon_db(tmp_path / "Favicons")
    bm = tmp_path / "Bookmarks"
    bm.write_text(json.dumps({"roots": {"bookmark_bar": {"children": [{"type": "url", "name": "GH", "url": "https://github.com/"}]}}}))
    a = make(icon_dir=str(tmp_path / "icons"), bookmark_file=str(bm), favicon_file=str(tmp_path / "Favicons"))
    v = a.view()
    assert a.icon(v["pinned"][0]["id"]) == b"\x89PNGchrome"
    assert a.icon(v["pinned"][1]["id"]) is None                              # no icon extracted for Writer
    assert [f["name"] for f in v["favourites"]] == ["GH"] and v["favourites"][0]["icon"] is True
    assert a.icon(v["favourites"][0]["id"]) == b"PNG32"
    assert a.icon("app:../../etc") is None and a.icon("x") is None


TRAY = json.dumps([
    {"group": "tray", "name": "Voice - Active", "exe": "C:\\py\\python.exe", "promoted": True, "icon": "cccc", "key": "1"},
    {"group": "tray", "name": "", "exe": "C:\\Steam\\steam.exe", "promoted": True, "icon": "", "key": "2"},
    {"group": "tray", "name": "Old thing", "exe": "C:\\x\\gone.exe", "promoted": True, "icon": "", "key": "3"},
    {"group": "proc", "exe": "C:\\py\\python.exe"},
    {"group": "proc", "exe": "C:\\Steam\\steam.exe"},
])


def tray_app(raw, calls=None):
    return apps.Apps(lister=lambda: apps.parse(json.dumps(raw)), tray_script="C:\\aos\\tray-click.ps1",
                     runner=lambda argv: (calls.append(argv) if calls is not None else None) or True)


def test_tray_shows_running_promoted_icons_and_clicks_them_through_the_real_tray():
    calls = []
    a = apps.Apps(lister=lambda: apps.parse(TRAY), runner=lambda argv: calls.append(argv) or True, tray_script="C:\\aos\\tray-click.ps1")
    v = a.view()
    assert [(t["name"], t["icon"]) for t in v["tray"]] == [("Voice - Active", True), ("steam", False)]
    assert all("exe" not in t for t in v["tray"]) and all(t["id"].startswith("tray:") for t in v["tray"])
    assert a.launch(v["tray"][0]["id"]) is True
    assert calls[-1] == ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "C:\\aos\\tray-click.ps1",
                         "-Tip", "Voice - Active", "-Exe", "C:\\py\\python.exe"]


def test_one_tray_icon_per_program_the_one_with_a_snapshot(tmp_path):
    # Windows keeps one entry per (program, first tooltip): the voice assistant's overlay registered twice, WhatsApp once per
    # version folder.
    raw = [{"group": "tray", "name": "Voice - Active", "exe": "C:\\W\\powershell.exe", "promoted": True, "icon": "", "key": "1"},
           {"group": "tray", "name": "Voice - Idle", "exe": "C:\\W\\powershell.exe", "promoted": True, "icon": "e1e1", "key": "2"},
           {"group": "tray", "name": "", "exe": "C:\\PF\\WindowsApps\\WhatsApp_2.2640.100.0_x64__cv1\\WhatsApp.Root.exe", "promoted": True, "icon": "aa01", "key": "3"},
           {"group": "tray", "name": "", "exe": "C:\\PF\\WindowsApps\\WhatsApp_2.2644.101.0_x64__cv1\\WhatsApp.Root.exe", "promoted": True, "icon": "aa02", "key": "4"},
           {"group": "proc", "exe": "C:\\W\\powershell.exe"},
           {"group": "proc", "exe": "C:\\PF\\WindowsApps\\WhatsApp_2.2645.100.0_x64__cv1\\WhatsApp.Root.exe"}]
    (tmp_path / "e1e1.png").write_bytes(b"\x89PNGvoice")
    calls = []
    a = tray_app(raw, calls)
    a.icon_dir = str(tmp_path)
    v = a.view()
    assert [(t["name"], t["icon"], t["program"]) for t in v["tray"]] == [("Voice - Idle", True, "powershell"), ("WhatsApp.Root", True, "whatsapp.root")]
    assert a.icon(v["tray"][0]["id"]) == b"\x89PNGvoice"   # the kept id is the snapshot entry's own
    a.launch(v["tray"][1]["id"])   # the program is started from where it runs now, not from an old version folder
    assert calls[-1][-1] == "C:\\PF\\WindowsApps\\WhatsApp_2.2645.100.0_x64__cv1\\WhatsApp.Root.exe"


def test_a_tray_entry_runs_only_when_its_own_path_runs():
    # The stale second voice-assistant icon: python.exe of ANOTHER program (ComfyUI) ran, so a file-name match kept it on the bar.
    raw = [{"group": "tray", "name": "Voice: voice unloaded", "exe": "C:\\Python311\\python.exe", "promoted": True, "icon": "e2e2", "key": "1"},
           {"group": "tray", "name": "Voice - Active", "exe": "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", "promoted": True, "icon": "e1e1", "key": "2"},
           {"group": "tray", "name": "VLC", "exe": "{6D809377-6AF0-444B-8957-A3773F02200E}\\VideoLAN\\VLC\\vlc.exe", "promoted": True, "icon": "", "key": "3"},
           {"group": "proc", "exe": "C:\\Users\\M\\ComfyUI\\venv\\Scripts\\python.exe"},
           {"group": "proc", "exe": "C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"},
           {"group": "proc", "exe": "D:\\Apps\\VLC\\vlc.exe"}]   # a known-folder path Windows could not resolve: by file name
    assert [t["name"] for t in tray_app(raw).view()["tray"]] == ["Voice - Active", "VLC"]


def test_promoted_icons_on_the_bar_the_others_in_the_overflow_like_windows_11():
    raw = [{"group": "tray", "name": "Steam", "exe": "C:\\Steam\\steam.exe", "promoted": True, "icon": "5555", "key": "1"},
           {"group": "tray", "name": "", "exe": "C:\\T\\Telegram.exe", "promoted": False, "icon": "7777", "key": "2"},
           {"group": "tray", "name": "OneDrive", "exe": "C:\\O\\OneDrive.exe", "promoted": False, "icon": "", "key": "3"},   # not running
           {"group": "tray", "name": "VLC Media Player", "exe": "C:\\V\\vlc.exe", "promoted": True, "icon": "", "key": "4"},
           {"group": "tray", "name": "VLC media player", "exe": "C:\\V\\vlc.exe", "promoted": False, "icon": "6666", "key": "5"},
           {"group": "proc", "exe": "C:\\Steam\\steam.exe"}, {"group": "proc", "exe": "C:\\T\\Telegram.exe"}, {"group": "proc", "exe": "C:\\V\\vlc.exe"}]
    calls = []
    a = tray_app(raw, calls)
    v = a.view()
    assert [t["name"] for t in v["tray"]] == ["Steam", "VLC Media Player"]   # promoted wins for a program with both
    assert [(t["name"], t["icon"]) for t in v["overflow"]] == [("Telegram", True)]
    assert all("exe" not in t for t in v["overflow"]) and v["overflow"][0]["id"].startswith("tray:")
    assert a.launch(v["overflow"][0]["id"]) is True and calls[-1][-4:] == ["-Tip", "", "-Exe", "C:\\T\\Telegram.exe"]


def test_explorers_own_tray_icons_are_left_to_the_system_entries():
    # Windows' USB eject, Bluetooth and print-queue icons all belong to explorer.exe, which always runs: which of them
    # shows cannot be read, and one of them used to hide the others. Bluetooth is a system entry instead.
    raw = [{"group": "tray", "name": "", "exe": "C:\\Windows\\explorer.exe", "promoted": True, "icon": "b1", "key": "1"},
           {"group": "tray", "name": "", "exe": "C:\\Windows\\explorer.exe", "promoted": True, "icon": "b2", "key": "2"},
           {"group": "proc", "exe": "C:\\Windows\\Explorer.EXE"}]
    v = tray_app(raw).view()
    assert v["tray"] == [] and v["overflow"] == [] and "bluetooth" in [s["kind"] for s in v["system"]]


def test_system_icons_network_volume_bluetooth_open_quick_settings_and_settings_pages():
    raw = [{"group": "net", "name": "Home-5G"}]
    calls = []
    a = tray_app(raw, calls)
    v = a.view()
    assert [(s["id"], s["kind"]) for s in v["system"]] == [("sys:network", "network"), ("sys:volume", "volume"), ("sys:bluetooth", "bluetooth")]
    assert [s["name"] for s in v["system"]] == ["Network: Home-5G", "Volume", "Bluetooth"]
    assert [s["settings"] for s in v["system"]] == ["sys:network:settings", "sys:volume:settings", "sys:bluetooth:settings"]
    ps = lambda uri: ["powershell.exe", "-NoProfile", "-Command", f"Start-Process '{uri}'"]  # noqa: E731
    for ident, uri in [("sys:network", "ms-actioncenter:controlcenter/"), ("sys:volume", "ms-actioncenter:controlcenter/"),
                       ("sys:bluetooth", "ms-actioncenter:controlcenter/"), ("sys:network:settings", "ms-settings:network-status"),
                       ("sys:volume:settings", "ms-settings:sound"), ("sys:bluetooth:settings", "ms-settings:bluetooth")]:
        assert a.launch(ident) is True and calls[-1] == ps(uri)
    assert a.launch("sys:printer") is False and a.launch("sys:volume:evil") is False and a.launch("sys:") is False
    assert len(calls) == 6


def test_network_tooltip_without_a_profile_or_with_the_generic_one_is_just_network():
    assert tray_app([]).view()["system"][0]["name"] == "Network"
    assert tray_app([{"group": "net", "name": "Network"}]).view()["system"][0]["name"] == "Network"


def test_a_windows_1252_byte_in_the_powershell_output_does_not_break_the_list(monkeypatch):
    """2026-12-03: one non-UTF-8 byte (0xe1, 'á' in Windows-1252) in apps.ps1's output raised UnicodeDecodeError and took
    the whole taskbar mirror down (/api/apps failed). The list is decoded as UTF-8, each line that is not falls back to
    Windows-1252."""
    out = ('[{"group": "pinned", "name": "Gr\u00e1fico", "lnk": "C:\\\\P\\\\G.lnk", "target": "", "folder": "", "icon": ""},\r\n'
           ' {"group": "pinned", "name": "Caf\u00e9 \u2615", "lnk": "C:\\\\P\\\\C.lnk", "target": "", "folder": "", "icon": ""}]\r\n')
    lines = out.split("\n")
    raw = lines[0].encode("cp1252") + b"\n" + "\n".join(lines[1:]).encode("utf-8")

    class R:
        def __init__(self, stdout): self.stdout = stdout
    monkeypatch.setattr(apps.subprocess, "run", lambda argv, **kw: R(b"C:\\x\\apps.ps1\n" if argv[0] == "wslpath" else raw))
    names = [a["name"] for a in apps._powershell_list()]
    print("names:", names)
    assert names == ["Gr\u00e1fico", "Caf\u00e9 \u2615"]
