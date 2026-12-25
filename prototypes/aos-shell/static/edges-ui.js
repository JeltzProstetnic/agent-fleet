"use strict";
// Auto-collapse panels on the desk (UN-133, CFG-1346) — the DOM half; static/edges.js is the timing and the edge menu,
// aos/edges.py the state (S.edges, {edge: widget}: one panel per edge). The DEV 2026-12-08, the easier variant: "a whole length of
// window border edge strip for a single hover panel"; the look agreed ~06:4x: a THIN strip in the accent along the whole
// edge of the desk, no title, no icon; pointing at it opens the widget after 300 ms as a panel sliding in over the content,
// styled like the person panel (the .drawer); it folds away 600 ms after the pointer leaves strip and panel unless pinned (the
// pin in its header); a click on the strip pins it open at once; Esc closes an unpinned one. The ⇥ in a widget's header puts
// it onto an edge (a taken edge says by whom) and, in a panel, back onto the desk. Loads before app.js and touches its
// globals (S, el, api, load, toast, area, titleOf, glyph, $) only when called.
const EDGE_CTL = {};   // edge → { key, ctl }: open and pinned survive the desk's redraws; a page reload starts closed
const onEdge = (k) => Edges.edgeOf(S?.edges, k);
const PIN_SVG = '<svg viewBox="0 0 24 24" width="13" height="13" aria-hidden="true"><path d="M9 3h6M10 3v6l-4 4h12l-4-4V3M12 13v8" ' +
  'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

function edgeCtl(edge, key) {   // the edge's controller while the same widget sits there
  const cur = EDGE_CTL[edge];
  if (cur && cur.key === key) return cur.ctl;
  cur?.ctl.stop();
  const ctl = Edges.controller((s) => edgeShow(edge, s));
  EDGE_CTL[edge] = { key, ctl };
  return ctl;
}
function edgeShow(edge, s, sync = true) {   // the state onto the drawn strip and panel (after every redraw too)
  const g = document.querySelector(`#edges .egroup[data-edge='${edge}']`);
  if (!g) return;
  g.classList.toggle("open", s.open); g.classList.toggle("pinned", s.pinned);
  g.querySelector(".epanel")?.classList.toggle("open", s.open);
  g.querySelector(".epanel")?.setAttribute("aria-hidden", String(!s.open));
  const pin = g.querySelector(".epin");
  if (pin) { pin.classList.toggle("on", s.pinned); pin.setAttribute("aria-pressed", String(s.pinned));
    pin.title = s.pinned ? "unpin: it folds away when the pointer leaves" : "pin: it stays open"; }
  if (sync && typeof dockSync === "function") dockSync();   // a docked browser under it steps aside (CFG-1328)
}

function renderEdges(off) {   // every edge holding a widget or a folded column: its strip and its panel; none on the phone
  const host = $("#edges");
  if (!host) return;
  const E = off ? {} : S.edges || {}, C = off || mosaicMode() ? {} : S.edgecols || {};   // the mosaic draws no Columns column (CFG-1580)
  const keyAt = (e) => E[e] || (C[e] ? (e === SIDE.EDGE ? "side:" : "col:") + C[e] : null);
  for (const e of Object.keys(EDGE_CTL)) if (keyAt(e) !== EDGE_CTL[e].key) { EDGE_CTL[e].ctl.stop(); delete EDGE_CTL[e]; }
  const rail = !E[SIDE.EDGE] && C[SIDE.EDGE] ? sideKeys(C[SIDE.EDGE]) : [];
  for (const k of Object.keys(SIDE_CTL)) if (!rail.includes(k)) { SIDE_CTL[k].stop(); delete SIDE_CTL[k]; }
  if (!rail.length) SIDE.seen = null;
  host.replaceChildren(...Edges.EDGES.filter(keyAt).map((e) => (E[e] ? edgeGroup(e, E[e])
    : e === SIDE.EDGE ? sideGroup(e, C[e]) : edgeColGroup(e, C[e]))));
  // every panel's state before anything measures the page (render() syncs the docked browser afterwards): an open panel
  // redrawn stays where it is instead of sliding in again
  for (const e of Object.keys(EDGE_CTL)) edgeShow(e, EDGE_CTL[e].ctl.state(), false);
  sideLay(false);
}

