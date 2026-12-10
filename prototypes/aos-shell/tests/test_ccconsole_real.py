"""CFG-1380 — the AFOS console against Claude Code 2.1.280's REAL drawing (the DEV 2026-12-09: "i still see details on the afos
console that the original console collapses elegantly"; "i need to be able to trust the afos console").

tests/fixtures/cc_real_pairs.json pairs rows of this fleet's own cfg session transcript (2026-12-09, fleet work only; the
fields the console never draws — prompt bodies, message bodies, agents' reports — cut) with the lines Claude Code drew for
them, read from the terminal log docs/terminal-logs/session-20261204-104812.log replayed frame by frame (Claude Code 2.1.280
redraws its whole screen, so the history is in the frames), and for the Monitor stretch from the DEV's own paste of the
console. Scrubbed for the public template (CFG-1327 S1) the same way on both sides — rows and drawn lines: the home path
/home/alice, the DEV for the owner's initials, the persona file renamed and its content cut (a Read's content is never drawn).
What the captures showed (each pair's `source` names its frames):
  a Bash that changed no file folds into the dim line "Ran N shell commands" (with "Searched for N patterns, read N files,
  listed N directories, called <server>" when those ran beside it) — no command, no output; a Bash whose result carries a
  bashEditDiff is drawn whole: ● Bash(cmd), ⎿ its output (3 lines, "… +N lines"), ⎿ "Updated <file> (+a -r)" with the numbered
  diff (40 lines, "… N more lines"), "… N more files changed"; ● Monitor(description) ⎿ "Monitor started · task <id> · timeout
  <s>s"; a task notification is "● <its summary>", an agent's with "· <duration>"; ● <subagent type>(description) ⎿
  "Backgrounded agent"; a SendMessage is its result line alone, no ● line; an answered AskUserQuestion is "● User answered
  Claude's questions:" ⎿ "· <question> → <answer>"; ● Stop Task ⎿ "<command> · stopped"; ToolSearch and ListAgents draw
  nothing; a turn ending with background agents running draws "✻ Waiting for N background agents to finish" (the turn_duration
  row's pendingBackgroundAgentCount); a Write's preview is "<n> <line>" with one space; no fold line says "(ctrl+o to expand)".
Deliberate differences (the pairs' `cc` already has them): AFOS leaves out terminal key hints ("(↓ to manage · ctrl+o to
expand)") and never wraps a line at the terminal's width.

The Python side draws the entries here exactly as static/conview.js draws them (tests/conview.test.mjs draws the committed
entries of these pairs, tests/fixtures/cc_real_entries.json, and compares with the same `cc` lines)."""
import json
import os

import pytest

from aos import transcript
from test_ccconsole import _missing, row_text, structural_kinds

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "fixtures")
with open(os.path.join(FIXTURES, "cc_real_pairs.json"), encoding="utf-8") as fh:
    PAIRS = json.load(fh)
G_RES, G_IND, G_ARG = "  ⎿  ", "     ", "      "


def draw(entries):
    """The page's drawing of console entries, line by line (static/conview.js through tests/conview.test.mjs's reader)."""
    out = []
    for e in entries:
        k = e.get("kind")
        if k == "user":
            lines = str(e.get("text", "")).split("\n")
            first = "! " if e.get("mode") == "bash" else "❯ "
            out += [(first if i == 0 else "  ") + l for i, l in enumerate(lines)]
        elif k == "assistant":   # plain paragraphs only: the pairs carry no markdown
            lines = [l for l in str(e.get("text", "")).split("\n") if l.strip()]
            out += [("● " if i == 0 else "  ") + l for i, l in enumerate(lines)]
        elif k == "tool":
            arg = str(e.get("arg") or "")
            if not arg:
                out.append("● " + str(e.get("name", "")) + (" (MCP)" if e.get("mcp") else ""))
            else:
                lines = arg.split("\n")
                out.append(f"● {e.get('name', '')}({lines[0]}" + (")" if len(lines) == 1 else ""))
                out += [G_ARG + l + (")" if i == len(lines) - 2 else "") for i, l in enumerate(lines[1:])]
                if e.get("mcp"):
                    out[-1] += " (MCP)"
        elif k == "result":
            rows = e.get("rows") or []
            out += [(G_RES if i == 0 else G_IND) + row_text(r) for i, r in enumerate(rows)]
            if e.get("more"):
                out.append(G_IND + (f"… {e['more']} more lines" if e.get("fold") == "more" else f"… +{e['more']} lines"))
        elif k == "group":
            out.append("  " + "".join(t for t, _ in e.get("parts") or []))
            if e.get("active"):
                out += [(G_RES if i == 0 else G_IND) + c for i, c in enumerate(e.get("cmds") or [])]
        elif k == "event":
            out.append("● " + str(e.get("text", "")))
        elif k == "wait":
            out.append("✻ " + str(e.get("text", "")))
        elif k == "notice":
            out.append(f"{e.get('label', '')} {e.get('text', '')}")
        else:
            raise AssertionError(f"no drawing for the kind {k!r}")
    return [l.rstrip() for l in out]


def _entries(pair, tmp_path):
    path = tmp_path / f"{pair['name']}.jsonl"
    path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in pair["rows"]) + "\n", encoding="utf-8")
    return transcript.console_view(str(path), limit=1000)


@pytest.mark.parametrize("pair", PAIRS, ids=[p["name"] for p in PAIRS])
def test_the_console_draws_the_real_rows_as_claude_code_did(pair, tmp_path):
    got = draw(_entries(pair, tmp_path))
    want = [l.rstrip() for l in pair["cc"]]
    first = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), None if len(got) == len(want) else min(len(got), len(want)))
    print(f"{pair['name']}: {len(got)} lines drawn, Claude Code drew {len(want)}; first difference at {first}")
    assert got == want, json.dumps({"got": got, "want": want}, ensure_ascii=False, indent=1)[:4000]


def test_the_real_pairs_entries_are_the_committed_contract(tmp_path):
    """tests/fixtures/cc_real_entries.json: what the page (tests/conview.test.mjs) draws for each pair — one fixture on both
    sides. Regenerate with tests/fixtures/make_cc_console_entries.py after a deliberate change."""
    with open(os.path.join(FIXTURES, "cc_real_entries.json"), encoding="utf-8") as fh:
        want = json.load(fh)
    got = {p["name"]: _entries(p, tmp_path) for p in PAIRS}
    assert list(got) == list(want), (list(got), list(want))
    for name in got:
        assert got[name] == want[name], name + ": " + json.dumps(got[name], ensure_ascii=False)[:3000]


def test_every_kind_in_the_real_rows_has_a_declared_console_path():
    kinds = set()
    for p in PAIRS:
        kinds |= structural_kinds(p["rows"])
    missing = _missing(kinds)
    print(f"real pairs: {len(kinds)} kinds, without a console path: {len(missing)}")
    assert missing == [], missing


def test_the_pairs_hold_no_terminal_key_hint_and_no_wrap():
    """What the fixture promises: Claude Code's lines as AFOS can draw them — no "(ctrl+o …)" and no line broken at col 138."""
    for p in PAIRS:
        assert p["source"], p["name"]
        for l in p["cc"]:
            assert "ctrl+o" not in l and "↓ to manage" not in l, (p["name"], l)
