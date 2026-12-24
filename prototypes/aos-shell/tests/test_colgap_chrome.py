"""CFG-1714 follow-up (the owner 2026-12-23: "also the entertainment widget now leaves a lot of space blank below it, this seems
to have been introduced just now"; minutes later "space reclaimed just now") in a real headless Chrome, offline, on
tests/test_qpin_chrome.py's test server: with the taskbar auto-hidden the desk reaches the window's bottom, and the left column's
last widget (Entertainment) ends on the column's bottom at every moment after a load and while the extension's notice shows —
the notice's free band is kept only in the column(s) it lies over, never in the left one. Measured by tests/colgap.check.mjs."""
import json
import os
import shutil
import subprocess
import urllib.request

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
GAP = 16   # the desk's own bottom padding (12) and the 4 px reveal band, with a little rounding room


def test_the_left_columns_last_widget_reaches_the_bottom_at_every_moment(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "colgap.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps({k: v for k, v in out.items() if k != "samples"}, indent=1))
    assert out["errors"] == [], out["errors"]
    assert all(v.get("ok") for v in out["setup"].values()), out["setup"]
    assert out["rest"]["last"] == "entertainment", out["rest"]
    for m in [*out["samples"], out["rest"], out["noted"], out["cleared"]]:
        if not m["kids"]:
            continue   # not drawn yet
        assert m["toCol"] <= 1, f"{m['label']}: {m['toCol']} px blank below {m['last']} inside its column"
        assert m["toWindow"] <= GAP, f"{m['label']}: {m['last']} ends {m['toWindow']} px above the window's bottom"
    assert out["noted"]["note"], "the notice did not show"
    assert out["covered"] == [], f"the notice covers {out['covered']}"
    # the periodic redraws (the quiet look's Projects alone; the 60-s quiet load) never change a widget's height on the way
    for k in ("redrawProjects", "quietLoad"):
        d = out[k]
        assert d["frames"] > 20, d
        assert all(v <= 1 for v in d["worst"].values()), f"{k}: a left-column widget's height moved by {d['worst']} px"
        assert set(d["sized"]) >= {"projects", "people"}, f"{k}: the dragged heights were lost: sized {d['sized']}"
    # two minutes of periodic polls and redraws: no gap and no height move at any sample
    lg = out["long"]
    assert lg["samples"] > 100, lg
    assert lg["worstGap"] <= 1, f"{lg['worstGap']} px blank below the left column's last widget at {lg['at']} ms"
    assert all(v <= 1 for v in lg["worstMove"].values()), f"a left-column widget's height moved: {lg['worstMove']}"


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_a_chat_widgets_tab_switch_leaves_the_left_column_alone(desk):  # noqa: F811
    # the owner's report 2026-12-24: "switching tabs in chat 2 reliably causes the vertical resizing of the people widget AND the
    # entertainment widget … switching tab in the main chat doesnt" — Chat 2 with two tabs in a column of its own
    app, base = desk["app"], desk["base"]
    assert _post(base + "/api/mosaic", {"mode": "columns"}) == {"ok": True}
    assert _post(base + "/api/layout", {"sides": {"entertainment": "left"}}).get("ok")
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__cols__": ["left", "center", "c1", "right"],
                    "__chatw__": {"chatw-1": {"tabs": ["alpha", "waity"], "active": "alpha", "view": "chat"}},
                    "__side__": {**learned.get("__side__", {}), "chatw-1": "c1"},
                    "__order__": [*learned.get("__order__", []), "chatw-1"]})
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    r = subprocess.run(["node", os.path.join(HERE, "chatwswitch.check.mjs"), base], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["firstOn"] == "alpha", out
    assert out["tab"]["on"] == "waity" and out["tabBack"]["on"] == "alpha", (out["tab"], out["tabBack"])
    assert out["view"]["view"] == "console", out["view"]
    for k in ("tab", "tabBack", "view"):
        d = out[k]
        assert d["frames"] > 20 and len(d["before"]) == 3, d
        assert d["same"] is True, f"{k}: the left column's widgets were rebuilt"
        assert all(v <= 1 for v in d["worst"].values()), f"{k}: a left-column widget's height moved by {d['worst']} px"
