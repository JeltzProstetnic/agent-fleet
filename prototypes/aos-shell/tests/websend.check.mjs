// CFG-1442 + CFG-1441 in a real headless Chrome against tests/test_websend_chrome.py's offline server (the Coordinator, one
// session waity, one docked browser window in the server's mirror; nothing is typed anywhere — the fleet client is a stub).
// CFG-1442 (the user 2026-12-10: "on any web tabs, the message queue is overlapped by the browser and the mesages dont disappear
// from the inputbox. so the sent messages should disappear immediately and go into the queue of the coordinator … do NOT make
// the queue visible on browser tabs"; "the send button should be disabled gray while a message is still being moved from the
// inputbox to the message queue"): a line typed below the docked browser leaves the input box at once and waits in the
// Coordinator's queue — not drawn on the browser tab, drawn on the Coordinator's; Send and Enter are off while a line is on its
// way into the queue (one line, one POST); an entry its transcript never shows turns "not confirmed" with × and "send again".
// CFG-1441: every line carries the page's view (what he looks at) — the server turns it into the "[AFOS view: …]" line at the
// end of what the session gets — and his chat never draws that line. Prints one JSON line.
// CFG-1705: a line is MAIL — it waits in the Coordinator's outbox ("unknown" on the page, the server's label on the tab) until the
// session's hook takes it; here "arrival" is this script renaming the outbox files `.delivered`, as the hook does.
// Usage: node websend.check.mjs <afos-base> <the Coordinator's project> <the server's home (its $AFD_MSG_DIR/.lines sits under it)>
import { mkdtempSync, existsSync, readdirSync, renameSync, writeFileSync, unlinkSync, readFileSync, appendFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, coord, home] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-websend-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2400, height: 1200 } });
const page = await ctx.newPage();
const errors = [], out = { errors }, chats = [], sends = [];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 500)}`); } };
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
let chatDelay = 0, chatReply = null, arrived = [];
await page.route("**/api/chat", async (r) => {   // the real server answers (its `sent` is the line the session got), after a delay
  if (r.request().method() !== "POST") return r.fallback();
  chats.push(r.request().postDataJSON());
  if (chatDelay) await sleep(chatDelay);
  if (chatReply) return r.fulfill({ json: chatReply });
  await r.fulfill({ response: await r.fetch() });
});
let sendReply = null;
await page.route("**/api/session/waity/send", async (r) => { sends.push(r.request().postDataJSON());
  if (sendReply) return r.fulfill({ json: sendReply });
  await r.fulfill({ response: await r.fetch() }); });
await page.route(/\/api\/session\/[^/?]+(\?.*)?$/, async (r) => {   // the Coordinator's transcript: the lines that "arrived"
  if (r.request().method() !== "GET") return r.fallback();
  const j = await (await r.fetch()).json();
  if (j.project === coord) {
    j.live = { ...(j.live || { pid: 11, context: 40 }), status: "idle" };
    j.messages = [...(j.messages || []), ...arrived.map((t, i) => ({ role: "user", text: t, id: "arr" + i }))];
  }
  await r.fulfill({ json: j });
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });
out.coord = await page.evaluate(() => S.coordinator);
await page.waitForTimeout(400);

const qOf = (p) => page.evaluate((p) => (SENDQ[p] || []).map((x) => ({ text: x.text, state: x.state, why: x.why })), coord);
const shown = () => page.evaluate(() => { const b = document.querySelector("#sendq");
  return { tab: b?.dataset.tab ?? null, visible: !!b && !b.hidden && b.getClientRects().length > 0,
    items: b ? [...b.querySelectorAll(".sq-item")].map((i) => ({ text: i.querySelector(".sq-text")?.textContent, state: i.querySelector(".sq-state")?.textContent,
      again: !!i.querySelector(".sq-again"), x: !!i.querySelector(".sq-x") })) : [] }; });
const sendBtn = () => page.evaluate(() => { const b = document.querySelector(".area.chat .chatbar button.solid");
  return b ? { disabled: b.disabled, color: getComputedStyle(b).color, bg: getComputedStyle(b).backgroundColor } : null; });
const slowUpload = (ms) => page.evaluate((ms) => {   // a chip still uploading: the line waits for it before it enters the queue
  if (!window.__attTake) window.__attTake = attTake;
  window.attTake = async (tab) => { await new Promise((r) => setTimeout(r, ms)); return window.__attTake(tab); };
}, ms);
const fastUpload = () => page.evaluate(() => { if (window.__attTake) window.attTake = window.__attTake; });

await step("a line below the docked browser leaves the input box at once and waits in the Coordinator's queue, not drawn here", async () => {
  await page.click(".area.chat .tabs .site-tab[data-dtab='10']");
  await page.waitForFunction(() => Dock.isDock(activeTab), null, { timeout: 5000 });
  out.webEnabled = await sendBtn();
  chatDelay = 1500;
  await page.fill(".area.chat .chat.site #chat-in", "fill the rest of this form");
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  await sleep(150);
  out.webAtOnce = { input: await page.$eval(".area.chat .chat.site #chat-in", (i) => i.value), draft: await page.evaluate(() => drafts[Dock.TAB] || ""),
    queue: await qOf(coord), shown: await shown(), posts: chats.length };
  await sleep(1700);
  out.webTaken = { queue: await qOf(coord), toast: await page.$eval("#toast", (t) => t.textContent), shown: await shown(), body: chats.at(-1) || null };
  chatDelay = 0;
});

await step("Send and Enter are off while a line is moving into the queue: one line, one POST", async () => {
  await slowUpload(900);
  const before = chats.length;
  await page.fill(".area.chat .chat.site #chat-in", "only once please");
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  await sleep(120);
  out.moving = { btn: await sendBtn(), input: await page.$eval(".area.chat .chat.site #chat-in", (i) => i.value) };
  await page.press(".area.chat .chat.site #chat-in", "Enter");   // Enter again
  await page.click(".area.chat .chat.site .chatbar button.solid", { force: true });   // and a click on the grey button
  await sleep(1400);
  out.moved = { btn: await sendBtn(), input: await page.$eval(".area.chat .chat.site #chat-in", (i) => i.value),
    entries: (await qOf(coord)).filter((x) => x.text === "only once please").length, posts: chats.slice(before).filter((c) => c.text === "only once please").length };
  await fastUpload();
});

await step("refused below the browser: the input stays empty, the toast says where the line waits", async () => {
  chatReply = { waiting: true, reply: "The Coordinator is waiting for your answer to a question, so your line was not sent." };
  await page.fill(".area.chat .chat.site #chat-in", "a refused one");
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  await sleep(500);
  out.webRefused = { input: await page.$eval(".area.chat .chat.site #chat-in", (i) => i.value), toast: await page.$eval("#toast", (t) => t.textContent),
    queue: (await qOf(coord)).filter((x) => x.text === "a refused one") };
  chatReply = null;
});

await step("on the Coordinator's tab the queue shows the lines — his words, never the view line — and they go once they arrive", async () => {
  await page.evaluate((c) => openTab(c), coord);
  await page.waitForFunction((c) => document.querySelector("#sendq")?.dataset.tab === c, coord, { timeout: 8000 });
  await page.evaluate(() => refreshTab());
  await sleep(400);
  out.coordQueue = await shown();
  out.coordView = await page.evaluate((c) => ({ sends: views[c]?.sends ?? null, q: (SENDQ[c] || []).map((x) => ({ text: x.text, state: x.state, send: x.send, sid: x.sid, wait: x.wait, why: x.why })) }), coord);
  const sent = await page.evaluate((c) => (SENDQ[c] || []).filter((x) => x.state === "unknown" || x.state === "sent").map((x) => x.sent), coord);
  out.sentLines = sent;
  // the session's hook takes the lines (the ack: `.json` → `.delivered`, CFG-1705); the server then shows them as his rows
  const box = join(home, ".afd-msgs", ".lines", coord);
  out.outbox = existsSync(box) ? readdirSync(box).sort() : null;
  for (const f of out.outbox || []) if (f.endsWith(".json")) renameSync(join(box, f), join(box, f.slice(0, -5) + ".delivered"));
  // CFG-1768: a free session's line is TYPED as its prompt and Claude Code records it as his user row at once; the test's stub kept
  // the typed lines aside (typed-lines) so the queue above could be seen — here they land in the Coordinator's transcript
  const typedFile = join(home, "typed-lines"), tr = join(home, coord + ".jsonl");
  if (existsSync(typedFile)) for (const t of readFileSync(typedFile, "utf8").split("\n").filter(Boolean))
    appendFileSync(tr, JSON.stringify({ type: "user", uuid: "typed-" + Math.random().toString(36).slice(2), timestamp: new Date().toISOString(),
      message: { role: "user", content: t }, origin: { kind: "human" } }) + "\n");
  await page.evaluate(() => refreshTab());
  await sleep(600);
  out.coordArrived = await shown();
  out.logLines = await page.$$eval("#chat-log .msg.me", (ms) => ms.map((m) => m.textContent));
});

await step("a line its transcript never shows turns 'not confirmed' with × and send again", async () => {
  chatReply = { pending: true, reply: "", sent: "lost on its way [AFOS view: typed in the chat]" };
  await page.fill("#chat-in", "lost on its way");
  await page.press("#chat-in", "Enter");
  await sleep(300);
  chatReply = null;
  await page.evaluate(() => refreshTab());
  await sleep(300);
  out.staleBefore = await shown();
  await page.evaluate((c) => { for (const x of SENDQ[c]) if (x.quiet != null) x.quiet -= SendQ.STALE_MIN * 60000 + 1000; }, coord);   // the idle minutes passed
  await page.evaluate(() => refreshTab());
  await sleep(300);
  out.staleAfter = await shown();
});

await step("a line from the Coordinator's tab carries the page's view: where he typed, the chat's tab, the widget he touched last", async () => {
  const before = chats.length;
  await page.$eval(".area.projects", (a) => a.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true })));   // a widget he touched
  await page.click("#chat-in");
  await page.fill("#chat-in", "what is this");
  await page.press("#chat-in", "Enter");
  await sleep(500);
  out.coordBody = chats.slice(before)[0] || null;
  await page.evaluate(() => openTab("waity"));
  await page.waitForFunction(() => document.querySelector("#sendq")?.dataset.tab === "waity", null, { timeout: 8000 });
  await page.fill("#chat-in", "close this tab");
  await page.press("#chat-in", "Enter");
  await sleep(600);
  out.sessionBody = sends.at(-1) || null;
  out.sessionSent = await page.evaluate(() => (SENDQ.waity || []).map((x) => x.sent));
});

await step("a persona chat's line leaves the box once she took it (no queue there)", async () => {
  const posted = [];
  await page.route(/\/api\/persona-chat\/companion$/, (r) => r.fulfill({ json: { name: "Companion", light: false, pending: false, messages: [], status: { state: "ready" } } }));
  await page.route(/\/api\/persona-chat\/companion\/send$/, async (r) => { posted.push(r.request().postDataJSON()); await sleep(300); await r.fulfill({ json: { ok: true } }); });
  await page.evaluate(() => openTab("persona:companion"));
  await page.waitForFunction(() => activeTab === "persona:companion" && !!document.querySelector("#chat-in"), null, { timeout: 8000 });
  await page.fill("#chat-in", "hello companion");
  await page.press("#chat-in", "Enter");
  await sleep(100);
  out.personaMoving = { btn: await sendBtn(), input: await page.$eval("#chat-in", (i) => i.value) };
  await sleep(700);
  out.personaSent = { input: await page.$eval("#chat-in", (i) => i.value), draft: await page.evaluate(() => drafts["persona:companion"] || ""), btn: await sendBtn(), posted };
});

// CFG-1751 (Q-1751-ROUTE, the user 2026-12-24: "Caretaker when care is on"): while a care shift is active and its caretaker's
// session is live, a line typed below the docked browser goes into the CARETAKER's queue (here: waity), not the Coordinator's;
// care off, or a caretaker with no live session, and it goes to the Coordinator as before. The toast names where it went.
const careFile = join(home, ".afd-care");
const careSet = async (line) => { if (line === null) { if (existsSync(careFile)) unlinkSync(careFile); } else writeFileSync(careFile, line + "\n");
  await page.evaluate(() => loadFS()); await sleep(200); };
const webLine = async (text) => {
  await page.click(".area.chat .tabs .site-tab[data-dtab='10']");
  await page.waitForFunction(() => Dock.isDock(activeTab), null, { timeout: 5000 });
  const c0 = chats.length, s0 = sends.length;
  await page.fill(".area.chat .chat.site #chat-in", text);
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  await sleep(900);
  return { input: await page.$eval(".area.chat .chat.site #chat-in", (i) => i.value), toast: await page.$eval("#toast", (t) => t.textContent),
    shown: await shown(), chats: chats.slice(c0).map((c) => c.text), sends: sends.slice(s0).map((s) => ({ text: s.text, page: s.page ?? null })),
    caretakerQ: await page.evaluate((t) => (SENDQ.waity || []).filter((x) => x.text === t).map((x) => ({ state: x.state, sent: x.sent })), text),
    coordQ: await page.evaluate(([c, t]) => (SENDQ[c] || []).filter((x) => x.text === t).map((x) => x.state), [coord, text]) };
};
const ph = () => page.$eval(".area.chat .chat.site #chat-in", (i) => i.placeholder);
await step("care on, caretaker live: the web-tab line goes into the caretaker's queue, the toast names it", async () => {
  await page.click(".area.chat .tabs .site-tab[data-dtab='10']");
  await page.waitForFunction(() => Dock.isDock(activeTab), null, { timeout: 5000 });
  out.phBefore = await ph();   // care off: the box names the Coordinator
  await careSet(`active ${Math.floor(Date.now() / 1000)} 14 waity s-w 80`);
  out.phOn = await ph();   // care switched on, no click, no redraw asked: the same box names the caretaker now
  out.careFs = await page.evaluate(() => ({ care: FS.care?.project ?? null, live: !!FS.sessions?.waity?.live, to: Night.lineTo(FS, S.coordinator) }));
  out.careOn = await webLine("caretaker please look");
  sendReply = { ok: false, waiting: true, why: "dialog" };
  out.careRefused = await webLine("caretaker refused one");
  sendReply = null;
});
await step("care off: the web-tab line goes to the Coordinator again", async () => {
  await careSet(null);
  out.phOff = await ph();   // care off again: back to the Coordinator
  out.careOff = await webLine("coordinator again please");
});
await step("care on, caretaker not live: the web-tab line goes to the Coordinator", async () => {
  await careSet(`active ${Math.floor(Date.now() / 1000)} 99 gone-care s-g 80`);
  out.phGone = await ph();   // a caretaker with no live session: the Coordinator
  out.careGone = await webLine("nobody cares here");
  await careSet(null);
});
console.log(JSON.stringify(out));
await ctx.close();
