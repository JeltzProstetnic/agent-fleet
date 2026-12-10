"use strict";
// AFOS's automatic cls (CFG-1242 S2) — the pure half: the tab mark from 50 % (Q-1242-WARN), the countdown's words on the tab
// (background), in the chat (foreground) and in the notice spot above the taskbar (the DEV ~02:3x: "this should also be where the
// 10sec countdown goes", "but topmost"), the seconds left between two polls, which session's countdown the spot shows, and the
// Settings texts. The rules themselves are the server's (aos/autocls.py); the session acts on its own hooks (lib-autocls.sh)
// — nothing here types. No DOM; loaded as a classic script (global `Autocls`) and required by node for tests/autocls.test.mjs.
const Autocls = (() => {
  const WARN = 50, IDLE = 60, IDLE_MIN = 15;   // the DEV's numbers (the 80 % countdown and the 90 % at-once are the server's)
  const mins = (s) => Math.floor((s || 0) / 60);
  const REASON = { idle: "idle more than 15 min at 60 % or more", countdown: "the 10-second countdown ran out", immediate: "90 % reached",
    postponed: "postponed once, the turn is over" };
  const reasonText = (r) => REASON[r] || "due";
  // a session tab's mark beside its ring: s = the session's fleet-state entry (ctx, autocls, idle_s, care, loop), on = the
  // switch, left = the seconds left of a countdown; null below 50 % with no flag
  function mark(s, on, left) {
    const ac = s?.autocls, pct = s?.ctx?.pct ?? 0;
    if (ac?.state === "countdown") return { kind: "countdown", text: `cls ${left ?? ac.ends_in ?? 0}`, click: true,
      title: `automatic cls in ${left ?? ac.ends_in ?? 0} s (context ${ac.pct} %) — click: postpone it to the end of this session's next turn` };
    if (ac?.state === "postponed") return { kind: "postponed", text: "cls ↷", click: false,
      title: `automatic cls postponed: it runs at the end of this session's next turn (context ${ac.pct} %)` };
    if (ac) return { kind: "running", text: "cls…", click: false, title: `automatic cls running (${reasonText(ac.reason)}; context ${ac.pct} %)` };
    if (pct < WARN) return null;
    const why = s.care ? " — under care: its caretaker restarts it at care's limit" : s.loop?.on ? " — looping: the loop restarts it at its threshold" : "";
    if (on && pct >= IDLE && !why) return { kind: "idle", text: "cls", click: false,
      title: `context ${pct} %: automatic cls once idle ${IDLE_MIN} min${s.idle_s != null ? ` — idle ${mins(s.idle_s)} min now` : ""}; at 80 % a 10-second countdown` };
    return { kind: "warn", text: "cls", click: false, title: `context ${pct} %: cls is due at the next natural stop${why || (on ? "" : " (automatic cls is off: Settings)")}` };
  }
  // the seconds left of a countdown: the server said ends_in when the page received it (receivedMs); now in ms
  const secondsLeft = (ac, receivedMs, nowMs) => ac ? Math.max(0, Math.ceil((ac.ends_in || 0) - (nowMs - receivedMs) / 1000)) : 0;
  // the chat's animated button (the tab in the foreground) and the notice spot
  function chat(project, ac, left) {
    if (!ac) return null;
    if (ac.state === "countdown") return { text: `Automatic cls in ${left} s`, sub: "click to postpone it to the end of the next turn", click: true, share: left / 10 };
    if (ac.state === "postponed") return { text: "Automatic cls postponed", sub: "it runs at the end of the next turn", click: false, share: 0 };
    return { text: "Automatic cls is running", sub: `${reasonText(ac.reason)}${ac.postponed ? ` · postponed once` : ""}`, click: false, share: 0 };
  }
  const toastText = (project, left) => `${project}: automatic cls in ${left} s — click to postpone it to the end of its next turn`;
  // the notice spot shows one countdown: the soonest
  function soonest(fs) {
    let best = null;
    for (const [p, s] of Object.entries(fs?.sessions || {})) {
      if (s?.autocls?.state === "countdown" && (!best || s.autocls.ends_in < best[1])) best = [p, s.autocls.ends_in];
    }
    return best ? best[0] : null;
  }
  function settingsText(st, careDefault) {
    return { auto: "cls by itself: at 60 % once the session has been idle 15 min, at 80 % after a 10-second countdown (a click postpones it to the end of the session's next turn), at 90 % at once. " +
      "A session under care is left to care's limit, a looping one to its loop. Nothing is typed into a session: its own hooks run the cls, then /clear and startup follow.",
      care: `care's restart limit: a session under care restarts at this context share (60–90 %); the fleet's \`care\` and \`loop\` read it — ${careDefault ? `this machine's default is ${careDefault} %` : "no machine default (75 %)"}` };
  }
  return { WARN, IDLE, mark, reasonText, secondsLeft, chat, toastText, soonest, settingsText };
})();
if (typeof module !== "undefined") module.exports = Autocls;
