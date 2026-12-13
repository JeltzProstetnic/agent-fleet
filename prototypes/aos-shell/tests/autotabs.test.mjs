// CFG-1333 (UN-118, UN-130 — the DEV 2026-12-06: "in afos <a project> is showing a session button with 3 long running tasks.
// <another> does not … also life session is not showing in afos"; Q-1333-TABS "Live sessions + running jobs"): static/autotabs.js is the pure half of
// the chat tabs that appear by themselves — which projects have something going (a live session, running tmux jobs) from
// GET /api/fleet-state, which of them get a tab beside the hand-opened ones, what closing such a tab remembers, and when that
// memory lets the tab come back (a new session, a job key not seen before).
// node --test prototypes/aos-shell/tests/autotabs.test.mjs (tests/test_autotabs_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const A = createRequire(import.meta.url)("../static/autotabs.js");
const COORD = "cfg-agent-fleet";
const job = (key, state = "running") => ({ key, label: "x", state, started: 1 });
const FS = {
  sessions: { [COORD]: { live: true, sid: "11:s-11" }, life: { live: true, sid: "31:s-31" }, pilot: { live: true, sid: "21:s-21" },
    hushed: { live: false, sid: null, parked: [{ id: "Q-1" }] } },
  background: { pilot: { agents: [], jobs: [job("voice@100")] }, lab: { agents: [], jobs: [job("lane@70"), job("old@1", "done")] },
    finished: { agents: [], jobs: [job("f@1", "done"), job("g@2", "failed")] }, [COORD]: { agents: [{ state: "running" }], jobs: [job("c@3")] } },
};

test("what has something going: every live session and every project with a running job — never the Coordinator, nothing finished", () => {
  const w = A.wanted(FS, COORD);
  console.log("wanted:", JSON.stringify(w));
  assert.deepEqual(w, [{ project: "lab", sid: null, jobs: ["lane@70"] }, { project: "life", sid: "31:s-31", jobs: [] },
    { project: "pilot", sid: "21:s-21", jobs: ["voice@100"] }], "sorted by name; a finished job is not work going on; a parked session is not live");
  assert.deepEqual(A.wanted(null, COORD), []); assert.deepEqual(A.wanted({}, COORD), []);
  assert.deepEqual(A.wanted({ sessions: { x: { live: true } } }, COORD), [{ project: "x", sid: null, jobs: [] }], "an older server without sid: the session still counts");
});

test("the tab list: the hand-opened tabs as they are, then a tab for everything going that has none yet — the active tab is not its business", () => {
  const l = A.list(["pilot", "persona:companion"], FS, {}, COORD);
  console.log("list:", JSON.stringify(l));
  assert.deepEqual(l.tabs, ["pilot", "persona:companion", "lab", "life"], "hand tabs first and in their order, the automatic ones after them");
  assert.deepEqual(Object.keys(l.auto), ["lab", "life"], "pilot is a hand tab: not marked automatic");
  assert.deepEqual(A.list([], null, {}, COORD).tabs, [], "before the first poll: nothing but the hand tabs");
  assert.deepEqual(A.list(["quiet"], FS, {}, COORD).tabs, ["quiet", "lab", "life", "pilot"], "a hand tab of a quiet project stays as today");
});

test("closing a tab of a project with work going remembers its session and its jobs; a quiet project's close remembers nothing", () => {
  assert.deepEqual(A.closing(FS, "lab", COORD), { sid: null, jobs: ["lane@70"] });
  assert.deepEqual(A.closing(FS, "life", COORD), { sid: "31:s-31", jobs: [] });
  assert.deepEqual(A.closing(FS, "pilot", COORD), { sid: "21:s-21", jobs: ["voice@100"] });
  assert.equal(A.closing(FS, "quiet", COORD), null, "nothing going: today's close, no memory");
  assert.equal(A.closing(FS, "finished", COORD), null, "only finished jobs: nothing going");
  assert.equal(A.closing(FS, COORD, COORD), null, "the Coordinator's tab is never closed");
});

