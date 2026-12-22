"use strict";
// Layout by drag and drop (CFG-1373, UN-138) — the DOM half of every drag on the desk; static/grid.js is the model. The DEV
// 2026-12-08, verbatim: "when dragging widgets or tabs, placeholders should appear that when dragged into and released,
// spawn new columns or rows, and also drop targets on the hover panels should appear so widgets and tabs can be put into
// these." What is dragged: a widget by its header under Ctrl (UN-073, app.js startDrag); a chat tab — a session's, a persona
// chat's, a website button of the docked browser — pressed and moved 6 px, no Ctrl needed; a pane by its header. While it
// is dragged: a thin bar inside the first and the last column and on every gap between columns (released there: a new
// column), and inside the top and bottom of every column's widgets and on every gap between them (a new row); the column
// under the pointer, anywhere else on it (its bottom); every edge of the desk (edges-ui.js edgeTargets, one panel per edge);
// for a pane, the chat widget (back to being a tab); an empty widget (the dragged one takes its place, the user 2026-12-10). Esc or
// letting go anywhere else cancels. Loads before app.js and
// touches its globals (S, el, api, load, toast, dragging, DRAG, mosaicMode, …) only when called.
// CFG-1494 (the user 2026-12-13: "check the second chat tab: it has no title line and no way to add tabs like further chats or
// websites, and dragging the [project] chat into it split the widget into two"): a session's or a persona chat's tab dragged out of the
// chat — or out of a chat widget's row — is a CHAT WIDGET holding it (the server's word, aos/layout.py chat_out), never a bare
// pane; let go on a chat widget it becomes that widget's tab (no new row); on the chat, the chat's again. `from`: the place the
// dragged tab came from ("chat" or a chat widget's id).
const DND = { on: false, kind: null, key: null, from: null, ph: [], edges: [], strip: null, over: null, layer: null, lit: null };
const COLS_OPTS = { prefix: "c", keep: Grid.BASE, solid: ["center"] };   // the chat's column holds the chat: never "empty"
const MOS_OPTS = { prefix: "m", keep: [] };
const inRect = (r, x, y) => !!r && x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h;
const rectOf = (n) => { const r = n.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; };

