// CFG-1342 in a real Chrome (Q-1342-RELOAD, the DEV: "Show a Reload button"). An open page that runs code from before a restart
// printed "undefined" for every chat entry of a new kind. Here: the page knows the build it was loaded with; when the 5 s
// fleet-state poll reports another one (the server was updated — simulated by rewriting the poll's answer), the notice
// "AFOS was updated — Reload" appears once in the header next to "AFOS alpha 0.1" (Q-1342-POS, the DEV: "In the header"),
// covering nothing, while the user keeps typing in the chat box (focus and text untouched); the notice spot above the taskbar stays
// as it was; a click on Reload reloads the page. And every chat renderer draws an entry it does not know as nothing — never
// "undefined".
// Usage: node tests/buildnote.check.mjs <afos-base> [screenshot.png]   → prints one JSON line
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-build-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [], out = {};
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#taskbar", { timeout: 30000 });
await page.waitForFunction(() => typeof FS !== "undefined" && FS && document.querySelector("#chat-in"), null, { timeout: 30000 });
await page.waitForTimeout(800);
out.before = await page.evaluate(() => ({ meta: document.querySelector('meta[name="afos-build"]')?.content ?? null,
  polled: FS.build ?? null, hidden: document.querySelector("#buildnote")?.hidden ?? null }));

// the user types in the chat box; meanwhile the server is "updated"
await page.click("#chat-in");
await page.keyboard.type("hello wor");
// the poll's answer, rewritten: another build, and (CFG-1443) what the server says about the paired afos-hands
let HANDS = null;
await page.route("**/api/fleet-state", async (route) => {
  const r = await route.fetch(), j = await r.json();
  await route.fulfill({ response: r, json: { ...j, build: "f00dfeedbeef", ...(HANDS === undefined ? {} : { hands_ext: HANDS }) } });
});
await page.waitForFunction(() => { const t = document.querySelector("#buildnote"); return t && !t.hidden; }, null, { timeout: 15000 })
  .catch(() => {});
