// CFG-1323 reopened in a real headless Chrome (tests/test_chatappend_chrome.py). The user 2026-12-11: "also the console is jumping
// position a bit again when new text is appended, which is annoying when i scrol up to read sth". A session with a long log —
// longer than the window of its transcript the server sends (the chat's last 60 entries, the console's last 200) — read further
// up; then new turns are appended to its transcript. After each way the page takes them in — the 4-s tab refresh, a full redraw
// (render), the 60-s state check (load(true)) — the first line he sees must be the same line at the same offset from the log's
// top edge, to the pixel. A reader at the end stays at the end. target: "chat" (the chat widget's log), "pane" (the session's
// tab dragged out — a chat widget holding it since CFG-1494) or "chatw" (a chat widget the picker made, CFG-1455). Prints one JSON line.
// Usage: node tests/chatappend.check.mjs <afos-base> <transcript.jsonl> <chat|console> <columns|mosaic> <chat|pane>
import { mkdtempSync, existsSync, readdirSync, appendFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, tr, mode = "chat", layout = "columns", target = "chat"] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatappend-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
if (mode === "console") await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
await page.click(".tile[data-id='project:waity']");
await page.waitForFunction(() => activeTab === "waity" && document.querySelector("#chat-log [data-key]"), null, { timeout: 15000 });
if (target === "pane") {   // the tab dragged out into an empty widget's place (CFG-1373) — a chat widget holding it since CFG-1494
  await page.evaluate(async () => { const r = await api("/api/empty", { op: "add" }); await load(); await paneOut("waity", { kind: "fill", id: r.id }); });
  await page.waitForSelector(".area.chatw .pane-log[data-tab='waity'] [data-key]", { timeout: 15000 });
}
if (target === "chatw") {   // a chat widget (CFG-1455) in an empty widget's place, showing the session
  await page.evaluate(async (mode) => { const r = await api("/api/empty", { op: "add" }); await load();
    const f = await api("/api/widget", { op: "fill", id: r.id, key: "chat", ...placed(r.id) }); await load();
    chatwSet(f.key, { tabs: ["waity"], active: "waity", view: mode }); }, mode);   // its own chat | console switch (Q-1455-B1)
  await page.waitForSelector(".area.chatw .pane-log[data-tab='waity'] [data-key]", { timeout: 15000 });
}
await page.waitForTimeout(600);
const LOG = target === "chat" ? "#chat-log" : ".area.chatw .pane-log[data-tab='waity']";   // pane (dragged out) and chatw (the picker's): both chat widgets
const fetchNow = target === "chat" ? "await refreshTab()" : "await paneFetch('waity')";

let turn = 1000;
const append = (n) => {   // n new turns at the end of the transcript, as a working session writes them
  let s = "";
  for (let i = 0; i < n; i++, turn++) {
    const ts = new Date(Date.UTC(2026, 11, 11, 12, 0, 0) + turn * 1000).toISOString();
    s += JSON.stringify({ type: "user", uuid: `u-${turn}`, timestamp: ts, message: { content: `go on ${turn}` } }) + "\n";
    s += JSON.stringify({ type: "assistant", uuid: `a-${turn}`, timestamp: ts, message: { content: [{ type: "text", text: `Step ${turn}: ` + "new text appended at the end. ".repeat(20) }] } }) + "\n";
  }
  appendFileSync(tr, s);
};
// the first line he sees: its key, its text, how far below the log's top edge its top is (CSS px, unrounded)
const first = () => page.evaluate((sel) => {
  const log = document.querySelector(sel);
  if (!log) return null;
  const top = log.getBoundingClientRect().top;
  const rows = [...log.querySelectorAll(":scope > [data-key], :scope > .console > [data-key]")];
  const n = rows.find((x) => x.getBoundingClientRect().bottom > top + 1);
  return n ? { key: n.dataset.key, text: n.textContent.slice(0, 40), off: n.getBoundingClientRect().top - top, top: log.scrollTop,
    max: log.scrollHeight - log.clientHeight, console: !!log.querySelector(".console") } : null;
}, LOG);
const settle = () => page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
const out = { errors, mode, layout, target, layoutNow: await page.evaluate(() => S.layout.mode) };
await page.evaluate((sel) => { document.querySelector(sel).scrollTop = 300; }, LOG);   // reading further up, near the top
await settle();
out.reading = await first();
const steps = [["refresh", fetchNow], ["render", "render()"], ["loadQuiet", "lastSig = ''; await load(true)"], ["refresh2", fetchNow]];
for (const [name, call] of steps) {
  append(3);   // 6 entries: as many of the oldest leave the server's window
  await page.evaluate(`(async () => { ${call}; })()`);
  await page.waitForTimeout(500); await settle();
  if (name.startsWith("render") || name === "loadQuiet") { await page.evaluate(`(async () => { ${fetchNow}; })()`); await page.waitForTimeout(400); await settle(); }
  out[name] = await first();
}
// at the end: stays at the end
await page.evaluate((sel) => { const l = document.querySelector(sel); l.scrollTop = l.scrollHeight; }, LOG);
await settle();
append(3);
await page.evaluate(`(async () => { ${fetchNow}; })()`);
await page.waitForTimeout(500); await settle();
out.end = await first();
console.log(JSON.stringify(out));
await ctx.close();
