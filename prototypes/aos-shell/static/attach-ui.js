"use strict";
// Chat attachments and baskets on the desk (CFG-1265, CFG-1273, UN-116, UN-075, Q-ATTACH-HOW) — the DOM half;
// static/attach.js is the logic, aos/attachments.py and aos/baskets.py the server's.
// the DEV 2026-12-04: "1 plus a widget type called drop area for creating temporary collections of data for working with
// somehow" — in every chat tab a 📎 left of the mic, drag-and-drop onto the chat and Ctrl+V into the input; the files show
// as small chips above the input (× removes one) and go with the next message. His addenda: the 📎 is a dual control, its
// ▾ attaches a basket (the Drop areas' collections); Documents gets a baskets tab that comes forward by itself while
// something droppable is dragged, with a "new basket" target and every basket of this desktop, and goes back to what it
// showed when the drag ends. Loads before app.js and touches its globals (S, el, api, load, toast, activeTab, topicMode,
// …) only when called.
const ATT = {};                  // per chat tab: the chips waiting for the next message — survives every redraw, as drafts do
let attMenuOpen = false;
let BASKET_OVER = null;          // { timer, shown } while something droppable is dragged over the page
const CLIP_SVG = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d="M20.5 11.6l-8.2 8.2a5.2 5.2 0 0 1-7.4-7.4l8.6-8.6' +
  'a3.5 3.5 0 0 1 4.9 4.9l-8.6 8.6a1.7 1.7 0 0 1-2.4-2.4l7.9-7.9" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const isDropW = (k) => /^drop-\d+$/.test(k);
const basketOf = (id) => (S?.baskets || []).find((b) => b.id === id) || null;

