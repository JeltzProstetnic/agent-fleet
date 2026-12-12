// CFG-1457 hold in a real headless Chrome (tests/test_sendqueue_chrome.py). Decided on the user's "i should not need to press send
// again for something easily automatable and predictable": the lines queued behind a really refused line are held, not refused,
// and go in by themselves, in order, once the refused line went in. In the slowpoke session's tab: a 2,000-character line the
// fake driver refuses (a dialog) while <stub>/refuse exists, 1 s later a short line (queued, then held); once refused, a third
// line (held behind them). Then the dialog is gone, he clicks "send again" on the refused line — only that one — and every line
// goes in by itself. Measured: each line's state and buttons, the "send again" request's body, the queue emptying, what was
// typed. Prints one JSON line. Usage: node tests/sendhold.check.mjs <afos-base> <stub-dir> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync, unlinkSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, stub, shot] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sendhold-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
const errors = [], out = { errors }, posts = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("request", (r) => { if (r.method() === "POST" && /\/api\/session\/slowpoke\/(send|release)$/.test(r.url())) posts.push({ url: r.url().replace(base, ""), body: r.postDataJSON() }); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:slowpoke']", { timeout: 30000 });
await page.click(".tile[data-id='project:slowpoke']");
await page.waitForFunction(() => activeTab === "slowpoke" && document.querySelector("#chat-log .msg"), null, { timeout: 15000 });
await page.waitForTimeout(500);

const LONG = "a long line to the session, typed in pieces. ".repeat(50).slice(0, 1999) + ".";   // 2,000 characters
const rows = () => page.evaluate(() => [...document.querySelectorAll("#sendq .sq-item")].map((r) => ({
  text: (r.querySelector(".sq-text")?.textContent || "").slice(0, 24), state: r.querySelector(".sq-state")?.textContent || "",
  again: !!r.querySelector(".sq-again"), x: !!r.querySelector(".sq-x") })));
const until = async (pred, ms) => { const end = Date.now() + ms; let v; while (Date.now() < end) { v = await rows(); if (pred(v)) return v; await page.waitForTimeout(200); } return v; };
const send = async (t) => { await page.fill("#chat-in", t); await page.press("#chat-in", "Enter"); };

await send(LONG);
await page.waitForTimeout(1000);
await send("and the second line");
out.queued = await until((v) => v.length === 2 && v[1].state !== "sending…", 2500);   // its POST answered: it waits
// the driver refuses the long line (~3 s): the second is held, the refused one has send again and ×
out.refused = await until((v) => v.length === 2 && v[0].again, 10000);
await send("a third one");
await page.waitForTimeout(1500);
out.held = await rows();
if (shot) await page.screenshot({ path: shot });
// the dialog is gone; he sends the refused line again — one click
unlinkSync(join(stub, "refuse"));
await page.click("#sendq .sq-item .sq-again");
const t0 = Date.now();
out.after = await until((v) => v.length === 0, 20000);
out.emptyMs = out.after.length === 0 ? Date.now() - t0 : null;
out.posts = posts.map((p) => ({ url: p.url, text: (p.body.text || "").slice(0, 16), again: p.body.again ?? null, send: p.body.send ?? null }));
console.log(JSON.stringify(out));
await ctx.close();
