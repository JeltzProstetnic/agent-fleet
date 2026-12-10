// UN-121 in a real headless Chrome against a test server whose card, machines, lease and versions are fakes
// (tests/test_glance_chrome.py): the VRAM bar under Performance (CFG-1284), the microdots under Infrastructure (CFG-1285),
// the worst version dot under Settings and its Versions section (CFG-1286), Home's placeholder dots (CFG-1287) — and that
// the top row did not move. /api/performance is answered here, so opening Performance reads no real card or AFD.
// Prints one JSON line of what it measured. Usage: node tests/glance.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-glance-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1200 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
// the panel's answer, stubbed (never the host's df / tmux / nvidia-smi); the server's shaping of "machines" is test_glance.py's
const Z8_LEASE = { capacity: 32000, used: 21500, free: 10500, unit: "MiB", queue: [], active: [{ project: "infrastructure", job: "z8-llm", amount: 21500, minutes: 9 }] };
await page.route("**/api/performance", (r) => r.fulfill({ json: { cpu: { total: 12.5, cores: [10, 15] },
  memory: { total_gb: 47.0, used_gb: 20.0, pct: 42.6, swap_used_gb: 0.5 }, gpu: null, leases: null, jobs: [], accounts: [], disks: [], scope: "test",
  machines: [{ name: "Z8", up: true, cpu: { total: 40, cores: [30, 50] }, memory: { total_gb: 250.0, used_gb: 62.5, pct: 25, swap_used_gb: 0.0 },
    gpus: [{ index: 0, name: "NVIDIA RTX PRO 4500 Blackwell", used: 21800, total: 32623, util: 12, temp: 41, resource: "gpu:z8-0", lease: Z8_LEASE },
           { index: 1, name: "NVIDIA RTX PRO 4500 Blackwell", used: 30100, total: 32623, util: 88, temp: 63, resource: "gpu:z8-1", lease: null }] }] } }));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#topnav button[data-p='infrastructure'] .glance .gd", { timeout: 30000 });
await page.waitForSelector("#topnav button[data-p='settings'] .glance .gd", { timeout: 15000 });
const out = { errors };
const rgb = { green: "rgb(63, 185, 80)", yellow: "rgb(227, 193, 59)", orange: "rgb(240, 136, 62)", red: "rgb(229, 83, 75)", grey: "rgb(107, 118, 137)" };
const name = (c) => Object.entries(rgb).find(([, v]) => v === c)?.[0] || c;
out.items = await page.evaluate((rgbs) => {
  const pick = (c) => Object.entries(rgbs).find(([, v]) => v === c)?.[0] || c;
  return Object.fromEntries([...document.querySelectorAll("#topnav button")].map((b) => {
    const g = b.querySelector(".glance"), br = b.getBoundingClientRect(), svg = b.querySelector("svg").getBoundingClientRect();
    if (!g) return [b.dataset.p, null];
    const r = g.getBoundingClientRect(), dots = [...g.querySelectorAll(".gd")];
    return [b.dataset.p, { shown: getComputedStyle(g).display !== "none", text: g.textContent, h: Math.round(r.height * 10) / 10,
      inside: r.left >= br.left && r.right <= br.right && r.top >= br.top && r.bottom <= br.bottom, below: r.top >= svg.bottom - 1,
      title: b.title, gTitle: g.title, dots: dots.map((d) => ({ c: pick(getComputedStyle(d).backgroundColor), ring: getComputedStyle(d).boxShadow !== "none",
        t: d.title, w: Math.round(d.getBoundingClientRect().width * 10) / 10 })) }];
  }));
}, rgb);
// CFG-1314: three parts — the 4090, Z8 card 0, Z8 card 1 — each its own fill, tick and band (the Z8 read arrives off the poll)
await page.waitForFunction(() => document.querySelectorAll("#topnav button[data-p='performance'] .glance.vram .vseg:not(.off)").length === 3, null, { timeout: 20000 });
out.segs = await page.evaluate(() => [...document.querySelectorAll("#topnav button[data-p='performance'] .glance.vram .vseg")].map((g) => {
  const f = g.querySelector("i"), t = g.querySelector("b"), r = g.getBoundingClientRect(), W = r.width;
  return { band: g.dataset.band, off: g.classList.contains("off"), w: Math.round(W), left: Math.round(r.left), title: g.title,
    fill: Math.round(1000 * f.getBoundingClientRect().width / W) / 10, color: getComputedStyle(f).backgroundColor,
    tick: Math.round(1000 * (t.getBoundingClientRect().left - r.left) / W) / 10, tickShown: getComputedStyle(t).display !== "none" };
}));
for (const sg of out.segs) sg.color = name(sg.color);
out.vram = out.segs[0];
// nothing in the row moved: the same buttons, labels and bar with the indicators taken out
const rects = () => page.evaluate(() => ({ bar: document.querySelector("#bar").getBoundingClientRect().height,
  nav: [...document.querySelectorAll("#topnav button")].map((b) => { const r = b.getBoundingClientRect(), s = b.querySelector("svg").getBoundingClientRect();
    return [b.dataset.p, Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height), Math.round(s.left), Math.round(s.top)].join(","); }),
  right: [...document.querySelectorAll("#bar .bar-right > *")].map((e) => Math.round(e.getBoundingClientRect().left)).join(",") }));
