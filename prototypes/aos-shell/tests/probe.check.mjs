// CFG-1766 in a real headless Chrome against a test server (tests/test_probe_chrome.py): the session list fails here and the
// FAKE Z8's snapshot says its list failed too — every session stays on screen, its tab marked "status unknown" with the whole
// label as its hover, its chat saying "status unknown — probe slow (…)" instead of "has no live session", its project tile's line
// the label; then both lists answer again, here without lab: lab's tab and tile lose their session, the Z8's lose the mark.
// The failure is made by moving the stub's list file away (the stub's `cat` fails) and by a flag file the fake snapshot reads.
// Prints one JSON line. Usage: node tests/probe.check.mjs <afos-base> <tmp-dir>
import { mkdtempSync, existsSync, readdirSync, renameSync, writeFileSync, unlinkSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, dir] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-probe-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
for (const ev of ["unhandledRejection", "uncaughtException"]) process.on(ev, (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const tabs = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab,
  { stale: t.classList.contains("stale"), mark: t.querySelector(".tstale")?.textContent || null, title: t.title.split("\n")[0] }])));
const tile = () => page.evaluate(() => { const it = S.items.projects.find((x) => x.name === "lab"), t = it && document.querySelector(`.tile[data-id="${CSS.escape(it.id)}"]`);
  return t ? { stale: t.classList.contains("stale"), st: t.querySelector(":scope > .txt > .st")?.textContent || null } : null; });
const chat = () => page.evaluate(() => ({ tab: document.querySelector("#chat-log")?.dataset.tab, stale: document.querySelector("#chat-log .sys.stale")?.textContent || null,
  start: !!document.querySelector("#chat-log .startsplit"), sys: [...document.querySelectorAll("#chat-log .sys")].map((e) => e.textContent) }));

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab@z8']", { timeout: 30000 });
await page.evaluate(() => openTab("lab"));
await page.waitForFunction(() => document.querySelector("#chat-log")?.dataset.tab === "lab" && document.querySelectorAll("#chat-log .msg").length > 0, null, { timeout: 15000 });
out.before = { tabs: await tabs(), chat: await chat(), tile: await tile() };
// the probes fail: this machine's list (the stub's file moved away) and the Z8's own list (its snapshot says so)
renameSync(join(dir, "list.txt"), join(dir, "list.off"));
writeFileSync(join(dir, "z8-list-fails"), "1");
try {
  await page.waitForFunction(() => document.querySelector(".area.chat .tabs .tab[data-tab='lab'].stale") && document.querySelector(".area.chat .tabs .tab[data-tab='lab@z8'].stale")
    && document.querySelector("#chat-log .sys.stale"), null, { timeout: 40000 });
  await page.waitForFunction(() => { const it = S.items.projects.find((x) => x.name === "lab"); return !it || !document.querySelector(`.tile[data-id="${CSS.escape(it.id)}"]`)
    || document.querySelector(`.tile.stale[data-id="${CSS.escape(it.id)}"]`); }, null, { timeout: 15000 });
} catch (e) {
  out.debug = { tabs: await tabs(), chat: await chat(), fs: await page.evaluate(() => ({ probe: FS?.probe, lab: FS?.sessions?.lab, z8: FS?.sessions?.["lab@z8"] })) };
  console.error(JSON.stringify(out));
  throw e;
}
out.failed = { tabs: await tabs(), chat: await chat(), tile: await tile(), probe: await page.evaluate(() => FS.probe) };
// both answer again, this machine's list without lab: lab is gone; the Z8's sessions stay, unmarked
writeFileSync(join(dir, "list.txt"), "cfg-agent-fleet: busy, pid 11, context 40 %\n");
unlinkSync(join(dir, "list.off"));
unlinkSync(join(dir, "z8-list-fails"));
try {
  await page.waitForFunction(() => !FS?.sessions?.lab?.live && !document.querySelector(".area.chat .tabs .tab.stale") && document.querySelector("#chat-log .startsplit"), null, { timeout: 40000 });
} catch (e) {
  out.debug = { tabs: await tabs(), chat: await chat(), fs: await page.evaluate(() => ({ probe: FS?.probe, lab: FS?.sessions?.lab })) };
  console.error(JSON.stringify(out));
  throw e;
}
out.back = { tabs: await tabs(), chat: await chat(), tile: await tile(), probe: await page.evaluate(() => FS.probe) };
console.log(JSON.stringify(out));
await ctx.close();
