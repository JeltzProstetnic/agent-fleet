"use strict";
// The chat widget's header and its "+" (UN-093 CFG-1228, UN-090 CFG-1219) — the DOM half; static/chathead.js is the logic.
// The DEV UN-093: "when hovering on the coordinator, hide the word coordinator and use the space for the chrome bookmarks bar
// clone"; the DEV 2026-12-07: "the top favorites row should only show favicons, not the site names" and "use my bar order for
// now and include the folders" — on hover the header shows his Chrome bookmarks bar (aos/apps.py bookmarks()) as icons only,
// the name in the tooltip, in his order; a folder is a folder icon whose drop-down lists its items, sub-folders nested (they
// open in place); as many as the header holds, the rest under a ▾. A click opens the site as a tab of the docked browser
// (CFG-1328, dock-ui.js) — a chat tab of its own each time, never merged into an open one (CFG-1401, the DEV 2026-12-09: "the
// plus website ... should open a new tab, not merge websites into the same chrome pseudo tab. the favorites also"). The DEV
// UN-090 and 2026-12-07:
// "the plus website should just open a blank chrome page" — the "+" menu: Website (his new-tab page in the docked browser,
// at once), Project session… (a project's name), and the kinds still to come as placeholders. The DEV: "make the youtube button
// in the entertainment widget then also trigger a new youtube tab" — ytTab(). Loads before app.js and touches its globals
// (S, el, APPS, openTab, …) only when called.
const BM_FOLDER = '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M3 6.5A1.5 1.5 0 0 1 4.5 5h4.6l2 2h8.4' +
  'A1.5 1.5 0 0 1 21 8.5v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5z" fill="#e3c13b" opacity=".85"/></svg>';
