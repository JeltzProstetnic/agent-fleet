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
  // CFG-1494, the user: a chat widget's ✕ "just like close in main chat tab" — Q-1494-X "Ask + end, like a tab": one question for
  // all the live sessions in its tabs; one session asks the tab's own question
  const endManyQ = (n) => (n === 1 ? END_Q : `Do you want to end these ${n} sessions?`);
  const LOCAL_MS = 20000;   // his Yes marks the × at once; the fleet state confirms within its next polls, else the mark falls away
  const ACTIVE = new Set(["running", "interrupting"]);
  const OUTCOMES = new Set(["done", "failed", "interrupted"]);
  // ending(fs, p, local, now): true while the session shuts down — the server's view of the session, an active job of AFOS's,
  // or his own Yes less than LOCAL_MS ago (local[p] = when). A clear-and-restart is not an end (CFG-1477, below)
  function ending(fs, p, local = {}, now = Date.now()) {
    const e = fs?.sessions?.[p]?.ending;
    if (e && !e.restart) return true;
    if (ACTIVE.has(fs?.ending?.[p]?.state)) return true;
    return !!(local[p] && now - local[p] < LOCAL_MS);
  }
  // ---- CFG-1477 (the user 2026-12-12 ~18:26: "the x blinking red and "this session is shutting down" is wrong for a session that
  // is clearing and restarting, should be yellow loop circle blinking, "this session is restarting for fresh context" and the x
  // stays gray"; 18:30: "not A yellow loop circle. THE loop circle thats already in the tab button should blink"): while the
  // session clears and restarts (cls → /clear → startup: care's cls-restart, its own loop, AFOS's automatic cls — the server's
  // `restart`, aos/ending.py) its tab's own ↻ blinks yellow (night-ui.js tabState) and the × stays gray. A click on either
  // meanwhile types nothing — a line typed now would void the restart's shutdown — and says why.
  const RESTART_T = "This session is restarting for fresh context";
  // restarting(fs, p, local, now): the server says the session restarts, and nothing ends it (AFOS's job, his Yes a moment ago)
  const restarting = (fs, p, local = {}, now = Date.now()) => !!fs?.sessions?.[p]?.ending?.restart && !ending(fs, p, local, now);
  const restartToast = (p) => `${p} is restarting for fresh context — it can be ended once it has restarted`;
  const loopToast = (p) => `${p} is restarting for fresh context — its loop can be set once it has restarted`;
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
  const xTitle = (on, restart = false) => (on ? "this session is shutting down — click to interrupt the shutdown"
    : restart ? `${RESTART_T} — it can be ended once it has restarted` : "end this session (asks first)");
  // ---- CFG-1472 (the user 2026-12-12: "after a session no longer exists for a chat tab, it should be removed, unless it has
  // running background processes. clicking x should then ask if the background processes should be killed or if the user just
  // wants to hide the tab or cancel"): the × on a tab whose session is gone while its jobs run on. Kill stops the jobs properly
  // (POST /api/session/<p>/jobs, aos/jobs.py) and the tab goes; Hide takes the tab and leaves the jobs running (the Jobs panel
  // still lists them); Cancel changes nothing. A live session's × keeps CFG-1451's question.
  const KILL = "Kill the background processes", HIDE = "Just hide the tab", CANCEL = "Cancel";
  // jobsLeft(fs, p): the running jobs of a project with NO live session (its tab stays for them, CFG-1333/CFG-1391) — [] otherwise
  function jobsLeft(fs, p) {
    if (!fs || fs.sessions?.[p]?.live) return [];
    return (fs.background?.[p]?.jobs || []).filter((j) => j && j.state === "running").map((j) => j.key);
  }
  const procs = (n) => (n === 1 ? "a background process is" : `${n} background processes are`);
  const jobsQ = (p, n) => `${p}'s session has ended, but ${procs(n)} still running.`;
  function killToast(p, r) {   // what the page says of the kill's answer
    if (!r || !r.ok) {
      const bad = (r?.stopped || []).find((s) => s && s.ok === false);
      return `${p}: ${bad ? `${bad.job} could not be stopped — ${bad.detail || "no reason given"}` : r?.error || "AFOS did not answer — nothing was stopped"}`;
    }
    const n = (r.stopped || []).length;
    return `${p}: ${n} background process${n === 1 ? "" : "es"} stopped`;
  }
  return { END_Q, INTERRUPT_Q, endManyQ, LOCAL_MS, ending, endable, finished, interruptFailed, toast, xTitle, KILL, HIDE, CANCEL, jobsLeft, jobsQ, killToast,
    RESTART_T, restarting, restartToast, loopToast };
})();
if (typeof module !== "undefined") module.exports = EndTab;
