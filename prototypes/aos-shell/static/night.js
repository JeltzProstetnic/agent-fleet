"use strict";
// Care, loop, AFK and DND made intuitive (CFG-1259, UN-111 — the DEV: "make this whole care loop afk dnd stuff intuitive on the
// afos UI ASAP") and the usage (CFG-1269, UN-118): the pure half of the moon, the account chip, a session tab's ↻▾ ☾ badge
// and CRI ring, and the top line's long-running tasks — what each shows and says, and the whole-message lines a control types
// (the server builds and checks them again: aos/nightcare.py). No DOM; loaded as a classic script (global `Night`) and
// required by node for tests/night.test.mjs.
const Night = (() => {
  // the context bar's bands (CRI, CFG-1242): statusline-command.sh ctx_colour
  const BANDS = [[80, "red"], [60, "orange"], [50, "yellow"], [0, "green"]];
  const band = (pct) => BANDS.find(([lo]) => (pct || 0) >= lo)[1];
  // the 7-day segment's bands (the statusline's band_colour): green, cyan, orange, yellow, red
  const WEEK = [[80, "red"], [70, "yellow"], [60, "orange"], [50, "cyan"], [0, "green"]];
  const weekBand = (pct) => WEEK.find(([lo]) => (pct || 0) >= lo)[1];
  const R = 5, C = 2 * Math.PI * R;
  function ring(pct) {   // a 12-px ring: the filled arc is the context used
    const f = Math.max(0, Math.min(100, pct || 0)) / 100;
    return { r: R, c: C, dash: [C * f, C * (1 - f)] };
  }
  const ringTitle = (x) => `context ${x.pct} %` + (x.used_k != null ? ` · ${x.used_k}k tokens used` + (x.size ? ` of ${Math.round(x.size / 1000)}k` : "") : "");

  // the account chip's one symbol (UN-115): the most restrictive state wins; the title lists them all
  function status(fs) {
    const dnd = !!fs?.dnd?.on, afk = !!fs?.afk?.on, care = fs?.care?.state === "active", armed = fs?.care?.state === "armed";
    const parts = [dnd ? "Do not disturb: messages held for one digest, decisions parked" : null,
      afk ? "AFK: questions go to Telegram" : null,
      care ? `care is on${fs.care.scope?.length ? " for " + fs.care.scope.join(", ") : " for every live session"} (restart at ${fs.care.threshold} %)` : armed ? "care is armed: it starts once AFK is on" : null].filter(Boolean);
    const key = dnd ? "dnd" : afk ? "afk" : care ? "care" : "none";
    return { key, title: parts.length ? parts.join(" · ") : "here: no DND, no AFK, no care" };
  }
  function fiveTitle(f) {   // CFG-1291: an account's 5-hour window (Max has one, Ultra none)
    if (!f) return "";
    return `${f.pct ?? "?"} % of the 5-hour window · resets ${f.clock || "?"}${f.countdown ? ` (in ${f.countdown})` : ""}`;
  }
  function weekTitle(u) {
    if (!u) return "no weekly window known (cswap's status is missing)";
    const pace = u.expected == null || u.ahead == null ? "" : ` · ${u.ahead ? "ahead of" : "behind"} pace: ${u.expected} % expected by now`;
    return `${u.alias} · ${u.pct ?? "?"} % of the 7-day window · resets ${u.clock || "?"}${u.countdown ? ` (in ${u.countdown})` : ""}${pace}`;
  }

  // a session tab's loop control (Q-AFOS-TABSTATE): ↻ switches it, ▾ picks a mode
  const LOOP_MODES = [
    { mode: "on", label: "Until no work", hint: "restarts itself until its handover has no next task" },
    { mode: "count", label: "N restarts", hint: "at most this many restarts" },
    { mode: "until", label: "Until a time", hint: "until this clock time (HH:MM)" },
    { mode: "items", label: "Until items", hint: "until these backlog items are done ([x] or [?])" },
    { mode: "off", label: "Off", hint: "the loop ends" }];
  function loopTitle(loop) {
    if (loop?.on) return `looping — ${loop.left}. click: loop off · ▾: another mode`;
    const was = loop?.state === "ended" ? `${loop.left}. ` : "";
    return `${was}loop: click: loop until no work is left (it clears and restarts itself) · ▾: N restarts, a time, items`;
  }
  const TIME = /^([01]\d|2[0-3]):[0-5]\d$/, ITEM = /^[A-Za-z]{2,8}-\d{1,5}$/;
  const parseItems = (text) => [...new Set(String(text || "").split(/[\s,;]+/).filter((w) => ITEM.test(w)).map((w) => w.toUpperCase()))];
  function loopLine(b) {   // the same words as aos/nightcare.py loop_line
    if (b?.mode === "on") return "loop";
    if (b?.mode === "off") return "loop off";
    if (b?.mode === "count") { const n = +b.n; return Number.isInteger(n) && n >= 1 && n <= 99 ? `loop ${n}` : null; }
    if (b?.mode === "until") return TIME.test(b.at || "") ? `loop ${b.at}` : null;
    if (b?.mode === "items") return Array.isArray(b.items) && b.items.length && b.items.length <= 12 && b.items.every((i) => ITEM.test(i)) ? "loop " + [...new Set(b.items.map((i) => i.toUpperCase()))].join(" ") : null;
    return null;
  }
  function careLine(on, projects, threshold) {   // aos/nightcare.py care_line, without the live check
    if (!on) return "care off";
    if (!projects.every((p) => /^[A-Za-z0-9._-]{1,60}$/.test(p))) return null;
    const t = threshold === "" || threshold == null ? null : +threshold;
    if (t != null && !(Number.isInteger(t) && t >= 50 && t <= 90)) return null;   // 50–90 since CFG-1458
    return ["care", ...new Set(projects), ...(t ? [String(t)] : [])].join(" ");
  }

  // the night control's symbol (CFG-1383, the DEV: "c a r e o f f should show sun instead of moon, d.n.d. -> symbol is red,
  // a.f.k. -> symbol is yellow, both together: red" + "partial care: come up with something between sun and moon"): the shape
  // says care — a sun while it is off (or only armed), the moon while it watches every live session, a sun at the horizon
  // while it watches only some of them — and the colour says DND (red, also with AFK) or AFK alone (yellow). "Every live
  // session" is this machine's (another machine's session, `project@machine`, is never care's here), the Coordinator and the
  // caretaker left out as care leaves them out (aos/nightcare.py covers).
  function careCover(fs) {
    const c = fs?.care;
    if (!c || c.state !== "active") return { cover: c?.state === "armed" ? "armed" : "off", scope: [], off: [] };
    const off = Object.entries(fs.sessions || {}).filter(([n, s]) => s?.live && !s.care && !n.includes("@") && !s.caretaker
      && n !== fs.coordinator && n !== c.project).map(([n]) => n);
    return { cover: c.scope?.length && off.length ? "some" : "every", scope: c.scope || [], off };
  }
  // CFG-1751 (Q-1751-ROUTE, the user 2026-12-24: "Caretaker when care is on"; amends CFG-1442): a line typed below a docked
  // browser, a document, a message or the viewer goes to the caretaker while a care shift is active and its session is live —
  // its local key; another machine's copy (`project@machine`) only when it is the one live session of that project — else to
  // the Coordinator as before. → {to: the session key, caretaker: whether that is the caretaker, not the Coordinator}
  function lineTo(fs, coordinator) {
    const c = fs?.care, ss = fs?.sessions || {}, home = { to: coordinator, caretaker: false };
    if (!c || c.state !== "active" || !c.project || c.project === coordinator) return home;
    if (ss[c.project]?.live) return { to: c.project, caretaker: true };
    const remote = Object.keys(ss).filter((n) => n.startsWith(c.project + "@") && ss[n]?.live);
    return remote.length === 1 ? { to: remote[0], caretaker: true } : home;
  }
  // its toast once the line is on its way, and when it was refused: the session it went to by name (about: " — about …")
  const lineWho = (to, caretaker) => (caretaker ? `the caretaker ${to}` : "the Coordinator");
  const lineSaid = (to, caretaker, about) => `Sent to ${lineWho(to, caretaker)}${about || ""}; its answer comes in its tab`;
  const lineRefused = (to, caretaker, why) => `Not sent — ${why}. The line waits in ${caretaker ? `${to}'s` : "the Coordinator's"} tab with "send again"`;
  function symbol(fs) {
    const { cover, scope, off } = careCover(fs), dnd = !!fs?.dnd?.on, afk = !!fs?.afk?.on;
    const icon = cover === "every" ? "moon" : cover === "some" ? "dusk" : "sun";
    const tone = dnd ? "red" : afk ? "yellow" : "normal";
    const careWords = cover === "every" ? "care for every live session" : cover === "some" ? `care for ${scope.join(", ")} only — not ${off.join(", ")}`
      : cover === "armed" ? "care is armed: it starts once AFK is on" : "care is off";
    const toneWords = dnd ? (afk ? "do not disturb and AFK" : "do not disturb") : afk ? "AFK" : "no DND, no AFK";
    return { icon, tone, cover, words: `${careWords} · ${toneWords}` };
  }

  // the moon (Q-AFOS-NIGHT): its shape and colour are symbol()'s; a click is good night, or good morning
  function moon(fs) {
    const on = !!fs?.dnd?.on, job = fs?.sending, busy = !!job && !job.done;
    const next = busy ? job.lines.find((l) => l.state !== "sent") : null;
    const title = busy ? `typing ${next ? next.line : "…"} into the Coordinator — one line at a time, while it is idle`
      : on ? "Good morning: switch do not disturb and care off (AFK goes back to what it was) · ▾: the parts one by one"
        : "Good night: do not disturb, AFK and care for every live session, in one click · ▾: the parts one by one";
    return { on, busy, title: `Now: ${symbol(fs).words}\n${title}` };
  }

  // CFG-1381 (the DEV: "projects with active subproject sessions are not visible enough, i want the same golden border around the
  // parent project but dashed line"): the projects — in their order — that are not live themselves but have a live session
  // somewhere below them in the registry's Parent column; a project that is live keeps its own solid border
  function subLive(projects) {
    const list = projects || [], byName = new Map(list.map((p) => [p.name, p])), marked = new Set();
    for (const p of list) {
      if (!p.live) continue;
      for (let q = byName.get(p.parent), n = 0; q && n < 8; q = byName.get(q.parent), n++) if (!q.live) marked.add(q.name);
    }
    return list.filter((p) => marked.has(p.name)).map((p) => p.name);
  }

  // the top line (UN-118): what the console's statusline shows as long-running — GPI jobs and the card's leases
  const gib = (mib, unit) => (unit === "MiB" ? `${(mib / 1024).toFixed(1)} GiB` : `${mib} ${unit || ""}`.trim());
  function taskText(t) {
    if (t.kind === "lease") return t.queued != null ? `GPU queued #${t.queued} · ${t.project} ${t.job} · ${gib(t.amount, t.unit)}`
      : `GPU · ${t.project} ${t.job} · ${gib(t.amount, t.unit)}${t.minutes != null ? ` · ${t.minutes} min` : ""}`;
    const p = t.done ? "done" : t.pct != null ? `${t.pct} %` : "…";
    return [`${t.seq ? t.seq + " " : ""}${t.label}`, p, t.detail].filter(Boolean).join(" · ");
  }
  // CFG-1402 (the DEV 2026-12-09: "to save space and sensory overload in the top afos bar …", then "they should appear right of
  // infrastructure under the title Jobs, with up to three bars below, and the dropdown show the details"): the top bar's Jobs
  // block — the title, one bar for each of the first three entries in the server's order (GPI's rank, then the held leases,
  // then the queue), "+n" for the entries beyond them, and every entry's details for its dropdown. A bar: a job's progress;
  // a job without one empty; a job just done and a held lease full (green, amber); a queued lease empty and dim (CSS).
  const BARS = 3;
  function jobView(t) {
    const state = t.kind === "lease" ? (t.queued != null ? "queued" : "held") : t.done ? "done" : "run";
    const fill = state === "done" || state === "held" ? 100 : state === "run" && t.pct != null ? Math.max(0, Math.min(100, t.pct)) : 0;
    return { text: taskText(t), kind: t.kind, state, fill, gpu: t.kind === "lease" };
  }
  function jobs(tasks) {
    const rows = (tasks || []).map(jobView), more = Math.max(0, rows.length - BARS);
    return { head: more ? `Jobs +${more}` : "Jobs", more, empty: !rows.length, bars: rows.slice(0, BARS), rows, menuHead: `Jobs (${rows.length})`,
      title: rows.length ? `Jobs — ${rows.length} long-running: background jobs with their progress, GPU leases (the console's statusline) · click: the details`
        : "Jobs — none now: background jobs with their progress and GPU leases (the console's statusline) show here",
      none: "none now — a background job with its progress, or a GPU lease, shows here while it runs or waits" };
  }

  // parked decisions (Q-AFOS-PARKED): asked one by one when DND ends or the user is back (CFG-1430); only the ones the user
  // has not answered are listed; a confidential session's are a count only
  function parkedTitle(list) {
    if (!list?.length) return "";
    return `${list.length} parked decision${list.length > 1 ? "s" : ""} — asked one by one when DND ends or the user is back: ` +
      list.map((d) => (d.id || d.text ? [d.id, d.text].filter(Boolean).join(" ") : "(confidential)")).join("; ");
  }
  // CFG-1531 (the user 2026-12-14: "afos should indicate if a session is i a worktree somehow"): a session that runs in a
  // worktree of its project — {name, branch} from fleet-session.sh list — carries "worktree: <name>" on its tab and its pane;
  // a confidential one's names stay in its console (name null): "worktree" alone. Nothing for a session in its main checkout.
  function worktree(wt) {
    if (!wt || (wt.name !== null && !wt.name)) return null;
    const what = wt.name ? `the git worktree ${wt.name}${wt.branch ? ` on branch ${wt.branch}` : ""}` : "a git worktree";
    return { text: wt.name ? `worktree: ${wt.name}` : "worktree",
      title: `this session runs in ${what} — its files are not the project's main checkout` };
  }
  return { band, weekBand, ring, ringTitle, status, weekTitle, fiveTitle, LOOP_MODES, loopTitle, parseItems, loopLine, careLine, lineTo, lineSaid, lineRefused, symbol, moon,
    subLive, taskText, jobs, parkedTitle, worktree };
})();
if (typeof module !== "undefined") module.exports = Night;
