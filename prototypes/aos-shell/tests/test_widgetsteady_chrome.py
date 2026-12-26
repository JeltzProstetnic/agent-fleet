"""CFG-1772 (the owner 2026-12-25 20:1x: "the people and entertainment widgets still keep resizing down and up vertically in random
intervals. its quick, looks a bit like a refresh that lags, takes away focus from the inputbox and sets the input box back to the far
left so i first have to press end to be able to continue typing"). Measured in a real headless Chrome by tests/widgetsteady.check.mjs
on test_msgs_chrome's offline desk, while a long line with the caret and a selection in its middle sits in the chat's input box:

- every redraw the polls cause (a full render, the quiet look with a changed state, the load after a click, the fleet state, the open
  tab, the messages, the taskbar's apps, the calendar) leaves People and Entertainment the same sections, touches no node inside
  them, and no frame shows them at another height;
- the input box stays the same element, focused, with the same caret, selection and direction, scrolled where it was (a full redraw
  had scrolled it back to its start: "sets the input box back to the far left");
- changed data is drawn in place: Ann's new role on her tile, every other tile the same node; what plays in Entertainment, its
  buttons the same nodes; no frame at a height other than before or after;
- People's messages view keeps its rows, its scroll and its loading of older mail across a redraw."""
import json
import os
import subprocess

from test_msgs_chrome import desk, HERE, pytestmark  # noqa: F401 — the fixture: fixture mail, no IMAP


def test_widget_refresh_keeps_people_entertainment_and_the_input_box_still(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "widgetsteady.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    was = out["boxWas"]
    assert was["focused"] and was["sel"] == [150, 162, "backward"] and was["left"] > 0, was
    for name, s in out["unchanged"].items():
        assert s["same"] == [True, True], (name, s)   # the same People and Entertainment sections on the page
        assert s["muts"] == [], (name, s["muts"])   # no node inside them touched
        assert s["heights"] == ["/".join(str(h) for h in s["was"])], (name, s["heights"])   # no frame at another height
        assert s["box"] == was, (name, s["box"], was)   # the input box: same element, focus, caret, selection, scroll
    # changed data, in place: the new text drawn, every other tile / button the same node, heights only before or after
    rk, pk = out["roleKept"], out["playKept"]
    assert rk["annRole"] == "Friend from school", rk
    assert rk["people"] >= 3 and rk["peopleKept"] == rk["people"] - 1 and not rk["annKept"], rk
    assert "Lofi beats" in (pk["playing"] or ""), pk
    assert pk["ent"] >= 5 and pk["entKept"] == pk["ent"], pk
    for s in (out["roleStep"], out["playStep"]):
        ends = {"/".join(str(h) for h in s["was"]), "/".join(str(h) for h in s["now"])}
        assert set(s["heights"]) <= ends, s
        assert s["box"] == was, s["box"]
    m = out["msgs"]
    assert m["rows"] >= 3 and m["kept"] == m["rows"], m
    assert m["top"] > 0 and m["after"] == m["top"] and m["wired"], m
    assert out["boxEnd"] == was, out["boxEnd"]
