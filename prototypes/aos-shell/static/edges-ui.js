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
  const keyAt = (e) => E[e] || (C[e] ? "col:" + C[e] : null);
  for (const e of Object.keys(EDGE_CTL)) if (keyAt(e) !== EDGE_CTL[e].key) { EDGE_CTL[e].ctl.stop(); delete EDGE_CTL[e]; }
  host.replaceChildren(...Edges.EDGES.filter(keyAt).map((e) => (E[e] ? edgeGroup(e, E[e]) : edgeColGroup(e, C[e]))));
  // every panel's state before anything measures the page (render() syncs the docked browser afterwards): an open panel
  // redrawn stays where it is instead of sliding in again
  for (const e of Object.keys(EDGE_CTL)) edgeShow(e, EDGE_CTL[e].ctl.state(), false);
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
// is in it (that brings it in at once) and while a menu it opened is open; it slides out the panels' 600 ms after all of
// them ended. Its state is html.tb-shown; style.css does the slide (none under reduced motion).
const TB_MENUS = "#startmenu, #deskmenu, #deskpick, #deskedit, #personamenu, #brainmenu, #taskbar .tb-overflow-pop";
const TB = { over: new Set(), focus: false, ctl: null };
function tbHold() {   // the pointer, the focus and the open menus → the controller
  const ctl = TB.ctl, s = ctl.state();
  const menu = s.open && [...document.querySelectorAll(TB_MENUS)].some((n) => !n.hidden);   // a menu keeps it, never brings it
  if (TB.focus) { if (!s.open) ctl.show(); }
  else if (TB.over.size || menu) { if (!s.over) ctl.enter(); }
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
  bar.addEventListener("focusin", () => { TB.focus = true; tbHold(); });
  bar.addEventListener("focusout", (e) => { TB.focus = bar.contains(e.relatedTarget); tbHold(); });
  new MutationObserver(tbHold).observe(document.body, { subtree: true, attributes: true, attributeFilter: ["hidden"] });   // a menu closed
})();

document.addEventListener("keydown", (e) => {   // Esc: the menu first; else every unpinned open panel folds away
  if (e.key !== "Escape") return;
  const m = document.getElementById("edgemenu");
  if (m && !m.hidden) { m.hidden = true; return; }
  for (const x of Object.values(EDGE_CTL)) x.ctl.escape();
});
