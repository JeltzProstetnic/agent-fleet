// CFG-1756 in a real headless Chrome (tests/test_wfwait_chrome.py), on tests/test_qpin_chrome.py's offline test server. The user
// 2026-12-24 19:1x: "track for cfg that this needs to be discernible better on the console. in the real console this is
// recognizable, in afos console mode it looks too similar to idling". The Coordinator's session is made to wait on a Workflow in
// the page's own polls (its fleet-state entry and its view: status "shell", state idle, the server's `wait`), then to idle. Measured:
// the Home chat ends in the wait's line (◯, the label, the send hint) instead of nothing; the console view shows that line right
// above its status line instead of the idle cursor; the chat tab's dot is the turning ring, not the idle blink; idle again, all
// three are the idle ones. Prints one JSON line. Usage: node tests/wfwait.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-wfwait-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const COORD = "cfg-agent-fleet";
const WAIT = { kind: "workflow", count: 1, name: "nightly-sweep-1", phase: 1, phases: 2, runtime: "55m50s", tokens: "340.3k",
  label: "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s" };
let waiting = true;   // what the page's polls say about the Coordinator: a workflow wait, or idle
await page.route("**/api/fleet-state", async (r) => {
  const j = await (await r.fetch()).json();
  if (j.sessions?.[COORD]) Object.assign(j.sessions[COORD], { live: true, state: "idle", wait: waiting ? WAIT : null, why: waiting ? WAIT.label : null });
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/[^/?]+(\?view=console)?$/, async (r) => {
  const j = await (await r.fetch()).json(), p = decodeURIComponent(new URL(r.request().url()).pathname.split("/").pop());
  if (j.live && p === COORD) Object.assign(j.live, { status: waiting ? "shell" : "idle", state: "idle", wait: waiting ? WAIT : null });
  await r.fulfill({ json: j });
});
await post("/api/mosaic", { mode: "columns" });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.evaluate((c) => { if (activeTab !== c) openTab(c); }, COORD);
await page.waitForFunction((c) => document.querySelector("#chat-log")?.dataset.tab === c && document.querySelector("#chat-log .msg"), COORD, { timeout: 15000 });
const until = async (fn, arg, ms = 14000) => { const t = Date.now(); try { await page.waitForFunction(fn, arg, { timeout: ms }); } catch { return null; } return Date.now() - t; };
const DOT = `.area.chat .tabs > .tab[data-tab='${COORD}'] .dot`;
const chat = () => page.evaluate(() => {
  const log = document.querySelector("#chat-log"), n = log && log.querySelector(":scope > .busy-wf");
  return { shown: !!n, last: n ? log.lastElementChild === n : null, label: n?.querySelector(".wlabel")?.textContent || null,
    hint: n?.querySelector(".whint")?.textContent || null, glyph: n?.querySelector(".wglyph")?.textContent || null,
    dots: !!log.querySelector(":scope > .busy-dots") };
});
const con = () => page.evaluate(() => {
  const box = document.querySelector("#chat-log > .console");
  if (!box) return null;
  const n = box.querySelector(":scope > .cl.wfwait, :scope > .cl.idle, :scope > .cl.busy"), st = box.querySelector(":scope > .cl.status");
  return { state: n ? n.className : null, aboveStatus: n ? n.nextElementSibling === st : null, text: n ? n.textContent : null,
    label: n?.querySelector(".wlabel")?.textContent || null, hint: n?.querySelector(".whint")?.textContent || null,
    colour: n?.querySelector(".wlabel") ? getComputedStyle(n.querySelector(".wlabel")).color : null,
    count: box.querySelectorAll(":scope > .cl.wfwait, :scope > .cl.idle, :scope > .cl.busy").length };
});
const dot = () => page.evaluate((s) => { const d = document.querySelector(s); const cs = d && getComputedStyle(d);
  return d ? { cls: d.className, anim: cs.animationName, border: cs.borderTopColor + "|" + cs.borderRightColor } : null; }, DOT);
// 1. chat mode: the wait's line at the log's end, the ring on the tab
out.chatOnMs = await until(() => !!document.querySelector("#chat-log > .busy-wf"));
out.chat = await chat();
out.dotOnMs = await until((s) => document.querySelector(s)?.classList.contains("workflow"), DOT);
out.dot = await dot();
if (process.env.AOS_SHOTS_DIR) await page.locator(".area.chat").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1756-chat-workflow.png") }).catch(() => {});
// 2. console mode: the line right above the status line, never the idle cursor
await page.evaluate(() => { localStorage.setItem("aos.expert", "1"); expert = true; render(); refreshTab(); });
await page.waitForSelector("#chat-log .console .cl.status", { timeout: 15000 }).catch(() => {});
out.conOnMs = await until(() => !!document.querySelector("#chat-log > .console > .cl.wfwait"));
out.con = await con();
if (process.env.AOS_SHOTS_DIR) await page.locator("#chat-log > .console").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1756-console-workflow.png") }).catch(() => {});
// 3. the workflow done, the session idle: the idle cursor, the idle dot
waiting = false;
out.conOffMs = await until(() => !!document.querySelector("#chat-log > .console > .cl.idle"));
out.conOff = await con();
out.dotOffMs = await until((s) => document.querySelector(s)?.classList.contains("idle"), DOT);
out.dotOff = await dot();
await page.evaluate(() => { localStorage.setItem("aos.expert", ""); expert = false; render(); refreshTab(); });
await until(() => document.querySelector("#chat-log")?.querySelector(".msg") && !document.querySelector("#chat-log .console"));
await page.waitForTimeout(800);
out.chatOff = await chat();
console.log(JSON.stringify(out));
await ctx.close();
