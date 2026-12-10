"use strict";
// A session's background work in its chat window (CFG-1270, UN-118 — the DEV: "the background agents are not visible from the
// chat window"; Q-PRIO-1269-1271: a session's subagents and its tmux jobs). The pure half: what the strip above a session
// tab's input shows and says, from GET /api/fleet-state's `background` (aos/agents.py). No DOM; loaded as a classic
// script (global `Bg`) and required by node for tests/bg.test.mjs.
const Bg = (() => {
  const SHOWN = 3;   // running rows the strip shows before "all"; finished ones only under "all"
  const WORD = { running: "running", done: "done", failed: "failed", stopped: "stopped", ended: "ended without a report" };
  const CONF = "of a confidential session — what it does stays in its console";
  function dur(s) {   // a runtime: "45 s", "11 min", "1 h 05", "1 d 2 h"
    s = Math.max(0, Math.round(s || 0));
    if (s < 60) return `${s} s`;
    if (s < 3600) return `${Math.floor(s / 60)} min`;
    if (s < 86400) return `${Math.floor(s / 3600)} h ${String(Math.floor((s % 3600) / 60)).padStart(2, "0")}`;
    return `${Math.floor(s / 86400)} d ${Math.floor((s % 86400) / 3600)} h`;
  }
  const hhmm = (t) => (t ? new Date(t * 1000).toTimeString().slice(0, 5) : "?");
  const gib = (x) => (x.unit === "MiB" ? `${(x.amount / 1024).toFixed(1)} GiB` : `${x.amount} ${x.unit || ""}`.trim());
  const of = (fs, p) => fs?.background?.[p] || null;
  const plural = (n, w) => `${n} ${w}${n === 1 ? "" : "s"}`;
  const ran = (x, now) => dur((x.ended || now) - (x.started || x.ended || now));
  const span = (x, word, time) => (x.state === "running" ? `running for ${time}` : `${word} after ${time}`) + ` (started ${hhmm(x.started)})`;

  function agentRow(a, now) {   // type, label, runtime, state; while it runs, what it does now
    const hidden = a.type == null && a.label == null, time = ran(a, now), word = WORD[a.state] || a.state;
    const type = hidden ? "agent" : String(a.type || "agent").split(":").pop(), run = a.state === "running";
    const title = (hidden ? `an agent ${CONF}` : `${type}${a.model ? ` (${a.model})` : ""} · ${a.label || "no label"}`) + ` · ${span(a, word, time)}` +
      (run && a.last ? `; last active ${dur(now - a.last)} ago` : "") + (run && a.step ? `\nnow: ${a.step}` : "") +
      (a.parent ? "\nstarted by another of its agents" : "");
    return { kind: "agent", key: a.id || `agent@${a.started}`, state: a.state, word, type, label: hidden ? "" : a.label || "",
      time, since: run ? a.started : null, ended: a.ended, step: run ? a.step || null : null, nested: !!a.parent, title };
  }
  function jobRow(j, now) {   // a tmux job: its label, progress, GPU lease; finished with its exit code
    const hidden = j.label == null, time = ran(j, now), run = j.state === "running";
    const word = j.state === "failed" ? `failed${j.rc != null ? ` · exit ${j.rc}` : ""}` : WORD[j.state] || j.state;
    const gpu = j.gpu ? (j.gpu.queued != null ? `GPU queued #${j.gpu.queued}` : `GPU ${gib(j.gpu)}`) : null;
    const step = run ? [j.pct != null ? `${j.pct} %` : null, hidden ? null : j.detail, gpu].filter(Boolean).join(" · ") || null : null;
    const label = hidden ? "" : `${j.seq ? j.seq + " " : ""}${j.label}`;
    const title = (hidden ? `a job ${CONF}` : `tmux job · ${label}`) + ` · ${span(j, word, time)}` + (step ? ` · ${step}` : "") +
      (j.state === "done" && j.rc != null ? ` · exit ${j.rc}` : "");
    return { kind: "job", key: j.key, state: j.state, word, type: "job", label, pct: j.pct, time, since: run ? j.started : null,
      ended: j.ended, step, nested: false, title };
  }
  function running(b) {
    return { agents: (b?.agents || []).filter((a) => a.state === "running").length, jobs: (b?.jobs || []).filter((j) => j.state === "running").length };
  }
  const runWords = (c) => [c.agents ? plural(c.agents, "agent") : null, c.jobs ? plural(c.jobs, "job") : null].filter(Boolean).join(" and ");
  function rows(b, now, all) {   // the strip: running rows first, finished ones (newest end first) only under "all"
    const list = [...(b?.agents || []).map((a) => agentRow(a, now)), ...(b?.jobs || []).map((j) => jobRow(j, now))];
    const run = list.filter((r) => r.state === "running");
    const fin = list.filter((r) => r.state !== "running").sort((x, y) => (y.ended || 0) - (x.ended || 0));
    const shown = all ? [...run, ...fin] : run.slice(0, SHOWN), c = running(b);
    const head = [run.length ? `${runWords(c)} running` : "nothing running", fin.length ? `${fin.length} finished` : null].filter(Boolean).join(" · ");
    return { shown, hidden: list.length - shown.length, running: run.length, finished: fin.length, head };
  }
  // no tab badge (CFG-1392, the DEV 2026-12-09: "the background jobs with their spinners dont need to be shown in the tab button")
  return { SHOWN, dur, of, agentRow, jobRow, rows };
})();
if (typeof module !== "undefined") module.exports = Bg;