// the desk's columns as drawn, for Grid.placeholders: one desk row on the Columns desk, one per row of tiles in the mosaic
function dndRows(kind, key) {
  const into = !(kind === "widget" && key === "chat");   // the chat moves its whole column, never into another one
  if (mosaicMode()) {   // packed afresh with the kept columns: the pixels drawn, with every column's id (mosaic.js packs columns as drawn)
    const box = mosaicEl(), b = box.getBoundingClientRect();
    if (!box.clientWidth || !box.clientHeight) return [];
    const out = Mosaic.pack(mosaicItems(), box.clientWidth, box.clientHeight, mosaicCaps(), mosaicCols());
    const at = (k) => out.cells.find((c) => c.key === k);
    const rows = out.rows.map((r) => (r.cols || []).filter((c) => c.id));
    return rows.map((cols, i) => ({ next: rows[i + 1]?.[0]?.id ?? null, cols: cols.map((c) => ({ id: c.id, x: b.x + c.x, y: b.y + c.y, w: c.w, h: c.h,
      into: into && !c.keys.includes("chat"), items: c.slots.map((s) => {
        const cs = s.map(at).filter(Boolean), x = Math.min(...cs.map((q) => q.x)), y = Math.min(...cs.map((q) => q.y));
        return { key: s[0], x: b.x + x, y: b.y + y, w: Math.max(...cs.map((q) => q.x + q.w)) - x, h: Math.max(...cs.map((q) => q.y + q.h)) - y };
      }) })) }));
  }
  const cols = colKeys().map(colEl).filter((c) => c && !c.hidden).map((c) => ({ c, r: rectOf(c) })).sort((a, b) => a.r.x - b.r.x);
  return [{ next: null, cols: cols.map(({ c, r }) => ({ id: c.dataset.col, ...r, into,
    items: movableIn(c).filter((s) => s.dataset.w !== "chat").map((s) => ({ key: s.dataset.w, ...rectOf(s) })) })) }];
}
function dndBegin(kind, key, from = null) {
  dndEnd();
  Object.assign(DND, { on: true, kind, key, from, over: null, lit: null });
  DND.ph = Grid.placeholders(dndRows(kind, key), { band: 12 });
  DND.edges = (kind === "widget" && (key === "chat" || isEmptyW(key))) || phoneOn() ? [] : edgeTargets(true, key);   // the chat never leaves the desk
  // a pane, by its header or under Ctrl, goes back into the tab row when let go anywhere on the chat widget — not only on its
  // thin tab row (the user 2026-12-10: "dragging the session tab back INTO the original coordinator chat widget didnt work");
  // a website button of a browser widget (CFG-1449, kind "site") goes into the chat's websites the same way; so does a tab out
  // of a chat widget's row, and a chat widget dragged under Ctrl hands its tabs to the chat (CFG-1494)
  const s = kind === "pane" || kind === "site" || (kind === "tab" && from && from !== "chat") || (kind === "widget" && (isPaneW(key) || isChatW(key)))
    ? document.querySelector(".area.chat") : null;
  DND.strip = s && s.getClientRects().length ? rectOf(s) : null;
  DND.layer = el("div", { id: "dndlayer" }, DND.ph.map((p, i) => el("div", { class: "dph " + p.kind, "data-i": String(i), "data-before": p.before ?? "",
    "data-col": p.col ?? "", style: px4(p) },
    el("span", { text: p.kind === "col" ? "new column" : "new row" }))));
  document.body.append(DND.layer);
  document.body.classList.add("dnd");
  dockSync();   // the docked browser steps aside while the placeholders are up
}
// a placeholder, an edge target or (a pane) the tab row under the pointer — the strong targets, before a map's zone
function dndHit(x, y) {
  if (!DND.on) return null;
  const e = DND.edges.find((t) => inRect(t.rect, x, y));
  if (e) return e.ok ? { kind: "edge", edge: e.edge } : { kind: "none", edge: e.edge };
  const p = Grid.hit(DND.ph, x, y, 10);   // the thin bars first: the chat widget, a pane's way back, is a large target
  if (p) return { ...p, i: DND.ph.indexOf(p) };
  return inRect(DND.strip, x, y) ? { kind: "strip" } : null;
}
function dndOnto(x, y) {   // an empty widget under the pointer: its place; else the column: at its bottom (in the mosaic never the chat's own column)
  if (!DND.on || (DND.kind === "widget" && DND.key === "chat")) return null;
  const under = document.elementFromPoint(x, y);
  // CFG-1449: a website button let go on a browser widget: the website moves into that widget — or into a chat widget, whose
  // websites are its own (CFG-1455, CFG-1494)
  const browser = DND.site ? under?.closest?.("#desk .area.pane[data-tab='web:dock'][data-w], #desk .area.chatw[data-w], #edges .area.chatw[data-w]") : null;
  if (browser) return { kind: "browser", id: browser.dataset.w, onto: true, box: browser };
  // CFG-1494: a chat tab let go on a chat widget (not the one it came from) becomes that widget's tab — the user: dropping a
  // chat onto the second chat "split the widget into two"
  const cw = DND.kind === "tab" ? under?.closest?.("#desk .area.chatw[data-w], #edges .area.chatw[data-w]") : null;
  if (cw && cw.dataset.w !== DND.from) return { kind: "chatw", id: cw.dataset.w, onto: true, box: cw };
  // the user 2026-12-10, of a widget let go on an empty area: "it went into an additional new row in the layout" — it fills it
  const empty = isEmptyW(DND.key) ? null : under?.closest?.("#desk .area.empty[data-w]");
  if (empty) return { kind: "fill", id: empty.dataset.w, onto: true, box: empty };
  const box = under?.closest?.(mosaicMode() ? "#mosaic > .mcol[data-col]" : "#desk > .col[data-col]");
  if (!box || (mosaicMode() && box.querySelector(".area.chat"))) return null;
  return { kind: "row", col: box.dataset.col, before: null, onto: true, box };
}
function dndShow(t) {   // the target lit: a placeholder grows, an edge target or the tab row fills, a column or an empty widget is outlined
  DND.over = t && t.kind !== "none" ? t : null;
  const sig = t ? `${t.kind}|${t.i ?? ""}|${t.edge || ""}|${t.col || ""}|${t.id || ""}` : "";
  if (sig === DND.lit) return;
  DND.lit = sig;
  document.querySelectorAll("#dndlayer .dph.over, #edges .edrop.over, .dnd-onto, .area.chat .tabs.dnd-over").forEach((n) => n.classList.remove("over", "dnd-onto", "dnd-over"));
  if (!t) return;
  if (t.i != null) DND.layer?.querySelector(`.dph[data-i='${t.i}']`)?.classList.add("over");
  else if (t.kind === "edge" || t.kind === "none") document.querySelector(`#edges .edrop[data-edge='${t.edge}']`)?.classList.add("over");
  else if (t.kind === "strip") document.querySelector(".area.chat .tabs")?.classList.add("dnd-over");
  else if (t.onto) t.box.classList.add("dnd-onto");
}
function dndEnd() {   // → the target it was let go over, or null
  const t = DND.over;
  if (DND.on) dndShow(null);
  DND.layer?.remove();
  Object.assign(DND, { on: false, kind: null, key: null, from: null, ph: [], edges: [], strip: null, over: null, layer: null, lit: null, site: null });
  edgeTargets(false);
  document.body.classList.remove("dnd");
  if (typeof S !== "undefined" && S) dockSync();
  return t;
}

