"use strict";
// The tiled mosaic on the desk (UN-084, CFG-1206) — the DOM half; static/mosaic.js is the geometry. Fixed mode: every
// widget kind starts with its ratio (People, Chat, Next 0.7; Projects, Documents 1.0; Empty 1.0), the chat (with the
// stage above it, as today) is the hero of the middle row and the others sit around it in today's order; under Ctrl a
// widget's corner reshapes it and the mosaic re-packs, dragged flat it leaves the mosaic as a hover panel on the nearest
// edge, and the Ctrl map shows the mosaic in miniature with a Columns | Mosaic switch for the current desktop; no cell
// grows beyond what its content needs (CFG-1221, the size cap below). Loads before app.js and touches its globals (S, el,
// api, load, toast, area, stageEl, startDrag, dragging, isEmptyW, …) only when called.
let MOSAIC_RO = null, MOSAIC_LAST = null;   // the ResizeObserver; the last pack, for the Ctrl map
const mosaicMode = () => !!S && S.layout.mode === "mosaic";
const mosaicEl = () => $("#mosaic");
const MOSAIC_KNOWN = () => [...SIDE_DEFAULT.map(([k]) => k), ...S.layout.empty, ...Object.keys(S.web?.widgets || {}), ...Object.keys(S.drops || {}),
  ...Object.keys(S.panes || {}), ...chatwIds(), ...Object.keys(S.lab?.widgets || {}), "chat"];   // a chat tab dragged out as a pane (CFG-1373); a chat widget (CFG-1455); a lab's brain and wiring (CFG-1313)

function mosaicRatio(k) {   // the user's dragged ratio, else the kind's; the chat with a stage above it is one stacked cell
  const own = S.layout.mosaic.ratios[k];
  if (own != null) return own;
  if (k === "chat" && STAGE) return 1 / (1 / Mosaic.kindRatio("stage") + 1 / Mosaic.kindRatio("chat"));
  return Mosaic.kindRatio(isWebW(k) ? "web" : isDropW(k) ? "drop" : isPaneW(k) || isChatW(k) ? "pane" : isLabW(k) ? "lab" : k);   // every website widget / Drop area / pane / chat widget / lab widget starts with its kind's shape (CFG-1230, CFG-1273, CFG-1373, CFG-1455, CFG-1313)
}
function mosaicSeq() {   // the desktop's whole sequence, closed widgets and hover panels included (else today's order with the chat in the middle)
  const M = S.layout.mosaic, known = MOSAIC_KNOWN(), inCols = mosaicCols().flatMap((c) => c.rows.flat());
  const base = M.order.length ? M.order : Mosaic.initialOrder(columnPlan());
  const seq = [...inCols, ...base.filter((k) => !inCols.includes(k))];   // its columns first, in their order (CFG-1373)
  return [...seq.filter((k) => known.includes(k)), ...known.filter((k) => !seq.includes(k))];   // a new widget joins at the end
}
// CFG-1373 (UN-138; the DEV: "there should be a parent container around project, people and entertainment in my mixed desktop"): the
// mosaic's columns, [{ id: m<n>, rows: [[widget] or a side-by-side pair] }], kept by the server; a column's members always
// stay together (mosaic.js packs it as one cluster), and each column is a <div class="mcol" data-col> holding its cells
const mosaicCols = () => (S.layout.mosaic.cols || []).filter((c) => c && c.id && Array.isArray(c.rows));
function mosaicItems() {   // the widgets in the mosaic, in that sequence
  const A = S.areas, M = S.layout.mosaic;
  return mosaicSeq().filter((k) => !A[k]?.hidden && !M.hover[k] && !onEdge(k)).map((k) => ({ key: k, ratio: mosaicRatio(k), hero: k === "chat" }));   // CFG-1346: not an edge panel
}

