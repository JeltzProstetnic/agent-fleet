"use strict";
// Chat attachments and baskets (CFG-1265, CFG-1273, UN-116, Q-ATTACH-HOW) — the pure half: what a drag or a paste
// carries, what a target takes, how a chip and a basket are named; static/attach-ui.js draws them, aos/attachments.py and
// aos/baskets.py are the server's half. The DEV: 📎 left of the mic, drag-and-drop, Ctrl+V; chips above the input go with the
// next message; the collections a Drop area holds are "baskets" (the 📎's ▾ attaches one; Documents › baskets comes
// forward while something is dragged). An AFOS item travels as a REF (an id the server listed: {up}, {doc}, {fs},
// {basket, item}) — never a path. No DOM; loaded as a classic script (global `Attach`) and required by node for
// tests/attach.test.mjs.
const Attach = (() => {
  const REF = "application/x-afos-ref";     // a document, a folder-tree file or a basket item AFOS listed itself
  const TILE = "application/x-afos-tile";   // any other tile (project, person, persona): moved by drag, never basket content
  const UPLOAD_MAX = 50 * 1024 * 1024;      // as aos/attachments.UPLOAD_MAX
  const REF_KEYS = [["up"], ["doc"], ["fs"], ["basket", "item"]];
  const types = (dt) => [...(dt?.types || [])];

  // a chat takes files and AFOS items; a basket also text and links — but never a project, person or persona tile
  function accepts(dtTypes, where) {
    const t = new Set(dtTypes || []);
    if (t.has("Files") || t.has(REF)) return true;
    if (where !== "basket" || t.has(TILE)) return false;
    return t.has("text/uri-list") || t.has("text/plain");
  }
  const validRef = (r) => !!r && typeof r === "object" && REF_KEYS.some((ks) => Object.keys(r).length === ks.length
    && ks.every((k) => typeof r[k] === "string" && r[k].length > 0 && r[k].length <= 200));
  function parseRef(s) {   // { ref, name, kind } from a REF payload, or null
    try {
      const v = JSON.parse(s);
      return v && validRef(v.ref) ? { ref: v.ref, name: String(v.name || "item").slice(0, 200), kind: String(v.kind || "file"), size: +v.size || 0 } : null;
    } catch { return null; }
  }
  const refPayload = (ref, name, kind, size) => JSON.stringify({ ref, name, kind, size: size || 0 });
  // words become a text snippet, a lone http(s) address a link
  function classify(text) {
    const s = (text || "").trim();
    if (!s) return null;
    return /^https?:\/\/[^\s]+$/i.test(s) ? { url: s } : { text: s };
  }
  // → { files: [File], refs: [{ref, name, kind, size}], extra: [{url} | {text}] } — what the drop brings to `where`
  function read(dt, where) {
    const out = { files: [], refs: [], extra: [] }, t = types(dt);
    if (!dt || !accepts(t, where)) return out;
    if (t.includes(REF)) { const r = parseRef(dt.getData(REF)); if (r) out.refs.push(r); return out; }
    if (dt.files && dt.files.length) { out.files = [...dt.files]; return out; }
    if (where !== "basket") return out;
    const uri = t.includes("text/uri-list") ? (dt.getData("text/uri-list") || "").split(/\r?\n/).find((l) => l && !l.startsWith("#")) : "";
    const c = classify(uri) || classify(dt.getData("text/plain"));
    if (c) out.extra.push(c);
    return out;
  }
  // a pasted screenshot arrives as "image.png": it gets a name that says when (pasted-20261204-031522.png)
  function pastedName(name, type, now = new Date()) {
    if (name && !/^image\.(png|jpe?g|gif|webp|bmp)$/i.test(name)) return name;
    const p = (n) => String(n).padStart(2, "0");
    const ext = (/^image\/(png|jpeg|gif|webp|bmp)$/.exec(type || "")?.[1] || (name || "").split(".").pop() || "png").replace("jpeg", "jpg");
    return `pasted-${now.getFullYear()}${p(now.getMonth() + 1)}${p(now.getDate())}-${p(now.getHours())}${p(now.getMinutes())}${p(now.getSeconds())}.${ext}`;
  }
  function size(n) {
    if (!n) return "";
    if (n < 1024) return `${n} B`;
    if (n < 1024 * 1024) return `${Math.round(n / 1024)} KB`;
    return `${(n / 1024 / 1024).toFixed(n < 10 * 1024 * 1024 ? 1 : 0)} MB`;
  }
  function short(name, max = 28) {   // the middle goes, the extension stays: "a-very-long-rep…rt.pdf"
    const s = String(name || "");
    if (s.length <= max) return s;
    const dot = s.lastIndexOf("."), ext = dot > 0 && s.length - dot <= 8 ? s.slice(dot) : "";
    const keep = max - ext.length - 1, head = Math.ceil(keep * 0.7);
    return s.slice(0, head) + "…" + s.slice(s.length - ext.length - (keep - head), s.length - ext.length) + ext;
  }
  const count = (n) => (n ? `${n} item${n === 1 ? "" : "s"}` : "empty");
  const basketLabel = (b) => `${b.name} · ${count((b.items || []).length)}`;
  // the icon a chip or a basket item draws (CSS .fi kinds): a link, a snippet, else the file's type
  const iconOf = (it) => (it.kind === "link" ? "link" : it.kind === "text" ? "text" : it.type || it.kind || "file");
  const tooBig = (f) => !!f && f.size > UPLOAD_MAX;
  // a file's type by its extension, as the server's (aos/recent.py KINDS) — for the icon of a chip not yet saved
  const KINDS = { document: ["odt", "docx", "doc", "rtf"], sheet: ["ods", "xlsx", "xls", "csv"], slides: ["odp", "pptx", "ppt"], pdf: ["pdf"],
    text: ["md", "txt", "json", "yaml", "yml"], audio: ["wav", "mp3", "flac", "ogg", "m4a"], video: ["mp4", "mkv", "webm", "mov"],
    image: ["png", "jpg", "jpeg", "webp", "gif", "svg"] };
  const kindOf = (name) => { const e = /\.([^./\\]+)$/.exec(name || "")?.[1]?.toLowerCase(); return Object.keys(KINDS).find((k) => KINDS[k].includes(e)) || "file"; };
  const key = (ref) => JSON.stringify(Object.keys(ref).sort().map((k) => [k, ref[k]]));   // one chip per item
  // CFG-1441: the machine lines AFOS puts at the end of a line, for the session only — the view line (aos/uictx.py; it holds
  // no bracket) and, before it, the docked page's or document's line (aos/dock.py, aos/office.py page_line)
  const VIEW_TAIL = /\s*\[AFOS view: [^[\]]*\]$/, PAGE_TAIL = /\s*\[AFOS: he is looking at [\s\S]*\]$/;
  // a line the session got: "<text> [attached: `p1`, https://…] [AFOS: …] [AFOS view: …]" → his text and the attachments,
  // for the log's chips; the machine lines are not his and are never drawn
  function splitLine(raw) {
    const line = String(raw || "").replace(VIEW_TAIL, "").replace(PAGE_TAIL, "");
    const m = /^(.*?)\s*\[attached: (.+)\]$/s.exec(line);
    if (!m) return { text: line, files: [] };
    const parts = m[2].match(/`[^`]*`|"[^"]*"|https?:\/\/[^\s,\]]+/g) || [];
    const own = (p) => { const n = p.split(/[\\/]/).pop(); return /\/attachments\/\d{4}-\d{2}-\d{2}\//.test(p) ? n.replace(/^[0-9a-f]{8}-(?=.)/, "") : n; };
    const files = parts.map((p) => (/^[`"]/.test(p) ? { path: p.slice(1, -1), name: own(p.slice(1, -1)) } : { url: p, name: p.replace(/^https?:\/\//, "") }));
    return files.length ? { text: m[1], files } : { text: line, files: [] };
  }
  return { REF, TILE, UPLOAD_MAX, accepts, parseRef, refPayload, validRef, classify, read, pastedName, size, short, basketLabel, iconOf, tooBig, kindOf, key, splitLine };
})();
if (typeof module !== "undefined") module.exports = Attach;
