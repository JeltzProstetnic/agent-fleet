// CFG-1329 (UN-130) in a real headless Chrome against a test server with two sessions waiting at an AskUserQuestion
// (tests/test_qpin_chrome.py): in the Coordinator's tab the OLDEST question is pinned above the input box, bottom right, in a
// block titled '<project> asks' in the project's colour with '1 of 2' and the other waiting project's name to switch to
// (Q-1329-PLACE, Q-1329-MANY); the chat log ends above it; the Coordinator's own tile carries no "?"; the switch row shows the
// other round; a half-typed answer follows into the asking session's own tab, where the card is in the log and NOT pinned
// again; answering from the pinned card posts the same body the own-tab card posts, and once the server stops listing it the
// block moves to the next question and the tile's "?" goes. The answer endpoint is answered here: nothing is typed anywhere.
// Prints one JSON line. Usage: node tests/qpin.check.mjs <afos-base> <columns|mosaic> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-qpin-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], posted = [];
let answered = null;   // after the pinned card's Send: the server would stop listing that project — simulated on the poll
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.route("**/api/session/waity/answer", async (r) => { posted.push(r.request().postDataJSON()); await r.fulfill({ json: { ok: true } }); });
await page.route("**/api/session/waity2/answer", async (r) => { posted.push({ project: "waity2", ...r.request().postDataJSON() }); await r.fulfill({ json: { ok: true } }); });
const gone = new Set();   // projects whose round the server would no longer list after an answer — simulated on the poll
await page.route("**/api/fleet-state", async (r) => {
  const res = await r.fetch(), j = await res.json();
  if (answered) gone.add(answered);
  if (gone.size) { j.questions = (j.questions || []).filter((q) => !gone.has(q.project)); for (const g of gone) if (j.sessions?.[g]) j.sessions[g].question = false; }
  await r.fulfill({ json: j });
});
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:waity2']", { timeout: 30000 });
await page.waitForSelector("#qpin .qcard", { timeout: 20000 });   // the pinned block comes with the fleet-state poll
await page.waitForTimeout(300);
const out = { errors, layout: await page.evaluate(() => S.layout.mode), activeTab: await page.evaluate(() => activeTab) };
const block = () => page.evaluate(() => {
  const b = document.querySelector("#qpin"), card = b?.querySelector(".qcard"), chat = b?.closest(".chat"), bar = chat?.querySelector(".chatbar"), log = chat?.querySelector("#chat-log");
  if (!b || b.hidden) return { shown: false };
  const r = (e) => { const x = e.getBoundingClientRect(); return { top: Math.round(x.top), bottom: Math.round(x.bottom), left: Math.round(x.left), right: Math.round(x.right), w: Math.round(x.width) }; };
  const hd = b.querySelector(".qpin-hd");
  return { shown: true, title: b.querySelector(".qpin-title")?.textContent || "", count: b.querySelector(".qpin-n")?.textContent || "",
    others: [...b.querySelectorAll(".qpin-sw")].map((x) => x.textContent), qid: card?.dataset.qid || null, kind: card ? (card.classList.contains("ask") ? "ask" : "other") : null,
    cardHeadShown: card ? [...card.querySelectorAll(":scope > .qhead")].some((h) => getComputedStyle(h).display !== "none") : null,
    titleColour: hd ? getComputedStyle(b.querySelector(".qpin-title")).color : null, accent: getComputedStyle(document.documentElement).getPropertyValue("--acc").trim(),
    // CFG-1322: the pinned card carries Decline / Chat about this too (Q-1322-DECLINE "in every tab including the pinned card")
    buttons: card ? [card.querySelector(".qfoot .qalt .qdecline")?.textContent || null, card.querySelector(".qfoot .qalt .qchatbtn")?.textContent || null] : null,
    block: r(b), chat: r(chat), bar: r(bar), log: r(log), logScroll: log.scrollHeight, logClient: log.clientHeight };
});
// the chat log's answer summaries (CFG-1322): what he sent from THIS tab to another session's round, titled with the project
const notes = () => page.evaluate(() => [...document.querySelectorAll("#chat-log .msg.ans")].map((s) => ({ outcome: s.dataset.outcome, qid: s.dataset.qid || null,
  title: s.querySelector(".ans-title").textContent, lines: [...s.querySelectorAll(".ans-line")].map((l) => [l.querySelector(".ans-q").textContent, l.querySelector(".ans-a").textContent]) })));
