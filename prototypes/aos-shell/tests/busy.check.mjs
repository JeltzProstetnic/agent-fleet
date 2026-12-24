// CFG-1717 in a real headless Chrome (tests/test_busy_chrome.py), on tests/test_qpin_chrome.py's offline test server. The user
// 2026-12-23: "the afos console is missing a "thinking or Whatchamaliting" blinker / progress indicator and the chat a "working or
// thinking" blinking dots" … "do the working / thinking indicator." The sessions' states come from the page's own polls (the
// fleet state every 5 s, the open tab's view), which the check rewrites per session (`mode` below) so a session starts and stops
// working while the page runs. Measured: the Coordinator's Home chat and a chat widget showing alpha end in the dots while their
// session works and lose them when it is idle or at a question; the input box does not move, the log grows by one line at most,
// no other node in the log or the widget is touched (none re-made, no image re-made); the console view shows, right above its
// status line, Claude Code's own working line (its spinner frames, one of its verbs, the seconds since his line, counting in CSS
// with no page write) while it works and the idle line (❯ and a blinking cursor, the user 17:58) while it waits, neither at a
// question; the dots, the glyph and the cursor animate, and stand still under prefers-reduced-motion.
// Prints one JSON line. Usage: node tests/busy.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-busy-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const wait = (ms) => page.waitForTimeout(ms);
const COORD = "cfg-agent-fleet";
const mode = { [COORD]: "idle", alpha: "working" };   // what the page's polls say about each session
let TURN = null;   // his last line's time in the console view, set by step 5 (the elapsed time is counted from it)
let EXTRA = [];    // CFG-1736: console entries appended after his line (a background task's notification that starts a new turn)
// "shell" (CFG-1736): the record's status when the turn is over and only a background shell / Monitor / agent runs — the fleet
// state's entry is left out (not live) so the view's own record decides, as busy.js reads it
const record = (st) => (st === "working" ? "busy" : st === "question" ? "busy" : st === "shell" ? "shell" : "idle");
await page.route("**/api/fleet-state", async (r) => {
  const j = await (await r.fetch()).json();
  for (const [p, st] of Object.entries(mode)) if (j.sessions?.[p]) Object.assign(j.sessions[p], st === "shell" ? { live: false } : { live: true, state: st });
  await r.fulfill({ json: j });
});
await page.route(/\/api\/session\/[^/?]+(\?view=console)?$/, async (r) => {
  const j = await (await r.fetch()).json(), p = decodeURIComponent(new URL(r.request().url()).pathname.split("/").pop());
  if (j.live && mode[p]) Object.assign(j.live, { status: record(mode[p]), state: mode[p] === "shell" ? null : mode[p] });
  const mine = [...(j.messages || [])].reverse().find((m) => m.kind === "user");   // his line in the console: sent at TURN (the elapsed time)
  if (mine && TURN) mine.ts = TURN;
  if (EXTRA.length && j.messages && /view=console/.test(r.request().url())) j.messages = [...j.messages, ...EXTRA];
  await r.fulfill({ json: j });
});
await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);
// a chat widget showing alpha (as tests/chatw.check.mjs makes one)
const W = ".area.chatw[data-w='chatw-1']";
const eid = await page.evaluate(() => S.layout.empty[0] || null);
await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);
await page.waitForSelector(W, { timeout: 10000 });
await page.click(`${W} .tab-add`);
await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
await page.fill("#tabmenu input[data-kind='session']", "alpha");
await page.press("#tabmenu input[data-kind='session']", "Enter");
await page.waitForSelector(`${W} .pane-log .msg`, { timeout: 10000 }).catch(() => {});
await page.evaluate((c) => { if (activeTab !== c) openTab(c); }, COORD);
await page.waitForFunction((c) => document.querySelector("#chat-log")?.dataset.tab === c && document.querySelector("#chat-log .msg"), COORD, { timeout: 15000 });
await wait(1500);

