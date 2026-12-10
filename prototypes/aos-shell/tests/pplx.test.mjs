// CFG-1300, Q-PPLX-SOURCES: static/pplx.js is the pure half of the Perplexity sources rendering — an entry's sources array
// into the numbered items the page draws as clickable links. node --test prototypes/aos-shell/tests/pplx.test.mjs (and
// tests/test_pplx_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/pplx.js");

test("sources become numbered 'title — site' items, keeping the numbers they were cited with ([n] in the text)", () => {
  const src = [
    { n: 1, title: "Wikipedia", url: "https://en.wikipedia.org/wiki/Test", site: "en.wikipedia.org" },
    { n: 3, title: "MDN", url: "http://developer.mozilla.org/en-US/docs/Web", site: "developer.mozilla.org" },
  ];
  assert.deepEqual(P.sourceItems(src), [
    { n: 1, title: "Wikipedia", site: "en.wikipedia.org", url: "https://en.wikipedia.org/wiki/Test" },
    { n: 3, title: "MDN", site: "developer.mozilla.org", url: "http://developer.mozilla.org/en-US/docs/Web" },
  ]);
  // an older entry without numbers: its position
  assert.deepEqual(P.sourceItems([{ url: "https://a.org/x" }]).map((s) => [s.n, s.title]), [[1, "a.org"]]);
});

test("a citation without a title shows its site; a site equal to the title is not repeated by the page", () => {
  const items = P.sourceItems([{ n: 1, title: "", url: "https://example.com/page1", site: "example.com" }]);
  assert.deepEqual(items, [{ n: 1, title: "example.com", site: "example.com", url: "https://example.com/page1" }]);
  assert.equal(P.lineOf(items[0]), "example.com");
  assert.equal(P.lineOf({ title: "Wikipedia", site: "en.wikipedia.org" }), "Wikipedia — en.wikipedia.org");
});

test("only a str http(s) URL becomes a link: javascript:, data:, ftp:, a number, a missing url are dropped", () => {
  const src = [
    { n: 1, title: "ok", url: "https://ok.org/", site: "ok.org" },
    { n: 2, title: "js", url: "javascript:alert(1)", site: "" },
    { n: 3, title: "data", url: "data:text/html,hi", site: "" },
    { n: 4, title: "ftp", url: "ftp://x.org/f", site: "x.org" },
    { n: 5, title: "num", url: 7, site: "" },
    { n: 6, title: "none" },
    "junk", null,
    { n: 9, title: "ok2", url: "http://ok2.org/p", site: "ok2.org" },
  ];
  assert.deepEqual(P.sourceItems(src).map((s) => [s.n, s.url]), [[1, "https://ok.org/"], [9, "http://ok2.org/p"]]);
  assert.equal(P.safeUrl("https://a.b/c"), "https://a.b/c");
  for (const bad of ["https://", "javascript:alert(1)", "data:x", "ftp://a.b", "", null, undefined, 7, ["https://a.b"]]) assert.equal(P.safeUrl(bad), null, String(bad));
});

test("empty or missing sources give an empty array", () => {
  assert.deepEqual(P.sourceItems([]), []);
  assert.deepEqual(P.sourceItems(null), []);
  assert.deepEqual(P.sourceItems(undefined), []);
  assert.deepEqual(P.sourceItems("x"), []);
});
