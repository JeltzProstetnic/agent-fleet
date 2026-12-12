// What a lab widget shows (UN-128, CFG-1313): the brain = the display server's wall, the wiring = one tab per exported viewer,
// newest first, a new export a new tab by itself; with the display server off, one line. static/lab.js is pure;
// node --test prototypes/aos-shell/tests/lab.test.mjs (tests/test_lab_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const L = createRequire(import.meta.url)("../static/lab.js");
const BASE = "/lab/TOKEN/";
const V = (name, mtime) => ({ name, title: name.replace(/\.html$/, "").replace(/-/g, " "), mtime, url: BASE + "viewer/" + name });
const VIEWERS = [V("wiring-creature.html", 300), V("wiring-criticality.html", 200), V("wiring-substrate.html", 100)];
const UP = { on: true, base: BASE, widgets: { "lab-brain-1": "brain", "lab-wiring-1": "wiring" }, up: true, note: null, viewers: VIEWERS };
const OFF = { ...UP, up: false, viewers: [], note: "Lab's display server is not running — the brain and the wiring show here again once it is back." };

test("the widget ids, their kinds and their names", () => {
  assert.equal(L.isLab("lab-brain-1"), true);
  assert.equal(L.isLab("lab-wiring-12"), true);
  for (const k of ["lab-evil-1", "web-1", "lab-brain-", "xlab-brain-1", null, 5]) assert.equal(L.isLab(k), false, String(k));
  assert.equal(L.kind("lab-wiring-3"), "wiring");
  assert.equal(L.kind("web-1"), null);
  assert.equal(L.title("lab-brain-2", { brain: "Rig brain", wiring: "Rig wiring" }), "Rig brain");   // the installation's name
  assert.equal(L.title("lab-wiring-1"), "Wiring");
});

test("the brain shows the wall through AFOS, or the one line while the display server is off", () => {
  assert.deepEqual(L.show(UP, "lab-brain-1"), { show: "frame", src: BASE, note: "" });
  const off = L.show(OFF, "lab-brain-1");
  console.log("off:", off.note);
  assert.deepEqual(off, { show: "note", src: null, note: OFF.note });
  assert.equal(L.show({ ...UP, up: undefined }, "lab-brain-1").show, "wait");   // not read yet: nothing drawn, no note
});

test("the wiring: the newest export first, the tab he picked kept, a new export a new tab without taking his tab", () => {
  assert.deepEqual(L.tabs(VIEWERS).map((t) => t.name), VIEWERS.map((v) => v.name));
  assert.deepEqual(L.tabs([...VIEWERS].reverse()).map((t) => t.name), VIEWERS.map((v) => v.name));   // by time, whatever the order sent
  assert.equal(L.pick(VIEWERS, null), "wiring-creature.html");
  assert.equal(L.pick(VIEWERS, "wiring-substrate.html"), "wiring-substrate.html");
  assert.equal(L.pick(VIEWERS, "gone.html"), "wiring-creature.html");   // a tab no longer there: the newest
  const more = [V("wiring-new-export.html", 400), ...VIEWERS];
  assert.equal(L.tabs(more)[0].name, "wiring-new-export.html");
  assert.equal(L.pick(more, "wiring-substrate.html"), "wiring-substrate.html");
  assert.deepEqual(L.show(UP, "lab-wiring-1", "wiring-substrate.html"),
    { show: "frame", src: BASE + "viewer/wiring-substrate.html", note: "" });
  assert.deepEqual(L.show(UP, "lab-wiring-1"), { show: "frame", src: BASE + "viewer/wiring-creature.html", note: "" });
});

test("the wiring with no export yet says so; off it says what the brain says", () => {
  const none = L.show({ ...UP, viewers: [] }, "lab-wiring-1");
  console.log("none:", none.note);
  assert.deepEqual(none, { show: "note", src: null, note: "No exported wiring viewer yet — a new export appears here as a tab by itself." });
  assert.deepEqual(L.show(OFF, "lab-wiring-1"), { show: "note", src: null, note: OFF.note });
});

test("the wiring shows only wiring-* viewers, not other exports", () => {
  const mixed = [V("wiring-creature.html", 400), V("run237-creature-8k.html", 300), V("wiring-topology.html", 200), V("run115-criticality-viewer.html", 100)];
  // tabs returns only wiring-* viewers, newest first
  const t = L.tabs(mixed);
  assert.deepEqual(t.map((v) => v.name), ["wiring-creature.html", "wiring-topology.html"]);
  // pick among wiring-* only: newest when no memory
  assert.equal(L.pick(mixed, null), "wiring-creature.html");
  // pick remembers a wiring-* tab
  assert.equal(L.pick(mixed, "wiring-topology.html"), "wiring-topology.html");
  // pick ignores a remembered non-wiring viewer, falls back to newest wiring
  assert.equal(L.pick(mixed, "run237-creature-8k.html"), "wiring-creature.html");
  // show renders the right wiring viewer
  const lab = { ...UP, viewers: mixed };
  assert.deepEqual(L.show(lab, "lab-wiring-1", "wiring-topology.html"),
    { show: "frame", src: BASE + "viewer/wiring-topology.html", note: "" });
  // with no wiring-* viewers at all (only other exports), the empty note appears
  const noWiring = [V("run237-creature-8k.html", 300), V("run115-criticality-viewer.html", 200)];
  assert.deepEqual(L.show({ ...UP, viewers: noWiring }, "lab-wiring-1"),
    { show: "note", src: null, note: L.NONE });
});
