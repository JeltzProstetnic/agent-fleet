// CFG-1347 (UN-077, UN-134; the DEV Q-1347-ROW, Q-1347-3..7): the People widget's messages tabs — static/msgs.js is the pure
// half: the row's time ("5 min", "14:02", "Mon", a short date), the row model, grouping by person with "other" folded last,
// newest first, the merge of polled and older pages, the line shown when own mail is not set up, the mail tabs' ids.
// node --test prototypes/aos-shell/tests/msgs.test.mjs (tests/test_msgs_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const M = createRequire(import.meta.url)("../static/msgs.js");
const at = (y, mo, d, h = 0, mi = 0, s = 0) => new Date(y, mo - 1, d, h, mi, s).getTime() / 1000;   // local time, epoch s
const NOW = at(2026, 12, 9, 15, 30) * 1000;   // Wednesday 9 Dec 2026, 15:30

test("the row's time: now, minutes under an hour, the clock today, the weekday this week, else a short date", () => {
  const cases = [
    [NOW / 1000, "now"], [NOW / 1000 - 59, "now"], [NOW / 1000 + 300, "now"],   // a clock ahead of ours: now, never "-5 min"
    [NOW / 1000 - 60, "1 min"], [NOW / 1000 - 5 * 60, "5 min"], [NOW / 1000 - 3599, "59 min"],
    [NOW / 1000 - 3600, "14:30"], [at(2026, 12, 9, 0, 5), "00:05"],
    [at(2026, 12, 8, 23, 59), "Tue"], [at(2026, 12, 7, 0, 0), "Mon"],   // this week began Monday 7 Dec
    [at(2026, 12, 6, 23, 59), "6 Dec"], [at(2026, 1, 1, 8, 0), "1 Jan"], [at(2025, 12, 31, 22, 0), "31 Dec 2025"],
  ];
  const got = cases.map(([ts]) => M.timeLabel(ts, NOW));
  console.log("time labels:", got.join(" | "));
  assert.deepEqual(got, cases.map(([, want]) => want));
  // under an hour wins over the day: 23:40 yesterday, read at 00:20, is "40 min"
  assert.equal(M.timeLabel(at(2026, 12, 8, 23, 40), at(2026, 12, 9, 0, 20) * 1000), "40 min");
  // on a Monday, Sunday is last week: a date, not "Sun"
  assert.equal(M.timeLabel(at(2026, 12, 6, 20, 0), at(2026, 12, 7, 9, 0) * 1000), "6 Dec");
  assert.equal(M.timeLabel(at(2026, 12, 7, 8, 0), at(2026, 12, 13, 23, 0) * 1000), "Mon", "Sunday still sees this Monday");
  assert.equal(M.fullTime(at(2026, 12, 8, 14, 2)), "Tue 8 Dec 2026, 14:02");
});

const mail = (id, o = {}) => ({ channel: "mail", id, ts: NOW / 1000 - 600, sender_name: "Ann Ex", sender_addr: "ann@example.com",
  subject: "Lunch", preview: "Are you free?", text: "Are you free on Friday?", unread: true, list_id: "", bulk: false,
  person: "person:ann-ex", ...o });

