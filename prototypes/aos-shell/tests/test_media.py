from aos import media


def test_media_keys_per_platform():
    assert media.command("play", "windows")[-1] == "(New-Object -ComObject WScript.Shell).SendKeys([char]179)"
    assert media.command("next", "windows")[-1].endswith("[char]176)") and media.command("prev", "windows")[-1].endswith("[char]177)")
    assert media.command("play", "kde") == ["playerctl", "play-pause"]
    assert media.command("next", "linux") == ["playerctl", "next"] and media.command("prev", "kde") == ["playerctl", "previous"]
    assert media.command("format-c", "windows") is None and media.command("play", "amiga") is None


def test_send_runs_only_known_ops():
    calls = []
    m = media.Media("kde", runner=lambda argv: calls.append(argv) or True)
    assert m.send("play") is True and calls == [["playerctl", "play-pause"]]
    assert m.send("rm -rf") is False and len(calls) == 1
