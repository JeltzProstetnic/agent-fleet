"use strict";
// The top row at a glance (UN-121) — the DOM half; the words and colours are glance.js, the data the server's (GET
// /api/fleet-state "glance" on night-ui.js's 5 s poll, GET /api/deps). The DEV ~12:4x: "a permanently visible gpu vram usage bar
// below the performance menu item … like the account usage bar", "colored microdots showing the states of the
// infrastructure, no text only the colored dots with tooltip on hover", versions in Settings with "colored dots to make
// user aware when updates are needed", Home's dots "placeholders now".
// - Under Performance (CFG-1284): a thin bar, the whole card's VRAM in the CRI bands, a tick at the fleet's leased MiB.
// - Under Infrastructure (CFG-1285): one dot per probed machine plus AFD, in the panel's order.
// - Under Settings (CFG-1286): the worst dependency dot, when any row is not green; the rows are Settings › Versions.
// - Under Home (CFG-1287): hollow placeholder dots until Home Assistant is connected.
// Each sits absolutely inside its item's button, so the row never moves and a click on it opens the item's panel.
// Uses app.js's el, getJSON, PANEL and night-ui.js's FS — all there by the time the first poll runs.
let glanceSig = "";
function renderGlance() {   // night-ui.js's loadFS calls it on every poll; it redraws only what changed
  const g = FS?.glance || {}, sig = JSON.stringify(g);
  if (sig === glanceSig) return;
  glanceSig = sig;
  renderVram(g.vram); renderInfraDots(g.infra); renderDepsDot(g.deps); renderHomeDots();
}
function glanceSlot(p, kind) {   // the indicator's box under a top-row item, made once; the item keeps its own title first
  const b = document.querySelector(`#topnav button[data-p='${p}']`);
  if (!b) return {};
  if (b.dataset.baseTitle == null) b.dataset.baseTitle = b.title;
  let s = b.querySelector(".glance");
  if (!s) { s = el("span", { class: `glance ${kind}` }); b.append(s); }
  return { b, s };
}
const showSlot = (s, on) => { s.style.display = on ? "" : "none"; };   // style.display: the same way for every kind of node
function dotEl(colour, title) { return el("span", { class: `gd ${colour}`, title }); }

// CFG-1314 (the DEV 2026-12-05: "the vram usage line should have 3 parts, 1st is the 4090, second and third the z8"): one part
// per card in the server's order, equal widths, each its own fill, tick, band and hover; a card that cannot be read is a
// grey part ("off"), so the line keeps its shape. Hidden only when no card answers anywhere (vram null).
function renderVram(v) {   // CFG-1284: hidden without an NVIDIA card or when nvidia-smi fails
  const { b, s } = glanceSlot("performance", "vram");
  if (!s) return;
  const parts = Glance.vramParts(v);
  showSlot(s, parts.length > 0);
  const all = Glance.vramLineTitle(v);   // the line's own hover (between the parts): every card, in order
  b.title = Glance.itemTitle(b.dataset.baseTitle, [all]);
  s.title = all;
  [...s.querySelectorAll(":scope > :not(.vseg)")].forEach((n) => n.remove());   // a bar drawn before the parts existed
  while (s.querySelectorAll(".vseg").length < parts.length) s.append(el("span", { class: "vseg" }, el("i"), el("b")));
  [...s.querySelectorAll(".vseg")].slice(parts.length).forEach((n) => n.remove());
  parts.forEach((p, k) => {
    const g = s.querySelectorAll(".vseg")[k], on = p.up !== false;
    g.classList.toggle("off", !on);
    g.title = Glance.vramTitle(p);
    g.dataset.band = on ? Glance.vramBand(p.pct) : "";
    g.querySelector("i").style.width = on ? `${Math.max(0, Math.min(100, p.pct))}%` : "0%";
    const tick = g.querySelector("b");   // no tick while the fleet holds nothing (or AFD is not reachable): the hover says so
    tick.style.display = on && p.leased ? "" : "none";
    tick.style.left = `${Math.max(0, Math.min(100, p.lease_pct || 0))}%`;
  });
}
function renderInfraDots(list) {   // CFG-1285: nothing until the first probe answered
  const { b, s } = glanceSlot("infrastructure", "dots");
  if (!s) return;
  showSlot(s, !!list?.length);
  s.replaceChildren(...(list || []).map((d) => dotEl(Glance.DOT[d.state] || "grey", Glance.infraTitle(d))));
  b.title = Glance.itemTitle(b.dataset.baseTitle, (list || []).map(Glance.infraTitle));
}
function renderDepsDot(w) {   // CFG-1286: the worst row's colour, only when a row is not green
  const { b, s } = glanceSlot("settings", "dots");
  if (!s) return;
  showSlot(s, !!w);
  s.replaceChildren(...(w ? [dotEl(w.state, w.title)] : []));
  b.title = Glance.itemTitle(b.dataset.baseTitle, [w?.title]);
}
function renderHomeDots() {   // CFG-1287: placeholders, drawn once
  const { s } = glanceSlot("home", "dots placeholder");
  if (!s || s.firstChild) return;
  s.title = Glance.HOME_TITLE;
  s.append(...Array.from({ length: Glance.HOME_DOTS }, () => dotEl("hollow", Glance.HOME_TITLE)));
}

// ---------- Settings › Versions (CFG-1286 slice 1): a row per dependency, its dot, installed and latest ----------
function depsPanel() {   // the section comes back at once; its rows follow when the server has read them
  const sec = el("div", { class: "isec deps" }, el("h4", { text: "Versions" }), el("div", { class: "w", text: "Checking the versions …" }));
  fillDeps(sec, 0);
  return [sec];
}
async function fillDeps(sec, n) {
  const d = await getJSON("/api/deps", null);
  if (n && !sec.isConnected) return;   // the panel closed meanwhile
  if (!d?.rows) { if (n < 20) setTimeout(() => fillDeps(sec, n + 1), 3000); return; }
  const head = el("div", { class: "dep-cols" }, el("span"), el("span"), el("span", { class: "dep-v", text: "installed" }),
    el("span", { class: "dep-v", text: "latest" }), el("span"));
  sec.replaceChildren(el("h4", { text: "Versions" }), head, ...Glance.DEP_GROUPS.flatMap(([k, label]) => {
    const rows = d.rows.filter((r) => r.group === k);
    return rows.length ? [el("div", { class: "dep-group", text: label }), ...rows.map(depRow)] : [];
  }), el("div", { class: "w", text: "Hover a row: why its dot has that colour. Latest versions: the daily SessionStart check, else the registries once a day." }));
}
function depRow(r) {
  return el("div", { class: "dep-row", "data-id": r.id, "data-state": r.state, title: r.why },
    dotEl(Glance.depDot(r.state), r.why), el("b", { text: r.label }),
    el("span", { class: "dep-v", text: r.installed || "—" }), el("span", { class: "dep-v", text: r.latest || "—" }),
    el("span", { class: "dep-act" }));   // slice 2: the Update button goes here (the DEV Q-DEPS-DOTS; its procedure needs the DEV's calls first)
}
