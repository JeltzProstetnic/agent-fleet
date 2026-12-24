"use strict";
// CFG-1366 (the DEV 2026-12-08: "a visible sent messages queue between the inputbox and the console because the delay between
// messages disappearing here and turning up in the console which can be quite long feel like a bug otherwise"): the pure half
// of the queue above a session tab's input box. A line he sends is "sending…" until the server took it, then "queued (session
// busy)" while the session works (else still "sending…": on its way to the console), and it leaves the queue once the
// session's transcript shows it — counted, so a line with the same words sent earlier is not taken for it. A refused line keeps
// its reason ("waits for your answer", …) until it is sent again or dismissed. No DOM; loaded as a classic script (global
// `SendQ`) and required by node for tests/sendq.test.mjs; the DOM half is app.js (renderSendQ, send).
// CFG-1379 (the DEV 2026-12-08 23:31 "ok what i tried to send didnt get sent": a 1.9 KB paste the session DID get was shown as
// refused — its driver outlived the server's 30-s wait): a send the server answers `why: "timeout"` is "unknown, checking…",
// never refused. It leaves like a sent line once the transcript shows it (confirm), or takes the driver's late verdict from
// the view's `sends` (settle): delivered → sent, refused → refused with the driver's reason and "send again".
// CFG-1442 (the user 2026-12-10: a line he sent twice by mistake hung in the queue for over an hour, delivered once by the send
// log; only a reload cleared it — the count above never saw its second copy): a sent or unknown line the transcript has not
// shown for STALE_MIN minutes while the session was idle turns "not confirmed" — × and "send again", as a refused one (stale).
// CFG-1591 (the user 2026-12-18: "alrady sent messages get stuck in the queue showing as not confirmed even after a turn between
// happened"): "not confirmed" is AFOS losing sight of a line, not a refusal — it still leaves once the transcript shows it.
// CFG-1457 hold (decided on the user's "i should not need to press send again for something easily automatable and predictable"):
// the lines queued behind a really refused one are `held` by the server — no button, never stale — and go in by themselves once
// it went in: its "send again" carries its send id (`again`), its × lets them go (app.js).
// CFG-1705 S1 (the owner, Q-1705-REDESIGN: exactly-once): every entry carries a PAGE-MINTED send id (`sid`, mintId) that goes
// with each POST as `send` — the server dedupes by it on disk, so "send again" (retry) re-sends the SAME line, never a new copy
// — and the server's `sends` name the lines by these ids and say what each waits on (`label`: "queued — 2 ahead", "waiting — at a
// question"), which the queue shows in place of its own guesses (never "waits for the line before it" about a line it no longer shows).
const SendQ = (() => {
  const STALE_MIN = 3;   // idle minutes without the line in the transcript before it is "not confirmed"
  let seq = 0;
  const norm = (t) => String(t ?? "").split(/\s+/).filter(Boolean).join(" ");
  const count = (seen, t) => (seen || []).reduce((n, s) => n + (norm(s) === t ? 1 : 0), 0);
  const find = (q, id) => (q || []).find((x) => x.id === id) || null;
  // the page's own id for a line (CFG-1705 S1): time + random, [A-Za-z0-9_-] only, under 64 characters — the server's valid_id
  const mintId = () => "pg-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 10);
  // seen: the user lines the session's transcript shows right now (the earlier copies, never this one)
  function add(q, text, seen) {
    const sid = mintId();
    const t = norm(text), it = { id: ++seq, sid, send: sid, text: t, sent: null, state: "sending", why: null, detail: null, note: null, seen0: [...(seen || [])], base: count(seen, t) };
    q.push(it);
    return it;
  }
  function took(q, id, sent) {   // the server delivered it: `sent` is the line the session got (attachment paths and all)
    const it = find(q, id);
    if (!it) return null;   // the transcript showed it before the POST came back
    it.state = "sent"; it.sent = norm(sent) || it.text; it.base = count(it.seen0, it.sent);
    return it;
  }
  // send: the server's id of the refused send, when it named one (CFG-1457 hold). unsure (CFG-1591): AFOS only lost sight of the
  // line ("not confirmed": stale, or a verdict the server forgot) — it may well be in, so confirm still lets it go once the
  // transcript shows it; a real refusal (nothing typed) stays until he sends it again or drops it
  function refuse(q, id, why, detail, send, unsure = false) {
    const it = find(q, id);
    if (!it) return null;
    it.state = "refused"; it.why = why || "not delivered"; it.detail = detail || null; it.unsure = !!unsure;
    if (send != null) it.send = send;
    return it;
  }
  // "send again": on its way once more, matched against the transcript as it is now; `again` the refused send's id, which the
  // server needs to type it before the lines held behind it (CFG-1457 hold)
  function retry(q, id, seen) {
    const it = find(q, id);
    if (!it) return null;
    const again = it.state === "refused" ? it.send ?? null : null;
    // the same page id goes again (CFG-1705 S1): the server knows the line by it and never makes a second copy
    Object.assign(it, { state: "sending", why: null, detail: null, sent: null, send: it.sid, note: null, quiet: null, wait: null, unsure: false, again, seen0: [...(seen || [])], base: count(seen, it.text) });
    return it;
  }
  function unknown(q, id, send, sent, note = null) {   // the server's `timeout` (CFG-1379): the driver is still at work — `send` is its id there (the page's own since CFG-1705)
    const it = find(q, id);
    if (!it) return null;
    it.state = "unknown"; it.send = send ?? it.sid; it.sent = norm(sent) || it.text; it.base = count(it.seen0, it.sent); it.wait = null; it.note = note || null; it.miss = 0;
    return it;
  }
  // CFG-1457 part 1: the server's `queued` — another line is being typed into that session; this one waits in AFOS's queue and
  // the server sends it itself, in order. Followed like an unknown one (settle); `note`: the server's words for what it waits on (CFG-1705)
  function queued(q, id, send, sent, wait = "queued", hold = null, note = null) {
    const it = unknown(q, id, send, sent, note);
    if (it) { it.wait = wait; it.hold = hold || null; }
    return it;
  }
  // CFG-1457 hold: the server's `held` — the line before it was refused; it goes in by itself once that one went in.
  // CFG-1471: `hold: "question"` — the session waits at a question; the line goes in by itself once that is answered
  const held = (q, id, send, sent, hold = null, note = null) => queued(q, id, send, sent, "held", hold, note);
  // the driver's late reason, as the immediate refusal would read (app.js deliver)
  const lateWhy = (s) => (s.why === "dialog" ? "waits for your answer" : s.why === "not-running" ? "not delivered — is the session running?" : "not delivered");
  // the view's `sends` (the driver's verdicts) applied to the unknown lines: typing keeps them, delivered makes them sent (the
  // transcript lets them go), refused offers "send again" with the reason; a send the server no longer knows (restarted) is
  // his call, with the console to check. Call confirm() first: a line the transcript shows is in, whatever the verdict says.
  function settle(q, sends) {
    if (!Array.isArray(sends)) return q;   // an older server: no verdicts
    for (const it of q || []) {
      if (it.state !== "unknown") continue;
      const s = sends.find((x) => x.id === it.send);
      // a view that was fetched before the POST answered has no entry for the line yet (CFG-1705: every line is one now, and
      // the polls overlap the POST): one such view is nothing; the server has lost the line only when two in a row lack it
      if (!s) { if ((it.miss = (it.miss || 0) + 1) >= 2) refuse(q, it.id, "not confirmed", "AFOS lost track of this line (restarted?) — look at the session's console before you send it again", null, true); continue; }
      it.miss = 0;
      if (s.state === "queued" || s.state === "held") { it.wait = s.state; it.hold = s.hold || null; it.note = s.label || null; }   // still behind the line before it (CFG-1457), held behind a refused one or for a question (CFG-1471); the server's words for it (CFG-1705)
      else if (s.state === "typing") { if (it.wait) it.wait = "typing"; it.hold = null; it.note = s.label || null; }   // a queued one's turn: being typed now
      else if (s.state === "delivered") { it.state = "sent"; it.wait = null; it.note = null; }   // its id stays: a repeat of it is a dup, never a new copy (CFG-1705)
      else if (s.state === "refused") { it.wait = null; it.note = null; refuse(q, it.id, lateWhy(s), s.detail || null); }
    }
    return q;
  }
  // the lines still waiting once the transcript shows `seen`; a refused one waits for him, whatever the transcript says — except
  // a "not confirmed" one (CFG-1591: a line typed mid-turn gets its transcript row only when the turn absorbs it, minutes later)
  const confirm = (q, seen) => (q || []).filter((it) => (it.state === "refused" && !it.unsure) || count(seen, it.sent || it.text) <= it.base);
  // CFG-1442: called after confirm and settle with a fresh view — `now` in ms, `busy` the session's state. A sent or unknown
  // line's clock (`quiet`) starts at the first look after the send and starts over while the session is busy (a line queued
  // behind long work is still on its way); STALE_MIN idle minutes later it is "not confirmed". A line whose POST is still out
  // is the server's to decide.
  function stale(q, now, busy) {
    for (const it of q || []) {
      if (it.state !== "sent" && it.state !== "unknown") continue;
      if (it.wait === "queued" || it.wait === "held") { it.quiet = null; continue; }   // waiting in AFOS's own queue: the server's to decide (CFG-1457)
      if (busy || it.quiet == null) it.quiet = now;
      else if (now - it.quiet >= STALE_MIN * 60000) refuse(q, it.id, "not confirmed", `the session's transcript has not shown this line for ${STALE_MIN} minutes `
        + "while it was idle — look at its console before you send it again, or drop it with ×", null, true);
    }
    return q;
  }
  const dismiss = (q, id) => (q || []).filter((it) => it.id !== id);
  // the server's own words for a waiting line first (CFG-1705 S1: what it waits on, counted there); the page's wording only
  // where the server gave none (an older server)
  const label = (it, busy) => (it.state === "refused" ? it.why : it.note && it.state === "unknown" ? it.note : it.wait === "queued" ? "waits for the line before it"
    : it.wait === "held" ? (it.hold === "question" ? "held — goes in by itself once the question is answered" : "held — goes in by itself after the line before it")
    : it.wait === "typing" ? "sending…" : it.state === "unknown" ? "unknown, checking…"
    : it.state === "sent" && busy ? "queued (session busy)" : "sending…");
  return { STALE_MIN, add, took, refuse, retry, unknown, queued, held, settle, confirm, stale, dismiss, label, norm, mintId };
})();
if (typeof module !== "undefined") module.exports = SendQ;
