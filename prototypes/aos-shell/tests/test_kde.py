import sqlite3

from aos import kde

DOLPHIN = """[Desktop Entry]
Type=Application
Name=Dolphin
Name[de]=Dolphin-Dateiverwaltung
GenericName=File Manager
Exec=dolphin %u
Icon=system-file-manager
Categories=Qt;KDE;System;FileManager;
"""
HIDDEN = "[Desktop Entry]\nType=Application\nName=Helper\nExec=helper\nNoDisplay=true\n"
LINK = "[Desktop Entry]\nType=Link\nName=Web\nURL=https://x\n"
APPLETSRC = """[Containments][2][Applets][5]
plugin=org.kde.plasma.icontasks

[Containments][2][Applets][5][Configuration][General]
launchers=applications:org.kde.dolphin.desktop,applications:firefox.desktop,file:///home/u/.local/share/applications/mine.desktop
"""


def _apps(tmp_path):
    sysd, user = tmp_path / "usr" / "applications", tmp_path / "home" / "applications"
    sysd.mkdir(parents=True)
    user.mkdir(parents=True)
    (sysd / "org.kde.dolphin.desktop").write_text(DOLPHIN)
    (sysd / "firefox.desktop").write_text("[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox %u\nIcon=firefox\n")
    (sysd / "helper.desktop").write_text(HIDDEN)
    (sysd / "web.desktop").write_text(LINK)
    (user / "firefox.desktop").write_text("[Desktop Entry]\nType=Application\nName=Firefox (mine)\nExec=firefox -P me %U\nIcon=firefox\n")
    return [str(user), str(sysd)]


def test_desktop_entry_parse_strips_field_codes():
    e = kde.parse_desktop(DOLPHIN)
    assert (e["name"], e["exec"], e["icon"]) == ("Dolphin", "dolphin", "system-file-manager")
    assert kde.parse_desktop(HIDDEN) is None and kde.parse_desktop(LINK) is None and kde.parse_desktop("junk") is None


def test_start_menu_user_entries_override_system_ones(tmp_path):
    apps = kde.desktop_entries(_apps(tmp_path))
    assert sorted(a["name"] for a in apps.values()) == ["Dolphin", "Firefox (mine)"]
    assert apps["firefox.desktop"]["path"].endswith("home/applications/firefox.desktop")


def test_pinned_launchers_from_the_plasma_task_manager():
    assert kde.pinned_launchers(APPLETSRC) == ["org.kde.dolphin.desktop", "firefox.desktop",
                                               "/home/u/.local/share/applications/mine.desktop"]
    assert kde.pinned_launchers("") == []


def test_icon_names_resolve_in_the_theme_dirs(tmp_path):
    (tmp_path / "breeze" / "apps" / "48").mkdir(parents=True)
    (tmp_path / "breeze" / "apps" / "48" / "system-file-manager.svg").write_text("<svg/>")
    (tmp_path / "hicolor" / "48x48" / "apps").mkdir(parents=True)
    (tmp_path / "hicolor" / "48x48" / "apps" / "firefox.png").write_bytes(b"\x89PNG")
    roots = [str(tmp_path / "breeze"), str(tmp_path / "hicolor")]
    assert kde.find_icon("system-file-manager", roots).endswith("system-file-manager.svg")
    assert kde.find_icon("firefox", roots).endswith("firefox.png")
    assert kde.find_icon("nope", roots) is None and kde.find_icon("../../etc/x", roots) is None