const withG = await rects();
await page.evaluate(() => document.querySelectorAll("#topnav .glance").forEach((g) => { g.dataset.was = g.style.display; g.style.display = "none"; }));
const withoutG = await rects();
await page.evaluate(() => document.querySelectorAll("#topnav .glance").forEach((g) => { g.style.display = g.dataset.was; }));
out.moved = JSON.stringify(withG) !== JSON.stringify(withoutG) ? { withG, withoutG } : false;
// a click on the bar opens Performance, as a click on the item does (a real click: Playwright waits until the bar takes it)
await page.click("#topnav button[data-p='performance'] .glance");
await page.waitForTimeout(300);
out.clickOpens = await page.evaluate(() => {
  const r = document.querySelector("#topnav button[data-p='performance'] .glance").getBoundingClientRect();
  const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
  return { on: document.querySelector("#topnav button[data-p='performance']").classList.contains("on"), panel: !document.querySelector("#infra").hidden,
    hit: hit?.closest("button")?.dataset.p || hit?.tagName };
});
// CFG-1314: the panel shows the Z8 after this PC — its CPU, memory and both cards, each with its own lease
await page.waitForFunction(() => [...document.querySelectorAll("#infra .isec h4")].some((h) => h.textContent.startsWith("Z8")), null, { timeout: 15000 })
  .catch(async (e) => {   // say what the panel showed instead, and any page error, before failing
    console.error(JSON.stringify({ errors, open: await page.evaluate(() => !document.querySelector("#infra").hidden),
      heads: await page.evaluate(() => [...document.querySelectorAll("#infra h4")].map((h) => h.textContent)) }));
    throw e;
  });
out.perfPanel = await page.evaluate(() => [...document.querySelectorAll("#infra .isec")].map((x) => ({
  h4: x.querySelector("h4")?.textContent, lines: [...x.querySelectorAll(".irow span, .iline, .w")].map((n) => n.textContent) })));
await page.click("#topnav button[data-p='performance']");
// Settings › Versions: a row per dependency, its dot, installed and latest — and no Update button yet (slice 2)
await page.click("#topnav button[data-p='settings']");
await page.waitForSelector("#infra .deps .dep-row", { timeout: 15000 });
out.deps = await page.evaluate((rgbs) => {
  const pick = (c) => Object.entries(rgbs).find(([, v]) => v === c)?.[0] || c, s = document.querySelector("#infra .deps");
  return { h4: s.querySelector("h4").textContent, groups: [...s.querySelectorAll(".dep-group")].map((g) => g.textContent),
    order: [...document.querySelectorAll("#infra .isec")].map((x) => x.querySelector("h4")?.textContent),
    rows: [...s.querySelectorAll(".dep-row")].map((r) => ({ id: r.dataset.id, dot: pick(getComputedStyle(r.querySelector(".gd")).backgroundColor),
      ring: getComputedStyle(r.querySelector(".gd")).boxShadow !== "none", cells: [...r.querySelectorAll(".dep-v")].map((c) => c.textContent),
      title: r.title, act: r.querySelector(".dep-act")?.children.length })), buttons: s.querySelectorAll("button").length };
}, rgb);
// no tick while the fleet holds nothing on the card (a mark at 0 % reads as a glitch); the tooltip says "none"
await page.evaluate(() => { FS = { ...FS, glance: { ...FS.glance, vram: FS.glance.vram.map((v, i) => (i ? v : { ...v, leased: 0, lease_pct: 0, holders: [] })) } }; renderGlance(); });
out.tickAtZero = await page.evaluate(() => getComputedStyle(document.querySelector("#topnav button[data-p='performance'] .glance .vseg b")).display);
// the Z8 not reachable: its two parts stay, greyed, and say so on hover — the line keeps its shape
await page.evaluate(() => { FS = { ...FS, glance: { ...FS.glance, vram: [FS.glance.vram[0], ...[0, 1].map((i) => ({ machine: "Z8", label: `Z8 card ${i}`, resource: `gpu:z8-${i}`, up: false }))] } }; renderGlance(); });
out.z8Down = await page.evaluate(() => [...document.querySelectorAll("#topnav button[data-p='performance'] .glance.vram .vseg")].map((g) =>
  ({ off: g.classList.contains("off"), title: g.title, w: Math.round(g.getBoundingClientRect().width) })));
// hidden without a card: the fleet-state answers vram null
await page.evaluate(() => { FS = { ...FS, glance: { ...FS.glance, vram: null } }; renderGlance(); });
out.vramGone = await page.evaluate(() => getComputedStyle(document.querySelector("#topnav button[data-p='performance'] .glance")).display);
out.perfTitle = await page.evaluate(() => document.querySelector("#topnav button[data-p='performance']").title);
await page.screenshot({ path: process.env.AOS_GLANCE_PNG || join(tmpdir(), "afos-glance.png"), clip: { x: 900, y: 0, width: 760, height: 60 } }).catch(() => {});
console.log(JSON.stringify(out));
await ctx.close();