// ---------- CFG-1716 (UN-140): the folded left column as side buttons, one per widget ----------
// the owner 2026-12-23: "the left yellow area for collapsing panels i want to use for side buttons, not a single collapsible edge.
// the current leftmost columns widgets become separate side buttons that each collapse/uncollapse their respective side panel.
// when more than one is pinned, they share vertical space by 50:50 by default or the last persisted value for the pairing."
// The rail along the left edge holds one button per widget of the folded column (its title, written upwards); a click pins that
// widget's panel open beside the rail — the desk steps aside by the panel's width — and a second click collapses it. Pinned panels
// stack top to bottom in the column's order, sharing the height by the ratio stored for exactly that set (aos/edges.py
// __sideratios__), else equally; the divider between two is dragged to change it. Pointing at an unpinned button peeks its panel
// over the desk (the edge panels' 300/600 ms); a button dragged into the desk puts the column back (CFG-1580's gesture). Pins and
// ratios live in the desktop's learned layout, so a reload and another browser show the same. A toggle moves panels by their
// style alone: no widget is drawn again (CFG-1697).
// seen: the server's pins last applied; quiet: until when a state read may predate this page's own toggle; ratios: the ratios
// this page stored that the server's state does not carry yet; live: the shares while a divider is dragged
const SIDE = { EDGE: "left", RAIL: 34, W: 380, GAP: 12, IN: 6, DIV: 10, MIN: 80, QUIET_MS: 4000, seen: null, quiet: 0, ratios: {}, live: null };
const SIDE_CTL = {};   // widget → its controller (peek and pin), kept across the desk's redraws while it is on the rail
const sideRatios = () => ({ ...(S.sides?.ratios || {}), ...SIDE.ratios });
const sideKeys = (col) => (columnPlan()[col] || []).filter((k) => !isEmptyW(k));   // an empty widget holds nothing to open
const sidePinnedNow = (keys) => keys.filter((k) => SIDE_CTL[k]?.state().pinned);
function sideCtl(key) {
  if (!SIDE_CTL[key]) SIDE_CTL[key] = Edges.controller(() => sideLay());
  return SIDE_CTL[key];
}
function sideSet(ctl, want) {   // pinned open, or collapsed (not left peeking under the pointer)
  if (want && !ctl.state().pinned) ctl.click();
  else if (!want && ctl.state().pinned) { ctl.togglePin(); ctl.escape(); }
}
function sideGroup(edge, col) {
  const keys = sideKeys(col), srv = S.sides?.pins?.[edge] || [], seen = JSON.stringify(srv);
  // the server's pins: on load, or another browser's — not a state read before this page's own toggle reached the server
  if (seen !== SIDE.seen && Date.now() >= SIDE.quiet) { SIDE.seen = seen; for (const k of keys) sideSet(sideCtl(k), srv.includes(k)); }
  for (const [k, v] of Object.entries(SIDE.ratios)) if (JSON.stringify(S.sides?.ratios?.[k]) === JSON.stringify(v)) delete SIDE.ratios[k];
  const buttons = keys.map((k) => el("button", { class: "sbtn", "data-w": k, "aria-pressed": "false", text: titleOf(k),
    title: `${titleOf(k)}: click to open or collapse its panel, point to peek, drag into the desk to put the column back`,
    onmouseenter: () => sideCtl(k).enter(), onmouseleave: () => sideCtl(k).leave(),
    onmousedown: (e) => sideButtonPress(e, edge, col, k),
    onclick: (e) => { if (e.detail === 0) sideToggle(edge, col, k); } }));   // the keyboard's Enter or Space; the mouse goes through the press
  const panels = keys.map((k) => {
    const a = area(k);
    a.querySelector(":scope > h2")?.append(el("button", { class: "mini epin", "aria-pressed": "false", title: "collapse this panel",
      onclick: (e) => { e.stopPropagation(); sideToggle(edge, col, k); } }, glyph(PIN_SVG)));
    return el("aside", { class: "drawer epanel spanel " + edge, "data-w": k, "aria-hidden": "true",
      onmouseenter: () => sideCtl(k).enter(), onmouseleave: () => sideCtl(k).leave() }, a);
  });
  return el("div", { class: "egroup eside", "data-edge": edge, "data-col": col },
    el("div", { class: "srail " + edge, "data-col": col, role: "toolbar", "aria-label": `${colNames(col)}: side buttons` }, ...buttons),
    el("div", { class: "sstack" }), ...panels);
}
function sideToggle(edge, col, key) {   // one panel pinned or collapsed; the others stay as they are; stored, nothing redrawn
  const ctl = sideCtl(key);
  sideSet(ctl, !ctl.state().pinned);
  const pins = sidePinnedNow(sideKeys(col));
  SIDE.seen = JSON.stringify(pins);
  SIDE.quiet = Date.now() + SIDE.QUIET_MS;
  api("/api/edges", { op: "pins", edge, keys: pins }).then((r) => { if (!r.ok) toast(r.error || "That panel could not stay pinned"); });
}
function sideButtonPress(e, edge, col, key) {   // a click toggles; a drag inward past Edges.PULL_PX unfolds the column (CFG-1580)
  if (e.button !== 0) return;
  e.preventDefault();
  const b = e.currentTarget, x0 = e.clientX, y0 = e.clientY, gest = (ev) => Edges.stripGesture(edge, ev.clientX - x0, ev.clientY - y0);
  const move = (ev) => { b.classList.toggle("pulling", gest(ev) === "restore"); };
  const up = (ev) => {
    removeEventListener("mousemove", move); removeEventListener("mouseup", up);
    b.classList.remove("pulling");
    const g = gest(ev);
    if (g === "click") sideToggle(edge, col, key); else if (g === "restore") edgeUnfold(edge, col);
  };
  addEventListener("mousemove", move); addEventListener("mouseup", up);
}
function sideLay(sync = true) {   // the controllers' state onto the rail, the panels, the dividers and the desk's left padding
  const g = document.querySelector("#edges .egroup.eside"), desk = $("#desk");
  const was = desk.style.paddingLeft;
  if (!g) {
    desk.style.paddingLeft = "";
  } else {
    const keys = [...g.querySelectorAll(".srail .sbtn")].map((b) => b.dataset.w), pinned = sidePinnedNow(keys);
    const H = Math.max(0, $("#edges").clientHeight - 16), free = H - SIDE.DIV * Math.max(0, pinned.length - 1);
    const shares = SIDE.live && SIDE.live.keys.join("|") === pinned.join("|") ? SIDE.live.shares : Edges.sideShares(pinned, sideRatios());
    const rects = Edges.stackRects(shares, H, SIDE.DIV), x = SIDE.RAIL + SIDE.IN, peekX = pinned.length ? x + SIDE.W + SIDE.GAP : x;
    for (const b of g.querySelectorAll(".srail .sbtn")) {
      const s = SIDE_CTL[b.dataset.w]?.state() || Edges.idle();
      b.setAttribute("aria-pressed", String(s.pinned)); b.classList.toggle("on", s.pinned); b.classList.toggle("peek", s.open && !s.pinned);
    }
    for (const p of g.querySelectorAll(":scope > .spanel")) {
      const s = SIDE_CTL[p.dataset.w]?.state() || Edges.idle(), i = pinned.indexOf(p.dataset.w), r = rects[i];
      p.classList.toggle("open", s.open); p.classList.toggle("pinned", s.pinned); p.setAttribute("aria-hidden", String(!s.open));
      Object.assign(p.style, { left: `${s.pinned ? x : s.open ? peekX : x}px`, top: `${8 + (r ? r.top : 0)}px`, height: `${r ? r.h : H}px`, bottom: "auto", width: `${SIDE.W}px` });
      const pin = p.querySelector(".area > h2 .epin");
      if (pin) { pin.classList.toggle("on", s.pinned); pin.setAttribute("aria-pressed", String(s.pinned));
        pin.title = s.pinned ? "collapse this panel" : "pin this panel open"; }
    }
    const stack = g.querySelector(":scope > .sstack");
    stack.replaceChildren(...pinned.slice(0, -1).map((_, i) => el("div", { class: "sdiv", "data-i": String(i), title: "drag to share the height differently",
      style: { left: `${x}px`, width: `${SIDE.W}px`, top: `${8 + rects[i].top + rects[i].h}px`, height: `${SIDE.DIV}px` },
      onmousedown: (e) => sideDrag(e, i, pinned, free) })));
    desk.style.paddingLeft = `${pinned.length ? x + SIDE.W + SIDE.GAP : SIDE.RAIL + SIDE.GAP}px`;
  }
  if (!sync) return;
  if (desk.style.paddingLeft !== was) requestAnimationFrame(() => { fitFamilies(); fitTeam(); if (ctrlHeld()) ctrlShow(); dockFit(); dockSync(); });
  else if (typeof dockSync === "function") dockSync();   // a docked browser under a peeking panel steps aside (CFG-1328)
}
function sideDrag(e, i, keys, free) {   // the divider between panel i and i+1: those two trade height; let go → that set's ratio stored
  if (e.button !== 0) return;
  e.preventDefault();
  const y0 = e.clientY, s0 = Edges.sideShares(keys, sideRatios());
  SIDE.live = { keys, shares: s0 };
  const move = (ev) => { SIDE.live = { keys, shares: Edges.dragShares(s0, i, ev.clientY - y0, free, SIDE.MIN) }; sideLay(false); };
  const up = () => {
    removeEventListener("mousemove", move); removeEventListener("mouseup", up);
    const shares = SIDE.live.shares, st = Edges.sideStore(keys, shares);
    SIDE.live = null;
    SIDE.ratios[st.key] = st.shares;   // this page's until the server's state carries it (a poll read before the post would undo it)
    sideLay(false);
    api("/api/edges", { op: "ratio", keys, shares }).then((r) => { if (!r.ok) toast(r.error || "That height could not be kept"); });
  };
  addEventListener("mousemove", move); addEventListener("mouseup", up);
}
const pinBtn = (ctl) => el("button", { class: "mini epin", "aria-pressed": "false", title: "pin: it stays open",
  onclick: (e) => { e.stopPropagation(); ctl.togglePin(); } }, glyph(PIN_SVG));   // app.js's glyph: a constant, never user text
