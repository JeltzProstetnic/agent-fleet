"use strict";
// The top row at a glance (UN-121) — the pure half: the VRAM bar under Performance (CFG-1284), the machines' microdots under
// Infrastructure (CFG-1285), the version dots of Settings (CFG-1286) and Home's placeholder dots (CFG-1287): their colours
// and what each says on hover. The data rides on GET /api/fleet-state ("glance") and GET /api/deps; the DOM is glance-ui.js.
// No DOM; loaded as a classic script (global `Glance`) and required by node for tests/glance.test.mjs.
const Glance = (() => {
  // the VRAM bar's colours: the CRI bands the DEV chose for it (Q-VRAM-COLOUR) — green < 60, yellow 60–80, orange 80–90, red ≥ 90
  const VRAM = [[90, "red"], [80, "orange"], [60, "yellow"], [0, "green"]];
  const vramBand = (pct) => VRAM.find(([lo]) => (pct || 0) >= lo)[1];
  const gib = (mib) => `${(mib / 1024).toFixed(1)} GiB`;
  function vramTitle(v) {   // Q-VRAM-BAR: used/total, load, temperature, the lease holders with their amounts
    if (!v) return "";
    if (v.up === false) return `${v.label} — not reachable (${v.machine === "WSL" ? "nvidia-smi does not answer" : `the ${v.machine} does not answer`})`;
    const res = v.resource || "gpu:wsl-4090", windows = !v.machine || v.machine === "WSL" ? ", Windows apps included" : "";
    const lines = [`${v.label ? `${v.label} — ` : ""}VRAM ${(v.used / 1024).toFixed(1)} of ${gib(v.total)} in use (${Math.round(v.pct)} %) — the whole card${windows}`,
      `GPU load ${v.util ?? "?"} % · ${v.temp ?? "?"} °C`];
    if (!v.lease_ok) lines.push("the lease service (AFD) not reachable: no tick");
    else if (!v.holders.length) lines.push(`fleet jobs' lease (${res}): none`);
    else lines.push(`fleet jobs' lease (${res}), the tick: ${gib(v.leased)}`, ...v.holders.map((h) => `• ${h.project} · ${h.job} · ${gib(h.amount)}`));
    for (const q of v.queued || []) lines.push(`waiting: ${q.project} · ${q.job} · ${gib(q.amount)}`);
    return lines.join("\n");
  }
  // CFG-1314 (the DEV: "3 parts, 1st is the 4090, second and third the z8"): the line's parts in order; an old answer is one card
  const vramParts = (v) => (!v ? [] : Array.isArray(v) ? v : [v]);
  const vramLineTitle = (v) => vramParts(v).map(vramTitle).join("\n\n");

  // the machines' microdots (Q-INFRA-DOTS): green reachable, red an always-on one down, grey an often-off one off
  const DOT = { up: "green", down: "red", off: "grey" };
  const infraTitle = (d) => `${d.name} · ${d.port ? `${d.host}:${d.port}` : d.host || "?"} · ${d.up ? `${d.ms} ms` : "not reachable"}`;
  // a top-row item's hover: what the item is, then the state under it
  const itemTitle = (base, lines) => [base, (lines || []).filter(Boolean).join("\n")].filter(Boolean).join("\n\n");

  // House's dots (CFG-1287; the item was Home until CFG-1407): placeholders until Home Assistant is connected (its device
  // states are P3)
  const HOME_DOTS = 4;
  const HOME_TITLE = "House devices — placeholders, not connected yet (CFG-1287).\nComing: the first devices' power states — " +
    "lights on or off, heaters heating or not; later person detection on a camera, with alerts.";

  // Settings › Versions (CFG-1286): the groups in the DEV's order (Q-DEPS-LIST) and each row's dot (Q-DEPS-DOTS) — an untracked
  // row (a local path or a git checkout) draws a hollow ring, not a colour
  const DEP_GROUPS = [["tools", "Fleet tools"], ["runtimes", "Runtimes"], ["mcp", "MCP servers"]];
  const depDot = (state) => (state === "untracked" ? "hollow" : state);
  return { vramBand, gib, vramTitle, vramParts, vramLineTitle, DOT, infraTitle, itemTitle, HOME_DOTS, HOME_TITLE, DEP_GROUPS, depDot };
})();
if (typeof module !== "undefined") module.exports = Glance;
