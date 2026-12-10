"use strict";
// CFG-1392 (the DEV 2026-12-09: "thats a lot of gpu for a few animated spinners and gifs... is this normal or do we have a
// performance issue?"; "is there a way to save on compute while afos window is minimized or tab in background"). Two things
// every poll of the page uses; loaded first, before anything that polls:
// - The ticker: every periodic timer does no work at all while the page is hidden (minimized, another tab in front); when it
//   is shown again each timer that skipped a tick runs once, at once, so nothing on screen looks stale. A timer marked
//   {hidden: true} is an exception that keeps running (none needs to today: the docked browser hides its window from its own
//   visibilitychange listener, the automatic cls's deadline is kept by the session itself). Pure, the environment passed in
//   (tests/quiet.test.mjs); Quiet.every is the page's.
// - Redraw only what changed: a poll builds its nodes as before and hands them to kids / swap, which keep what is on the page
//   when it already looks the same (its markup) — no node touched, no style, layout or paint; attr / text set a value only
//   when it differs. A node kept that way keeps its listeners: every one here reads what it needs when it is clicked, or
//   only what its markup shows.
const Quiet = (() => {
  function ticker(env) {
    const jobs = new Set();
    const run = (j) => { j.last = env.now(); try { j.fn(); } catch (e) { (typeof reportError === "function" ? reportError : console.error)(e); } };
    const tick = (j) => () => { if (env.hidden() && !j.keep) { pause(j); return; } run(j); };
    const start = (j) => { if (!j.timer) j.timer = env.every(tick(j), j.ms); };
    const pause = (j) => { if (j.timer) { env.stop(j.timer); j.timer = null; } };
    // hidden: the intervals themselves stop — not even an empty callback fires (Chrome would still wake for one each second)
    env.onHide(() => { for (const j of jobs) if (!j.keep) pause(j); });
    // shown: each one whose period passed since it last ran runs once, at once (reported if it throws, the others still
    // run), then ticks again from now
    env.onShow(() => {
      for (const j of [...jobs]) {
        if (j.keep || j.timer) continue;
        if (env.now() - j.last >= j.ms) run(j);
        if (jobs.has(j)) start(j);
      }
    });
    function every(ms, fn, opts = {}) {
      const j = { fn, ms, last: env.now(), timer: null, keep: !!opts.hidden };
      jobs.add(j);
      if (j.keep || !env.hidden()) start(j);
      return { stop: () => { pause(j); jobs.delete(j); } };
    }
    const active = () => [...jobs].map((j) => j.ms).sort((a, b) => a - b);   // the periods of the timers running now
    return { every, active };
  }

  // ---- the DOM half (the page only) ----
  // a node's markup as the page will show it: a desktop's display aliases are applied to what is drawn (app.js), so a fresh
  // node is aliased before it is compared with one already on the page
  const alias = (n) => { if (typeof ALIAS !== "undefined" && ALIAS && typeof aliasNode === "function") aliasNode(n); return n; };
  const markup = (n) => (n.nodeType === 1 ? n.outerHTML : n.nodeType === 3 ? "\u0000" + n.data : "");
  const nodes = (list) => list.flat(Infinity).filter((n) => n != null && n !== false)
    .map((n) => alias(n instanceof Node ? n : document.createTextNode(String(n))));
  // parent's children become `list` — unless they already look the same; true when they were replaced
  function kids(parent, ...list) {
    const want = nodes(list), have = [...parent.childNodes];
    if (have.length === want.length && have.every((c, i) => markup(c) === markup(want[i]))) return false;
    parent.replaceChildren(...want);
    return true;
  }
  // `old` on the page becomes `fresh` — unless it already looks the same; returns the node that is on the page
  function swap(old, fresh) {
    if (!old || !fresh) return old;
    if (markup(old) === markup(alias(fresh))) return old;
    old.replaceWith(fresh);
    return fresh;
  }
  // `old` made to look like `fresh` touching only what differs: an attribute, a text, a child — the same shape kept node by
  // node, a child of another kind (or a different number of them) replaced. ONLY for nodes whose listeners read everything
  // at the moment they run (a kept node keeps its own listeners): today the background strip, where a row's hover changes
  // every poll ("last active 7 s ago") while the row itself stays, and the persona dots (their hover says "asked 4 min ago";
  // a dot made anew restarts its pulse). Returns the node on the page.
  function morph(old, fresh) {
    if (!old || !fresh) return old;
    if (old.nodeType !== fresh.nodeType || old.nodeName !== fresh.nodeName) { old.replaceWith(fresh); return fresh; }
    if (old.nodeType === 3) { if (old.data !== fresh.data) old.data = fresh.data; return old; }
    if (old.nodeType !== 1 || old.outerHTML === alias(fresh).outerHTML) return old;
    for (const a of [...old.attributes]) if (!fresh.hasAttribute(a.name)) old.removeAttribute(a.name);
    for (const a of [...fresh.attributes]) if (old.getAttribute(a.name) !== a.value) old.setAttribute(a.name, a.value);
    const ok = [...old.childNodes], fk = [...fresh.childNodes];
    if (ok.length !== fk.length) old.replaceChildren(...fk);
    else ok.forEach((c, i) => morph(c, fk[i]));
    return old;
  }
  function attr(e, name, v) {   // null / false: no attribute; true: an empty one
    if (v == null || v === false) { if (e.hasAttribute(name)) e.removeAttribute(name); return; }
    const s = v === true ? "" : String(v);
    if (e.getAttribute(name) !== s) e.setAttribute(name, s);
  }
  function text(e, v) { const s = v == null ? "" : String(v); if (e.textContent !== s) e.textContent = s; }
  function html(e, v) { if (e._html !== v) { e.innerHTML = v; e._html = v; } }   // constants only, as every innerHTML here
  function style(e, prop, v) { if (e.style.getPropertyValue(prop) !== v) e.style.setProperty(prop, v); }

  const page = typeof document !== "undefined" ? ticker({
    every: (fn, ms) => setInterval(fn, ms), stop: (t) => clearInterval(t), hidden: () => document.hidden, now: () => Date.now(),
    onShow: (fn) => document.addEventListener("visibilitychange", () => { if (!document.hidden) fn(); }),
    onHide: (fn) => document.addEventListener("visibilitychange", () => { if (document.hidden) fn(); }),
  }) : null;
  // fn at every whole minute of the clock (a display in minutes: the taskbar's clock, "5 min ago") — not every few seconds;
  // hidden: no timer at all, and when shown, once if a minute turned meanwhile
  function minutely(fn) {
    let t = 0, last = Date.now();
    const arm = () => { clearTimeout(t); t = setTimeout(() => { last = Date.now(); fn(); arm(); }, 60000 - (Date.now() % 60000) + 5); };
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) { clearTimeout(t); t = 0; return; }
      if (Math.floor(Date.now() / 60000) !== Math.floor(last / 60000)) { last = Date.now(); fn(); }
      arm();
    });
    if (!document.hidden) arm();
  }
  return { ticker, every: page ? page.every : null, active: page ? page.active : null, minutely, kids, swap, morph, attr, text, html, style, markup };
})();
if (typeof module !== "undefined") module.exports = Quiet;