function edgeGroup(edge, key) {
  const ctl = edgeCtl(edge, key), a = area(key);
  a.querySelector(":scope > h2")?.append(pinBtn(ctl));
  return el("div", { class: "egroup", "data-edge": edge, "data-w": key, onmouseenter: () => ctl.enter(), onmouseleave: () => ctl.leave() },
    el("div", { class: "estrip " + edge, "aria-label": `${titleOf(key)}: point here to open, click to pin`, onclick: () => ctl.click() }),
    el("aside", { class: "drawer epanel " + edge, "data-w": key, "aria-hidden": "true" }, a));
}

// ---------- CFG-1580: a side column folded onto its edge ----------
// the owner 2026-12-18: "when a side adjacent row is resized below its minimum size it should become a mouse-over hover panel";
// Q-1580-RESTORE: "Drag the strip inward" — the strip dragged into the desk brings the column back at its minimum width. The
// panel holds the column's widgets top to bottom and behaves like a widget's panel: hover opens, a click on the strip pins.
const colNames = (col) => (columnPlan()[col] || []).map(titleOf).join(", ") || "This column";
function edgeColGroup(edge, col) {
  const ctl = edgeCtl(edge, "col:" + col), areas = (columnPlan()[col] || []).map((k) => (isEmptyW(k) ? emptyArea(k) : area(k)));
  areas[0]?.querySelector(":scope > h2")?.append(pinBtn(ctl));
  return el("div", { class: "egroup ecol", "data-edge": edge, "data-col": col, onmouseenter: () => ctl.enter(), onmouseleave: () => ctl.leave() },
    el("div", { class: "estrip " + edge, "data-col": col, onmousedown: (e) => stripPress(e, edge, col, ctl),
      "aria-label": `${colNames(col)}: point here to open, click to pin, drag into the desk to put the column back` }),
    el("aside", { class: "drawer epanel ecol " + edge, "data-col": col, "aria-hidden": "true" }, ...areas));
}
function stripPress(e, edge, col, ctl) {   // a click pins (as on every strip); a drag inward past Edges.PULL_PX unfolds the column
  if (e.button !== 0) return;
  e.preventDefault();
  const strip = e.currentTarget, x0 = e.clientX, y0 = e.clientY, gest = (ev) => Edges.stripGesture(edge, ev.clientX - x0, ev.clientY - y0);
  let moved = false;
  const move = (ev) => {
    const g = gest(ev), inward = edge === "left" ? ev.clientX - x0 : x0 - ev.clientX;
    if (!moved && g !== "click") { moved = true; if (!ctl.state().pinned) ctl.escape(); }   // a drag is no preview
    strip.style.width = moved ? `${Math.max(5, Math.min(MIN_W, inward))}px` : "";   // the strip follows: the column on its way back
    strip.classList.toggle("pulling", g === "restore");
  };
  const up = (ev) => {
    removeEventListener("mousemove", move); removeEventListener("mouseup", up);
    strip.style.width = ""; strip.classList.remove("pulling");
    const g = gest(ev);
    if (g === "click") ctl.click(); else if (g === "restore") edgeUnfold(edge, col);
  };
  addEventListener("mousemove", move); addEventListener("mouseup", up);
}
async function edgeFold(col, edge) {   // app.js's dragCols: the side column went below its minimum
  const names = colNames(col), r = await api("/api/edges", { op: "fold", col, edge });
  await load();
  toast(r.ok ? `${names} folded onto the ${edge} edge — point at the edge to open it, drag the edge into the desk to put it back`
    : r.error || "That column could not fold", 4000);
}
async function edgeUnfold(edge, col) {   // back at its minimum width; the columns on the desk give that width in proportion
  if (edge === SIDE.EDGE) $("#desk").style.paddingLeft = "";   // the side buttons' room goes with them (CFG-1716): measure without it
  const vis = colKeys().filter((c) => colEl(c) && !colEl(c).hidden), px = Object.fromEntries(vis.map((c) => [c, colEl(c).getBoundingClientRect().width]));
  const gap = parseFloat(getComputedStyle($("#desk")).columnGap) || 0;   // one more column: one more gap out of the same desk
  const r = await api("/api/edges", { op: "unfold", edge, widths: Edges.restoreWidths(px, col, MIN_W, gap) });
  await load();
  toast(r.ok ? `${colNames(col)} back on the desk` : r.error || "That did not work");
}

