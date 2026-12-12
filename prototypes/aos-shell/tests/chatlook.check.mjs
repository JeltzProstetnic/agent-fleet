// CFG-1357 in a real headless Chrome (tests/test_chatlook_chrome.py), on tests/test_qpin_chrome.py's offline test server. The user
// 2026-12-11: "the noprmal chat view is still missing its settings menu"; Q-1324-BUILDER 2026-12-08: "1 plus settings for chat window
// Styling later." The chat view gets its gear beside chat | console, as the console view has its own (CFG-1324): text size, his
// bubbles, the replies' bubbles, the background and its opacity — this device's own (localStorage, CFG-1362); the chat widgets'
// chat views look the same; a reload keeps it; Settings › Chat shows the same; reset is today's look again. Prints one JSON line.
// Usage: node tests/chatlook.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatlook-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const open = async () => {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector("#chat-log .msg.me", { timeout: 30000 });
  await page.waitForSelector("#chat-log .msg.ai", { timeout: 30000 });
  await page.waitForTimeout(400);
};
const measure = (sel = "#chat-log") => page.evaluate((sel) => {
  const log = document.querySelector(sel);
  if (!log) return null;
  const me = log.querySelector(".msg.me"), ai = log.querySelector(".msg.ai"), cs = (n) => (n ? getComputedStyle(n) : null);
  return { size: cs(me)?.fontSize, meBg: cs(me)?.backgroundColor, me: cs(me)?.color, aiSize: cs(ai)?.fontSize, aiBg: cs(ai)?.backgroundColor,
    ai: cs(ai?.querySelector(".tx"))?.color, aiVar: cs(log).getPropertyValue("--chat-ai").trim() || null, aiPc: ai?.dataset.pc || null,
    bg: cs(log).backgroundColor, look: log.classList.contains("chatlook") };
}, sel);
const gears = () => page.evaluate(() => ({ chat: !!document.querySelector(".area.chat .tabs .chatgear"), console: !!document.querySelector(".area.chat .tabs .congear") }));
const setControl = async (root, key, value) => {   // like a user: a typed value or a picked colour, then the control's change
  await page.$eval(`${root} .chatset [data-chat='${key}']`, (n, v) => { n.value = v; n.dispatchEvent(new Event("input", { bubbles: true })); n.dispatchEvent(new Event("change", { bubbles: true })); }, value);
  await page.waitForTimeout(200);
};
const values = (root) => page.evaluate((root) => Object.fromEntries([...document.querySelectorAll(`${root} .chatset [data-chat]`)].map((n) => [n.dataset.chat, n.value])), root);

await open();
out.default = await measure();
out.gears = await gears();
await page.click(".area.chat .tabs .chatgear");
await page.waitForSelector("#conpop .chatset", { timeout: 5000 });
out.popover = { head: await page.$eval("#conpop .dm-hd", (n) => n.textContent), controls: await page.evaluate(() => [...document.querySelectorAll("#conpop .chatset [data-chat]")].map((n) => n.dataset.chat)),
  values: await values("#conpop"), reset: await page.$eval("#conpop .chatset .con-reset", (n) => n.disabled), note: await page.$eval("#conpop .chatset .con-sizenote", (n) => n.textContent) };
await setControl("#conpop", "size", "18");
await setControl("#conpop", "me", "#000000");
await setControl("#conpop", "meBg", "#ffd166");
await setControl("#conpop", "ai", "#111111");
await setControl("#conpop", "aiBg", "#ffffff");
await setControl("#conpop", "bg", "#203040");
await page.waitForTimeout(300);
out.applied = { chat: await measure(), opacityShown: await page.$eval("#conpop .chatset [data-chat='opacity']", (n) => n.value),
  device: await page.evaluate(() => JSON.parse(localStorage.getItem("aos.chat") || "null")), stillOpen: await page.evaluate(() => !document.querySelector("#conpop").hidden) };
// a reply without a persona's colours (no bold name it opens with): the chat's replies' text colour
out.plainReply = await page.evaluate(() => {
  const p = activeTab, v = viewIn(p, placeView("chat"));
  keepView(p, { ...v, messages: [...v.messages, { role: "assistant", text: "a reply of nobody in particular", id: "plain-1" }] });
  fillLog(document.querySelector("#chat-log"));
  const last = [...document.querySelectorAll("#chat-log .msg.ai")].at(-1);
  return { pc: last.dataset.pc || null, color: getComputedStyle(last.querySelector(".tx")).color, bg: getComputedStyle(last).backgroundColor };
});
if (shot) await page.screenshot({ path: shot });
await page.keyboard.press("Escape");
// a chat widget beside the chat, showing alpha in its chat view: the same look
await page.evaluate(async () => { const r = await api("/api/empty", { op: "add" }); await load();
  const f = await api("/api/widget", { op: "fill", id: r.id, key: "chat", ...placed(r.id) }); await load();
  chatwSet(f.key, { tabs: ["alpha"], active: "alpha" }); });
await page.waitForSelector(".area.chatw .pane-log .msg.ai", { timeout: 15000 }).catch(() => {});
await page.waitForTimeout(500);
out.widget = await measure(".area.chatw .pane-log");
// the chat in its console view: no chat look there, and its gear is the console's
await page.click(".area.chat .tabs .seg.expert button:last-child");
await page.waitForSelector("#chat-log .console", { timeout: 10000 }).catch(() => {});
await page.waitForTimeout(400);
out.console = { gears: await gears(), look: await page.evaluate(() => document.querySelector("#chat-log").classList.contains("chatlook")),
  bg: await page.evaluate(() => getComputedStyle(document.querySelector("#chat-log")).backgroundColor) };
await page.click(".area.chat .tabs .seg.expert button:first-child");
await page.waitForSelector("#chat-log .msg.ai", { timeout: 10000 }).catch(() => {});
// a reload: this device keeps it
await open();
out.reload = await measure();
// Settings › Chat: the same values; its reset is today's look again
await page.evaluate(() => openPanel("settings"));
await page.waitForSelector("#infra .isec.chat-set .chatset [data-chat='size']", { timeout: 10000 });
out.settings = { head: await page.$eval("#infra .isec.chat-set h4", (n) => n.textContent), values: await values("#infra .isec.chat-set") };
await page.click("#infra .isec.chat-set .chatset .con-reset");
await page.waitForTimeout(400);
await page.evaluate(() => openPanel("settings"));
await page.waitForTimeout(300);
out.reset = { chat: await measure(), device: await page.evaluate(() => JSON.parse(localStorage.getItem("aos.chat") || "null")) };
console.log(JSON.stringify(out));
await ctx.close();