const look = (sel) => page.evaluate((sel) => {
  const log = document.querySelector(sel);
  if (!log) return null;
  const host = log.querySelector(":scope > .console") || log, n = host.querySelector(":scope > .busy-dots, :scope > .cl.busy");
  const bar = log.closest(".chat")?.querySelector(".chatbar");
  return { tab: log.dataset.tab, shown: !!n, cls: n ? n.className : null, text: n ? n.textContent : null, last: n ? (host === log ? log.lastElementChild === n : n.nextElementSibling?.classList.contains("status")) : null,
    h: n ? Math.round(n.getBoundingClientRect().height) : null, scrollH: log.scrollHeight,
    // where the content ends (the last line's bottom, in the log's scrolled coordinates) and where its first line starts
    end: Math.round(log.lastElementChild.getBoundingClientRect().bottom - log.getBoundingClientRect().top + log.scrollTop),
    firstTop: Math.round(log.firstElementChild.getBoundingClientRect().top - log.getBoundingClientRect().top + log.scrollTop), barTop: bar ? Math.round(bar.getBoundingClientRect().top) : null,
    atEnd: log.scrollHeight - log.scrollTop - log.clientHeight < 2,
    anim: n ? [...n.querySelectorAll(".bd, .bglyph")].map((d) => getComputedStyle(d).animationName) : [],
    colour: n ? getComputedStyle(n.querySelector(".bd, .bglyph")).backgroundColor + "|" + getComputedStyle(n.querySelector(".bd, .bglyph")).color : null };
}, sel);
// every node in the log and the widget marked; a MutationObserver lists every change but the indicator's own coming and going
const arm = () => page.evaluate((W) => {
  const roots = [document.querySelector("#chat-log"), document.querySelector(`${W} .pane-log`)].filter(Boolean);
  window.__mut = [];
  for (const r of roots) for (const n of r.querySelectorAll("*")) n.__kept = true;
  window.__obs?.disconnect();
  window.__obs = new MutationObserver((recs) => { for (const m of recs) {
    const busy = (n) => n.nodeType === 1 && n.matches(".busy-dots, .cl.busy, .cl.idle");
    if (m.type === "childList" && [...m.addedNodes, ...m.removedNodes].every(busy)) continue;
    if (m.target.closest?.(".busy-dots, .cl.busy, .cl.idle") && !window.__strict) continue;
    window.__mut.push(`${m.type}${m.attributeName ? "[" + m.attributeName + "]" : ""} ${m.target.className || m.target.nodeName}`);
  } });
  for (const r of roots) window.__obs.observe(r, { subtree: true, childList: true, attributes: true, characterData: true });
}, W);
const seen = () => page.evaluate((W) => {
  const roots = [document.querySelector("#chat-log"), document.querySelector(`${W} .pane-log`)].filter(Boolean);
  const fresh = roots.flatMap((r) => [...r.querySelectorAll("*")].filter((n) => !n.__kept && !n.closest(".busy-dots, .cl.busy, .cl.idle")).map((n) => n.tagName + "." + n.className));
  return { mut: window.__mut.slice(0, 20), fresh: fresh.slice(0, 20), imgs: roots.flatMap((r) => [...r.querySelectorAll("img")]).filter((i) => !i.__kept).length };
}, W);
const until = async (fn, arg, ms = 14000) => { const t = Date.now(); try { await page.waitForFunction(fn, arg, { timeout: ms }); } catch { return null; } return Date.now() - t; };
const shownIn = (sel, on) => until(([sel, on]) => { const l = document.querySelector(sel); const h = l && (l.querySelector(":scope > .console") || l);
  return !!h && !!h.querySelector(":scope > .busy-dots, :scope > .cl.busy") === on; }, [sel, on]);

