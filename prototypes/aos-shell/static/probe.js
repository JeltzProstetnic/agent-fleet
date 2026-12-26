"use strict";
// A session whose status is not known (CFG-1766; the user 2026-12-25: "for a few minutes before and a few seconds after the afos
// reload all sessions showed "no session" gave me a big scare"): the pure half. While the probe behind the session list fails or
// is slow — fleet-session.sh list here, the other machine's snapshot — the server keeps the last good list and marks every kept
// session `stale: {since, why, fails, label}` (aos/probe.py) in /api/fleet-state's sessions, a session view's `live` and a
// project tile's `live`. Here: the label to show for a tab, a tile or a pane (null while its probe answers) — the server's own
// words, "status unknown — probe slow (<why>)", from 5 minutes on "status unknown for <how long> — …". No DOM; loaded as a
// classic script (global `Probe`) and required by node for tests/probe.test.mjs.
const Probe = (() => {
  const of = (x) => (x && x.stale && typeof x.stale.label === "string" && x.stale.label ? x.stale.label : null);
  // a tab's or a pane's label: the fleet state's entry for its key first (polled every few seconds), else the view's or tile's live
  const label = (key, fs, lv) => of(fs?.sessions?.[key]) || of(lv) || null;
  // the short word on the tab itself; the whole label is its hover
  const SHORT = "status unknown";
  return { of, label, SHORT };
})();
if (typeof module !== "undefined") module.exports = Probe;
