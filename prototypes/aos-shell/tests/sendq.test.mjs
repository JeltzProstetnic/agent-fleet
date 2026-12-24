// CFG-1366 (the DEV 2026-12-08: "a visible sent messages queue between the inputbox and the console because the delay between
// messages disappearing here and turning up in the console which can be quite long feel like a bug otherwise"): static/sendq.js
// is the pure half of the queue above the input box — a sent line is "sending…" until the server took it, "queued (session
// busy)" while the session works, gone once its transcript shows it (a copy sent earlier does not count), and a refused line
// keeps its reason until it is sent again or dismissed.
// node --test prototypes/aos-shell/tests/sendq.test.mjs (tests/test_sendq_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const Q = createRequire(import.meta.url)("../static/sendq.js");

test("a new line is sending until the server took it, then queued while the session is busy", () => {
  const q = [], it = Q.add(q, "  hello   Coordinator ", []);
  assert.deepEqual(q.map((x) => [x.text, x.state]), [["hello Coordinator", "sending"]]);
  assert.equal(Q.label(it, false), "sending…");
  assert.equal(Q.label(it, true), "sending…", "not yet taken: busy or not, it is still on its way");
  Q.took(q, it.id, "hello Coordinator", []);
  assert.equal(it.state, "sent");
  assert.equal(Q.label(it, true), "queued (session busy)");
  assert.equal(Q.label(it, false), "sending…", "taken, the session idle: it is on its way to the console");
});

test("it goes once the transcript shows it — whitespace aside — and stays while it does not", () => {
  let q = [];
  const it = Q.add(q, "fix the box", ["something else"]);
  Q.took(q, it.id, "fix the box", ["something else"]);
  q = Q.confirm(q, ["something else"]);
  assert.equal(q.length, 1);
  q = Q.confirm(q, ["something else", "fix  the\nbox"]);
  assert.deepEqual(q, []);
});

test("a line sent before with the same words does not count as this one arriving", () => {
  let q = [];
  const it = Q.add(q, "yes", ["yes"]);
  Q.took(q, it.id, "yes", ["yes"]);
  q = Q.confirm(q, ["yes"]);
  assert.equal(q.length, 1, "the earlier 'yes' is not this one");
  q = Q.confirm(q, ["yes", "ok", "yes"]);
  assert.deepEqual(q, []);
});

test("the line the session got (with attachment paths) is what is matched; one that arrived before the POST answered goes too", () => {
  let q = [];
  const a = Q.add(q, "look at this", []);
  Q.took(q, a.id, "look at this [attached: `/tmp/x.png`]", []);
  q = Q.confirm(q, ["look at this"]);
  assert.equal(q.length, 1, "the bare words are not the line the session got");
  q = Q.confirm(q, ["look at this [attached: `/tmp/x.png`]"]);
  assert.deepEqual(q, []);
  const b = Q.add(q, "fast one", []);
  q = Q.confirm(q, ["fast one"]);   // the transcript showed it before the POST came back
  assert.deepEqual(q, []);
  assert.equal(Q.took(q, b.id, "fast one", ["fast one"]), null, "taken after it arrived: nothing to queue");
});

test("a refused line keeps its reason, survives the transcript poll, and goes back to sending when sent again", () => {
  let q = [];
  const it = Q.add(q, "second line", []);
  Q.refuse(q, it.id, "waits for your answer", "The Coordinator is waiting for your answer to a question");
  assert.equal(Q.label(it, true), "waits for your answer");
  assert.equal(it.detail, "The Coordinator is waiting for your answer to a question");
  q = Q.confirm(q, ["second line"]);   // even the same words in the transcript (sent at the console) do not drop it
  assert.equal(q.length, 1);
  const again = Q.retry(q, it.id, ["second line"]);
  assert.equal(again, it);
  assert.deepEqual([it.state, it.why, it.detail], ["sending", null, null]);
  Q.took(q, it.id, "second line", ["second line"]);
  q = Q.confirm(q, ["second line"]);
  assert.equal(q.length, 1, "the console's copy from before does not count");
  q = Q.confirm(q, ["second line", "second line"]);
  assert.deepEqual(q, []);
});

