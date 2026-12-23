// CFG-1697 (the user 2026-12-23 00:1x: "every time i change tab in the main chat widget the people widget rebuilds slowly and
// visibly") in a real headless Chrome on tests/perf_idle.py's fixture desk: a click on another tab of the chat redraws the chat
// alone — People, Projects and every other widget stay the very same DOM nodes (marked before the click) — and the chat shows
// the tab clicked. Prints one JSON line. Usage: node tests/tabswitch.check.mjs <afos-base>
import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const browser = await chromium.launch({ executablePath: exe, headless: true, chromiumSandbox: true });
const page = await (await browser.newContext({ viewport: { width: 2560, height: 1300 } })).newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });
await page.waitForTimeout(1500);

const out = { errors };
// two tabs of the chat's own row other than the one shown: the switch goes there and back
const tabsNow = () => page.evaluate(() => [...document.querySelectorAll(".area.chat > .body .tabs .tab[data-tab], .area.chat .tabs .tab[data-tab]")]
  .filter((t) => !t.closest(".area.chatw")).map((t) => ({ tab: t.dataset.tab, on: t.classList.contains("on") || t.classList.contains("active") })));
out.tabs = await tabsNow();
const others = out.tabs.filter((t) => !t.on).map((t) => t.tab);
out.target = others[0] ?? null;
// every widget but the chat, marked: a rebuilt one is a new node without the mark
out.marked = await page.evaluate(() => {
  const ws = [...document.querySelectorAll("#desk .area")].filter((a) => !a.classList.contains("chat"));
  ws.forEach((a, i) => { a.__mark = i + 1; });
  return ws.map((a) => [...a.classList].filter((c) => c !== "area").join("."));
});
out.peopleBefore = await page.evaluate(() => !!document.querySelector("#desk .area.people"));
if (out.target) {
  await page.evaluate((t) => [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].find((b) => b.dataset.tab === t && !b.closest(".area.chatw")).click(), out.target);
  await page.waitForTimeout(1200);
}
out.after = await page.evaluate(() => {
  const ws = [...document.querySelectorAll("#desk .area")].filter((a) => !a.classList.contains("chat"));
  return { rebuilt: ws.filter((a) => !a.__mark).map((a) => [...a.classList].filter((c) => c !== "area").join(".")),
    peopleKept: !!document.querySelector("#desk .area.people")?.__mark };
});
out.tabsAfter = await tabsNow();
out.logTab = await page.evaluate(() => document.querySelector("#chat-log")?.dataset.tab ?? null);
await browser.close();
console.log(JSON.stringify(out));
