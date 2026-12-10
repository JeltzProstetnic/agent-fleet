// CFG-1374: static/calnow.js is the pure half of the calendar's 'now' markers — the DEV 2026-12-08, verbatim: "week calendar and
// month calendar need a line / square+line higlighting current time / day+time."; "in addition to the line in the week view i
// want the next meeting that is going to start within the next 30min highlited altogether, until it is ended according to
// planned time."; "the highlighted meeting starts to blink aggressively from 3 minutes before until 3 minutes after its start
// time. if the meeting is detectably entered by the user, blinking stops right away."
// Every function takes the clock as an argument (local time, as the calendar's own HH:MM are), so the boundaries are exact.
// node --test prototypes/aos-shell/tests/calnow.test.mjs (tests/test_calnow_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/calnow.js");

const T = (h, m = 0, s = 0, day = 9) => new Date(2026, 11, day, h, m, s).getTime();   // local time, December 2026
const ev = (start, end, title, extra = {}) => ({ start, end, all_day: false, title, place: "", project: "", id: `cal:x:${start}:${title}`, ...extra });
const day = (date, ...events) => ({ date, label: date, events });
const lit = (st) => st.lit.map((m) => m.id).sort();
const one = (st, id) => st.lit.find((m) => m.id === id);

const REVIEW = ev("10:00", "11:00", "Project review");
const DAYS = [day("2026-12-09", { start: "", end: "", all_day: true, title: "Holiday", id: "cal:x:all-day:holiday" }, ev("08:00", "09:00", "Early sync"), REVIEW)];

test("the agreed timings: highlighted 30 min ahead, blinking 3 min either side of the start", () => {
  assert.equal(C.LEAD_MIN, 30);
  assert.equal(C.BLINK_MIN, 3);
});

test("today and the time of day come from the clock passed in", () => {
  const st = C.state(T(14, 30, 30), DAYS);
  assert.equal(st.today, "2026-12-09");
  assert.equal(st.minute, 14 * 60 + 30.5);
  assert.equal(C.minuteOf(T(0, 1, 30)), 1.5);
  assert.equal(C.dayPos(12 * 60), 50);
  assert.equal(C.dayPos(0), 0);
});

test("all-day appointments are never highlighted, nor ones without a time", () => {
  for (const t of [T(0), T(9, 40), T(12), T(23, 59)]) {
    const st = C.state(t, [day("2026-12-09", { start: "", end: "", all_day: true, title: "Holiday", id: "h" }, { start: "", end: "", title: "odd", id: "o" })]);
    assert.deepEqual(st.lit, [], new Date(t).toString());
  }
});

test("exactly 30 minutes before its start the next meeting lights up, a second earlier it does not", () => {
  assert.deepEqual(lit(C.state(T(9, 29, 59), DAYS)), []);
  const st = C.state(T(9, 30), DAYS);
  assert.deepEqual(lit(st), [REVIEW.id]);
  assert.equal(one(st, REVIEW.id).blink, false);
});

test("it blinks from 3 minutes before until 3 minutes after its start", () => {
  const b = (t) => one(C.state(t, DAYS), REVIEW.id)?.blink;
  assert.equal(b(T(9, 56, 59)), false);
  assert.equal(b(T(9, 57)), true);
  assert.equal(b(T(10, 0)), true);
  assert.equal(b(T(10, 2, 59)), true);
  assert.equal(b(T(10, 3)), false, "3 minutes after the start it stops");
});

test("it stays highlighted until its planned end, not a second longer", () => {
  assert.deepEqual(lit(C.state(T(10, 30), DAYS)), [REVIEW.id]);
  assert.deepEqual(lit(C.state(T(10, 59, 59), DAYS)), [REVIEW.id]);
  assert.deepEqual(lit(C.state(T(11, 0), DAYS)), []);
});

test("joined: the blinking stops at once, the highlight stays until the end", () => {
  const st = C.state(T(9, 58), DAYS, [REVIEW.id]);
  assert.deepEqual(lit(st), [REVIEW.id]);
  assert.equal(one(st, REVIEW.id).blink, false);
  assert.equal(one(st, REVIEW.id).joined, true);
  assert.equal(one(C.state(T(9, 58), DAYS, new Set([REVIEW.id])), REVIEW.id).blink, false, "a Set works too");
});

