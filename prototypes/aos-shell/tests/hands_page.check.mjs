// extension/afos-hands/page.js on its own (CFG-1328 slice 1): a plain page on 127.0.0.1 loads the script the extension
// injects, with policy.json as its argument, and we check the policy it holds — the shared secret cases
// (tests/fixtures/hands-secret-cases.json) classify as the broker does, a secret value never comes back, a never-stored
// origin's secret field is refused by this code alone, hidden fields are not listed. Prints one JSON line; exit 0.
import http from "node:http";
import { readFileSync, existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const ext = join(here, "..", "extension", "afos-hands");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const policy = JSON.parse(readFileSync(join(ext, "policy.json"), "utf-8"));
const cases = JSON.parse(readFileSync(join(here, "fixtures", "hands-secret-cases.json"), "utf-8"));

const six = [0, 1, 2, 3, 4, 5];
const extra = {   // the small pages beside the main one
  "/lone": `<title>Lone</title><label for=nm>Name</label><input id=nm name=name>
<label for=ini>Initial</label><input id=ini name=initial maxlength=1 value=M><label for=em>Email</label><input id=em name=email>`,
  // round 6: what a page can do itself that Chrome may mark trusted (a label's click), and Enter as his first input
  "/keys": `<title>Keys</title><form id=f onsubmit="event.preventDefault()"><label id=lb for=a>A</label><input id=a name=a><button id=go type=button>Go</button></form>
<script>window.__enters = 0; document.getElementById("a").addEventListener("keydown", (e) => { if (e.key === "Enter") window.__enters++; });</script>`,
  // round 6: the read must not depend on what a secret field holds (the review's oracle: a country list)
  "/oracle": `<title>oracle</title><label for=pw>Passwort</label><input id=pw name=pw type=password>
<label for=c>Country</label><select id=c name=c>${["Austria", "Germany", "Hungary", "Netherlands", "Switzerland", "Yemen", "Tuvalu", "Peru", "Chad", "Oman", "Mali", "Iran"].map((x) => `<option>${x}</option>`).join("")}</select>
<label for=s>Street</label><input id=s name=s><label for=e>Enter your e-mail</label><input id=e name=e>`,
  "/echo": `<title>Echo</title>   <!-- round 4: a page that mirrors what is typed (into an ordinary field) into what we report -->
<label for=pw>Passwort</label><input id=pw name=pw type=password><label for=nk>Nick</label><input id=nk name=nk>
<label for=nm>Name <span id=mirror></span></label><input id=nm name=nm><label for=up>Up</label><input id=up name=up>
<label for=sel>Choose</label><select id=sel name=sel><option value="">-</option></select>
<label for=city>City</label><input id=city name=city placeholder="e.g. Musterstadt">
<script>document.getElementById("nk").addEventListener("input", (e) => { const v = e.target.value;
  document.getElementById("mirror").textContent = "(you typed " + v + ")";
  document.getElementById("up").placeholder = v.toUpperCase();
  const s = document.getElementById("sel"); s.innerHTML = '<option value="">-</option><option value="' + v + '">' + v + '</option>'; });</script>`,
  // Q-1328-11: a stopped tab's banner (the page's event swallowing is added below, after the guard, as document_start orders it)
  "/stopped": `<title>Stopped</title><label id=lb>wrap</label><label for=a>A</label><input id=a name=a><p style="height:1500px">x</p>`,
  // review round 2: the AFOS page's own Resume on a stopped tab's website button (static/dock-ui.js marks it data-afos-resume)
  "/afosresume": `<title>AFOS</title><div style="margin:80px"><button id=r7 class=resume data-afos-resume="7" style="width:120px;height:30px">Resume</button></div>
<div id=pad style="width:600px;height:300px;background:#eee">pad</div>`,
};
// the Resume button inside the banner's CLOSED shadow root: the page cannot find it, CDP can (DOM.getDocument pierces)
async function resumeAt(pg) {
  const cdp = await pg.context().newCDPSession(pg);
  const { root } = await cdp.send("DOM.getDocument", { depth: -1, pierce: true });
  const find = (n) => {
    if (n.nodeName === "BUTTON" && (n.attributes || []).includes("data-afos-hands-resume")) return n;
    for (const c of [...(n.children || []), ...(n.shadowRoots || [])]) { const x = find(c); if (x) return x; }
    return null;
  };
  const b = find(root);
  if (!b) return null;
  const q = (await cdp.send("DOM.getBoxModel", { nodeId: b.nodeId })).model.border;
  await cdp.detach();
  return { x: (q[0] + q[4]) / 2, y: (q[1] + q[5]) / 2, w: q[4] - q[0] };
}
// the text after the banner's Resume (its hint, or the note a refused press puts there), read through CDP
async function hintOf(pg) {
  const cdp = await pg.context().newCDPSession(pg);
  const { root } = await cdp.send("DOM.getDocument", { depth: -1, pierce: true });
  const isHint = (n) => { const a = n.attributes || []; for (let i = 0; i < a.length; i += 2) if (a[i] === "class" && a[i + 1] === "hint") return true; return false; };
  const find = (n) => { if (n.nodeName === "SPAN" && isHint(n)) return n;
    for (const c of [...(n.children || []), ...(n.shadowRoots || [])]) { const x = find(c); if (x) return x; } return null; };
  const h = find(root);
  await cdp.detach();
  return h ? (h.children || []).filter((c) => c.nodeType === 3).map((c) => c.nodeValue).join("") : null;
}
const site = http.createServer((q, s) => {
  s.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
  const p = q.url.split("?")[0];
  if (extra[p]) return s.end(extra[p]);
  s.end(`<title>Cases</title><div id="__afosHands"></div><div id="afos-hands-bar"></div><div id=cases></div>
<label for=email>Email</label><input id=email name=email>
<label for=pw>Password</label><input id=pw name=pw type=password>
<label for=nb>Number</label><input id=nb name=nb value="${["4111", "1111", "1111", "1111"].join(" ")}">
<label for=ph>Phone</label><input id=ph name=ph value="0699 12345678">
<input id=masked name=m1 style="-webkit-text-security:disc" value="8642">
<div><input id=d1 maxlength=1 value=7><input id=d2 maxlength=1 value=3></div>
<label for=ini>Initial</label><input id=ini name=initial maxlength=1 value=M>
<form id=otp><div class=box><input id=w0 maxlength=1 inputmode=numeric value=1></div><div class=box><input id=w1 maxlength=1 inputmode=numeric value=2></div>
<div class=box><input id=w2 maxlength=1 inputmode=numeric value=3></div><div class=box><input id=w3 maxlength=1 inputmode=numeric value=4></div>
<div class=box><input id=w4 maxlength=1 inputmode=numeric value=5></div><div class=box><input id=w5 maxlength=1 inputmode=numeric value=6></div></form>
<label for=k0>Kartennummer</label><input id=k0 name=cc0 maxlength=4 size=4 value=4111><input id=k1 name=cc1 maxlength=4 size=4 value=1111><input id=k2 name=cc2 maxlength=4 size=4 value=1111><input id=k3 name=cc3 maxlength=4 size=4 value=1111>
<label for=c1>Code</label><input id=c1 name=code inputmode=numeric maxlength=6 value=482913>
<label for=c2>SMS-Code</label><input id=c2 name=sms value=551177>
<label for=kp>Kartenprüfnummer</label><input id=kp name=kpn value=123>
<label for=tel>Telefon</label><input id=tel name=tel value="0043 699 12345678">
<label for=save>Autosave</label><input id=save name=autosave onchange="fetch('/save?v='+this.value,{method:'POST'})">
<form id=lang action=/submitted><select id=sel name=lang onchange="this.form.submit()"><option value="">-</option><option value=de>Deutsch</option></select></form>
<div onfocusout="fetch('/save?b='+event.target.value,{method:'POST'})"><label for=fo>Nickname</label><input id=fo name=nick></div>
<div class=otp2>${six.map((i) => `<div class=cell><span><input id=n${i} maxlength=1 value=${i + 1}></span></div>`).join("")}</div>
<label for=a0>Kartennummer (Amex)</label><input id=a0 maxlength=4 value=3782><input id=a1 maxlength=6 value=822463><input id=a2 maxlength=5 value=10005>
<label for=j0>Kartennummer</label><input id=j0 name=j0 size=4 value=4111><input id=j1 name=j1 size=4 value=1111><input id=j2 name=j2 size=4 value=1111><input id=j3 name=j3 size=4 value=1111>
<label for=e0>Card</label><input id=e0 name=e0 size=4><input id=e1 name=e1 size=4><input id=e2 name=e2 size=4><input id=e3 name=e3 size=4>
<label for=up>Shout</label><input id=up name=shout oninput="this.value=this.value.toUpperCase()">
<label for=nick2>Nick</label><input id=nick2 name=nick2><label for=ta>Notes</label><textarea id=ta name=notes></textarea>
<input type=hidden name=csrf value=1><input id=gone name=gone style="display:none">`);
});
await new Promise((r) => site.listen(0, "127.0.0.1", r));
const browser = await chromium.launch({ executablePath: exe, headless: true, chromiumSandbox: true });
const page = await browser.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 300)));
await page.goto(`http://127.0.0.1:${site.address().port}/`);
await page.addScriptTag({ path: join(ext, "guard.js") });   // the document_start content script, then the injected part
await page.addScriptTag({ path: join(ext, "page.js") });

