// CFG-1457 part 1 in a real headless Chrome (tests/test_sendqueue_chrome.py). The user 2026-12-11: "oh and wait until thit shows
// in the console then send this one - thats not the level of automation i would have expected in 2026"; "i should not need to
// press sdend again for something easily automatable and predictable"; "it is a common use case to type two lines in short
// succession, cant be so hard, thats what i ordered the queue for". In the slowpoke session's tab: a 2,000-character line, then
// 1 s later a short one. The fake driver types ~3 s per 1,000 characters and writes each line into the session's transcript.
// Measured every 200 ms: what the queue above the input box says about each line, whether a "send again" ever shows, and that
// both lines leave the queue by themselves once the transcript shows them. Prints one JSON line.
// Usage: node tests/sendqueue.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sendqueue-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:slowpoke']", { timeout: 30000 });
await page.click(".tile[data-id='project:slowpoke']");
await page.waitForFunction(() => activeTab === "slowpoke" && document.querySelector("#chat-log .msg"), null, { timeout: 15000 });
await page.waitForTimeout(500);

const LONG = "a long line to the session, typed in pieces. ".repeat(50).slice(0, 1999) + ".";   // 2,000 characters
const look = () => page.evaluate(() => ({
  t: Date.now(),
  rows: [...document.querySelectorAll("#sendq .sq-item")].map((r) => ({ text: (r.querySelector(".sq-text")?.textContent || "").slice(0, 24),
    state: r.querySelector(".sq-state")?.textContent || "", again: !!r.querySelector(".sq-again") })),
  input: document.querySelector("#chat-in")?.value ?? null,
}));
const trace = [];
await page.fill("#chat-in", LONG);
await page.press("#chat-in", "Enter");
const t0 = Date.now();
await page.waitForTimeout(1000);
await page.fill("#chat-in", "and the second line");
await page.press("#chat-in", "Enter");
out.afterSecond = await look();
for (let i = 0; i < 100; i++) {   // up to 20 s, every 200 ms
  const l = await look();
  trace.push({ ms: l.t - t0, rows: l.rows });
  if (i > 5 && !l.rows.length) break;
  await page.waitForTimeout(200);
}
if (shot) await page.screenshot({ path: shot });
out.labels = {};
for (const s of trace) for (const r of s.rows) (out.labels[r.text] ||= []).includes(r.state) || out.labels[r.text].push(r.state);
out.everAgain = trace.some((s) => s.rows.some((r) => r.again));
out.emptyAt = trace.find((s, i) => i > 5 && !s.rows.length)?.ms ?? null;
out.trace = trace.filter((_, i) => i % 5 === 0).map((s) => ({ ms: s.ms, rows: s.rows.map((r) => `${r.text}|${r.state}${r.again ? "|AGAIN" : ""}`) }));
out.inputAfter = (await look()).input;
console.log(JSON.stringify(out));
await ctx.close();