// ---------- the chips of the next message ----------
async function attUpload(file) {   // the bytes into AFOS's own state (state/attachments/): → { ref, name, kind, size }
  if (Attach.tooBig(file)) throw new Error(`${file.name} is larger than ${Attach.UPLOAD_MAX / 1024 / 1024} MB — not attached`);
  const r = await fetch("/api/attach", { method: "POST", body: file,
    headers: { "Content-Type": "application/octet-stream", "X-File-Name": encodeURIComponent(file.name || "file") } });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.ok) throw new Error(`${file.name}: ${j.error || "could not be saved"}`);
  return j;
}
const attList = (tab) => (ATT[tab] ||= []);
const attCount = (tab) => attList(tab).length;
function attAddFiles(tab, files) {   // each file a chip at once ("…" while it uploads), its ref when it is saved
  for (const f of files) {
    const c = { key: "busy:" + Math.random(), name: f.name, kind: Attach.kindOf(f.name), size: f.size, busy: true };
    c.done = attUpload(f).then((j) => Object.assign(c, { key: Attach.key(j.ref), ref: j.ref, name: j.name, kind: j.kind, size: j.size, busy: false }))
      .catch((e) => { ATT[tab] = attList(tab).filter((x) => x !== c); toast(e.message, 4500); }).finally(attRedraw);
    attList(tab).push(c);
  }
  attRedraw();
}
function attAddRefs(tab, items) {   // AFOS items (a document, a tree file, basket items): one chip each, never twice
  const have = new Set(attList(tab).map((c) => c.key));
  for (const it of items) {
    const key = Attach.key(it.ref);
    if (!have.has(key)) { attList(tab).push({ key, ref: it.ref, name: it.name, kind: it.kind, size: it.size }); have.add(key); }
  }
  attRedraw();
}
async function attTake(tab) {   // the refs of the next message, once every upload is done
  await Promise.all(attList(tab).filter((c) => c.busy).map((c) => c.done));
  return attList(tab).filter((c) => c.ref).map((c) => c.ref);
}
function attClear(tab, refs) {   // after a send: the chips that went (a chip added while it was sending stays)
  const gone = new Set(refs.map(Attach.key));
  ATT[tab] = attList(tab).filter((c) => !gone.has(c.key));
  attRedraw();
}
function attChip(c, onX) {   // a small chip: the type's icon, the name (shortened in the middle), × — a sent line's chips have no ×
  return el("span", { class: "att" + (c.busy ? " busy" : ""), title: [c.name, Attach.size(c.size), c.path || c.url || "", c.busy ? "uploading" : ""].filter(Boolean).join(" · ") },
    el("span", { class: "fi " + (c.kind || "file") }), el("span", { class: "nm", text: Attach.short(c.name) }),
    c.busy ? el("span", { class: "sz", text: "…" }) : null,
    onX ? el("button", { class: "x", title: "remove", text: "×", onclick: (e) => { e.stopPropagation(); onX(); } }) : null);
}
function attRow(tab) {   // above the input; nothing while there is nothing to attach
  const list = attList(tab);
  return el("div", { class: "attachrow", hidden: !list.length },
    list.map((c) => attChip(c, () => { ATT[tab] = attList(tab).filter((x) => x !== c); attRedraw(); })));
}
function attRedraw() { const r = document.querySelector(".area.chat .attachrow"); if (r) r.replaceWith(attRow(activeTab)); }
// the 📎 split button, left of the mic: the main part opens the file dialog, its ▾ attaches one of this desktop's baskets
function attachButton() {
  const pick = el("input", { type: "file", multiple: true, hidden: true, onchange: (e) => { attAddFiles(activeTab, [...e.target.files]); e.target.value = ""; } });
  const main = el("button", { id: "attach", class: "attach", title: "Attach files from this PC — or drop them onto the chat, or paste (Ctrl+V)", onclick: () => pick.click() });
  main.innerHTML = CLIP_SVG;   // a constant, no user text
  const more = el("button", { id: "attach-more", class: "mic-more", title: "attach a basket", text: "▴",
    onclick: (e) => { e.stopPropagation(); attMenuOpen = !attMenuOpen; redrawAttach(); } });
  return el("div", { class: "attsplit" }, main, more, pick, attMenuOpen ? attMenu() : null);
}
const redrawAttach = () => document.querySelector(".attsplit")?.replaceWith(attachButton());
function attMenu() {
  const bs = S.baskets || [];
  return el("div", { class: "attmenu", onclick: (e) => e.stopPropagation() }, el("h6", { text: "Attach a basket" }),
    bs.length ? bs.map((b) => el("button", { class: "bpick", disabled: !b.items.length, title: b.items.map((i) => i.name).join(", ") || "empty",
      onclick: () => { attAddRefs(activeTab, b.items.map((i) => ({ ref: { basket: b.id, item: i.id }, name: i.name, kind: Attach.iconOf(i), size: i.size })));
        attMenuOpen = false; redrawAttach(); } }, Attach.basketLabel(b)))
      : el("p", { class: "note", text: "No baskets on this desktop yet — drop files, text or links into Documents › baskets or a Drop area." }));
}
document.addEventListener("click", () => { if (attMenuOpen) { attMenuOpen = false; redrawAttach(); } });
// the whole chat (tabs, log, input) takes a dropped file or AFOS item as a chip; dropped words stay the input's own
function attDropZone(node) {
  node.addEventListener("dragover", (e) => { if (!Attach.accepts(e.dataTransfer?.types, "chat")) return; e.preventDefault(); e.dataTransfer.dropEffect = "copy"; node.classList.add("dropping"); });
  node.addEventListener("dragleave", (e) => { if (!node.contains(e.relatedTarget)) node.classList.remove("dropping"); });
  node.addEventListener("drop", (e) => {
    node.classList.remove("dropping");
    const got = Attach.read(e.dataTransfer, "chat");
    if (!got.files.length && !got.refs.length) return;
    e.preventDefault();
    if (got.files.length) attAddFiles(activeTab, got.files);
    if (got.refs.length) attAddRefs(activeTab, got.refs);
  });
  return node;
}
function attPaste(e) {   // Ctrl+V of a screenshot or files into the input; words paste as words
  const fs = [...(e.clipboardData?.files || [])];
  if (!fs.length) return;
  e.preventDefault();
  attAddFiles(activeTab, fs.map((f) => new File([f], Attach.pastedName(f.name, f.type), { type: f.type })));
}
// a line in the log with its attachments as chips: the words a session got ("… [attached: `p`]"), or a persona's own record;
// the machine lines AFOS added for the session (CFG-1441, Attach.splitLine) are not drawn
function userMsg(text, files, cls = "msg me") {
  const s = files ? { text, files } : Attach.splitLine(text);
  if (!s.files.length) return el("div", { class: cls, text: s.text });
  return el("div", { class: cls }, s.text ? el("span", { class: "mt", text: s.text }) : null,
    el("div", { class: "attline" }, s.files.map((f) => attChip({ name: f.name, kind: f.url ? "link" : f.kind || Attach.kindOf(f.name), size: f.size, path: f.path, url: f.url }))));
}

