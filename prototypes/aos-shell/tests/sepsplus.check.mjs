// CFG-1495 in a real headless Chrome (tests/test_sepsplus_chrome.py), on tests/test_qpin_chrome.py's offline test server. The
// owner 2026-12-13: every layout resize handle needs a (+) that adds a row or a column in place, and the "+ empty" in the layout
// map is useless. Under Ctrl every gap between two columns and between two stacked
// widgets carries a (+); a click puts a new empty widget exactly there — a column of its own between the columns, a row between
// the widgets — and the Ctrl map has no "+ empty" any more. Columns or mosaic. Prints one JSON line.
// Usage: node tests/sepsplus.check.mjs <afos-base> <columns|mosaic> [shot-dir]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotDir = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sepsplus-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, layout };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await wait(900); };
await post("/api/mosaic", { mode: layout });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();

// the desk as drawn: the columns (Columns: the sections; the mosaic: its .mcol boxes) with their widgets top to bottom
// in the order he sees them (a spawned column's section is appended in the DOM and placed by CSS `order`; a mosaic column by its row
// and its x), with their widgets top to bottom
const desk = () => page.evaluate(() => {
  const mos = !document.querySelector("#mosaic").hidden;
  const boxes = [...document.querySelectorAll(mos ? "#mosaic > .mcol" : "#desk > .col:not([hidden])")];
  return boxes.map((c) => { const r = c.getBoundingClientRect(); return { id: c.dataset.col || null, row: Number(c.dataset.row || 0), x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width),
    kids: [...c.querySelectorAll(mos ? ":scope > .mcell" : ":scope > .area[data-w]")].map((k) => k.dataset.w) }; })
    .sort((a, b) => a.row - b.row || a.x - b.x);
});
// the Ctrl overlay: the (+) buttons on the handles (kind, where they insert, their centre), the handles, the map's "+ empty"
const overlay = () => page.evaluate(() => ({
  ctrl: document.body.classList.contains("ctrl"),
  plus: [...document.querySelectorAll("#seps .sep-add")].map((b) => { const r = b.getBoundingClientRect(); return { kind: b.dataset.kind, before: b.dataset.before || null, col: b.dataset.col || null,
    x: Math.round(r.x + r.width / 2), y: Math.round(r.y + r.height / 2), w: Math.round(r.width), h: Math.round(r.height), title: b.title, text: b.textContent }; }),
  seps: [...document.querySelectorAll("#seps .sep.v, #seps .sep.h")].map((s) => ({ kind: s.classList.contains("v") ? "v" : "h", a: s.dataset.a, b: s.dataset.b })),
  snapAdd: !!document.querySelector("#snap .snap-add"), snapText: document.querySelector("#snap")?.textContent || "",
}));
const stored = async () => { const s = await state(); return { cols: s.layout.cols, order: s.layout.order, empty: s.layout.empty, mosaicCols: (s.layout.mosaic.cols || []).map((c) => ({ id: c.id, rows: c.rows })) }; };

const posted = [];   // what the page posts for a (+): the empty widget, then the layout or the mosaic with it in place
page.on("request", (r) => { if (r.method() === "POST" && /\/api\/(layout|mosaic|empty)$/.test(r.url())) posted.push({ url: r.url().replace(base, ""), body: r.postDataJSON() }); });
out.posted = posted;
try {
  out.before = { desk: await desk(), stored: await stored() };
  // 1. under Ctrl: a (+) on every handle, none in the map
  await page.keyboard.down("Control");
  await wait(500);
  out.ctrl1 = await overlay();
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1495-plus-${layout}.png`) });
  // 2. the (+) between the first two columns: a new column there, holding one empty widget
  const cols0 = out.before.desk, colPlus = out.ctrl1.plus.filter((p) => p.kind === "col");
  const between = colPlus.find((p) => p.before === cols0[1]?.id) || colPlus[0];
  out.pick2 = between || null;
  if (between) { await page.mouse.click(between.x, between.y); await wait(1500); }
  out.after2 = { desk: await desk(), stored: await stored(), overlay: await overlay() };
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1495-column-added-${layout}.png`) });
  // 3. a (+) between two stacked widgets: an empty widget between them, nothing else moves
  const rowPlus = out.after2.overlay.plus.filter((p) => p.kind === "row" && p.before);
  const rp = rowPlus[0] || null;
  out.pick3 = rp;
  if (rp) { await page.mouse.click(rp.x, rp.y); await wait(1500); }
  out.after3 = { desk: await desk(), stored: await stored(), overlay: await overlay() };
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1495-row-added-${layout}.png`) });
  await page.keyboard.up("Control");
  await wait(300);
  out.off = await overlay();
  // 4. a reload keeps both
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.reload = { desk: await desk(), stored: await stored() };
} catch (e) {
  out.fatal = String(e.message || e).slice(0, 400);
  out.toast = await page.evaluate(() => document.querySelector("#toast")?.textContent || "").catch(() => "");
}
await ctx.close();
console.log(JSON.stringify(out));