function renderMosaic() {   // the desk as a mosaic: one cell per widget, in its column; the chat's cell stacks the stage above the chat as today
  const box = mosaicEl();
  box.hidden = false;
  box.replaceChildren(...mosaicItems().map((it) => mosaicCell(it.key)));   // packMosaic puts each into its column
  renderHovers();
  packMosaic();
  if (!MOSAIC_RO) { MOSAIC_RO = new ResizeObserver(() => { if (mosaicMode() && !DRAG) { packMosaic(); renderHovers(); } }); MOSAIC_RO.observe(box); }
}
function mosaicCell(key) {
  const inner = key === "chat" ? el("div", { class: "mstack" }, STAGE ? stageEl() : null, area("chat")) : isEmptyW(key) ? emptyArea(key) : area(key);
  return el("div", { class: "mcell", "data-w": key }, inner,
    el("div", { class: "mgrip", title: "drag: this widget's shape — flat, and it becomes a hover panel on the edge", onmousedown: (e) => dragCorner(e, key) }));
}
const mcellOf = (k) => mosaicEl().querySelector(`:scope > .mcol > .mcell[data-w='${k}'], :scope > .mcell[data-w='${k}']`);
const px4 = (r) => ({ left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" });
// every column (CFG-1373) a container at its cluster's box, every cell inside it at its place relative to it; a cell moves to
// another container only when its column changed, with moveBefore (web-ui.js webMove), so a website's frame never reloads
function placeMosaic(out) {
  const box = mosaicEl(), have = new Map([...box.querySelectorAll(":scope > .mcol")].map((c) => [c.dataset.key, c])), used = new Set();
  out.rows.forEach((row, i) => (row.cols || []).forEach((col) => {
    const key = col.id || "free:" + col.keys[0];   // a cluster in no column yet: named by its first widget until it is adopted
    let c = have.get(key);
    if (!c) { c = el("div", { class: "mcol" + (col.id ? "" : " free"), "data-key": key, ...(col.id ? { "data-col": col.id } : {}) }); box.append(c); have.set(key, c); }
    used.add(key);
    c.dataset.row = String(i);
    Object.assign(c.style, px4(col));
    for (const k of col.keys) { const e = mcellOf(k); if (e && e.parentElement !== c) webMove(c, e); }   // moveBefore: a website's frame stays alive
    row.cells.filter((x) => col.keys.includes(x.key)).forEach((x) => {
      const e = mcellOf(x.key);
      if (!e) return;
      e.dataset.row = String(i);   // which row the cell is in: the Ctrl map and the tour read it
      Object.assign(e.style, px4({ x: x.x - col.x, y: x.y - col.y, w: x.w, h: x.h }));
    });
  }));
  for (const [k, c] of have) if (!used.has(k) && !c.querySelector(".mcell")) c.remove();
}
function packMosaic() {   // every cell to the pixel from the geometry (also on every resize, through the ResizeObserver)
  const box = mosaicEl(), W = box.clientWidth, H = box.clientHeight;
  if (!W || !H) return;
  // first the mosaic as built, so every widget is drawn at a real size; then what each one's content needs (CFG-1221)
  const groups = mosaicCols();
  placeMosaic(Mosaic.pack(mosaicItems(), W, H, undefined, groups));
  const caps = mosaicCaps();
  box.querySelectorAll(".mcol > .mcell").forEach((e) => { if (caps[e.dataset.w]) e.dataset.cap = String(caps[e.dataset.w].h); else delete e.dataset.cap; });
  const out = Mosaic.pack(mosaicItems(), W, H, caps, groups);
  MOSAIC_LAST = out;
  placeMosaic(out);
  box.dataset.rows = String(out.rows.length); box.dataset.scale = out.scale.toFixed(3);
  sizeRows(); fitTeam(); fitPickers();   // an empty widget's picker fits its cell (CFG-1251)
  if (ctrlHeld()) ctrlShow();
  mosaicAdopt(out);
}
// The migration (CFG-1373): clusters in no column yet — every one on a desktop saved before columns, a widget new on the desk —
// become columns exactly as drawn, so nothing moves (mosaic.js packs a column made from its own cluster to the same pixels).
// Columns whose widgets are all off the mosaic now (hidden, a hover or an edge panel) keep their place after the drawn ones.
let MOSAIC_ADOPT = "";
async function mosaicAdopt(out) {
  if (DRAG || !out.cols.some((c) => !c.id)) return;
  const have = mosaicCols(), byId = new Map(have.map((c) => [c.id, c])), taken = have.map((c) => c.id);
  const cols = out.cols.map((c) => { if (c.id) return byId.get(c.id); const id = Grid.nextId(taken, "m"); taken.push(id); return { id, rows: c.slots }; });
  cols.push(...have.filter((c) => !cols.some((x) => x.id === c.id)));
  const flat = cols.flatMap((c) => c.rows.flat()), body = { cols, order: [...flat, ...mosaicSeq().filter((k) => !flat.includes(k))] };
  const sig = `${S.desktops?.active}|${JSON.stringify(body)}`;
  if (sig === MOSAIC_ADOPT) return;   // asked once: a refusal never loops
  MOSAIC_ADOPT = sig;
  const r = await api("/api/mosaic", body);
  if (!r.ok) return;
  S.layout.mosaic = { ...S.layout.mosaic, cols, order: body.order };   // the next pack reads them; nothing to redraw
  // … and the 60-s reload compares with them: what the page saved itself is already drawn — no full redraw for it (CFG-1392)
  try { const o = JSON.parse(lastSig); o.layout.mosaic = { ...o.layout.mosaic, cols, order: body.order }; lastSig = JSON.stringify(o); } catch { /* no state yet */ }
  out.cols.forEach((c, i) => { if (!c.id) c.id = cols[i].id; });   // the last pack (the drag's placeholders read it) has them too
  mosaicEl().querySelectorAll(":scope > .mcol.free").forEach((c) => {   // the containers take their ids at once
    const col = cols.find((x) => x.rows.flat().includes(c.querySelector(".mcell")?.dataset.w));
    if (col) { c.classList.remove("free"); c.dataset.col = col.id; c.dataset.key = col.id; }
  });
}

// ---------- the size cap (CFG-1221, Q-MOSAIC-ENT) ----------
// the DEV: "it makes no sense to blow up content above the order of magnitude of the largest icons in the typical widgets. so
// to the benefit of central content, a cap should exist." A widget's cell is at most as tall as its content needs, never
// below the largest xl tile; the geometry gives what that frees to the chat. Measured at the tile's width (a widget can
// get that narrow, and its tiles then need the most height), so a cap never cuts content off and a grid of many tiles is
// never capped; What's next's calendar uses all the height it gets, and the chat, the hero, is never capped.
const MOSAIC_FILL = ["next"];
function mosaicFloor() {   // the largest plain xl tile (people, documents; a project family tile grows with its cloud) — else the stylesheet's
  const ts = [...mosaicEl().querySelectorAll(".mcell .tile.xl:not(.family)")].filter((t) => t.offsetWidth);
  return { w: Math.max(176, ...ts.map((t) => t.offsetWidth)), h: Math.max(192, ...ts.map((t) => t.offsetHeight)) };
}
function contentNeed(a, w) {   // the widget's height at width w when nothing stretches it: header, padding and content
  const keep = a.style.cssText;
  Object.assign(a.style, { right: "auto", bottom: "auto", width: w + "px", height: "auto" });
  const h = a.offsetHeight;
  a.style.cssText = keep;
  return h;
}
function mosaicCaps() {   // → { key: { h } }: the most each cell may be, in px (the cell's 4 px inset above and below included)
  const box = mosaicEl(), fl = mosaicFloor(), caps = {};
  for (const it of mosaicItems()) {
    const a = box.querySelector(`.mcell[data-w='${it.key}'] > .area`);
    if (it.hero || MOSAIC_FILL.includes(it.key) || isWebW(it.key) || isPaneW(it.key) || isChatW(it.key) || !a) continue;   // a website, a pane's chat, a chat widget use all they get (CFG-1230, CFG-1373, CFG-1455)
    if (isEmptyW(it.key)) { caps[it.key] = { h: fl.h }; continue; }   // an empty widget holds no content: the size of the largest tile
    const s = getComputedStyle(a), chrome = ["paddingLeft", "paddingRight", "borderLeftWidth", "borderRightWidth"].reduce((n, k) => n + parseFloat(s[k]), 0);
    caps[it.key] = { h: Math.max(fl.h, contentNeed(a, fl.w + chrome) + 8) };
  }
  return caps;
}

// ---------- Ctrl: a corner reshapes a widget; flat makes a hover panel (Q-073T-MOSAICSHAPE, Q-084-HOVER) ----------
function dragCorner(e, key) {
  if (e.button !== 0 || !ctrlHeld()) return;
  e.preventDefault(); e.stopPropagation();
  const cell = e.currentTarget.parentElement, r0 = cell.getBoundingClientRect(), box = mosaicEl().getBoundingClientRect();
  const ghost = el("div", { class: "snap-ghost" });
  const size = (ev) => ({ w: Math.round(Math.max(24, Math.min(box.right - r0.left, ev.clientX - r0.left))), h: Math.round(Math.max(24, Math.min(box.bottom - r0.top, ev.clientY - r0.top))) });
  const at = (ev) => { const s = size(ev), flat = Math.min(s.w, s.h) < Mosaic.MIN_HANDLE && key !== "chat";
    cell.classList.add("sizing"); cell.style.width = s.w + "px"; cell.style.height = s.h + "px";
    ghost.textContent = flat ? "→ a hover panel" : `${(s.w / s.h).toFixed(2)} : 1`;
    ghost.style.left = ev.clientX + 14 + "px"; ghost.style.top = ev.clientY + 10 + "px"; };
  document.body.append(ghost);
  dragging(at, (ev) => { ghost.remove(); cornerDone(key, size(ev), r0, box); }, () => { ghost.remove(); render(); });
  at(e);
}
async function cornerDone(key, s, r0, box) {
  if (Math.min(s.w, s.h) < Mosaic.MIN_HANDLE && key !== "chat") {   // dragged flat: out of the mosaic, onto the edge nearest its last place
    const hd = Mosaic.hoverHandle({ x: r0.left - box.left, y: r0.top - box.top, w: r0.width, h: r0.height }, box.width, box.height);
    await api("/api/mosaic", { hover: { [key]: hd } }); await load();
    toast(`${titleOf(key)} is a hover panel on the ${hd.edge} edge now — hover its handle; under Ctrl drag it back`);
    return;
  }
  // the whole mosaic is scaled by one factor to fill the desk's height, so the ratio that shows this shape is w/h × scale
  const ratio = Mosaic.clampRatio((s.w / s.h) * (MOSAIC_LAST?.scale || 1));
  await api("/api/mosaic", { ratios: { [key]: ratio } }); await load();
  toast(`${titleOf(key)} reshaped to ${ratio.toFixed(2)} : 1 — I'll remember that`);
}

// ---------- hover panels: a slim labelled handle on the edge; hover opens the widget at its last size, leaving closes ----------
function renderHovers() {
  const host = $("#hovers"), box = mosaicEl(), W = box.clientWidth, H = box.clientHeight;
  if (!host) return;
  const hv = mosaicMode() ? Object.entries(S.layout.mosaic.hover).filter(([k]) => MOSAIC_KNOWN().includes(k) && !S.areas[k]?.hidden) : [];
  webPark(host);   // a website as a hover panel keeps its site across this redraw (CFG-1230, web-ui.js)
  labPark(host);   // … and a lab widget its brain or viewer (CFG-1313, lab-ui.js)
  host.replaceChildren(...hv.map(([k, hd]) => hoverGroup(k, hd, W, H)));
  webAdopt();
  labAdopt();
}
function hoverGroup(key, hd, W, H) {
  const px = (r) => ({ left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" });
  const handle = el("div", { class: "hhandle " + hd.edge, "data-w": key, style: px(Mosaic.handleRect(hd, W, H)),
    title: `${titleOf(key)} — hover to open; under Ctrl drag it back into the mosaic`, onmousedown: (e) => startDrag(e, key) }, el("span", { text: titleOf(key) }));
  const panel = el("div", { class: "hpanel " + hd.edge, "data-w": key, style: px(Mosaic.hoverPanelRect(hd, W, H)), hidden: true },
    isEmptyW(key) ? emptyArea(key) : area(key));
  // under Ctrl the handle is a drag handle (back into the mosaic), so it does not open the panel over itself
  const open = (on) => { if (DRAG || (on && ctrlHeld())) return; panel.hidden = !on; group.classList.toggle("open", on); };
  const group = el("div", { class: "hgroup", "data-w": key, onmouseenter: () => open(true), onmouseleave: () => open(false) }, handle, panel);
  return group;
}

// ---------- the Ctrl map: the mosaic in miniature, a Columns | Mosaic switch (Q-084-MOVE, Q-084-SWITCH) ----------
function modeSwitch() {
  const mode = S.layout.mode, name = typeof deskName === "function" ? deskName(S.desktops.active) : "this desktop";
  return el("span", { class: "seg mode-switch", title: `${name}'s layout — its default is ${S.layout.default_mode}; "Reset layout" returns to it` },
    [["columns", "Columns"], ["mosaic", "Mosaic"]].map(([k, t]) => el("button", { class: mode === k ? "on" : "", "data-mode": k, text: t,
      onclick: async () => { if (k === mode) return; await api("/api/mosaic", { mode: k }); await load(); toast(`${name} is on ${t} now`); } })));
}
function snapMosaic() {   // every cell a place to drop on; "+" at the end; the hover panels as chips to drag back
  const out = MOSAIC_LAST || Mosaic.pack(mosaicItems(), 1000, 600);
  const pct = (c) => ({ left: (100 * c.x) / out.W + "%", top: (100 * c.y) / out.H + "%", width: (100 * c.w) / out.W + "%", height: (100 * c.h) / out.H + "%" });
  const zone = (c) => el("div", { class: "zone mz" + (isEmptyW(c.key) ? " emp" : "") + (c.key === "chat" ? " chat" : ""), "data-before": c.key, style: pct(c),
    title: `drop here: in place of ${titleOf(c.key)}, which flows on`, onmousedown: (e) => startDrag(e, c.key) }, el("span", { text: titleOf(c.key) }),
    isEmptyW(c.key) ? el("button", { class: "x", title: "remove this empty widget", text: "×", onclick: () => removeEmpty(c.key) }) : null);
  const hv = Object.keys(S.layout.mosaic.hover).filter((k) => MOSAIC_KNOWN().includes(k));
  return el("div", { class: "snap-mcol" }, el("div", { class: "snap-mosaic" }, out.cells.map(zone)),
    el("div", { class: "snap-row" }, el("div", { class: "zone end mend", "data-before": "", title: "drop here: at the end of the mosaic", text: "+" }),
      hv.map((k) => el("div", { class: "zone hov", title: `${titleOf(k)} is a hover panel — drag it onto a place to bring it back`, onmousedown: (e) => startDrag(e, k) }, el("span", { text: "⇤ " + titleOf(k) })))));
}
// the mosaic's columns and sequence as POST /api/mosaic takes them, from a model of its columns (static/grid.js, CFG-1373)
function mosaicBody(model) {
  const st = Grid.toMosaic(model), seq = mosaicSeq();
  return { cols: st.cols, order: [...st.order, ...seq.filter((k) => !st.order.includes(k))] };
}
async function dropOnMosaic(key, before) {   // the widget takes that place and the rest flow on; a hover panel dropped here comes back
  const isNew = key === "empty:new";
  if (isNew && !(key = (await api("/api/empty", { op: "add" })).id)) { toast("That is enough empty widgets"); return; }
  if (before === key) return;
  let body;
  if (mosaicCols().length) {   // with columns (CFG-1373): into `before`'s column above it; "+" (or the chat's place) a column of its own
    const m = Grid.fromMosaic(mosaicCols()), hit = before ? Grid.find(m, before) : null, into = hit && key !== "chat" && before !== "chat";
    body = mosaicBody(into ? Grid.insertRow(m, key, hit.col, before, { keep: [] }) : Grid.insertColumn(m, key, hit ? hit.col : null, { prefix: "m", keep: [] }).model);
  } else {
    const order = [...mosaicItems().map((i) => i.key).filter((k) => k !== key)];
    const i = before ? order.indexOf(before) : -1;
    order.splice(i < 0 ? order.length : i, 0, key);
    body = { order };
  }
  if (S.layout.mosaic.hover[key]) body.hover = { [key]: null };
  await api("/api/mosaic", body); await load();
  toast(isNew ? "An empty widget — free space, outlined while you hold Ctrl" : body.hover ? `${titleOf(key)} is back in the mosaic` : `${titleOf(key)} moved — I'll remember that`);
}