test("overlapping: a running meeting stays lit while the next one within 30 min lights up beside it", () => {
  const A = ev("10:00", "11:00", "A"), B = ev("10:45", "11:30", "B"), d = [day("2026-12-09", A, B)];
  assert.deepEqual(lit(C.state(T(10, 14, 59), d)), [A.id]);
  assert.deepEqual(lit(C.state(T(10, 15), d)), [A.id, B.id].sort());
  const at42 = C.state(T(10, 42), d);
  assert.equal(one(at42, B.id).blink, true);
  assert.equal(one(at42, A.id).blink, false);
  assert.deepEqual(lit(C.state(T(11, 0), d)), [B.id], "A ended at its planned end");
});

test("two coming up within 30 min: only the next one; the later one when the first has started", () => {
  const A = ev("10:00", "10:30", "A"), B = ev("10:15", "11:00", "B"), d = [day("2026-12-09", A, B)];
  assert.deepEqual(lit(C.state(T(9, 50), d)), [A.id]);
  assert.deepEqual(lit(C.state(T(10, 0), d)), [A.id, B.id].sort());
});

test("two starting at the same minute are both the next meeting", () => {
  const A = ev("10:00", "10:30", "A"), B = ev("10:00", "11:00", "B"), d = [day("2026-12-09", A, B)];
  const st = C.state(T(9, 58), d);
  assert.deepEqual(lit(st), [A.id, B.id].sort());
  assert.ok(st.lit.every((m) => m.blink));
});

test("across midnight: a meeting tomorrow at 00:10 lights up at 23:40, one running past midnight stays lit", () => {
  const late = ev("00:10", "01:00", "Late call"), d = [day("2026-12-09"), day("2026-12-10", late)];
  assert.deepEqual(lit(C.state(T(23, 39, 59), d)), []);
  assert.deepEqual(lit(C.state(T(23, 40), d)), [late.id]);
  const night = ev("23:30", "00:30", "Night shift"), d2 = [day("2026-12-09", night)];
  assert.deepEqual(lit(C.state(T(0, 10, 0, 10), d2)), [night.id], "ends 00:30 the next day");
  assert.deepEqual(lit(C.state(T(0, 30, 0, 10), d2)), []);
});

test("a meeting with no length is lit until its start and blinks only while lit", () => {
  const z = ev("10:00", "10:00", "Reminder"), d = [day("2026-12-09", z)];
  assert.deepEqual(lit(C.state(T(9, 30), d)), [z.id]);
  assert.equal(one(C.state(T(9, 57), d), z.id).blink, true);
  assert.deepEqual(lit(C.state(T(10, 0), d)), []);
});

test("the week's hours: 8 to 18 at least, wide enough for every appointment and for the current time", () => {
  assert.deepEqual(C.hours([], null), { h0: 8, h1: 18 });
  assert.deepEqual(C.hours([ev("07:30", "09:00", "a"), ev("17:00", "19:15", "b")], null), { h0: 7, h1: 20 });
  assert.deepEqual(C.hours([ev("10:00", "", "c")], null), { h0: 8, h1: 24 }, "no end: to midnight, as before");
  assert.deepEqual(C.hours([], 21 * 60 + 10), { h0: 8, h1: 22 });
  assert.deepEqual(C.hours([], 6 * 60 + 30), { h0: 6, h1: 18 });
  assert.deepEqual(C.hours([], 18 * 60), { h0: 8, h1: 18 }, "18:00 sharp is the bottom edge");
});

test("the line's place in the week column: a share of the drawn hours, none outside them", () => {
  assert.equal(C.weekPos(9 * 60 + 30, 8, 18), 15);
  assert.equal(C.weekPos(8 * 60, 8, 18), 0);
  assert.equal(C.weekPos(18 * 60, 8, 18), 100);
  assert.equal(C.weekPos(7 * 60 + 59, 8, 18), null);
  assert.equal(C.weekPos(18 * 60 + 1, 8, 18), null);
});

