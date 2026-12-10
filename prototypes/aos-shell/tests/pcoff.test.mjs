// static/pcoff.js (CFG-1302 S1): the page's words for a PC that does not answer while AFOS runs on the Z8. /api/state and
// /api/apps carry `pc` ({id, label, up, since, why}); a PC action's answer carries it while the PC is off. Pure, no DOM.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";

const require = createRequire(import.meta.url);
const PcOff = require("../static/pcoff.js");

const OFF = { id: "wsl", label: "WSL", up: false, since: 1765350000, why: "ssh: connect to host wsl port 22: No route to host" };
const UP = { id: "wsl", label: "WSL", up: true, since: null, why: null };

test("off only when the PC's state says it has not answered", () => {
  assert.equal(PcOff.off(OFF), true);
  assert.equal(PcOff.off(UP), false);
  assert.equal(PcOff.off({ ...OFF, up: null }), false, "unknown before the first call: not off");
  assert.equal(PcOff.off(null), false);
  assert.equal(PcOff.off(undefined), false, "a single-machine AFOS carries no pc at all");
});

test("the note names the PC and since when, the short form is the two words", () => {
  const n = PcOff.note(OFF);
  assert.match(n, /^PC off — WSL has not answered since \d\d:\d\d$/);
  assert.equal(PcOff.note({ ...OFF, since: null }), "PC off — WSL has not answered");
  assert.equal(PcOff.note({ ...OFF, label: "", since: null }), "PC off — the PC has not answered");
  assert.equal(PcOff.note(UP), null);
  assert.equal(PcOff.note(null), null);
  assert.equal(PcOff.short(OFF), "PC off");
  assert.equal(PcOff.short(UP), null);
});

test("an action's toast: PC off when the answer says so, else the usual words", () => {
  assert.equal(PcOff.toast({ ok: false, pc: OFF }, "Chrome could not be started"), "PC off — WSL is not reachable");
  assert.equal(PcOff.toast({ ok: false, pc: UP }, "Chrome could not be started"), "Chrome could not be started");
  assert.equal(PcOff.toast({ ok: false }, "No player answered"), "No player answered");
  assert.equal(PcOff.toast(null, "x"), "x");
  assert.equal(PcOff.toast({ ok: false, pc: { ...OFF, label: null } }, "x"), "PC off — the PC is not reachable");
});
