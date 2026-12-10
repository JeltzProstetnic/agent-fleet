// CFG-1324 in a real headless Chrome (tests/test_console_chrome.py): the console view of a session with every line kind. The
// console's text is the input box's size by default; the gear in its header opens the controls; each setting applies and this
// device keeps it (CFG-1362: localStorage, the server's copy untouched); a reload shows the same; Settings › Console shows the
// same values; reset returns to the theme. Prints one
// JSON line. Usage: node tests/console.check.mjs <afos-base> [columns|mosaic] [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotPath = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-console-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });   // the console view (not in sandboxed frames)
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const get = async (p) => (await fetch(base + p)).json();
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });

const open = async () => {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
  await page.click(".tile[data-id='project:waity']");
  await page.waitForSelector("#chat-log .console .cl.result", { timeout: 15000 });
  await page.waitForTimeout(300);
};
const measure = () => page.evaluate(() => {
  const c = document.querySelector("#chat-log .console"), cs = getComputedStyle(c);
  const col = (k) => getComputedStyle(c.querySelector(".cl." + k)).color;
  return { size: cs.fontSize, bg: cs.backgroundColor, colors: { user: col("user"), assistant: col("assistant"), tool: col("tool"), result: col("result") } };
});
const popValues = (root) => page.evaluate((root) => {
  const q = (k) => document.querySelector(`${root} .conset [data-con='${k}']`);
  return { size: q("size").value, user: q("user").value, assistant: q("assistant").value, tool: q("tool").value, result: q("result").value, bg: q("bg").value, opacity: q("opacity").value };
}, root);
const setControl = async (root, key, value) => {   // like a user: a typed value or a picked colour, then the control's change
  await page.$eval(`${root} .conset [data-con='${key}']`, (n, v) => { n.value = v; n.dispatchEvent(new Event("input", { bubbles: true })); n.dispatchEvent(new Event("change", { bubbles: true })); }, value);
  await page.waitForTimeout(250);
};

await open();
const out = { errors, layout: await page.evaluate(() => S.layout.mode), consoleView: await page.evaluate(() => !!document.querySelector("#chat-log .console")) };
out.kinds = await page.evaluate(() => [...document.querySelectorAll("#chat-log .console .cl")].slice(0, 4).map((n) => n.className.replace("cl ", "")));
out.default = { console: (await measure()).size, input: await page.evaluate(() => getComputedStyle(document.querySelector("#chat-in")).fontSize) };
// the gear in the console's header (the chat's tab row, beside chat | console)
const gear = ".area.chat .tabs .congear";
out.gear = { inHeader: !!(await page.$(gear)), closedBefore: await page.evaluate(() => document.querySelector("#conpop").hidden) };
await page.click(gear);
await page.waitForSelector("#conpop .conset", { timeout: 5000 });
out.gear.openAfter = await page.evaluate(() => !document.querySelector("#conpop").hidden);
out.gear.controls = await page.evaluate(() => [...document.querySelectorAll("#conpop .conset [data-con]")].map((n) => n.dataset.con));
out.gear.reset = await page.$eval("#conpop .conset .con-reset", (n) => ({ text: n.textContent, disabled: n.disabled }));
out.gear.sizeShown = await page.$eval("#conpop .conset [data-con='size']", (n) => n.value);
out.gear.sizeNote = await page.$eval("#conpop .conset .con-sizenote", (n) => n.textContent);
// each setting, from the popover; the server's copy after
await setControl("#conpop", "size", "20");
await setControl("#conpop", "user", "#ff8800");
await setControl("#conpop", "tool", "#00ff00");
await setControl("#conpop", "result", "#888888");
await setControl("#conpop", "bg", "#101820");
await setControl("#conpop", "opacity", "40");
await page.waitForTimeout(400);
const srv = await get("/api/console");
const kept = () => page.evaluate(() => JSON.parse(localStorage.getItem("aos.console") || "null"));   // this device's (CFG-1362)
out.applied = { console: await measure(), popoverStillOpen: await page.evaluate(() => !document.querySelector("#conpop").hidden),
  server: { size: srv.size, user: srv.user, assistant: srv.assistant, tool: srv.tool, result: srv.result, bg: srv.bg, opacity: srv.opacity },
  device: await kept() };
