// CFG-1321 in a real headless Chrome against a test server with a FAKE second machine (tests/test_machines_chrome.py): a chip
// on every session tab (one look per machine), two tabs for the same project on two machines, a Z8 session's input works
// as local, a session outside tmux there is read-only, the Z8 going silent greys its tabs and switches their input off, Start
// it gets a ▾ with the other machine, the 3–5 warning counts both machines. The server's answers are passed through and later
// edited on the way (the Z8 down, six sessions). Nothing is typed into any real session.
// Prints one JSON line. Usage: node tests/machines.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-machines-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
let down = false;   // what the fleet looks like now: the Z8 silent
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
for (const ev of ["unhandledRejection", "uncaughtException"]) process.on(ev, (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const passJson = async (r, edit) => {
  let j;
  try { j = await (await r.fetch()).json(); } catch { try { await r.abort(); } catch {} return; }   // a poll the page dropped mid-flight
  try { await r.fulfill({ json: edit ? edit(j) : j }); } catch {}
};
await page.route("**/api/fleet-state", (r) => passJson(r, (j) => {
  if (down) {
    j.machines.list = j.machines.list.map((m) => m.id === "z8" ? { ...m, up: false, since: Date.now() / 1000 - 120, why: "No route to host" } : m);
    for (const s of Object.values(j.sessions)) if (s.machine === "z8") s.reachable = false;
  }
  return j;
}));
await page.route((u) => u.pathname.startsWith("/api/session/") && !u.pathname.includes("/send"), (r) => passJson(r, (j) => {
  if (down && j && j.machine === "z8" && j.live) { j.reachable = false; j.readonly = "unreachable"; j.since = Date.now() / 1000 - 120; j.messages = []; }
  return j;
}));
const api = async (path) => (await fetch(base + path)).json();
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab@z8']", { timeout: 30000 });   // the Z8 tabs come with the fleet-state poll
// six sessions across both machines (2 on WSL, 4 on the Z8 in this fleet): the warning comes with that first poll, once
await page.waitForFunction(() => !document.querySelector("#toast").hidden && /6 sessions/.test(document.querySelector("#toast").textContent), null, { timeout: 15000 });
out.warn = await page.evaluate(() => document.querySelector("#toast").textContent);
await page.waitForTimeout(400);
const tabsNow = async () => page.evaluate(() => ({
  tabs: [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => t.dataset.tab),
  names: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab, t.querySelector(".tname")?.textContent || null])),
  chips: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => {
    const c = t.querySelector(".mchip"); return [t.dataset.tab, c ? { id: c.dataset.machine, label: c.textContent, hue: c.style.getPropertyValue("--mh") } : null]; })),
  unreach: [...document.querySelectorAll(".area.chat .tabs .tab.unreach")].map((t) => t.dataset.tab),
  activeTab, titles: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab, t.title])),
}));
const chatNow = async () => page.evaluate(() => {
  const inp = document.querySelector("#chat-in"), ro = document.querySelector("#chat-log .sys.ro"), send = inp?.closest(".chatbar")?.querySelector("button.solid");
  return { tab: document.querySelector("#chat-log")?.dataset.tab, disabled: inp ? inp.disabled : null, placeholder: inp?.placeholder || null, sendDisabled: send ? send.disabled : null,
    ro: ro ? ro.textContent : null, msgs: document.querySelectorAll("#chat-log .msg").length, sys: [...document.querySelectorAll("#chat-log .sys")].map((e) => e.textContent) };
});
out.first = await tabsNow();
// a Z8 session: its messages over the hop, its input on, the placeholder saying where it goes
await page.click(".area.chat .tabs .tab[data-tab='lab@z8']");
await page.waitForFunction(() => document.querySelector("#chat-log")?.dataset.tab === "lab@z8" && document.querySelectorAll("#chat-log .msg").length > 0, null, { timeout: 15000 });
out.z8 = await chatNow();
// a session outside tmux there: read-only, the input off with the reason
await page.click(".area.chat .tabs .tab[data-tab='loose@z8']");
await page.waitForFunction(() => document.querySelector("#chat-log")?.dataset.tab === "loose@z8" && document.querySelector("#chat-log .sys.ro"), null, { timeout: 15000 });
out.loose = await chatNow();
// Start it ▾ on a project with no session: the default machine on the button, the other under the ▾; "on Z8" starts it there
await page.evaluate(() => openTab("life"));
await page.waitForSelector("#chat-log .startsplit", { timeout: 15000 });
out.start = await page.evaluate(() => ({ main: document.querySelector("#chat-log .startsplit button")?.textContent, def: document.querySelector("#chat-log .startsplit button")?.dataset.start,
  sys: document.querySelector("#chat-log .sys")?.textContent, hidden: document.querySelector("#chat-log .startpick")?.hidden }));
await page.click("#chat-log .startsplit .startmore");
out.start.others = await page.evaluate(() => [...document.querySelectorAll("#chat-log .startpick button")].map((b) => ({ id: b.dataset.machine, text: b.textContent, disabled: b.disabled })));
await page.click("#chat-log .startpick button[data-machine='z8']");
await page.waitForFunction(() => !document.querySelector("#toast").hidden && /Starting life on Z8/.test(document.querySelector("#toast").textContent), null, { timeout: 10000 });
out.start.toast = await page.evaluate(() => document.querySelector("#toast").textContent);
if (shot) await page.screenshot({ path: shot });
// the Z8 goes silent: its tabs grey, its chat's input off with "has not answered since", the WSL tabs untouched
down = true;
await page.click(".area.chat .tabs .tab[data-tab='lab@z8']");
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab@z8'].unreach", { timeout: 15000 });
try {
  await page.waitForFunction(() => document.querySelector("#chat-log")?.dataset.tab === "lab@z8" && document.querySelector("#chat-in")?.disabled, null, { timeout: 15000 });
} catch (e) {
  out.debug = { chat: await chatNow(), view: await page.evaluate(() => views["lab@z8"] && { live: views["lab@z8"].live, reachable: views["lab@z8"].reachable, readonly: views["lab@z8"].readonly, machine: views["lab@z8"].machine }),
    fsm: await page.evaluate(() => FS.machines), ro: await page.evaluate(() => Machines.readonly(views["lab@z8"], FS)) };
  throw e;
}
out.down = { ...(await tabsNow()), chat: await chatNow() };
// the Z8 back: grey gone, input on again
down = false;
try {
  await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='lab@z8'].unreach") && !document.querySelector("#chat-in")?.disabled, null, { timeout: 20000 });
} catch (e) {
  out.debug = { chat: await chatNow(), unreach: (await tabsNow()).unreach, view: await page.evaluate(() => views["lab@z8"] && { live: !!views["lab@z8"].live, reachable: views["lab@z8"].reachable, readonly: views["lab@z8"].readonly }),
    fsm: await page.evaluate(() => FS.machines), ro: await page.evaluate(() => Machines.readonly(views["lab@z8"], FS)), active: await page.evaluate(() => activeTab) };
  throw e;
}
out.back = { unreach: (await tabsNow()).unreach, chat: await chatNow() };
// the same count a poll later: the warning is not repeated (once per crossing) — the toast spot shows the last click's word
await page.waitForTimeout(5500);
out.warnAgain = await page.evaluate(() => ({ hidden: document.querySelector("#toast").hidden, text: document.querySelector("#toast").textContent }));
out.fleet = await api("/api/fleet-state").then((j) => ({ machines: j.machines, live_total: j.live_total, by: j.live_by_machine }));
console.log(JSON.stringify(out));
await ctx.close();
