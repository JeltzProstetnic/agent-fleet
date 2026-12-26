// CFG-1768 in a real headless Chrome (tests/test_autodeny_chrome.py), on tests/test_qpin_chrome.py's offline test server. The user
// 2026-12-25 16:3x: "afos commands must be on same level as direct console commands" — and what Claude Code shows of a refusal in
// its console must show in AFOS too. The Coordinator's session is made to run a turn with the auto-mode classifier's refusal on
// its screen (its fleet-state entry and its view: state working, the server's `deny`), then without it, then to wait at the
// composed approval prompt (view.dialog kind auto-deny). Measured: the Home chat ends in the refusal's line under the working
// dots; the console view shows that line right above its status line, after the working line; gone when the refusal is gone;
// the card shows the tool, the call, the classifier's reason and the console's own options, and a click posts that option's
// number as the pick. Prints one JSON line. Usage: node tests/autodeny.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-autodeny-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const COORD = "cfg-agent-fleet";
const LABEL = "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…";
const DENY = { kind: "autodeny", where: "turn", tool: "bash", reason: "Destructive or Unwanted Act…", detail: null, what: null, line: LABEL, label: LABEL };
const CARD = { kind: "auto-deny", id: null, shown: "auto-deny", label: `${COORD}: auto mode blocked a call — Claude Code asks you`, tool: "Bash",
  reason: "Destructive or Unwanted Action", what: "rm -rf build/",
  options: [{ n: 1, text: "Yes" }, { n: 2, text: "Yes, and don't ask again for commands like this in <base>/proj" }, { n: 3, text: "No" }] };
let mode = "deny";   // deny: working + the refusal; working: working alone; dialog: waiting at the approval prompt
const posted = [];
await page.route("**/api/fleet-state", async (r) => {
  const j = await (await r.fetch()).json();
  if (j.sessions?.[COORD]) Object.assign(j.sessions[COORD], mode === "dialog" ? { live: true, state: "question", question: true, deny: null, why: null }
    : { live: true, state: "working", deny: mode === "deny" ? DENY : null, why: mode === "deny" ? LABEL : null });
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/[^/?]+(\?view=console)?$/, async (r) => {
  const j = await (await r.fetch()).json(), p = decodeURIComponent(new URL(r.request().url()).pathname.split("/").pop());
  if (j.live && p === COORD) {
    if (mode === "dialog") { Object.assign(j.live, { status: "waiting", state: "question", deny: null }); j.dialog = CARD; }
    else { Object.assign(j.live, { status: "busy", state: "working", deny: mode === "deny" ? DENY : null }); j.dialog = null; }
  }
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/[^/]+\/answer$/, async (r) => {
  posted.push(JSON.parse(r.request().postData() || "{}"));
  await r.fulfill({ json: { ok: true } });
});
await post("/api/mosaic", { mode: "columns" });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.evaluate((c) => { if (activeTab !== c) openTab(c); }, COORD);
await page.waitForFunction((c) => document.querySelector("#chat-log")?.dataset.tab === c && document.querySelector("#chat-log .msg"), COORD, { timeout: 15000 });
const until = async (fn, arg, ms = 14000) => { const t = Date.now(); try { await page.waitForFunction(fn, arg, { timeout: ms }); } catch { return null; } return Date.now() - t; };
const chat = () => page.evaluate(() => {
  const log = document.querySelector("#chat-log"), n = log && log.querySelector(":scope > .busy-deny"), dots = log && log.querySelector(":scope > .busy-dots");
  return { shown: !!n, last: n ? log.lastElementChild === n : null, afterDots: n && dots ? dots.nextElementSibling === n : null,
    label: n?.querySelector(".dlabel")?.textContent || null, role: n?.getAttribute("role") || null, dots: !!dots };
});
const con = () => page.evaluate(() => {
  const box = document.querySelector("#chat-log > .console");
  if (!box) return null;
  const n = box.querySelector(":scope > .cl.autodeny"), st = box.querySelector(":scope > .cl.status"), busy = box.querySelector(":scope > .cl.busy");
  return { shown: !!n, aboveStatus: n ? n.nextElementSibling === st : null, afterBusy: n && busy ? busy.nextElementSibling === n : null,
    label: n?.querySelector(".dlabel")?.textContent || null, colour: n?.querySelector(".dlabel") ? getComputedStyle(n.querySelector(".dlabel")).color : null,
    busy: !!busy, count: box.querySelectorAll(":scope > .cl.autodeny").length };
});
// 1. chat mode: the refusal's line at the log's end, under the working dots
out.chatOnMs = await until(() => !!document.querySelector("#chat-log > .busy-deny"));
out.chat = await chat();
if (process.env.AOS_SHOTS_DIR) await page.locator(".area.chat").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1768-chat-deny.png") }).catch(() => {});
// 2. console mode: the line right above the status line, after Claude Code's working line
await page.evaluate(() => { localStorage.setItem("aos.expert", "1"); expert = true; render(); refreshTab(); });
await page.waitForSelector("#chat-log .console .cl.status", { timeout: 15000 }).catch(() => {});
out.conOnMs = await until(() => !!document.querySelector("#chat-log > .console > .cl.autodeny"));
out.con = await con();
if (process.env.AOS_SHOTS_DIR) await page.locator("#chat-log > .console").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1768-console-deny.png") }).catch(() => {});
// 3. the refusal gone, the turn still running: the line goes, the working line stays
mode = "working";
out.conOffMs = await until(() => !document.querySelector("#chat-log > .console > .cl.autodeny") && !!document.querySelector("#chat-log > .console > .cl.busy"));
out.conOff = await con();
await page.evaluate(() => { localStorage.setItem("aos.expert", ""); expert = false; render(); refreshTab(); });
await until(() => document.querySelector("#chat-log")?.querySelector(".msg") && !document.querySelector("#chat-log .console"));
out.chatOffMs = await until(() => !document.querySelector("#chat-log > .busy-deny") && !!document.querySelector("#chat-log > .busy-dots"));
out.chatOff = await chat();
// 4. the approval prompt: the card with the refusal and the console's options; a click posts that option's number
mode = "dialog";
out.cardMs = await until(() => !!document.querySelector("#chat-log .qcard.autodeny"));
out.card = await page.evaluate(() => {
  const c = document.querySelector("#chat-log .qcard.autodeny");
  if (!c) return null;
  return { head: c.querySelector(".qhead b")?.textContent || null, tool: c.querySelector(".qh")?.textContent || null,
    what: c.querySelector(".qwhat")?.textContent || null, reason: c.querySelector(".qreason")?.textContent || null,
    buttons: [...c.querySelectorAll("button")].map((b) => b.textContent), dots: !!document.querySelector("#chat-log > .busy-dots"),
    deny: !!document.querySelector("#chat-log > .busy-deny") };
});
if (process.env.AOS_SHOTS_DIR) await page.locator(".area.chat").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1768-card.png") }).catch(() => {});
if (out.card) {
  await page.click("#chat-log .qcard.autodeny button[data-n='3']");
  await page.waitForTimeout(600);
}
out.posted = posted;
console.log(JSON.stringify(out));
await ctx.close();