const bmIcon = (f) => el("img", { src: f.icon ? `/api/icon/${f.id}.png` : WEB_GLOBE, alt: "" });
const bmFolderIcon = () => { const s = el("span", { class: "bmfi" }); s.innerHTML = BM_FOLDER; return s; };   // a constant, no user text
const bmCount = (items) => items.reduce((n, x) => n + (x.kind === "link" ? 1 : bmCount(x.items)), 0);
function chatHead() {   // the chat's header: "Coordinator", and his bookmarks bar that takes its place on hover
  return [el("span", { class: "ctitle", text: AREA_TITLES.chat }), favBar((url) => openSite(url))];
}
// CFG-1454 (the user 2026-12-11: "the normal website widget still missing the favorites in the title bar (should be equivalent to
// coordinator title bar)"): the same bar in every header that has a title and can show a website — the chat's, a chat widget's
// (CFG-1455), a Website widget's (CFG-1230) — the same reveal and the same height reserved (CFG-1372, h2.favhead in style.css).
// go(url): where a bookmark opens — the chat's docked browser, the chat widget's, the Website widget itself
function favBar(go) {
  const items = ChatHead.tree(APPS.favourites);
  const bar = el("span", { class: "bmbar" }, items.length ? items.map((x) => bmItem(x, go)) : el("span", { class: "bmnone", text: "no bookmarks found in Chrome" }));
  if (items.length) bar.append(el("button", { class: "bmmore", hidden: true, title: "more of your bookmarks", text: "▾",
    onclick: (e) => { e.stopPropagation(); bmMenu([...bar.querySelectorAll(":scope > .bmitem[hidden]")].map((b) => b._bm), e.currentTarget, go); } }));
  requestAnimationFrame(() => bar.closest("h2")?.addEventListener("mouseenter", () => bmFit(bar)));
  return bar;
}
function bmItem(x, go) {   // an icon only; the name (and the address) in the tooltip
  const b = x.kind === "link"
    ? el("button", { class: "bmitem bmlink", "data-url": x.fav.url, title: `${x.fav.name} — ${x.fav.url}`, "aria-label": x.fav.name,
      onclick: (e) => { e.stopPropagation(); touch(x.fav.id); go(x.fav.url); } }, bmIcon(x.fav))
    : el("button", { class: "bmitem bmfolder", "data-folder": x.name, title: `${x.name} — ${bmCount(x.items)} bookmark(s)`, "aria-label": x.name,
      onclick: (e) => { e.stopPropagation(); bmMenu(x.items, e.currentTarget, go); } }, bmFolderIcon());
  b._bm = x;
  return b;
}
function bmFit(bar) {   // on hover: as many as the header holds, in his order; the rest under the ▾
  const items = [...bar.querySelectorAll(":scope > .bmitem")], more = bar.querySelector(":scope > .bmmore");
  if (!more) return;
  items.forEach((b) => { b.hidden = false; });
  more.hidden = true;
  if (bar.scrollWidth <= bar.clientWidth) return;
  const gap = parseFloat(getComputedStyle(bar).columnGap) || 0;
  const n = Dock.fit(items.map((b) => b.getBoundingClientRect().width + gap), bar.clientWidth, 26 + gap);
  items.slice(n).forEach((b) => { b.hidden = true; });
  more.hidden = false;
}
function bmRows(items, go) {   // a folder's items: links open (where its bar's go says), sub-folders open in place (nested)
  return items.map((x) => {
    if (x.kind === "link") return el("button", { class: "dm bmrow", "data-url": x.fav.url, title: x.fav.url,
      onclick: (e) => { e.stopPropagation(); bmClose(); touch(x.fav.id); go(x.fav.url); } }, bmIcon(x.fav), el("span", { text: x.fav.name }));
    const sub = el("div", { class: "bmsub", hidden: true }, bmRows(x.items, go)), arr = el("span", { class: "arr", text: " ▸" });
    const row = el("button", { class: "dm bmrow bmf", "data-folder": x.name,
      onclick: (e) => { e.stopPropagation(); sub.hidden = !sub.hidden; arr.textContent = sub.hidden ? " ▸" : " ▾"; } }, bmFolderIcon(), el("span", { text: x.name }), arr);
    return [row, sub];
  });
}
function bmMenu(items, anchor, go = (url) => openSite(url)) {   // under its icon; the bar stays up while it is open
  let m = $("#bmmenu");
  if (!m) { m = el("div", { id: "bmmenu", class: "dmenu bmmenu", hidden: true }); document.body.append(m); }
  if (!m.hidden && m._anchor === anchor) return bmClose();
  m._anchor = anchor;
  m.replaceChildren(...bmRows(items, go).flat());
  m.hidden = false;
  anchor.closest("h2")?.classList.add("bm-open");
  const r = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
  dockSync();   // the docked browser under it steps aside (CFG-1328)
}
function bmClose() {
  const m = $("#bmmenu");
  if (m) m.hidden = true;
  document.querySelectorAll("h2.bm-open").forEach((h) => h.classList.remove("bm-open"));
}
document.addEventListener("click", (e) => { const m = $("#bmmenu"); if (m && !m.hidden && !m.contains(e.target)) bmClose(); });

