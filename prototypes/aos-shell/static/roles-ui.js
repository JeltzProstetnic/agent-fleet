"use strict";
// CFG-1715 S2/S3, CFG-1741 (the owner 2026-12-24, verbatim: "documents and programs should open in the centrt widget … we need a
// flag for multi chat windows, no a label … the left and right ones are agents, right one is curerntly stil special but should no
// longer be … new agent windows open in the less crowded chat tab of any agents tabs"; Q-1715-ROLE "Widget ▾ menu"): the page's
// half of the widget roles. Every widget that holds tabs — the chat, a chat widget, a browser widget — carries a ▾ in its header
// tools: Presentation (documents and programs open here) or Agents (new agent chats open here), the current one checked; one
// presentation widget per desktop, so picking Presentation moves the flag (POST /api/role, aos/roles.py) and Agents is greyed on
// the presentation widget itself. static/roles.js is the pure half. Loads after chatw-ui.js and dock-ui.js; touches app.js's
// globals (S, api, render, toast, tabs, homeAway) only when called.
const ROLE_LABEL = { presentation: "Presentation", agents: "Agents" };
const ROLE_HINT = { presentation: "documents and programs open in this widget", agents: "new agent chats open in the least crowded agents widget" };

// the widgets of this desktop that take a role: the chat, the chat widgets, the browser widgets
const roleWidgets = () => ["chat", ...chatwIds(), ...dockPaneKeys()];
// the presentation widget: his flag while it is on the desk, else the largest browser widget (Dock.central), else null
const presentationOf = () => Roles.presentation(S && S.roles ? S.roles.presentation : null, roleWidgets(),
  dockPaneKeys().length ? dockCentral() : null);

// Q-1715-MARK: the presentation widget's small screen mark in its header, always visible (outside the hover-only tools); null elsewhere
function roleMark(key) {
  const m = Roles.mark(key, presentationOf());
  return m ? el("span", { class: "wmark", "data-w": key, text: m.text, title: m.title }) : null;
}
function roleButton(key) {   // the widget's ▾ (its header tools): the role menu
  return el("button", { class: "mini wrole", "data-w": key, text: "▾", title: "this widget's role — Presentation or Agents",
    onclick: (e) => { e.stopPropagation(); roleMenu(e.currentTarget, key); } });
}
function roleMenu(anchor, key) {
  const m = $("#rolemenu");
  if (!m.hidden && m._anchor === anchor) { m.hidden = true; return; }
  m._anchor = anchor;
  const rows = Roles.menu(key, presentationOf()).map((r) => el("button", { class: "dm" + (r.on ? " on" : ""), "data-role": r.role,
    disabled: r.disabled || null, title: r.disabled ? "make another widget the presentation widget to move the flag" : ROLE_HINT[r.role],
    onclick: (e) => { e.stopPropagation(); m.hidden = true; if (!r.on) roleSet(key, r.role); } }, (r.on ? "✓ " : "  ") + ROLE_LABEL[r.role]));
  m.replaceChildren(el("div", { class: "dm-hd", text: "Role" }), ...rows);
  m.hidden = false;
  const b = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(b.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${b.bottom + 6}px`;
  dockSync();   // a docked window under it steps aside (CFG-1328)
}
document.addEventListener("click", (e) => { const m = $("#rolemenu"); if (m && !m.hidden && !m.contains(e.target)) m.hidden = true; });
async function roleSet(key, role) {
  let r;
  try { r = await api("/api/role", { id: key, role }); } catch { r = { ok: false, error: "AFOS did not answer" }; }
  if (!r || !r.ok) return toast((r && r.error) || "The role could not be set", 4500);
  S.roles = { presentation: r.presentation };
  render();
}

// CFG-1715 S3: where a NEW agent chat opens — the agents widget (the chat or a chat widget, never the presentation widget) with
// the fewest tabs, a tie the leftmost; null: none (today's place, the chat). The chat's tabs are the ones its row shows — Home,
// his tabs and the automatic ones of live sessions (CFG-1333)
const chatRowTabs = () => [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].filter((b) => !b.closest(".area.chatw")).length;
function agentsPlace() {
  const left = (k) => { const n = document.querySelector(`#desk .area[data-w='${k}']`), b = n && n.getBoundingClientRect(); return b && b.width ? b.left : null; };
  const cands = [{ id: "chat", n: chatRowTabs(), left: left("chat") },
    ...chatwIds().map((k) => ({ id: k, n: chatwRec(k).tabs.length, left: left(k) }))];
  return Roles.agentsTarget(cands, presentationOf());
}
// a place the server named that this page has not drawn yet (a browser widget it made a chat widget for a document): drawn first.
// was: that browser widget (Q-1715-DOCOPEN "Becomes a tab beside it") — its websites' windows are the chat widget's now, the same
// windows renamed, never closed or reopened; the widget is shown with its websites as its tab, the document opens beside them
async function placeReady(place, was) {
  if (typeof place !== "string" || !isChatW(place)) return place;
  if (typeof was === "string" && was !== place) dockRename(was, place);
  if (chatwIds().includes(place)) return place;
  S.chatw = { ...(S.chatw || {}), [place]: PlusMenu.asChat() };   // drawn at once as the chat widget it is now; load() brings the server's
  await load();
  await dockTabsLoad(true);
  return place;
}