// ---------- drop targets while a widget or a tab is dragged (CFG-1373, UN-138) ----------
// the DEV 2026-12-08: "also drop targets on the hover panels should appear so widgets and tabs can be put into these" — along
// every edge of the desk a band in the accent with its name; let go there and the widget (a tab: as a pane) is that edge's
// panel. One panel per edge, as the ⇥ menu says: a taken edge is dimmed and says by whom, and takes nothing.
// → [{ edge, ok, rect }] for dnd-ui.js's hit test; on false: the bands go
function edgeTargets(on, key) {
  const host = $("#edges");
  host?.querySelectorAll(":scope > .edrop").forEach((n) => n.remove());
  if (!on || !host) return [];
  const E = S.edges || {}, C = S.edgecols || {};
  return Edges.EDGES.map((edge) => {
    const by = E[edge] || null, here = by != null && by === key, ok = !by && !C[edge];   // a folded column holds its edge too (CFG-1580)
    const t = el("div", { class: "edrop " + edge + (ok ? "" : " taken"), "data-edge": edge },
      el("span", { text: Edges.NAMES[edge] + (here ? " — it is here" : by ? ` — ${titleOf(by)} is there` : C[edge] ? " — a column is there" : "") }));
    host.append(t);
    const r = t.getBoundingClientRect();
    return { edge, ok, rect: { x: r.x, y: r.y, w: r.width, h: r.height } };
  });
}