def test_kde_apps_view_launch_and_icons_by_id_only(tmp_path):
    calls = []
    (tmp_path / "icons" / "apps" / "48").mkdir(parents=True)
    (tmp_path / "icons" / "apps" / "48" / "firefox.png").write_bytes(b"\x89PNGff")
    a = kde.KdeApps(app_dirs=_apps(tmp_path), appletsrc_text=APPLETSRC, icon_roots=[str(tmp_path / "icons")],
                    runner=lambda argv: calls.append(argv) or True, running=lambda: {"firefox"})
    v = a.view()
    assert [(x["name"], x["running"]) for x in v["pinned"]] == [("Dolphin", False), ("Firefox (mine)", True)]
    assert [x["name"] for x in v["start"]] == ["Dolphin", "Firefox (mine)"]
    assert all("path" not in x and "exec" not in x for g in v.values() for x in g)
    assert a.launch(v["pinned"][1]["id"]) is True and calls[-1][0] == "kioclient" and calls[-1][-1].endswith("firefox.desktop")
    assert a.launch("app:000000000000") is False
    assert a.kind(v["pinned"][1]["id"]) is None and a.kind("app:000000000000") is None, "Plasma docks no launch (CFG-1469): every app starts as before"
    assert a.icon(v["pinned"][1]["id"]) == b"\x89PNGff" and a.icon(v["pinned"][0]["id"]) is None


def _activity_db(path):
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE ResourceScoreCache (usedActivity TEXT, initiatingAgent TEXT, targettedResource TEXT, "
               "scoreType INTEGER, cachedScore REAL, firstUpdate INTEGER, lastUpdate INTEGER)")
    db.executemany("INSERT INTO ResourceScoreCache VALUES ('a', ?, ?, 0, 1.0, 0, ?)", [
        ("org.kde.okular", "/home/u/Downloads/bill.pdf", 1796200000),
        ("org.libreoffice.writer", "file:///home/u/Books/Emergenz.odt", 1796300000),
        ("org.kde.dolphin", "/home/u/Downloads", 1796250000),
        ("org.kde.okular", "/tmp/cc-open/README.md", 1796310000),
        ("org.kde.okular", "applications:org.kde.dolphin.desktop", 1796320000),
        ("org.kde.okular", "/home/u/Downloads/bill.pdf", 1796100000)])
    db.commit()
    db.close()


def test_recent_files_from_kdes_activity_database_newest_first_agent_work_out(tmp_path):
    _activity_db(tmp_path / "database")
    (tmp_path / "Downloads").mkdir()
    calls = []
    r = kde.KdeRecent(db=str(tmp_path / "database"), runner=lambda argv: calls.append(argv) or True, agent_dirs=("/tmp/cc-",),
                      exists=lambda p: True, is_dir=lambda p: p.endswith("Downloads"))
    items = r.list()
    assert [(i["name"], i["kind"]) for i in items] == [("Emergenz.odt", "document"), ("Downloads", "folder"), ("bill.pdf", "pdf")]
    assert items[0]["target"] == "/home/u/Books/Emergenz.odt" and items[0]["when"].startswith("20")
    assert r.open(items[0]["id"]) is True and calls[-1] == ["xdg-open", "/home/u/Books/Emergenz.odt"]
    assert r.open("doc:000000000000") is False


def test_xdg_user_dirs_become_quick_access(tmp_path):
    (tmp_path / "Downloads").mkdir()
    (tmp_path / "Musik").mkdir()
    text = 'XDG_DOWNLOAD_DIR="$HOME/Downloads"\nXDG_MUSIC_DIR="$HOME/Musik"\nXDG_VIDEOS_DIR="$HOME/Videos"\n# comment\n'
    roots = kde.quick_access(text, home=str(tmp_path))
    assert ("Quick access", "Downloads", str(tmp_path / "Downloads")) in roots
    assert ("Quick access", "Music", str(tmp_path / "Musik")) in roots


def test_tray_items_from_the_status_notifier_watcher():
    out = ":1.52/StatusNotifierItem\norg.kde.StatusNotifierItem-1234-1/StatusNotifierItem\n"
    assert kde.tray_items(out) == [(":1.52", "/StatusNotifierItem"), ("org.kde.StatusNotifierItem-1234-1", "/StatusNotifierItem")]
    assert kde.tray_items("") == []


