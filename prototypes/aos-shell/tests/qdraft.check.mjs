// CFG-1746 in a real headless Chrome against the question-card test server (tests/test_qdraft_chrome.py): waity waits at a
// 4-question round, pinned in the Coordinator's tab. The user: "never close a question box with unsent text in it; keep a draft
// of typed text across a box closing". Measured: text typed into the card — a question's text field, the "Chat about this"
// line — and never sent is, the moment the question goes for whatever reason (here: answered elsewhere — the server stops
// listing it), appended to the session's input-box draft, with a toast and a note saying so; nothing is posted. In the asking
// session's own tab (the card in its log) and from the pinned card in another tab. Prints one JSON line.
// Usage: node tests/qdraft.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-qdraft-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], posted = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
let statePoll = 0, waityGone = false;
await page.route("**/api/state", async (r) => { const j = await (await r.fetch()).json(); j.poll_n = statePoll; await r.fulfill({ json: j }); });   // a changed state: load(true) redraws the desk
await page.route("**/api/fleet-state", async (r) => {
  const j = await (await r.fetch()).json();
  if (waityGone) { j.questions = (j.questions || []).filter((q) => q.project !== "waity"); if (j.sessions?.waity) j.sessions.waity.question = false; }
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/waity(\?.*)?$/, async (r) => {
  if (r.request().method() !== "GET") return r.fallback();
  const j = await (await r.fetch()).json();
  if (waityGone) { j.dialog = null; j.live = { ...j.live, status: "idle" }; }   // the question went: answered elsewhere, closed, timed out, the session moved on
  await r.fulfill({ json: j });
});
await page.route("**/api/session/waity/answer", async (r) => { posted.push(r.request().postDataJSON()); await r.fulfill({ json: { ok: true } }); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#qpin .qcard", { timeout: 30000 });
await page.waitForTimeout(300);
const out = { errors };
const polls = async () => {   // every poll the page runs on its own, at once: fleet state, the tab, a changed state (redraw), a render
  statePoll++;
  await page.evaluate(async () => { await loadFS(); await refreshTab(); await load(true); render(); });
  await page.waitForTimeout(150);
};
const state = () => page.evaluate(() => ({
  card: !!document.querySelector(".qcard.ask"), pinned: !!document.querySelector("#qpin .qcard"),
  input: document.querySelector("#chat-in")?.value ?? null, draft: drafts.waity || "",
  toast: (() => { const t = document.querySelector("#toast"); return t && !t.hidden ? t.textContent : null; })(),
  notes: [...document.querySelectorAll("#chat-log .sys")].map((n) => n.textContent).filter((t) => /input box/.test(t)) }));
// ---- A: the asking session's own tab — a draft in its input box, text in a field and on the chat line, then the question goes ----
await page.evaluate(() => openTab("waity"));
await page.waitForSelector("#chat-log .qcard.ask", { timeout: 15000 });
await page.click("#chat-in");
await page.keyboard.type("keep this draft");
const OTA = "#chat-log .qcard.ask .qq[data-q='4'] textarea.qother";
await page.click(OTA);
await page.keyboard.type("typed into the card, unsent");
await polls();
await page.click("#chat-log .qcard.ask .qchatbtn");
await page.click("#chat-log .qcard.ask textarea.qchat-ta");
await page.keyboard.type("and a chat line");
out.before = await state();
waityGone = true;
await polls(); await polls();
out.ownTab = await state();
// ---- B: the pinned card in another tab — text in its field, the question goes while that tab is not the asking session's ----
waityGone = false;
await page.evaluate(() => openTab("cfg-agent-fleet"));
await polls(); await polls();
await page.waitForSelector("#qpin .qcard", { timeout: 15000 });
out.pinnedBack = await state();
const PTA = "#qpin .qcard .qq[data-q='4'] textarea.qother";
await page.click(PTA);
await page.keyboard.type("pinned text, unsent");
waityGone = true;
await polls(); await polls();
out.pinned = await state();
out.posted = posted;
await ctx.close();
console.log(JSON.stringify(out));
