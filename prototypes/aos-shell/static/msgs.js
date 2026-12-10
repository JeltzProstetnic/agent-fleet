"use strict";
// The People widget's messages tabs (CFG-1347, UN-077, UN-134) — the pure half; static/msgs-ui.js draws them. The DEV's row
// (Q-1347-ROW, kept as proposed 2026-12-08): the person's face with the channel's mini icon on its corner, the sender ("group
// · sender" for groups), subject or preview on one line, the time ("5 min" under an hour, "14:02" today, "Mon" this week, else
// a short date), unread bold with a gold dot. "messages" groups by person, groups with unread first; "by time" is newest first;
// noise (newsletters, the fleet's bots, senders who are none of his people — the server's `other`) is one folded row, last
// (Q-1347-4). 7 days at once, older pages as he scrolls (Q-1347-3), merged here. Opening a mail in AFOS marks it read in AFOS
// only (a local flag; the reader stays read-only). Pure, no DOM; loaded as a classic script (global `Msgs`) and required by
// node for tests/msgs.test.mjs.
const Msgs = (() => {
  const CHANNELS = { mail: "Mail", whatsapp: "WhatsApp", telegram: "Telegram", signal: "Signal", teams: "Teams" };
  const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const NOT_CONFIGURED = "Your own mail appears here once the Gmail app password is set up.";
  const key = (m) => `${m.channel}:${m.id}`;
  // the server's flag; an older server without it: bulk mail or no person of his
  const isOther = (m) => (typeof m.other === "boolean" ? m.other : !m.person || !!m.bulk);
  const isUnread = (m, read) => !!m.unread && !(read && read.has(key(m)));
  const pad = (n) => String(n).padStart(2, "0");
  const dayStart = (d, back = 0) => new Date(d.getFullYear(), d.getMonth(), d.getDate() - back).getTime();
  function timeLabel(ts, now = Date.now()) {
    const ms = ts * 1000, mins = Math.floor((now - ms) / 60000);
    if (mins < 1) return "now";
    if (mins < 60) return `${mins} min`;
    const t = new Date(ms), n = new Date(now);
    if (ms >= dayStart(n)) return `${pad(t.getHours())}:${pad(t.getMinutes())}`;
    if (ms >= dayStart(n, (n.getDay() + 6) % 7)) return DAYS[t.getDay()];   // this week began on Monday
    return `${t.getDate()} ${MONTHS[t.getMonth()]}${t.getFullYear() === n.getFullYear() ? "" : " " + t.getFullYear()}`;
  }
  const fullTime = (ts) => { const t = new Date(ts * 1000);
    return `${DAYS[t.getDay()]} ${t.getDate()} ${MONTHS[t.getMonth()]} ${t.getFullYear()}, ${pad(t.getHours())}:${pad(t.getMinutes())}`; };
  const oneLine = (s) => String(s || "").replace(/\s+/g, " ").trim();
  const nameOf = (m, names) => (m.person && names && names[m.person]) || oneLine(m.sender_name) || m.sender_addr || "unknown sender";
  function rowModel(m, ctx = {}) {
    const who = nameOf(m, ctx.names), ch = m.channel, label = CHANNELS[ch] || ch;
    return { key: key(m), face: m.person || null, initial: (who.match(/[\p{L}\p{N}]/u) || ["?"])[0].toUpperCase(),
      channel: ch, channelLabel: label, sender: m.group ? `${m.group} · ${who}` : who, line: oneLine(m.subject || m.preview),
      time: timeLabel(m.ts, ctx.now), ts: m.ts, unread: isUnread(m, ctx.read),
      title: `${who}${m.sender_addr ? ` <${m.sender_addr}>` : ""} · ${label} · ${fullTime(m.ts)}${m.subject ? "\n" + oneLine(m.subject) : ""}` };
  }
  const newest = (a, b) => b.ts - a.ts || (key(a) < key(b) ? -1 : 1);
  function merge(list, incoming) {   // the poll and the older pages: one row per message, the newer word wins
    const by = new Map((list || []).map((m) => [key(m), m]));
    for (const m of incoming || []) by.set(key(m), m);
    return [...by.values()].sort(newest);
  }
  const oldest = (list) => (list && list.length ? Math.min(...list.map((m) => m.ts)) : null);
  const sig = (list) => JSON.stringify((list || []).map((m) => [key(m), !!m.unread, m.person || null, !!m.other]));
  function fold(list, read) {   // "other" apart: its messages newest first, its unread count, its newest time
    const other = { messages: [], unread: 0, latest: 0 }, rest = [];
    for (const m of [...(list || [])].sort(newest)) {
      if (!isOther(m)) { rest.push(m); continue; }
      other.messages.push(m); other.latest = Math.max(other.latest, m.ts);
      if (isUnread(m, read)) other.unread++;
    }
    return { rest, other };
  }
  function byPerson(list, read) {   // groups with unread first, each newest first among its kind
    const { rest, other } = fold(list, read), groups = new Map();
    for (const m of rest) {
      const g = groups.get(m.person) || { person: m.person, messages: [], unread: 0, latest: 0 };
      groups.set(m.person, g); g.messages.push(m); g.latest = Math.max(g.latest, m.ts);
      if (isUnread(m, read)) g.unread++;
    }
    return { groups: [...groups.values()].sort((a, b) => (b.unread > 0) - (a.unread > 0) || b.latest - a.latest), other };
  }
  const byTime = (list, read) => { const { rest, other } = fold(list, read); return { rows: rest, other }; };
  function groupModel(g, ctx = {}) {   // one person's row: the newest message's line and time, the unread count
    const r = rowModel(g.messages[0], ctx);
    return { ...r, key: g.person, face: g.person, unread: g.unread > 0, count: g.unread, n: g.messages.length };
  }
  function otherModel(o, ctx = {}) {   // the folded row: its newest senders, its unread count; nothing in it, no row
    if (!o || !o.messages.length) return null;
    const who = [...new Set(o.messages.map((m) => nameOf(m, ctx.names)))].slice(0, 3);
    return { key: "other", sender: "other", line: who.join(", "), time: timeLabel(o.messages[0].ts, ctx.now), ts: o.messages[0].ts,
      unread: o.unread > 0, count: o.unread, n: o.messages.length };
  }
  const unreadCount = (list, read) => (list || []).filter((m) => !isOther(m) && isUnread(m, read)).length;
  function unreadByPerson(list, read) {
    const out = {};
    for (const m of list || []) if (!isOther(m) && isUnread(m, read)) out[m.person] = (out[m.person] || 0) + 1;
    return out;
  }
  // a mail, or a person's conversation, as a tab in the chat widget (Q-1347-6): "msg:<channel>:<id>", "msgp:<person>"
  const mailTab = (k) => "msg:" + k;
  const personTab = (p) => "msgp:" + p;
  const isTab = (t) => typeof t === "string" && (t.startsWith("msg:") || t.startsWith("msgp:"));
  function tabMessages(t, list) {   // oldest first, like a chat
    const ms = !isTab(t) ? [] : t.startsWith("msgp:") ? (list || []).filter((m) => m.person === t.slice(5))
      : (list || []).filter((m) => key(m) === t.slice(4));
    return [...ms].sort((a, b) => -newest(a, b));
  }
  const trimRead = (keys, max = 3000) => keys.slice(Math.max(0, keys.length - max));
  return { CHANNELS, NOT_CONFIGURED, key, isOther, isUnread, timeLabel, fullTime, rowModel, merge, oldest, sig, byPerson, byTime,
    groupModel, otherModel, unreadCount, unreadByPerson, mailTab, personTab, isTab, tabMessages, trimRead };
})();
if (typeof module !== "undefined") module.exports = Msgs;