// ---------- baskets: the Drop area widget, Documents › baskets, its drag-time panel ----------
async function basketOp(body) {
  const r = await api("/api/basket", body);
  if (!r.ok) toast(r.error || "The basket did not change");
  await load();
  return r;
}
async function basketDrop(id, dt, pasted) {   // what a drop or a paste brings, into basket `id` ("new": a new basket)
  const got = Attach.read(dt, "basket"), items = [...got.refs.map((r) => r.ref), ...got.extra];
  for (const f of got.files) {
    try { items.push((await attUpload(pasted ? new File([f], Attach.pastedName(f.name, f.type), { type: f.type }) : f)).ref); }
    catch (e) { toast(e.message, 4500); }
  }
  if (!items.length) return;
  const r = await basketOp({ op: "add", id, items });
  if (r.ok) toast(`${items.length === 1 ? "1 item" : items.length + " items"} in ${basketOf(r.id)?.name || "the basket"}`);
}
function basketTarget(node, id) {   // a basket (or "new basket") takes drops, and pastes once it is clicked
  node.addEventListener("dragover", (e) => { if (!Attach.accepts(e.dataTransfer?.types, "basket")) return; e.preventDefault(); e.dataTransfer.dropEffect = "copy"; node.classList.add("dropping"); });
  node.addEventListener("dragleave", (e) => { if (!node.contains(e.relatedTarget)) node.classList.remove("dropping"); });
  node.addEventListener("drop", (e) => {
    node.classList.remove("dropping");
    if (!Attach.accepts(e.dataTransfer?.types, "basket")) return;
    e.preventDefault();
    if (BASKET_OVER) {   // Documents stays on its baskets a moment: the drop is seen to land
      BASKET_OVER.dropped = true;
      clearTimeout(BASKET_OVER.timer);
      BASKET_OVER.timer = setTimeout(() => basketsOver(false), 1200);
    }
    basketDrop(id, e.dataTransfer);
  });
  node.addEventListener("paste", (e) => { if (!e.clipboardData) return; e.preventDefault(); basketDrop(id, e.clipboardData, true); });
  return node;
}
function basketItem(b, it, fixed) {   // a basket's item: dragged into a chat it is an attachment; × takes it out
  return el("span", { class: "bitem att", draggable: fixed ? null : "true", "data-item": it.id,
    title: [it.name, Attach.size(it.size), it.path || it.url || ""].filter(Boolean).join(" · ") + (fixed ? "" : " — drag it into a chat to attach it"),
    ondragstart: fixed ? null : (e) => { e.dataTransfer.setData(Attach.REF, Attach.refPayload({ basket: b.id, item: it.id }, it.name, Attach.iconOf(it), it.size));
      e.dataTransfer.setData("text/plain", it.url || it.name); e.dataTransfer.effectAllowed = "copy"; } },
    el("span", { class: "fi " + Attach.iconOf(it) }), el("span", { class: "nm", text: Attach.short(it.name, 34) }),
    fixed ? null : el("button", { class: "x", title: "take it out of the basket", text: "×", onclick: (e) => { e.stopPropagation(); basketOp({ op: "remove", id: b.id, item: it.id }); } }));
}
// two clicks for what empties or removes a basket: the first says what the second does, for 3 s
function armed(text, ask, act, attrs = {}) {
  return el("button", { ...attrs, class: "mini " + (attrs.class || ""), text, onclick: (e) => {
    e.stopPropagation();
    const b = e.currentTarget;
    if (b.dataset.armed) { act(); return; }
    b.dataset.armed = "1"; b.textContent = ask;
    setTimeout(() => { if (b.isConnected) { delete b.dataset.armed; b.textContent = text; } }, 3000);
  } });
}
const clearButton = (b) => armed("clear", `clear ${b.items.length}?`, () => basketOp({ op: "clear", id: b.id }),
  { class: "bclear", disabled: !b.items.length, title: "empty this basket" });
const deleteButton = (b) => (b.drop ? el("button", { class: "mini bdel", disabled: true, text: "×", title: "shown in a Drop area — close that Drop area first; its basket stays" })
  : armed("×", b.items.length ? `remove with ${b.items.length}?` : "remove?", () => basketOp({ op: "delete", id: b.id }), { class: "bdel", title: "remove this basket" }));