// CFG-1375: the input empties the same moment the entry appears in the queue; a failed send leaves the full text in
// the queue entry and "send again" works from there — the input is NOT restored on failure
test("the queue entry owns the text from the moment add() returns: a failed send leaves it in the entry", () => {
  const q = [];
  const it = Q.add(q, "my important line", []);
  // the moment it enters the queue, the caller empties the input (the DOM half does this)
  assert.equal(it.text, "my important line");
  assert.equal(it.state, "sending");
  // a refusal: the entry keeps the text, its full reason, and "send again" (retry) works
  Q.refuse(q, it.id, "waits for your answer", "The session waits");
  assert.equal(it.text, "my important line");
  assert.equal(it.state, "refused");
  assert.equal(it.why, "waits for your answer");
  // retry from the queue entry, not from the input box
  const again = Q.retry(q, it.id, []);
  assert.equal(again.state, "sending");
  assert.equal(again.text, "my important line");
  Q.took(q, it.id, "my important line");
  assert.equal(it.state, "sent");
});

// CFG-1379 (the DEV 2026-12-08 23:31 "ok what i tried to send didnt get sent": a 1.9 KB paste the session DID get was shown as
// refused — the driver outlived AFOS's 30-s wait): a send whose driver is still at work is "unknown, checking…", never refused.
// The transcript (confirm) or the driver's late verdict (settle, from the view's `sends`) decides; "send again" is offered
// only once the typing finished without the line in the transcript.
test("a timed-out send is unknown, checking — not refused — and leaves once the transcript shows the line", () => {
  let q = [];
  const it = Q.add(q, "a long paste", ["a long paste"]);   // the same words sent earlier do not count for it
  assert.equal(Q.unknown(q, it.id, 7, "a long paste"), it);
  assert.deepEqual([it.state, it.send, it.sent], ["unknown", 7, "a long paste"]);
  assert.equal(Q.label(it, true), "unknown, checking…");
  assert.equal(Q.label(it, false), "unknown, checking…");
  q = Q.confirm(q, ["a long paste", "something else"]);
  assert.equal(q.length, 1, "the earlier copy is not this one");
  q = Q.confirm(q, ["a long paste", "something else", "a  long\npaste"]);
  assert.deepEqual(q, [], "the transcript shows it: it is in, whatever the driver says later");
  assert.equal(Q.unknown(q, it.id, 7, "a long paste"), null, "gone already: nothing to mark");
});

test("settle: the driver's late verdict — typing keeps it, delivered makes it sent, refused offers send again with the reason", () => {
  const q = [], a = Q.add(q, "one", []), b = Q.add(q, "two", []), c = Q.add(q, "three", []), d = Q.add(q, "four", []), e = Q.add(q, "five", []);
  let n = 0;
  for (const it of [a, b, c, d, e]) Q.unknown(q, it.id, ++n, it.text);
  const before = q.map((x) => x.state);
  assert.equal(Q.settle(q, undefined), q, "a server without `sends` (older) changes nothing");
  assert.deepEqual(q.map((x) => x.state), before);
  Q.settle(q, [{ id: 1, state: "typing", why: null, detail: null }, { id: 2, state: "delivered", why: null, detail: null },
    { id: 3, state: "refused", why: "dialog", detail: "pid 14 shows a dialog — nothing typed" },
    { id: 4, state: "refused", why: "other", detail: "typed but NOT submitted into pid 14: no user prompt equal to the text" }]);
  assert.equal(a.state, "unknown", "still typing: nothing to say yet");
  assert.equal(b.state, "sent");
  assert.equal(Q.label(b, true), "queued (session busy)", "delivered: it waits for the console like any sent line");
  assert.deepEqual([c.state, c.why, c.detail], ["refused", "waits for your answer", "pid 14 shows a dialog — nothing typed"]);
  assert.deepEqual([d.state, d.why, d.detail], ["refused", "not delivered", "typed but NOT submitted into pid 14: no user prompt equal to the text"]);
  assert.equal(e.state, "unknown", "one view without the line is nothing: it may have been fetched before the POST answered (CFG-1705)");
  Q.settle(q, [{ id: 1, state: "typing", why: null, detail: null }]);   // a second view in a row without it
  assert.equal(e.state, "refused", "the server does not know it any more (restarted): his call, with the console to check");
  assert.match(e.why, /not confirmed/);
  assert.match(e.detail, /console/);
  assert.equal(a.state, "unknown", "still typing: a line the view lists is never lost");
  const again = Q.retry(q, d.id, []);
  assert.deepEqual([again.state, again.send, again.why], ["sending", d.sid, null], "send again starts over with the SAME page id (CFG-1705), the old verdict forgotten");
  assert.equal(Q.settle(q, [{ id: 4, state: "refused", why: "other", detail: "stale" }]), q);
  assert.equal(again.state, "sending", "a verdict for a send that was retried is stale and changes nothing");
});

