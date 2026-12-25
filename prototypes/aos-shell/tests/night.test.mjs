// CFG-1259 (UN-111: care, loop, AFK and DND made intuitive) and CFG-1269 (UN-118: usage, the CRI ring, long-running tasks):
// static/night.js is the pure half of the moon, the account chip, the session tabs' ↻▾ ☾ badge and ring, and the top line —
// what each shows and says, and the whole-message lines its controls type (the server builds and checks them again).
// node --test prototypes/aos-shell/tests/night.test.mjs (tests/test_night_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const N = createRequire(import.meta.url)("../static/night.js");

test("the context ring's four CRI colours match the console's statusline (CFG-1242)", () => {
  const got = Object.fromEntries([0, 49, 50, 59, 60, 79, 80, 100].map((p) => [p, N.band(p)]));
  console.log("bands:", JSON.stringify(got));
  assert.deepEqual(got, { 0: "green", 49: "green", 50: "yellow", 59: "yellow", 60: "orange", 79: "orange", 80: "red", 100: "red" });
  const r = N.ring(25);
  console.log("ring 25 %:", JSON.stringify(r));
  assert.ok(Math.abs(r.dash[0] - r.c / 4) < 1e-9 && Math.abs(r.dash[0] + r.dash[1] - r.c) < 1e-9);
  assert.deepEqual(N.ring(-5).dash[0], 0); assert.ok(Math.abs(N.ring(150).dash[0] - N.ring(100).c) < 1e-9);
  assert.equal(N.ringTitle({ pct: 63, used_k: 630, size: 1000000 }), "context 63 % · 630k tokens used of 1000k");
  assert.equal(N.ringTitle({ pct: 52, used_k: null, size: null }), "context 52 %");
});

test("the account chip's one status symbol: DND, else AFK, else care, else none", () => {
  const fs = (dnd, afk, care) => ({ dnd: { on: dnd }, afk: { on: afk }, care: care ? { state: "active", threshold: 80, scope: [] } : null });
  const keys = [fs(true, true, true), fs(false, true, true), fs(false, false, true), fs(false, false, false)].map((x) => N.status(x).key);
  console.log("status keys:", keys.join(", "), "|", N.status(fs(true, true, true)).title);
  assert.deepEqual(keys, ["dnd", "afk", "care", "none"]);
  assert.match(N.status(fs(true, true, true)).title, /Do not disturb.*AFK.*care/s);
  assert.equal(N.status(null).key, "none");
});

test("the weekly window: the bar's colour bands as the statusline's 7-day segment, and its words", () => {
  const got = [0, 49, 50, 60, 70, 80].map(N.weekBand);
  console.log("week bands:", got.join(" "));
  assert.deepEqual(got, ["green", "green", "cyan", "orange", "yellow", "red"]);
  const t = N.weekTitle({ alias: "ultra", pct: 90, clock: "Dec 8 21:59", countdown: "4d 18h", expected: 32, ahead: true });
  console.log("week title:", t);
  assert.equal(t, "ultra · 90 % of the 7-day window · resets Dec 8 21:59 (in 4d 18h) · ahead of pace: 32 % expected by now");
  assert.match(N.weekTitle({ alias: "max", pct: 10, clock: "Dec 10 20:00", countdown: "6d", expected: 30, ahead: false }), /behind pace/);
  assert.equal(N.weekTitle(null), "no weekly window known (cswap's status is missing)");
  // CFG-1291: the 5-hour window, for accounts that have one
  assert.equal(N.fiveTitle({ pct: 18, clock: "21:59", countdown: "3h 58m" }), "18 % of the 5-hour window · resets 21:59 (in 3h 58m)");
  assert.equal(N.fiveTitle(null), "");
});

test("a tab's loop control: what it says on hover and the lines it types", () => {
  const on = { on: true, state: "active", left: "round 2 · 4 restart(s) left of 5" };
  console.log("loop on:", N.loopTitle(on), "| off:", N.loopTitle(null));
  assert.match(N.loopTitle(on), /^looping — round 2 · 4 restart\(s\) left of 5/);
  assert.match(N.loopTitle(on), /click: loop off/);
  assert.match(N.loopTitle(null), /click: loop until no work is left/);
  assert.match(N.loopTitle({ on: false, state: "ended", left: "loop ended: no work" }), /loop ended: no work/);
  assert.deepEqual(N.LOOP_MODES.map((m) => m.mode), ["on", "count", "until", "items", "off"]);
  const lines = [{ mode: "on" }, { mode: "off" }, { mode: "count", n: 3 }, { mode: "until", at: "06:30" }, { mode: "items", items: N.parseItems("cfg-1259, CFG-1269 cfg-1259") }].map(N.loopLine);
  console.log("loop lines:", lines.join(" | "));
  assert.deepEqual(lines, ["loop", "loop off", "loop 3", "loop 06:30", "loop CFG-1259 CFG-1269"]);
  for (const bad of [{ mode: "count", n: 0 }, { mode: "count", n: 100 }, { mode: "until", at: "24:00" }, { mode: "until", at: "6:3" }, { mode: "items", items: [] }, { mode: "x" }])
    assert.equal(N.loopLine(bad), null, JSON.stringify(bad));
});

