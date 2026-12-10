"use strict";
// The calendar's 'now' markers (CFG-1374) — the pure half; static/calnow-ui.js draws them on the week and the month that
// app.js builds. The DEV 2026-12-08, verbatim: "week calendar and month calendar need a line / square+line higlighting current time
// / day+time."; "in addition to the line in the week view i want the next meeting that is going to start within the next 30min
// highlited altogether, until it is ended according to planned time."; "the highlighted meeting starts to blink aggressively
// from 3 minutes before until 3 minutes after its start time. if the meeting is detectably entered by the user, blinking stops
// right away."
// Every function takes the clock as an argument (ms, local time — the calendar's own HH:MM are local), so the boundaries are
// tested exactly (tests/calnow.test.mjs). No DOM; loaded as a classic script (global `CalNow`) and required by node.
const CalNow = (() => {
  const LEAD_MIN = 30, BLINK_MIN = 3, MIN = 60e3;
  const HM = /^\d{2}:\d{2}$/;
  const pad = (n) => String(n).padStart(2, "0");
  const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const at = (date, hm, plusDays = 0) => {
    const [y, m, d] = date.split("-").map(Number);
    return new Date(y, m - 1, d + plusDays, +hm.slice(0, 2), +hm.slice(3, 5)).getTime();
  };
  // when an appointment runs: an end before its start ran past midnight; no end = no length; all-day ones never
  function span(date, e) {
    if (!e || e.all_day || !HM.test(e.start || "") || !/^\d{4}-\d{2}-\d{2}$/.test(date || "")) return null;
    const start = at(date, e.start);
    let end = HM.test(e.end || "") ? at(date, e.end) : start;
    if (end < start) end = at(date, e.end, 1);
    return { start, end };
  }
  const minuteOf = (t) => { const d = new Date(t); return d.getHours() * 60 + d.getMinutes() + d.getSeconds() / 60 + d.getMilliseconds() / MIN; };

  // now, the days as /api/calendar sends them, the ids he joined → today, the minute of the day, and the lit meetings: every
  // one running now (each was the next meeting before it began) plus the next to start within 30 min (all of them on a tie),
  // each blinking from 3 min before to 3 min after its start unless he joined it
  function state(now, days, joined = []) {
    const t = +now, j = joined instanceof Set ? joined : new Set(joined || []), evs = [];
    for (const d of days || []) for (const e of (d && d.events) || []) {
      const sp = span(d.date, e);
      if (sp) evs.push({ id: e.id, title: e.title || "", start: sp.start, end: sp.end });
    }
    const running = evs.filter((m) => m.start <= t && t < m.end);
    const soon = evs.filter((m) => t < m.start && m.start - LEAD_MIN * MIN <= t);
    const first = Math.min(...soon.map((m) => m.start));
    const lit = [...running, ...soon.filter((m) => m.start === first)].map((m) => ({ ...m, joined: j.has(m.id),
      blink: !j.has(m.id) && m.start - BLINK_MIN * MIN <= t && t < m.start + BLINK_MIN * MIN }));
    return { today: ymd(new Date(t)), minute: minuteOf(t), lit };
  }

  // the week's drawn hours: 8 to 18 at least, every appointment inside, and the current minute (the line must show)
  function hours(timed, minute) {
    const toH = (s) => +String(s).slice(0, 2) + +String(s).slice(3) / 60;
    let h0 = Math.min(8, ...(timed || []).map((e) => Math.floor(toH(e.start))));
    let h1 = Math.max(18, ...(timed || []).map((e) => Math.ceil(toH(e.end) || 24)));
    if (minute != null) { h0 = Math.min(h0, Math.floor(minute / 60)); h1 = Math.max(h1, Math.ceil(minute / 60)); }
    return { h0, h1 };
  }
  // where the line sits: % from the top of a week column drawn from h0 to h1, or null outside; % of a whole day (the month)
  const weekPos = (minute, h0, h1) => (minute < h0 * 60 || minute > h1 * 60 ? null : (100 * (minute - h0 * 60)) / ((h1 - h0) * 60));
  const dayPos = (minute) => (100 * minute) / 1440;

  // ---- did he join it? Only what AFOS can see: a call link clicked in AFOS, a call tab in the docked browser, a call app's
  // window in the taskbar mirror — each counts from 30 min before the start (its highlight) until the planned end ----
  function isCallUrl(url) {
    let u;
    try { u = new URL(url); } catch { return false; }
    if (!/^https?:$/.test(u.protocol)) return false;
    const h = u.hostname.toLowerCase(), p = u.pathname;
    if (/(^|\.)teams\.(microsoft|live)\.com$/.test(h)) return /meetup-join/i.test(u.pathname + u.search + u.hash) || /^\/meet\/./.test(p);
    if (h === "meet.google.com") return /^\/[a-z]{3,}-[a-z]{3,}-[a-z]{3,}|^\/lookup\/./i.test(p);
    if (/(^|\.)zoom\.(us|com)$/.test(h)) return /^\/(j|wc|s|my)\/./.test(p);
    if (h === "meet.jit.si" || h === "8x8.vc") return p.length > 1;
    if (/(^|\.)webex\.com$/.test(h)) return /^\/(meet\/.|[^/]+\/j\.php|wbxmjs\/joinservice|join\/)/.test(p);
    if (h === "call.whatsapp.com" || h === "join.skype.com") return p.length > 1;
    if (h === "whereby.com") return p.length > 1 && !/^\/(user|information)\b/.test(p);
    return false;
  }
  const CALL_APP = /teams|zoom|webex|skype|jitsi|whatsapp|slack|discord|signal|google meet|\bmeet\b/i;
  const NOT_CALL = /^(outlook|olk|hxoutlook|thunderbird)$/i;   // the appointment opened in a mail client is not the call
  const MEETING_WIN = /\b(meeting|besprechung|call|anruf|meet - )/i;
  // → "link" | "tab" | "window" | null; signals: {links: [{url, at}], tabs: [{url, seen}], windows: [{name, title, seen}]}
  function joinedBy(m, signals) {
    if (!m || !signals) return null;
    const inside = (x) => typeof x === "number" && m.start - LEAD_MIN * MIN <= x && x < m.end;
    if ((signals.links || []).some((l) => l && inside(l.at) && isCallUrl(l.url))) return "link";
    if ((signals.tabs || []).some((t) => t && inside(t.seen) && isCallUrl(t.url))) return "tab";
    const title = (m.title || "").trim().toLowerCase();
    const named = (w) => title.length >= 4 && String(w.title || "").toLowerCase().includes(title);
    const callWin = (w) => !NOT_CALL.test(String(w.name || "")) && (CALL_APP.test(String(w.name || "")) || CALL_APP.test(String(w.title || "")))
      && (named(w) || MEETING_WIN.test(String(w.title || "")));
    if ((signals.windows || []).some((w) => w && inside(w.seen) && callWin(w))) return "window";
    return null;
  }
  // when each thing was first seen: keys seen before keep their time, new ones get now, gone ones are forgotten
  function seen(prev, keys, now) {
    const out = new Map();
    for (const k of keys || []) out.set(k, prev && prev.has(k) ? prev.get(k) : now);
    return out;
  }

  return { LEAD_MIN, BLINK_MIN, span, state, minuteOf, hours, weekPos, dayPos, isCallUrl, joinedBy, seen, ymd };
})();
if (typeof module !== "undefined") module.exports = CalNow;
