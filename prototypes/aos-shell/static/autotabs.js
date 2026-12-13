"use strict";
// Chat tabs that appear by themselves (CFG-1333, UN-118, UN-130 — the DEV 2026-12-06: "in afos <one project> is showing a
// session button with 3 long running tasks. <another> does not … also <a third> session is not showing in afos"; Q-1333-TABS "Live sessions + running
// jobs"): the pure half. The tabs used to be a hand-curated list per desktop — a project showed its jobs only if its tab
// happened to be open, and a session the Coordinator started had none. Now every live session and every project with a
// running tmux job gets a tab beside the hand-opened ones, without stealing focus. Closing such a tab remembers what was
// going then — the session's identity (pid and session id) and the running jobs' keys — and the tab stays away until
// something new comes: a new session, or a job key the memory has not seen; the memory is the desktop's, beside its tabs
// (aos/desktops.py `closed`). Tabs the user opened by hand are untouched. No DOM; loaded as a classic script (global
// `AutoTabs`) and required by node for tests/autotabs.test.mjs.
const AutoTabs = (() => {
  // what each project has going now, from GET /api/fleet-state: `sessions[p].live` with its `sid`, `background[p].jobs` that run
  function wanted(fs, coordinator) {
    const out = {};
    for (const [p, s] of Object.entries(fs?.sessions || {})) if (s && s.live && p !== coordinator) out[p] = { project: p, sid: s.sid || null, jobs: [] };
    for (const [p, b] of Object.entries(fs?.background || {})) {
      const run = (b?.jobs || []).filter((j) => j && j.state === "running").map((j) => j.key);
      if (!run.length || p === coordinator) continue;
      (out[p] ||= { project: p, sid: null, jobs: [] }).jobs = run;
    }
    return Object.values(out).sort((a, b) => a.project.localeCompare(b.project));
  }
  // a closed tab stays hidden while nothing new happened: the same session as then (or none now) and no job it did not see
  const hidden = (e, rec) => !!rec && (e.sid == null || e.sid === rec.sid) && e.jobs.every((k) => (rec.jobs || []).includes(k));
  // the tab list: the hand-opened tabs as they are, then a tab for everything going that has none yet and was not closed —
  // and for what stopped a moment ago and still lingers (`linger`, from sweep below: CFG-1391, a restart must not make it blink)
  function list(tabs, fs, closed, coordinator, linger) {
    const w = wanted(fs, coordinator), going = new Set(w.map((e) => e.project));
    const stay = (linger || []).filter((p) => !going.has(p)).map((p) => ({ project: p, sid: null, jobs: [], linger: true }));
    const auto = [...w, ...stay].sort((a, b) => a.project.localeCompare(b.project))
      .filter((e) => !tabs.includes(e.project) && !hidden(e, (closed || {})[e.project]));
    return { tabs: [...tabs, ...auto.map((e) => e.project)], auto: Object.fromEntries(auto.map((e) => [e.project, e])) };
  }
  // what to remember when the user closes a project's tab now; null when nothing is going (today's close: just gone)
  function closing(fs, project, coordinator) {
    const e = wanted(fs, coordinator).find((x) => x.project === project);
    return e ? { sid: e.sid, jobs: e.jobs } : null;
  }
  // the memory without the records that did their job — the project is back (a new session or a new job). A record of a
  // project with nothing going is kept: a poll that blinks (no sessions listed for a moment) must not resurrect closed tabs
  function prune(closed, fs, coordinator) {
    const w = Object.fromEntries(wanted(fs, coordinator).map((e) => [e.project, e]));
    return Object.fromEntries(Object.entries(closed || {}).filter(([p, rec]) => !w[p] || hidden(w[p], rec)));
  }
  // why the tab is there, for its tooltip
  const why = (e) => [e.sid ? "a live session" : null, e.jobs.length ? `${e.jobs.length} job${e.jobs.length === 1 ? "" : "s"} running` : null].filter(Boolean).join(", ")
    || "nothing going any more";
  const sig = (l) => l.tabs.join("|") + "#" + Object.keys(l.auto).join("|");

  // ---- closing by themselves (CFG-1391) ----
  // the DEV 2026-12-09: "tabs with no live session and no background jobs like <a project> should be closed in afos (i
  // already closed it manually)". The counterpart of the above: a session's tab — one he opened or one that came by itself — closes once
  // its project has had nothing going (no live session, no running job) for GRACE_MS. The grace is the fleet's own budget for a
  // relaunched session to appear (remote-session.sh START_WAIT, 180 s): a restart (cls → /exit → af, an account swap) is gone for
  // seconds, never that long, plus AFOS's own lag (the session list is cached 10 s, the page polls every 5 s). Not closed: the tab
  // he is on (it goes once he leaves it — he may be reading the `end` summary), one with an unsent draft or attachment chips, one
  // whose project the fleet state cannot judge (its machine does not answer, or the session list could not be read: unknown is
  // not ended, CFG-1321). The page's own clock, never stored: a reload gives every quiet tab the full grace again.
  const GRACE_MS = 180000;
  // a session's tab: a project here or project@machine — never the Coordinator, a persona's chat, the docked browser or a
  // document, a mail or a person (their keys carry a ":"), nor the first build's one-window-per-site tabs
  const isSession = (k, coordinator) => typeof k === "string" && !!k && k !== coordinator && !k.includes(":") && !/^site-\d+$/.test(k);
  // can the fleet state tell whether that tab's project has anything going? Here only when the session list was read; another
  // machine's only while that machine answers — its last snapshot is kept while it is silent, and before the first one there is none
  function judged(fs, k) {
    if (!fs) return false;
    const at = k.lastIndexOf("@");
    if (at < 0) return fs.sessions_read !== false;
    const row = (fs.machines?.list || []).find((m) => m.id === k.slice(at + 1));
    return !!(fs.machines?.multi && row && row.up === true);
  }
  // one look per poll. seen: {tab: when its project was last seen going — or could not be judged, or was first looked at}.
  // → { seen (the clocks to keep), close (hand tabs to take out now), linger (automatic tabs that stopped less than a grace ago) }
  function sweep({ tabs, fs, coordinator, seen, now, grace = GRACE_MS, active = null, keep = [] }) {
    const going = new Set(wanted(fs, coordinator).map((e) => e.project));
    const out = {}, close = [], linger = [], prev = seen || {};
    for (const p of going) out[p] = now;
    const quiet = (k) => {   // how long nothing has been going there, the clock kept in `out`
      out[k] = going.has(k) || !judged(fs, k) ? now : (prev[k] ?? now);
      return now - out[k];
    };
    const stays = (k) => k === active || keep.includes(k);
    const hand = (tabs || []).filter((k) => isSession(k, coordinator));
    for (const k of hand) if (quiet(k) >= grace && !stays(k)) { close.push(k); delete out[k]; }
    for (const k of Object.keys(prev)) {
      if (going.has(k) || hand.includes(k) || !isSession(k, coordinator)) continue;
      if (quiet(k) < grace || stays(k)) linger.push(k); else delete out[k];
    }
    return { seen: out, close, linger: linger.sort() };
  }
  // the tabs that hold something of his: words in the box (whitespace is none) or chips waiting to go with the next message
  const keeps = (tabs, drafts, att) => (tabs || []).filter((t) => String((drafts || {})[t] || "").trim() || ((att || {})[t] || []).length);
  // CFG-1478 (the user 2026-12-12: "a <project> tab was opened for no apparent reason"; "all i did was switching between desktops.
  // maybe other desktops somehow leaked state into this deskop"): the clocks above are the page's, so a hand tab of the desktop
  // he left was still in them and the next look made it linger HERE as a tab that came by itself. On a desktop switch: the
  // clocks and lingering tabs without the hand tabs of the desktop left (from) that are neither this desktop's (to) nor going
  // now — an automatic tab, which every desktop shows, keeps its clock and lingers on. → { seen, linger }
  function switched(seen, linger, from, to, fs, coordinator) {
    const going = new Set(wanted(fs, coordinator).map((e) => e.project)), mine = new Set(to || []);
    const gone = new Set((from || []).filter((k) => !mine.has(k) && !going.has(k)));
    return { seen: Object.fromEntries(Object.entries(seen || {}).filter(([k]) => !gone.has(k))), linger: (linger || []).filter((k) => !gone.has(k)) };
  }
  return { wanted, hidden, list, closing, prune, why, sig, GRACE_MS, isSession, judged, sweep, keeps, switched };
})();
if (typeof module !== "undefined") module.exports = AutoTabs;