test("settle maps a late not-running to the running question; a refused or sent line is never touched by settle", () => {
  const q = [], a = Q.add(q, "one", []), b = Q.add(q, "two", []), c = Q.add(q, "three", []);
  Q.unknown(q, a.id, 1, "one");
  Q.refuse(q, b.id, "waits for your answer", "x");
  Q.took(q, c.id, "three");
  Q.settle(q, [{ id: 1, state: "refused", why: "not-running", detail: "no live claude session has project 'waity'" },
    { id: 2, state: "delivered" }, { id: 3, state: "refused", why: "other", detail: "y" }]);
  assert.deepEqual([a.state, a.why], ["refused", "not delivered — is the session running?"]);
  assert.deepEqual([b.state, b.why, c.state], ["refused", "waits for your answer", "sent"]);
});

// CFG-1442 (the user 2026-12-10: a line he sent twice by mistake hung in the queue for over an hour, though the send log had it
// delivered; only a reload cleared it): an entry the transcript has not shown for STALE_MIN minutes while the session was idle
// turns "not confirmed", with × and "send again" (a refused entry's controls). The clock starts at the first look at the
// transcript after the send and starts over whenever the session is seen busy — a line queued behind long work is not lost.
test("an entry the transcript never shows turns 'not confirmed' after STALE_MIN idle minutes; busy restarts the clock", () => {
  assert.equal(Q.STALE_MIN, 3, "a few minutes, named");
  const MIN = 60000, t0 = 5_000_000;
  let q = [];
  const a = Q.add(q, "the same line twice", []), b = Q.add(q, "the same line twice", []);
  Q.took(q, a.id, "the same line twice");
  Q.took(q, b.id, "the same line twice");
  Q.stale(q, t0, false);   // the first look after the send starts the clock
  Q.stale(q, t0 + 2 * MIN, true);   // the session works: the lines may still be on their way
  Q.stale(q, t0 + 4 * MIN, false);   // two idle minutes since it was last seen busy
  assert.deepEqual(q.map((x) => x.state), ["sent", "sent"]);
  q = Q.confirm(q, ["something else"]);
  assert.equal(Q.stale(q, t0 + 5 * MIN, false), q, "it answers the queue it changed");
  assert.deepEqual(q.map((x) => [x.state, x.why]), [["refused", "not confirmed"], ["refused", "not confirmed"]]);
  assert.match(a.detail, /3 minutes/);
  assert.match(a.detail, /console/);
  assert.equal(Q.label(a, false), "not confirmed");
  assert.equal(Q.confirm(q, ["something else"]).length, 2, "not confirmed waits for him while the transcript does not show it");
  // CFG-1591: "not confirmed" is AFOS losing sight of the line, never a refusal — once the transcript shows it, it goes
  assert.deepEqual(Q.confirm(q, ["the same line twice"]), [], "the transcript shows it after all: out of the queue");
  const again = Q.retry(q, a.id, ["the same line twice"]);
  assert.deepEqual([again.state, again.why, again.quiet], ["sending", null, null], "send again: a fresh clock");
  assert.equal(Q.dismiss(q, b.id).length, 1, "× drops it");
});

// CFG-1591 (the user 2026-12-18: "alrady sent messages get stuck in the queue showing as not confirmed even after a turn between
// happened"; real rows in tests/test_cfg1591_queue.py): a line typed mid-turn gets its transcript row only when the turn absorbs it
test("a not-confirmed line leaves once the transcript shows it; a really refused one stays; send again forgets the doubt", () => {
  const MIN = 60000, t0 = 2_000_000;
  let q = [];
  const stale = Q.add(q, "stale one", []), lost = Q.add(q, "lost one", []), real = Q.add(q, "real one", []);
  Q.took(q, stale.id, "stale one");
  Q.unknown(q, lost.id, 5, "lost one");
  Q.refuse(q, real.id, "waits for your answer", "x");
  Q.settle(q, []);   // the server no longer knows send 5 (restarted)
  Q.stale(q, t0, false);
  Q.stale(q, t0 + 3 * MIN, false);
  assert.deepEqual(q.map((x) => [x.state, x.why]), [["refused", "not confirmed"], ["refused", "not confirmed"], ["refused", "waits for your answer"]]);
  q = Q.confirm(q, ["stale one", "lost one", "real one"]);
  assert.deepEqual(q.map((x) => x.text), ["real one"], "a real refusal waits for him whatever the transcript says");
  const r = [], it = Q.add(r, "again", []);
  Q.took(r, it.id, "again");
  Q.stale(r, t0, false);
  Q.stale(r, t0 + 3 * MIN, false);
  Q.retry(r, it.id, []);
  Q.refuse(r, it.id, "waits for your answer", "y");
  assert.equal(Q.confirm(r, ["again"]).length, 1, "sent again and refused for real: the earlier doubt is gone");
});

