// "+" › Scratchpad (CFG-1713, UN-087) in a real headless Chrome (tests/test_padnew_chrome.py), on tests/test_qpin_chrome.py's offline
// test server. The user 2026-12-23: "the chat plus menu has an item alerady, which should bring up an empty scratchpad"; Q-1713-FILE:
// "if opened by or fromwithin a session then in the sesions project, else" ~/scratchpads, dated, renamed when it gets a title.
// On Home (the coordinator's tab): + › Scratchpad opens an empty scratchpad tab in the chat, the caret in its editor, and his typing
// lands in <home>/scratchpads/<dated>.md; in a chat widget showing alpha: the tab in that widget, the file in <alpha>/scratchpads/;
// a click on its name gives it a title, which renames the file. Prints one JSON line.
// Usage: node tests/padnew.check.mjs <afos-base> <home dir> <alpha's project dir>
import { mkdtempSync, existsSync, readdirSync, readFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, home, alphaDir] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-padnew-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const wait = (ms) => page.waitForTimeout(ms);
const SLOW = 15000;
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const W = ".area.chatw[data-w='chatw-1']";
const files = (d) => { const p = join(d, "scratchpads"); return existsSync(p) ? Object.fromEntries(readdirSync(p).sort().map((f) => [f, readFileSync(join(p, f), "utf-8")])) : null; };
const look = (root) => page.evaluate((root) => {
  const b = document.querySelector(`${root} .pad-body`);
  const pads = [...document.querySelectorAll(`${root} .pad-tab`)].map((x) => `${x.classList.contains("on") ? "*" : ""}${x.querySelector(".tname")?.textContent}`);
  return { pads, view: b ? { id: b.dataset.pad, text: b.querySelector("textarea.pad-editor")?.value ?? null, focused: document.activeElement === b.querySelector("textarea.pad-editor"),
    name: b.querySelector(".pad-name")?.textContent || null, who: b.querySelector(".pad-who")?.textContent || null } : null };
}, root);
const plus = async (root) => {
  await page.click(`${root} .tab-add`);
  await page.waitForSelector("#tabmenu:not([hidden]) [data-kind='scratchpad']", { timeout: 5000 });
  out.nyiInMenu = await page.$$eval("#tabmenu [data-nyi]", (xs) => xs.map((x) => x.dataset.nyi));
  await page.click("#tabmenu [data-kind='scratchpad']");
};

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);

await step("Home: + › Scratchpad — an empty tab in the chat, the caret in it, his typing in ~/scratchpads", async () => {
  await page.evaluate(() => openTab(S.coordinator));
  out.homeTab = await page.evaluate(() => activeTab);
  await plus(".area.chat");
  out.home = await until(async () => { const l = await look(".area.chat"); return l.view && l.view.text === "" && l.view.focused ? l : null; }) || await look(".area.chat");
  out.toast = await page.evaluate(() => (document.querySelector("#toast")?.hidden ? null : document.querySelector("#toast")?.textContent));
  await page.keyboard.type("home note\n");
  out.homeFiles = await until(async () => { const f = files(home); return f && Object.values(f).includes("home note\n") ? f : null; }, SLOW) || files(home);
});
await step("a chat widget showing alpha: + › Scratchpad — the tab in that widget, the file in alpha's project", async () => {
  const eid = await page.evaluate(() => S.layout.empty[0] || null);
  await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);
  await page.waitForSelector(W, { timeout: 10000 });
  await page.click(`${W} .tab-add`);
  await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
  await page.fill("#tabmenu input[data-kind='session']", "alpha");
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  await until(async () => page.evaluate(() => chatwRec("chatw-1").active === "alpha"));
  await wait(400);
  await plus(W);
  out.widget = await until(async () => { const l = await look(W); return l.view && l.view.text === "" && l.view.focused ? l : null; }) || await look(W);
  out.mainAfter = await look(".area.chat");
  await page.keyboard.type("alpha note\n");
  out.alphaFiles = await until(async () => { const f = files(alphaDir); return f && Object.values(f).includes("alpha note\n") ? f : null; }, SLOW) || files(alphaDir);
  out.alphaRec = await page.evaluate((id) => (S.pads || []).find((p) => p.id === id) || null, out.widget.view && out.widget.view.id);
});
await step("a title renames the file in its folder; the tab takes the new name", async () => {
  await page.click(`${W} .pad-body .pad-rename`);
  await page.waitForSelector(`${W} .pad-body input.pad-title`, { timeout: 5000 });
  await page.keyboard.type("Plan Monday");
  await page.keyboard.press("Enter");
  out.renamed = await until(async () => { const l = await look(W); return l.pads.includes("*plan-monday.md") && l.view && l.view.name === "plan-monday.md" ? l : null; }) || await look(W);
  out.alphaFilesRenamed = files(alphaDir);
  await page.keyboard.type("more\n");   // the caret is back in the editor
  out.alphaFilesAfter = await until(async () => { const f = files(alphaDir); return f && f["plan-monday.md"] === "alpha note\nmore\n" ? f : null; }, SLOW) || files(alphaDir);
});
console.log(JSON.stringify(out));
await ctx.close();
