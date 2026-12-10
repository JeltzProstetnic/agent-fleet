// CFG-1267 (UN-117, the DEV's Q-PERSONA-OWNCHAT "Lightweight persona chat"): static/pchat.js is the pure half of a persona's own
// chats — the tab ids (one per chat: persona:<key>, persona:<key>~<n>), what a tab and the ▾ say, the session suggestion's
// button. node --test prototypes/aos-shell/tests/pchat.test.mjs (tests/test_pchat_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/pchat.js");

test("a persona's chat tab names its persona, its chat and its number", () => {
  assert.equal(P.isTab("persona:companion"), true);
  assert.equal(P.isTab("cfg-agent-fleet"), false);
  assert.equal(P.isTab(null), false);
  assert.deepEqual(["persona:companion", "persona:companion~2", "persona:coordinator-local"].map(P.personaOf),
    ["persona:companion", "persona:companion", "persona:coordinator-local"]);
  assert.deepEqual(["persona:companion", "persona:companion~2", "persona:coordinator-local"].map(P.chatOf),
    ["companion", "companion~2", "coordinator-local"]);
  assert.deepEqual(["persona:companion", "persona:companion~2", "persona:companion~9"].map(P.numberOf), [1, 2, 9]);
  assert.equal(P.personaOf("work"), null);
  assert.equal(P.tabOf("companion~3"), "persona:companion~3");
});

test("a tab reads the persona's name, the chat's number past the first, and the brain behind it", () => {
  assert.equal(P.tabName("Companion", "persona:companion"), "Companion");
  assert.equal(P.tabName("Companion", "persona:companion~2"), "Companion (2)");
  assert.equal(P.brainText(false, "Agent fleet (Claude Code)"), "Claude (chat only)");   // on the fleet: the lightweight chat
  assert.equal(P.brainText(true, "Azure AI (work)"), "Azure AI (work)");
});

test("Chat directly says where it goes", () => {
  assert.match(P.directTitle("Companion", false, "Agent fleet (Claude Code)"), /Companion's own chat.*Claude.*no tools/);
  assert.equal(P.directTitle("Hans", true, "Azure AI (work)"), "Hans's own chat, on Azure AI (work)");
  assert.doesNotMatch(P.directTitle("Companion", false, "x"), /Coordinator/);   // UN-117: no more pointing at the Coordinator tab
});

test("an empty lightweight chat explains itself once", () => {
  const t = P.intro("Companion");
  assert.match(t, /Companion/);
  assert.match(t, /no tools/);
  assert.match(t, /session/);
});

test("the ▾ lists a persona's other chats that hold words, oldest first, with their first line", () => {
  const list = [{ id: "companion", n: 1, lines: 4, title: "draft a toast" },
    { id: "companion~3", n: 3, lines: 2, title: "the trip to Vienna and what to pack for it" }, { id: "companion~2", n: 2, lines: 0, title: "" }];
  assert.deepEqual(P.menuChats(list).map((c) => [c.tab, c.label]), [["persona:companion~3", "Chat 3"]]);
  assert.match(P.menuChats(list)[0].title, /^“the trip to Vienna/);
  assert.deepEqual(P.menuChats(undefined), []);
});

test("the session suggestion is one button: start the project's session, or open it while it runs", () => {
  assert.equal(P.suggestLabel("life", false), "Start the life session");
  assert.equal(P.suggestLabel("life", true), "Open the life session");
});