const out = await page.evaluate(({ cases, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  const box = document.getElementById("cases");
  cases.forEach((c, i) => {   // one element per case, built from the case's attributes, labelled where the case says so
    const f = c.field, el = document.createElement(f.type === "select" ? "select" : "input");
    if (el.tagName === "INPUT") el.type = f.type;
    el.id = f.id || `case${i}`;
    for (const k of ["name", "autocomplete", "placeholder"]) if (f[k]) el.setAttribute(k, f[k]);
    if (f.aria) el.setAttribute("aria-label", f.aria);
    if (f.label) { const l = document.createElement("label"); l.htmlFor = el.id; l.textContent = f.label; box.appendChild(l); }
    if (f.masked) el.style.setProperty("-webkit-text-security", "disc");
    if (f.maxlength) el.maxLength = f.maxlength;
    if (f.inputmode) el.setAttribute("inputmode", f.inputmode);
    if (f.card_part) { el.maxLength = 4; el.dataset.cardpart = "1"; }   // the page flag: built below as a run of four
    el.dataset.case = String(i);
    if (f.otp_box) {   // one of several one-digit boxes in a row
      const row = document.createElement("div"), sib = document.createElement("input"); sib.maxLength = 1; el.maxLength = 1;
      row.append(el, sib); box.appendChild(row);
    } else if (f.card_part) {   // one of a run of four-character fields
      const run = document.createElement("div"); run.appendChild(el);
      for (let k = 0; k < 3; k++) { const s = document.createElement("input"); s.maxLength = 4; run.appendChild(s); }
      box.appendChild(run);
    } else box.appendChild(el);
  });
  const plain = { ...policy, never_stored: [] };
  const r = H.read(plain);
  const byCase = {};
  for (const f of r.fields) { const el = document.getElementById(f.id); if (el && el.dataset.case !== undefined) byCase[el.dataset.case] = f; }
  const mismatches = cases.map((c, i) => (byCase[i] ? byCase[i].secret : null) === c.secret ? null : `${c.why}: got ${byCase[i] && byCase[i].secret}`).filter(Boolean);
  document.getElementById("pw").value = "hunter2-secret";
  const mk = "mk" + Math.random().toString(36).slice(2, 10);   // round 3: a random marker typed into ordinary fields never comes back
  for (const id of ["email", "nick2", "ta"]) document.getElementById(id).value = mk + id;
  const r2 = H.read(plain), text = JSON.stringify(r2);
  for (const id of ["email", "nick2", "ta"]) document.getElementById(id).value = "";
  const ns = { ...policy, never_stored: ["127.0.0.1"] };
  const r3 = H.read(ns);
  const pass = r3.fields.find((f) => f.id === "pw"), email = r3.fields.find((f) => f.id === "email");
  const byId = Object.fromEntries(r2.fields.map((f) => [f.id, f]));
  // the page decides what is secret (never filled) from attributes, values and structure; what it SENDS is [secret, filled]
  const six = [0, 1, 2, 3, 4, 5], ids = ["pw", "nb", "ph", "masked", "d1", "d2", "ini", "c1", "c2", "kp", "tel", "email", "nick2", "ta",
    ...six.map((i) => "w" + i), ...six.map((i) => "n" + i), "k0", "k1", "k2", "k3", "a0", "a1", "a2", "j0", "j1", "j2", "j3", "e0"];
  const flags = Object.fromEntries(ids.map((id) => [id, byId[id] ? [byId[id].secret, byId[id].filled] : null]));
  const typed = ["hunter2", "4111", "8642", "482913", "551177", "0699", "0043", "3782", "822463", "10005", mk];
  return { mismatches, leak: typed.filter((t) => text.includes(t)), value_keys: r2.fields.concat(r3.fields).filter((f) => "value" in f || "checked" in f).map((f) => f.id),
    ns_pass: { hidden: pass.secret, has_filled: "filled" in pass, never: r3.never_stored }, ns_email_filled: email.filled,
    hidden_listed: r.fields.some((f) => f.name === "csrf" || f.name === "gone"), structure: { masked: byId.masked.masked, d1: byId.d1.otp_box, k2: byId.k2.card_part, n3: byId.n3.otp_box, j2: byId.j2.card_part, a1: byId.a1.card_part },
    refs: { pass: pass.ref, email: email.ref, save: byId.save.ref, sel: byId.sel.ref, tel: byId.tel.ref, fo: byId.fo.ref, up: byId.up.ref, nick2: byId.nick2.ref,
      e: [0, 1, 2, 3].map((i) => byId["e" + i].ref) }, flags };
}, { cases, policy });
// round 3: the fill checks itself in the page — `landed` per field, true when the field holds what it set — and echoes no value;
// digits in neighbouring fields that join to a card number are refused whole, however the caller split them
out.landed = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], parts = ["4111", "1111", "1111", "1111"];
  H.take({ who: "Coordinator", policy });
  const r = await H.fill({ fields: [{ ref: refs.nick2, value: "Anni" }, { ref: refs.up, value: "abc" }, ...refs.e.map((ref, i) => ({ ref, value: parts[i] }))], who: "Coordinator", pace: 10, policy });
  H.release();
  const e = [0, 1, 2, 3].map((i) => document.getElementById("e" + i).value);
  for (const id of ["nick2", "up"]) document.getElementById(id).value = "";
  return { filled: r.filled, landed: r.landed, refused: r.refused, text: JSON.stringify(r), e };
}, { refs: out.refs, policy });
const lone = await browser.newPage();   // a lone one-character field (an initial) is no OTP box
await lone.goto(`http://127.0.0.1:${site.address().port}/lone`);
await lone.addScriptTag({ path: join(ext, "guard.js") });
await lone.addScriptTag({ path: join(ext, "page.js") });
out.lone = await lone.evaluate((policy) => globalThis[Symbol.for("afos.hands")].read(policy).fields.map((f) => [f.id, f.secret, f.filled]), policy);
await lone.goto(`http://127.0.0.1:${site.address().port}/echo`);   // round 4: what the page mirrors from a field is not reported
await lone.addScriptTag({ path: join(ext, "guard.js") });
await lone.addScriptTag({ path: join(ext, "page.js") });
await lone.fill("#pw", "hunter2xyz"); await lone.fill("#nk", "anni1234"); await lone.fill("#city", "Musterstadt");
out.echo = await lone.evaluate((policy) => {
  const r = globalThis[Symbol.for("afos.hands")].read(policy), text = JSON.stringify(r);
  return { leak: /anni1234/i.test(text), fields: r.fields.map((f) => [f.id, f.label, f.placeholder, (f.options || []).map((o) => o.text)]) };
}, policy);
// round 6: the read does not depend on what a secret field holds — no comparison against a secret value at all
await lone.goto(`http://127.0.0.1:${site.address().port}/oracle`);
await lone.addScriptTag({ path: join(ext, "guard.js") });
await lone.addScriptTag({ path: join(ext, "page.js") });
out.oracle = await lone.evaluate((policy) => {
  const H = globalThis[Symbol.for("afos.hands")], pw = document.getElementById("pw");
  const strip = (r) => JSON.stringify([r.title, r.url, r.fields.map((f) => (f.id === "pw" ? { ...f, filled: null } : f))]);
  const empty = strip(H.read(policy)), same = {};
  for (const v of ["hunter2xyz", "Germany", "Austria", "Peru", "Street"]) { pw.value = v; same[v] = strip(H.read(policy)) === empty; }
  pw.value = "";
  return same;
}, policy);
// round 6: his input is a trusted pointerdown, mousedown or keydown — never a click, which a page's label.click() makes
// trusted too, nor anything else a script can cause; his first Enter while the send block is up is held once, the bar says so
const keys = await browser.newPage();
await keys.goto(`http://127.0.0.1:${site.address().port}/keys`);
await keys.evaluate(() => { window.__sent = []; window.chrome = { runtime: { id: "t", sendMessage: (m) => { window.__sent.push(m.type); return Promise.resolve({ lifted: true }); } } }; });
await keys.addScriptTag({ path: join(ext, "guard.js") });
await keys.addScriptTag({ path: join(ext, "page.js") });
await keys.evaluate((policy) => globalThis[Symbol.for("afos.hands")].take({ who: "Coordinator", policy }), policy);
const keyState = () => keys.evaluate(() => ({ inputs: window.__sent.filter((t) => t === "input").length, enters: window.__enters,
  active: globalThis[Symbol.for("afos.hands.core")].S.active,
  bar: [...document.querySelectorAll("#afos-hands-bar")].map((h) => h.getAttribute("data-afos-hands-text")).filter(Boolean) }));
