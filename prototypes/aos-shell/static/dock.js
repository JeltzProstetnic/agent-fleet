"use strict";
// The docked browser on the page (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07) — the pure half; static/dock-ui.js draws it,
// aos/dock.py relays, the afos-hands extension places the windows. A normal Chrome window — tab strip, address bar, bookmarks
// bar — docked over the chat's content area; in AFOS the browser is one chat tab (TAB), and the docked windows are mirrored
// as website buttons in the chat's tab row: since CFG-1401 one per website AFOS opened, never merged by site, and since its
// part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab") each a Chrome window of its own whose tab strip holds the pages that
// site opened (buttons()); as many as fit, the rest under an overflow ▾ ("open tabs show up to a certain number"). Where a
// window goes is the extension's business (extension/afos-hands/geom.js): the page sends CSS pixels — the slot, and AFOS's
// area between its bars where a pseudo-maximized one goes (CFG-1409, area()).
// Loaded as a classic script (global `Dock`) and required by node for tests/dock.test.mjs.
const Dock = (() => {
  const TAB = "web:dock";
  const MIN = 80;   // a slot narrower or lower than this is no place for a browser
  const isDock = (k) => k === TAB;
  const isLegacy = (k) => typeof k === "string" && /^site-\d+$/.test(k);   // the first build's one-window-per-site tabs
  const overlap = (a, b) => a.width > 0 && a.height > 0 && b.width > 0 && b.height > 0 &&
    a.left < b.left + b.width && b.left < a.left + a.width && a.top < b.top + b.height && b.top < a.top + a.height;
  const covered = (slot, rects) => (rects || []).some((r) => overlap(slot, r));
  // → { show: the window must be on the screen (placed, restored); hide: take it off (minimize) }
  const room = (visible, over, slot) => !!visible && !over && !!slot && slot.width >= MIN && slot.height >= MIN;
  function plan({ active, visible, slot, covered: over, shown }) {
    const show = isDock(active) && room(visible, over, slot);
    return { show, hide: !show && !!shown };
  }
  // docked LibreOffice documents (CFG-1348): each its own window, its own chat tab "office:<key>" → { show: key | null, hide }
  const isDoc = (k) => typeof k === "string" && /^office:lo-\d+$/.test(k);
  const docKey = (k) => (isDoc(k) ? k.slice(7) : null);
  function planDoc({ active, visible, slot, covered: over, shown }) {
    const show = isDoc(active) && room(visible, over, slot) ? docKey(active) : null;
    return { show, hide: shown && shown !== show ? [shown] : [] };
  }
  // CFG-1469 (the documents in EVERY place at once — the chat and each chat widget whose tab is a document, CFG-1455): places
  // [{key, active, slot, covered}], shown {doc key: place} → { show: [{doc, place}] (the first place a document is active in),
  // hide: the documents shown before that no place shows now or whose place has no room }
  function planDocs({ places, visible, shown }) {
    const show = [];
    for (const p of places || []) {
      const d = docKey(p.active);
      if (d && room(visible, !!p.covered, p.slot) && !show.some((s) => s.doc === d)) show.push({ doc: d, place: p.key });
    }
    return { show, hide: Object.keys(shown || {}).filter((d) => !show.some((s) => s.doc === d)) };
  }
  // the registrable domain: the last two labels, three under a second-level registry (co.uk, gv.at, com.au …); IPs and
  // single-label hosts (localhost) whole; nothing for his new-tab page or any non-web address. A file AFOS serves itself for a
  // session's open (CFG-1474, /open/<id>/<name>): the file's name — its button would otherwise read "127"
  const SLD = new Set(["co", "com", "net", "org", "ac", "gv", "gov", "edu", "or", "ne", "go"]);
  function site(url) {
    let h;
    try {
      const u = new URL(url);
      if (!/^https?:$/.test(u.protocol)) return "";
      const m = /^\/open\/[^/]+\/([^/]+)$/.exec(u.pathname);
      if (m) { try { return decodeURIComponent(m[1]); } catch { return m[1]; } }
      h = u.hostname.toLowerCase();
    } catch { return ""; }
    if (/^[\d.]+$/.test(h) || h.includes(":") || !h.includes(".")) return h;
    const p = h.split(".");
    const n = p.length >= 3 && p[p.length - 1].length === 2 && SLD.has(p[p.length - 2]) ? 3 : 2;
    return p.slice(-n).join(".");
  }
  // CFG-1401 (the DEV 2026-12-09: "the plus website in the top row of the coordinator menu should open a new tab, not merge websites
  // into the same chrome pseudo tab. the favorites also. chrome has its own control for sub-tabs"; part 2, Q-1401-WINDOWS "One
  // window per AFOS tab"): every website AFOS opens ("+" › Website, a bookmark, the YouTube button) is a docked Chrome window of
  // its own, and each docked window is one chat tab — never merged by site. What a site opened itself, or he opened there with
  // Chrome's own "+", is a tab of that window: Chrome's tab strip is its control, so it has no button of its own. key = the
  // window; label = the site of its first tab (the page AFOS opened); pick = its active tab (Chrome's strip decides which
  // sub-tab is in front); active = it is the window AFOS shows; max = it is pseudo-maximized (CFG-1409).
  const isWin = (w) => !!w && (w.id === null || Number.isInteger(w.id)) && Array.isArray(w.tabs) && w.tabs.length > 0;
  function buttons(wins, current) {
    return (Array.isArray(wins) ? wins : []).filter(isWin).map((w) => {
      const s = site(w.tabs[0].url), act = w.tabs.find((t) => t.active) || w.tabs[0];
      return { key: w.id, site: s, label: s || "New tab", tabs: w.tabs, pick: act.id, active: current != null && w.id === current, max: w.max === true };
    });
  }
  // the docked windows of the server's mirror (GET /api/dock); a mirror of the one-window extension (before 0.10, no `windows`):
  // its tabs are one window — and so are tabs beside an empty windows list (CFG-1440: an older mirror laid over a newer one)
  function windows(v) {
    if (v && Array.isArray(v.windows) && (v.windows.length || !(Array.isArray(v.tabs) && v.tabs.length))) return v.windows.filter(isWin);
    const tabs = v && Array.isArray(v.tabs) ? v.tabs : [];
    return tabs.length ? [{ id: null, tabs }] : [];
  }
  const winOf = (wins, current) => (Array.isArray(wins) ? wins : []).find((w) => w && w.id === current) || null;
  // the page he looks at: the active tab of the window AFOS shows (a chat line typed below it names it); the one-window mirror:
  // its active tab
  function activeOf(wins, current) {
    const w = winOf(wins, current);
    return w && Array.isArray(w.tabs) ? w.tabs.find((t) => t.active) || null : null;
  }
  const maxed = (wins, current) => current != null && winOf(wins, current)?.max === true;
  // CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"; "web pages
  // should NOT move between layout elements except if dragged by the user"; "we need to keep track of which website was opened in
  // which widget, taking into account the possibility of multiple browser widgets and multiple chat widgets and on a fresh start
  // we need to reconstruct what was open where it was open"): every docked window has a home the server keeps — a desktop and a
  // place there: the chat ("chat") or one of its browser widgets (a pane key). places(): this desktop's windows by place — keys:
  // the places on the desk now; a window of another desktop, or of a widget that is not on the desk, is in none. No home (an
  // older server; the one-window mirror before 0.10): the chat, where every website lived then.
  function places(wins, desk, keys) {
    const out = Object.fromEntries((Array.isArray(keys) ? keys : ["chat"]).map((k) => [k, []]));
    for (const w of Array.isArray(wins) ? wins : []) {
      if (!isWin(w)) continue;
      const h = w.home && typeof w.home.place === "string" ? w.home : null;
      if (h && desk != null && h.desk !== desk) continue;
      const k = h ? h.place : "chat";
      if (out[k]) out[k].push(w);
    }
    return out;
  }
  // which a place shows: the one he clicked there last (never undone by a look at the mirror from before his click), else its
  // front (the server's: the one it showed last — a live window, or a sleeping website to reopen after a fresh start), else its
  // newest live one, else its newest sleeping one; null: none (the place shows its launcher). → {win} | {sleeper} | null
  // CFG-1753 (Q-1753-BG): a background website a session parked (bg) is never picked — it waits for his click on its button
  function pick(list, last, sleepers) {
    const ws = Array.isArray(list) ? list : [], zs = (Array.isArray(sleepers) ? sleepers : []).filter((z) => !(z && z.bg === true));
    const by = last == null ? null : ws.find((w) => w.id === last);
    if (by) return { win: by };
    const f = ws.find((w) => w.front === true);
    if (f) return { win: f };
    const zf = zs.find((z) => z && z.front === true);
    if (zf) return { sleeper: zf };
    if (ws.length) return { win: ws.at(-1) };
    return zs.length ? { sleeper: zs.at(-1) } : null;
  }
  // CFG-1808 (the owner 2026-12-29: "take back it's old windows after a crash or new windows started from the already pseudo-embedded
  // browser, just not hide them"; "Always inside it's source widget"): the windows the server took back (taken: a number that
  // grows) that this page has not shown yet (seen: window → the mark it acted on), on this desktop in a place it has, oldest
  // first — each is shown in its widget as his click there would be, so the last one taken is what a widget shows
  function takenBack(wins, seen, desk, keys) {
    const ks = Array.isArray(keys) ? keys : ["chat"], s = seen instanceof Map ? seen : new Map(), out = [];
    for (const w of Array.isArray(wins) ? wins : []) {
      if (!isWin(w) || !Number.isInteger(w.taken) || s.get(w.id) === w.taken) continue;
      const h = w.home && typeof w.home.place === "string" ? w.home : null;
      if (h && desk != null && h.desk !== desk) continue;
      const place = h ? h.place : "chat";
      if (ks.includes(place)) out.push({ win: w.id, place, taken: w.taken });
    }
    return out.sort((a, b) => a.taken - b.taken);
  }
  // a slot that can take a docked window: big enough, the page visible, nothing of AFOS's over it
  const hasRoom = ({ slot, visible, covered: over }) => room(visible, over, slot);
  // the whole screen at once: every place with room shows its pick (a live window) — all of them side by side; a window this page
  // shows that no place shows now is hidden; a sleeping website that is ready (Chrome did not bring it back) is reopened in its
  // place. places: [{key, room, pick}]; shown: the windows this page shows now
  function planAll({ places: ps, shown }) {
    const show = [], restore = [];
    for (const p of Array.isArray(ps) ? ps : []) {
      if (!p || !p.room || !p.pick) continue;
      if (p.pick.win && p.pick.win.id != null) show.push({ win: p.pick.win.id, place: p.key });
      else if (p.pick.sleeper && p.pick.sleeper.ready === true && p.pick.sleeper.bg !== true) restore.push({ key: p.pick.sleeper.key, place: p.key });
    }
    const on = new Set(show.map((s) => s.win));
    return { show, hide: (Array.isArray(shown) ? shown : []).filter((w) => !on.has(w)), restore };
  }
  // CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos, so
  // that only top and bottom bar remain visible"): AFOS's area between its top bar (bar: its rect, or null when not shown) and
  // its bottom bar (foot), the page's full width, in CSS px — where a pseudo-maximized docked window goes; null when no room
  function area(bar, foot, inner) {
    if (!inner || !Number.isFinite(inner.width) || !Number.isFinite(inner.height)) return null;
    const top = bar && Number.isFinite(bar.bottom) ? Math.max(0, bar.bottom) : 0;
    const bottom = foot && Number.isFinite(foot.top) ? Math.min(inner.height, foot.top) : inner.height;
    return bottom - top >= MIN && inner.width >= MIN ? { left: 0, top, width: inner.width, height: bottom - top } : null;
  }
  // Q-1328-11: the tab of a website button the fleet's hands are stopped in (the server's list of tab ids) — the one he looks
  // at first — or null: its button carries the red "stopped" mark and the Resume for that tab
  function stoppedTab(g, stopped) {
    if (!g || !Array.isArray(stopped)) return null;
    const hit = g.tabs.filter((t) => stopped.includes(t.id));
    return hit.length ? (hit.find((t) => t.active) || hit[0]).id : null;
  }
  // how many buttons of these widths fit into avail px; when not all do, the overflow ▾ (more px) needs its room too
  function fit(widths, avail, more = 0) {
    const all = widths.reduce((a, w) => a + w, 0);
    if (all <= avail) return widths.length;
    let n = 0, used = 0;
    while (n < widths.length && used + widths[n] <= avail - more) used += widths[n++];
    return n;
  }
  // the page's request queue (dockPost): a newer show of a window replaces one of the SAME window still waiting (a window dragged
  // across the screen — CFG-1449: never another place's) — and goes to the END, after whatever was queued since. CFG-1628: it used
  // to take the waiting one's place, so show · hide · show became show · hide on the server — the window hidden while the page
  // counted it shown, and nothing asked again until a menu opened and closed. → a new array; the given one is left as it was
  function enqueue(queue, item) {
    const b = item.body, same = (q) => q.path === item.path && q.body.op === "show" && b.op === "show" && q.body.tab === undefined &&
      q.body.key === b.key && q.body.win === b.win;
    return [...queue.filter((q) => !same(q)), item];
  }
  // CFG-1676 (the user 2026-12-22: "screenshot only the browser, not the page within. the page within becomes a symbol or something
  // on widget background color, the browser controls and title bar etc appear to stay"; Q-1676-FRAME "Drawn frame"): while a
  // place's live window steps aside ONLY because something of AFOS covers it, AFOS draws its frame there from the mirror — never a
  // capture. → null (no frame: not covered, the page hidden, no room, no live window) | { win, max, tabs [{id, url, title,
  // active}], url, pre, host, rest } — the address split as Chrome shows it: the scheme only when not https, the host apart
  // (emphasised), a bare "/" dropped; a non-web address whole in rest
  function address(url) {
    if (!url) return { pre: "", host: "", rest: "" };
    let u;
    try { u = new URL(url); } catch { return { pre: "", host: "", rest: url }; }
    if (!/^https?:$/.test(u.protocol)) return { pre: "", host: "", rest: url };
    const path = u.pathname === "/" ? "" : u.pathname;
    return { pre: u.protocol === "https:" ? "" : "http://", host: u.host, rest: path + u.search + u.hash };
  }
  function frame({ win, covered: over, visible, slot } = {}) {
    if (!over || !room(visible, false, slot) || !isWin(win)) return null;
    const act = win.tabs.find((t) => t && t.active) || win.tabs[0];
    const tabs = win.tabs.map((t) => ({ id: t.id, url: t.url || "", title: (t.title || "").trim() || site(t.url) || "New Tab", active: t === act }));
    return { win: win.id, max: win.max === true, tabs, url: act.url || "", ...address(act.url) };
  }
  // CFG-1689 (the user 2026-12-22: "the central website/bhrowser widget. thats the presentation surface of the mixed desktop"): of
  // the desktop's browser widgets (keys, in order), the one review content and the Z8 browser go to — the largest on the screen
  // (areas: {key: px²}, the ones measured), a tie or nothing measured: the first; none: null
  function central(keys, areas) {
    const ks = Array.isArray(keys) ? keys : [], a = areas || {};
    let best = ks.length ? ks[0] : null;
    for (const k of ks) if ((Number(a[k]) || 0) > (Number(a[best]) || 0)) best = k;
    return best;
  }
  return { TAB, isDock, isLegacy, covered, plan, site, buttons, windows, activeOf, maxed, area, fit, isDoc, docKey, planDoc, planDocs, stoppedTab,
    places, pick, takenBack, hasRoom, planAll, enqueue, frame, central };
})();
if (typeof module !== "undefined") module.exports = Dock;
