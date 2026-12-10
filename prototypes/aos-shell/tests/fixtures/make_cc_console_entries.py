"""CFG-1380: rewrites tests/fixtures/cc_console_entries.json — transcript.console_view of tests/ccfixture.py's transcript, the
contract static/conview.js renders into tests/fixtures/cc_console_golden.txt — and tests/fixtures/cc_real_entries.json, the
same for every pair of tests/fixtures/cc_real_pairs.json (real rows → the lines Claude Code drew, read from a terminal log).
Run it after a deliberate change to the console's entries, then check the diff by hand against the golden drawing (which is
written by hand, never generated) and against the pairs' `cc` lines (captured, never generated):
    /usr/bin/python3 prototypes/aos-shell/tests/fixtures/make_cc_console_entries.py"""
import json
import os
import pathlib
import sys
import tempfile

TESTS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path[:0] = [os.path.dirname(TESTS), TESTS]
import ccfixture  # noqa: E402
from aos import transcript  # noqa: E402


def _dump(path, data):
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=1)
        fh.write("\n")


if __name__ == "__main__":
    tmp = pathlib.Path(tempfile.mkdtemp())
    entries = transcript.console_view(str(ccfixture.write(tmp / "t.jsonl")), limit=1000)
    out = os.path.join(TESTS, "fixtures", "cc_console_entries.json")
    _dump(out, entries)
    print(out, len(entries), "entries")
    with open(os.path.join(TESTS, "fixtures", "cc_real_pairs.json"), encoding="utf-8") as fh:
        pairs = json.load(fh)
    real = {}
    for p in pairs:
        path = tmp / f"{p['name']}.jsonl"
        path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in p["rows"]) + "\n", encoding="utf-8")
        real[p["name"]] = transcript.console_view(str(path), limit=1000)
    out = os.path.join(TESTS, "fixtures", "cc_real_entries.json")
    _dump(out, real)
    print(out, len(real), "pairs,", sum(len(v) for v in real.values()), "entries")
