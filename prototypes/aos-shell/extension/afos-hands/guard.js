// AFOS hands (CFG-1328), the guard: a content script at document_start in every frame (about:blank and srcdoc frames
// included), so its capture listeners on window are registered BEFORE any script of the page — a page that later swallows
// keydown / pointerdown / mousedown with stopImmediatePropagation or preventDefault (review 2026-12-07, findings 3 and N2)
// cannot swallow the user's Esc, key or press (a click always follows a pointerdown; click itself is not his input — a
// page's label.click() is trusted too, round 6). It does nothing until a take-over is active in this frame
// (page.js sets S.active); it reads nothing. While a take-over is active it also watches the DOM: a frame inserted into the
// page, or an element that covers the view — inserted, or already there and shown or resized by a style, class or hidden
// change — aborts the take-over (N2: a transparent full-viewport iframe would catch his click where no guard is active).
// The worker injects this file again before page.js, so a frame that loaded before the extension did gets it too (its
// listeners then come after the page's). State lives under a Symbol in the isolated world, where no element id the page
// plants can shadow it (finding 9). Round 3 (N2): every trusted input is also relayed to the worker — throttled, the latest
// event time trailing — which stops any tab with a fill in progress, whichever frame got it (a frame no take-over reached:
// inside a closed shadow root, one that navigated). It carries the event's time, never what was typed or where.
(() => {
  const K = Symbol.for("afos.hands.core");
  if (globalThis[K]) return;
  const S = { active: false, stop: false, reason: "", who: "Coordinator", policy: {}, refs: [], bar: null, marks: [], leave: null };
  const core = { S, onUserStop: null, onAbort: null, onReady: null, clearNote: null, held: false };
  const RELAY_MS = 200;
  let last = 0, later = null, pendingAt = 0, lifting = null;
  const send = (at, more) => {   // resolves once the worker answered: for his first input after a fill, once the send block is gone
    try { if (typeof chrome !== "undefined" && chrome.runtime && chrome.runtime.id) return chrome.runtime.sendMessage({ type: "input", at, ...more }).catch(() => {}); } catch {}
    return Promise.resolve();
  };
  // Q-1328-11, review F1: his press on a stopped tab's Resume in the AFOS page (an element marked data-afos-resume="<tab>")
  // goes to the worker, with that tab — the server's resume then needs it; the worker counts it only from the AFOS page's own
  // top frame, so the same mark on any other page counts for nothing
  const resumeOf = (e) => { const r = e.target && e.target.closest ? e.target.closest("[data-afos-resume]") : null;
    const v = r ? r.getAttribute("data-afos-resume") : ""; return /^\d{1,12}$/.test(v || "") ? Number(v) : null; };
  // Review round 2 (2026-12-08): a Resume — AFOS's, or the banner's in a stopped page (page.js) — counts only with this
  // window settled: the document has the focus and has had it for FOCUS_MS (a window swapped away on the first press of a
  // double-click is no consent of his), it is visible, no pointer lock now nor one ended in the last FOCUS_MS (a lock that
  // parks the pointer on the button). The page cannot make it pass: a synthetic focus, blur or lock event is ignored or only
  // makes it stricter. AFOS's Resume: a completed press and release on the same Resume, settled at both, or Enter / Space on
  // it — a press dragged away tells nothing.
  // Review round 3: the focus time is reset AT the trusted blur and set at every trusted focus (a 0-ms timer for the reset let
  // a page that stalls its own thread get the focus change and his next press handled before the timer ran), and a press
  // that waited in the queue more than QUEUE_MS (performance.now() − its timeStamp: the page was stalling) counts for
  // nothing either. Leaving a frame of the page for its top document is a blur and a focus too: 0.5 s again.
  const FOCUS_MS = 500, ARM_MS = 3000, QUEUE_MS = 100;
  let focusAt = document.hasFocus() ? Date.now() : 0, lockEnd = 0, armed = null;
  window.addEventListener("focus", (e) => { if (e.isTrusted && e.target === window) focusAt = Date.now(); }, true);
  window.addEventListener("blur", (e) => { if (e.isTrusted && e.target === window) focusAt = 0; }, true);
  document.addEventListener("pointerlockchange", () => { lockEnd = Date.now(); }, true);
  core.settled = (e) => (!e || performance.now() - e.timeStamp <= QUEUE_MS) && document.visibilityState === "visible" &&
    document.hasFocus() && focusAt > 0 && Date.now() - focusAt >= FOCUS_MS && !document.pointerLockElement && Date.now() - lockEnd >= FOCUS_MS;
  const afosResume = (e) => {   // → the tab of his completed press on an AFOS Resume, or null
    const tab = resumeOf(e);
    if (e.type === "pointerdown") { armed = tab !== null && e.button === 0 && core.settled(e) ? { tab, at: Date.now() } : null; return null; }
    if (e.type === "pointerup") { const a = armed; armed = null; return a && tab === a.tab && Date.now() - a.at <= ARM_MS && core.settled(e) ? tab : null; }
    if (e.type === "keydown" && (e.key === "Enter" || e.key === " ") && !e.repeat && tab !== null && core.settled(e)) return tab;
    return null;
  };
  const relay = (at) => {
    if (at - last >= RELAY_MS) { last = at; send(at); return; }
    pendingAt = at;
    if (!later) later = setTimeout(() => { later = null; last = Date.now(); send(pendingAt); }, RELAY_MS - (at - last));
  };
  // Round 6: his input is a trusted pointerdown, mousedown or keydown — never a click, which a page's label.click() makes
  // trusted too. It lifts the send block at once: his own click comes ≥ ~50 ms after his pointerdown and then goes out
  // untouched. The one race left, Enter or Space as his first input while the block is up, is held once and the bar says so.
  // Q-1328-11: his press on the stopped tab's banner Resume (page.js, a closed shadow root) is taken here, first in line —
  // a page that swallows key, mouse and click events cannot keep it from the banner — and goes no further
  const ours = (e) => { if (core.onPress && core.onPress(e)) { e.preventDefault(); e.stopImmediatePropagation(); return true; } return false; };
  core.relayNow = (at) => send(at);   // the banner relays his press before it asks for the resume: the worker wants both
  const onInput = (e) => {
    if (!e.isTrusted) return;
    if (ours(e)) return;
    const tab = afosResume(e);
    if (tab !== null) send(Date.now(), { resume: tab });
    if (core.clearNote) core.clearNote();
    const once = e.type === "keydown" && core.held && (e.key === "Enter" || e.key === " ");
    if (once) { e.preventDefault(); e.stopImmediatePropagation(); }
    if (S.active && core.onUserStop) core.onUserStop();
    if (once && core.onReady) core.onReady(e.key === " " ? "Space" : "Enter");
    if (core.held && !lifting) lifting = send(Date.now()).finally(() => { core.held = false; lifting = null; });
    else relay(Date.now());
  };
  for (const t of ["keydown", "pointerdown", "mousedown"]) window.addEventListener(t, onInput, true);
  for (const t of ["pointerup", "mouseup", "click"]) {   // the banner's, and the release of a press on AFOS's Resume
    window.addEventListener(t, (e) => {
      if (!e.isTrusted || ours(e) || e.type !== "pointerup") return;
      const tab = afosResume(e);
      if (tab !== null) send(Date.now(), { resume: tab });
    }, true);
  }
  globalThis[K] = core;
})();
// The view check (round 4, 5), every 100 ms while a take-over is active in this frame, at a 3×3 grid of points: a frame that
// is new or resized since the take-over began, or a shadow host hit where its own box is not (its shadow content lies over
// the view: a closed root the DOM watch cannot see, an iframe, a PDF embed), newly over two of the nine points (the review's
// PDF over the left 45 % covers three), aborts it; so does anything newly over the Stop bar's own rectangle (its centre,
// the Stop button). Ordinary elements, and frames that were there all along, that come and go as the fill scrolls each
// field into view do not count.
(() => {
  const core = globalThis[Symbol.for("afos.hands.core")];
  if (!core || core.view) return;
  const S = core.S, FRAMES = "iframe, frame, object, embed", GRID = [0.15, 0.5, 0.85];
  const size = (el) => { const r = el.getBoundingClientRect(); return [r.width, r.height]; };
  let sizes = new Map();   // the frames there were when the take-over began, and their size
  const fresh = (el) => { const s = sizes.get(el), [w, h] = size(el); return !s || Math.abs(w - s[0]) > s[0] / 2 || Math.abs(h - s[1]) > s[1] / 2; };
  function coverers() {   // what lies over two of the nine points: a new or resized frame, or shadow content outside its host's box
    const n = new Map();
    for (const fy of GRID) for (const fx of GRID) {
      const x = innerWidth * fx, y = innerHeight * fy, h = document.elementFromPoint(x, y);
      if (!h || h === S.bar) continue;
      const r = h.getBoundingClientRect(), inside = x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
      if ((h.matches(FRAMES) && fresh(h)) || !inside) n.set(h, (n.get(h) || 0) + 1);
    }
    return new Set([...n].filter(([, c]) => c >= 2).map(([h]) => h));
  }
  function barCovered() {   // round 5: the Stop bar's own rectangle — its centre and the Stop button's — is no longer ours
    if (!S.bar || !S.bar.isConnected) return false;
    const boxes = [S.bar, S.stopBtn].filter(Boolean).map((el) => el.getBoundingClientRect());
    return boxes.some((r) => { const h = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!h && h !== S.bar; });
  }
  let start = new Set(), barStart = false, poll = null;
  const look = () => {
    if (!S.active || !core.onAbort) return;
    if (!barStart && barCovered()) return core.onAbort("the page covered the Stop bar — stopped");
    if ([...coverers()].some((h) => !start.has(h))) core.onAbort("the page covered the view — stopped");
  };
  core.view = {
    start() {
      sizes = new Map([...document.querySelectorAll(FRAMES)].map((f) => [f, size(f)]));
      start = coverers(); barStart = barCovered(); clearInterval(poll); poll = setInterval(look, 100);
    },
    stop() { clearInterval(poll); poll = null; },
  };
})();
// The DOM watch while a take-over is active in this frame: a frame inserted, an element laid over the view (round 2).
(() => {
  const core = globalThis[Symbol.for("afos.hands.core")];
  if (!core || core.watch) return;
  const S = core.S, FRAMES = "iframe, frame, object, embed";
  const INSERTED = "the page inserted a frame — stopped", COVERED = "the page covered the view — stopped";
  const big = (el) => { const r = el.getBoundingClientRect(); return r.width >= innerWidth * 0.9 && r.height >= innerHeight * 0.9; };
  const covers = (el) => {
    try { const p = getComputedStyle(el).position; return (p === "fixed" || p === "absolute") && big(el); } catch { return false; }
  };
  let before = new Set();   // what already lay over the view when the take-over began (an app's own full-screen shell)
  const over = (el) => !before.has(el) && (covers(el) || (el.matches(FRAMES) && big(el)));
  const overNow = () => new Set(document.elementsFromPoint(innerWidth / 2, innerHeight / 2).filter((el) => covers(el) || (el.matches(FRAMES) && big(el))));
  function verdict(n, added) {   // a new element holding a frame; an element, or a frame inside it, now over the view
    if (added && (n.matches(FRAMES) || n.querySelector(FRAMES))) return INSERTED;
    return over(n) || [...n.querySelectorAll(FRAMES)].some(over) ? COVERED : "";
  }
  const judge = (muts) => {
    if (!S.active || !core.onAbort) return;
    const seen = new Set();
    for (const m of muts) for (const n of m.type === "attributes" ? [m.target] : m.addedNodes) {
      if (n.nodeType !== 1 || n === S.bar || seen.has(n)) continue;
      seen.add(n);
      const why = verdict(n, m.type === "childList");
      if (why) return core.onAbort(why);
    }
  };
  const WATCH = { childList: true, subtree: true, attributes: true, attributeFilter: ["style", "class", "hidden", "width", "height"] };
  let mo = null;
  core.watch = (onAbort) => {
    core.onAbort = onAbort;
    if (mo) return;
    before = overNow(); core.view.start();
    mo = new MutationObserver(judge); mo.observe(document.documentElement, WATCH);
  };
  core.unwatch = () => { if (mo) mo.disconnect(); mo = null; core.view.stop(); core.onAbort = null; };
})();
