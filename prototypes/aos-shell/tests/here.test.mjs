// static/here.js (CFG-1302 S2, Q-1302-7): the page's side of the fallback switch. /api/fleet-state carries `here`
// ({machine, switch, mode, since, reason, lost_since, z8_up, want, error}); a different `machine` than the page saw before
// means another AFOS answers at this address (the Z8 went away and the local one took over, or the way back) — the page
// reloads itself. While AFOS runs on the PC as the fallback the header says so, and when the Z8 answers again it offers
// the one click back. Pure, no DOM.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";

const require = createRequire(import.meta.url);
const Here = require("../static/here.js");

const LOCAL = { machine: "wsl", switch: true, mode: "local", since: 1765350060, reason: "auto", lost_since: 1765350000, z8_up: false, want: null, error: null };

test("switched: another machine answers at the same address — both known and different", () => {
  assert.equal(Here.switched("z8", "wsl"), true);
  assert.equal(Here.switched("wsl", "z8"), true, "the way back too");
  assert.equal(Here.switched("z8", "z8"), false);
  assert.equal(Here.switched(null, "z8"), false, "the first answer is adopted, not a switch");
  assert.equal(Here.switched("z8", null), false, "an answer without a machine says nothing");
  assert.equal(Here.switched("", ""), false);
});

test("no note on the Z8's own AFOS, none while the forward is in use", () => {
  assert.equal(Here.note(null), null);
  assert.equal(Here.note(undefined), null);
  assert.equal(Here.note({ machine: "z8", switch: false, mode: null }), null);
  assert.equal(Here.note({ ...LOCAL, mode: "z8" }), null);
  assert.equal(Here.note({ ...LOCAL, mode: null }), null, "a PC that never switched");
});

test("the fallback's note: on this PC since when the Z8 fell silent; the click only once the Z8 answers again", () => {
  const n = Here.note(LOCAL);
  assert.match(n.text, /^AFOS runs on this PC — the Z8 has not answered since \d\d:\d\d$/);
  assert.equal(n.button, null, "nothing to click while the Z8 is still silent (Q-1302-7: back by click, but only to a Z8 that is there)");
  const back = Here.note({ ...LOCAL, z8_up: true });
  assert.equal(back.text, "The Z8 is back.");
  assert.equal(back.button, Here.BUTTON);
  assert.equal(Here.BUTTON, "Return to the Z8");
  const nosince = Here.note({ ...LOCAL, lost_since: null, since: null });
  assert.equal(nosince.text, "AFOS runs on this PC — the Z8 has not answered");
  const cli = Here.note({ ...LOCAL, reason: "cli", lost_since: null });
  assert.match(cli.text, /^AFOS runs on this PC — the Z8 has not answered since \d\d:\d\d$/, "switched by hand: since the switch");
});

test("after the click: returning; a failed return says why and offers the click again only if the Z8 answers", () => {
  assert.deepEqual(Here.note({ ...LOCAL, z8_up: true, want: "z8" }), { text: "Returning to the Z8…", button: null });
  const err = Here.note({ ...LOCAL, z8_up: true, error: "the Z8's AFOS does not answer" });
  assert.equal(err.text, "Could not return to the Z8 — the Z8's AFOS does not answer");
  assert.equal(err.button, Here.BUTTON);
  assert.equal(Here.note({ ...LOCAL, z8_up: false, error: "x" }).button, null);
});