test("the row: the person's face and name, the channel, subject or preview on one line, the time, unread unless read here", () => {
  const ctx = { names: { "person:ann-ex": "Ann Example" }, read: new Set(), now: NOW };
  const r = M.rowModel(mail("<a>"), ctx);
  console.log("row:", JSON.stringify(r));
  assert.equal(r.key, "mail:<a>");
  assert.equal(r.face, "person:ann-ex", "the People widget's portrait of that person");
  assert.equal(r.sender, "Ann Example", "the name the People widget shows wins over the mail's From");
  assert.deepEqual([r.channel, r.channelLabel], ["mail", "Mail"]);
  assert.equal(r.line, "Lunch");
  assert.equal(r.time, "10 min");
  assert.equal(r.unread, true);
  assert.equal(M.rowModel(mail("<a>"), { ...ctx, read: new Set(["mail:<a>"]) }).unread, false, "opened in AFOS: read here only");
  assert.equal(M.rowModel(mail("<a>", { unread: false }), ctx).unread, false);
  // no subject: the preview, on one line; no known person: the From name, no face, its initial
  const anon = M.rowModel(mail("<b>", { subject: "", preview: "line one\n\n  line two", person: null, sender_name: "zed corp" }), ctx);
  assert.deepEqual([anon.line, anon.sender, anon.face, anon.initial], ["line one line two", "zed corp", null, "Z"]);
  assert.equal(M.rowModel(mail("<c>", { person: null, sender_name: "", sender_addr: "x@y.org" }), ctx).sender, "x@y.org");
  // a group chat (WhatsApp, Telegram — no such row from mail yet): "group · sender"
  assert.equal(M.rowModel(mail("<d>", { channel: "whatsapp", group: "Family" }), ctx).sender, "Family · Ann Example");
  assert.equal(M.rowModel(mail("<d>", { channel: "whatsapp" }), ctx).channelLabel, "WhatsApp");
  assert.deepEqual(Object.keys(M.CHANNELS), ["mail", "whatsapp", "telegram", "signal", "teams"]);
  assert.match(r.title, /Ann Example <ann@example\.com> · Mail · Wed 9 Dec 2026, 15:20/);
});

const T = (min) => NOW / 1000 - min * 60;
const LIST = [
  mail("<a1>", { ts: T(5), person: "person:ann-ex" }), mail("<a2>", { ts: T(300), person: "person:ann-ex", unread: false }),
  mail("<b1>", { ts: T(2), person: "person:bob", unread: false }),
  mail("<c1>", { ts: T(60), person: "person:cara" }), mail("<c2>", { ts: T(70), person: "person:cara" }),
  mail("<d1>", { ts: T(500), person: "person:dan", unread: false }),
  mail("<n1>", { ts: T(1), person: null, bulk: true, other: true }),                     // a newsletter
  mail("<n2>", { ts: T(3), person: "person:ann-ex", bulk: true, other: true, unread: false }),   // bulk from a known person
  mail("<n3>", { ts: T(4), person: null, other: true }),                                 // nobody of his
];

test("messages: grouped by person, groups with unread first, each with its unread count; 'other' is one group, last", () => {
  const { groups, other } = M.byPerson(LIST, new Set());
  const got = groups.map((g) => `${g.person}:${g.unread}/${g.messages.length}`);
  console.log("groups:", got.join(", "), "| other:", other.unread, "/", other.messages.length);
  assert.deepEqual(got, ["person:ann-ex:1/2", "person:cara:2/2", "person:bob:0/1", "person:dan:0/1"],
    "unread first (newest first among them), then the read ones, newest first");
  assert.deepEqual(groups[0].messages.map((m) => m.id), ["<a1>", "<a2>"], "a group's messages newest first");
  assert.deepEqual(other.messages.map((m) => m.id), ["<n1>", "<n2>", "<n3>"]);
  assert.equal(other.unread, 2);
  // reading Ann's mail here moves her group among the read ones, below Cara's and below Bob's newer one
  const after = M.byPerson(LIST, new Set(["mail:<a1>"])).groups.map((g) => g.person);
  assert.deepEqual(after, ["person:cara", "person:bob", "person:ann-ex", "person:dan"]);
  // an older server without the flag: bulk or no person is "other"
  const legacy = LIST.map(({ other: _o, ...m }) => m);
  assert.deepEqual(M.byPerson(legacy, new Set()).other.messages.map((m) => m.id), ["<n1>", "<n2>", "<n3>"]);
  assert.equal(M.unreadCount(LIST, new Set()), 3, "the tab's count leaves 'other' out");
  assert.deepEqual(M.unreadByPerson(LIST, new Set(["mail:<c2>"])), { "person:ann-ex": 1, "person:cara": 1 });
});