out.first = await block();
out.coordBadge = await page.evaluate(() => !!document.querySelector(".tile[data-id='project:cfg-agent-fleet'] .tq"));
out.tileBadges = await page.evaluate(() => ["waity2", "waity", "alpha"].map((p) => !!document.querySelector(`.tile[data-id='project:${p}'] .tq`)));
if (shot) await page.screenshot({ path: shot });
// the switch row: the other waiting project's name shows its round instead
await page.click("#qpin .qpin-sw[data-project='waity']");
await page.waitForTimeout(200);
out.switched = await block();
// a half-given answer, typed into the pinned card, follows the user into the asking session's own tab — where the card sits
// in the log as before and is NOT pinned a second time; the pinned block there shows the OTHER waiting session
await page.click("#qpin .qcard textarea.qother");
await page.keyboard.type("from the Coordinator tab");
await page.click(".tile[data-id='project:waity']");
await page.waitForSelector("#chat-log .qcard.ask", { timeout: 15000 });
await page.waitForTimeout(400);
out.ownTab = await page.evaluate(() => ({ activeTab, logCards: document.querySelectorAll("#chat-log .qcard").length,
  logQid: document.querySelector("#chat-log .qcard")?.dataset.qid || null, logText: document.querySelector("#chat-log .qcard textarea.qother")?.value || "",
  logHeadShown: [...document.querySelectorAll("#chat-log .qcard > .qhead")].some((h) => getComputedStyle(h).display !== "none"),
  pinnedWaity: !!document.querySelector("#qpin [data-qid='toolu_waity']"), pinTitle: document.querySelector("#qpin .qpin-title")?.textContent || "",
  pinCount: document.querySelector("#qpin .qpin-n")?.textContent || "", pinQid: document.querySelector("#qpin .qcard")?.dataset.qid || null }));
// back in the Coordinator's tab: the pick stays, with the text
await page.click(".tabs .tab[data-tab='cfg-agent-fleet']");
await page.waitForSelector("#qpin .qcard", { timeout: 15000 });
await page.waitForTimeout(300);
out.back = await block();
out.back.text = await page.evaluate(() => document.querySelector("#qpin .qcard textarea.qother")?.value || "");
// answering from the pinned card: the own-tab card's POST; then the block moves to the next question and the tile's ? goes
await page.click("#qpin .qcard .qq[data-q='1'] .qopt:nth-of-type(1)");
await page.click("#qpin .qcard .qsend");
await page.waitForTimeout(300);
// answering moves to the next question at once (Q-1329-MANY), before the server's next poll confirms it
out.sentState = await page.evaluate(() => ({ qid: document.querySelector("#qpin .qcard")?.dataset.qid || null, title: document.querySelector("#qpin .qpin-title")?.textContent || "",
  toast: document.querySelector("#toast")?.textContent || "" }));
answered = "waity";
await page.waitForFunction(() => document.querySelector("#qpin .qpin-title")?.textContent === "waity2 asks", null, { timeout: 15000 });
await page.waitForFunction(() => !document.querySelector(".tile[data-id='project:waity'] .tq"), null, { timeout: 15000 });
out.afterAnswer = await block();
out.afterAnswer.waityTileBadge = await page.evaluate(() => !!document.querySelector(".tile[data-id='project:waity'] .tq"));
out.notesAfterAnswer = await notes();   // the Coordinator's chat says what went to waity (CFG-1322), once
// Decline on the remaining pinned round (waity2): Claude Code's Esc through the server; the note says so, the block moves on
await page.click("#qpin .qcard .qdecline");
await page.waitForTimeout(300);
out.declinedState = await page.evaluate(() => ({ send: document.querySelector("#qpin .qcard .qsend")?.textContent || null, toast: document.querySelector("#toast")?.textContent || "" }));
answered = "waity2";
await page.waitForFunction(() => document.querySelector("#qpin")?.hidden === true, null, { timeout: 15000 });
out.notesAfterDecline = await notes();
out.pinGone = await page.evaluate(() => document.querySelector("#qpin").hidden);
out.posted = posted;
console.log(JSON.stringify(out));
await ctx.close();
