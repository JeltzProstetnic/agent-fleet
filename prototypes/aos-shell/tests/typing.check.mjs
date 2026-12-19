// CFG-1592 in a real headless Chrome (tests/test_typing_chrome.py), on tests/test_qpin_chrome.py's offline test server. The user
// 2026-12-18, verbatim: "afos bug: when typing into the inputbox frequently the cursor jumps back to the very beginning." He types
// at his own pace while the page redraws on its own timers (polls, a changed state, a full render): the check types character by
// character into the chat's input box and into a chat widget's, while the page redraws independently of the keystrokes, and
// reads after every character whether the box is still the same element, focused, holding every character, the caret at the end.
// Prints one JSON line. Usage: node tests/typing.check.mjs <afos-base> <columns|mosaic>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns"] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-typing-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, layout };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const wait = (ms) => page.waitForTimeout(ms);
await post("/api/mosaic", { mode: layout });
if (layout === "mosaic") await post("/api/empty", { op: "add" });
else await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
let statePoll = 0;
await page.route("**/api/state", async (r) => { const j = await (await r.fetch()).json(); j.poll_n = statePoll++; await r.fulfill({ json: j }); });   // every state read differs: load(true) redraws
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);

const TEXT = "the quick brown fox jumps over the lazy dog, 0123456789";
// the page redraws on its own clocks, never in step with the keys: a full render every 23 ms, the polls (fleet state, the tab, a
// changed state that redraws the desk) every 61 ms
const churnOn = (sel) => page.evaluate((sel) => {
  // where each key lands, read in the page as it lands: on the box with the caret at the end, on the box with the caret elsewhere
  // (at its start, the user's report), or on no box at all (the character is lost)
  window.__keys = { atEnd: 0, notEnd: 0, atStart: 0, offBox: 0 };
  window.__keyRec = (e) => { if (e.key.length !== 1) return; const a = document.activeElement, k = window.__keys;
    if (!a || !a.matches(sel)) { k.offBox++; return; }
    if (a.selectionStart === a.value.length) k.atEnd++; else { k.notEnd++; if (a.selectionStart === 0 && a.value) k.atStart++; } };
  document.addEventListener("keydown", window.__keyRec, true);
  window.__churn = [setInterval(() => render(), 23),
    setInterval(() => { loadFS().catch(() => {}); refreshTab().catch(() => {}); load(true).catch(() => {}); }, 61)];
}, sel);
const churnOff = () => page.evaluate(() => { (window.__churn || []).forEach(clearInterval); window.__churn = null;
  document.removeEventListener("keydown", window.__keyRec, true); return window.__keys; });
const read = (sel) => page.evaluate((s) => { const t = document.querySelector(s), a = document.activeElement;
  return { same: !!t && t.__mark === 1, focused: !!t && a === t, value: t ? t.value : null, start: t ? t.selectionStart : null, end: t ? t.selectionEnd : null }; }, sel);
async function typeInto(sel) {   // one character at a time; after each, how the box is
  await page.click(sel);
  await page.evaluate((s) => { document.querySelector(s).__mark = 1; }, sel);
  await churnOn(sel);
  const bad = [];
  let typed = "";
  for (const ch of TEXT) {
    await page.keyboard.type(ch);
    typed += ch;
    await wait(7 + (typed.length * 13) % 29);   // an uneven pace
    const r = await read(sel);
    if (!(r.same && r.focused && r.value === typed && r.start === typed.length && r.end === typed.length)) bad.push({ at: typed.length, ...r });
  }
  const keys = await churnOff();
  await wait(300);
  return { final: await read(sel), keys, bad: bad.slice(0, 8), badCount: bad.length };
}

// 1. the chat's own input box, the Coordinator's tab
out.chat = await typeInto(".area.chat #chat-in");
// 2. a chat widget beside it, a session tab in it, its input box
const eid = await page.evaluate(() => S.layout.empty[0] || null);
await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);
const W = ".area.chatw[data-w='chatw-1']";
await page.waitForSelector(W, { timeout: 10000 });
await wait(600);
await page.click(`${W} .tab-add`);
await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
await page.fill("#tabmenu input[data-kind='session']", "alpha");
await page.press("#tabmenu input[data-kind='session']", "Enter");
await page.waitForSelector(`${W} .pane-in`, { timeout: 10000 });
await wait(700);
out.widget = await typeInto(`${W} .pane-in`);
console.log(JSON.stringify(out));
await ctx.close();
