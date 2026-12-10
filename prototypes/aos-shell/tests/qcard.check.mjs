// CFG-1283 (UN-052) in a real headless Chrome against a test server whose "waity" session holds a 4-question AskUserQuestion
// in its transcript (tests/test_qcard_chrome.py): the ? badge on the project tile and the session tab (Q-1283-SIGNAL), the
// one card with every question stacked (Q-1283-LAYOUT), descriptions under the labels and a preview box beside the options
// on hover or select (Q-1283-DETAIL), the free-text field that grows (Q-1283-OTHER), "Send answers" greyed until every
// question has a pick or text, the POST body, the driver's refusal shown on the card, the draft and the cursor surviving the
// 4-s refresh, and the tab opening scrolled to the card. The answer endpoint is answered here: nothing is typed anywhere.
// Prints one JSON line of what it measured. Usage: node tests/qcard.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-qcard-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], posted = [];
let answerReply = { ok: false, why: "driver", error: "pid 14's screen asks 'X', not the pinned 'Y' — nothing typed" };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.route("**/api/session/waity/answer", async (r) => { posted.push(r.request().postDataJSON()); await r.fulfill({ json: answerReply }); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
await page.waitForSelector(".tile[data-id='project:waity'] .tq", { timeout: 15000 });   // the ? comes with the fleet-state poll
await page.waitForTimeout(300);
const out = { errors };
// CFG-1329: in the Coordinator's tab the same question is pinned above the input box; in waity's own tab (below) it is not
out.pinnedInCoord = await page.evaluate(() => ({ qid: document.querySelector("#qpin .qcard")?.dataset.qid || null, title: document.querySelector("#qpin .qpin-title")?.textContent || null }));
out.tileBadge = await page.evaluate(() => { const b = document.querySelector(".tile[data-id='project:waity'] .tq"); return b && { text: b.textContent, title: b.title }; });
out.coordBadge = await page.evaluate(() => !!document.querySelector(".tile[data-id='project:cfg-agent-fleet'] .tq"));
// open the session's tab by clicking its tile: the tab gets the ? too, the chat shows the card, scrolled to it
await page.click(".tile[data-id='project:waity']");
await page.waitForSelector("#chat-log .qcard.ask", { timeout: 15000 });
await page.waitForSelector(".tabs .tab[data-tab='waity'] .tq", { timeout: 10000 });
await page.waitForTimeout(200);
out.tabBadge = await page.evaluate(() => document.querySelector(".tabs .tab[data-tab='waity'] .tq")?.textContent || null);
out.card = await page.evaluate(() => {
  const c = document.querySelector("#chat-log .qcard.ask"), log = document.querySelector("#chat-log");
  const cr = c.getBoundingClientRect(), lr = log.getBoundingClientRect();
  const vis = (e) => !!e && getComputedStyle(e).display !== "none" && !e.hidden;
  return { qid: c.dataset.qid, head: c.querySelector(".qhead").textContent, blocks: [...c.querySelectorAll(".qq")].map((b) => ({
      header: b.querySelector(".qh")?.textContent || "", text: b.querySelector(".qtext").textContent,
      kind: [...new Set([...b.querySelectorAll(".qopt input")].map((i) => i.type))], opts: [...b.querySelectorAll(".qopt .ql")].map((e) => e.textContent),
      descs: [...b.querySelectorAll(".qopt .qdesc")].map((e) => e.textContent), descSmaller: [...b.querySelectorAll(".qopt")].every((o) =>
        parseFloat(getComputedStyle(o.querySelector(".qdesc")).fontSize) < parseFloat(getComputedStyle(o.querySelector(".ql")).fontSize)),
      preview: vis(b.querySelector(".qprev")), other: b.querySelector("textarea.qother")?.placeholder || null })),
    send: { text: c.querySelector(".qsend").textContent, disabled: c.querySelector(".qsend").disabled },
    // CFG-1322 (Q-1322-DECLINE): Claude Code's own two ways out of a round, at the bottom of the card
    foot: { decline: c.querySelector(".qfoot .qalt .qdecline")?.textContent || null, chat: c.querySelector(".qfoot .qalt .qchatbtn")?.textContent || null,
      chatHidden: c.querySelector(".qchat")?.hidden, hint: c.querySelector(".qhead .w")?.textContent || "" },
    consoleOnly: /cannot read|in its console/i.test(c.textContent),
    inView: cr.top >= lr.top - 1 && cr.top < lr.bottom, cardTop: Math.round(cr.top), logTop: Math.round(lr.top), logBottom: Math.round(lr.bottom),
    pinnedHere: !!document.querySelector("#qpin .qcard"), allCards: document.querySelectorAll(".qcard").length };   // CFG-1329: no pinned duplicate in its own tab
});
// Q-1283-DETAIL: the preview opens beside the options on hover, closes on leave, stays when that option is selected
const q3opt1 = "#chat-log .qcard.ask .qq[data-q='3'] .qopt:nth-of-type(1)";
await page.hover(q3opt1);
await page.waitForTimeout(100);
const prevState = () => page.evaluate(() => { const b = document.querySelector("#chat-log .qcard.ask .qq[data-q='3']"), p = b.querySelector(".qprev"), o = b.querySelector(".qopts");
  const shown = p && !p.hidden && getComputedStyle(p).display !== "none";
  return { shown, text: shown ? p.textContent : null, beside: shown ? Math.round(p.getBoundingClientRect().left) >= Math.round(o.getBoundingClientRect().right) - 1 : null,
    mono: shown ? /mono|Consolas|Cascadia/i.test(getComputedStyle(p).fontFamily) : null }; });
out.previewHover = await prevState();
await page.hover("#chat-log .qcard.ask .qhead");
await page.waitForTimeout(100);
out.previewLeft = await prevState();
await page.click(q3opt1);
await page.hover("#chat-log .qcard.ask .qhead");
await page.waitForTimeout(100);
out.previewSelected = await prevState();
// Q-1283-LAYOUT: one Send answers, greyed until every question has a pick or text
const sendState = () => page.evaluate(() => { const b = document.querySelector("#chat-log .qcard.ask .qsend"); return { disabled: b.disabled, text: b.textContent }; });
out.sendAfterQ3 = await sendState();
await page.click("#chat-log .qcard.ask .qq[data-q='1'] .qopt:nth-of-type(1)");
await page.click("#chat-log .qcard.ask .qq[data-q='2'] .qopt:nth-of-type(1)");
await page.click("#chat-log .qcard.ask .qq[data-q='2'] .qopt:nth-of-type(2)");
out.sendAfterQ123 = await sendState();
// Q-1283-OTHER: the free-text field grows as you type; text in a single-select dims its options (it wins)
const ta4 = "#chat-log .qcard.ask .qq[data-q='4'] textarea.qother";
const h0 = await page.evaluate((s) => document.querySelector(s).getBoundingClientRect().height, ta4);
await page.click(ta4);
await page.keyboard.type("beside the tab, please — " + "and a long explanation that wraps the line more than once ".repeat(4));
await page.waitForTimeout(100);
const h1 = await page.evaluate((s) => document.querySelector(s).getBoundingClientRect().height, ta4);
out.otherGrows = { h0: Math.round(h0), h1: Math.round(h1), noScrollbar: await page.evaluate((s) => { const t = document.querySelector(s); return t.scrollHeight <= t.clientHeight + 1; }, ta4) };
out.sendAfterAll = await sendState();
out.texted = await page.evaluate(() => [...document.querySelectorAll("#chat-log .qcard.ask .qq")].map((b) => b.classList.contains("texted")));
// the 4-s refresh rebuilds the log: the same card comes back with its picks, its text and the cursor still in the field
await page.evaluate(() => refreshTab());
await page.waitForTimeout(600);
out.afterRefresh = await page.evaluate((s) => { const t = document.querySelector(s), c = document.querySelector("#chat-log .qcard.ask");
  return { focused: document.activeElement === t, cursorAtEnd: t.selectionStart === t.value.length, textKept: t.value.length > 40, cards: document.querySelectorAll("#chat-log .qcard").length,
    picks: [...c.querySelectorAll(".qopt input:checked")].map((i) => i.closest(".qq").querySelector(".qh").textContent + ":" + i.value) }; }, ta4);
// CFG-1322: an earlier round, answered at the console, is summarised in the chat where it happened (from the transcript)
out.summary = await page.evaluate(() => { const s = document.querySelector("#chat-log .msg.ans"); return s && { outcome: s.dataset.outcome, title: s.querySelector(".ans-title").textContent,
  lines: [...s.querySelectorAll(".ans-line")].map((l) => [l.querySelector(".ans-q").textContent, l.querySelector(".ans-a").textContent]), beforeCard: !!(s.compareDocumentPosition(document.querySelector("#chat-log .qcard.ask")) & Node.DOCUMENT_POSITION_FOLLOWING) }; });
// Send: the driver's refusal is shown on the card and the button comes back; then a success
await page.click("#chat-log .qcard.ask .qsend");
await page.waitForSelector("#chat-log .qcard.ask .qerr:not([hidden])", { timeout: 5000 });
out.refused = await page.evaluate(() => ({ err: document.querySelector("#chat-log .qcard.ask .qerr").textContent, send: document.querySelector("#chat-log .qcard.ask .qsend").disabled }));
// CFG-1322: "Chat about this" opens a line field in the card; its send posts {chat}; the driver's refusal keeps the card
await page.click("#chat-log .qcard.ask .qchatbtn");
await page.waitForTimeout(100);
out.chatBox = await page.evaluate(() => { const b = document.querySelector("#chat-log .qcard.ask .qchat"); return { shown: !b.hidden, focused: document.activeElement === b.querySelector("textarea"), sendDisabled: b.querySelector(".qchat-row .solid").disabled, sendText: b.querySelector(".qchat-row .solid").textContent }; });
await page.keyboard.type("what do you mean by layout?");
out.chatTyped = await page.evaluate(() => document.querySelector("#chat-log .qcard.ask .qchat .qchat-row .solid").disabled);
await page.click("#chat-log .qcard.ask .qchat .qchat-row .solid");
await page.waitForTimeout(300);
out.chatRefused = await page.evaluate(() => ({ err: document.querySelector("#chat-log .qcard.ask .qerr").textContent, card: !!document.querySelector("#chat-log .qcard.ask"), picksKept: document.querySelectorAll("#chat-log .qcard.ask .qopt input:checked").length }));
await page.click("#chat-log .qcard.ask .qchat .qchat-row .soft");   // Cancel folds the field away
out.chatCancelled = await page.evaluate(() => document.querySelector("#chat-log .qcard.ask .qchat").hidden);
answerReply = { ok: true };
await page.click("#chat-log .qcard.ask .qsend");
await page.waitForTimeout(300);
out.sent = await page.evaluate(() => ({ send: document.querySelector("#chat-log .qcard.ask .qsend").textContent, disabled: document.querySelector("#chat-log .qcard.ask .qsend").disabled,
  toast: document.querySelector("#toast")?.textContent || "", err: !document.querySelector("#chat-log .qcard.ask .qerr").hidden }));
out.posted = posted;
console.log(JSON.stringify(out));
await ctx.close();