// ---------- the ⇥ in a widget's header: onto an edge, another edge, or back onto the desk ----------
function edgeTool(key) {
  return el("button", { class: "mini eto", text: "⇥", onclick: (e) => { e.stopPropagation(); edgeMenu(e.currentTarget, key); },
    title: onEdge(key) ? "another edge, or back onto the desk" : "onto an edge: a panel that folds away and opens when you point at the edge" });
}
function edgeMenu(anchor, key) {
  const m = $("#edgemenu");
  if (!m.hidden && m._for === key) { m.hidden = true; return; }   // a second click on the ⇥ closes it
  m._for = key;
  const on = onEdge(key), name = titleOf(key);
  const rows = Edges.choices(S.edges, key, titleOf, S.edgecols).map((c) => el("button", { class: "dm", "data-edge": c.edge, disabled: !c.ok, text: c.label,
    title: c.here ? `${name} is on this edge` : c.by ? `one panel per edge: ${titleOf(c.by)} is on this one` : `${name} folds onto the ${c.edge} edge`,
    onclick: () => edgePut(key, c.edge) }));
  m.replaceChildren(el("div", { class: "dm-hd", text: on ? `${name} — on the ${on} edge` : `${name} onto an edge` }),
    on ? el("button", { class: "dm back", text: "Back onto the desk", title: "where it was", onclick: () => edgeBack(key) }) : null, ...rows);
  m.hidden = false;
  const r = anchor.getBoundingClientRect(), w = m.offsetWidth, h = m.offsetHeight;
  m.style.left = `${Math.max(8, Math.min(r.right - w, innerWidth - w - 8))}px`;
  m.style.top = `${r.bottom + 6 + h <= innerHeight - 56 ? r.bottom + 6 : Math.max(8, r.top - h - 6)}px`;
  if (typeof dockSync === "function") dockSync();
}
async function edgePut(key, edge) {
  $("#edgemenu").hidden = true;
  const r = await api("/api/edges", { op: "put", key, edge });
  await load();
  toast(r.ok ? `${titleOf(key)} is a panel on the ${edge} edge now — point at the edge to open it, click the edge to pin it`
    : r.error || `${titleOf(key)} could not go onto the ${edge} edge`, 4000);
}
async function edgeBack(key) {
  $("#edgemenu").hidden = true;
  const r = await api("/api/edges", { op: "back", key });
  await load();
  toast(r.ok ? `${titleOf(key)} is back on the desk` : r.error || "That did not work");
}
document.addEventListener("click", (e) => {
  const m = document.getElementById("edgemenu");
  if (m && !m.hidden && !m.contains(e.target) && !e.target.closest?.(".eto")) m.hidden = true;
});
// ---------- CFG-1714: the bottom taskbar auto-hides like an edge panel, just vertically ----------
// the owner 2026-12-23: "the lower taskbar must autohide like the other autohide panel just vetiucally". At rest it is below
// the window and the desk takes its height; the pointer on the band at the window's bottom edge (#tb-reveal) brings it in
// after the panels' 300 ms, sliding over the desk (no widget moves); it stays while the pointer is on it, while keyboard focus
// is in it (that brings it in at once), while a press or a drag that began on it lasts, and while a menu it opened or a
// question box is open; it slides out the panels' 600 ms after all of them ended. Only the keyboard's focus holds it: the
// focus a click leaves on a button does not (else it stayed in after every click). Its state is html.tb-shown; style.css
// does the slide (none under reduced motion).
const TB_MENUS = "#startmenu, #deskmenu, #deskpick, #deskedit, #personamenu, #brainmenu, #taskbar .tb-overflow-pop, #askdup";
const TB = { over: new Set(), focus: false, ptr: false, press: false, drag: false, ctl: null };
function tbHold() {   // the pointer, the focus, a press or drag and the open menus → the controller
  const ctl = TB.ctl, s = ctl.state();
  const menu = s.open && [...document.querySelectorAll(TB_MENUS)].some((n) => !n.hidden);   // a menu keeps it, never brings it
  if (TB.focus) { if (!s.open) ctl.show(); }
  else if (TB.over.size || TB.press || TB.drag || menu) { if (!s.over) ctl.enter(); }
  else if (s.over) ctl.leave();   // once: a repeated leave would push the close back
}
(function tbAutoHide() {
  const bar = document.getElementById("taskbar"), band = document.getElementById("tb-reveal");
  if (!bar || !band) return;
  TB.ctl = Edges.controller((s) => {
    document.documentElement.classList.toggle("tb-shown", s.open);
    if (typeof dockSync === "function") dockSync();   // a docked window under it steps aside while it is in (CFG-1328)
  });
  for (const n of [bar, band]) {
    n.addEventListener("mouseenter", () => { TB.over.add(n); tbHold(); });
    n.addEventListener("mouseleave", () => { TB.over.delete(n); tbHold(); });
  }
  bar.addEventListener("pointerdown", () => { TB.ptr = TB.press = true; tbHold(); }, true);
  const release = () => { TB.ptr = false; if (TB.press) { TB.press = false; tbHold(); } };
  addEventListener("pointerup", release, true);
  addEventListener("pointercancel", release, true);   // also when a native drag takes over: dragstart holds it from there
  bar.addEventListener("dragstart", () => { TB.drag = true; tbHold(); });
  addEventListener("dragend", () => {   // no mouseleave fires during a native drag: where the pointer is, read again
    TB.drag = false;
    for (const n of [...TB.over]) if (!n.matches(":hover")) TB.over.delete(n);
    tbHold();
  }, true);
  bar.addEventListener("focusin", () => { TB.focus = !TB.ptr; tbHold(); });   // a click's focus is not the keyboard's
  bar.addEventListener("focusout", (e) => { TB.focus = TB.focus && bar.contains(e.relatedTarget); tbHold(); });
  bar.addEventListener("keydown", () => { if (!TB.focus) { TB.focus = true; tbHold(); } });   // the keyboard on a clicked button
  const watch = new MutationObserver(tbHold);
  watch.observe(document.body, { subtree: true, attributes: true, attributeFilter: ["hidden"] });   // a menu closed
  watch.observe(bar, { subtree: true, childList: true });   // the tray's ^ pop closes by being redrawn
})();

document.addEventListener("keydown", (e) => {   // Esc: the menu first; else every unpinned open panel folds away
  if (e.key !== "Escape") return;
  const m = document.getElementById("edgemenu");
  if (m && !m.hidden) { m.hidden = true; return; }
  for (const x of Object.values(EDGE_CTL)) x.ctl.escape();
  for (const c of Object.values(SIDE_CTL)) c.escape();   // a peeking side panel (CFG-1716); a pinned one stays
});
