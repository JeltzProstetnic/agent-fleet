"""CFG-1495 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The owner 2026-12-13: every layout resize
handle needs a (+) that adds a row or a column in place, and the "+ empty" in the layout map is useless.
Measured by tests/sepsplus.check.mjs on the Columns desk and on the mosaic: under Ctrl a (+) sits on every
gap between two columns and between two stacked widgets; a click puts a new empty widget right there — a column of its own
between the columns, a row between the widgets; the Ctrl map has no "+ empty". Screenshots land where the caller says
(CFG1495_SHOTS, default the repository's gitignored tmp/)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.path.abspath(os.environ.get("CFG1495_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp"))


def kids(snap, col):
    return next((c["kids"] for c in snap["desk"] if c["id"] == col), None)


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_a_plus_on_every_handle_adds_a_column_or_a_row_in_place_and_the_map_has_no_plus_empty(desk, layout):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "sepsplus.check.mjs"), desk["base"], layout, SHOTS], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:12000])
    assert out["errors"] == [], out["errors"]
    assert "fatal" not in out, (out.get("fatal"), out.get("toast"))
    cols0 = out["before"]["desk"]
    assert len(cols0) >= 3, cols0
    # 1. under Ctrl: one (+) per gap between neighbouring columns, one per gap between two stacked widgets; no "+ empty" in the map
    o = out["ctrl1"]
    assert o["ctrl"] and not o["snapAdd"] and "+ empty" not in o["snapText"], (o["snapAdd"], o["snapText"][:200])
    col_plus = [p for p in o["plus"] if p["kind"] == "col"]
    rows0 = {}   # the columns per desk row, in the order he sees them (the mosaic may pack two rows)
    for c in cols0:
        rows0.setdefault(c["row"], []).append(c)
    want_cols = [c["id"] for r in rows0.values() for c in r[1:]]
    assert [p["before"] for p in col_plus] == want_cols, (col_plus, cols0)
    for p in col_plus:   # centred on the gap before that column
        right = next(x for x in cols0 if x["id"] == p["before"])
        assert abs(p["x"] - right["x"]) <= 14, (p, right)
    row_plus = [p for p in o["plus"] if p["kind"] == "row"]
    if layout == "columns":
        want_rows = [(c["id"], k) for c in cols0 if "chat" not in c["kids"] for k in c["kids"][1:]]
    else:   # a mosaic row may be a side-by-side pair: one gap below it, named by its first widget
        want_rows = [(c["id"], r[0]) for c in out["before"]["stored"]["mosaicCols"] if "chat" not in [k for r in c["rows"] for k in r] for r in c["rows"][1:]]
    assert sorted((p["col"], p["before"]) for p in row_plus) == sorted(want_rows), (row_plus, want_rows)
    assert all(p["text"] == "+" and p["w"] >= 16 and p["h"] >= 16 for p in o["plus"]), o["plus"]
    assert all("column" in p["title"] for p in col_plus) and all("row" in p["title"] for p in row_plus), o["plus"]
    if layout == "columns":
        assert len(o["seps"]) >= len(col_plus) + len(row_plus), "a (+) on every handle"
    # 2. the (+) between the first two columns: a new column between them with one empty widget; the others as they were
    assert out["pick2"] and out["pick2"]["kind"] == "col", out["pick2"]
    a2 = out["after2"]
    ids0, ids2 = [c["id"] for c in cols0], [c["id"] for c in a2["desk"]]
    assert len(ids2) == len(ids0) + 1, (ids0, ids2)
    new_col = next(i for i in ids2 if i not in ids0)
    assert len(kids(a2, new_col)) == 1 and kids(a2, new_col)[0].startswith("empty-"), (new_col, kids(a2, new_col))
    assert all(kids(a2, c["id"]) == c["kids"] for c in cols0), "the other columns keep their widgets"
    # right before the column whose (+) was clicked: on the Columns desk as he sees it, in the mosaic in its stored column list
    seq2 = ids2 if layout == "columns" else [c["id"] for c in a2["stored"]["mosaicCols"]]
    assert seq2.index(new_col) + 1 == seq2.index(out["pick2"]["before"]), (new_col, out["pick2"]["before"], seq2)
    if layout == "columns":
        assert a2["stored"]["cols"] == ids2, a2["stored"]
    assert a2["overlay"]["ctrl"] and len([p for p in a2["overlay"]["plus"] if p["kind"] == "col"]) == len(col_plus) + 1, "the (+)s are drawn anew"
    # 3. a (+) between two stacked widgets: an empty widget right between them
    p3 = out["pick3"]
    assert p3 and p3["kind"] == "row" and p3["before"], p3
    a3 = out["after3"]
    before3 = kids(a2, p3["col"])
    after3 = kids(a3, p3["col"])
    i = before3.index(p3["before"])
    assert after3[:i] == before3[:i] and after3[i].startswith("empty-") and after3[i + 1:] == before3[i:], (before3, after3)
    assert len(a3["stored"]["empty"]) == 2, a3["stored"]["empty"]
    assert not out["off"]["ctrl"] and out["off"]["plus"] == [], "the (+)s go with Ctrl"
    # 4. a reload keeps both
    rl = out["reload"]
    assert [c["id"] for c in rl["desk"]] == ids2 and kids(rl, p3["col"]) == after3, rl["desk"]
