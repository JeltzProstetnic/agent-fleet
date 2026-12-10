// Chat attachments and baskets in a real Chrome (CFG-1265, CFG-1273, Q-ATTACH-HOW): the 📎 split button sits left of the
// mic, the hints row is gone; a file dropped onto the chat, a pasted screenshot and a file picked in the 📎 dialog become
// chips, × removes one, Send takes the rest along; the picker's Drop area takes a dropped file and pasted words into its
// basket; a drag over the page brings Documents › baskets forward and lets it go again; the 📎's ▾ attaches a basket.
// The fleet client is a stub (tests/test_attach_chrome.py): nothing reaches a real session. Prints one JSON line.
// Usage: node tests/attach.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-attach-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
const errors = [], out = {};
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const sends = [];
page.on("request", (r) => { if (/\/send$|\/api\/chat$/.test(new URL(r.url()).pathname)) sends.push({ path: new URL(r.url()).pathname, body: JSON.parse(r.postData() || "{}") }); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#chat-in", { timeout: 30000 });
await page.waitForTimeout(1200);
const settle = () => page.waitForTimeout(700);
const chips = () => page.$$eval(".area.chat .attachrow .att", (a) => a.map((c) => ({ name: c.querySelector(".nm")?.textContent || "", busy: c.classList.contains("busy") })));

// 1. the bar: input, 📎 split, mic split, Send — and no hints row
out.bar = await page.evaluate(() => [...document.querySelector(".area.chat .chatbar").children].map((c) => c.id || (c.matches("button") ? c.textContent.trim() : c.className)));
out.hints = await page.evaluate(() => !!document.querySelector(".area.chat .hints"));
// 2. a session tab
await page.evaluate(() => openTab("alpha"));
await page.waitForFunction(() => /alpha/.test(document.querySelector("#chat-in")?.placeholder || ""), null, { timeout: 10000 });
// 3. a file dropped onto the chat
await page.evaluate(() => {
  const dt = new DataTransfer(); dt.items.add(new File(["hello from a drop"], "note.txt", { type: "text/plain" }));
  const t = document.querySelector(".area.chat .chat");
  for (const type of ["dragenter", "dragover", "drop"]) t.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer: dt }));
});
await page.waitForFunction(() => document.querySelectorAll(".area.chat .attachrow .att:not(.busy)").length === 1, null, { timeout: 10000 });
// 4. a screenshot pasted into the input
await page.evaluate(() => {
  const png = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="), (c) => c.charCodeAt(0));
  const dt = new DataTransfer(); dt.items.add(new File([png], "image.png", { type: "image/png" }));
  document.querySelector("#chat-in").dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
});
await page.waitForFunction(() => document.querySelectorAll(".area.chat .attachrow .att:not(.busy)").length === 2, null, { timeout: 10000 });
// 5. a file picked in the 📎 dialog, then × on it
const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.click("#attach")]);
await chooser.setFiles({ name: "drop-me.md", mimeType: "text/markdown", buffer: Buffer.from("not this one") });
await page.waitForFunction(() => document.querySelectorAll(".area.chat .attachrow .att:not(.busy)").length === 3, null, { timeout: 10000 });
out.chips3 = await chips();
await page.click(".area.chat .attachrow .att:nth-child(3) .x");
await settle();
out.chips2 = await chips();
// 6. Send: the words and the two chips go; the chips are gone afterwards
await page.fill("#chat-in", "hello there");
await page.click(".area.chat .chatbar button.solid");
await page.waitForFunction(() => !document.querySelector(".area.chat .attachrow .att"), null, { timeout: 10000 });
await settle();
out.afterSend = await chips();
// 7. a Drop area from the picker: a dropped file and pasted words go into its basket
await page.evaluate(async () => { await api("/api/empty", { op: "add" }); await load(); });
await page.waitForSelector("#desk .area.empty .wpick button[data-w='drop']", { timeout: 10000 });
await page.click("#desk .area.empty .wpick button[data-w='drop']");
await page.waitForSelector("#desk .area.drop .basket", { timeout: 10000 });
out.dropEmpty = await page.$eval("#desk .area.drop .basket", (b) => b.textContent.trim());
out.dropHead = await page.$eval("#desk .area.drop > h2", (h) => h.textContent.trim());
await page.evaluate(() => {
  const dt = new DataTransfer(); dt.items.add(new File(["basket file"], "in-basket.txt", { type: "text/plain" }));
  const b = document.querySelector("#desk .area.drop .basket");
  for (const type of ["dragenter", "dragover", "drop"]) b.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer: dt }));
});
await page.waitForFunction(() => document.querySelectorAll("#desk .area.drop .basket .bitem").length === 1, null, { timeout: 10000 });
await page.evaluate(() => {
  const dt = new DataTransfer(); dt.setData("text/plain", "remember the milk");
  document.querySelector("#desk .area.drop .basket").dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
});
await page.waitForFunction(() => document.querySelectorAll("#desk .area.drop .basket .bitem").length === 2, null, { timeout: 10000 });
out.basketItems = await page.$$eval("#desk .area.drop .basket .bitem", (a) => a.map((i) => i.querySelector(".nm").textContent));
// 8. a drag over the page brings Documents › baskets forward; when it stops, Documents shows what it showed before
const tabBefore = await page.evaluate(() => topicMode);
await page.evaluate(() => {
  const dt = new DataTransfer(); dt.items.add(new File(["x"], "x.txt", { type: "text/plain" }));
  document.querySelector("#desk").dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, dataTransfer: dt }));
});
await page.waitForTimeout(150);
out.overlay = await page.evaluate(() => { const o = document.querySelector(".area.topics .basket-over"); return o ? { targets: [...o.querySelectorAll("[data-basket]")].map((x) => x.dataset.basket), lit: document.querySelector(".area.topics > h2 .seg button.on")?.textContent } : null; });
await page.waitForTimeout(1200);
out.overlayAfter = await page.evaluate(() => !!document.querySelector(".area.topics .basket-over"));
out.tabAfter = await page.evaluate(() => topicMode);
out.tabBefore = tabBefore;
// 9. the 📎's ▾ attaches the basket; Send takes its items along
await page.click("#attach-more");
await page.waitForSelector(".attmenu .bpick", { timeout: 5000 });
out.menu = await page.$$eval(".attmenu .bpick", (b) => b.map((x) => x.textContent.trim()));
await page.click(".attmenu .bpick");
await page.waitForFunction(() => document.querySelectorAll(".area.chat .attachrow .att").length === 2, null, { timeout: 5000 });
out.basketChips = await chips();
await page.fill("#chat-in", "use the basket");
await page.press("#chat-in", "Enter");
await page.waitForFunction(() => !document.querySelector(".area.chat .attachrow .att"), null, { timeout: 10000 });
await settle();
out.sends = sends;
// CFG-1366: until the transcript shows it, the sent line waits in the queue above the input box (#sendq), drawn the same way
out.log = await page.$$eval("#chat-log .msg.me, #sendq .sq-text", (m) => m.map((x) => ({ text: x.querySelector(".mt")?.textContent ?? x.textContent, chips: [...x.querySelectorAll(".att .nm")].map((c) => c.textContent) })));
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