test("care's line: scope and limit, as the fleet's `care [projects] [50-90]`", () => {
  assert.equal(N.careLine(true, [], ""), "care");
  assert.equal(N.careLine(true, ["alpha", "lab"], 80), "care alpha lab 80");
  assert.equal(N.careLine(false, ["alpha"], 80), "care off");
  assert.equal(N.careLine(true, [], 95), null); assert.equal(N.careLine(true, ["a b"], ""), null);
  // CFG-1458: the range starts at 50
  assert.equal(N.careLine(true, ["alpha"], 50), "care alpha 50"); assert.equal(N.careLine(true, [], "55"), "care 55");
  assert.equal(N.careLine(true, [], 49), null);
});

test("the moon: on while DND is on; its title says what a click does (its look: CFG-1383 below)", () => {
  const off = N.moon({ dnd: { on: false }, afk: { on: true }, care: null, sending: null });
  const on = N.moon({ dnd: { on: true }, afk: { on: true }, care: { state: "active", scope: [] }, sending: null });
  const busy = N.moon({ dnd: { on: false }, afk: { on: false }, care: null, sending: { done: false, lines: [{ line: "dnd", state: "sent" }, { line: "care", state: "waiting" }] } });
  console.log("moon:", JSON.stringify(off), JSON.stringify(on), JSON.stringify(busy));
  assert.equal(off.on, false); assert.match(off.title, /Good night.*do not disturb, AFK and care/i);
  assert.equal(on.on, true); assert.match(on.title, /Good morning|switch them off/i);
  assert.equal(busy.busy, true); assert.match(busy.title, /typing care/);
});

// CFG-1383, the DEV 2026-12-08 verbatim: "afk/dnd/care symbol top left: c a r e o f f should show sun instead of moon, d.n.d. ->
// symbol is red, a.f.k. -> symbol is yellow, both together: red" + "partial care: come up with something between sun and moon
// or half sun or idk what is most fitting". The shape says care, the colour says AFK and DND.
test("CFG-1383: the night control's symbol — sun, moon or a sun at the horizon by care; red for DND, yellow for AFK", () => {
  const LIVE = ["alpha", "lab"];   // the other live sessions here; cfg-agent-fleet is the Coordinator and the caretaker
  const sessions = (covered) => ({
    "cfg-agent-fleet": { live: true, care: false, caretaker: !!covered },
    ...Object.fromEntries(LIVE.map((n) => [n, { live: true, care: !!covered && covered.includes(n) }])),
    "eMotion@z8": { live: true, care: false, machine: "z8" },   // another machine's session: care here never covers it
    old: { live: false, care: false } });
  const care = (scope, state = "active") => ({ state, since: 1, owner: 11, project: "cfg-agent-fleet", threshold: 80, scope });
  const fs = (dnd, afk, c, covered) => ({ dnd: { on: dnd }, afk: { on: afk }, care: c, sessions: sessions(covered), coordinator: "cfg-agent-fleet" });
  const rows = [
    ["care off", fs(false, false, null), "sun", "normal"],
    ["care off, AFK", fs(false, true, null), "sun", "yellow"],
    ["care off, DND", fs(true, false, null), "sun", "red"],
    ["care off, AFK + DND", fs(true, true, null), "sun", "red"],
    ["care for every live session", fs(false, false, care([]), LIVE), "moon", "normal"],
    ["care for every live session, AFK + DND (good night)", fs(true, true, care([]), LIVE), "moon", "red"],
    ["care scoped to all live sessions", fs(false, false, care(["alpha", "lab"]), LIVE), "moon", "normal"],
    ["partial care: alpha only, lab runs too", fs(false, false, care(["alpha"]), ["alpha"]), "dusk", "normal"],
    ["partial care, AFK", fs(false, true, care(["alpha"]), ["alpha"]), "dusk", "yellow"],
    ["partial care, DND", fs(true, false, care(["alpha"]), ["alpha"]), "dusk", "red"],
    ["care armed (starts once AFK is on)", fs(false, false, care([], "armed")), "sun", "normal"],
    ["no state yet", null, "sun", "normal"]];
  const got = rows.map(([name, x]) => { const s = N.symbol(x); return [name, s.icon, s.tone]; });
  console.log("night symbol:\n" + got.map((r) => r.join(" → ")).join("\n"));
  assert.deepEqual(got, rows.map(([name, , icon, tone]) => [name, icon, tone]));
  // a scope naming a session that is not live any more leaves no live session uncovered: full care
  assert.equal(N.symbol({ care: care(["gone"]), sessions: { "cfg-agent-fleet": { live: true, caretaker: true } }, coordinator: "cfg-agent-fleet" }).icon, "moon");
  // what it says: the care part and the AFK / DND part, in words
  const part = N.symbol(fs(false, true, care(["alpha"]), ["alpha"]));
  console.log("partial words:", part.words);
  assert.match(part.words, /care for alpha only — not lab/);
  assert.match(part.words, /AFK/);
  assert.match(N.symbol(fs(true, true, care([]), LIVE)).words, /care for every live session.*do not disturb and AFK/);
  assert.match(N.symbol(fs(false, false, null)).words, /care is off.*no DND, no AFK/);
  assert.match(N.symbol(fs(false, false, care([], "armed"))).words, /care is armed/);
  // the moon's title opens with that state, then what a click does
  const t = N.moon(fs(false, true, care(["alpha"]), ["alpha"])).title;
  console.log("title:", t);
  assert.match(t, /^Now: care for alpha only — not lab · AFK\nGood night/);
});

