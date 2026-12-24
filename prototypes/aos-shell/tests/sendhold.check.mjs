// CFG-1705 behaviour 3 in a real headless Chrome (tests/test_sendqueue_chrome.py; the owner, Q-1705-QUESTION "Hold it"): lines
// to a session that waits at a question are MAIL in its outbox — the tab says "waiting — at a question (its console)" on each,
// with no button — and go in by themselves, in order, right after the answer; nothing is ever typed into the question. In the
// slowpoke session's tab (its transcript holds an open AskUserQuestion): a 2,000-character line, 1 s later a short one, then a
// third. Then the answer: this script copies <stub>/slowpoke.answered.jsonl over the transcript, as Claude Code writes the
// result; the server's next poll wakes the idle session (the stub's nudge runs the real hook) and every line goes in. Measured:
// each line's state and buttons while waiting, the queue emptying afterwards, every POST's body. Prints one JSON line.
// (Before CFG-1705 this was the CFG-1457 "hold behind a refused line" flow, with a "send again" click; a refusal is gone with
// the typing path — the only refusals left are a session that is not running and a /logout line.)
// Usage: node tests/sendhold.check.mjs <afos-base> <stub-dir> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync, copyFileSync } from "node:fs";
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
await page.waitForTimeout(800);
await send("a third one");
// every POST answered: all three wait for the question, the tab saying so
out.waiting = await until((v) => v.length === 3 && v.every((r) => r.state.startsWith("waiting")), 6000);
await page.waitForTimeout(1500);
out.stillWaiting = await rows();
if (shot) await page.screenshot({ path: shot });
const box = join(stub, ".afd-msgs", ".lines", "slowpoke");
out.outboxBefore = existsSync(box) ? readdirSync(box).sort() : null;   // every line still a .json: nothing went in while the question was open
// he answers the question in its console: the transcript gets the result — the server's next poll wakes the session, the hook drains
copyFileSync(join(stub, "slowpoke.answered.jsonl"), join(stub, "slowpoke.jsonl"));
const t0 = Date.now();
out.after = await until((v) => v.length === 0, 25000);
out.emptyMs = out.after.length === 0 ? Date.now() - t0 : null;
out.posts = posts.map((p) => ({ url: p.url, text: (p.body.text || "").slice(0, 16), again: p.body.again ?? null, send: p.body.send ?? null }));
console.log(JSON.stringify(out));
await ctx.close();