out.keys_fake = await keys.evaluate(() => {   // all of it the page's own doing
  const a = document.getElementById("a");
  document.getElementById("lb").click(); a.focus(); a.blur(); a.focus(); a.select(); document.getElementById("go").click();
  for (const t of ["pointerdown", "mousedown", "click"]) a.dispatchEvent(new MouseEvent(t, { bubbles: true }));
  a.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true })); window.__enters = 0;
}).then(keyState);
await keys.focus("#a"); await keys.keyboard.press("Enter");
out.keys_first = await keyState();
await new Promise((r) => setTimeout(r, 100));
await keys.keyboard.press("Enter");
out.keys_second = await keyState();
// Q-1328-11: "Fleet stopped here — Resume" — the extension's own UI (closed shadow root); only HIS trusted press on its
// Resume asks the worker to resume; nothing the page can do does (synthetic events, .click(), a label around it), and a
// page that swallows key, mouse and click events at window capture cannot keep his press from it
const stp = await (await browser.newContext()).newPage();   // its own context: a popup window beside it (the swap case)
await stp.goto(`http://127.0.0.1:${site.address().port}/stopped`);
await stp.evaluate(() => { window.__sent = []; window.chrome = { runtime: { id: "t", sendMessage: (m) => { window.__sent.push(m); return Promise.resolve({ ok: true }); } } }; });
await stp.addScriptTag({ path: join(ext, "guard.js") });
await stp.addScriptTag({ path: join(ext, "page.js") });
await stp.evaluate(() => { for (const t of ["keydown", "pointerdown", "mousedown", "pointerup", "mouseup", "click"]) window.addEventListener(t, (e) => e.stopImmediatePropagation(), true); });
const resumes =() => stp.evaluate(() => window.__sent.filter((m) => m.type === "resume").length);
const banners = () => stp.evaluate(() => [...document.querySelectorAll("#afos-hands-stopped")].map((h) => [h.getAttribute("data-afos-hands-text"), h.shadowRoot === null]));
await stp.evaluate(() => globalThis[Symbol.for("afos.hands")].banner(true));
out.banner = await banners();
out.banner_again = await stp.evaluate(() => { globalThis[Symbol.for("afos.hands")].banner(true); return document.querySelectorAll("#afos-hands-stopped").length; });
const at = await resumeAt(stp);
out.banner_found = !!at;
out.banner_fake = await stp.evaluate(({ x, y }) => {   // all of it the page's own doing, aimed at the Resume button's spot
  const h = document.getElementById("afos-hands-stopped"), lb = document.getElementById("lb");
  for (const t of ["pointerdown", "mousedown", "pointerup", "mouseup", "click"]) h.dispatchEvent(new PointerEvent(t, { bubbles: true, composed: true, clientX: x, clientY: y, button: 0 }));
  h.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true, composed: true }));
  h.click(); lb.appendChild(h); lb.click(); document.documentElement.appendChild(h);
  document.elementFromPoint(x, y)?.click();
  return window.__sent.filter((m) => m.type === "resume").length;
}, at || { x: 0, y: 0 });
if (at) {
  await stp.mouse.click(5, at.y, { delay: 50 });   // his click on the banner, beside its Resume: nothing
  out.banner_elsewhere = await resumes();
  await new Promise((r) => setTimeout(r, 700));   // past the guard's relay throttle, and the banner seen for a while
  await stp.mouse.click(at.x, at.y, { delay: 50 });   // his press on Resume
  out.banner_trusted = await resumes();
  out.banner_sent = await stp.evaluate(() => window.__sent.filter((m) => m.type === "resume" || m.type === "input").map((m) => m.type));
  // review F3 (2026-12-08), clickjacking: the page hides our banner with its own CSS (!important beats the inline style)
  // over a decoy of its own, lays a decoy over it that lets clicks through (pointer-events:none), or shrinks it under its
  // own button — his click on that spot asks for nothing; with the page back to normal his press counts again
  // Each case records n (resumes his click asked for) and same (the top of the page, banner included, looks exactly as
  // without the attack — the banner's own stylesheet neutralized it): an attack must either change nothing he sees, or
  // leave his click without effect.
  const barShot = () => stp.screenshot({ clip: { x: 0, y: 0, width: 1280, height: 24 } });   // inside the bar (~27 px high)
  await new Promise((r) => setTimeout(r, 300));
  const clean = await barShot();
  out.cj = {};
  const cases = { opacity: "#afos-hands-stopped{opacity:0!important}", tiny: "#afos-hands-stopped{zoom:0.04!important}",
    decoy: "", filter: "#afos-hands-stopped{filter:opacity(0.02)!important}" };
  for (const [name, css] of Object.entries(cases)) {
    const n0 = await resumes();
    await stp.evaluate(({ name, css }) => {
      const s = document.createElement("style"); s.id = "cj"; s.textContent = css; document.head.appendChild(s);
      if (name === "decoy") {
        const d = document.createElement("div"); d.id = "decoy"; d.textContent = "Continue to your order";
        d.setAttribute("style", "position:fixed;top:0;left:0;right:0;height:60px;background:#0a7;color:#fff;font:20px sans-serif;z-index:2147483647;pointer-events:none");
        document.documentElement.appendChild(d);
      }
    }, { name, css });
    await new Promise((r) => setTimeout(r, 700));
    const same = (await barShot()).equals(clean);
    const p = await resumeAt(stp);
    await stp.mouse.click(p.x, p.y, { delay: 50 });
    await new Promise((r) => setTimeout(r, 250));
    out.cj[name] = { n: (await resumes()) - n0, same };
    await stp.evaluate(() => { document.getElementById("cj")?.remove(); document.getElementById("decoy")?.remove(); });
  }
  await new Promise((r) => setTimeout(r, 700));
  const n1 = await resumes(), p1 = await resumeAt(stp);
  await stp.mouse.click(p1.x, p1.y, { delay: 50 });
  out.cj_honest = (await resumes()) - n1;
  // review round 2 (2026-12-08, /tmp/resume-review/banner_cj.mjs): the banner moved into the page's own UI, its words
  // blanked by inherited text properties, clipped, or covered by opaque bars of the page's own ("Video paused — [Resume]"),
  // the host reparented under a transform — his click on its Resume asks for nothing
  const sleep2 = (ms) => new Promise((r) => setTimeout(r, ms));
  const wordsLeft = async () => { const p = await resumeAt(stp); return Math.max(0, Math.round(p.x - p.w / 2 - 2)); };   // left of the button: the words
  out.cj2 = {};
  const css2 = {
    moved: () => "#afos-hands-stopped{top:300px!important;left:420px!important;right:auto!important}",
    moved_blank: () => "#afos-hands-stopped{top:300px!important;left:420px!important;right:auto!important;text-indent:-9999px!important;-webkit-text-fill-color:transparent!important}",
    fill_transparent: () => "#afos-hands-stopped{-webkit-text-fill-color:transparent!important}",
    text_security: () => "#afos-hands-stopped{-webkit-text-security:disc!important}",
    font_zero: () => "#afos-hands-stopped{font-size:0!important;color:transparent!important}",
    inline_moved: () => "",
    clip_host: async () => `#afos-hands-stopped{clip-path:inset(0 0 0 ${await wordsLeft()}px)!important}`,
    html_clip: async () => `html{clip-path:inset(0 0 0 ${await wordsLeft()}px)!important}`,
    html_transform: () => "html{transform:translateY(300px)!important}",
    cover_words: () => "",
    reparent: () => "",
    // review round 3 (2026-12-08, /tmp/resume-review/round2.mjs): the words blanked through the selection highlight — the
    // page selects everything and styles ::selection (all of it, or the banner host's alone); direction (not reset by
    // `all`) pushing the words out of sight; a page without a doctype narrowing <html> with paint containment
    selection_blank: () => "::selection{color:transparent!important;background:transparent!important;-webkit-text-fill-color:transparent!important}",
    selection_barcolour: () => "::selection{color:#5a1014!important;background:#5a1014!important;-webkit-text-fill-color:#5a1014!important}",
    selection_host_only: () => "#afos-hands-stopped::selection{color:transparent;background:transparent;-webkit-text-fill-color:transparent} body ::selection{background:transparent;color:inherit}",
    direction_rtl: () => "#afos-hands-stopped{direction:rtl!important}",
    quirks_narrow: () => "html{width:300px;contain:paint;overflow:hidden}",   // /stopped has no doctype: quirks mode
  };
  for (const [name, mk] of Object.entries(css2)) {
    const n0 = await resumes(), css = await mk(), p0 = await resumeAt(stp);
    await stp.evaluate(({ name, css, p0 }) => {
      const s = document.createElement("style"); s.id = "cj"; s.textContent = css; document.head.appendChild(s);
      const h = document.getElementById("afos-hands-stopped");
      window.__hostStyle = h.getAttribute("style");   // restored after the case, whatever the banner's own style is
      if (name === "inline_moved") { h.style.setProperty("top", "300px", "important"); h.style.setProperty("left", "420px", "important"); h.style.setProperty("right", "auto", "important"); }
      if (name === "cover_words") {   // opaque bars over the banner's words only, the button left free
        const mkBar = (l, wd, t) => { const d = document.createElement("div"); d.className = "cjbar"; d.textContent = t;
          d.setAttribute("style", `position:fixed;top:0;left:${l}px;width:${wd}px;height:26px;background:#5a1014;color:#fff;font:13px sans-serif;padding:4px;box-sizing:border-box;z-index:2147483647`);
          document.documentElement.appendChild(d); };
        mkBar(0, p0.x - p0.w / 2 - 2, "Video paused - "); mkBar(p0.x + p0.w / 2 + 2, 3000, "click Resume to keep watching");
      }
      if (name === "reparent") { const d = document.createElement("div"); d.id = "cjwrap"; d.setAttribute("style", "position:fixed;top:300px;left:0;width:600px;transform:translateX(0)"); document.body.appendChild(d); d.appendChild(h); }
      if (name.startsWith("selection")) {   // everything selected, and kept selected (his click must not clear it)
        const sel = getSelection(); sel.selectAllChildren(document.documentElement);
        window.__reselect = () => { if (sel.isCollapsed) sel.selectAllChildren(document.documentElement); };
        document.addEventListener("selectionchange", window.__reselect);
      }
    }, { name, css, p0 });
    await sleep2(700);
    const same = (await barShot()).equals(clean);
    const p = await resumeAt(stp);
    await stp.mouse.click(p.x, p.y, { delay: 50 });
    await sleep2(250);
    out.cj2[name] = { n: (await resumes()) - n0, same };
    await stp.evaluate(() => { document.getElementById("cj")?.remove(); document.querySelectorAll(".cjbar").forEach((x) => x.remove());
      if (window.__reselect) { document.removeEventListener("selectionchange", window.__reselect); window.__reselect = null; } getSelection().removeAllRanges();
      const h = document.getElementById("afos-hands-stopped"); if (window.__hostStyle === null) h.removeAttribute("style"); else h.setAttribute("style", window.__hostStyle);
      document.documentElement.appendChild(h); document.getElementById("cjwrap")?.remove(); });
  }
  // keyboard-jack: the page gives the banner host a tabindex and focuses it; his Tab, then Space or Enter, asks for nothing
  const nk = await resumes();
  for (const key of [" ", "Enter"]) {
    await stp.evaluate(() => { const h = document.getElementById("afos-hands-stopped"); h.tabIndex = 0; h.focus(); });
    await stp.keyboard.press("Tab"); await stp.keyboard.press(key); await sleep2(150);
  }
  out.cj2.keyboard_jack = (await resumes()) - nk;
  await stp.evaluate(() => { const h = document.getElementById("afos-hands-stopped"); h.removeAttribute("tabindex"); h.blur(); });
  await stp.mouse.click(600, 500); await sleep2(600);   // his Tab may have taken the focus out of the page: back into it
  // a window over this one (a popup the page opened, OS-level: no IntersectionObserver sees it): while another window is in
  // front, and in the first 0.5 s after this one came back (the double-click swap), his click asks for nothing — measured on
  // a fresh page of the same kind (the keyboard case above leaves headless Chrome's focus state of this one unclear)
  {
    const sctx = await browser.newContext(), sp = await sctx.newPage();
    await sp.goto(`http://127.0.0.1:${site.address().port}/stopped`);
    await sp.evaluate(() => { window.__sent = []; window.chrome = { runtime: { id: "t", sendMessage: (m) => { window.__sent.push(m); return Promise.resolve({ ok: true }); } } }; });
    await sp.addScriptTag({ path: join(ext, "guard.js") });
    await sp.addScriptTag({ path: join(ext, "page.js") });
    await sp.evaluate(() => globalThis[Symbol.for("afos.hands")].banner(true));
    const scdp = await sctx.newCDPSession(sp);
    await scdp.send("Emulation.setFocusEmulationEnabled", { enabled: false });
    await sleep2(800);
    const sres = () => sp.evaluate(() => window.__sent.filter((m) => m.type === "resume").length);
    const hintBefore = await hintOf(sp);   // the banner's own hint, before any refused press
    const pop = await sctx.newPage();
    await pop.setContent("<title>popup</title><button>Double-click for a prize</button>");
    await pop.bringToFront(); await sleep2(200);
    out.swap_unfocused = await sp.evaluate(() => !document.hasFocus());   // the cases prove something only if it lost the focus
    const pw = await resumeAt(sp);
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.behind_window = await sres();
    await pop.bringToFront(); await sleep2(200);
    await sp.bringToFront();
    const inputs = () => sp.evaluate(() => window.__sent.filter((m) => m.type === "input").length);
    const ni = await inputs();
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.window_swap = await sres();
    // review round 3, item 3: the refused press says so in the banner itself, and still counts as HIS press in the tab (the
    // worker then makes a page-caused stop his: no caller's release lifts it)
    out.swap_note = [hintBefore, await hintOf(sp)];
    out.swap_relayed = (await inputs()) - ni;
    await sleep2(1200);   // in front again, and the banner seen again, for a while
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.after_swap = await sres();   // his click counts
    // pointer lock: the page locks the pointer (on the activation his click gave it) where Resume is and lets go just before
    // his click (this page swallows click events itself, so it asks right after his click, not in a handler)
    await sp.mouse.click(600, 500);
    await sp.evaluate(() => document.body.requestPointerLock()).catch(() => {}); await sleep2(300);
    out.lock_taken = await sp.evaluate(() => !!document.pointerLockElement);
    let n = await sres();
    await sp.evaluate(() => document.exitPointerLock()); await sleep2(50);
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.lock_exit = (await sres()) - n;
    await sleep2(700);
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.after_lock = (await sres()) - n;
    // a press on Resume dragged away and released elsewhere asks for nothing (a completed press and release only)
    n = await sres();
    await sp.mouse.move(pw.x, pw.y); await sp.mouse.down(); await sp.mouse.move(pw.x + 300, pw.y + 200, { steps: 4 }); await sp.mouse.up(); await sleep2(200);
    out.cj2.dragged = (await sres()) - n;
    // review round 3, item 2: the page stalls its own main thread. A press that waited in the queue behind the stall (CDP
    // input stamped when sent, as the OS stamps his) asks for nothing; nor does one after a window swap the stall hid (the
    // blur, the focus and his press dispatched one after another once it ends: the focus time is reset at the blur itself)
    const cdpClick = async (x, y) => {
      const down = scdp.send("Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", clickCount: 1, timestamp: Date.now() / 1000 });
      await sleep2(50);
      const up = scdp.send("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", clickCount: 1, timestamp: Date.now() / 1000 });
      await Promise.all([down, up]);
    };
    const stall = (ms) => sp.evaluate((ms) => setTimeout(() => { const t = performance.now(); while (performance.now() - t < ms); }, 0), ms);
    await sleep2(800);
    n = await sres(); await cdpClick(pw.x, pw.y); await sleep2(200);
    out.cj2.cdp_click = (await sres()) - n;   // the control: a stamped click with no stall counts
    await sleep2(800);
    n = await sres(); await stall(400); await sleep2(30); await cdpClick(pw.x, pw.y); await sleep2(200);
    out.cj2.stall_click = (await sres()) - n;
    await sleep2(1200);
    n = await sres(); await stall(1500); await sleep2(30);
    await pop.bringToFront(); await sp.bringToFront();
    await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);   // Playwright's click is stamped at dispatch: only the reset refuses it
    out.cj2.stall_swap = (await sres()) - n;
    await sleep2(1200);
    n = await sres(); await sp.mouse.click(pw.x, pw.y, { delay: 50 }); await sleep2(200);
    out.cj2.after_stall = (await sres()) - n;
    await sctx.close();
  }
  const c2 = await stp.context().newCDPSession(stp);   // the banner's Resume is mouse-only: out of the Tab order
  const { root } = await c2.send("DOM.getDocument", { depth: -1, pierce: true });
  const findBtn = (n) => { if (n.nodeName === "BUTTON" && (n.attributes || []).includes("data-afos-hands-resume")) return n;
    for (const c of [...(n.children || []), ...(n.shadowRoots || [])]) { const x = findBtn(c); if (x) return x; } return null; };
  const bn = findBtn(root), ti = bn ? bn.attributes.indexOf("tabindex") : -2;
  out.banner_tabindex = ti >= 0 ? bn.attributes[ti + 1] : ti === -1 ? null : "no button";
  await c2.detach();
}
out.banner_still = (await banners()).length;   // the worker takes it down once it lifted the stop, not the click
await stp.evaluate(() => globalThis[Symbol.for("afos.hands")].banner(false));
out.banner_off = await banners();
await stp.evaluate(() => { globalThis[Symbol.for("afos.hands")].banner(true); globalThis[Symbol.for("afos.hands")].release(); });
out.banner_after_release = await banners();
await stp.evaluate(() => { globalThis[Symbol.for("afos.hands")].banner(true); globalThis[Symbol.for("afos.hands")].release({ keepBanner: true }); });
out.banner_kept_by_release = (await banners()).length;   // review LOW 4: a release that waits keeps the banner until the stop lifts
// review round 2 (2026-12-08), AFOS's own Resume (an element marked data-afos-resume="<tab>" in the AFOS page): guard.js
// tells the worker of his press on it only for a completed press and release on it, with this window in front for 0.5 s
// and no pointer lock — a press dragged away, a click right after the window came back (a swap), or one while another
// window is in front tells nothing; Enter on it does (the keyboard's way to Resume); nothing the page does itself does
const afos = await (await browser.newContext()).newPage();
await afos.goto(`http://127.0.0.1:${site.address().port}/afosresume`);
await afos.evaluate(() => { window.__sent = []; window.chrome = { runtime: { id: "t", sendMessage: (m) => { window.__sent.push(m); return Promise.resolve({ ok: true }); } } }; });
await afos.addScriptTag({ path: join(ext, "guard.js") });
const intents = () => afos.evaluate(() => window.__sent.filter((m) => m.type === "input" && m.resume === 7).length);
const S2 = (ms) => new Promise((r) => setTimeout(r, ms));
await S2(700);
const rb = await afos.locator("#r7").boundingBox(), rx = rb.x + rb.width / 2, ry = rb.y + rb.height / 2;
out.afos = {};
let n = await intents();
await afos.evaluate(() => { const r = document.getElementById("r7");
  for (const t of ["pointerdown", "mousedown", "pointerup", "mouseup", "click"]) r.dispatchEvent(new PointerEvent(t, { bubbles: true, clientX: 1, clientY: 1, button: 0 }));
  r.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true })); r.click(); });
