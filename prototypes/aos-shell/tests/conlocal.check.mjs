// CFG-1362 in a real headless Chrome (tests/test_conlocal_chrome.py): the DEV 2026-12-08, "font size settings in console view should
// be stored per machine, not global". Three devices — three browser profiles, as the PC, a Steam Deck and the phone are — on one
// AFOS server whose console.json already holds a look (the value kept before CFG-1362). Each device starts from that value once
// and keeps it as its own; a change on one device is never seen on another, and the server's copy is not changed by it; a later
// change of the server's copy reaches only a device that has no value of its own yet. Prints one JSON line.
// Usage: node tests/conlocal.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const errors = [], ctxs = [];
const post = (p, body) => fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) }).then((r) => r.json());
const server = async () => { const s = await (await fetch(base + "/api/console")).json(); return { size: s.size, user: s.user, bg: s.bg }; };

async function device(name) {   // a browser profile of its own: the machine's own localStorage
  const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), `afos-conlocal-${name}-`)),
    { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
  ctxs.push(ctx);
  const page = await ctx.newPage();
  await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });   // the console view
  page.on("pageerror", (e) => errors.push(`${name}: ` + String(e.message || e).slice(0, 200)));
  return page;
}
const open = async (page) => {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
  await page.click(".tile[data-id='project:waity']");
  await page.waitForSelector("#chat-log .console .cl.user", { timeout: 15000 });
  await page.waitForTimeout(300);
};
const look = (page) => page.evaluate(() => {   // what the device shows and what it keeps
  const c = document.querySelector("#chat-log .console"), cs = getComputedStyle(c);
  let kept = null;
  try { kept = JSON.parse(localStorage.getItem("aos.console")); } catch {}
  return { size: cs.fontSize, user: getComputedStyle(c.querySelector(".cl.user")).color, bg: cs.backgroundColor,
    kept: kept && { size: kept.size, user: kept.user, bg: kept.bg } };
});
const setSize = async (page, px) => {   // from the gear's popover, like a user: the number typed, then the control's change
  await page.click(".area.chat .tabs .congear");
  await page.waitForSelector("#conpop .conset [data-con='size']", { timeout: 5000 });
  await page.$eval("#conpop .conset [data-con='size']", (n, v) => { n.value = v; n.dispatchEvent(new Event("change", { bubbles: true })); }, String(px));
  await page.waitForTimeout(300);
  await page.keyboard.press("Escape");
};

const out = { errors };
out.serverAtStart = await server();
const pcPage = await device("pc");
await open(pcPage);
out.pcFirst = await look(pcPage);                    // the server's look, now kept on the PC
await setSize(pcPage, 22);
out.pcSet = await look(pcPage);
out.serverAfterPc = await server();                  // untouched by the PC's change
const deck = await device("deck");
await open(deck);
out.deckFirst = await look(deck);                    // the server's look — not the PC's 22
await setSize(deck, 12);
out.deckSet = await look(deck);
await open(pcPage);
out.pcReload = await look(pcPage);                   // still the PC's own 22, not the Deck's 12
out.serverChanged = await post("/api/console", { size: 30 });   // the server's copy changes later (an old page, the API)
await open(pcPage);
out.pcAfterServer = await look(pcPage);              // the PC keeps its own
const phone = await device("phone");
await open(phone);
out.phoneFirst = await look(phone);                  // a device with nothing of its own: the server's current value
// reset on the Deck: the theme there, nothing elsewhere
await deck.evaluate(() => openPanel("settings"));
await deck.waitForSelector("#infra .isec.console-set .conset .con-reset", { timeout: 10000 });
out.settingsNote = await deck.$eval("#infra .isec.console-set .w", (n) => n.textContent);
await deck.click("#infra .isec.console-set .conset .con-reset");
await deck.waitForTimeout(400);
await deck.evaluate(() => openPanel("settings"));
out.deckReset = await look(deck);
out.deckInput = await deck.evaluate(() => getComputedStyle(document.querySelector("#chat-in")).fontSize);
await open(deck);
out.deckResetReload = await look(deck);              // a device reset to the theme stays reset (not re-seeded from the server)
await open(pcPage);
out.pcEnd = await look(pcPage);
out.serverEnd = await server();
for (const c of ctxs) await c.close();
console.log(JSON.stringify(out));
