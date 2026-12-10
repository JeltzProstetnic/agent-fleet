"use strict";
// Each persona's sessions, accumulated (CFG-1289, UN-122) — the pure half. The DEV: "colored dots mark the number of sessions
// with them active, with color coded states"; his calls: the urgency order of the one collapsed dot (Q-1289-ONEDOT), at most
// 6 dots per face then "+N" with the hover listing every session (Q-1289-OVERFLOW), a click on a "?" opening the question
// waited on longest and each further click the next (Q-1289-MULTIQ), the badge starting as the small dot where the persona
// team is visible and as the larger badge where it is not (Q-1289-LAYOUTS), the taskbar choice drawing at the left end of
// AFOS's own bottom bar in the browser (Q-1289-WEBTASK). The dots come from GET /api/fleet-state `personas` (aos/pstate.py).
// No DOM; loaded as a classic script (global `PState`) and required by node for tests/pstate.test.mjs.
const PState = (() => {
  const URGENCY = ["error", "question", "gpu", "restarting", "working", "idle", "off", "unloaded"];
  const WORDS = { error: "error", question: "waiting at a question", gpu: "waiting for the GPU", restarting: "restarting",
    working: "working", idle: "idle", off: "off", unloaded: "unloaded" };
  const rank = (state) => { const i = URGENCY.indexOf(state); return i < 0 ? URGENCY.length : i; };
  const word = (state) => WORDS[state] || state;
  const since = (d) => (d.since == null ? Infinity : d.since);
  const sort = (dots) => [...dots].sort((a, b) => rank(a.state) - rank(b.state) || since(a) - since(b));
  function cut(dots, max = 6) {   // the most urgent first, then +N
    const s = sort(dots);
    return { shown: s.slice(0, max), more: Math.max(0, s.length - max) };
  }
  const worst = (dots) => (dots.length ? sort(dots)[0].state : "off");
  const all = (personas) => sort(Object.values(personas || {}).flatMap((p) => p?.dots || []));
  const questions = (dots) => sort(dots.filter((d) => d.state === "question"));
  function next(dots, last) {   // the project whose question was waited on longest; after `last`, the one after it; round again
    const q = questions(dots).map((d) => d.project);
    if (!q.length) return null;
    const i = q.indexOf(last);
    return q[i < 0 ? 0 : (i + 1) % q.length];
  }
  function ago(t, now) {
    if (t == null) return "";
    const s = Math.max(0, now - t);
    return s < 60 ? "just now" : s < 3600 ? `${Math.round(s / 60)} min ago` : s < 86400 ? `${Math.round(s / 3600)} h ago` : `${Math.round(s / 86400)} d ago`;
  }
  function line(d, now) {
    const parts = [d.kind === "brain" ? d.label : d.project, word(d.state)];
    if (d.state === "question" && d.since != null) parts.push(`asked ${ago(d.since, now)}`);
    if (d.why) parts.push(d.why);
    return parts.join(" · ");
  }
  const title = (dots, now) => (dots.length ? sort(dots).map((d) => line(d, now)).join("\n") : "no session");
  // the badge: the dot where the team is visible, the badge where not; the user's double click is remembered per kind of layout
  const defaultExpanded = (teamVisible) => !teamVisible;
  const badgeKey = (teamVisible) => "aos.badge2." + (teamVisible ? "team" : "noteam");
  function expanded(teamVisible, store) {
    const v = store.getItem(badgeKey(teamVisible)) || store.getItem("aos.badge." + (teamVisible ? "chat" : "nochat"));   // CFG-1225's key still counts
    return v ? v === "on" : defaultExpanded(teamVisible);
  }
  const inTaskbar = (place) => place === "taskbar" || place === "taskbar-beside";
  return { URGENCY, rank, word, sort, cut, worst, all, questions, next, ago, line, title, defaultExpanded, badgeKey, expanded, inTaskbar };
})();
if (typeof module !== "undefined") module.exports = PState;
