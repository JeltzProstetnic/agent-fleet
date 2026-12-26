"""CFG-1772 follow-up (the owner: the People and Entertainment widgets jump in height "very fast … both widgets are simultaneously
affected the same way or by one common cause"). The common cause: the extension's notice (#extnote). While it shows, every column it
lies over keeps a 90-px band free (build-ui.js noteBand, class noteband) — People 578 → 526 — and handsCheck hid it on any poll
whose hands_ext had no notice, which a paired browser gives while the shipped manifest is unread or its copy reconnects. Measured
in a real headless Chrome by tests/extnote_steady.check.mjs, polls fed through handsCheck:

- it hides only when a poll says the paired afos-hands IS the shipped one (loaded == shipped, no notice); a poll without a notice
  that does not say so, null (no browser paired) or a missing field changes nothing;
- a show or a hide needs two polls in a row agreeing: one odd poll never flashes it;
- the band's class on a column is touched only when the notice's state changes, never by a poll that repeats it."""
import json
import os
import subprocess

from test_msgs_chrome import desk, HERE, pytestmark  # noqa: F401 — the fixture: fixture mail, no IMAP


def _run(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "extnote_steady.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    return out


def test_the_notice_never_toggles_on_polls_that_know_nothing_new(desk):  # noqa: F811
    out = _run(desk)
    t = out["toggle"]
    # the notice needs two polls to show; from then on nothing in this sequence says the paired one ships
    assert [p["shown"] for p in t] == [False] + [True] * (len(t) - 1), t
    assert len({p["people"] for p in t[1:]}) == 1, t   # People keeps one height the whole time
    assert len({p["ent"] for p in t[1:]}) == 1 and t[1]["ent"] > 0, t   # … and so does Entertainment, in the same column
    assert t[1]["band"] is True and all(p["band"] for p in t[1:]), (out["setup"], t)   # the notice does lie over People's column
    assert t[0]["people"] > t[1]["people"], t   # … which the band does shrink
    assert [p["flips"] for p in t[2:]] == [[]] * (len(t) - 2), t   # no column's class touched after it showed

    h = out["oddHide"]
    assert [p["shown"] for p in h] == [True, True, True, True, True, True, True, False], h   # one "ships" alone hides nothing
    s = out["oddShow"]
    assert [p["shown"] for p in s] == [False, False, False, False, False, True], s   # one notice alone shows nothing
    same = out["same"]
    assert all(p["shown"] for p in same) and [p["flips"] for p in same] == [[]] * len(same), same
