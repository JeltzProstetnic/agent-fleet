"use strict";
// Desktops (UN-079). The DEV: "far left of taskbar shows desktop config save spot. the default desktop is the current (after
// setup initial) config, next to it the user can add additional saved layouts and configs and by clicking on them switch
// between the views. shift click sends things to a different desktop the user choses after the shift click … desktops may
// filter differently. desktops must be copyable". Named chips with an icon, the active one lit; a right click renames,
// copies (also "as work only" / "as private only"), changes the icon, opens the filter, deletes — never the default
// (Q-079-STRIP); the active chip is a split button whose ^ opens the same menu, with "Reset layout" in it (UN-092). Shift-click on an item: a small picker of desktops; the item is included there and that desktop opens;
// a widget's header copies the widget; a project also offers "new desktop based on this project" (Q-079-SHIFT). The
// facets are visible and editable (Q-079-FILTER). Everything lives on the server (aos/desktops.py, aos/facets.py); this
// file draws and asks. It loads before app.js and touches app.js's globals (el, api, load, toast, S, $) only when called.
const DESK_ICONS = {
  home: "M3 11l9-7 9 7v9a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z",
  briefcase: "M3 8h18v11a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1zM8 8V5a1 1 0 0 1 1-1h6a1 1 0 0 1 1 1v3M3 13h18",
  user: "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0",
  flask: "M9 3h6M10 3v6l-6 10a1 1 0 0 0 1 2h14a1 1 0 0 0 1-2l-6-10V3",
  star: "M12 3l2.8 5.8 6.2.9-4.5 4.4 1.1 6.3L12 17.4 6.4 20.4l1.1-6.3L3 9.7l6.2-.9z",
  book: "M4 4h12a2 2 0 0 1 2 2v14H6a2 2 0 0 1-2-2zM4 18a2 2 0 0 1 2-2h12",
  heart: "M12 21s-7-4.6-9-9a5 5 0 0 1 9-3 5 5 0 0 1 9 3c-2 4.4-9 9-9 9z",
  bolt: "M13 2L4 14h7l-1 8 9-12h-7z",
  globe: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18",
  music: "M9 18V5l11-2v13M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM20 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z",
  funnel: "M3 5h18l-7 8v6l-4 2v-8z",
  up: "M6 15l6-6 6 6",   // the ^ of the active desktop's split button (UN-092)
};
const CHIP_ICONS = ["home", "briefcase", "user", "flask", "star", "book", "heart", "bolt", "globe", "music"];   // the server's list
const FACETS = ["families", "groups", "calendars", "categories"];
const FACET_TITLES = { families: "Projects — families", groups: "People — groups", calendars: "Calendar — sources", categories: "Documents — categories" };
const dsk = () => S && S.desktops;
// the one-click forks' names and hints, as the server gives them (S.desk_presets); an older server: the generic words
const presetOf = (k) => S?.desk_presets?.[k] || { work: { name: "Work", hint: "a copy showing only your work" },
  private: { name: "Private", hint: "a copy showing everything that is not work" } }[k];
