// What a lab widget shows (UN-128, CFG-1313): the brain = the display server's wall, the wiring = one tab per exported viewer,
// newest first, a new export a new tab by itself; with the display server off, one line. static/lab.js is pure;
// node --test prototypes/aos-shell/tests/lab.test.mjs (tests/test_lab_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const L = createRequire(import.meta.url)("../static/lab.js");
const BASE = "/lab/TOKEN/";
const V = (name, mtime) => ({ name, title: name.replace(/\.html$/, "").replace(/-/g, " "), mtime, url: BASE + "viewer/" + name });
const VIEWERS = [V("run237-creature-8k.html", 300), V("run115-criticality-viewer.html", 200), V("run115-substrate-viewer.html", 100)];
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
  assert.equal(L.pick(VIEWERS, null), "run237-creature-8k.html");
  assert.equal(L.pick(VIEWERS, "run115-substrate-viewer.html"), "run115-substrate-viewer.html");
  assert.equal(L.pick(VIEWERS, "gone.html"), "run237-creature-8k.html");   // a tab no longer there: the newest
  const more = [V("run240-new-export.html", 400), ...VIEWERS];
  assert.equal(L.tabs(more)[0].name, "run240-new-export.html");
  assert.equal(L.pick(more, "run115-substrate-viewer.html"), "run115-substrate-viewer.html");
  assert.deepEqual(L.show(UP, "lab-wiring-1", "run115-substrate-viewer.html"),
    { show: "frame", src: BASE + "viewer/run115-substrate-viewer.html", note: "" });
  assert.deepEqual(L.show(UP, "lab-wiring-1"), { show: "frame", src: BASE + "viewer/run237-creature-8k.html", note: "" });
});

test("the wiring with no export yet says so; off it says what the brain says", () => {
  const none = L.show({ ...UP, viewers: [] }, "lab-wiring-1");
  console.log("none:", none.note);
  assert.deepEqual(none, { show: "note", src: null, note: "No exported wiring viewer yet — a new export appears here as a tab by itself." });
  assert.deepEqual(L.show(OFF, "lab-wiring-1"), { show: "note", src: null, note: OFF.note });
});