test("a closed tab stays hidden while the same session runs and no new job came; a new session or a new job key brings it back", () => {
  const cru = A.closing(FS, "lab", COORD), life = A.closing(FS, "life", COORD);
  const e = (project, sid, jobs) => ({ project, sid, jobs });
  assert.equal(A.hidden(e("lab", null, ["lane@70"]), cru), true, "the same job still runs");
  assert.equal(A.hidden(e("lab", null, []), cru), true, "the job finished: nothing new");
  assert.equal(A.hidden(e("lab", null, ["lane@70", "lane2@90"]), cru), false, "a job key not seen when closing: back");
  assert.equal(A.hidden(e("lab", "55:s-55", ["lane@70"]), cru), false, "a session started where there was none: back");
  assert.equal(A.hidden(e("life", "31:s-31", []), life), true, "the same session");
  assert.equal(A.hidden(e("life", "31:s-99", []), life), false, "the same pid after /clear: a new session id — back");
  assert.equal(A.hidden(e("life", "32:s-32", []), life), false, "a new pid: back");
  assert.equal(A.hidden(e("life", null, []), life), true, "the session ended: nothing new (and no tab wanted anyway)");
  assert.equal(A.hidden(e("life", "31:s-31", ["new@1"]), life), false, "a job started under the same session: back");
  assert.equal(A.hidden(e("life", "31:s-31", []), null), false, "no memory: shown");
  assert.equal(A.hidden(e("life", "31:s-31", []), undefined), false);
});

test("the list honours the memory, and prune drops only the records whose project is back — never one of a quiet project", () => {
  const closed = { lab: A.closing(FS, "lab", COORD), life: A.closing(FS, "life", COORD), gone: { sid: "5:s-5", jobs: [] } };
  assert.deepEqual(A.list([], FS, closed, COORD).tabs, ["pilot"], "both closed tabs hidden");
  const fs2 = JSON.parse(JSON.stringify(FS));
  fs2.background.lab.jobs.push(job("lane2@90"));
  fs2.sessions.life.sid = "31:s-99";
  const l = A.list([], fs2, closed, COORD);
  console.log("after a new job and a new session:", JSON.stringify(l));
  assert.deepEqual(l.tabs, ["lab", "life", "pilot"]);
  const pruned = A.prune(closed, fs2, COORD);
  console.log("pruned:", JSON.stringify(pruned));
  assert.deepEqual(pruned, { gone: { sid: "5:s-5", jobs: [] } }, "lab and life are back: their records are spent; 'gone' has nothing going and is kept (a list that blinks must not resurrect closed tabs)");
  assert.deepEqual(A.prune(closed, FS, COORD), closed, "nothing new: nothing pruned");
  assert.deepEqual(A.prune(closed, null, COORD), closed, "no poll yet: nothing pruned");
  assert.deepEqual(A.prune(null, FS, COORD), {});
});

// ---------- CFG-1391: the counterpart — a session's tab closes by itself ----------
// The DEV 2026-12-09, verbatim but for the project's name: "tabs with no live session and no background jobs like <a project>
// should be closed in afos (i already closed it manually)". A session's tab (a hand tab or one that came by itself) closes once its project has had nothing going —
// no live session, no running job — for the grace; never while he is on it, never with an unsent draft or attachment chips,
// never during a restart (the grace), never for a machine that does not answer or a session list that could not be read.
const G = 1000, T0 = 1_000_000;
const sw = (over) => A.sweep({ tabs: [], fs: FS, coordinator: COORD, seen: {}, now: T0, grace: G, active: COORD, keep: [], ...over });
const without = (fs, ...projects) => {   // the fleet state with those projects' sessions and jobs gone
  const j = JSON.parse(JSON.stringify(fs));
  for (const p of projects) { delete j.sessions[p]; if (j.background[p]) j.background[p].jobs = []; }
  return j;
};

test("which tabs are a session's: a project here or project@machine — never the Coordinator, a persona, the browser, a document, a mail or a person", () => {
  for (const k of ["hushed", "life", "pilot", "lab@z8", "web-shop"]) assert.equal(A.isSession(k, COORD), true, k);
  for (const k of [COORD, "persona:companion", "persona:companion~2", "web:dock", "site-3", "office:lo-1", "msg:gmail:abc", "msgp:anna", "", null, undefined, 7])
    assert.equal(A.isSession(k, COORD), false, String(k));
});

test("the grace is the fleet's own budget for a relaunched session to appear (remote-session.sh START_WAIT, 180 s)", () => {
  assert.equal(A.GRACE_MS, 180000);
});

