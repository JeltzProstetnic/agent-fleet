"""CFG-1378 (the DEV: "some code excerpts that the original console shows diff colored are shown black and white in the afos
console"): aos/ansi.py turns terminal output into styled runs — the SGR colours kept (16, 256, truecolour, bold, dim, italic,
underline, reset), every other escape gone, nothing raw left. The inputs are real captures (tests/ccfixture.py)."""
import ccfixture
from aos import ansi

ESC = "\x1b"


def _flat(lines):
    return [s for l in lines for s, _ in l]


def test_pytest_failure_keeps_its_red_and_green():
    lines = ansi.parse(ccfixture.PYTEST)
    assert lines[0] == [["F", {"fg": 1}], [".", {"fg": 2}], [" " * 71 + "[100%]", {"fg": 1}]]
    assert len(lines[2]) == 1 and " test_zero " in lines[2][0][0] and lines[2][0][1] == {"fg": 1, "b": 1}, lines[2]
    assert lines[4] == [["    ", None], ["def", {"fg": 12}], [" ", None], ["test_zero", {"fg": 10}], ["():", None]]
    assert lines[11] == [["FAILED", {"fg": 1}], [" tests/test_guard.py::", None], ["test_zero", {"b": 1}], [" - assert False", None]]
    assert lines[12] == [["1 failed", {"fg": 1, "b": 1}], [", ", None], ["1 passed", {"fg": 2}], [" in 0.03s", {"fg": 1}]]
    assert lines[-1] == [], "the output's final newline leaves one empty line (callers trim it)"
    assert not [s for s in _flat(lines) if ESC in s]


def test_git_diff_and_ls_colours():
    g = ansi.parse(ccfixture.GITDIFF)
    assert g[4] == [["@@ -1,2 +1,2 @@", {"fg": 6}]] and g[5] == [[" def ok(n):", None]]
    assert g[6] == [["-    return n > 0", {"fg": 1}]] and g[7] == [["+    return n >= 0", {"fg": 2}]], "runs of one style merge"
    ls = ansi.parse(ccfixture.LS)
    assert ls[0] == [["__pycache__", {"b": 1, "fg": 4}], ["/", None]] and ls[1] == [["test_guard.py", {"b": 1, "fg": 2}], ["*", None]]


def test_256_truecolour_attributes_and_every_other_escape():
    lines = ansi.parse(ccfixture.EXOTIC)
    assert lines[0] == [["SHOWN-orange256", {"fg": "#ff8700"}], [" ", None], ["SHOWN-claude", {"fg": "#d77757"}], ["  SHOWN-link", None]], lines[0]
    assert lines[1] == [["SHOWN-dim", {"d": 1}], [" ", None], ["SHOWN-italic", {"i": 1}], [" ", None], ["SHOWN-under", {"u": 1}], [" ", None],
                        ["SHOWN-bg", {"bg": "#005f00"}]], lines[1]
    assert lines[2] == [["100% SHOWN-done", None]], "a carriage return: what was drawn last on the line"
    assert not [s for s in _flat(lines) if ESC in s or "HIDDEN-TITLE" in s or "\x07" in s]


def test_colour_index_mapping_and_resets():
    assert ansi.colour256(9) == 9 and ansi.colour256(16) == "#000000" and ansi.colour256(231) == "#ffffff" and ansi.colour256(244) == "#808080"
    assert ansi.parse("\x1b[1;31mA\x1b[22mB\x1b[39mC\x1b[0m") == [[["A", {"b": 1, "fg": 1}], ["B", {"fg": 1}], ["C", None]]]
    assert ansi.parse("\x1b[38;2;1;2;3;48;5;196mX") == [[["X", {"fg": "#010203", "bg": "#ff0000"}]]]
    assert ansi.parse("\x1b[9mgone\x1b[29m \x1b[7minv\x1b[27m") == [[["gone", {"s": 1}], [" ", None], ["inv", {"inv": 1}]]]
    assert ansi.parse("a\x1b[31m\nb") == [[["a", None]], [["b", {"fg": 1}]]], "a colour carries over a line break"
    assert ansi.plain("\x1b[31mred\x1b[0m \x1b]8;;http://x\x07link\x1b]8;;\x07\x08") == "red link"