const deskName = (id) => dsk()?.list.find((x) => x.id === id)?.name || id;
function dIcon(k) {   // drawn from the table above, never from user text
  const s = el("span", { class: "dicon" });
  s.innerHTML = `<svg viewBox="0 0 24 24" width="15" height="15" aria-hidden="true"><path d="${DESK_ICONS[k] || DESK_ICONS.home}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  return s;
}
async function deskApi(op, body) { const r = await api("/api/desktops/" + op, body); if (!r.ok) toast(r.error || "That did not work"); return r; }
const closeDeskPops = () => ["#deskmenu", "#deskpick", "#deskedit"].forEach((s) => { const e = $(s); if (e) e.hidden = true; });
const restricted = (f) => !!f && (FACETS.some((k) => f[k] !== null) || f.include.length > 0);
const describeFilter = (f) => FACETS.filter((k) => f[k] !== null).map((k) => `${FACET_TITLES[k].split(" — ")[0]}: ${f[k].join(", ") || "none"}`).join(" · ")
  + (f.include.length ? ` · ${f.include.length} sent here` : "");
function placeNear(box, e) {   // a popover near the mouse, inside the window and above the taskbar
  box.hidden = false;
  const w = box.offsetWidth, h = box.offsetHeight;
  box.style.left = Math.max(8, Math.min(e.clientX - 10, innerWidth - w - 8)) + "px";
  box.style.top = Math.max(8, Math.min(e.clientY - h - 8, innerHeight - 56 - h)) + "px";
}

function renderDesktops() {   // the chips at the far left of the taskbar, the active one lit; then + and the filter
  const d = dsk(), strip = $("#tb-desktops");
  if (!d || !strip) return;
  const verbs = (x) => `rename, copy, icon, filter${x.id === d.active ? ", reset layout" : ""}${x.default ? "" : ", delete"}`;
  const btn = (x) => el("button", { class: "chip" + (x.id === d.active ? " on" : ""), "data-desk": x.id,
    title: x.id === d.active ? `${x.name} — this desktop. ^ or right-click: ${verbs(x)}` : `switch to ${x.name}`,
    onclick: () => { if (x.id !== d.active) switchDesk(x.id); },
    oncontextmenu: (e) => { e.preventDefault(); deskMenu(e, x); } }, dIcon(x.icon), el("span", { text: x.name }));
  // UN-092: the active desktop is a split button "Mixed | ^" — the name as before, the ^ opens its menu with Reset layout
  const chip = (x) => (x.id !== d.active ? btn(x) : el("span", { class: "chipsplit" }, btn(x),
    el("button", { class: "chip-more", title: `${x.name}: ${verbs(x)}`, onclick: (e) => deskMenuToggle(e, x) }, dIcon("up"))));
  const on = restricted(d.filter);
  strip.replaceChildren(...d.list.map(chip),
    el("button", { class: "chip add", title: `a new desktop: a copy of this one, or a copy filtered to ${presetOf("work").name.toLowerCase()} or to private`, text: "+", onclick: (e) => deskMenu(e, null) }),
    el("button", { class: "chip funnel" + (on ? " on" : ""), title: on ? `this desktop's filter: ${describeFilter(d.filter)}` : "this desktop's filter: it shows everything",
      onclick: () => deskEditor() }, dIcon("funnel")));
}
async function switchDesk(id) {
  closeDeskPops();
  const r = await deskApi("switch", { id });
  if (r.ok) { await load(); toast(`Desktop: ${deskName(id)}`); }
}
async function forkDesk(body) {
  const r = await deskApi("fork", body);
  if (r.ok) { await load(); toast(`${deskName(r.id)} — a copy; switch back any time`); }
}
async function delDesk(btn, x, menu) {   // two clicks: the second deletes (the desktop's learning goes with it)
  if (!btn.dataset.sure) { btn.dataset.sure = "1"; btn.textContent = `Really delete ${x.name}?`; return; }
  menu.hidden = true;
  const r = await deskApi("delete", { id: x.id });
  if (r.ok) { await load(); toast(`${x.name} deleted`); }
}
function deskMenu(e, x) {   // right-click on a chip, its ^, or the + chip (x = null): the desktop's verbs
  closeDeskPops();
  const m = $("#deskmenu"), d = dsk(), cur = x || d.list.find((y) => y.id === d.active);
  const item = (text, fn, title) => el("button", { class: "dm", text, title, onclick: () => { m.hidden = true; fn(); } });
  const onIt = (fn) => async () => { if (cur.id !== d.active) await switchDesk(cur.id); fn(); };   // the editor edits the active desktop
  const items = x ? [item("Rename…", onIt(() => deskEditor(true))), item("Change icon…", () => iconPicker(e, x))] : [];
  items.push(item(x ? `Copy ${x.name}` : "Copy this desktop", () => forkDesk({ id: cur.id, name: cur.name + " copy", icon: cur.icon })),
    // the one-click forks (UN-079): the work preset under the name the server gives it (the overlay's work family, "Work")
    item(`Copy as ${presetOf("work").name} only`, () => forkDesk({ id: cur.id, preset: "work" }), presetOf("work").hint),
    item("Copy as private only", () => forkDesk({ id: cur.id, preset: "private" }), presetOf("private").hint),
    item("Filter…", onIt(() => deskEditor())));
  if (x && x.id === d.active) items.push(item("Reset layout", () => resetLayout(),   // UN-092: here since it left the top right
    `forget what ${x.name}'s layout learned — widths, heights, places, the mosaic — back to its default`));
  if (x) items.push(el("button", { class: "dm del", text: "Delete", disabled: x.default,
    title: x.default ? "the default desktop stays" : `forget ${x.name}: its layout, filter and what it learned`, onclick: (ev) => delDesk(ev.currentTarget, x, m) }));
  m.replaceChildren(el("div", { class: "dm-hd", text: x ? x.name : "New desktop" }), ...items);
  m.dataset.for = x ? x.id : "";
  placeNear(m, e);
}
function deskMenuToggle(e, x) {   // the active chip's ^: opens its menu, a second click closes it
  const m = $("#deskmenu");
  if (!m.hidden && m.dataset.for === x.id) { m.hidden = true; return; }
  deskMenu(e, x);
}
function iconPicker(e, x) {
  closeDeskPops();
  const m = $("#deskmenu");
  m.replaceChildren(el("div", { class: "dm-hd", text: `Icon for ${x.name}` }), el("div", { class: "de-icons" }, CHIP_ICONS.map((k) =>
    el("button", { class: "de-ic" + (k === x.icon ? " on" : ""), title: k, onclick: async () => { m.hidden = true; const r = await deskApi("icon", { id: x.id, icon: k }); if (r.ok) await load(); } }, dIcon(k)))));
  placeNear(m, e);
}