test("can the fleet state tell? here only when the session list was read; another machine only while it answers (unreachable is not ended)", () => {
  assert.equal(A.judged(FS, "life"), true, "an older server without the flag: judged as before");
  assert.equal(A.judged({ ...FS, sessions_read: true }, "life"), true);
  assert.equal(A.judged({ ...FS, sessions_read: false }, "life"), false, "a failed `list` reads as 'no session' — never as ended");
  const m = (up) => ({ ...FS, machines: { multi: true, this: "wsl", list: [{ id: "wsl", up: true }, { id: "z8", up }] } });
  assert.equal(A.judged(m(true), "life@z8"), true, "the Z8 answers: its list counts");
  assert.equal(A.judged(m(false), "life@z8"), false, "the Z8 is silent: its sessions are unknown, not ended");
  assert.equal(A.judged(m(null), "life@z8"), false, "not asked yet (AFOS just started): unknown");
  assert.equal(A.judged(m(true), "life@nuc"), false, "a machine the config does not name: unknown");
  assert.equal(A.judged({ ...FS, machines: { multi: false } }, "life@z8"), false, "single-machine mode and a remote key: unknown");
  assert.equal(A.judged({ ...m(false), sessions_read: true }, "life"), true, "a silent Z8 says nothing about the sessions here");
  assert.equal(A.judged(null, "life"), false, "no poll yet");
});

test("a session ends: its tab stays through the grace, then closes — the clock counts from the last time something was going", () => {
  const fs = without(FS, "life");
  let r = sw({ tabs: ["life", "pilot"], fs });
  console.log("first look:", JSON.stringify(r));
  assert.deepEqual(r.close, [], "the first look only starts the clock — a page that just loaded gives every quiet tab the full grace");
  assert.equal(r.seen.life, T0); assert.equal(r.seen.pilot, T0, "pilot is going: its clock is now");
  r = sw({ tabs: ["life", "pilot"], fs, seen: r.seen, now: T0 + G - 1 });
  assert.deepEqual(r.close, [], "still inside the grace");
  r = sw({ tabs: ["life", "pilot"], fs, seen: r.seen, now: T0 + G });
  console.log("after the grace:", JSON.stringify(r));
  assert.deepEqual(r.close, ["life"], "nothing going for the grace: closed; pilot (a session and a job) stays");
  assert.equal("life" in r.seen, false, "a closed tab's clock is spent");
  // a project with only a job: the tab stays while the job runs, the clock starts when it ends
  r = sw({ tabs: ["lab"], now: T0 + 5 * G, seen: { lab: T0 } });
  assert.deepEqual(r.close, [], "the job still runs"); assert.equal(r.seen.lab, T0 + 5 * G);
  r = sw({ tabs: ["lab"], fs: without(FS, "lab"), now: T0 + 6 * G, seen: r.seen });
  assert.deepEqual(r.close, ["lab"], "its job ended a grace ago: closed");
  // a quiet project's tab, also one opened by hand on a project that had nothing going: the same rule
  assert.deepEqual(sw({ tabs: ["quiet"], seen: { quiet: T0 - G } }).close, ["quiet"]);
});

test("a restart keeps the tab: a session gone for less than the grace and back (a new pid or session id) never closes", () => {
  let r = sw({ tabs: ["life"] });
  r = sw({ tabs: ["life"], fs: without(FS, "life"), seen: r.seen, now: T0 + 400 });   // cls → /exit → af: gone for a moment
  assert.deepEqual(r.close, []);
  const back = JSON.parse(JSON.stringify(FS)); back.sessions.life.sid = "77:s-77";
  r = sw({ tabs: ["life"], fs: back, seen: r.seen, now: T0 + 900 });
  assert.deepEqual(r.close, []); assert.equal(r.seen.life, T0 + 900, "back: the clock is reset");
  r = sw({ tabs: ["life"], fs: without(FS, "life"), seen: r.seen, now: T0 + 900 + G - 1 });
  assert.deepEqual(r.close, [], "gone again, but not for a whole grace since it was last seen");
  r = sw({ tabs: ["life"], fs: without(FS, "life"), seen: r.seen, now: T0 + 900 + G });
  assert.deepEqual(r.close, ["life"], "and gone for good: closed");
});

test("the tab he is on stays until he leaves it; one with an unsent draft or attachment chips stays until they are gone", () => {
  const fs = without(FS, "life", "pilot");
  const seen = { life: T0 - 10 * G, pilot: T0 - 10 * G };
  let r = sw({ tabs: ["life", "pilot"], fs, seen, active: "life", keep: ["pilot"] });
  console.log("active + draft:", JSON.stringify(r));
  assert.deepEqual(r.close, [], "life: he reads it (e.g. its `end` summary); pilot: his half-typed line");
  assert.equal(r.seen.life, T0 - 10 * G, "the clock runs on meanwhile — it closes as soon as he leaves, not a grace later");
  r = sw({ tabs: ["life", "pilot"], fs, seen: r.seen, now: T0 + 1, active: COORD, keep: ["pilot"] });
  assert.deepEqual(r.close, ["life"], "he left it: closed at the next look");
  r = sw({ tabs: ["pilot"], fs, seen: r.seen, now: T0 + 2, active: COORD, keep: [] });
  assert.deepEqual(r.close, ["pilot"], "the draft sent or cleared: closed");
});

