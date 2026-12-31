// CFG-1322 (the DEV 2026-12-06: "answers should be shown in summary in the chat after answering"): static/qsum.js is the pure half of
// the answer summary — the lines of an answered round (from the transcript's `answers` entry, or from the card's own state when
// the user answered from the pinned card in another tab), its title, and the card's Send label once blank questions may go as
// no answer (Q-1322-SKIP). node --test prototypes/aos-shell/tests/qsum.test.mjs (tests/test_qsum_js.py runs it in pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const S = createRequire(import.meta.url)("../static/qsum.js");
const ENTRY = { role: "answers", outcome: "answered", id: "t1", ts: "2026-12-06T10:39:04Z",
  items: [{ q: "Q-PRIO-1327", a: "Both P1 (Recommended)", skipped: false }, { q: "Q-NEXT-AFOS", a: null, skipped: true }] };

test("an answered round: one line per question, header → answer, 'no answer' for a skipped one", () => {
  assert.equal(S.title(ENTRY), "Answered");
  assert.deepEqual(S.lines(ENTRY), [{ q: "Q-PRIO-1327", a: "Both P1 (Recommended)", muted: false }, { q: "Q-NEXT-AFOS", a: "no answer", muted: true }]);
});

test("declined and chatted rounds say so on every question; a denied tool is one line", () => {
  assert.equal(S.title({ ...ENTRY, outcome: "declined" }), "Declined");
  assert.deepEqual(S.lines({ ...ENTRY, outcome: "declined" }).map((l) => l.a), ["declined", "declined"]);
  assert.equal(S.title({ ...ENTRY, outcome: "chat" }), "Chat about this instead");
  assert.deepEqual(S.lines({ ...ENTRY, outcome: "chat", items: [ENTRY.items[0]] }), [{ q: "Q-PRIO-1327", a: "chatted instead", muted: true }]);
  const denied = { role: "answers", outcome: "denied", items: [], text: "Bash(rm -rf build)" };
  assert.equal(S.title(denied), "Declined: Bash(rm -rf build)");
  assert.deepEqual(S.lines(denied), []);
});

test("the title in another tab names the project (the pinned card's note), a confidential one carries no content", () => {
  assert.equal(S.title(ENTRY, "waity"), "waity — answered");
  assert.equal(S.title({ ...ENTRY, outcome: "declined" }, "waity"), "waity — declined");
  assert.equal(S.title({ role: "answers", outcome: "answered", items: [], confidential: true }, "secret"), "secret — answered");
  assert.deepEqual(S.lines({ role: "answers", outcome: "answered", items: [{ q: "x", a: "y" }], confidential: true }), [], "never its content");
});

test("fromCard: the summary of what the user just sent from the card, before the transcript shows it", () => {
  const qs = [{ header: "Layout", question: "Q-LAYOUT — how?", multiSelect: false, options: [{ label: "One card" }, { label: "Per question" }] },
    { header: "", question: "Q-DETAIL — which option details are shown, in full, as a very long question text that goes on?", multiSelect: true, options: [{ label: "Descriptions" }, { label: "Previews" }] }];
  const sent = S.fromCard(qs, [{ picks: [2], text: "" }, { picks: [1, 2], text: "and tooltips" }], "answered");
  assert.equal(sent.outcome, "answered");
  assert.deepEqual(sent.items, [{ q: "Layout", a: "Per question", skipped: false },
    { q: "Q-DETAIL — which option details are shown, in full, as a ve…", a: "Descriptions, Previews; and tooltips", skipped: false }]);
  const skipped = S.fromCard(qs, [{ picks: [], text: "" }, { picks: [], text: "my own words" }], "answered");
  assert.deepEqual(skipped.items.map((i) => [i.a, i.skipped]), [[null, true], ["my own words", false]], "text alone; a blank is skipped");
  assert.equal(S.fromCard(qs, [{ picks: [1], text: "wins" }], "answered").items[0].a, "wins", "text wins over a pick on a single-select");
  assert.deepEqual(S.fromCard(qs, null, "declined").items.map((i) => i.a), [null, null]);
  assert.equal(S.fromCard(qs, null, "chat", "tell me more").line, "tell me more");
});

// CFG-1814 (the owner 2026-12-31: "if the waiting period is normal, it should not be shown as error"): a live hook that has not
// taken the answer within AFOS's wait is a sent answer waiting for the session's next check, never "Not sent".
test("a 'waiting' reply is a sent answer the session takes at its next check; every other reply is not", () => {
  const w = S.waiting({ ok: false, why: "waiting", error: "sent — the session takes it at its next check" });
  assert.deepEqual(w, { label: "Sent — waiting for the session", note: "Sent — the session takes it at its next check." });
  assert.ok(!/not sent/i.test(w.label + w.note), "no error wording");
  for (const r of [{ ok: true }, { ok: false, why: "slot", error: "could not be written" }, { ok: false, why: "changed" }, { ok: false, why: "pending" }, null, undefined])
    assert.equal(S.waiting(r), null, JSON.stringify(r));
});

test("the Send label: greyed with nothing answered, 'what's answered' with some, plain with all (Q-1322-SKIP)", () => {
  assert.deepEqual(S.sendLabel(4, 0), { text: "Send answers", disabled: true });
  assert.deepEqual(S.sendLabel(4, 2), { text: "Send what's answered (2 of 4)", disabled: false });
  assert.deepEqual(S.sendLabel(4, 4), { text: "Send answers", disabled: false });
  assert.deepEqual(S.sendLabel(1, 1), { text: "Send answer", disabled: false });
  assert.equal(S.hint(1), "");
  assert.equal(S.hint(3), "answer what you can — a blank one goes as no answer");
});
