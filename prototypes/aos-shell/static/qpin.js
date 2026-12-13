"use strict";
// Every open question reaches the user wherever he is in AFOS (CFG-1329, UN-130 — the DEV 2026-12-06: "afos <the coordinator> shows a question
// mark but no question … user should not be expected to click through tabs to find open questions, they should be presented
// to him no matter in which session he is, clearly indicated in a title box or line which project the question is about"):
// the pure half of the pinned question card. The server lists every waiting question across the live sessions, oldest first
// (/api/fleet-state `questions`, the same list its "?" badges come from); a tab pins every one but its own (its own card is in
// its log already), shows ONE at a time — the oldest, or the one the user picked in the row while it still waits — with
// '1 of N' and the other waiting projects to switch between (Q-1329-MANY), titled '<project> asks' in the project's colour
// (Q-1329-PLACE). No DOM; loaded as a classic script (global `QPin`) and required by node for tests/qpin.test.mjs.
const QPin = (() => {
  const queue = (questions, activeTab) => (questions || []).filter((q) => q && q.project && q.project !== activeTab);
  function pick(queue, chosen) {   // the one shown: the user's pick while it waits, else the first (waited on longest)
    if (!queue.length) return null;
    const i = Math.max(0, queue.findIndex((q) => q.project === chosen));
    return { entry: queue[i], index: i, n: queue.length };
  }
  const title = (q) => (q.kind === "confidential" ? `${q.project} waits for you at its console`   // never its content
    : q.kind === "console-only" ? `${q.project} waits at a question`
    : q.kind === "ask-console" ? `${q.project} asks in its console`   // CFG-1503: no hook holds it — answered there, never typed from here
    : `${q.project} asks`);
  const count = (p) => (p && p.n > 1 ? `${p.index + 1} of ${p.n}` : "");
  const others = (queue, p) => queue.filter((q) => q !== p.entry).map((q) => q.project);
  // the project's colour where AFOS has one — its tile's hue, lightened for text on the dark card; null = the accent
  const colour = (hue) => (hue == null ? null : `hsl(${((hue % 360) + 360) % 360},70%,68%)`);
  // what the block shows, so a poll that changed nothing leaves the DOM (and the cursor in the card's text field) alone
  const sig = (queue, p) => (p ? [p.entry.project, p.entry.kind, (p.entry.dialog || {}).id || "", p.index, p.n, ...others(queue, p)].join("|") : "");
  // a question just answered from the card stays hidden until the server stops listing it: the same round (for at most a
  // minute — a round the console did not take after all comes back), or — while the session's record still says waiting and
  // nothing is readable for a moment — the same project's id-less entry within 8 s
  function hidden(q, done, now = Date.now()) {
    if (!done || done.project !== q.project) return false;
    const id = (q.dialog || {}).id || null;
    return id ? id === done.id && now - done.at < 60000 : now - done.at < 8000;
  }
  return { queue, pick, title, count, others, colour, sig, hidden };
})();
if (typeof module !== "undefined") module.exports = QPin;
