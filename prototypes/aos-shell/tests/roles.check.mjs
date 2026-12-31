// CFG-1715 S2/S3 (CFG-1741; Q-1715-ROLE "Widget ▾ menu") in a real headless Chrome (tests/test_roles_chrome.py), on
// tests/test_qpin_chrome.py's offline test server. A chat widget (chatw-1, holding waity) in column left, a browser widget
// (pane-1) in column c1, the chat in center:
//   guess    — before he picks one, the browser widget's ▾ says Presentation (Agents greyed), the chat widget's says Agents
//   newchat  — a new agent chat (alpha, open nowhere) opens in the least crowded agents widget, a tie the leftmost — chatw-1, not the chat
//   flag     — Presentation picked in chatw-1's ▾: the flag moves there (the state says so; the browser widget's ▾ says Agents now)
//   newchat2 — the next new agent chat (waity2) skips the presentation widget: the chat
// Prints one JSON line. Usage: node tests/roles.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-roles-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const get = async (p) => (await fetch(base + p)).json();
const wait = (ms) => page.waitForTimeout(ms);
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const rows = async (root) => {   // his click on that widget's ▾: its role rows — [role, checked, greyed]
  await page.click(`${root} .wrole`, { force: true });
  await page.waitForSelector("#rolemenu:not([hidden]) [data-role]", { timeout: 5000 });
  return page.$$eval("#rolemenu [data-role]", (xs) => xs.map((x) => [x.dataset.role, x.classList.contains("on"), x.disabled]));
};
const closeMenu = () => page.evaluate(() => { document.querySelector("#rolemenu").hidden = true; });
const holder = (t) => page.evaluate((t) => (tabs.includes(t) ? "chat" : Object.keys(S.chatw || {}).find((k) => (chatwRec(k).tabs || []).includes(t)) || null), t);
const BW = "#desk .area.pane.site[data-w='pane-1']", W1 = ".area.chatw[data-w='chatw-1']";

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });
out.addChat = await post("/api/panes", { op: "add", tab: "waity", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "left" }, order: ["pane:new"] } });
out.addBrowser = await post("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "c1" }, order: ["pane:new"] } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForSelector(BW, { timeout: 15000 });
await page.waitForSelector(W1, { timeout: 15000 });
await wait(900);

// Q-1715-MARK: the widgets whose header shows the presentation mark, and whether it is visible without hovering
const marks = () => page.$$eval("#desk .area > h2 .wmark", (xs) => xs.map((x) => [x.dataset.w, x.title, getComputedStyle(x).opacity !== "0" && x.getBoundingClientRect().width > 0]));
await step("guess: the browser widget is the presentation widget until he picks one", async () => {
  await page.mouse.move(5, 1090);   // no header hovered
  out.markGuess = await marks();
  out.guessBrowser = await rows(BW);
  await closeMenu();
  out.guessChatw = await rows(W1);
  await closeMenu();
  out.guessChat = await rows(".area.chat");
  await closeMenu();
});
// a persona's chat: an agent chat open nowhere (every project here has a live session, whose tab the chat's row shows by itself)
await step("newchat: the Companion's chat, open nowhere, opens in the least crowded agents widget", async () => {
  out.counts = await page.evaluate(() => ({ chat: chatRowTabs(), chatw: chatwRec("chatw-1").tabs.length }));
  await page.evaluate(() => openTab("persona:companion"));
  out.companionIn = await until(() => holder("persona:companion"), 5000);
});
await step("flag: Presentation in chatw-1's ▾ moves the flag there", async () => {
  await rows(W1);
  await page.click("#rolemenu [data-role='presentation']");
  out.flagState = await until(async () => { const r = (await get("/api/state")).roles; return r && r.presentation === "chatw-1" ? r : null; }, 5000);
  out.flagBrowser = await rows(BW);
  await closeMenu();
  out.flagChatw = await rows(W1);
  await closeMenu();
  await page.mouse.move(5, 1090);
  out.markFlag = await until(async () => { const m = await marks(); return m.length === 1 && m[0][0] === "chatw-1" ? m : null; }, 3000) || await marks();
});
await step("newchat2: the next new agent chat skips the presentation widget", async () => {
  await page.evaluate(() => openTab("persona:designer"));
  out.designerIn = await until(() => holder("persona:designer"), 5000);
});
console.log(JSON.stringify(out));
await ctx.close();