// a reload: the same look from the server; the popover shows the kept values
await open();
await page.click(gear);
await page.waitForSelector("#conpop .conset", { timeout: 5000 });
out.afterReload = { console: await measure(), popover: await popValues("#conpop") };
if (shotPath) {   // the open popover with its values, beside the picture of the console: <shot>-popover.png
  const g = await page.$eval(gear, (n) => n.getBoundingClientRect().toJSON()), p = await page.$eval("#conpop", (n) => n.getBoundingClientRect().toJSON());
  const x = Math.max(0, Math.min(g.x, p.x) - 40), y = Math.max(0, g.y - 16);
  await page.screenshot({ path: shotPath.replace(/\.png$/, "-popover.png"), clip: { x, y, width: Math.min(2560 - x, Math.max(g.right, p.right) - x + 40), height: Math.min(1300 - y, p.bottom - y + 16) } });
}
await page.keyboard.press("Escape");
// Settings › Console: the same controls, the same values
await page.evaluate(() => openPanel("settings"));
await page.waitForSelector("#infra .isec.console-set .conset [data-con='size']", { timeout: 10000 });
out.settings = { section: await page.$eval("#infra .isec.console-set h4", (n) => n.textContent), values: await popValues("#infra .isec.console-set"),
  sizeNote: await page.$eval("#infra .isec.console-set .conset .con-sizenote", (n) => n.textContent) };
await page.evaluate(() => openPanel("settings"));   // closed again for the picture
await page.waitForTimeout(200);
if (shotPath) {
  const r = await page.$eval(".area.chat", (n) => { const b = n.getBoundingClientRect(); return { x: b.x, y: b.y, width: b.width, height: b.height }; });
  await page.screenshot({ path: shotPath, clip: { x: Math.max(0, r.x - 8), y: Math.max(0, r.y - 8), width: r.width + 16, height: Math.min(r.height + 16, 1300 - r.y) } });
}
// reset, from Settings
await page.evaluate(() => openPanel("settings"));
await page.waitForSelector("#infra .isec.console-set .conset .con-reset", { timeout: 10000 });
await page.click("#infra .isec.console-set .conset .con-reset");
await page.waitForTimeout(500);
const after = await get("/api/console");
out.reset = { console: await measure(), server: { custom: after.custom, size: after.size }, device: await kept() };
await page.evaluate(() => openPanel("settings"));
// the + step from the gear's popover: one px up from the input box's size — and the line a reader is at stays the line he is
// at (the text grows, so the pixel offset may not: CFG-1323 is about the place in the text, not the number)
const topLine = () => page.evaluate(() => { const l = document.querySelector("#chat-log"), top = l.getBoundingClientRect().top;
  return [...l.querySelectorAll(".console .cl")].findIndex((n) => n.getBoundingClientRect().bottom > top + 1); });
await page.evaluate(() => { document.querySelector("#chat-log").scrollTop = 300; });
const before = { top: await page.evaluate(() => Math.round(document.querySelector("#chat-log").scrollTop)), line: await topLine() };
await page.click(gear);
await page.waitForSelector("#conpop .conset .con-step[data-dir='1']", { timeout: 5000 });
const was = await page.$eval("#conpop .conset [data-con='size']", (n) => n.value);
await page.click("#conpop .conset .con-step[data-dir='1']");
await page.waitForTimeout(400);
out.stepped = { size: was + "→" + await page.$eval("#conpop .conset [data-con='size']", (n) => n.value), console: (await measure()).size };
out.scrollKept = { before, after: { top: await page.evaluate(() => Math.round(document.querySelector("#chat-log").scrollTop)), line: await topLine() } };
out.gearInChatView = await page.evaluate(() => { localStorage.setItem("aos.expert", ""); expert = false; render(); return !!document.querySelector(".area.chat .tabs .congear"); });
await ctx.close();
console.log(JSON.stringify(out));
