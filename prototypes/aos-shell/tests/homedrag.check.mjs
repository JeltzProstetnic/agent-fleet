// CFG-1720 in a real headless Chrome (tests/test_homedrag_chrome.py), on tests/test_qpin_chrome.py's offline test server (the
// Coordinator cfg-agent-fleet idle; alpha busy; waity and waity2 at a question). Q-HOME-DRAG "Home moves freely": the Home tab
// dropped onto a chat widget is that widget's tab — gone from the main chat, which shows a "drop a tab here" state when nothing is
// left in it; a tab closed in the widget falls back to Home there; Home's input there still writes to the Coordinator (/api/chat);
// a reload keeps it; Home dragged back onto the main chat is the main chat's again. Prints one JSON line.
// Usage: node tests/homedrag.check.mjs <afos-base> [columns|mosaic]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns"] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-homedrag-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, layout };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat .tabs", { timeout: 30000 }); await wait(900); };
await post("/api/mosaic", { mode: layout });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();

const strip = () => page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab));
const widgets = () => page.evaluate(() => [...document.querySelectorAll("#desk .area.chatw[data-w]")].map((a) => ({ key: a.dataset.w,
  tabs: [...a.querySelectorAll(".chatw-tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
  on: a.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null,
  homeX: !!a.querySelector(`.chatw-tabs > .tab[data-tab='${S.coordinator}'] .x`),
  input: a.querySelector(".pane-in")?.placeholder || null })));
const main = () => page.evaluate(() => ({ empty: document.querySelector(".area.chat .chat-none")?.textContent || null,
  input: !!document.querySelector(".area.chat #chat-in"), active: activeTab }));
const snap = async () => ({ strip: await strip(), widgets: await widgets(), main: await main(), stored: (await state()).chatw });

const mid = (r) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });
const targets = () => page.evaluate(() => {
  const rr = (n) => { const r = n.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; };
  return { ph: [...document.querySelectorAll("#dndlayer .dph")].map((d) => ({ kind: d.classList.contains("col") ? "col" : "row", ...rr(d) })) };
});
const lit = () => page.evaluate(() => ({ strip: !!document.querySelector(".area.chat .tabs.dnd-over"),
  onto: document.querySelector(".dnd-onto")?.dataset.w || null }));
async function drag(fromSel, pick) {
  const from = await page.evaluate((s) => { const n = document.querySelector(s); if (!n) return null; const r = n.getBoundingClientRect(); return { x: r.x + Math.min(10, r.width / 2), y: r.y + r.height / 2 }; }, fromSel);
  if (!from) return { error: "no " + fromSel };
  await page.mouse.move(from.x, from.y); await page.mouse.down();
  await page.mouse.move(from.x + 14, from.y + 10, { steps: 4 });
  await wait(150);
  const t = await targets(), to = typeof pick === "function" ? pick(t) : pick;
  if (!to) { await page.mouse.up(); return { error: "no target" }; }
  await page.mouse.move(to.x, to.y, { steps: 14 });
  await wait(200);
  const shown = await lit();
  await page.mouse.up();
  await wait(1400);
  return { shown };
}
const centre = (sel) => page.evaluate((s) => { const n = document.querySelector(s); if (!n) return null; const r = n.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; }, sel);

try {
  const coord = out.coord = await page.evaluate(() => S.coordinator);
  out.before = await snap();
  // 1. alpha out onto the gap before the last column: Chat 2, holding alpha
  const rightmost = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return mid(cs[cs.length - 2]); };
  out.drag1 = await drag(".area.chat .tabs > .tab[data-tab='alpha']", rightmost);
  await wait(600);
  out.out1 = await snap();
  const key = out.out1.widgets[0]?.key, W = `.area.chatw[data-w='${key}']`;
  // 2. Home dropped onto the middle of Chat 2: its tab, shown there; gone from the main chat's row
  out.drag2 = await drag(`.area.chat .tabs > .tab[data-tab='${coord}']`, await centre(`${W} .body`));
  await wait(600);
  out.home2 = await snap();
  // 3. every other tab of the main chat into Chat 2 as well: the main chat is left with nothing — its "drop a tab here" state
  for (const t of (await strip())) { await drag(`.area.chat .tabs > .tab[data-tab='${t}']`, await centre(`${W} .body`)); await wait(400); }
  out.empty3 = await snap();
  // 4. Home's input in Chat 2 writes to the Coordinator, exactly as the main chat's (/api/chat)
  const chats = [];
  await page.route("**/api/chat", (route) => { chats.push(route.request().postDataJSON()?.text || null); route.fulfill({ json: { ok: true, pending: true } }); });
  await page.click(`${W} .chatw-tabs > .tab[data-tab='${coord}']`);
  await wait(500);
  await page.fill(`${W} .pane-in`, "hello from chat 2");
  await page.press(`${W} .pane-in`, "Enter");
  await wait(1200);
  out.send4 = { chats: [...chats] };
  // 5. waity shown in Chat 2, then its tab closed there (the hide its × runs after the question): Chat 2 falls back to Home
  await page.click(`${W} .chatw-tabs > .tab[data-tab='waity']`);
  await wait(500);
  out.shown5 = (await widgets()).find((w) => w.key === key)?.on || null;
  await page.evaluate((k) => chatwCloseTab(k, "waity"), key);
  await wait(800);
  out.closed5 = await snap();
  // 6. a reload keeps Home in Chat 2
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  await wait(800);
  out.reload6 = await snap();
  // 7. Home dragged back onto the main chat: the main chat's again, in front
  out.drag7 = await drag(`${W} .chatw-tabs > .tab[data-tab='${coord}']`, await centre(".area.chat .tabs"));
  await wait(600);
  out.back7 = await snap();
} catch (e) {
  out.fatal = String(e.message || e).slice(0, 400);
  out.toast = await page.evaluate(() => document.querySelector("#toast")?.textContent || "").catch(() => "");
}
await ctx.close();
console.log(JSON.stringify(out));