await page.keyboard.type("ld");
out.shown = await page.evaluate(async () => {
  const t = document.querySelector("#buildnote"), ae = document.activeElement;
  if (!t) return { visible: false, missing: true, focus: ae?.id ?? null, typed: ae?.value ?? null };
  for (let i = 0; i < 40 && document.elementFromPoint(innerWidth / 2, innerHeight / 2) === document.documentElement; i++)
    await new Promise((res) => setTimeout(res, 100));   // a redraw's view transition: every point hits <html> meanwhile
  const box = (n) => { const q = n?.getBoundingClientRect(); return q && q.width > 0 ? [q.left, q.top, q.right, q.bottom] : null; };
  const r = t.getBoundingClientRect(), brand = document.querySelector("#bar .brand");
  const btn = t.querySelector("button");
  const at = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
  // what else is drawn in the header row: the notice must overlap none of it
  const others = ["#focus", "#topnav", "#bar .bar-right", "#bar .brand"].map((s) => [s, box(document.querySelector(s))]);
  const hit = (a, b) => a && b && a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
  return { visible: !t.hidden && r.height > 0, text: t.textContent.replace(/\s+/g, " ").trim(), buttons: t.querySelectorAll("button").length,
    button: btn?.textContent ?? null, focus: ae?.id ?? null, typed: ae?.value ?? null, inHeader: !!t.closest("#bar"),
    position: getComputedStyle(t).position, rect: box(t), brandRight: brand.getBoundingClientRect().right,
    overlaps: others.filter(([, b]) => hit(box(t), b)).map(([s]) => s), topmost: t.contains(at),
    border: getComputedStyle(t).borderTopColor, toastBorder: getComputedStyle(document.querySelector("#toast")).borderTopColor };
});
// more polls: the same notice stays, drawn once; an ordinary toast keeps its own place in the notice spot
out.again = await page.evaluate(async () => {
  const b = document.querySelector("#buildnote button");
  if (!b) return { visible: false, missing: true };
  b._mark = 1;
  await loadFS(); await loadFS();
  toast("an ordinary notice", 60000);
  await new Promise((res) => setTimeout(res, 50));
  const t = document.querySelector("#buildnote"), o = document.querySelector("#toast");
  return { visible: !t.hidden, sameButton: document.querySelector("#buildnote button")?._mark === 1,
    buttons: t.querySelectorAll("button").length, toastLifted: o.classList.contains("lift") || o.classList.contains("lift2"),
    toastBottomGap: Math.round(innerHeight - o.getBoundingClientRect().bottom) };
});
// CFG-1443 reopened (the user: "and this time there was no visual indication that the extension needed updating" — the notice
// was a 12-s toast): the older afos-hands is named in the notice spot above the taskbar, with the reload step, and STAYS — past
// the old toast's 12 s, across polls, through a poll while no browser is paired — until a poll says the paired one is the one
// that ships. An ordinary toast meanwhile sits above it; the user's focus and typing are never touched.
const NOTICE = "afos-hands 0.12 is loaded, 0.13 ships — reload it: chrome://extensions → afos-hands → Reload";
const spot = () => page.evaluate(() => {
  const x = document.querySelector("#extnote"), o = document.querySelector("#toast"), r = (n) => n.getBoundingClientRect();
  const shown = (n) => !!n && !n.hidden && r(n).height > 0;
  const hit = (a, b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
  const at = shown(x) ? document.elementFromPoint(r(x).left + r(x).width / 2, r(x).top + r(x).height / 2) : null;
  return { shown: shown(x), text: x ? x.textContent.replace(/\s+/g, " ").trim() : null, inToast: o.textContent.includes("afos-hands"),
    bottomGap: shown(x) ? Math.round(innerHeight - r(x).bottom) : null, topmost: !!at && !!x && x.contains(at),
    overTaskbar: shown(x) ? r(x).bottom <= document.querySelector("#taskbar").getBoundingClientRect().top : null,
    toastShown: shown(o), toastOverlaps: shown(x) && shown(o) ? hit(r(x), r(o)) : null, toastAbove: shown(x) && shown(o) ? r(o).bottom <= r(x).top : null,
    // a notice that stays must cover nothing of the desk: not the chat's input box and Send, not any widget
    covers: shown(x) ? [...document.querySelectorAll("#desk .area[data-w], #chat-in, .chatbar button")].filter((a) => a.getClientRects().length && hit(r(a), r(x)))
      .map((a) => a.dataset.w || a.id || a.textContent.trim()) : null,
    inputBottom: Math.round(document.querySelector("#chat-in").getBoundingClientRect().bottom),
    focus: document.activeElement?.id ?? null, typed: document.activeElement?.value ?? null, mark: x?._mark ?? null };
});
out.ext = { before: await spot() };
HANDS = { loaded: "0.12", shipped: "0.13", copy: null, notice: NOTICE };
await page.evaluate(async () => { await loadFS(); await loadFS(); });   // CFG-1772: two polls agreeing show it, one odd poll never
await page.waitForTimeout(300);   // the desk makes room for it
out.ext.first = await spot();
await page.evaluate(() => { const x = document.querySelector("#extnote"); if (x) x._mark = 1; });
await page.waitForTimeout(13000);   // longer than the old toast lived
await page.evaluate(async () => { await loadFS(); await loadFS(); });
out.ext.after13s = await spot();
await page.evaluate(() => toast("an ordinary notice", 60000));
out.ext.withToast = await spot();
if (shot) await page.screenshot({ path: shot.replace(/\.png$/, "") + "-extnote.png" });
HANDS = null;   // the browser not paired for a moment (it reconnects): nothing is known, the notice stands
await page.evaluate(async () => { await loadFS(); });
out.ext.unpaired = await spot();
HANDS = undefined;   // a server without the field: the same
await page.evaluate(async () => { await loadFS(); });
out.ext.noField = await spot();
HANDS = { loaded: "0.13", shipped: "0.13", copy: "0.13", notice: null };   // he reloaded it: the paired one is the one that ships
await page.evaluate(async () => { await loadFS(); await loadFS(); });   // two polls agreeing hide it (CFG-1772)
await page.waitForTimeout(300);
out.ext.reloaded = await spot();
out.ext.toastGapAfter = await page.evaluate(() => Math.round(innerHeight - document.querySelector("#toast").getBoundingClientRect().bottom));
HANDS = null;
if (shot) await page.screenshot({ path: shot });

// every chat renderer: an entry of a kind it does not know is drawn as nothing, never "undefined"
out.render = await page.evaluate(() => {
  const ENTRIES = [{ role: "user", text: "a line of mine" }, { role: "assistant", text: "her answer" },
    { role: "answers", outcome: "answered", id: "t1", items: [{ q: "Q-1342-RELOAD", a: "Show a Reload button", skipped: false }] },
    { role: "note", text: "a shell note" }, { role: "brand-new-kind" }, { role: "brand-new-kind", text: "zz-unknown-zz" }, { role: "assistant" }, { role: "user" }];
  const box = document.createElement("div");
  box.replaceChildren(...personaLog("persona:companion",{ messages: ENTRIES }));
  const persona = { text: box.textContent, kids: box.children.length, ans: box.querySelectorAll(".msg.ans").length,
    ansText: box.querySelector(".msg.ans")?.textContent || "" };
  const p = activeTab, log = document.querySelector("#chat-log");
  keepView(p, { live: { status: "idle", context: 10 }, messages: ENTRIES });   // the view the chat draws (per kind since Q-1455-B1)
  fillLog(log);
  const session = { text: log.textContent, kids: log.children.length, ans: log.querySelectorAll(".msg.ans").length };
  expert = true;   // the chat's console view
  keepView(p, { view: "console", live: { status: "idle", context: 10 }, messages: [{ kind: "user", text: "hi" }, { kind: "assistant" },
    { kind: "brand-new-kind" }, { kind: "brand-new-kind", text: "zz-unknown-zz" }, { kind: "toString" }, { kind: "tool", text: "Bash(ls)" }] });
  fillLog(log);   // the console view: fillLog draws by the view's own `view`
  expert = false;
  const con = log.querySelector(".console"), lines = [...con.querySelectorAll(":scope > .cl:not(.status):not(.busy):not(.idle)")];   // not its status line, not the working / idle line (CFG-1717)
  const consoleV = { text: lines.map((n) => n.textContent).join("|"), lines: lines.length };
  return { persona, session, console: consoleV };
});

// Reload: the page loads again (the simulated update is over: the real server's build again)
await page.unroute("**/api/fleet-state");
await page.evaluate(() => { window.__before = 1; });
if (await page.$("#buildnote button")) {
  await Promise.all([page.waitForEvent("load", { timeout: 30000 }), page.click("#buildnote button")]);
  await page.waitForFunction(() => typeof FS !== "undefined" && FS, null, { timeout: 30000 });
  await page.waitForTimeout(500);
}
out.after = await page.evaluate(() => ({ reloaded: typeof window.__before === "undefined", hidden: document.querySelector("#buildnote")?.hidden ?? null }));
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