def test_the_tree_opens_through_the_platform_opener(tmp_path):
    from aos import tree
    (tmp_path / "d").mkdir()
    (tmp_path / "d" / "a.pdf").write_text("x")
    calls = []
    t = tree.Tree([("Home", "Home", str(tmp_path / "d"))], opener=kde.open_with_xdg(lambda argv: calls.append(argv) or True))
    f = t.children(t.roots()[0]["id"])["files"][0]
    assert t.open(f["id"]) is True and calls[-1] == ["xdg-open", str(tmp_path / "d" / "a.pdf")]


def test_platform_detection():
    import server
    assert server.detect_platform({"AOS_PLATFORM": "kde"}, lambda c: "/x") == "kde"
    assert server.detect_platform({}, lambda c: "/mnt/c/Windows/powershell.exe" if c == "powershell.exe" else None) == "windows"
    assert server.detect_platform({"XDG_CURRENT_DESKTOP": "KDE"}, lambda c: None) == "kde"
    assert server.detect_platform({"XDG_CURRENT_DESKTOP": "GNOME"}, lambda c: None) == "linux"


def test_kde_platform_parts_are_the_kde_adapters():
    import server
    from aos import tree
    rec, apps_, tr = server.platform_parts("kde")
    assert isinstance(rec, kde.KdeRecent) and isinstance(apps_, kde.KdeApps) and isinstance(tr, tree.Tree)


def test_kde_tray_from_status_notifier_items_and_activate_on_click(tmp_path):
    calls = []
    answers = {"RegisteredStatusNotifierItems": ":1.52/StatusNotifierItem\norg.kde.StatusNotifierItem-9-1/StatusNotifierItem\n",
               ":1.52 Title": "Steam", ":1.52 IconName": "steam", "org.kde.StatusNotifierItem-9-1 Title": "KDE Connect",
               "org.kde.StatusNotifierItem-9-1 IconName": "kdeconnect"}

    def query(args):
        if args[-1] == "org.kde.StatusNotifierWatcher.RegisteredStatusNotifierItems":
            return answers["RegisteredStatusNotifierItems"]
        return answers.get(f"{args[0]} {args[-1]}", "")
    a = kde.KdeApps(app_dirs=[str(tmp_path)], appletsrc_text="", icon_roots=[str(tmp_path)],
                    runner=lambda argv: calls.append(argv) or True, running=lambda: set(), query=query)
    v = a.view()
    assert [t["name"] for t in v["tray"]] == ["Steam", "KDE Connect"]
    assert a.launch(v["tray"][1]["id"]) is True
    assert calls[-1] == ["qdbus6", "org.kde.StatusNotifierItem-9-1", "/StatusNotifierItem", "org.kde.StatusNotifierItem.Activate", "0", "0"]


def test_kde_system_icons_network_volume_bluetooth_open_their_settings_modules(tmp_path):
    calls = []
    a = kde.KdeApps(app_dirs=[str(tmp_path)], appletsrc_text="", icon_roots=[str(tmp_path)],
                    runner=lambda argv: calls.append(argv) or True, running=lambda: set(), query=lambda args: "")
    v = a.view()
    assert v["overflow"] == []
    assert [(s["id"], s["kind"], s["name"]) for s in v["system"]] == [
        ("sys:network", "network", "Network"), ("sys:volume", "volume", "Volume"), ("sys:bluetooth", "bluetooth", "Bluetooth")]
    for ident, kcm in [("sys:network", "kcm_networkmanagement"), ("sys:volume", "kcm_pulseaudio"), ("sys:bluetooth", "kcm_bluetooth"),
                       ("sys:network:settings", "kcm_networkmanagement"), ("sys:volume:settings", "kcm_pulseaudio"),
                       ("sys:bluetooth:settings", "kcm_bluetooth")]:
        assert a.launch(ident) is True and calls[-1] == ["kcmshell6", kcm]
    assert a.launch("sys:printer") is False and a.launch("sys:volume:evil") is False and len(calls) == 6
