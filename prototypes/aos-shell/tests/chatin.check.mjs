// CFG-1365 + CFG-1366 in a real headless Chrome against the question-card test server (tests/test_chatin_chrome.py): waity
// waits at a 4-question round, pinned in the Coordinator's tab.
// CFG-1365 (the DEV 2026-12-08: "this inputbox is losing focus on time at the beginning of typing every time", "copy paste from
// question box empty"): typing into the card's text field — pinned, and in the asking session's own tab — while the page polls
// (fleet state, the tab's refresh, a changed /api/state that redraws the desk, a full render) keeps the same field, its focus,
// its caret and every character, "/" included; a send that fails keeps the text with the error, and when the question then
// goes, the text lands in the asking session's input box with a note instead of vanishing.
// CFG-1366 (the DEV: "a visible sent messages queue between the inputbox and the console"): a line sent from the Coordinator's tab
// stays above the input box, "sending…" while the POST is out, "queued (session busy)" while the session works, and goes once
// the transcript shows it; a refused line stays with its reason and "send again". The answer, chat and session endpoints are
// answered here: nothing is typed anywhere. Prints one JSON line. Usage: node tests/chatin.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatin-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], answers = [], chats = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
let statePoll = 0, waityGone = false, coordBusy = false, arrived = [], chatReplies = [], chatDelay = 0, conLines = [];
await page.route("**/api/state", async (r) => { const j = await (await r.fetch()).json(); j.poll_n = statePoll; await r.fulfill({ json: j }); });   // a changed state: load(true) redraws the desk
await page.route("**/api/fleet-state", async (r) => {
  const j = await (await r.fetch()).json();
  if (waityGone) { j.questions = (j.questions || []).filter((q) => q.project !== "waity"); if (j.sessions?.waity) j.sessions.waity.question = false; }
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/(waity|cfg-agent-fleet)(\?.*)?$/, async (r) => {
  if (r.request().method() !== "GET") return r.fallback();
  const j = await (await r.fetch()).json();
  if (j.project === "waity" && waityGone) { j.dialog = null; j.live = { ...j.live, status: "idle" }; }
  if (j.project === "cfg-agent-fleet") {   // the chat view's entries have a role, the console's a kind and an id (CFG-1368)
    j.live = { ...j.live, status: coordBusy ? "busy" : "idle" };
    j.messages = [...(j.messages || []), ...(j.view === "console" ? conLines : []), ...arrived.map((t, i) => ({ role: "user", kind: "user", text: t, id: "arr" + i }))];
  }
  await r.fulfill({ json: j });
});
await page.route("**/api/session/waity/answer", async (r) => { answers.push(r.request().postDataJSON());
  await r.fulfill({ json: { ok: false, why: "driver", error: "after typing the text the screen does not show it on the Other line — stopped there, Enter NOT pressed" } }); });
await page.route("**/api/chat", async (r) => {
  const b = r.request().postDataJSON(); chats.push(b);
  if (chatDelay) await new Promise((res) => setTimeout(res, chatDelay));
  const rep = chatReplies.shift();
  if (rep?.abort) return r.abort();   // the request itself fails (network)
  await r.fulfill(rep?.status ? { status: rep.status, json: rep.json } : { json: rep || { pending: true, reply: "", sent: b.text } });
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#qpin .qcard", { timeout: 30000 });
await page.waitForTimeout(300);
const out = { errors };
const polls = async () => {   // every poll the page runs on its own, at once: fleet state, the tab, a changed state (redraw), a render
  statePoll++;
  await page.evaluate(async () => { await loadFS(); await refreshTab(); await load(true); render(); });
  await page.waitForTimeout(150);
};
const field = (sel) => page.evaluate((s) => { const t = document.querySelector(s), a = document.activeElement;
  return { same: !!t && t.__mark === 1, focused: a === t, value: t ? t.value : null, caretAtEnd: !!t && t.selectionStart === t.value.length && t.selectionEnd === t.value.length,
    active: a ? a.id || a.className || a.tagName : null, chatIn: document.querySelector("#chat-in")?.value ?? null }; }, sel);
// ---- CFG-1365: the pinned card ----
const PTA = "#qpin .qcard .qq[data-q='4'] textarea.qother";
await page.click(PTA);
await page.evaluate((s) => { document.querySelector(s).__mark = 1; }, PTA);
await page.keyboard.type("beside the tab and/or ");
await polls();
await page.keyboard.type("below it, ");
await polls(); await polls();
await page.keyboard.type("please");
out.pinned = await field(PTA);
// ---- CFG-1365: the asking session's own tab, the card in its log ----
await page.evaluate(() => openTab("waity"));
await page.waitForSelector("#chat-log .qcard.ask", { timeout: 15000 });
const OTA = "#chat-log .qcard.ask .qq[data-q='4'] textarea.qother";
await page.click(OTA);
await page.keyboard.press("End");
await page.keyboard.type(" — typed in its tab");
await polls(); await polls();
await page.keyboard.type(" too");
out.ownTab = await field(OTA);
// a send that fails: the error on the card, the text kept, the field still there
await page.click("#chat-log .qcard.ask .qsend");
await page.waitForSelector("#chat-log .qcard.ask .qerr:not([hidden])", { timeout: 5000 });
out.failed = await page.evaluate((s) => ({ err: document.querySelector("#chat-log .qcard.ask .qerr").textContent, value: document.querySelector(s)?.value || null }), OTA);
out.posted = answers;
// the question then goes (answered or closed at the console): the text is not lost — it is in waity's input box, with a note
waityGone = true;
await polls(); await polls();
out.rescued = await page.evaluate(() => ({ card: !!document.querySelector(".qcard.ask"), input: document.querySelector("#chat-in")?.value || null,
  draft: drafts.waity || null, note: [...document.querySelectorAll("#chat-log .sys")].map((n) => n.textContent).filter((t) => /answer/i.test(t)) }));
// ---- CFG-1366: the queue between the input box and the console, in the Coordinator's tab ----
await page.evaluate(() => openTab("cfg-agent-fleet"));
await page.waitForSelector("#chat-in", { timeout: 10000 });
await page.waitForTimeout(300);
out.placeholder = await page.evaluate(() => document.querySelector("#chat-in")?.placeholder ?? null);   // the DEV 2026-12-08
const queue =() => page.evaluate(() => { const b = document.querySelector("#sendq"), bar = document.querySelector(".chatbar");
  return { items: b ? [...b.querySelectorAll(".sq-item")].map((i) => ({ text: i.querySelector(".sq-text")?.textContent, state: i.querySelector(".sq-state")?.textContent,
      again: !!i.querySelector(".sq-again") })) : null,
    above: !!b && !!bar && b.getBoundingClientRect().bottom <= bar.getBoundingClientRect().top + 1 && b.getBoundingClientRect().height > 0,
    inLog: document.querySelectorAll("#chat-log .msg.me.pending").length, input: document.querySelector("#chat-in")?.value ?? null }; });
chatDelay = 1500;
await page.click("#chat-in");
await page.keyboard.type("first line to the team");
await page.keyboard.press("Enter");
await page.waitForTimeout(300);
out.qSending = await queue();
coordBusy = true;
await page.waitForTimeout(1600);   // the POST came back: the session took it and works
await page.evaluate(() => refreshTab());
await page.waitForTimeout(300);
out.qBusy = await queue();
arrived = ["first line to the team"];   // the console shows it now
await page.evaluate(() => refreshTab());
await page.waitForTimeout(300);
out.qArrived = await queue();
// refused: it waits at a question — the line stays with the reason and "send again"; again goes through
chatDelay = 0;
chatReplies = [{ waiting: true, reply: "The Coordinator (cfg-agent-fleet) is waiting for your answer to a question, so your line was not sent." }];
await page.click("#chat-in");
await page.keyboard.type("second line");
await page.keyboard.press("Enter");
await page.waitForTimeout(400);
out.qRefused = await queue();
await page.evaluate(() => refreshTab());   // a poll does not drop a refused line
await page.waitForTimeout(300);
out.qRefusedKept = await queue();
if (await page.$("#sendq .sq-again")) await page.click("#sendq .sq-again");   // absent: the JSON still says what was measured
await page.waitForTimeout(400);
out.qAgain = await queue();
arrived = ["first line to the team", "second line"];
await page.evaluate(() => refreshTab());
await page.waitForTimeout(300);
out.qDone = await queue();
// AFOS fails inside (500), then the request itself fails (network): the line stays in the queue entry with its reason
// (CFG-1375: the input is empty); "send again" retries from the entry; accepted, all good
const enter = async (t) => { await page.click("#chat-in"); if (t) await page.keyboard.type(t); await page.keyboard.press("Enter"); await page.waitForTimeout(400); };
chatReplies = [{ status: 500, json: { ok: false, error: "AFOS could not handle the line (RuntimeError) — it was not sent" } }];
await enter("third line");
out.q500 = await queue();
chatReplies = [{ abort: true }];
if (await page.$("#sendq .sq-again")) await page.click("#sendq .sq-again");   // "send again" from the queue entry (CFG-1375)
await page.waitForTimeout(400);
out.qNet = await queue();
if (await page.$("#sendq .sq-again")) await page.click("#sendq .sq-again");   // "send again" once more
await page.waitForTimeout(400);
out.qThirdOk = await queue();
arrived = ["third line"];
await page.evaluate(() => refreshTab());
await page.waitForTimeout(300);
out.qThirdArrived = await queue();
// ---- CFG-1366 in the console view, and CFG-1368: the console keeps a selection through polls, draws each entry once ----
conLines = [{ kind: "user", text: "hello", id: "c1" }, { kind: "assistant", text: "a long reply he wants to copy from", id: "c2" },
  { kind: "notice", label: "background task", text: 'Monitor event: "care watch"', id: "c3" }, { kind: "assistant", text: "partial", id: "p1" }];
await page.evaluate(() => { expert = true; for (const k in views) delete views[k]; render(); return refreshTab(); });
await page.waitForSelector("#chat-log .console [data-key='c2']", { timeout: 10000 });
chatDelay = 800;
await enter("console line");
out.qConSending = await queue();
await page.waitForTimeout(700);
arrived = ["console line"];
await page.evaluate(() => refreshTab());
await page.waitForTimeout(300);
out.qConArrived = await queue();
chatDelay = 0;
const sel = () => page.evaluate(() => { const s = getSelection(), a = s.anchorNode, host = a && (a.nodeType === 3 ? a.parentElement : a).closest("[data-key]");
  const keys = [...document.querySelectorAll("#chat-log .console [data-key]")].map((n) => n.dataset.key);
  return { text: s.toString(), marked: !!host && host.__mark === 1, key: host?.dataset.key || null, offsets: [s.anchorOffset, s.focusOffset],
    keys, dupes: keys.filter((k, i) => keys.indexOf(k) !== i), p1: document.querySelector("#chat-log .console [data-key='p1']")?.textContent || null,
    notice: (() => { const n = document.querySelector("#chat-log .console [data-key='c3']"); return n && { cls: n.className, label: n.querySelector(".nl")?.textContent || null }; })() }; });
await page.evaluate(() => { const n = document.querySelector("#chat-log .console [data-key='c2']"); n.__mark = 1;
  const w = document.createTreeWalker(n, NodeFilter.SHOW_TEXT); let t = w.nextNode(); while (t && !t.data.includes("long")) t = w.nextNode();
  const i = t.data.indexOf("long"), r = document.createRange(); r.setStart(t, i); r.setEnd(t, i + 10);
  getSelection().removeAllRanges(); getSelection().addRange(r); });
out.conBefore = await sel();
conLines = [...conLines.slice(0, 3), { kind: "assistant", text: "partial, now complete", id: "p1" }, { kind: "tool", text: "Bash(ls)", id: "c4" }];
statePoll++;
await page.evaluate(async () => { await Promise.all([refreshTab(), refreshTab()]); await loadFS(); await load(true); await refreshTab(); });   // overlapping polls, a changed state
await page.waitForTimeout(300);
conLines = [...conLines, { kind: "result", text: "file1", id: "c5" }];
await page.evaluate(async () => { await Promise.all([refreshTab(), refreshTab()]); });
await page.waitForTimeout(300);
out.conAfter = await sel();
out.chats = chats.map((c) => c.text);
console.log(JSON.stringify(out));
await ctx.close();
