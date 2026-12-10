"use strict";
// Perplexity sources (CFG-1300, Q-PPLX-SOURCES: "Numbered links under the answer"): the pure half — a chat entry's sources array
// into the [{n, title, site, url}] the page draws as numbered links, "title — site"; only a str http(s) URL becomes a link (a
// javascript: or data: URL in a stored entry never does). No DOM; loaded as a classic script (global `Pplx`) and required by
// node for tests/pplx.test.mjs.
const Pplx = (() => {
  /** A source's address as the page may link it: a str http(s) URL with a host, else null. */
  function safeUrl(url) {
    if (typeof url !== "string" || !url) return null;
    try {
      const u = new URL(url);
      return (u.protocol === "http:" || u.protocol === "https:") && u.hostname ? url : null;
    } catch { return null; }
  }
  /** The sources an assistant entry carries (entry.sources) as numbered items. n is the [n] marker in the text (the server
   * numbers by position in the API's list), else the position here; a source without a usable URL is dropped and the others
   * keep their numbers. */
  function sourceItems(sources) {
    if (!Array.isArray(sources)) return [];
    const out = [];
    sources.forEach((s, i) => {
      const url = s && typeof s === "object" ? safeUrl(s.url) : null;
      if (!url) return;
      const site = (typeof s.site === "string" && s.site) || new URL(url).hostname;
      out.push({ n: Number.isInteger(s.n) && s.n > 0 ? s.n : i + 1, title: (typeof s.title === "string" && s.title) || site, site, url });
    });
    return out;
  }
  /** One line per source: "title — site", the site alone when it is the title (a citation without a title). */
  const lineOf = (s) => s.title + (s.site && s.site !== s.title ? " — " + s.site : "");
  const api = { sourceItems, safeUrl, lineOf };
  if (typeof module !== "undefined") module.exports = api;
  return api;
})();
