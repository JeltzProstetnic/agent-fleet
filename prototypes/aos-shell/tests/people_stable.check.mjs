// CFG-1697 (the owner 2026-12-23 16:13: "left people widget still ocasionally visibly refreshes somehow"): new mail — even a newsletter
// under "other" — made msgsLoad → peopleRefresh rebuild the People body with fresh, not-yet-loaded face <img>s: a blink. Measured
// here: the faces on the People tiles are tagged, one more mail arrives (the next /api/messages answer carries it), msgsLoad runs,
// and in the same task we count the tagged pictures still on the tiles and the ones not loaded. Prints one JSON line.
// Usage: node tests/people_stable.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-people-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const PEOPLE = ".area.people";

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(`${PEOPLE} .tile[data-id='person:ann-ex'] img`, { timeout: 30000 });
await page.waitForFunction(() => typeof MSGV !== "undefined" && MSGV.loaded, null, { timeout: 30000 });
await page.waitForFunction((P) => [...document.querySelectorAll(`${P} .tile img`)].every((i) => i.complete), PEOPLE, { timeout: 30000 });
// the next answer carries one more mail: a newsletter (other) and a new unread one from Bob
await page.route("**/api/messages?view=time&limit=*", async (route) => {
  const r = await route.fetch(), j = await r.json(), now = Date.now() / 1000;
  j.messages = [{ channel: "mail", id: "<new-n@t>", ts: now - 5, sender_name: "Digest", sender_addr: "n@list.example", subject: "New digest",
    preview: "links", text: "links", unread: true, list_id: "list.example", bulk: true, person: null },
  { channel: "mail", id: "<new-b@t>", ts: now - 3, sender_name: "Bob Builder", sender_addr: "bob@example.com", subject: "Hi",
    preview: "hi", text: "hi", unread: true, list_id: "", bulk: false, person: "person:bob-builder" }, ...j.messages];
  await route.fulfill({ response: r, json: j });
});
Object.assign(out, await page.evaluate(async (P) => {
  const imgs = [...document.querySelectorAll(`${P} .tile img`)];
  imgs.forEach((i, n) => { i.cfg1697 = n; });   // a property, not an attribute: the pool matches pictures by their HTML
  const body = document.querySelector(`${P} > .body`);
  const tiles = [...document.querySelectorAll(`${P} .tile[data-id]`)];
  const sig = MSGV.sig;
  await msgsLoad();
  const now = [...document.querySelectorAll(`${P} .tile img`)];
  return { before: imgs.length, after: now.length, kept: now.filter((i) => i.cfg1697 != null).length,
    notLoaded: now.filter((i) => !i.complete).length, sigChanged: MSGV.sig !== sig,
    bobDot: !!document.querySelector(`${P} .tile[data-id='person:bob-builder'] .mdot`), sameBody: document.querySelector(`${P} > .body`) === body,
    sameTiles: tiles.length > 0 && tiles.every((t) => t.isConnected) };
}, PEOPLE));
console.log(JSON.stringify(out));
await ctx.close();