// CFG-1381, the DEV 2026-12-08 verbatim: "projects with active subproject sessions are not visible enough, i want the same golden
// border around the parent project but dashed line or some alternative."
test("CFG-1381: a parent whose sub-project has a live session — never one that is live itself", () => {
  const P = (name, parent, live) => ({ id: "project:" + name, name, parent: parent || null, live: live ? { status: "busy", state: "working" } : null });
  const projects = [P("work"), P("hushed", "work", true), P("pdp", "work"),
    P("life", null, true), P("kid", "life", true),                    // live itself: keeps its solid border
    P("eMotion"), P("eMotion.implementation", "eMotion"),                // nobody live
    P("deep"), P("mid", "deep"), P("leaf", "mid", true),              // a grandchild counts for both ancestors
    P("orphan", "nowhere", true),                                     // a parent the registry does not list
    P("loopa", "loopb"), P("loopb", "loopa", true)];                  // a cycle in the Parent column does not hang
  const got = N.subLive(projects);
  console.log("sub-live:", JSON.stringify(got));
  assert.deepEqual(got, ["work", "deep", "mid", "loopa"]);
  assert.deepEqual(N.subLive([]), []); assert.deepEqual(N.subLive(null), []);
});

test("the top line: long-running jobs and GPU leases, as the statusline names them", () => {
  const t = [{ kind: "job", label: "Voice batch alpha", pct: 5, detail: "IndexTTS-2", seq: null, done: false },
    { kind: "job", label: "ALP-2073 pass 2", pct: null, detail: null, seq: "2/4", done: false },
    { kind: "lease", project: "alpha", job: "voice-batch", amount: 8700, unit: "MiB", minutes: 20, queued: null },
    { kind: "lease", project: "lab", job: "train", amount: 12000, unit: "MiB", minutes: null, queued: 1 }].map(N.taskText);
  console.log("tasks:", t.join(" | "));
  assert.deepEqual(t, ["Voice batch alpha · 5 % · IndexTTS-2", "2/4 ALP-2073 pass 2 · …", "GPU · alpha voice-batch · 8.5 GiB · 20 min",
    "GPU queued #1 · lab train · 11.7 GiB"]);
});