test("what keeps a tab: words in its box or chips waiting to go — whitespace is not a draft", () => {
  const drafts = { life: "half a thought", pilot: "   ", secret: "" , gone: "x" };
  const att = { secret: [{ key: "a" }], lab: [], other: [{ key: "b" }] };
  assert.deepEqual(A.keeps(["life", "pilot", "secret", "lab"], drafts, att), ["life", "secret"]);
  assert.deepEqual(A.keeps(["life"], null, null), [], "no drafts, no chips");
});

test("never the Coordinator, a persona's chat, the docked browser or a document, a mail, a person — whatever is going", () => {
  const tabs = [COORD, "persona:companion", "persona:companion~2", "web:dock", "site-2", "office:lo-1", "msg:gmail:1", "msgp:anna"];
  const seen = Object.fromEntries(tabs.map((k) => [k, T0 - 100 * G]));
  const r = sw({ tabs, fs: { sessions: {}, background: {} }, seen });
  assert.deepEqual(r.close, []);
  assert.deepEqual(r.seen, {}, "none of them is tracked at all");
  assert.deepEqual(r.linger, []);
});

test("another machine's session: never closed while that machine does not answer; judged like one here once it does", () => {
  const multi = (up, live) => ({ sessions: live ? { "life@z8": { live: true, sid: "9:s-9", machine: "z8", reachable: up === true } } : {},
    background: {}, sessions_read: true, machines: { multi: true, this: "wsl", list: [{ id: "wsl", up: true }, { id: "z8", up }] } });
  let r = sw({ tabs: ["life@z8"], fs: multi(false, true), seen: { "life@z8": T0 - 100 * G } });
  assert.deepEqual(r.close, [], "the Z8 is silent, its last snapshot still lists the session"); assert.equal(r.seen["life@z8"], T0);
  r = sw({ tabs: ["life@z8"], fs: multi(null, false), seen: { "life@z8": T0 - 100 * G } });
  assert.deepEqual(r.close, [], "AFOS restarted, no snapshot yet: no sessions listed — unknown, not ended"); assert.equal(r.seen["life@z8"], T0);
  r = sw({ tabs: ["life@z8"], fs: multi(false, false), seen: r.seen, now: T0 + 100 * G });
  assert.deepEqual(r.close, [], "silent for a long time: still never closed");
  r = sw({ tabs: ["life@z8"], fs: multi(true, false), seen: r.seen, now: T0 + 100 * G + 1 });
  assert.deepEqual(r.close, [], "it answers and the session is gone: the clock starts now");
  r = sw({ tabs: ["life@z8"], fs: multi(true, false), seen: r.seen, now: T0 + 101 * G + 1 });
  assert.deepEqual(r.close, ["life@z8"], "gone for the grace on a machine that answers: closed");
});

test("a session list that could not be read closes nothing here — not even a tab whose job ended (its session may be there)", () => {
  const fs = { ...without(FS, "life", "pilot", "lab"), sessions_read: false };
  const r = sw({ tabs: ["life", "pilot", "lab"], fs, seen: { life: T0 - 100 * G, pilot: T0 - 100 * G, lab: T0 - 100 * G } });
  assert.deepEqual(r.close, [], "unknown is not ended");
  assert.equal(r.seen.life, T0);
});