// ---- what a drop does ----
// the arrangement after `key` went to the target, as the server takes it: { layout } on the Columns desk, { mosaic } in the
// mosaic; "pane:new" is the pane the server is about to make (layout.pane_add)
function dndPlace(key, target) {
  if (mosaicMode()) {
    const m = Grid.fromMosaic(mosaicCols());
    return { mosaic: mosaicBody(Grid.place(m, key, target, MOS_OPTS) || m) };
  }
  if (key === "chat") {   // the chat's column moves into that gap (UN-069: the chat takes its whole column along)
    const cols = S.layout.cols.filter((c) => c !== "center"), i = target.before == null ? -1 : cols.indexOf(target.before);
    cols.splice(i < 0 ? cols.length : i, 0, "center");
    return { layout: { cols } };
  }
  // every column stays: one a widget leaves empty holds an empty widget (the server's read gives it one; the user 2026-12-10:
  // "removing last widget from a column doesnt replace it with an empty widget, so the column stays as a ghost")
  const m = Grid.fromColumns(colKeys(), columnPlan()), next = Grid.place(m, key, target, { ...COLS_OPTS, keep: colKeys() }) || m, st = Grid.toColumns(next, m);
  return { layout: { cols: st.cols, order: st.order, ...(Object.keys(st.sides).length ? { sides: st.sides } : {}) } };
}
async function dndFill(key, eid) {   // let go on an empty widget: it takes that widget's place, as its picker puts one there
  const r = await post("/api/widget", { op: "fill", id: eid, key, ...placed(eid) });
  await load();
  toast(r.ok ? `${titleOf(key)} is in that place now — I'll remember that` : `${titleOf(key)} could not go there`);
}
async function dndApply(key, target) {   // a widget or a pane to a placeholder, onto a column or onto an empty widget
  if (target.kind === "fill") return dndFill(key, target.id);
  const b = dndPlace(key, target);
  if (onEdge(key)) await api("/api/edges", { op: "back", key });   // out of its edge panel, into the place it was dropped
  const r = b.layout ? await post("/api/layout", b.layout)
    : await post("/api/mosaic", { ...b.mosaic, ...(S.layout.mosaic.hover[key] ? { hover: { [key]: null } } : {}) });
  await load();
  toast(r.ok ? `${titleOf(key)} ${target.kind === "col" ? "has a column of its own now" : "moved"} — I'll remember that` : `${titleOf(key)} could not go there`);
}
async function dndDropWidget(key, t) {   // a widget dragged under Ctrl, let go over one of these targets
  if (t.kind === "edge") return edgePut(key, t.edge);
  if (t.kind === "strip" && isPaneW(key)) return paneBack(key, "chat");   // a pane on the chat: a tab again (a browser widget: its websites the chat's)
  if (t.kind === "strip" && isChatW(key)) return chatwBack(key);   // a chat widget on the chat: its tabs are the chat's again (CFG-1494)
  if (t.kind === "col" || t.kind === "row" || t.kind === "fill") return dndApply(key, t);
}