// CFG-1402 (the DEV 2026-12-09: "they should appear right of infrastructure under the title Jobs, with up to three bars below,
// and the dropdown show the details"): the Jobs block's content — its title, at most three bars in the server's order, a
// "+n" only for the jobs beyond them, and every job's details for the dropdown
test("CFG-1402: Jobs — up to three bars in the given order, +n only beyond three, every job's details for the dropdown", () => {
  const job = (label, pct, extra = {}) => ({ kind: "job", label, pct, detail: null, seq: null, done: false, ...extra });
  const held = { kind: "lease", project: "alpha", job: "voice-batch", amount: 8700, unit: "MiB", minutes: 20, queued: null };
  const waits = (n) => ({ kind: "lease", project: "lab", job: "train" + n, amount: 12000, unit: "MiB", minutes: null, queued: n });
  const bars = (v) => v.bars.map((b) => `${b.state}:${b.fill}`);
  const rows = (v) => v.rows.map((r) => `${r.state}:${r.fill}:${r.gpu ? "gpu" : "-"}:${r.text}`);

  const none = N.jobs([]);
  console.log("0 jobs:", JSON.stringify(none));
  assert.deepEqual([none.head, none.more, none.empty, none.bars, none.rows, none.menuHead], ["Jobs", 0, true, [], [], "Jobs (0)"]);
  assert.match(none.title, /none/i); assert.match(none.none, /none/i);
  assert.deepEqual(N.jobs(null).bars, []); assert.equal(N.jobs(undefined).head, "Jobs");

  const one = N.jobs([job("Voice batch alpha", 5, { detail: "IndexTTS-2" })]);
  console.log("1 job:", one.head, bars(one), rows(one));
  assert.equal(one.head, "Jobs", "no +0 when it is the only one");
  assert.deepEqual([one.more, one.empty, bars(one), rows(one)], [0, false, ["run:5"], ["run:5:-:Voice batch alpha · 5 % · IndexTTS-2"]]);
  assert.match(one.title, /click: the details/);

  const two = N.jobs([job("Voice batch alpha", 40), waits(1)]);   // running, then a queued lease: an empty bar, dim
  console.log("2 jobs:", two.head, bars(two));
  assert.deepEqual([two.head, bars(two)], ["Jobs", ["run:40", "queued:0"]]);
  assert.deepEqual(rows(two), ["run:40:-:Voice batch alpha · 40 %", "queued:0:gpu:GPU queued #1 · lab train1 · 11.7 GiB"]);

  // three: a held lease is a full bar (the card is held), a job just done is full, as today's "done"
  const three = N.jobs([held, job("Render cover", 100, { done: true }), job("ALP-2073 pass 2", null, { seq: "2/4" })]);
  console.log("3 jobs:", three.head, bars(three), rows(three));
  assert.deepEqual([three.head, three.more, bars(three)], ["Jobs", 0, ["held:100", "done:100", "run:0"]]);
  assert.deepEqual(three.rows.map((r) => r.text), ["GPU · alpha voice-batch · 8.5 GiB · 20 min", "Render cover · done", "2/4 ALP-2073 pass 2 · …"]);

  // many: the first three as bars in the given order, "+n" for the rest; the dropdown lists them all, in the same order
  const ts = [job("A", 75), job("B", 40), held, waits(1), waits(2), job("C", null, { done: true })];
  const many = N.jobs(ts);
  console.log("6 jobs:", many.head, bars(many), many.rows.map((r) => r.text).join(" | "));
  assert.deepEqual([many.head, many.more, many.empty, many.menuHead], ["Jobs +3", 3, false, "Jobs (6)"]);
  assert.deepEqual(bars(many), ["run:75", "run:40", "held:100"]);
  assert.deepEqual(many.rows.map((r) => r.text), ts.map(N.taskText));
  assert.deepEqual(many.rows.map((r) => r.state), ["run", "run", "held", "queued", "queued", "done"]);
  assert.equal(N.jobs(ts.slice(0, 4)).head, "Jobs +1");

  // a progress outside 0..100 is clamped; a lease carries the GPU glyph, a job does not
  assert.deepEqual(bars(N.jobs([job("x", 140), job("y", -3)])), ["run:100", "run:0"]);
  assert.deepEqual(N.jobs([held, job("z", 1)]).rows.map((r) => [r.kind, r.gpu]), [["lease", true], ["job", false]]);
});

test("parked decisions: the badge's count and its words; a confidential one is a count only", () => {
  const list = [{ id: "Q-ALPHA-1", text: "which voice for the gap?" }, { id: null, text: null }];
  console.log("parked:", N.parkedTitle(list));
  assert.equal(N.parkedTitle(list), "2 parked decisions — asked one by one when DND ends or the user is back: Q-ALPHA-1 which voice for the gap?; (confidential)");
  assert.equal(N.parkedTitle([]), "");
});