test("stale never touches a line still on its way to the server, a refused one, or one the clock has not seen idle long enough", () => {
  const MIN = 60000, t0 = 9_000_000, q = [];
  const flying = Q.add(q, "still posting", []), refused = Q.add(q, "refused", []), unknown = Q.add(q, "a long paste", []), fresh = Q.add(q, "fresh", []);
  flying.inflight = true;
  Q.refuse(q, refused.id, "waits for your answer", "x");
  Q.unknown(q, unknown.id, 7, "a long paste");
  Q.stale(q, t0, false);
  Q.took(q, fresh.id, "fresh");   // taken after that look: its clock starts at the next one
  Q.stale(q, t0 + 3 * MIN, false);
  assert.equal(flying.state, "sending", "the POST is out: the server's answer decides, not the clock");
  assert.deepEqual([refused.state, refused.why], ["refused", "waits for your answer"], "its own reason stays");
  assert.deepEqual([unknown.state, unknown.why], ["refused", "not confirmed"], "unknown past the idle minutes: his call too");
  assert.equal(fresh.state, "sent");
  Q.stale(q, t0 + 6 * MIN, false);
  assert.equal(fresh.state, "refused");
});

// CFG-1441: a line carries the view line (aos/uictx.py) — the session's transcript shows the line whole, so the queue matches the
// whole line the server answered as `sent`, never the bare words
test("a line sent with the view line is matched whole", () => {
  let q = [];
  const it = Q.add(q, "close this tab", []);
  const sent = "close this tab [AFOS view: desktop Work · typed in pane Home (alpha) · chat tab waity]";
  Q.took(q, it.id, sent);
  q = Q.confirm(q, ["close this tab"]);
  assert.equal(q.length, 1, "the bare words are not the line the session got");
  q = Q.confirm(q, ["close  this tab\n[AFOS view: desktop Work · typed in pane Home (alpha) · chat tab waity]"]);
  assert.deepEqual(q, []);
});

test("dismiss drops one line; unknown ids change nothing", () => {
  const q = [];
  const a = Q.add(q, "a", []), b = Q.add(q, "b", []);
  Q.refuse(q, a.id, "not delivered");
  assert.deepEqual(Q.dismiss(q, a.id).map((x) => x.text), ["b"]);
  assert.equal(Q.retry(q, 999, []), null);
  assert.equal(Q.refuse(q, 999, "x"), null);
  assert.ok(b.id > a.id);
});

// CFG-1457 part 1 (the user 2026-12-11: "it is a common use case to type two lines in short succession, cant be so hard, thats what
// i ordered the queue for"; "i should not need to press sdend again for something easily automatable and predictable"): a line the
// server answers `why: "queued"` waits behind the line being typed — "waits for the line before it", never refused, no "send
// again"; the view's sends move it on (queued → typing → delivered), and a real refusal of the line before it reads as such
test("a queued line waits for the line before it, then is sent by AFOS itself — never refused, no send again", () => {
  let q = [];
  const a = Q.add(q, "a long one", []), b = Q.add(q, "the second", []);
  Q.unknown(q, a.id, 1, "a long one");
  assert.equal(Q.queued(q, b.id, 2, "the second"), b);
  assert.deepEqual([b.state, b.send, b.sent, b.wait], ["unknown", 2, "the second", "queued"]);
  assert.equal(Q.label(b, false), "waits for the line before it");
  assert.equal(Q.label(b, true), "waits for the line before it");
  Q.settle(q, [{ id: 1, state: "typing" }, { id: 2, state: "queued" }]);
  assert.equal(Q.label(b, false), "waits for the line before it");
  Q.settle(q, [{ id: 1, state: "delivered" }, { id: 2, state: "typing" }]);
  assert.deepEqual([b.state, b.wait], ["unknown", "typing"], "its turn: being typed now");
  assert.equal(Q.label(b, false), "sending…");
  Q.settle(q, [{ id: 1, state: "delivered" }, { id: 2, state: "delivered" }]);
  assert.equal(b.state, "sent");
  q = Q.confirm(q, ["a long one", "the second"]);
  assert.deepEqual(q, [], "both shown by the transcript: the queue is empty, nothing was his to do");
});