function deskPicker(e, item) {   // shift-click (Q-079-SHIFT): pick a desktop; the item is included there and it opens
  e.stopPropagation();   // the same click would otherwise close the picker it opens
  closeDeskPops();
  const d = dsk(), m = $("#deskpick"), others = d.list.filter((x) => x.id !== d.active), widget = item.kind === "widget";
  const after = (fn) => async () => { m.hidden = true; const r = await fn(); if (r.ok) { await load(); toast(widget ? `${item.name} copied onto ${deskName(dsk().active)}` : `${item.name} is on ${deskName(dsk().active)} now too`); } };
  const row = (x) => el("button", { class: "dm", "data-desk": x.id, onclick: after(() => widget ? deskApi("widget", { id: x.id, widget: item.id })
    : deskApi("include", { id: x.id, item: item.id, label: item.name })) }, dIcon(x.icon), el("span", { text: x.name }));
  m.replaceChildren(el("div", { class: "dm-hd", text: `${widget ? "Copy the widget" : "Send"} ${item.name} to…` }),
    ...(others.length ? others.map(row) : [el("p", { class: "dm-none", text: "No other desktop yet — the + at the far left of the taskbar makes one." })]),
    ...(item.kind === "project" ? [el("button", { class: "dm new", title: "a copy of this desktop filtered to the project's family, its people and its documents",
      onclick: after(() => deskApi("from-project", { project: item.name })) }, dIcon("flask"), el("span", { text: `New desktop based on ${item.name}` }))] : []));
  placeNear(m, e);
}

function deskEditor(focusName) {   // Q-079-FILTER: the active desktop's facets, ticked; what was sent here; its name
  closeDeskPops();
  const d = dsk(), x = d.list.find((y) => y.id === d.active), f = d.filter, K = d.facets, box = $("#deskedit");
  const again = async (r) => { if (r.ok) { await load(); deskEditor(); } };
  const save = (nf) => deskApi("filter", { id: x.id, filter: nf }).then(again);
  const name = el("input", { class: "de-name", value: x.name, maxlength: "40", title: "the desktop's name" });
  const rename = () => { const n = name.value.trim(); if (n && n !== x.name) deskApi("rename", { id: x.id, name: n }).then(again); };
  name.onkeydown = (ev) => { if (ev.key === "Enter") rename(); };
  name.onblur = rename;
  const inc = f.include.map((i) => el("span", { class: "de-inc", title: i }, el("span", { text: d.labels[i] || i.split(":").slice(1).join(":") }),
    el("button", { text: "×", title: "no longer sent here", onclick: () => deskApi("exclude", { id: x.id, item: i }).then(again) })));
  const w = presetOf("work").name.toLowerCase();
  const say = el("input", { class: "de-say", placeholder: `or say it: "only ${w}", "no ${w}", "private only", "only research"`,
    onkeydown: async (ev) => { if (ev.key === "Enter" && say.value.trim()) { const r = await api("/api/chat", { text: say.value.trim() }); toast(r.reply); say.value = ""; await load(); deskEditor(); } } });
  box.replaceChildren(el("button", { class: "ghost x", text: "close", onclick: () => (box.hidden = true) }),
    el("div", { class: "de-top" }, dIcon(x.icon), name, el("span", { class: "de-hint", text: "what this desktop shows" })),
    ...FACETS.map((k) => facetBox(k, f, K[k], save)),
    el("div", { class: "de-facet", "data-kind": "include" }, el("h6", {}, "Sent here by shift-click", el("span", { class: "de-n", text: String(f.include.length) })),
      el("div", { class: "de-opts" }, inc.length ? inc : el("span", { class: "de-none", text: "nothing yet — shift-click a project, person, document or appointment and pick this desktop" }))),
    say, el("p", { class: "de-note", text: "Appointments, tasks and documents that name a project follow the project's family. What was sent here shows even if the facets would hide it." }));
  box.hidden = false;
  if (focusName) { name.focus(); name.select(); }
}
function facetBox(kind, f, vals, save) {   // one facet: its known values as ticks; all ticked = no restriction
  const cur = f[kind], on = (id) => cur === null || cur.includes(id);
  const tick = (id, checked) => {
    const now = cur === null ? vals.map((v) => v.id) : [...cur], next = checked ? [...new Set([...now, id])] : now.filter((v) => v !== id);
    save({ ...f, [kind]: vals.every((v) => next.includes(v.id)) ? null : next });
  };
  return el("div", { class: "de-facet", "data-kind": kind },
    el("h6", {}, FACET_TITLES[kind], el("span", { class: "de-n", text: cur === null ? "all" : `${cur.length} of ${vals.length}` }),
      el("button", { class: "de-all", text: "all", title: "no restriction of this kind", onclick: () => save({ ...f, [kind]: null }) }),
      el("button", { class: "de-all", text: "none", title: "nothing of this kind, except what was sent here", onclick: () => save({ ...f, [kind]: [] }) })),
    el("div", { class: "de-opts" }, vals.length ? vals.map((v) => el("label", { class: "de-opt", title: v.text || v.label },
      el("input", { type: "checkbox", checked: on(v.id), onchange: (ev) => tick(v.id, ev.target.checked) }), el("span", { text: v.label })))
      : el("span", { class: "de-none", text: "nothing known of this kind" })));
}
document.addEventListener("click", (e) => { if (!e.target.closest("#deskmenu, #deskpick, #deskedit, #tb-desktops")) closeDeskPops(); });
document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeDeskPops(); });
