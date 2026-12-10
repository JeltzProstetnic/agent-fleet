// CFG-1289 (UN-122): static/pstate.js is the pure half of each persona's accumulated session state — the urgency order
// (Q-1289-ONEDOT), the cut at 6 dots and "+N" (Q-1289-OVERFLOW), the collapsed dot's state, which waiting question a click
// on a "?" opens next (Q-1289-MULTIQ: the one waited on longest, then the next), the hover text, and the badge's default
// per kind of layout (Q-1289-LAYOUTS). node --test prototypes/aos-shell/tests/pstate.test.mjs (tests/test_pstate_js.py).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/pstate.js");
const d = (project, state, since = null, extra = {}) => ({ kind: "session", project, state, since, why: null, ...extra });

test("the urgency order and the colours the DEV gave (Q-1289-COLOURS, Q-1289-ONEDOT)", () => {
  assert.deepEqual(P.URGENCY, ["error", "question", "gpu", "restarting", "working", "idle", "off", "unloaded"]);
  assert.deepEqual(P.URGENCY.map(P.rank), [0, 1, 2, 3, 4, 5, 6, 7]);
  assert.equal(P.rank("nonsense"), 8);
  const words = Object.fromEntries(P.URGENCY.map((s) => [s, P.word(s)]));
  console.log("state words:", JSON.stringify(words));
  assert.deepEqual(words, { error: "error", question: "waiting at a question", gpu: "waiting for the GPU", restarting: "restarting",
    working: "working", idle: "idle", off: "off", unloaded: "unloaded" });
});

test("dots sort most urgent first, questions the longest-waited first (Q-1289-OVERFLOW)", () => {
  const dots = [d("a", "idle"), d("b", "question", 200), d("c", "working"), d("d", "error"), d("e", "question", 100), d("f", "gpu"), d("g", "unloaded"), d("h", "off"), d("i", "restarting")];
  const got = P.sort(dots).map((x) => x.project).join("");
  console.log("sorted:", got);
  assert.equal(got, "debfic" + "ahg");
  assert.notEqual(P.sort(dots), dots, "a copy: the server's order is not changed in place");
});

test("at most 6 dots per face, then +N (Q-1289-OVERFLOW); fewer show all", () => {
  const nine = ["error", "question", "gpu", "restarting", "working", "idle", "idle", "off", "unloaded"].map((s, i) => d("p" + i, s));
  const c = P.cut(nine);
  console.log("cut 9:", c.shown.map((x) => x.state).join(","), "+", c.more);
  assert.deepEqual(c.shown.map((x) => x.state), ["error", "question", "gpu", "restarting", "working", "idle"]);
  assert.equal(c.more, 3);
  assert.deepEqual(P.cut(nine.slice(0, 6)), { shown: P.sort(nine.slice(0, 6)), more: 0 });
  assert.deepEqual(P.cut([]), { shown: [], more: 0 });
  assert.equal(P.cut(nine, 2).more, 7);
});

test("the one accumulated dot shows the most urgent state (Q-1289-ONEDOT); none = off", () => {
  assert.equal(P.worst([d("a", "idle"), d("b", "working"), d("c", "gpu")]), "gpu");
  assert.equal(P.worst([d("a", "idle"), d("b", "question"), d("c", "error")]), "error");
  assert.equal(P.worst([]), "off");
  const personas = { "persona:coordinator": { dots: [d("a", "idle"), d("b", "question", 5)] }, "persona:companion": { dots: [d("c", "working")] }, "persona:x": { dots: [] } };
  const all = P.all(personas);
  console.log("all:", all.map((x) => x.project + ":" + x.state).join(" "));
  assert.deepEqual(all.map((x) => x.project), ["b", "c", "a"]);
  assert.equal(P.worst(all), "question");
});

test("a click on a ? opens the question waited on longest, each further click the next (Q-1289-MULTIQ)", () => {
  const dots = [d("late", "question", 300), d("idle", "idle"), d("early", "question", 100), d("mid", "question", 200), d("nots", "question", null)];
  assert.deepEqual(P.questions(dots).map((x) => x.project), ["early", "mid", "late", "nots"], "no time known: last");
  assert.equal(P.next(dots, null), "early");
  assert.equal(P.next(dots, "early"), "mid");
  assert.equal(P.next(dots, "mid"), "late");
  assert.equal(P.next(dots, "late"), "nots");
  assert.equal(P.next(dots, "nots"), "early", "round again");
  assert.equal(P.next(dots, "gone"), "early", "the one opened last was answered meanwhile: from the start");
  assert.equal(P.next([d("a", "idle")], null), null);
  const one = [d("only", "question", 1)];
  assert.equal(P.next(one, "only"), "only");
});

test("the hover lists every session with its state (Q-1289-OVERFLOW), the brain dots by their brain", () => {
  const now = 1000;
  const t = P.title([d("waity", "question", now - 125), d("cfg-agent-fleet", "idle"), d("alpha", "error", null, { why: "Voice batch exited 2" }),
    { kind: "brain", label: "LM Studio (this PC)", state: "unloaded", project: null, since: null, why: null },
    { kind: "brain", label: "LM Studio (this PC)", state: "gpu", project: null, since: null, why: "waiting for the GPU (queue #2)" }], now);
  console.log("title:\n" + t);
  assert.deepEqual(t.split("\n"), ["alpha · error · Voice batch exited 2", "waity · waiting at a question · asked 2 min ago",   // in the dots' order
    "LM Studio (this PC) · waiting for the GPU · waiting for the GPU (queue #2)", "cfg-agent-fleet · idle", "LM Studio (this PC) · unloaded"]);
  assert.equal(P.title([], now), "no session");
  assert.equal(P.ago(now - 30, now), "just now"); assert.equal(P.ago(now - 3600 * 3, now), "3 h ago"); assert.equal(P.ago(null, now), "");
});

test("the badge starts as the small dot where the team is visible, as the larger badge where it is not (Q-1289-LAYOUTS)", () => {
  assert.equal(P.defaultExpanded(true), false);
  assert.equal(P.defaultExpanded(false), true);
  assert.equal(P.badgeKey(true), "aos.badge2.team"); assert.equal(P.badgeKey(false), "aos.badge2.noteam");
  // the choice remembered: "on" = the larger badge, "off" = the dot; an older CFG-1225 value (aos.badge.chat|nochat) still counts
  const store = (m) => ({ getItem: (k) => (k in m ? m[k] : null) });
  assert.equal(P.expanded(true, store({})), false); assert.equal(P.expanded(false, store({})), true);
  assert.equal(P.expanded(true, store({ "aos.badge2.team": "on" })), true);
  assert.equal(P.expanded(false, store({ "aos.badge2.noteam": "off" })), false);
  assert.equal(P.expanded(true, store({ "aos.badge.chat": "on" })), true, "CFG-1225's per-layout choice is kept");
  assert.equal(P.expanded(false, store({ "aos.badge.nochat": "off" })), false);
});

test("where the badge draws: top left, or the left end of AFOS's bottom bar for either taskbar choice (Q-1289-WEBTASK)", () => {
  assert.equal(P.inTaskbar("topleft"), false);
  assert.equal(P.inTaskbar("taskbar"), true);
  assert.equal(P.inTaskbar("taskbar-beside"), true);
  assert.equal(P.inTaskbar(undefined), false);
});