// the Home tab's dot in the chat's tab row: its class, its animation, and its opacity sampled over 1.3 s (a console cursor's blink
// is hard on / off — only 0 and 1 — the user 18:06)
const HOMEDOT = `.area.chat .tabs > .tab[data-tab='${COORD}'] .dot`;
const dot = async (want = null) => {
  if (want) await until(([s, w]) => document.querySelector(s)?.classList.contains(w), [HOMEDOT, want]);
  const one = () => page.evaluate((s) => { const d = document.querySelector(s); const cs = d && getComputedStyle(d);
    return d ? { cls: d.className, anim: cs.animationName, dur: cs.animationDuration, timing: cs.animationTimingFunction, op: cs.opacity } : null; }, HOMEDOT);
  const first = await one(), ops = new Set();
  const t0 = Date.now();
  while (Date.now() - t0 < 1300) { ops.add((await one())?.op); await wait(30); }
  return { ...first, ops: [...ops].sort() };
};
// 1. alpha works, the Coordinator is idle: the widget's dots, none in the Home chat
await shownIn(`${W} .pane-log`, true);
out.start = { home: await look("#chat-log"), widget: await look(`${W} .pane-log`) };
out.dotIdle = await dot("idle");
// a persona's chat tab not answering (the owner's Q-1717-PERSONA-BLINK "Sessions only"): its idle dot stays steady — drawn the
// way the chat's tab row draws one (app.js tabBar: div.tab.persona-tab > span.dot.idle), beside the real tabs
out.personaDot = await page.evaluate(() => {
  const row = document.querySelector(".area.chat .tabs"), t = el("div", { class: "tab persona-tab", "data-tab": "persona:zz-test" }, el("span", { class: "dot idle" }));
  row.append(t);
  const cs = getComputedStyle(t.querySelector(".dot")), r = { cls: t.querySelector(".dot").className, anim: cs.animationName, op: cs.opacity };
  t.remove();
  return r;
});
// 2. the Coordinator starts working: the Home chat's dots on the next fleet-state poll, nothing else touched
await arm();
const before = await look("#chat-log");
mode[COORD] = "working";
out.homeOnMs = await shownIn("#chat-log", true);
out.homeOn = { before, after: await look("#chat-log"), seen: await seen() };
out.dotWorking = await dot("busy");
await wait(5600);   // one more poll with nothing changed: nothing touched at all
out.homeSteady = await seen();
// 3. idle again: the dots go, in place
await arm();
mode[COORD] = "idle";
out.homeOffMs = await shownIn("#chat-log", false);
out.homeOff = { after: await look("#chat-log"), seen: await seen() };
// 3b. CFG-1736: working, then the turn ends with a background shell still running ("shell"): the dots go, the tab's dot is idle
mode[COORD] = "working";
out.homeShellOnMs = await shownIn("#chat-log", true);
mode[COORD] = "shell";
out.homeShellOffMs = await shownIn("#chat-log", false);
out.homeShell = await look("#chat-log");
out.dotShell = await dot("idle");
mode[COORD] = "idle";
// 4. alpha at a question: not work — the widget's dots go
await arm();
mode.alpha = "question";
out.widgetOffMs = await shownIn(`${W} .pane-log`, false);
out.widgetOff = { after: await look(`${W} .pane-log`), seen: await seen() };
// 5. the console view of the Home chat, right above its status line: idle → the idle line (❯ and a blinking cursor); working →
// Claude Code's working line (its spinner frames, one of its verbs, the seconds since his line, counting with no page write);
// idle again → the idle line in the same place; at a question → neither
const con = () => page.evaluate(() => {
  const box = document.querySelector("#chat-log > .console");
  if (!box) return null;
  const n = box.querySelector(":scope > .cl.busy, :scope > .cl.idle"), st = box.querySelector(":scope > .cl.status");
  const pseudo = (sel) => { const e = n && n.querySelector(sel); return e && getComputedStyle(e).display !== "none" ? getComputedStyle(e, "::before").content.replace(/^"|"$/g, "") : ""; };
  const g = n && n.querySelector(".bglyph, .icur");
  return { state: n ? n.className : null, count: box.querySelectorAll(":scope > .cl.busy, :scope > .cl.idle").length, aboveStatus: n ? n.nextElementSibling === st : null,
    glyph: n && n.matches(".busy") ? pseudo(".bglyph") : n ? n.querySelector(".iglyph").textContent + " " + n.querySelector(".icur").textContent : null,
    verb: n?.querySelector(".bverb")?.textContent || null,
    // the counters' values as CSS computes them (a pseudo-element's counter text is not readable from script), each part only
    // when it is displayed, and the seconds' drawn width
    elapsed: n && n.matches(".busy") && !n.querySelector(".bel").hidden ? (() => {
      const b = n.querySelector(".bel"), cs = getComputedStyle(b), shown = (s) => getComputedStyle(n.querySelector(s)).display !== "none";
      return (shown(".bmin") ? cs.getPropertyValue("--ccm").trim() + "m" : "") + (shown(".bsp") ? " " : "") + (shown(".bsec") ? cs.getPropertyValue("--ccr").trim() + "s" : "");
    })() : null,
    secW: n && n.matches(".busy") ? Math.round(n.querySelector(".bsec").getBoundingClientRect().width) : null,
    colour: g ? getComputedStyle(g).color : null, anim: g ? getComputedStyle(g, n.matches(".busy") ? "::before" : null).animationName : null,
    statusTop: st ? Math.round(st.getBoundingClientRect().top) : null, barTop: Math.round(document.querySelector(".area.chat .chatbar").getBoundingClientRect().top) };
});
const conIs = (want) => until((want) => { const b = document.querySelector("#chat-log > .console"); const n = b && b.querySelector(":scope > .cl.busy, :scope > .cl.idle");
  return !!b && (n ? n.className : null) === want; }, want);
