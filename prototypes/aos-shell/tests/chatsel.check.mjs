// CFG-1371 in a real headless Chrome against the question-card test server (tests/test_chatsel_chrome.py): the chat VIEW keeps
// a text selection through the page's polls, as the console does since CFG-1368. The Coordinator's tab (cfg-agent-fleet) in
// the chat view: his lines, a reply, an answered round, a line from an old server without an id, a reply still being written.
// A selection in the reply survives overlapping refreshes that bring new lines, a finished reply and a repeated entry: the same
// text node, the same offsets, the same text; every unchanged entry keeps its node, the changed one is replaced where it stood,
// new ones are appended, a key seen twice is drawn once. The same for a persona's own chat and for a pane's log (fillPaneLog).
// The session and persona endpoints are answered here: nothing reaches a real session. Prints one JSON line.
// Usage: node tests/chatsel.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatsel-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
let statePoll = 0, busy = true;
let chat = [
  { role: "user", text: "hello there", id: "u1", ts: "2026-12-09T08:00:00Z" },
  { role: "assistant", text: "a long reply he wants to copy from", id: "a2", ts: "2026-12-09T08:00:05Z" },
  { role: "answers", outcome: "answered", id: "toolu_q1", items: [{ q: "Ship", a: "Yes", skipped: false }], ts: "2026-12-09T08:01:00Z" },
  { role: "user", text: "a line from an old server", ts: "2026-12-09T08:02:00Z" },   // no id: keyed by its role and time
  { role: "assistant", text: "partial", id: "a5", working: true, ts: "2026-12-09T08:02:05Z" },
];
let her = [
  { role: "user", text: "hi Companion", ts: 1765267200.5 },
  { role: "assistant", text: "a warm answer he wants to quote", ts: 1765267203.25 },
];
await page.route("**/api/state", async (r) => { const j = await (await r.fetch()).json(); j.poll_n = statePoll; await r.fulfill({ json: j }); });
await page.route(/\/api\/session\/cfg-agent-fleet(\?.*)?$/, async (r) => {
  if (r.request().method() !== "GET") return r.fallback();
  const j = await (await r.fetch()).json();
  j.live = { ...j.live, status: busy ? "busy" : "idle" };
  if (j.view !== "console") j.messages = chat;
  await r.fulfill({ json: j });
});
await page.route(/\/api\/persona-chat\/companion$/, (r) => r.fulfill({ json: { name: "Companion", light: false, pending: false, messages: her, status: { state: "ready" } } }));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#chat-log [data-key='assistant:a2']", { timeout: 30000 });
await page.waitForTimeout(300);
const out = { errors };

// marks every entry and the text node the selection starts in; selects `word` (10 characters) inside the entry `key`
const markAndSelect = (root, key, word) => page.evaluate(([root, key, word]) => {
  for (const n of document.querySelectorAll(`${root} > [data-key]`)) n.__m = 1;
  const n = document.querySelector(`${root} > [data-key='${key}']`);
  const w = document.createTreeWalker(n, NodeFilter.SHOW_TEXT); let t = w.nextNode(); while (t && !t.data.includes(word)) t = w.nextNode();
  t.__t = 1;
  const i = t.data.indexOf(word), r = document.createRange(); r.setStart(t, i); r.setEnd(t, i + word.length);
  getSelection().removeAllRanges(); getSelection().addRange(r);
}, [root, key, word]);
const measure = (root) => page.evaluate((root) => {
  const s = getSelection(), a = s.anchorNode, nodes = [...document.querySelectorAll(`${root} > [data-key]`)], keys = nodes.map((n) => n.dataset.key);
  return { text: s.toString(), sameNode: !!a && a.__t === 1 && a.isConnected, offsets: [s.anchorOffset, s.focusOffset], keys,
    dupes: keys.filter((k, i) => keys.indexOf(k) !== i), kept: nodes.filter((n) => n.__m === 1).map((n) => n.dataset.key),
    texts: Object.fromEntries(nodes.map((n) => [n.dataset.key, n.textContent.trim()])), working: document.querySelectorAll(`${root} .msg.ai.working`).length };
}, root);
const polls = async () => {   // overlapping polls as the page runs them: two tab refreshes at once, fleet state, a changed state, another
  statePoll++;
  await page.evaluate(async () => { await Promise.all([refreshTab(), refreshTab()]); await loadFS(); await load(true); await refreshTab(); });
  await page.waitForTimeout(300);
};

// ---- the Coordinator's chat view ----
await markAndSelect("#chat-log", "assistant:a2", "long reply");
out.before = await measure("#chat-log");
busy = false;   // the reply is finished, two new lines arrive
chat = [...chat.slice(0, 4), { role: "assistant", text: "partial, now complete", id: "a5", ts: "2026-12-09T08:02:09Z" },
  { role: "user", text: "next", id: "u6", ts: "2026-12-09T08:03:00Z" }, { role: "assistant", text: "done", id: "a7", ts: "2026-12-09T08:03:04Z" }];
await polls();
const u8 = { role: "user", text: "and more", id: "u8", ts: "2026-12-09T08:04:00Z" };
chat = [...chat, u8, u8];   // the same entry twice (an overlapping tail)
await polls();
out.after = await measure("#chat-log");

// ---- a pane's log (fillPaneLog, CFG-1373): the same treatment ----
out.pane = await page.evaluate(() => {
  const log = el("div", { class: "log pane-log", id: "t-pane", "data-tab": "cfg-agent-fleet" });
  document.body.append(log);
  fillPaneLog(log, "cfg-agent-fleet");
  for (const n of log.querySelectorAll(":scope > [data-key]")) n.__m = 1;
  keepView("cfg-agent-fleet", { ...views["cfg-agent-fleet"], messages: [...views["cfg-agent-fleet"].messages, { role: "assistant", text: "pane news", id: "a9" }] });   // the view drawn (per kind, Q-1455-B1)
  fillPaneLog(log, "cfg-agent-fleet");
  const nodes = [...log.querySelectorAll(":scope > [data-key]")];
  const r = { keys: nodes.map((n) => n.dataset.key), kept: nodes.filter((n) => n.__m === 1).map((n) => n.dataset.key) };
  log.remove();
  return r;
});

// ---- a persona's own chat ----
await page.evaluate(() => openTab("persona:companion"));
await page.waitForSelector("#chat-log > [data-key] .tx", { timeout: 15000 });
await page.waitForTimeout(300);
const herKey = await page.evaluate(() => [...document.querySelectorAll("#chat-log > [data-key]")].find((n) => n.textContent.includes("warm answer"))?.dataset.key || null);
out.herKey = herKey;
if (herKey) await markAndSelect("#chat-log", herKey, "warm answer");
out.herBefore = await measure("#chat-log");
her = [...her, { role: "user", text: "thanks", ts: 1765267300.75 }, { role: "assistant", text: "any time", ts: 1765267302.5 }];
await polls();
out.herAfter = await measure("#chat-log");
console.log(JSON.stringify(out));
await ctx.close();