test("by time: newest first, 'other' folded apart; the folded row names its newest senders", () => {
  const { rows, other } = M.byTime([...LIST].reverse(), new Set());
  console.log("by time:", rows.map((m) => m.id).join(" "));
  assert.deepEqual(rows.map((m) => m.id), ["<b1>", "<a1>", "<c1>", "<c2>", "<a2>", "<d1>"]);
  assert.deepEqual(other.messages.map((m) => m.id), ["<n1>", "<n2>", "<n3>"]);
  const o = M.otherModel(other, { names: { "person:ann-ex": "Ann Example" }, now: NOW });
  console.log("other row:", JSON.stringify(o));
  assert.deepEqual([o.count, o.unread, o.time], [2, true, "1 min"]);
  assert.equal(o.line, "Ann Ex, Ann Example");
  assert.equal(M.otherModel({ messages: [], unread: 0 }, { now: NOW }), null, "no other messages: no row");
});

test("a group row: the person's face and name, the newest message's line and time, the unread count", () => {
  const g = M.byPerson(LIST, new Set()).groups[1];
  const r = M.groupModel(g, { names: { "person:cara": "Cara Doe" }, read: new Set(), now: NOW });
  console.log("group row:", JSON.stringify(r));
  assert.deepEqual([r.key, r.face, r.sender, r.line, r.time, r.unread, r.count], ["person:cara", "person:cara", "Cara Doe", "Lunch", "14:30", true, 2]);
});

test("the poll and the older pages merge: one row per message, the newer word wins, newest first", () => {
  const first = [mail("<x>", { ts: 30 }), mail("<y>", { ts: 20, unread: true })];
  const polled = M.merge(first, [mail("<y>", { ts: 20, unread: false }), mail("<z>", { ts: 40 })]);
  console.log("merged:", polled.map((m) => `${m.id}${m.unread ? "*" : ""}`).join(" "));
  assert.deepEqual(polled.map((m) => m.id), ["<z>", "<x>", "<y>"]);
  assert.equal(polled[2].unread, false, "read on the phone: the poll's flag replaces the old one");
  const older = M.merge(polled, [mail("<y>", { ts: 20, unread: false }), mail("<w>", { ts: 10 }), mail("<v>", { ts: 5 })]);
  assert.deepEqual(older.map((m) => m.id), ["<z>", "<x>", "<y>", "<w>", "<v>"], "an overlapping older page adds no duplicate");
  assert.equal(M.oldest(older), 5);
  assert.equal(M.oldest([]), null);
  assert.deepEqual(M.merge(first, [mail("<x>", { ts: 30, channel: "whatsapp" })]).map(M.key), ["mail:<x>", "whatsapp:<x>", "mail:<y>"],
    "the same id on two channels is two messages");
  assert.notEqual(M.sig(first), M.sig(polled));
  assert.equal(M.sig(first), M.sig(first.map((m) => ({ ...m }))));
});

test("not set up: one calm line about the Gmail app password, nothing alarming", () => {
  console.log("not configured:", M.NOT_CONFIGURED);
  assert.match(M.NOT_CONFIGURED, /mail/i);
  assert.match(M.NOT_CONFIGURED, /Gmail app password/);
  assert.doesNotMatch(M.NOT_CONFIGURED, /error|fail|cannot|not working|!/i);
});

test("a mail or a person's conversation as a tab in the chat: its id, its messages oldest first, read once opened", () => {
  const mt = M.mailTab("mail:<a1>"), pt = M.personTab("person:ann-ex");
  console.log("tabs:", mt, pt);
  assert.deepEqual([M.isTab(mt), M.isTab(pt), M.isTab("cfg-agent-fleet"), M.isTab("persona:companion"), M.isTab(null)], [true, true, false, false, false]);
  assert.deepEqual(M.tabMessages(mt, LIST).map((m) => m.id), ["<a1>"]);
  assert.deepEqual(M.tabMessages(pt, LIST).map((m) => m.id), ["<a2>", "<a1>", "<n2>"], "everything of hers, oldest first, like a chat");
  assert.deepEqual(M.tabMessages(M.mailTab("mail:<gone>"), LIST), []);
  assert.deepEqual(M.trimRead(["a", "b", "c", "d"], 3), ["b", "c", "d"], "the local read flags stay bounded, newest kept");
});