test("a queued line never turns 'not confirmed' while it waits", () => {
  const MIN = 60000, t0 = 7_000_000, q = [];
  const a = Q.add(q, "first", []), b = Q.add(q, "second", []);
  Q.unknown(q, a.id, 1, "first");
  Q.queued(q, b.id, 2, "second");
  Q.stale(q, t0, false);
  Q.stale(q, t0 + 10 * MIN, false);
  assert.equal(b.state, "unknown", "waiting in AFOS's queue is the server's to decide, not the idle clock's");
  assert.equal(Q.label(b, false), "waits for the line before it");
  assert.equal(a.why, "not confirmed", "the line being typed keeps CFG-1442's idle clock");
});

// CFG-1457 hold (decided on the user's "i should not need to press send again for something easily automatable and predictable"):
// a real refusal of a line no longer refuses the lines queued behind it — the server holds them (`held`) and sends them itself, in
// order, once the refused line went in. The page: a held line waits without a button and never turns "not confirmed"; the
// refused line keeps its send id, and "send again" carries it as `again`, so the server types it before the held ones
test("lines behind a real refusal are held — no buttons, never stale — and send again names the refused line", () => {
  const MIN = 60000, t0 = 9_000_000;
  let q = [];
  const a = Q.add(q, "first", []), b = Q.add(q, "second", []), c = Q.add(q, "third", []);
  Q.unknown(q, a.id, 1, "first");
  Q.queued(q, b.id, 2, "second");
  Q.settle(q, [{ id: 1, state: "refused", why: "dialog", detail: "pid 14 shows a dialog" }, { id: 2, state: "held", why: null, detail: null }]);
  assert.deepEqual([a.state, a.why, a.send], ["refused", "waits for your answer", 1], "refused, its send id kept for send again");
  assert.deepEqual([b.state, b.wait], ["unknown", "held"]);
  assert.equal(Q.label(b, false), "held — goes in by itself after the line before it");
  assert.equal(Q.held(q, c.id, 3, "third"), c, "a line sent while lines are held: the server answered `held`");
  assert.deepEqual([c.state, c.send, c.sent, c.wait], ["unknown", 3, "third", "held"]);
  Q.stale(q, t0, false);
  Q.stale(q, t0 + 10 * MIN, false);
  assert.deepEqual([b.state, c.state], ["unknown", "unknown"], "held is the server's to decide, never 'not confirmed'");
  // "send again": the refused line's id goes with it as `again`
  Q.retry(q, a.id, []);
  assert.deepEqual([a.state, a.again, a.send], ["sending", 1, a.sid], "again: the server's id of the refused send; send: the page's own id again (CFG-1705)");
  // a refusal inside the request names its send too (the server's `send`)
  const q2 = [], d = Q.add(q2, "x", []);
  Q.refuse(q2, d.id, "waits for your answer", null, 7);
  assert.equal(d.send, 7);
  Q.retry(q2, d.id, []);
  assert.equal(d.again, 7);
  // it went in: the held ones are queued again, typed, delivered — by AFOS, in order
  Q.took(q, a.id, "first");
  Q.settle(q, [{ id: 2, state: "typing" }, { id: 3, state: "queued" }]);
  assert.deepEqual([b.wait, c.wait], ["typing", "queued"]);
  assert.deepEqual([Q.label(b, false), Q.label(c, false)], ["sending…", "waits for the line before it"]);
  Q.settle(q, [{ id: 2, state: "delivered" }, { id: 3, state: "delivered" }]);
  q = Q.confirm(q, ["first", "second", "third"]);
  assert.deepEqual(q, [], "all three in: nothing was his to do but the one send again");
});