TURN = new Date(Date.now() - 5000).toISOString();
await page.evaluate(() => { localStorage.setItem("aos.expert", "1"); expert = true; render(); refreshTab(); });
await page.waitForSelector("#chat-log .console .cl.status", { timeout: 15000 }).catch(() => {});
out.conIdleMs = await conIs("cl idle");
out.conIdle = await con();
await arm();
mode[COORD] = "working";
out.conOnMs = await conIs("cl busy");
await wait(300);
const frames = new Set();
const t0 = Date.now();
while (Date.now() - t0 < 1600) { frames.add((await con()).glyph); await wait(40); }
out.conFrames = [...frames];
out.conOn = { ...(await con()), expect: Math.round((Date.now() - Date.parse(TURN)) / 1000) };
await page.evaluate(() => { window.__strict = true; });   // from here even the line's own nodes: the seconds count in CSS alone
await wait(2200);
if (process.env.AOS_SHOTS_DIR) await page.locator("#chat-log > .console").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1717-console-working.png") }).catch(() => {});
out.conLater = { ...(await con()), expect: Math.round((Date.now() - Date.parse(TURN)) / 1000) };
out.conCount = await seen();
await page.evaluate(() => { window.__strict = false; });
// CFG-1736: a new turn — a background task's notification after his line wakes the session — counts from its own start, the
// old clock is gone; then the turn ends with a background shell still running ("shell"): the idle line, not the working one
const verbBefore = out.conLater.verb;
const EVENT_AT = new Date(Date.now() - 1000).toISOString();
EXTRA = [{ kind: "event", id: "cfg1736-event", text: "Background command finished", ts: EVENT_AT }];
await page.evaluate(() => refreshTab());
out.conNewTurnMs = await until(() => { const e = document.querySelector("#chat-log > .console > .cl.busy");
  return !!e && e._turn === "cfg1736-event"; }, null);
await wait(300);
out.conNewTurn = { ...(await con()), before: verbBefore, expect: Math.round((Date.now() - Date.parse(EVENT_AT)) / 1000),
  oldExpect: Math.round((Date.now() - Date.parse(TURN)) / 1000) };
mode[COORD] = "shell";
out.conShellMs = await conIs("cl idle");
out.conShell = await con();
mode[COORD] = "working";
await conIs("cl busy");
EXTRA = [];   // his line is the turn again; the console drops the notification before the next step watches it
await page.evaluate(() => refreshTab());
await until(() => { const e = document.querySelector("#chat-log > .console > .cl.busy"); return !!e && e._turn !== "cfg1736-event"; }, null);
await wait(600);
await arm();
mode[COORD] = "idle";
out.conOffMs = await conIs("cl idle");
out.conOff = { after: await con(), seen: await seen() };
if (process.env.AOS_SHOTS_DIR) await page.locator("#chat-log > .console").screenshot({ path: join(process.env.AOS_SHOTS_DIR, "cfg1717-console-idle.png") }).catch(() => {});
await arm();
mode[COORD] = "question";
out.conQMs = await conIs(null);
out.conQ = { after: await con(), seen: await seen() };
out.dotQ = await dot("waiting");
// 6. reduced motion: a still ✻, a still cursor, still dots
mode[COORD] = "idle";
await conIs("cl idle");
await page.emulateMedia({ reducedMotion: "reduce" });
out.conIdleReduced = await con();
out.dotReduced = await dot("idle");
mode[COORD] = "working";
await conIs("cl busy");
const still = new Set();
for (let i = 0; i < 12; i++) { still.add((await con()).glyph); await wait(60); }
out.conReduced = { ...(await con()), frames: [...still] };
await page.evaluate(() => { localStorage.setItem("aos.expert", ""); expert = false; render(); refreshTab(); });
await shownIn("#chat-log", true);
await wait(600);
out.chatReduced = await look("#chat-log");
console.log(JSON.stringify(out));
await ctx.close();