test("CFG-1531: a session in a worktree carries 'worktree: <name>' (its branch when known) on its tab and pane; none otherwise", () => {
  const a = N.worktree({ name: "slice-1", branch: "wt/slice-1" }), b = N.worktree({ name: "gone", branch: null });
  console.log("worktree badge:", JSON.stringify(a), JSON.stringify(b));
  assert.equal(a.text, "worktree: slice-1");
  assert.match(a.title, /git worktree slice-1 on branch wt\/slice-1/);
  assert.match(a.title, /not the project's main checkout/);
  assert.equal(b.text, "worktree: gone");
  assert.doesNotMatch(b.title, /branch/);
  assert.equal(N.worktree(null), null);
  assert.equal(N.worktree(undefined), null);
  const c = N.worktree({ name: null, branch: null });   // a confidential session: that it runs in one, never the names
  assert.equal(c.text, "worktree");
  assert.doesNotMatch(c.title, /null|branch/);
});

test("CFG-1751 (Q-1751-ROUTE: 'Caretaker when care is on'): a web-tab line goes to the live caretaker while care is on, else to the Coordinator", () => {
  const coord = "cfg-agent-fleet";
  const fs = (care, sessions) => ({ coordinator: coord, care, sessions });
  const on = { state: "active", project: "fleet-care", threshold: 80, scope: [] };
  const live = { live: true, caretaker: true }, off = { live: false };
  const cases = {
    careOnLive: N.lineTo(fs(on, { [coord]: { live: true }, "fleet-care": live }), coord),
    careOff: N.lineTo(fs(null, { [coord]: { live: true }, "fleet-care": { live: true } }), coord),
    armed: N.lineTo(fs({ ...on, state: "armed" }, { "fleet-care": live }), coord),
    notLive: N.lineTo(fs(on, { [coord]: { live: true }, "fleet-care": off }), coord),
    absent: N.lineTo(fs(on, { [coord]: { live: true } }), coord),
    localOverRemote: N.lineTo(fs(on, { "fleet-care": live, "fleet-care@nuc": { live: true } }), coord),
    onlyRemote: N.lineTo(fs(on, { "fleet-care": off, "fleet-care@nuc": { live: true } }), coord),
    twoRemotes: N.lineTo(fs(on, { "fleet-care@nuc": { live: true }, "fleet-care@z8": { live: true } }), coord),
    deadRemote: N.lineTo(fs(on, { "fleet-care@nuc": { live: false } }), coord),
    otherPrefix: N.lineTo(fs(on, { "fleet-care-x@nuc": { live: true } }), coord),
    coordIsCaretaker: N.lineTo(fs({ ...on, project: coord }, { [coord]: { live: true, caretaker: true } }), coord),
    noFs: N.lineTo(null, coord),
  };
  console.log("line targets:", JSON.stringify(Object.fromEntries(Object.entries(cases).map(([k, v]) => [k, v.to]))));
  assert.deepEqual(cases.careOnLive, { to: "fleet-care", caretaker: true });
  assert.deepEqual(cases.careOff, { to: coord, caretaker: false });
  assert.deepEqual(cases.armed, { to: coord, caretaker: false });
  assert.deepEqual(cases.notLive, { to: coord, caretaker: false });
  assert.deepEqual(cases.absent, { to: coord, caretaker: false });
  assert.deepEqual(cases.localOverRemote, { to: "fleet-care", caretaker: true });
  assert.deepEqual(cases.onlyRemote, { to: "fleet-care@nuc", caretaker: true });
  assert.deepEqual(cases.twoRemotes, { to: coord, caretaker: false });
  assert.deepEqual(cases.deadRemote, { to: coord, caretaker: false });
  assert.deepEqual(cases.otherPrefix, { to: coord, caretaker: false });
  assert.deepEqual(cases.coordIsCaretaker, { to: coord, caretaker: false });
  assert.deepEqual(cases.noFs, { to: coord, caretaker: false });
  // the toast and the refusal name the session the line went to, never "the Coordinator" when it went elsewhere
  const care = N.lineSaid("fleet-care", true, " — about the page you are viewing"), home = N.lineSaid(coord, false, "");
  const refused = N.lineRefused("fleet-care", true, "waits for your answer"), refusedHome = N.lineRefused(coord, false, "waits for your answer");
  console.log("said:", care, "|", home, "|", refused, "|", refusedHome);
  assert.equal(care, "Sent to the caretaker fleet-care — about the page you are viewing; its answer comes in its tab");
  assert.equal(home, "Sent to the Coordinator; its answer comes in its tab");
  assert.equal(refused, `Not sent — waits for your answer. The line waits in fleet-care's tab with "send again"`);
  assert.equal(refusedHome, `Not sent — waits for your answer. The line waits in the Coordinator's tab with "send again"`);
  assert.doesNotMatch(care + refused, /Coordinator/);
});
