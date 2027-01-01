"use strict";
// The taskbar icon's loading cue (CFG-1729; the user 2026-12-23: "applications started through the bottom afos taskbar dont get a
// loading indication visually on the taskbar icon"). From the click the entry's button shows the cue (app.js: .launching); it ends
// when the launch call says there is nothing to wait for (refused, a window brought forward, a tray or system icon, Chrome docked —
// the docked browser shows itself), when the taskbar list reports the app running, when a LibreOffice app's new document docked in
// the chat has its window — or at TIMEOUT_MS, and then the page says the app did not start. Pure, no DOM; loaded as a classic
// script (global `LaunchCue`) and required by node for tests/launchcue.test.mjs.
const LaunchCue = (() => {
  const cue = { TIMEOUT_MS: 60000 };   // LibreOffice's first start can take half a minute; the list itself is reread every 20 s
  const keyOf = (x) => x.win || x.id;   // what the taskbar button's data-app names
  function begin(p, x, now) {
    const key = keyOf(x);
    p[key] = { id: x.id, name: x.name || "The app", since: now, wait: null };
    return key;
  }
  // the launch call's answer: what the cue waits for now, if anything
  function answer(p, key, x, r) {
    const e = p[key];
    if (!e) return;
    if (!r || !r.ok || r.docked) { delete p[key]; return; }
    if (r.office) { delete p[key]; return; }   // CFG-1507 C3: the embedded office's new-document dialog is the feedback
    if (r.dock) { if (r.dock.office) e.wait = { office: r.dock.office }; else delete p[key]; return; }
    if (x.running || x.win || !/^app:/.test(x.id || "")) { delete p[key]; return; }
    e.wait = { running: x.id };
  }
  function ready(e, apps, docs) {
    if (!e.wait) return false;
    if (e.wait.running) return [...((apps && apps.pinned) || []), ...((apps && apps.start) || [])].some((a) => a.id === e.wait.running && a.running);
    return (docs || []).some((d) => d.key === e.wait.office && d.ready);
  }
  // the list or the docked documents changed, or time passed: which cues end — done (it runs) or failed (the timeout)
  function settle(p, apps, docs, now) {
    const done = [], failed = [];
    for (const [key, e] of Object.entries(p)) {
      if (ready(e, apps, docs)) { done.push(key); delete p[key]; }
      else if (now - e.since >= cue.TIMEOUT_MS) { failed.push({ key, name: e.name }); delete p[key]; }
    }
    return { done, failed };
  }
  const on = (p, key) => !!p[key];
  const message = (name) => `${name} did not start`;
  return Object.assign(cue, { keyOf, begin, answer, settle, on, message });
})();
if (typeof module !== "undefined") module.exports = LaunchCue;