test("a tab that came by itself stays through the grace after its project stops (a restart must not make it blink), then goes", () => {
  let r = sw({ tabs: [] });
  assert.deepEqual(r.linger, [], "while they are going the automatic tabs come from the list itself");
  assert.equal(r.seen.lab, T0, "every project going has its clock");
  const fs = without(FS, "lab", "life");
  r = sw({ tabs: [], fs, seen: r.seen, now: T0 + 10 });
  assert.deepEqual(r.linger, ["lab", "life"], "both stopped a moment ago: their automatic tabs linger");
  const l = A.list([], fs, {}, COORD, r.linger);
  console.log("lingering:", JSON.stringify(l));
  assert.deepEqual(l.tabs, ["lab", "life", "pilot"], "in their places, sorted with the going ones");
  assert.equal(l.auto.lab.linger, true); assert.equal(l.auto.pilot.linger, undefined);
  assert.equal(A.why(l.auto.lab), "nothing going any more");
  assert.deepEqual(A.list([], fs, { life: A.closing(FS, "life", COORD) }, COORD, r.linger).tabs, ["lab", "pilot"],
    "one he closed while it was going stays closed");
  assert.deepEqual(A.list(["life"], fs, {}, COORD, r.linger).tabs, ["life", "lab", "pilot"], "a hand tab is not listed twice");
  r = sw({ tabs: [], fs, seen: r.seen, now: T0 + G });
  assert.deepEqual(r.linger, [], "the grace is over: gone");
  assert.deepEqual(Object.keys(r.seen).sort(), ["pilot"], "and their clocks with them; only what is going or shown is tracked");
  assert.deepEqual(A.list([], fs, {}, COORD, r.linger).tabs, ["pilot"]);
  assert.notEqual(A.sig(A.list([], fs, {}, COORD, ["lab"])), A.sig(A.list([], fs, {}, COORD, [])), "a lingering tab that goes redraws the row");
});

// CFG-1478 (the user 2026-12-12: "a <project> tab was opened for no apparent reason"; "all i did was switching between desktops.
// maybe other desktops somehow leaked state into this deskop"): the clocks are the page's, not the desktop's — a hand tab of the
// desktop he left (a quiet project on his work desktop) was still in them, and the first look on the next desktop (Mixed) made it
// linger there as a tab that "came by itself". Measured on a test copy: Mixed → work → Mixed drew both of the work desktop's quiet
// hand tabs, marked automatic, on Mixed.
test("another desktop's hand tabs never linger here: switching drops their clocks — what is going, or lingers everywhere, stays", () => {
  const fs = without(FS, "lab");   // lab's job stopped a moment ago: its automatic tab lingers on every desktop
  const work = ["media", "safety", "pilot", "life"], mixed = ["robot", "life"];
  let r = sw({ tabs: work, fs, seen: { lab: T0 - 10 } });   // one look on the work desktop
  assert.deepEqual(r.linger, ["lab"]);
  const leak = sw({ tabs: mixed, fs, seen: r.seen, now: T0 + 10 });
  console.log("without the switch:", JSON.stringify(leak.linger));
  assert.deepEqual(leak.linger, ["lab", "media", "safety"], "the bug as measured: the work desktop's quiet hand tabs linger on Mixed");
  const s = A.switched(r.seen, r.linger, work, mixed, fs, COORD);
  console.log("switched:", JSON.stringify(s));
  assert.deepEqual(Object.keys(s.seen).sort(), ["lab", "life", "pilot"],
    "safety and media (the work desktop's, quiet) are forgotten; pilot is going, life is Mixed's too, lab lingers everywhere");
  assert.deepEqual(s.linger, ["lab"], "what lingered still lingers until the next look");
  r = sw({ tabs: mixed, fs, seen: s.seen, now: T0 + 10 });
  assert.deepEqual(r.linger, ["lab"], "the next look on Mixed: none of the work desktop's tabs");
  assert.deepEqual(A.list(mixed, fs, {}, COORD, r.linger).tabs, ["robot", "life", "lab", "pilot"], "no safety, no media on Mixed");
  assert.deepEqual(A.switched(null, null, null, null, null, COORD), { seen: {}, linger: [] }, "the first load: nothing to forget");
});

test("why a tab is there, for its tooltip; the signature changes with the list", () => {
  assert.equal(A.why({ project: "life", sid: "31:s-31", jobs: [] }), "a live session");
  assert.equal(A.why({ project: "lab", sid: null, jobs: ["a"] }), "1 job running");
  assert.equal(A.why({ project: "pilot", sid: "21:s-21", jobs: ["a", "b", "c"] }), "a live session, 3 jobs running");
  const a = A.sig(A.list([], FS, {}, COORD)), b = A.sig(A.list([], FS, {}, COORD)), c = A.sig(A.list(["life"], FS, {}, COORD));
  console.log("sig:", a, "|", c);
  assert.equal(a, b); assert.notEqual(a, c, "a hand-opened tab is no longer automatic");
  assert.notEqual(a, A.sig(A.list([], FS, { life: A.closing(FS, "life", COORD) }, COORD)));
});
