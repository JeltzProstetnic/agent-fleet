// The taskbar icon's loading cue (static/launchcue.js, CFG-1729; the user 2026-12-23: "applications started through the bottom afos
// taskbar dont get a loading indication visually on the taskbar icon"): from the click until the app is reported running — a
// docked LibreOffice document until its window was found — or a timeout, which says the app did not start.
// node --test prototypes/aos-shell/tests/launchcue.test.mjs (tests/test_launchcue_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/launchcue.js");
const writer = { id: "app:bbbbbbbbbbbb", name: "Writer", running: false, win: null };
const apps = (running) => ({ pinned: [{ ...writer, running }], start: [{ id: "app:cccccccccccc", name: "Calc", running }], running: [] });

test("the cue starts at the click and is keyed like the button (its running window, else its id)", () => {
  const p = {};
  assert.equal(C.begin(p, writer, 1000), "app:bbbbbbbbbbbb");
  assert.ok(C.on(p, "app:bbbbbbbbbbbb"));
  assert.equal(C.begin(p, { id: "app:aaaaaaaaaaaa", name: "Chrome", running: true, win: "win:42" }, 1000), "win:42");
  assert.ok(C.on(p, "win:42") && !C.on(p, "app:aaaaaaaaaaaa"));
});

test("a plain launch waits until the list reports the app running", () => {
  const p = {};
  const k = C.begin(p, writer, 1000);
  C.answer(p, k, writer, { ok: true });
  assert.deepEqual(C.settle(p, apps(false), [], 2000), { done: [], failed: [] });
  assert.ok(C.on(p, k), "still starting");
  assert.deepEqual(C.settle(p, apps(true), [], 3000), { done: [k], failed: [] });
  assert.ok(!C.on(p, k));
});

test("a Start-menu entry waits for its own running flag too", () => {
  const p = {}, calc = { id: "app:cccccccccccc", name: "Calc", running: false };
  const k = C.begin(p, calc, 0);
  C.answer(p, k, calc, { ok: true });
  assert.deepEqual(C.settle(p, apps(true), [], 10).done, [k]);
});

test("no answer of running within the timeout: the cue ends and the app is named as not started", () => {
  const p = {};
  const k = C.begin(p, writer, 1000);
  C.answer(p, k, writer, { ok: true });
  assert.deepEqual(C.settle(p, apps(false), [], 1000 + C.TIMEOUT_MS - 1).failed, []);
  assert.deepEqual(C.settle(p, apps(false), [], 1000 + C.TIMEOUT_MS), { done: [], failed: [{ key: k, name: "Writer" }] });
  assert.ok(!C.on(p, k));
  assert.equal(C.message("Writer"), "Writer did not start");
  assert.equal(C.TIMEOUT_MS, 60000);
});

test("a call still in flight times out as well", () => {
  const p = {};
  C.begin(p, writer, 0);
  assert.equal(C.settle(p, apps(true), [], 10).done.length, 0, "no answer yet: the list's running flag of an earlier window decides nothing");
  assert.equal(C.settle(p, apps(false), [], C.TIMEOUT_MS).failed.length, 1);
});

test("nothing to wait for: a refused launch, a window brought forward, a tray or system icon, Chrome docked", () => {
  for (const [x, r] of [[writer, { ok: false }], [writer, { ok: true, docked: { kind: "office", key: "lo-1" } }],
    [{ id: "app:aaaaaaaaaaaa", name: "Chrome", running: true, win: "win:42" }, { ok: true }],
    [{ id: "win:42", name: "chrome" }, { ok: true }], [{ id: "tray:0123456789ab", name: "Telegram" }, { ok: true }],
    [{ id: "sys:volume", name: "Volume" }, { ok: true }], [{ id: "app:aaaaaaaaaaaa", name: "Chrome", running: false }, { ok: true, dock: { blank: true } }],
    [{ id: "app:aaaaaaaaaaaa", name: "Chrome", running: false }, { ok: true, dock: { urls: ["https://a.example/"] } }], [writer, null]]) {
    const p = {};
    const k = C.begin(p, x, 0);
    C.answer(p, k, x, r);
    assert.ok(!C.on(p, k), JSON.stringify([x, r]));
  }
});

test("a LibreOffice app docked in the chat waits for its document's window", () => {
  const p = {};
  const k = C.begin(p, writer, 0);
  C.answer(p, k, writer, { ok: true, dock: { office: "lo-3", name: "Untitled 1", place: "chat" } });
  assert.deepEqual(C.settle(p, apps(true), [], 100).done, [], "the taskbar's running flag is not the docked window");
  assert.deepEqual(C.settle(p, apps(false), [{ key: "lo-3", ready: false }], 200).done, []);
  assert.deepEqual(C.settle(p, apps(false), [{ key: "lo-2", ready: true }, { key: "lo-3", ready: true }], 300).done, [k]);
});

test("CFG-1507 C3: a LibreOffice app of the taskbar opens the embedded office's new-document dialog — nothing to wait for", () => {
  const p = {};
  const k = C.begin(p, writer, 0);
  C.answer(p, k, writer, { ok: true, office: { kind: "writer" } });
  assert.ok(!C.on(p, k), "the dialog is the feedback; no Windows app is started, so the running flag would never come");
});

test("settle copes with a missing list (PC off, nothing loaded yet)", () => {
  const p = {};
  const k = C.begin(p, writer, 0);
  C.answer(p, k, writer, { ok: true });
  assert.deepEqual(C.settle(p, null, null, 10), { done: [], failed: [] });
  assert.deepEqual(C.settle(p, {}, undefined, 10), { done: [], failed: [] });
});
