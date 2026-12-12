"use strict";
// CFG-1451 — the × on a session tab ENDS the session (the pure half; app.js xClick / endPaint / endSweep is the DOM half, the
// server's aos/ending.py the state). The user 2026-12-11, verbatim: "click on close on a session tab should end the session,
// not kill the window. and the user should be asked: do you want to end this session yes no"; "on yes the x should go red and
// blink and on repeated click a messagebox telling user "session is already shutting down, interrupt shutdown yes no"."
// The × is red and blinking from the fleet state (`sessions[p].ending`: AFOS's own job, a live remote-session driver, the
// user's own `end` armed as a watcher; `ending[p]`: AFOS's job and its outcome), which the server derives from the session's
// REAL state — so a reloaded page shows it too; his Yes marks it at once until the next polls confirm it.
// Tested with node --test (tests/endtab.test.mjs); in a real Chrome by tests/test_endtab_chrome.py.
const EndTab = (() => {
  const END_Q = "Do you want to end this session?";
  const INTERRUPT_Q = "Session is already shutting down. Interrupt the shutdown?";
  const LOCAL_MS = 20000;   // his Yes marks the × at once; the fleet state confirms within its next polls, else the mark falls away
  const ACTIVE = new Set(["running", "interrupting"]);
  const OUTCOMES = new Set(["done", "failed", "interrupted"]);
  // ending(fs, p, local, now): true while the session shuts down — the server's view of the session, an active job of AFOS's,
  // or his own Yes less than LOCAL_MS ago (local[p] = when)
  function ending(fs, p, local = {}, now = Date.now()) {
    if (fs?.sessions?.[p]?.ending) return true;
    if (ACTIVE.has(fs?.ending?.[p]?.state)) return true;
    return !!(local[p] && now - local[p] < LOCAL_MS);
  }
  // endable(live, persona, docked, coordinator): a tab the × ends — a project's session tab with a live session; a persona's chat,
  // a window, a document, the messages, a project with no live session: the tab alone goes, as before. The Coordinator's session
  // (Home) is never ended from a tab: the chat's row gives it no ×, and a chat widget's Home tab only leaves that widget
  const endable = (live, persona, docked, coordinator = false) => !!live && !persona && !docked && !coordinator;
  // finished(fs, p, seen): a job's outcome to act on ONCE — {state, detail, at} for done | failed | interrupted whose `at` is not
  // what seen[p] already holds; null otherwise
  function finished(fs, p, seen = {}) {
    const j = fs?.ending?.[p];
    if (!j || !j.at || !OUTCOMES.has(j.state) || seen[p] === j.at) return null;
    return { state: j.state, detail: j.detail || "", at: j.at };
  }
  // interruptFailed(fs, p, seen): an interrupt that failed while the shutdown goes on — said once (keyed by its detail)
  function interruptFailed(fs, p, seen = {}) {
    const i = fs?.ending?.[p]?.interrupt;
    if (!i || i.state !== "failed" || seen[p] === i.detail) return null;
    return { detail: i.detail || "", key: i.detail || "" };
  }
  function toast(p, f) {   // what the page says of an outcome
    if (f.state === "done") return `${p} ended — the session has exited`;
    if (f.state === "interrupted") return `${p}: the shutdown was interrupted — the session stays`;
    return `${p} could not be ended: ${f.detail || "the driver gave no reason"}`;
  }
  const xTitle = (on) => (on ? "this session is shutting down — click to interrupt the shutdown" : "end this session (asks first)");
  return { END_Q, INTERRUPT_Q, LOCAL_MS, ending, endable, finished, interruptFailed, toast, xTitle };
})();
if (typeof module !== "undefined") module.exports = EndTab;
