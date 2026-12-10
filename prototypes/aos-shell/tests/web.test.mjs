// What a Website widget shows (UN-094, CFG-1230): the site in its frame, or — when the site refuses to be framed and the
// AFOS frames extension is off — one line, and Chrome opens the address by itself at most once per address entered
// (Q-1230 7: "never a loop of tabs"). static/web.js is pure; node --test prototypes/aos-shell/tests/web.test.mjs
// (tests/test_web_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const W = createRequire(import.meta.url)("../static/web.js");
const HA = "http://10.0.0.5:8123";
const PRESETS = { ha: { name: "Home Assistant", url: HA } };
const refused = { frame: "refused", title: "Home Assistant", why: "X-Frame-Options: SAMEORIGIN" };

test("with the AFOS frames extension every site shows in its frame, without asking anyone", () => {
  for (const site of [undefined, refused, { frame: "ok" }, { frame: "unreachable" }]) {
    const d = W.decide({ url: HA, ext: true, site });
    assert.deepEqual(d, { show: "frame", open: false, note: "" });
  }
});

test("without it: the site's own verdict — wait for it, show it, or one line and Chrome", () => {
  console.log("waiting:", W.decide({ url: HA, ext: undefined }).note, "|", W.decide({ url: HA, ext: false }).note);
  assert.equal(W.decide({ url: HA, ext: undefined }).show, "wait");
  assert.equal(W.decide({ url: HA, ext: false }).show, "wait");                  // the check has not answered yet
  assert.deepEqual(W.decide({ url: HA, ext: false, site: { frame: "ok" } }), { show: "frame", open: false, note: "" });
  assert.deepEqual(W.decide({ url: HA, ext: false, site: { frame: "unreachable" } }), { show: "frame", open: false, note: "" });
  const d = W.decide({ url: HA, ext: false, site: refused, name: "Home Assistant" });
  console.log("refused, first time:", d.note);
  assert.equal(d.show, "note"); assert.equal(d.open, true);
  assert.match(d.note, /^Opening Home Assistant in a Chrome tab — .*AFOS frames extension/);   // what happens first: a cut line keeps it
  assert.doesNotMatch(d.note, /\n/);   // one line
});

test("Chrome opens by itself at most once per address entered — never again on a redraw or a reload", () => {
  const after = W.decide({ url: HA, ext: false, site: refused, name: "Home Assistant", opened: HA });
  const tried = W.decide({ url: HA, ext: false, site: refused, name: "Home Assistant", tried: true });
  console.log("already opened:", after.note, "| tried and failed:", tried.note);
  assert.equal(after.open, false); assert.match(after.note, /^Home Assistant opened in a Chrome tab.*↗/);
  assert.equal(tried.open, false); assert.match(tried.note, /↗ opens it in Chrome/);
  // another address in the same widget may open once more
  assert.equal(W.decide({ url: HA + "/lovelace/1", ext: false, site: refused, opened: HA }).open, true);
});

test("the header: a preset's own name on its own site, else the page title, else the host", () => {
  assert.equal(W.presetOf(HA, PRESETS), "ha");
  assert.equal(W.presetOf(HA + "/lovelace/0?x=1", PRESETS), "ha");
  assert.equal(W.presetOf("https://10.0.0.5:8123", PRESETS), null);   // another origin
  assert.equal(W.presetOf("not a url", PRESETS), null);
  assert.equal(W.label(HA + "/config", { title: "Overview – Home Assistant" }, PRESETS), "Home Assistant");
  assert.equal(W.label("https://www.google.at/", { title: "Google" }, PRESETS), "Google");
  assert.equal(W.label("https://www.orf.at/news", null, PRESETS), "www.orf.at");
  assert.equal(W.label("https://www.orf.at/news", { title: "   " }, PRESETS), "www.orf.at");
});

test("website widget ids", () => {
  assert.ok(W.isWeb("web-1") && W.isWeb("web-12"));
  for (const k of ["web", "web:ha", "empty-1", "web-", "xweb-1", null]) assert.ok(!W.isWeb(k), String(k));
});
