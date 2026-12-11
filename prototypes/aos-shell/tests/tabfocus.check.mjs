// CFG-1450 in a real headless Chrome against the websend desk (tests/test_tabfocus_chrome.py: sessions cfg-agent-fleet and waity,
// one docked browser window in the server's mirror, the persona companion; nothing is typed into any real session). The user,
// verbatim: "click on a chat tab button or any tab with a llm inputbox should not only bring that tab to the front but also put the
// cursor (focus) to the inputbox." Each tab clicked with the mouse: that tab in front AND its input box focused, the caret at the
// end of what is already in it. Usage: node tabfocus.check.mjs <base> <coordinator>; prints one JSON line; exit 0.
import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base, coord] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE || readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const { chromium } = await import(pc);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const errors = [], out = {};
const step = async (name, f) => { process.stderr.write(`step: ${name}\n`); try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 500)}`); } };
const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--window-size=1600,1000"] });
const page = await browser.newPage({ viewport: { width: 1600, height: 1000 } });
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 300)));
await page.route(/\/api\/persona-chat\/companion$/, (r) => r.fulfill({ json: { name: "Companion", light: false, pending: false, messages: [], status: { state: "ready" } } }));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });
// what has the focus: the input box (its draft key = its tab), the caret, the tab in front
const focus = () => page.evaluate(() => { const a = document.activeElement;
  return { tab: activeTab, id: a ? a.id || a.className || a.tagName : null, draft: a && a.dataset ? a.dataset.draft || null : null,
    caret: a && typeof a.selectionStart === "number" ? [a.selectionStart, a.selectionEnd, a.value.length] : null }; });
const settle = () => page.waitForTimeout(400);
const blur = async () => { await page.mouse.click(5, 990); await page.evaluate(() => document.activeElement?.blur?.()); };

await step("a session tab clicked: in front, its input box focused", async () => {
  await blur();
  await page.click(".area.chat .tabs > .tab[data-tab='waity']");
  await settle();
  out.session = await focus();
});
await step("half a line typed there, another tab, back: focused again, the caret at the end of his words", async () => {
  await page.keyboard.type("half a line");
  await page.click(`.area.chat .tabs > .tab[data-tab='${coord}']`);
  await settle();
  out.home = await focus();
  await page.click(".area.chat .tabs > .tab[data-tab='waity'] .tname");   // on its name, as he clicks it
  await settle();
  out.back = await focus();
});
await step("the docked browser's website button: its input box below the page focused", async () => {
  await blur();
  await page.waitForSelector(".area.chat .tabs > .site-tab", { timeout: 8000 });
  await page.click(".area.chat .tabs > .site-tab .tname");
  await settle();
  out.site = await focus();
});
await step("a persona chat's tab: her input box focused", async () => {
  await page.evaluate(() => openTab("persona:companion"));
  await page.waitForFunction(() => activeTab === "persona:companion" && !!document.querySelector("#chat-in"), null, { timeout: 8000 });
  await page.click(`.area.chat .tabs > .tab[data-tab='${coord}']`);
  await settle();
  await blur();
  await page.click(".area.chat .tabs > .tab[data-tab='persona:companion']");
  await settle();
  out.persona = await focus();
});
console.log(JSON.stringify({ ...out, errors }));
await browser.close();
