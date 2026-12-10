"use strict";
// The calendar's 'now' markers on the page (CFG-1374) — static/calnow.js decides, this draws them on the week and the month
// app.js builds (weekView, monthView hand their fresh grid to calNowApply before it is on the page, and a timer for each next
// whole minute keeps them moving with the clock — CFG-1392, below): the line at the current time in today's week column and in today's month square, today's square,
// the next meeting lit from 30 min before its start until its planned end, blinking hard from 3 min before to 3 min after its
// start — until AFOS sees him join it. What AFOS can see of a join (CalNow.joinedBy):
//   - a call link (Teams, Meet, Zoom, Jitsi, Webex, WhatsApp call …) clicked anywhere in AFOS — a capture listener, so no
//     handler of the page can swallow it first;
//   - a call tab in the docked browser (CFG-1328: S.dock.tabs, the extension's mirror, polled every 2 s by dock-ui.js) that
//     appeared from 30 min before the start;
//   - a call app's window in the taskbar mirror (APPS.running, polled every 20 s by app.js: process name, main window title)
//     titled with the meeting or as a meeting window, appeared from 30 min before the start.
// A join is remembered for this page only (a reload forgets a clicked link; a call tab or window counts again).
// app.js's globals (CAL, S, APPS, pollRender) are read defensively: this file loads before app.js (tests/loadorder.check.mjs).
const CALNOW = { joined: new Set(), by: {}, links: [], tabSeen: new Map(), winSeen: new Map(), redrawAt: 0 };

function calNowGet(f, dflt) { try { return f() ?? dflt; } catch { return dflt; } }

function calNowLink(e) {   // a call link clicked in AFOS: what it was and when
  const a = e.target && e.target.closest ? e.target.closest("a[href]") : null;
  if (!a || !CalNow.isCallUrl(a.href)) return;
  CALNOW.links = [...CALNOW.links, { url: a.href, at: Date.now() }].slice(-20);
  calNowApply();
}
document.addEventListener("click", calNowLink, true);
document.addEventListener("auxclick", calNowLink, true);

function calNowSignals(now) {   // the docked browser's tabs and the taskbar's windows, each with the time it was first seen
  const SEP = "\u0001";
  const tabs = calNowGet(() => S.dock.tabs, []).filter((t) => t && CalNow.isCallUrl(t.url));
  CALNOW.tabSeen = CalNow.seen(CALNOW.tabSeen, tabs.map((t) => t.id + SEP + t.url), now);
  const wins = calNowGet(() => APPS.running, []).filter((w) => w && w.title);
  CALNOW.winSeen = CalNow.seen(CALNOW.winSeen, wins.map((w) => [w.id || "", w.name || "", w.title].join(SEP)), now);
  return { links: CALNOW.links,
    tabs: [...CALNOW.tabSeen].map(([k, seen]) => ({ url: k.split(SEP)[1], seen })),
    windows: [...CALNOW.winSeen].map(([k, seen]) => { const [, name, title] = k.split(SEP); return { name, title, seen }; }) };
}

function calNowState(now) {
  const days = calNowGet(() => CAL.days, []), sig = calNowSignals(now);
  let st = CalNow.state(now, days, CALNOW.joined);
  let more = false;
  for (const m of st.lit) {
    const by = m.joined ? null : CalNow.joinedBy(m, sig);
    if (by) { CALNOW.joined.add(m.id); CALNOW.by[m.id] = by; more = true; }
  }
  if (more) st = CalNow.state(now, days, CALNOW.joined);
  return st;
}

const calNowAll = (root, sel) => [...(root.matches && root.matches(sel) ? [root] : []), ...root.querySelectorAll(sel)];
function calNowLine(host, top) {   // the 'now' line inside host at top % (null: none)
  let line = host.querySelector(":scope > .cn-line");
  if (top == null) { if (line) line.remove(); return; }
  if (!line) { line = document.createElement("div"); line.className = "cn-line"; host.append(line); }
  const t = top.toFixed(2) + "%";
  if (line.style.top !== t) line.style.top = t;
}

// draw the markers into root (the document, or a grid app.js just built); returns root
function calNowApply(root = document) {
  const now = Date.now(), st = calNowState(now), lit = new Map(st.lit.map((m) => [m.id, m]));
  // the lines move once a minute (CFG-1392): at the second they moved by a fraction of a pixel and were redrawn every tick
  const minute = Math.floor(st.minute);
  let stale = false;
  for (const cols of calNowAll(root, ".wkcols")) {
    const h0 = +cols.dataset.h0, h1 = +cols.dataset.h1, ok = h1 > h0;
    if (ok && cols.style.getPropertyValue("--hours") !== String(h1 - h0)) cols.style.setProperty("--hours", String(h1 - h0));   // the hour lines
    const colEls = [...cols.querySelectorAll(":scope > .wkcol[data-date]")];
    if (colEls.length && colEls[0].dataset.date < st.today) stale = true;   // drawn before midnight: today is the first column
    for (const col of colEls) {
      const today = col.dataset.date === st.today, body = col.querySelector(":scope > .wkbody");
      col.classList.toggle("today", today);
      const p = today && ok ? CalNow.weekPos(minute, h0, h1) : null;
      if (today && ok && p == null) stale = true;   // the time left the drawn hours: draw the week again with it inside
      if (body) calNowLine(body, p);
    }
    for (const e of cols.querySelectorAll(".wkev[data-id]")) {
      const m = lit.get(e.dataset.id);
      e.classList.toggle("cn-lit", !!m);
      e.classList.toggle("cn-blink", !!m && m.blink);
      e.classList.toggle("cn-joined", !!m && m.joined);
    }
  }
  for (const g of calNowAll(root, ".mgrid")) for (const c of g.querySelectorAll(":scope > .mcell[data-date]")) {
    const today = c.dataset.date === st.today;
    c.classList.toggle("today", today);
    c.classList.toggle("past", c.dataset.date < st.today);
    calNowLine(c, today ? CalNow.dayPos(minute) : null);
  }
  // after midnight, or when the time left the drawn hours: What's next drawn again — that widget only, never the desk (CFG-1392)
  if (stale && root === document && now - CALNOW.redrawAt > 60e3 && typeof nextRefresh === "function") { CALNOW.redrawAt = now; nextRefresh(); }
  setTimeout(calNowSchedule);   // a grid app.js just built is on the page by then
  return root;
}
// CFG-1392 (the DEV 2026-12-09: "and the calendar every second???"): no tick. Everything the markers show changes on a whole
// minute — the line moves once a minute, and a meeting lights up (30 min before), starts and stops blinking (3 min before
// and after its start) and goes out (its end) at whole minutes, because the agenda's times are HH:MM — so one timer for the
// next whole minute, and none while no week or month is on the page (the next one drawn starts it). The blinking itself is a
// CSS animation (.cn-blink). A join is looked at when it can happen: a click (calNowLink), the docked browser's tabs changing
// (dock-ui.js dockTabsLoad), the taskbar's windows changing (app.js loadApps). Hidden: no timer; shown again, at once.
let calNowTimer = 0;
function calNowSchedule() {
  clearTimeout(calNowTimer); calNowTimer = 0;
  if (document.hidden || !document.querySelector(".wkcols, .mgrid")) return;
  calNowTimer = setTimeout(() => { calNowTimer = 0; calNowApply(); }, 60000 - (Date.now() % 60000) + 5);
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) { clearTimeout(calNowTimer); calNowTimer = 0; } else calNowApply();   // it schedules the next minute
});
