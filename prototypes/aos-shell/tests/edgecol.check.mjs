// CFG-1580 in a real headless Chrome (tests/test_edges_chrome.py): the owner 2026-12-18, "when a side adjacent row is resized below
// its minimum size it should become a mouse-over hover panel"; Q-1580-RESTORE: "Drag the strip inward". On the Columns desk,
// under Ctrl, the separator of the leftmost column is dragged on past its minimum: the column says it will fold, letting go
// folds it onto the left edge — its widgets in that edge's panel, the other columns take the desk. Hover opens the panel, a
// click on the strip pins it, a reload keeps it folded; the strip dragged into the desk brings the column back at its minimum
// width with its widgets. With the right edge taken by a widget's panel, the rightmost column only stops at its minimum.
// Prints one JSON line. Usage: node tests/edgecol.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-edgecol-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
await post("/api/mosaic", { mode: "columns" });
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await page.waitForTimeout(800); };
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();
const wait = (ms) => page.waitForTimeout(ms);
const out = { errors };

const rect = (sel) => page.evaluate((s) => { const e = document.querySelector(s); if (!e) return null;
  const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; }, sel);
const centre = (r) => [r.x + r.w / 2, r.y + r.h / 2];
const col = (c) => page.evaluate((c) => { const e = document.querySelector("#col-" + c);
  return { hidden: !e || e.hidden, w: e ? Math.round(e.getBoundingClientRect().width) : 0,
    kids: e ? [...e.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w) : [] }; }, c);
// CFG-1716: on the left edge the folded column is a rail of side buttons, one panel per widget — the group's panels together
const look = (edge) => page.evaluate((edge) => {
  const g = document.querySelector(`#edges .egroup[data-edge='${edge}']`), ps = g ? [...g.querySelectorAll(".epanel")] : [];
  return { group: !!g, col: g?.dataset.col || null, open: ps.some((p) => p.classList.contains("open")),
    pinned: !!g?.classList.contains("pinned") || ps.some((p) => p.classList.contains("pinned")),
    holds: ps.flatMap((p) => [...p.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w)) };
}, edge);
const HOT = "#edges .egroup[data-edge='left'] .sbtn, #edges .egroup[data-edge='left'] .estrip";   // its first button, or the strip
const away = async () => { const d = await rect("#desk"); await page.mouse.move(d.x + d.w * 0.5, d.y + d.h * 0.5); };
const deskFill = () => page.evaluate(() => {   // the visible columns and the gaps between them fill the desk's inner width
  const d = document.querySelector("#desk"), cs = getComputedStyle(d), cols = [...d.querySelectorAll(":scope > .col:not([hidden])")];
  const inner = d.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
  const used = cols.reduce((n, c) => n + c.getBoundingClientRect().width, 0) + parseFloat(cs.columnGap) * (cols.length - 1);
  return Math.round(inner - used);
});

// a separator dragged under Ctrl by dx px in steps; `peek` runs before the button is let go
async function sepDrag(sel, dx, peek) {
  await page.keyboard.down("Control"); await wait(450);
  const r = await rect(sel);
  if (!r) return "no " + sel;
  const x = r.x + r.w / 2, y = r.y + r.h * 0.25;   // above the (+) at the handle's middle (CFG-1495)
  await page.mouse.move(x, y); await page.mouse.down();
  await page.mouse.move(x + dx, y, { steps: 20 }); await wait(100);
  const seen = peek ? await peek() : null;
  await page.mouse.up(); await page.keyboard.up("Control"); await wait(1200);
  return seen;
}

// 1. the left column's separator dragged far past its minimum: it says it will fold, then folds onto the left edge
out.before = await col("left");
out.foldingCue = await sepDrag("#seps .sep.v[data-a='left']", -(out.before.w - 220 + 80),
  () => page.evaluate(() => [...document.querySelectorAll("#desk > .col.folding")].map((c) => c.dataset.col)));
out.afterFold = { left: await col("left"), edge: await look("left"), edgecols: (await state()).edgecols, fill: await deskFill(),
  strip: await rect("#edges .egroup[data-edge='left'] .srail, #edges .egroup[data-edge='left'] .estrip") };
if (!out.afterFold.strip) { await ctx.close(); console.log(JSON.stringify(out)); process.exit(0); }   // the test says what is missing
// 2. hover opens it with the column's widgets; leaving closes it
await page.mouse.move(...centre(await rect(HOT))); await wait(700);
out.hover = await look("left");
await away(); await wait(1100);
out.left = (await look("left")).open;
// 3. a click on the strip pins it; the pin unpins
await page.mouse.click(...centre(await rect(HOT))); await wait(100);
out.clicked = await look("left");
await page.click("#edges .epanel.left.open .epin"); await away(); await wait(1100);
out.unpinned = await look("left");
// 4. a reload keeps it folded
await page.reload({ waitUntil: "domcontentloaded" }); await ready();
out.afterReload = { left: await col("left"), edge: await look("left") };
// 5. the strip dragged into the desk: back at its minimum width, with its widgets
const [sx, sy] = centre(await rect(HOT));
await page.mouse.move(sx, sy); await page.mouse.down();
await page.mouse.move(sx + 120, sy, { steps: 12 }); await wait(100);
out.pulling = await page.evaluate(() => !!document.querySelector("#edges .egroup[data-edge='left'] .pulling"));
await page.mouse.up(); await wait(1200);
out.afterRestore = { left: await col("left"), edge: await look("left"), edgecols: (await state()).edgecols, fill: await deskFill() };
// 6. the right edge holds a widget's panel: the rightmost column only stops at its minimum
await post("/api/edges", { op: "put", key: "topics", edge: "right" });
await page.reload({ waitUntil: "domcontentloaded" }); await ready();
const r0 = await col("right");
await sepDrag("#seps .sep.v[data-b='right']", r0.w, null);
out.takenEdge = { right: await col("right"), edgecols: (await state()).edgecols };
await ctx.close();
console.log(JSON.stringify(out));