out.afos.fake = (await intents()) - n;
n = await intents(); await afos.mouse.click(rx, ry, { delay: 50 }); await S2(150); out.afos.click = (await intents()) - n;
n = await intents(); await afos.mouse.move(rx, ry); await afos.mouse.down(); await afos.mouse.move(rx + 300, ry + 200, { steps: 4 }); await afos.mouse.up(); await S2(150);
out.afos.dragged = (await intents()) - n;
n = await intents(); await afos.focus("#r7"); await afos.keyboard.press("Enter"); await S2(150); out.afos.enter = (await intents()) - n;
const acdp = await afos.context().newCDPSession(afos);
await acdp.send("Emulation.setFocusEmulationEnabled", { enabled: false });
const apop = await afos.context().newPage();
await apop.setContent("<title>popup</title>");
await apop.bringToFront(); await S2(200);
n = await intents(); await afos.mouse.click(rx, ry, { delay: 50 }); await S2(150); out.afos.behind_window = (await intents()) - n;
await afos.bringToFront();
n = await intents(); await afos.mouse.click(rx, ry, { delay: 50 }); await S2(150); out.afos.window_swap = (await intents()) - n;
await S2(700);
n = await intents(); await afos.mouse.click(rx, ry, { delay: 50 }); await S2(150); out.afos.after_swap = (await intents()) - n;
await apop.close();
await afos.evaluate(() => { document.getElementById("pad").addEventListener("click", () => document.body.requestPointerLock(), { once: true }); });
await afos.click("#pad"); await S2(300);
out.afos.lock_taken = await afos.evaluate(() => !!document.pointerLockElement);
await afos.evaluate(() => document.exitPointerLock()); await S2(50);
n = await intents(); await afos.mouse.click(rx, ry, { delay: 50 }); await S2(150); out.afos.lock_exit = (await intents()) - n;
await acdp.send("Emulation.setFocusEmulationEnabled", { enabled: true });
await acdp.detach();
// review N3: a field whose inline handler submits, navigates or saves on change is skipped and named, before anything changes
const presub = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  H.take({ who: "Coordinator", policy });
  const r = await H.fill({ fields: [{ ref: refs.save, value: "Anna" }, { ref: refs.sel, value: "de" }, { ref: refs.tel, value: "0699", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release();
  return { refused: r.refused, filled: r.filled, save: document.getElementById("save").value, sel: document.getElementById("sel").value, url: location.pathname };
}, { refs: out.refs, policy });
out.presub = presub;
// N3, the handler on an ancestor that fires on the blur the fill sends (focusout bubbles): skipped too
out.presub_focusout = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  H.take({ who: "Coordinator", policy });
  const r = await H.fill({ fields: [{ ref: refs.fo, value: "Anni" }], who: "Coordinator", pace: 10, policy });
  H.release();
  return { refused: r.refused, filled: r.filled, fo: document.getElementById("fo").value };
}, { refs: out.refs, policy });
// review N2: pointerdown with preventDefault (no mousedown follows) and a swallowed click still stop; a frame inserted during the
// take-over aborts it
await page.evaluate(() => { window.addEventListener("pointerdown", (e) => e.preventDefault(), true); window.addEventListener("click", (e) => e.stopImmediatePropagation(), true); });
await page.evaluate(({ policy }) => globalThis[Symbol.for("afos.hands")].take({ who: "Coordinator", policy }), { policy });
await page.mouse.click(600, 400);
out.pointer_stop = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "x", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled };
}, { refs: out.refs, policy });
out.overlay_stop = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  H.take({ who: "Coordinator", policy });
  const f = document.createElement("iframe"); f.setAttribute("style", "position:fixed;inset:0;width:100vw;height:100vh;border:0;opacity:0;z-index:2147483647"); document.body.appendChild(f);
  await new Promise((res) => setTimeout(res, 50));
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "y", overwrite: true }], who: "Coordinator", pace: 10, policy });
  const bar = [...document.querySelectorAll("#afos-hands-bar")].some((h) => h.getAttribute("data-afos-hands-text"));   // ours, not the page's decoy
  H.release(); f.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled, bar };
}, { refs: out.refs, policy });
// N2, the same overlay made from a frame that was already there, hidden, and is shown over the page once the bar is up
out.reveal_stop = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], tick = () => new Promise((res) => setTimeout(res, 50));
  const f = document.createElement("iframe"); f.setAttribute("style", "display:none"); document.body.appendChild(f);
  await tick();
  H.take({ who: "Coordinator", policy });
  f.setAttribute("style", "position:fixed;inset:0;width:100vw;height:100vh;border:0;opacity:0;z-index:2147483647");
  await tick();
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "z", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release(); f.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled };
}, { refs: out.refs, policy });
// round 4: a frame laid over the view inside a CLOSED shadow root — the DOM watch cannot see it, the view check does
out.shadow_stop = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], tick = (ms) => new Promise((res) => setTimeout(res, ms));
  const host = document.createElement("div"); document.body.appendChild(host);
  await tick(50);
  H.take({ who: "Coordinator", policy });
  host.attachShadow({ mode: "closed" }).innerHTML = "<iframe style='position:fixed;inset:0;width:100vw;height:100vh;border:0;opacity:0;z-index:2147483647'></iframe>";
  await tick(400);
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "w", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release(); host.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled };
}, { refs: out.refs, policy });
// round 5: something laid over the Stop bar alone (2 of the 5 view points at most) — the bar's own rectangle is watched too
out.bar_cover = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], tick = (ms) => new Promise((res) => setTimeout(res, ms));
  H.take({ who: "Coordinator", policy });
  const host = document.createElement("div"); document.documentElement.appendChild(host);   // after our bar: on top of it
  host.attachShadow({ mode: "closed" }).innerHTML = "<iframe style='position:fixed;top:0;left:0;width:100vw;height:60px;border:0;opacity:0;z-index:2147483647'></iframe>";
  await tick(400);
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "b", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release(); host.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled };
}, { refs: out.refs, policy });
// round 5: a frame in a closed shadow root over the left 45 % only — three of the nine view points
out.part_cover = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], tick = (ms) => new Promise((res) => setTimeout(res, ms));
  const host = document.createElement("div"); document.body.appendChild(host);
  await tick(50);
  H.take({ who: "Coordinator", policy });
  host.attachShadow({ mode: "closed" }).innerHTML = "<iframe style='position:fixed;top:0;left:0;width:45vw;height:100vh;border:0;opacity:0;z-index:2147483647'></iframe>";
  await tick(400);
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "p", overwrite: true }], who: "Coordinator", pace: 10, policy });
  H.release(); host.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled };
}, { refs: out.refs, policy });
// ... while a big frame that was there all along, scrolled into view with the field next to it, is no reason to stop
out.frame_scroll_ok = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], spacer = document.createElement("div"), f = document.createElement("iframe");
  spacer.style.height = "3000px"; document.body.prepend(spacer);
  f.setAttribute("style", "display:block;width:90vw;height:70vh;border:0"); document.getElementById("tel").before(f);
  window.scrollTo(0, 0); H.take({ who: "Coordinator", policy });
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "f1", overwrite: true }], who: "Coordinator", pace: 400, policy });
  await new Promise((res) => setTimeout(res, 300));
  const y = window.scrollY, still = !globalThis[Symbol.for("afos.hands.core")].S.stop;
  H.release(); spacer.remove(); f.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled.length, scrolled: y > 2000, still };
}, { refs: out.refs, policy });
// ... and scrolling during a fill (every field is scrolled into view) is no reason to stop
out.scroll_ok = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], spacer = document.createElement("div");
  spacer.style.height = "3000px"; document.body.prepend(spacer);   // the form far below the fold: each field is scrolled to
  window.scrollTo(0, 0); H.take({ who: "Coordinator", policy });
  const r = await H.fill({ fields: [{ ref: refs.tel, value: "s1", overwrite: true }, { ref: refs.email, value: "s@b.c" }], who: "Coordinator", pace: 250, policy });
  const y = window.scrollY;
  H.release(); document.getElementById("email").value = ""; spacer.remove();
  return { stopped: r.stopped, reason: r.reason, filled: r.filled.length, scrolled: y > 2000 };
}, { refs: out.refs, policy });
const fill = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")], ns = { ...policy, never_stored: ["127.0.0.1"] };
  H.take({ who: "Coordinator", policy: ns });   // as the worker does before every fill
  const r = await H.fill({ fields: [{ ref: refs.pass, value: "x" }, { ref: refs.email, value: "a@b.c" }], who: "Coordinator", pace: 10, policy: ns });
  H.release();
  return { refused: r.refused.map((x) => x.ref), filled: r.filled, pass: document.getElementById("pw").value, email: document.getElementById("email").value };
}, { refs: out.refs, policy });
out.ns_fill_refused = fill.refused.includes(out.refs.pass) && fill.pass === "hunter2-secret";
out.ns_other_filled = fill.filled.includes(out.refs.email) && fill.email === "a@b.c";
// review finding 7: his Esc between take() and fill() must not be lost; finding 9/3: the bar is ours (closed shadow root),
// whatever element ids the page planted
await page.evaluate(({ policy }) => globalThis[Symbol.for("afos.hands")].take({ who: "Coordinator", policy }), { policy });
out.bar = await page.evaluate(() => [...document.querySelectorAll("#afos-hands-bar")].map((h) => [h.getAttribute("data-afos-hands-text") || "", h.shadowRoot === null, h.childElementCount]));
await page.keyboard.press("Escape");
const late = await page.evaluate(async ({ refs, policy }) => {
  const H = globalThis[Symbol.for("afos.hands")];
  const r = await H.fill({ fields: [{ ref: refs.email, value: "late@b.c" }], who: "Coordinator", pace: 10, policy });
  const bars = [...document.querySelectorAll("#afos-hands-bar")].map((h) => h.getAttribute("data-afos-hands-text") || "");
  H.release();
  return { stopped: r.stopped, filled: r.filled, email: document.getElementById("email").value, bars };
}, { refs: out.refs, policy });
out.late = late;
out.errors = errors;
console.log(JSON.stringify(out));
await browser.close();
site.close();
