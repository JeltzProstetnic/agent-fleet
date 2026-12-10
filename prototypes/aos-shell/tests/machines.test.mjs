// CFG-1321 (UN-129): static/machines.js is the pure half of sessions from several machines — the project behind a
// `project@machine` key, the chip on every session tab (one hue per machine), the grey case, the read-only reasons, the
// Start it ▾ targets and the 3–5 warning counted over both machines. Single-machine mode: every helper answers "nothing".
// node --test prototypes/aos-shell/tests/machines.test.mjs (tests/test_machines_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const M = createRequire(import.meta.url)("../static/machines.js");
const FS = {
  machines: { multi: true, this: "wsl", start_default: "wsl", list: [{ id: "wsl", label: "WSL", up: true, since: null }, { id: "z8", label: "Z8", up: true, since: null }] },
  sessions: { "cfg-agent-fleet": { live: true, machine: "wsl" }, lab: { live: true, machine: "wsl" }, "lab@z8": { live: true, machine: "z8" }, "notes@z8": { live: true, machine: "z8" } },
  live_total: 4, live_by_machine: { wsl: 2, z8: 2 },
};
const DOWN = { ...FS, machines: { ...FS.machines, list: [FS.machines.list[0], { id: "z8", label: "Z8", up: false, since: 1765232520 }] } };
const SINGLE = { machines: { multi: false }, sessions: { lab: { live: true } }, live_total: 1, live_by_machine: {} };

test("the project behind a key, and the machine a tab runs on", () => {
  assert.equal(M.project("lab@z8"), "lab"); assert.equal(M.project("lab"), "lab"); assert.equal(M.project("persona:companion"), "persona:companion");
  assert.equal(M.machineOf("lab@z8", FS), "z8"); assert.equal(M.machineOf("lab", FS), "wsl"); assert.equal(M.machineOf("life", FS), "wsl", "no session: this machine");
  assert.equal(M.machineOf("life@z8", FS), "z8", "a key of another machine with no session there yet");
  assert.equal(M.machineOf("lab", SINGLE), null);
});

test("a chip on EVERY session tab when there are machines, none in single-machine mode; one stable hue per machine", () => {
  const w = M.chip("cfg-agent-fleet", FS), z = M.chip("lab@z8", FS);
  console.log("chips:", JSON.stringify([w, z]));
  assert.deepEqual(w, { id: "wsl", label: "WSL", hue: M.hue("wsl") }); assert.deepEqual(z, { id: "z8", label: "Z8", hue: M.hue("z8") });
  assert.notEqual(w.hue, z.hue, "a distinct look per machine");
  assert.equal(M.hue("z8"), M.hue("z8"), "the same every time");
  assert.equal(M.chip("lab", SINGLE), null); assert.equal(M.chip("lab", null), null);
});

test("grey: the machine of a tab has not answered — since when; nothing when it answers or in single mode", () => {
  assert.equal(M.down("lab@z8", FS), null); assert.equal(M.down("lab", DOWN), null, "this machine is never down");
  const d = M.down("lab@z8", DOWN);
  assert.equal(d.label, "Z8"); assert.match(M.sinceText(d), /^Z8 has not answered since \d\d:\d\d$/);
  assert.equal(M.sinceText({ label: "Z8", since: null }), "Z8 has not answered");
  assert.equal(M.down("lab@z8", SINGLE), null);
});

test("why the input is off: unreachable, or a session outside tmux there (Q-1321-7); null when the user can type", () => {
  assert.equal(M.readonly({ live: { status: "busy" }, machine: "z8", machine_label: "Z8", reachable: true, drivable: true, readonly: null }, FS), null);
  const ro = M.readonly({ key: "loose@z8", live: { status: "idle" }, machine: "z8", machine_label: "Z8", reachable: true, drivable: false, readonly: "outside-tmux" }, FS);
  assert.equal(ro, "loose runs outside tmux on Z8 — read-only here, type in its terminal");
  const un = M.readonly({ key: "lab@z8", live: { status: "busy" }, machine: "z8", machine_label: "Z8", reachable: false, readonly: "unreachable" }, DOWN);
  assert.match(un, /^Z8 has not answered since \d\d:\d\d — input off until it does$/);
  assert.equal(M.readonly({ live: null, machine: "z8", readonly: "unreachable" }, DOWN), null, "no session: nothing to type into anyway");
  assert.equal(M.readonly({ live: { status: "idle" }, project: "x" }, SINGLE), null, "a local view without the fields: as today");
});

test("Start it ▾: the default machine, the others; a tab of another machine starts there", () => {
  assert.deepEqual(M.startTargets("life", FS), { def: "wsl", label: "WSL", others: [{ id: "z8", label: "Z8", up: true }] });
  assert.deepEqual(M.startTargets("life@z8", FS), { def: "z8", label: "Z8", others: [{ id: "wsl", label: "WSL", up: true }] });
  assert.equal(M.startTargets("life", { ...FS, machines: { ...FS.machines, start_default: "z8" } }).def, "z8", "after the move the default flips by config");
  assert.equal(M.startTargets("life", SINGLE), null, "single mode: the plain button as today");
  assert.equal(M.where("lab@z8", FS), " on Z8"); assert.equal(M.where("lab", FS), " on WSL"); assert.equal(M.where("lab", SINGLE), "");
});

test("the 3–5 warning counts both machines together (Q-1321-10); none at 5 or below, none in single mode under the limit", () => {
  assert.equal(M.warn(FS), null); assert.equal(M.warn({ ...FS, live_total: 5 }), null);
  const w = M.warn({ ...FS, live_total: 6, live_by_machine: { wsl: 2, z8: 4 } });
  console.log("warn:", w);
  assert.equal(w, "6 sessions run at once (2 on WSL, 4 on Z8) — more than 5 is a lot of context switching and token burn");
  assert.equal(M.warn({ ...SINGLE, live_total: 7 }), "7 sessions run at once — more than 5 is a lot of context switching and token burn");
  assert.equal(M.warn(null), null); assert.equal(M.warn({ ...FS, live_total: 4 }, 3), "4 sessions run at once (2 on WSL, 2 on Z8) — more than 3 is a lot of context switching and token burn");
});