function dropBody(k) {   // a Drop area: its basket, the whole widget a place to drop on and, once clicked, to paste into
  const b = basketOf(S.drops?.[k]);
  if (!b) return el("p", { class: "w", text: "This Drop area's basket is gone." });
  return basketTarget(el("div", { class: "basket big", tabindex: "0", "data-basket": b.id, title: "drop files, text or links here; click, then Ctrl+V pastes" },
    b.items.length ? el("div", { class: "bitems" }, b.items.map((it) => basketItem(b, it)))
      : el("p", { class: "bempty", text: "Drop files, text or links here — or click and paste (Ctrl+V). Drag an item into a chat to attach it; the 📎's ▴ attaches the whole basket." })), b.id);
}
function dropHead(k) {
  const b = basketOf(S.drops?.[k]);
  return el("span", { class: "drophead" }, "Drop area", b ? el("span", { class: "bname", text: Attach.basketLabel(b) }) : null);
}
const dropTools = (k) => { const b = basketOf(S.drops?.[k]); return b ? [clearButton(b)] : []; };
// Documents › baskets: "+ new basket" and every basket of this desktop; `over`: the panel that comes forward during a drag
function basketsView(over) {
  const bs = S.baskets || [];
  return el("div", { class: "baskets" + (over ? " over" : "") },
    basketTarget(el("div", { class: "bcard new", "data-basket": "new", tabindex: "0", title: "drop here: a new basket",
      onclick: over ? null : () => basketOp({ op: "new" }) },
      el("b", { text: "+ new basket" }), el("small", { text: over ? "drop here" : "drop here, or click for an empty one" })), "new"),
    bs.map((b) => basketTarget(el("div", { class: "bcard", "data-basket": b.id, tabindex: over ? null : "0" },
      el("div", { class: "bhd" }, el("b", { text: b.name }),
        el("small", { text: Attach.basketLabel(b).split(" · ")[1] + (b.drop ? " · in a Drop area" : "") }),
        over ? null : el("span", { class: "bt" }, clearButton(b), deleteButton(b))),
      b.items.length ? el("div", { class: "bitems" }, (over ? b.items.slice(0, 8) : b.items).map((it) => basketItem(b, it, over))) : null), b.id)));
}
// while something droppable is dragged over the page, Documents shows its baskets over whatever tab it is on (the tab's own
// content stays underneath, untouched, so a document being dragged out of it keeps its drag); when the drag ends the panel
// goes and Documents shows what it showed before — after a drop into a basket a moment later, so the drop is seen to land
function basketsOverEl(a) {
  const h2 = a.querySelector(":scope > h2"), o = el("div", { class: "basket-over" }, basketsView(true));
  o.style.top = `${(h2?.offsetTop || 0) + (h2?.offsetHeight || 0) + 4}px`;
  return o;
}
function basketsOverLit(a) {
  a.querySelectorAll(":scope > h2 .seg button[data-tm]").forEach((b) => b.classList.toggle("on", BASKET_OVER?.shown ? b.dataset.tm === "baskets" : b.dataset.tm === topicMode));
}
function basketsOverPut() {   // after any redraw of the desk while the panel is up (app.js area())
  const a = document.querySelector("#desk .area.topics");
  if (!a || !BASKET_OVER?.shown) return;
  a.querySelector(":scope > .basket-over")?.remove();
  a.append(basketsOverEl(a));
  basketsOverLit(a);
}
function basketsOver(on, after = 400) {
  const a = document.querySelector("#desk .area.topics");
  if (!on) {
    const was = BASKET_OVER;
    BASKET_OVER = null;
    if (was) clearTimeout(was.timer);
    a?.querySelector(":scope > .basket-over")?.remove();
    if (a) basketsOverLit(a);
    return;
  }
  if (!a || topicMode === "baskets" || S?.areas?.topics?.hidden) return;
  BASKET_OVER ||= { shown: false };
  clearTimeout(BASKET_OVER.timer);
  BASKET_OVER.timer = setTimeout(() => basketsOver(false), BASKET_OVER.dropped ? 1200 : after);   // dragover repeats while the drag lasts
  if (!BASKET_OVER.shown) { BASKET_OVER.shown = true; basketsOverPut(); }
}
document.addEventListener("dragover", (e) => { if (Attach.accepts(e.dataTransfer?.types, "basket")) basketsOver(true); }, true);
document.addEventListener("dragend", () => { if (!BASKET_OVER?.dropped) basketsOver(false); }, true);
// any drop ends the drag: the panel goes at once — unless the drop lands in one of its baskets (basketTarget: 1.2 s)
document.addEventListener("drop", () => { if (BASKET_OVER) { clearTimeout(BASKET_OVER.timer); BASKET_OVER.timer = setTimeout(() => basketsOver(false), 0); } }, true);
// a file dropped where nothing takes it must not make the browser open it in place of AFOS
document.addEventListener("dragover", (e) => { if (!e.defaultPrevented && [...(e.dataTransfer?.types || [])].includes("Files")) { e.preventDefault(); e.dataTransfer.dropEffect = "none"; } });
document.addEventListener("drop", (e) => { if (!e.defaultPrevented && [...(e.dataTransfer?.types || [])].includes("Files")) e.preventDefault(); });
