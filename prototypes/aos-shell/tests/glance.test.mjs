// UN-121: the top row at a glance — static/glance.js is the pure half of the VRAM bar under Performance (CFG-1284), the
// machines' microdots under Infrastructure (CFG-1285), the version dots in Settings (CFG-1286) and Home's placeholder dots
// (CFG-1287): their colours and what each says on hover.
// node --test prototypes/aos-shell/tests/glance.test.mjs (tests/test_glance_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const G = createRequire(import.meta.url)("../static/glance.js");

test("the VRAM bar's colours are the CRI bands the DEV chose: green < 60, yellow 60–80, orange 80–90, red from 90", () => {
  const got = Object.fromEntries([0, 59.9, 60, 79.9, 80, 89.9, 90, 100].map((p) => [p, G.vramBand(p)]));
  console.log("vram bands:", JSON.stringify(got));
  assert.deepEqual(got, { 0: "green", 59.9: "green", 60: "yellow", 79.9: "yellow", 80: "orange", 89.9: "orange", 90: "red", 100: "red" });
  assert.equal(G.vramBand(null), "green");
});

test("the VRAM bar's hover: used/total GiB, load, temperature, each lease holder with its amount", () => {
  const v = { used: 14746, total: 24564, pct: 60.0, util: 37, temp: 52, leased: 8700, lease_pct: 35.4, lease_ok: true,
    holders: [{ project: "notes", job: "voice-batch", amount: 8700 }], queued: [{ project: "lab", job: "twin", amount: 12000 }] };
  const t = G.vramTitle(v);
  console.log(t);
  assert.match(t, /^VRAM 14\.4 of 24\.0 GiB in use \(60 %\)/, "an old single-card answer (no label) reads as before");
  assert.match(t, /GPU load 37 % · 52 °C/);
  assert.match(t, /fleet jobs' lease \(gpu:wsl-4090\), the tick: 8\.5 GiB/);
  assert.match(t, /notes · voice-batch · 8\.5 GiB/);
  assert.match(t, /waiting: lab · twin · 11\.7 GiB/);
  assert.match(G.vramTitle({ ...v, holders: [], leased: 0, queued: [] }), /fleet jobs' lease \(gpu:wsl-4090\): none/);
  assert.match(G.vramTitle({ ...v, lease_ok: false, leased: null, holders: [], queued: [] }), /lease service \(AFD\) not reachable/);
  assert.equal(G.vramTitle(null), "");
});

test("a machine's dot: green reachable, red always-on down, grey often-off off; hover = name, address, ms or not reachable", () => {
  assert.deepEqual([G.DOT.up, G.DOT.down, G.DOT.off], ["green", "red", "grey"]);
  const up = { name: "vps", host: "203.0.113.7", port: 22, up: true, ms: 31, state: "up" };
  const down = { name: "nuc", host: "10.0.0.199", port: 22, up: false, ms: null, state: "down" };
  const afd = { name: "AFD", host: "afd.example.org", port: null, up: true, ms: 120, state: "up" };
  const lines = [up, down, afd].map(G.infraTitle);
  console.log(lines.join(" | "));
  assert.deepEqual(lines, ["vps · 203.0.113.7:22 · 31 ms", "nuc · 10.0.0.199:22 · not reachable", "AFD · afd.example.org · 120 ms"]);
});

test("the button titles keep what the item is and add the state under it", () => {
  assert.equal(G.itemTitle("Servers, NAS, robot", ["a", "b"]), "Servers, NAS, robot\n\na\nb");
  assert.equal(G.itemTitle("Settings", []), "Settings");
  assert.equal(G.itemTitle("Settings", ["", null]), "Settings");
});

test("House's dots are visibly placeholders and say what comes", () => {
  console.log(G.HOME_DOTS, "|", G.HOME_TITLE);
  assert.equal(G.HOME_DOTS, 4);
  for (const w of [/not connected yet/, /CFG-1287/, /lights on or off/, /heaters heating or not/, /person detection/, /alerts/]) assert.match(G.HOME_TITLE, w);
  // CFG-1407 (the DEV Q-HOME-TOPBAR "'House'"): the top bar's item is House — "Home" is the Coordinator's tab alone
  assert.match(G.HOME_TITLE, /^House devices/);
  assert.doesNotMatch(G.HOME_TITLE, /\bHome\b/);
});

test("the Settings rows: groups in the DEV's order, and the dot each row's state draws", () => {
  assert.deepEqual(G.DEP_GROUPS.map((g) => g[0]), ["tools", "runtimes", "mcp"]);
  assert.deepEqual(G.DEP_GROUPS.map((g) => g[1]), ["Fleet tools", "Runtimes", "MCP servers"]);
  assert.deepEqual(["green", "yellow", "red", "grey", "untracked"].map(G.depDot), ["green", "yellow", "red", "grey", "hollow"]);
});

test("the VRAM line's three parts (CFG-1314): each card's hover names it and its own lease; a Z8 not reachable says so", () => {
  const card = { used: 21800, total: 32623, pct: 66.8, util: 12, temp: 41, leased: 21500, lease_pct: 65.9, lease_ok: true,
    holders: [{ project: "infrastructure", job: "z8-llm", amount: 21500 }], queued: [] };
  const segs = [{ machine: "WSL", label: "RTX 4090", resource: "gpu:wsl-4090", up: true, used: 14746, total: 24564, pct: 60.0, util: 37,
      temp: 52, leased: 8700, lease_pct: 35.4, lease_ok: true, holders: [], queued: [] },
    { machine: "Z8", label: "Z8 card 0", resource: "gpu:z8-0", up: true, ...card },
    { machine: "Z8", label: "Z8 card 1", resource: "gpu:z8-1", up: false }];
  const z = G.vramTitle(segs[1]);
  console.log(z);
  assert.match(z, /^Z8 card 0 — VRAM 21\.3 of 31\.9 GiB in use \(67 %\) — the whole card$/m);
  assert.match(z, /fleet jobs' lease \(gpu:z8-0\), the tick: 21\.0 GiB/);
  assert.match(z, /infrastructure · z8-llm · 21\.0 GiB/);
  assert.match(G.vramTitle(segs[0]), /^RTX 4090 — VRAM 14\.4 of 24\.0 GiB in use \(60 %\) — the whole card, Windows apps included/);
  assert.equal(G.vramTitle(segs[2]), "Z8 card 1 — not reachable (the Z8 does not answer)");
  const all = G.vramLineTitle(segs);
  assert.deepEqual(all.split("\n\n").map((b) => b.split(" — ")[0]), ["RTX 4090", "Z8 card 0", "Z8 card 1"], "the 4090 first, then the Z8's cards");
  assert.equal(G.vramLineTitle(null), "");
  assert.equal(G.vramLineTitle(segs[0]), G.vramTitle(segs[0]), "an old single-card answer still reads");
});
