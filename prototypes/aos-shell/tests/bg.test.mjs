// CFG-1270 (UN-118 — the DEV: "the background agents are not visible from the chat window"; Q-PRIO-1269-1271: a session's
// subagents and its tmux jobs): static/bg.js is the pure half — what a session tab's badge and the strip above its input
// show and say, from GET /api/fleet-state's `background` (aos/agents.py).
// node --test prototypes/aos-shell/tests/bg.test.mjs (tests/test_bg_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const Bg = createRequire(import.meta.url)("../static/bg.js");
const NOW = 1_796_000_000;
const agent = (o) => ({ id: "a1", type: "general-purpose", label: "CFG-1267 persona own chat", model: "claude-opus-5-5", state: "running",
  started: NOW - 600, ended: null, last: NOW - 20, step: "Bash(python3 -m pytest -q)", parent: null, ...o });
const job = (o) => ({ key: "v@1", label: "Voice batch alpha", detail: "IndexTTS-2", pct: 40, seq: null, state: "running", rc: null,
  started: NOW - 3700, ended: null, gpu: null, ...o });

test("a runtime in words: seconds, minutes, hours, days", () => {
  const got = [0, 45, 60, 719, 3600, 3900, 86400 + 7200].map(Bg.dur);
  console.log("durations:", got.join(" | "));
  assert.deepEqual(got, ["0 s", "45 s", "1 min", "11 min", "1 h 00", "1 h 05", "1 d 2 h"]);
  assert.equal(Bg.dur(-5), "0 s");
});

test("a running agent's row: its type, its label, how long it runs, what it does now", () => {
  const r = Bg.agentRow(agent({ type: "voltagent-research:research-analyst" }), NOW);
  console.log("agent row:", JSON.stringify(r));
  assert.equal(r.kind, "agent"); assert.equal(r.state, "running");
  assert.equal(r.type, "research-analyst", "a plugin agent's own name, without its bundle");
  assert.equal(r.label, "CFG-1267 persona own chat"); assert.equal(r.time, "10 min"); assert.equal(r.since, NOW - 600);
  assert.equal(r.step, "Bash(python3 -m pytest -q)");
  assert.match(r.title, /research-analyst \(claude-opus-5-5\) · CFG-1267 persona own chat · running for 10 min/);
  assert.match(r.title, /last active 20 s ago/); assert.match(r.title, /now: Bash\(python3 -m pytest -q\)/);
});

test("finished agents: done, failed, stopped, ended without a report — their runtime is fixed, no step", () => {
  const rows = ["done", "failed", "stopped", "ended"].map((s) => Bg.agentRow(agent({ state: s, ended: NOW - 100, step: null }), NOW));
  console.log("finished:", rows.map((r) => `${r.state}:${r.word}:${r.time}`).join(" "));
  assert.deepEqual(rows.map((r) => r.word), ["done", "failed", "stopped", "ended without a report"]);
  assert.ok(rows.every((r) => r.time === "8 min" && r.step == null && r.since == null), "a finished one does not tick");
  assert.match(rows[0].title, /done after 8 min/);
  assert.equal(Bg.agentRow(agent({ parent: "p1" }), NOW).nested, true);
});

test("a job's row: its label, its progress, its GPU; finished with its exit code", () => {
  const r = Bg.jobRow(job({ gpu: { amount: 8704, unit: "MiB", queued: null } }), NOW);
  console.log("job row:", JSON.stringify(r));
  assert.equal(r.kind, "job"); assert.equal(r.type, "job"); assert.equal(r.label, "Voice batch alpha");
  assert.equal(r.pct, 40); assert.equal(r.time, "1 h 01"); assert.equal(r.step, "40 % · IndexTTS-2 · GPU 8.5 GiB");
  assert.equal(Bg.jobRow(job({ gpu: { amount: 8704, unit: "MiB", queued: 2 } }), NOW).step, "40 % · IndexTTS-2 · GPU queued #2");
  const ok = Bg.jobRow(job({ state: "done", rc: 0, ended: NOW - 30, pct: null, detail: null }), NOW);
  const bad = Bg.jobRow(job({ state: "failed", rc: 3, ended: NOW - 30 }), NOW);
  assert.equal(ok.word, "done"); assert.equal(bad.word, "failed · exit 3"); assert.equal(ok.time, "1 h 01");
  assert.equal(Bg.jobRow(job({ seq: "2/4" }), NOW).label, "2/4 Voice batch alpha");
});

test("a confidential session's rows name nothing: an agent, a job", () => {
  const a = Bg.agentRow(agent({ id: null, type: null, label: null, model: null, step: null }), NOW);
  const j = Bg.jobRow(job({ key: "job-0", label: null, detail: null }), NOW);
  console.log("confidential:", JSON.stringify([a.type, a.label, a.title, j.label, j.title]));
  assert.equal(a.type, "agent"); assert.equal(a.label, ""); assert.equal(j.label, "");
  assert.match(a.title, /confidential/); assert.match(j.title, /confidential/);
});

test("the strip: running rows first (at most 3 until 'all'), finished ones behind 'all', newest end first", () => {
  const b = { agents: [agent({ id: "r1" }), agent({ id: "r2" }), agent({ id: "d1", state: "done", ended: NOW - 500 }), agent({ id: "d2", state: "failed", ended: NOW - 50 })],
    jobs: [job({ key: "j1" }), job({ key: "j2", state: "done", rc: 0, ended: NOW - 10 })] };
  const few = Bg.rows(b, NOW, false), all = Bg.rows(b, NOW, true);
  console.log("few:", few.shown.map((r) => r.key).join(","), "+", few.hidden, "| all:", all.shown.map((r) => r.key).join(","), "| head:", few.head);
  assert.deepEqual(few.shown.map((r) => r.key), ["r1", "r2", "j1"]); assert.equal(few.hidden, 3);
  assert.deepEqual(all.shown.map((r) => r.key), ["r1", "r2", "j1", "j2", "d2", "d1"]); assert.equal(all.hidden, 0);
  assert.equal(few.head, "2 agents and 1 job running · 3 finished");
  assert.equal(Bg.rows({ agents: [agent({ state: "done", ended: NOW - 5 })], jobs: [] }, NOW, false).head, "nothing running · 1 finished");
  assert.equal(Bg.rows(null, NOW, false).shown.length, 0);
});

// CFG-1392 (the DEV 2026-12-09: "the background jobs with their spinners dont need to be shown in the tab button at all"): no
// badge for the tab button any more — only the strip above the open tab's input says what runs
test("a session's background work is found by its tab, and there is no tab badge any more", () => {
  const b = { agents: [agent(), agent({ id: "x", state: "done", ended: NOW })], jobs: [job()] };
  assert.equal(Bg.badge, undefined);
  assert.deepEqual(Bg.of({ background: { alpha: b } }, "alpha"), b); assert.equal(Bg.of({}, "alpha"), null);
  assert.equal(Bg.rows(b, NOW, false).head, "1 agent and 1 job running · 1 finished");
});