// CFG-1471 (the user 2026-12-12: "can message queue be stopped from sending text while a question is waiting so we dont kill
// question dialogs all the time, and only send the text right after"): a line sent while the session waits at a question is held
// by the server for the QUESTION (`hold: "question"`), never refused — its label says so, and it goes in once the question is answered
test("a line held for a waiting question says so, and goes in by itself once the question is answered", () => {
  let q = [];
  const a = Q.add(q, "do this next", []);
  assert.equal(Q.held(q, a.id, 5, "do this next", "question"), a);
  assert.deepEqual([a.state, a.send, a.wait, a.hold], ["unknown", 5, "held", "question"]);
  assert.equal(Q.label(a, false), "held — goes in by itself once the question is answered");
  Q.stale(q, 9_000_000, false);
  Q.stale(q, 9_000_000 + 10 * 60000, false);
  assert.equal(a.state, "unknown", "the server's to decide, never 'not confirmed'");
  // the view's sends carry the same mark, so a reloaded page labels it right; answered → queued → typing → delivered
  Q.settle(q, [{ id: 5, state: "held", why: null, detail: null, hold: "question" }]);
  assert.deepEqual([a.wait, a.hold], ["held", "question"]);
  Q.settle(q, [{ id: 5, state: "queued", why: null, detail: null, hold: null }]);
  assert.deepEqual([a.wait, a.hold], ["queued", null]);
  assert.equal(Q.label(a, false), "waits for the line before it");
  Q.settle(q, [{ id: 5, state: "delivered" }]);
  q = Q.confirm(q, ["do this next"]);
  assert.deepEqual(q, []);
  // a line held behind a refused line keeps its old label
  const b = Q.add(q, "b", []);
  Q.held(q, b.id, 6, "b");
  assert.equal(Q.label(b, false), "held — goes in by itself after the line before it");
});

// CFG-1705 S1 (the owner, Q-1705-REDESIGN: exactly-once): the PAGE mints each line's send id, every POST carries it, and
// "send again" re-sends the same id — the server dedupes by it, so no second copy can ever reach the session
test("every entry carries a page-minted id that survives send again; ids are unique and well-formed", () => {
  const q = [], seen = new Set();
  for (let i = 0; i < 200; i++) {
    const it = Q.add(q, "line " + i, []);
    assert.match(it.sid, /^[A-Za-z0-9_-]{1,64}$/, "the server's valid_id rule");
    assert.equal(it.send, it.sid, "the id the POST carries and the view's sends name");
    seen.add(it.sid);
  }
  assert.equal(seen.size, 200, "no two lines share an id");
  const a = q[0];
  Q.refuse(q, a.id, "not delivered — is the session running?", null, a.sid);
  Q.retry(q, a.id, []);
  assert.deepEqual([a.state, a.send, a.again], ["sending", a.sid, a.sid], "send again: the SAME id, as `again` and as `send`");
  Q.unknown(q, a.id, undefined, "line 0");
  assert.equal(a.send, a.sid, "a server answer without an id keeps the page's");
  assert.match(Q.mintId(), /^pg-[0-9a-z]+-[0-9a-z]+$/);
});

// CFG-1705 S1 (his 15:27: "waits for the line before it" about a line the page no longer showed): the server words what a
// line waits on, counted from its own queue — the page shows those words and keeps its own only for an older server
test("a waiting line shows the server's words for what it waits on, never its own guess about a predecessor", () => {
  let q = [];
  const a = Q.add(q, "first", []), b = Q.add(q, "second", []);
  Q.unknown(q, a.id, a.sid, "first", "sending…");
  Q.queued(q, b.id, b.sid, "second", "queued", null, "queued — 1 ahead");
  assert.equal(Q.label(b, false), "queued — 1 ahead");
  assert.equal(Q.label(a, true), "sending…");
  Q.settle(q, [{ id: a.sid, state: "delivered", label: "delivered" }, { id: b.sid, state: "queued", label: "queued" }]);
  assert.equal(Q.label(b, false), "queued", "its predecessor delivered: the server counts none ahead — no 'line before it'");
  assert.equal(a.state, "sent");
  Q.settle(q, [{ id: b.sid, state: "held", hold: "question", label: "waiting — at a question since 12:04 (Telegram)" }]);
  assert.equal(Q.label(b, false), "waiting — at a question since 12:04 (Telegram)");
  Q.settle(q, [{ id: b.sid, state: "queued" }]);   // an older server: no label → the page's own words
  assert.equal(Q.label(b, false), "waits for the line before it");
  Q.settle(q, [{ id: b.sid, state: "refused", why: "not-running", detail: "gone" }]);
  assert.equal(Q.label(b, false), "not delivered — is the session running?", "a refusal keeps the page's reason wording");
  q = Q.confirm(q, ["first"]);
  assert.deepEqual(q.map((x) => x.text), ["second"]);
});
