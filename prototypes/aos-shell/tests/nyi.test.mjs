// Every specified-but-unbuilt control as a placeholder (CFG-1251, the DEV 2026-12-03 ~23:3x: "make the ui elements even if the
// functions are not yet implemented and show not yet implemented on clicks", "all not yet done ui plaeholders"):
// static/nyi.js is the one register of them — what each will do, its need, its backlog item — and the words a click answers.
// node --test prototypes/aos-shell/tests/nyi.test.mjs (tests/test_nyi_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { existsSync, readFileSync } from "node:fs";

const N = createRequire(import.meta.url)("../static/nyi.js");
// the owner's user needs and backlog live in the config repo, not in the public template: those two cross-checks run only where they exist
const ownerDoc = (rel) => { const u = new URL(rel, import.meta.url); return existsSync(u) ? readFileSync(u, "utf8") : null; };
const NEEDS = ownerDoc("../../../docs/agentic-os-user-needs.md");
const BACKLOG = ownerDoc("../../../backlog.md");

test("every placeholder says what it will do and names a need that exists", { skip: NEEDS === null && "owner user-needs doc absent (public template)" }, () => {
  const keys = Object.keys(N.ALL);
  console.log(`${keys.length} placeholders: ${keys.join(", ")}`);
  assert.ok(keys.length >= 50, `only ${keys.length} placeholders`);
  for (const [k, p] of Object.entries(N.ALL)) {
    assert.equal(typeof p.what, "string", k);
    assert.ok(p.what.length > 3, `${k}: no words for what it will do`);
    assert.match(p.need, /^UN-\d{3}$/, `${k}: need ${p.need}`);
    assert.ok(NEEDS.includes(`### ${p.need}:`), `${k}: ${p.need} is not a need in docs/agentic-os-user-needs.md`);
  }
});

test("a placeholder's backlog item, where it has one, is in the backlog", { skip: BACKLOG === null && "owner backlog absent (public template)" }, () => {
  const tasks = Object.values(N.ALL).filter((p) => p.task);
  console.log(`${tasks.length} with a backlog item: ${[...new Set(tasks.map((p) => p.task))].sort().join(", ")}`);
  for (const [k, p] of Object.entries(N.ALL)) {
    if (!p.task) continue;
    assert.match(p.task, /^CFG-\d{4}$/, `${k}: task ${p.task}`);
    assert.ok(BACKLOG.includes("`" + p.task + "`"), `${k}: ${p.task} is not in backlog.md`);
  }
});

test("a click answers: what it will do — not yet implemented (need · backlog item)", () => {
  console.log("repack:", N.message("repack"));
  console.log("power-shutdown:", N.message("power-shutdown"));
  assert.equal(N.message("repack"), `${N.ALL.repack.what} — not yet implemented (UN-084 · CFG-1207)`);
  assert.match(N.message("power-shutdown"), /not yet implemented \(UN-086 · CFG-1213\)$/);
  const bare = Object.keys(N.ALL).find((k) => !N.ALL[k].task);
  assert.ok(bare, "a placeholder without a backlog item");
  assert.equal(N.message(bare), `${N.ALL[bare].what} — not yet implemented (${N.ALL[bare].need})`);
});

test("{name} and {state} are filled in, and nothing in braces is left", () => {
  const m = N.message("persona-add", { name: "Rosa" });
  const s = N.message("task-status", { name: "CFG-1", state: "Review" });
  console.log("persona-add:", m, "| task-status:", s);
  assert.match(m, /^Rosa joins/);
  assert.match(s, /CFG-1.*Review/);
  for (const k of Object.keys(N.ALL)) assert.doesNotMatch(N.message(k, { name: "X", state: "Y" }), /[{}]/, k);
});

