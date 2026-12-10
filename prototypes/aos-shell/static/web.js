"use strict";
// Website widgets (UN-094, CFG-1230) — the pure half: what a widget shows and what its header says; static/web-ui.js
// draws it. The DEV Q-WEB-WIDGET "Many, each with its own address"; Q-1230 7: "when a site cannot show inside the widget, AFOS
// opens it in a normal tab of the user's Chrome automatically, and the widget says so in one line (with the ↗ still there) …
// at most once per address the user entered or picked — never a loop of tabs". With the AFOS frames extension (CFG-1229)
// every site shows; without it the site's own headers decide (the server reads them: /api/site). No DOM; loaded as a
// classic script (global `Web`) and required by node for tests/web.test.mjs.
const Web = (() => {
  const isWeb = (k) => typeof k === "string" && /^web-\d+$/.test(k);
  const origin = (u) => { try { return new URL(u).origin; } catch { return null; } };
  const host = (u) => { try { return new URL(u).host; } catch { return u || ""; } };
  function presetOf(url, presets) {   // the preset whose site this is (same origin), else null
    const o = origin(url);
    if (!o || o === "null") return null;
    return Object.keys(presets || {}).find((k) => origin(presets[k].url) === o) || null;
  }
  // the header: a preset's own name on its own site ("Home Assistant"), else the page's title, else its host
  function label(url, site, presets) {
    const p = presetOf(url, presets);
    if (p) return presets[p].name;
    return (site?.title || "").trim() || host(url);
  }
  // → { show: "frame" | "note" | "wait", open: ask Chrome to open it now, note: the one line }
  // ext: the extension (undefined until the probe answered); site: the server's answer (undefined until it came);
  // opened: the address Chrome already opened by itself for this widget; tried: this page already asked, and it failed
  function decide({ url, ext, site, opened, tried, name }) {
    const frame = { show: "frame", open: false, note: "" };
    if (!url || ext === undefined) return { show: "wait", open: false, note: "" };
    if (ext === true) return frame;
    const who = name || host(url);
    if (!site) return { show: "wait", open: false, note: `Checking whether ${who} can show here …` };
    if (site.frame !== "refused") return frame;   // it allows framing, or it did not answer: the browser shows what it gets
    // what happened first: in a narrow widget the line is cut at its end
    const why = "won't show inside AFOS without the AFOS frames extension";
    if (opened === url) return { show: "note", open: false, note: `${who} opened in a Chrome tab — it ${why}; ↗ opens it again` };
    if (tried) return { show: "note", open: false, note: `${who} ${why} — ↗ opens it in Chrome` };
    return { show: "note", open: true, note: `Opening ${who} in a Chrome tab — it ${why}` };
  }
  return { isWeb, host, presetOf, label, decide };
})();
if (typeof module !== "undefined") module.exports = Web;
