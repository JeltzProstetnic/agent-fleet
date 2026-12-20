// CFG-1623 in a real headless Chrome (tests/test_panestart_chrome.py), offline: a chat widget's tab of a project with no live
// session. The owner 2026-12-20: "i still cant start sesions in afos"; "there used to be buttons on the mepty widgets that allowed me
// to click on them, they are gone"; "a click on a projec tin the project widget opens an empty project widget in a chat widget that
// i can only use to stare at a blank aera". Measured: what the widget's log shows for that tab, the Start it button, the click
// posting /api/session/<p>/start, and the tile in the Projects widget showing that same tab. Prints one JSON line.
// Usage: node tests/panestart.check.mjs <afos-base> [shot]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-panestart-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const wait = (ms) => page.waitForTimeout(ms);
await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);
const starts = [];
page.on("request", (r) => { if (r.method() === "POST" && /\/api\/session\/[^/]+\/start$/.test(r.url())) starts.push({ url: r.url().replace(base, ""), body: r.postDataJSON() }); });

const W = ".area.chatw[data-w='chatw-1']";
const widget = () => page.evaluate((W) => {
  const a = document.querySelector(W);
  if (!a) return null;
  const log = a.querySelector(".pane-log");
  return { on: a.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null, logTab: log?.dataset.tab || null,
    log: log ? log.innerText.slice(0, 300) : null, buttons: log ? [...log.querySelectorAll("button")].map((b) => b.textContent) : [] };
}, W);
const toast = () => page.evaluate(() => [...document.querySelectorAll(".toast, #toast")].map((t) => t.textContent).filter(Boolean).join(" | "));

// a chat widget from the empty widget's picker ("Chat" is first), then "+" › Project session… dormant
const eid = await page.evaluate(() => S.layout.empty[0] || null);
await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);
await page.waitForSelector(W, { timeout: 10000 });
await wait(500);
await page.click(`${W} .tab-add`);
await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
await page.fill("#tabmenu input[data-kind='session']", "dormant");
await page.press("#tabmenu input[data-kind='session']", "Enter");
await wait(2500);
out.opened = await widget();
if (shot) await page.screenshot({ path: shot });
// the Start it button in the widget: the click posts the start
const btn = await page.$(`${W} .pane-log button[data-start], ${W} .pane-log button:text-is("Start it")`);
out.hasButton = !!btn;
if (btn) { await btn.click(); await wait(1200); }
out.starts = starts.slice();
out.toast = await toast();
// the tile in the Projects widget: the widget shows that tab, with its start row
await page.evaluate(() => { const r = chatwRec("chatw-1"); chatwSet("chatw-1", { ...r, tabs: [...r.tabs, "alpha"], active: "alpha" }); });
await wait(1500);
out.away = await widget();
const tile = await page.$(".area[data-w='projects'] .tile[data-id$='dormant']");
out.tileFound = !!tile;
if (tile) { await tile.click(); await wait(2500); }
out.tile = await widget();
console.log(JSON.stringify(out));
await ctx.close();
