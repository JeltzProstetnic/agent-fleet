// CFG-1347 in a real headless Chrome against a test server with fixture mail (tests/test_msgs_chrome.py): the People widget's
// messages tabs (the DEV Q-1347-ROW, Q-1347-3..7) — the count on the tab and the dot on a person's tile, the rows (face, channel
// icon, sender, one line, time; unread bold with a gold dot), "other" folded as one row that unfolds in place, a single click's
// side pane, a double click's mail tab in the chat with the input below (read here only), older mail loaded on scroll.
// Prints one JSON line of what it measured. Usage: node tests/msgs.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-msgs-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], requests = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("request", (r) => { if (r.url().includes("/api/messages")) requests.push(r.url().replace(base, "")); });
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const PEOPLE = ".area.people";
const seg = (m) => `${PEOPLE} > h2 .seg button[data-pm='${m}']`;
const rows = () => page.evaluate((P) => [...document.querySelectorAll(`${P} .mlist > .mrow`)].map((r) => {
  const dot = r.querySelector(".mdot"), img = r.querySelector(".mface img");
  return { key: r.dataset.key, sender: r.querySelector(".msender")?.textContent, line: r.querySelector(".mline")?.textContent,
    time: r.querySelector(".mtime")?.textContent, unread: r.classList.contains("unread"),
    bold: +getComputedStyle(r.querySelector(".msender")).fontWeight, dot: dot ? dot.textContent : null,
    dotBg: dot ? getComputedStyle(dot).backgroundColor : null, face: img ? img.getAttribute("src") : null,
    ch: r.querySelector(".mch")?.dataset.ch || null, subs: document.querySelectorAll(`${P} .mlist > .mrow.sub`).length };
}), PEOPLE);
const paneOf = () => page.evaluate(() => {
  const d = document.querySelector("#drawer");
  return { shown: !d.hidden, title: d.querySelector("h3")?.textContent, text: d.textContent,
    buttons: [...d.querySelectorAll("button")].map((b) => b.textContent.trim()), tabs: document.querySelectorAll(".area.chat .tab.msg-tab").length };
});

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(`${PEOPLE} .tile[data-id='person:ann-ex']`, { timeout: 30000 });
await page.waitForSelector(`${seg("messages")} .mcount`, { timeout: 30000 });   // the first /api/messages answer is in
out.seg = await page.$$eval(`${PEOPLE} > h2 .seg button`, (b) => b.map((x) => (x.querySelector(".mlab") || x).textContent.trim()));
out.count = await page.$eval(`${seg("messages")} .mcount`, (c) => c.textContent);
out.tileDots = await page.evaluate((P) => Object.fromEntries([...document.querySelectorAll(`${P} .tile[data-id^='person:']`)]
  .filter((t) => t.querySelector(".mdot")).map((t) => [t.dataset.id, getComputedStyle(t.querySelector(".mdot")).backgroundColor])), PEOPLE);

// messages: grouped by person
await page.click(seg("messages"));
await page.waitForSelector(`${PEOPLE} .mlist > .mrow.other`, { timeout: 10000 });
await page.waitForTimeout(300);
if (shot) await page.screenshot({ path: shot });
out.grouped = await rows();
await page.click(`${PEOPLE} .mlist > .mrow.other`);
await page.waitForSelector(`${PEOPLE} .mlist > .mrow.sub`, { timeout: 5000 });
out.unfolded = await page.$$eval(`${PEOPLE} .mlist > .mrow.sub`, (r) => r.map((x) => x.dataset.key));
await page.click(`${PEOPLE} .mlist > .mrow.other`);
await page.waitForTimeout(200);
out.refolded = await page.$$eval(`${PEOPLE} .mlist > .mrow.sub`, (r) => r.length);
await page.click(`${PEOPLE} .mlist > .mrow[data-key='person:ann-ex']`);
await page.waitForSelector("#drawer:not([hidden])", { timeout: 5000 });
out.groupPane = await paneOf();
await page.click("#drawer .x");

// by time: newest first; a single click on a mail opens its pane
await page.click(seg("bytime"));
await page.waitForSelector(`${PEOPLE} .mlist[data-mode='bytime'] > .mrow`, { timeout: 5000 });
out.bytime = await rows();
await page.click(`${PEOPLE} .mlist > .mrow[data-key='mail:<c1@t>']`);
await page.waitForSelector("#drawer:not([hidden])", { timeout: 5000 });
out.mailPane = await paneOf();
await page.click("#drawer .x");

// a double click: the mail as a tab in the chat, the chat input below it
await page.dblclick(`${PEOPLE} .mlist > .mrow[data-key='mail:<a1@t>']`);
await page.waitForSelector(".area.chat .mailview .mcard", { timeout: 5000 });
await page.waitForTimeout(600);   // a single click's pane would have opened by now
out.dbl = await page.evaluate(async (P) => {
  const tab = document.querySelector(".area.chat .tab.msg-tab[data-msgtab='msg:mail:<a1@t>']");
  const view = document.querySelector(".area.chat .mailview"), input = document.querySelector(".area.chat #chat-in");
  const row = document.querySelector(`${P} .mlist > .mrow[data-key='mail:<a1@t>']`);
  const api = await (await fetch("/api/messages?view=time&limit=200")).json();
  return { tab: !!tab, tabOn: !!tab?.classList.contains("on"), paneHidden: document.querySelector("#drawer").hidden,
    text: view?.textContent || "", input: !!input, inputTop: input?.getBoundingClientRect().top, viewBottom: view?.getBoundingClientRect().bottom,
    rowUnread: !!row?.classList.contains("unread"), count: document.querySelector(`${P} > h2 .seg button[data-pm='messages'] .mcount`)?.textContent || "",
    read: JSON.parse(localStorage.getItem("aos.msgRead") || "[]"), serverUnread: api.messages.find((m) => m.id === "<a1@t>")?.unread };
}, PEOPLE);

// scrolling to the end of the list loads older mail (before=)
const had = new Set((await rows()).map((r) => r.key));
await page.hover(`${PEOPLE} .mlist`);
await page.evaluate((P) => { const b = document.querySelector(`${P} > .body`); b.scrollTop = b.scrollHeight; }, PEOPLE);
await page.mouse.wheel(0, 600);
await page.waitForSelector(`${PEOPLE} .mlist > .mrow[data-key='mail:<b3@t>']`, { timeout: 10000 }).catch(() => {});
out.scroll = { requests, older: (await rows()).map((r) => r.key).filter((k) => !had.has(k)) };
console.log(JSON.stringify(out));
await ctx.close();