test("the top right, left to right: moon | minimize | re-pack | × (the DEV ~21:0x and ~23:3x)", () => {
  console.log("top right:", N.TOP_RIGHT.join(" | "));
  assert.deepEqual(N.TOP_RIGHT, ["moon", "minimize", "repack", "power"]);
  // CFG-1259 (UN-111, Q-AFOS-NIGHT): the moon is real now — good night in one click — so it is no placeholder any more
  assert.equal(N.ALL.moon, undefined, "the moon is still registered as a placeholder");
  assert.match(N.message("moon"), /not yet implemented/, "an unknown key still answers");
  assert.equal(N.ALL.minimize.greyed, true, "minimize is greyed in the browser (UN-086)");
  assert.equal(N.ALL.power.menu, true, "× opens the power menu (UN-086)");
  assert.deepEqual(N.GROUPS.power, ["power-shutdown", "power-restart", "power-sleep", "power-hibernate"]);
});

test("every group lists only registered placeholders, and each has a label", () => {
  const names = Object.keys(N.GROUPS);
  console.log("groups:", names.map((g) => `${g} ${N.GROUPS[g].length}`).join(", "));
  for (const g of ["power", "newTab", "templates", "mosaicModes", "picker", "entertainment", "people", "project", "person", "doc", "cal", "task"])
    assert.ok(N.GROUPS[g]?.length, `group ${g} missing`);
  for (const [g, keys] of Object.entries(N.GROUPS))
    for (const k of keys) { assert.ok(N.ALL[k], `${g}: ${k} is not registered`); assert.equal(typeof N.label(k), "string", `${g}: ${k}`); }
  assert.deepEqual(N.GROUPS.newTab.map(N.label), ["Person chat", "Mixed chat"]);   // Scratchpad is real since CFG-1713
});

test("the picker's Website and Home Assistant are real widgets now (CFG-1230); the chat's '+' Website and Project session too (CFG-1219)", () => {
  console.log("picker placeholders:", N.GROUPS.picker.join(", "));
  for (const k of ["pick-website", "pick-ha"]) {
    assert.equal(N.ALL[k], undefined, `${k} is still registered as a placeholder`);
    assert.ok(!N.GROUPS.picker.includes(k), `${k} is still in the picker's placeholders`);
  }
  assert.deepEqual(N.GROUPS.picker, ["pick-day", "pick-week", "pick-tasks", "pick-month", "pick-board", "pick-recent", "pick-topics", "pick-labels", "pick-folders"]);
  // real since CFG-1219 (static/chathead-ui.js, the "+" menu's fields); Scratchpad since CFG-1713 (static/pad-ui.js padNew)
  for (const k of ["newtab-website", "newtab-session", "newtab-scratchpad"]) {
    assert.equal(N.ALL[k], undefined, `${k} is still registered as a placeholder`);
    assert.ok(!N.GROUPS.newTab.includes(k), `${k} is still in the "+" menu's placeholders`);
  }
  assert.deepEqual(N.GROUPS.newTab, ["newtab-person", "newtab-mixed"]);
  for (const k of N.GROUPS.newTab) assert.equal(N.ALL[k].task, "CFG-1219", k);
});

test("the account panel's parts still to come (UN-115, CFG-1263) and the full audit log (UN-118, CFG-1272)", () => {
  console.log("account:", N.GROUPS.account.map(N.label).join(" | "), "| audit:", N.message("audit-full"));
  assert.deepEqual(N.GROUPS.account.map(N.label), ["Per-project preferences", "Platform profiles", "Profile documents", "Your vault", "Accounts and tokens"]);
  for (const k of N.GROUPS.account) assert.equal(`${N.ALL[k].need} ${N.ALL[k].task}`, "UN-115 CFG-1263", k);
  assert.match(N.message("audit-full"), /per desktop — not yet implemented \(UN-118 · CFG-1272\)$/);
});

test("an unknown key still answers, and says it is not built", () => {
  console.log("unknown:", N.message("no-such-thing"));
  assert.match(N.message("no-such-thing"), /not yet implemented/);
});