// ---- a chat tab: press, move 6 px, and it is dragged (no Ctrl needed); a click stays a click ----
function dndPress(e, start) {   // calls start(ev) once the pointer moved 6 px with the button down
  const x0 = e.clientX, y0 = e.clientY;
  const mv = (ev) => { if (Math.hypot(ev.clientX - x0, ev.clientY - y0) < 6) return; off(); start(ev); };
  const off = () => { removeEventListener("mousemove", mv); removeEventListener("mouseup", off); };
  addEventListener("mousemove", mv); addEventListener("mouseup", off);
}
function dndGhost(text) { const g = el("div", { class: "snap-ghost dnd-ghost", text }); document.body.append(g); return g; }
function dndRun(kind, key, label, ev, drop, from = null) {   // the drag itself: the ghost, the targets, the drop
  const ghost = dndGhost(label);
  const at = (m) => { ghost.style.left = m.clientX + 14 + "px"; ghost.style.top = m.clientY + 10 + "px"; dndShow(dndHit(m.clientX, m.clientY) || dndOnto(m.clientX, m.clientY)); };
  dndBegin(kind, key, from);
  dragging(at, () => { ghost.remove(); const t = dndEnd(); if (t) drop(t); }, () => { ghost.remove(); dndEnd(); });
  at(ev);
}
document.addEventListener("mousedown", (e) => {
  if (typeof S === "undefined" || !S || e.button !== 0 || ctrlHeld() || phoneOn()) return;   // app.js (S, ctrlHeld) has run first
  // a chat tab — the chat's or a chat widget's (CFG-1494) —, a website button of the chat, of a chat widget, or (CFG-1449) of a
  // browser widget; a sleeping website has no window to move yet
  const t = e.target.closest?.(".area.chat .tabs > .tab[data-tab], .area.chatw .chatw-tabs > .tab[data-tab], .area.chat .tabs > .site-tab:not(.asleep), "
    + ".area.chatw .chatw-tabs > .site-tab:not(.asleep), #desk .area.pane .psites > .site-tab:not(.asleep)");
  if (!t || e.target.closest("button")) return;   // its ×, ▾, Resume stay buttons
  const site = t.classList.contains("site-tab"), tab = site ? Dock.TAB : t.dataset.tab;
  const own = t.closest(".area.chatw[data-w]")?.dataset.w || null;   // a chat widget's tab row (CFG-1494)
  // CFG-1673 (the user 2026-12-22: "make the home tab draggable so ican move ot over to chat 2 widget"): the Coordinator's Home tab
  // drags like any other — it was pinned to the main chat before
  const g = site ? dockGroupOf(t) : null;   // the website button's own tab (CFG-1401, dock-ui.js)
  const from = site ? t.dataset.place || "chat" : own || "chat";   // CFG-1449: the place it lives in now; CFG-1494: the chat widget it came from
  const label = site ? (g?.label || "Browser") : t.querySelector(".tname, span:not(.dot)")?.textContent || tab;
  if (e.target.tagName === "IMG") e.preventDefault();   // a press on the tab's picture would start the browser's own image drag, which swallows the mouse moves
  // CFG-1449, the user: "web pages should NOT move between layout elements except if dragged by the user" — this drag is that: onto
  // the chat, its websites; onto a browser widget, that widget's; anywhere else on the desk, a browser widget of its own
  const win = site ? Number(t.dataset.dtab) : null;   // the button's own window — also one just opened that the mirror does not list yet
  const drop = (tg) => {
    if (!site) {   // CFG-1494: onto a chat widget, its tab; onto the chat, the chat's; elsewhere a chat widget of its own holding it
      if (tg.kind === "chatw") chatwTake(tg.id, tab, from);
      else if (tg.kind === "strip") { if (from !== "chat") chatwToMain(from, tab); }
      else paneOut(tab, tg, null, from);
      return;
    }
    if (!Number.isInteger(win) || win <= 0) return;
    if (tg.kind === "strip") { if (from !== "chat") dockMoveTo(win, "chat"); return; }
    if (tg.kind === "browser") { if (tg.id !== from) dockMoveTo(win, tg.id); return; }
    paneOut(Dock.TAB, tg, win);
  };
  dndPress(e, (ev) => { dndRun(site && from !== "chat" ? "site" : "tab", tab, "⇱ " + label, ev, drop, from); DND.site = site ? { win, from } : null; });
}, true);
// a pane by its header: anywhere a widget goes, or back onto the chat's tab row; under Ctrl it is a widget like any other
function paneGrab(e, key) {   // a website button in a browser widget's header is dragged on its own (CFG-1449), never the widget with it
  if (e.button !== 0 || e.target.closest("button, input, select, .psites .site-tab")) return;
  if (ctrlHeld()) { startDrag(e, key); return; }
  e.preventDefault();
  dndPress(e, (ev) => dndRun("pane", key, "⇱ " + aliased(paneTitle(key)), ev, (t) => {
    if (t.kind === "strip") paneBack(key, "chat");   // his drag onto the chat: a browser widget's websites become the chat's (CFG-1449)
    else if (t.kind === "edge") edgePut(key, t.edge);
    else dndApply(key, t);
  }));
}
document.addEventListener("keydown", (e) => { if (e.key === "Escape" && DND.on && DRAG) { DRAG.cancel(); render(); } });   // Esc: the drag is off