// the "+" right of the last tab (UN-090) — of the chat, or of a chat widget (where: its key, CFG-1455): a website there, a project's
// session there; one he opened himself elsewhere asks first (chatw-ui.js askSecond). CFG-1715 (UN-140): a browser widget's "+" too
// (where: its pane key) — every "+" offers the same items in the same order (plusmenu.js); in a browser widget a website opens there
// as before, anything else first makes it the chat widget it then is, in its place with its websites (panes-ui.js browserToChat)
// CFG-1469 (the user 2026-12-12: "plus must have a menu item 'office document' with calc and writer etc as submenu entries"): a new
// blank document of that kind — since CFG-1507 C3 in the embedded office (office-ui.js officeNew → officedocs-ui.js odocNew): its
// name and folder are asked first (Q-1507-NAME), and a browser widget becomes the chat widget it then is only once the document is
// coming (CFG-1715) — so `where` goes as it is, not through `at`. → [the item, its kinds below it]
function plusOffice(close, where) {
  const sub = el("div", { class: "dm-sub", "data-kind": "office-kinds", hidden: true }, [["writer", "Writer"], ["calc", "Calc"], ["impress", "Impress"], ["draw", "Draw"]].map(([k, label]) =>
    el("button", { class: "dm sub", "data-kind": "office-" + k, title: `a new ${label} document in the embedded office, here — its name and folder first`,
      onclick: (e) => { e.stopPropagation(); close(); officeNew(k, where); } }, label)));
  const office = el("button", { class: "dm", "data-kind": "office", title: "a new document in the embedded office, here — Writer, Calc, Impress or Draw",
    onclick: (e) => { e.stopPropagation(); sub.hidden = !sub.hidden; office.classList.toggle("open", !sub.hidden); } }, "Office document", el("span", { class: "dm-more", text: "▸" }));
  return [office, sub];
}
function newTabMenu(anchor, where = "chat") {
  const m = $("#tabmenu"), close = () => { m.hidden = true; };
  if (!m.hidden && m._anchor === anchor) return close();
  m._anchor = anchor;
  const kind = PlusMenu.kindOf(where, S.panes) || "chat";
  const at = (item) => (PlusMenu.route(item, kind) === "convert" ? browserToChat(where) : Promise.resolve(where));   // the place it opens in
  const projects = (S.items.projects || []).map((p) => p.name);
  const field = (kind, label, placeholder, go, extra) => {
    const inp = el("input", { class: "nt-in", "data-kind": kind, placeholder, autocomplete: "off", spellcheck: "false",
      list: extra ? "nt-projects" : null,
      onkeydown: async (e) => {
        if (e.key === "Escape") return close();
        if (e.key !== "Enter" || !inp.value.trim()) return;
        e.preventDefault();
        if (await go(inp.value.trim())) close();
      } });
    return el("label", { class: "nt-row", "data-kind": kind }, el("span", { class: "nt-lbl", text: label }), inp, extra);
  };
  const session = (v) => {   // a project's session tab, by its name (any case)
    const p = projects.find((n) => n.toLowerCase() === v.toLowerCase());
    if (!p) { toast(`No project called "${v}"`); return false; }
    close();
    // a browser widget: the question first (open elsewhere already?), then the chat widget it becomes, the tab in it — asked once
    if (kind === "browser") askSecond(p, where).then(async (yes) => { const w = yes ? await at("session") : null; if (w) chatwOpen(w, p, true); });
    else if (where !== "chat") chatwOpen(where, p);
    else if (p === S.coordinator || tabs.includes(p)) openTab(p, true);   // the chat's own already: shown
    else askSecond(p, "chat").then((yes) => { if (yes) openTab(p, true); });   // open in a chat widget or a pane: asked first (CFG-1455)
    return true;
  };
  // the DEV: "the plus website should just open a blank chrome page" — his new-tab page in the docked browser, at once
  const website = el("button", { class: "dm", "data-kind": "website", title: "a blank Chrome tab in the docked browser",
    onclick: (e) => { e.stopPropagation(); close(); openBlank(where === "chat" ? undefined : where); } }, "Website");
  const rows = { website, office: plusOffice(close, where),
    session: field("session", "Project session…", "a project's name", session,
      el("datalist", { id: "nt-projects" }, projects.map((n) => el("option", { value: n })))),
    nyi: Nyi.GROUPS.newTab.map((k) => nyi(k, { class: "dm", then: close })),
    // CFG-1713 (Q-1713-FILE): a new, empty scratchpad here — in the shown session's project, else ~/scratchpads (pad-ui.js padNew)
    scratchpad: el("button", { class: "dm", "data-kind": "scratchpad", title: "a new, empty text file as a scratchpad tab here — in this session's project, else in ~/scratchpads",
      onclick: (e) => { e.stopPropagation(); close(); at("scratchpad").then((w) => w && padNew(w)); } }, "Scratchpad") };
  m.replaceChildren(el("div", { class: "dm-hd", text: "New tab" }), ...PlusMenu.items(kind).flatMap((k) => rows[k]));
  m.hidden = false;
  const r = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
  m.querySelector("input").focus();
  dockSync();   // a docked website's window under it steps aside (CFG-1328)
}

// The Entertainment widget's YouTube button: YouTube in the docked browser (the DEV 2026-12-07: "a bookmark, '+' Website and the
// YouTube button add a tab to it"); since CFG-1401 each its own chat tab, like a bookmark and "+" › Website — and since its
// part 2 a docked window of its own (dock-ui.js). Shift-click keeps the old way: the saved YouTube tabs on the stage above the chat.
const ytTab = () => openSite("https://www.youtube.com/");
