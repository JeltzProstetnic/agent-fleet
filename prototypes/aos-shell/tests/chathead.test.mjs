// The chat widget's header and tab row (UN-093, CFG-1228; UN-090, CFG-1219) — the pure half (static/chathead.js): the
// session tabs' short names, the bookmarks bar's buttons and folders. The DEV UN-093: "shorten to 3 letter shortnames (cfg,
// <the first three of a project>)"; the DEV 2026-12-07 for two projects that share a prefix: "Initials of the parts" — first
// 3 letters for a one-word name; a clash between projects uses the initials of the name's parts (agent-fleet → af,
// agent-fleet-pro → afp, agent-fleet-mobile → afm, eMotion → emo, eMotion.implementation → emi).
// node --test prototypes/aos-shell/tests/chathead.test.mjs (tests/test_chathead_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/chathead.js");

test("the short-name rule, as a table (the DEV's examples and a fleet's projects)", () => {
  const fleet = ["cfg-agent-fleet", "x9rn", "crunch", "life", "eMotion", "eMotion.implementation", "agent-fleet", "agent-fleet-pro",
    "agent-fleet-mobile", "infrastructure", "institute", "ivory", "iv-agent-tools", "x4"];
  const want = {
    "cfg-agent-fleet": "cfg", x9rn: "x9r", crunch: "cru", life: "lif",            // UN-093: the first three characters
    eMotion: "emo", "eMotion.implementation": "emi",                                 // a clash: the one-word name keeps its three,
    "agent-fleet": "af", "agent-fleet-pro": "afp", "agent-fleet-mobile": "afm",     // the others take the initials of their parts
    infrastructure: "inf", institute: "ins", ivory: "ivo", "iv-agent-tools": "iva", x4: "x4" };
  const got = C.names(fleet);
  console.log(JSON.stringify(got));
  assert.deepEqual(got, want);
});

test("without the clash a many-part name keeps its first three letters", () => {
  assert.deepEqual(C.names(["agent-fleet", "life"]), { "agent-fleet": "age", life: "lif" });
  assert.deepEqual(C.names(["eMotion.implementation"]), { "eMotion.implementation": "emo" });
});

test("clashes the rule does not settle are still made unique, never two tabs with one name", () => {
  // two one-word names: longer prefixes
  assert.deepEqual(C.names(["crunch", "crumbs"]), { crunch: "crun", crumbs: "crum" });
  // two many-part names whose initials clash too: the last part's next letters
  assert.deepEqual(C.names(["agent-fleet", "agent-factory"]), { "agent-fleet": "afl", "agent-factory": "afa" });
  // a many-part name's initials that hit another name's three letters move on
  const r = C.names(["afp", "agent-fleet-pro", "agent-fleet"]);
  assert.equal(new Set(Object.values(r)).size, 3, JSON.stringify(r));
  assert.equal(r.afp, "afp");
  // the same name twice is one name
  assert.deepEqual(C.names(["life", "life"]), { life: "lif" });
  assert.deepEqual(C.names([]), {});
});

test("short(): one name against the others it is shown with", () => {
  const all = ["eMotion", "eMotion.implementation", "cfg-agent-fleet"];
  assert.equal(C.short("eMotion.implementation", all), "emi");
  assert.equal(C.short("cfg-agent-fleet", all), "cfg");
  assert.equal(C.short("brand-new", all), "bra");   // not in the list: its own three letters
});

test("the bookmarks row is his bar: its own left-to-right order, folders as folders, sub-folders nested", () => {
  // the DEV 2026-12-07 (after a History ranking showed a dead "reader" link): "that cant be correct, i dont even know what the
  // "reader" is and the link is dead. use my bar order for now and include the folders" — aos/apps.py bookmarks() walks the
  // bar depth-first and labels each link with its folder path ("News / Tech"); the tree comes back from that, in that order
  const favs = [
    { id: "fav:1", name: "GitHub", url: "https://github.com/", folder: "" },
    { id: "fav:2", name: "ORF", url: "https://orf.at/", folder: "News" },
    { id: "fav:3", name: "Heise", url: "https://heise.de/", folder: "News / Tech" },
    { id: "fav:4", name: "Golem", url: "https://golem.de/", folder: "News / Tech" },
    { id: "fav:5", name: "Standard", url: "https://derstandard.at/", folder: "News" },
    { id: "fav:6", name: "YouTube", url: "https://youtube.com/", folder: "" },
  ];
  const show = (items) => items.map((x) => (x.kind === "link" ? x.fav.name : { [x.name]: show(x.items) }));
  const t = C.tree(favs);
  console.log(JSON.stringify(show(t)));
  assert.deepEqual(show(t), ["GitHub", { News: ["ORF", { Tech: ["Heise", "Golem"] }, "Standard"] }, "YouTube"]);
  assert.deepEqual(C.tree([]), []);
  assert.deepEqual(C.tree(undefined), []);
  assert.equal(C.top, undefined, "no ranking by use any more");
});
