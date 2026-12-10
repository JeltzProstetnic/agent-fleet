// Checks the AFOS frames extension (extension/afos-frames, CFG-1229) in a real Chrome, offline:
// - a page on 127.0.0.1 at a port the extension counts as AFOS frames a site that sends
//   X-Frame-Options: DENY + CSP frame-ancestors 'none' → it loads; a link clicked inside that frame → the next page loads too;
// - the same site framed by a page that is not AFOS (localhost, another port) → stays blocked.
// Every server listens on a free port, never a fixed one (CFG-1341: 8436 made two suites at once fail with EADDRINUSE).
// Prints one JSON line; exit 0. Usage: node tests/frames_ext.check.mjs [--no-extension]
import http from "node:http";
import { mkdtempSync, existsSync, readdirSync, cpSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const shipped = join(here, "..", "extension", "afos-frames");
const withExt = !process.argv.includes("--no-extension");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);

const deny = { "X-Frame-Options": "DENY", "Content-Security-Policy": "frame-ancestors 'none'", "Content-Type": "text/html" };
const site = http.createServer((q, s) => {
  s.writeHead(200, deny);
  s.end(q.url.startsWith("/next") ? "<p id=t>next page</p>" : "<p id=t>framed page</p><a id=go href='/next'>next</a>");
});
const parent = (port) => http.createServer((q, s) => {
  s.writeHead(200, { "Content-Type": "text/html" });
  s.end(`<iframe id=f src="http://localhost:${site.address().port}/" width=600 height=300></iframe>`);
});
await new Promise((r) => site.listen(0, "127.0.0.1", r));
const afos = parent(); await new Promise((r) => afos.listen(0, "127.0.0.1", r));
const afosPort = afos.address().port;
const other = parent(); await new Promise((r) => other.listen(0, "127.0.0.1", r));

// The shipped worker counts only 127.0.0.1/localhost:843x as AFOS (live AFOS is 8431), so Chrome loads a copy whose AFOS
// pattern accepts this run's port as well; the rest is the shipped extension byte for byte. rules.json names no port
// (initiator 127.0.0.1) and is copied unchanged. test_frames_ext.py checks the shipped pattern still covers 8431-8439.
let ext = null;
if (withExt) {
  ext = mkdtempSync(join(tmpdir(), "afos-frames-ext-"));
  cpSync(shipped, ext, { recursive: true });
  const bg = join(ext, "background.js"), src = readFileSync(bg, "utf8");
  const line = /^const AFOS = \/(.*)843\\d(.*)\/;$/m;
  if (!line.test(src)) throw new Error("background.js has no `const AFOS = /…843\\d…/;` line to add the test port to");
  writeFileSync(bg, src.replace(line, (_, a, b) => `const AFOS = /${a}(?:843\\d|${afosPort})${b}/;`));
}

const args = withExt ? [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`] : [];
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-frames-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, args });
if (withExt && !ctx.serviceWorkers().length) await ctx.waitForEvent("serviceworker", { timeout: 10000 }).catch(() => {});

const text = async (page) => {
  const f = page.frames().find((x) => x !== page.mainFrame());
  try { return f ? await f.$eval("#t", (e) => e.textContent) : null; } catch { return null; }
};
const p1 = await ctx.newPage();
await p1.goto(`http://127.0.0.1:${afosPort}/`); await p1.waitForTimeout(1500);
const afosFirst = await text(p1);
let afosNext = null;
const fr = p1.frames().find((x) => x !== p1.mainFrame());
if (fr && afosFirst) { await fr.click("#go").catch(() => {}); await p1.waitForTimeout(1500); afosNext = await text(p1); }
const p2 = await ctx.newPage();
await p2.goto(`http://localhost:${other.address().port}/`); await p2.waitForTimeout(1500);
const otherFirst = await text(p2);
console.log(JSON.stringify({ extension: withExt, afos_port: afosPort, afos_first: afosFirst, afos_after_click: afosNext,
  non_afos: otherFirst }));
await ctx.close(); site.close(); afos.close(); other.close();
if (ext) rmSync(ext, { recursive: true, force: true });