test("a call link: Teams, Meet, Zoom, Jitsi, Webex, WhatsApp call — not their home pages, not other sites", () => {
  for (const u of ["https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=x",
    "https://teams.microsoft.com/meet/3452345?p=abc", "https://teams.live.com/meet/9387?p=x",
    "https://teams.microsoft.com/dl/launcher/launcher.html?url=%2F_%23%2Fl%2Fmeetup-join%2F19%3Ameeting_x&type=meetup-join",
    "https://meet.google.com/abc-defg-hij", "https://us02web.zoom.us/j/81234567890?pwd=x", "https://zoom.us/wc/join/812345",
    "https://meet.jit.si/MyRoom123", "https://example.webex.com/meet/someone", "https://example.webex.com/example/j.php?MTID=m1",
    "https://call.whatsapp.com/video/AbCd"])
    assert.equal(C.isCallUrl(u), true, u);
  for (const u of ["https://teams.microsoft.com/v2/", "https://meet.google.com/", "https://meet.google.com/landing", "https://zoom.us/",
    "https://www.youtube.com/watch?v=meet", "https://meet.jit.si/", "javascript:alert(1)", "", null, "not a url",
    "https://example.com/l/meetup-join/x"])
    assert.equal(C.isCallUrl(u), false, String(u));
});

test("joined by a call link clicked in AFOS, from 30 min before the start until the end", () => {
  const m = one(C.state(T(9, 58), DAYS), REVIEW.id), url = "https://meet.google.com/abc-defg-hij";
  assert.equal(C.joinedBy(m, { links: [{ url, at: T(9, 29, 59) }] }), null, "before its highlight: some other meeting");
  assert.equal(C.joinedBy(m, { links: [{ url, at: T(9, 30) }] }), "link");
  assert.equal(C.joinedBy(m, { links: [{ url, at: T(11, 0) }] }), null, "after its end");
  assert.equal(C.joinedBy(m, { links: [{ url: "https://example.com/", at: T(9, 58) }] }), null, "not a call link");
  assert.equal(C.joinedBy(m, {}), null);
  assert.equal(C.joinedBy(m, null), null);
});

test("joined by a call tab that appeared in the docked browser for it", () => {
  const m = one(C.state(T(9, 58), DAYS), REVIEW.id);
  const tab = (url, seen) => ({ tabs: [{ url, seen }] });
  assert.equal(C.joinedBy(m, tab("https://teams.microsoft.com/l/meetup-join/19%3ameeting_x", T(9, 57))), "tab");
  assert.equal(C.joinedBy(m, tab("https://teams.microsoft.com/l/meetup-join/19%3ameeting_x", T(9, 0))), null, "left open from before");
  assert.equal(C.joinedBy(m, tab("https://teams.microsoft.com/v2/", T(9, 57))), null, "the Teams app itself is no meeting");
});

test("joined by a call app's window titled with the meeting, or a meeting window, that appeared for it", () => {
  const m = one(C.state(T(9, 58), DAYS), REVIEW.id);
  const win = (name, title, seen = T(9, 59)) => ({ windows: [{ name, title, seen }] });
  assert.equal(C.joinedBy(m, win("ms-teams", "Project review | Microsoft Teams")), "window");
  assert.equal(C.joinedBy(m, win("ms-teams", "PROJECT REVIEW | Microsoft Teams")), "window", "any case");
  assert.equal(C.joinedBy(m, win("Zoom", "Zoom Meeting")), "window");
  assert.equal(C.joinedBy(m, win("ms-teams", "Chat | Anna | Microsoft Teams")), null, "Teams open for a chat");
  assert.equal(C.joinedBy(m, win("OUTLOOK", "Project review - Meeting")), null, "the appointment opened in Outlook is not the call");
  assert.equal(C.joinedBy(m, win("olk", "Project review | Teams - Meeting")), null, "nor in the new Outlook");
  assert.equal(C.joinedBy(m, win("ms-teams", "Project review | Microsoft Teams", T(9, 0))), null, "open since before");
  assert.equal(C.joinedBy(m, win("notepad", "Project review notes")), null, "not a call app");
});

test("first seen: new keys get the time now, known ones keep theirs, gone ones are forgotten", () => {
  let s = C.seen(new Map(), ["a", "b"], 100);
  assert.deepEqual([...s], [["a", 100], ["b", 100]]);
  s = C.seen(s, ["b", "c"], 200);
  assert.deepEqual([...s], [["b", 100], ["c", 200]]);
});
