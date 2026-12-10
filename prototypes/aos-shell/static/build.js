"use strict";
// CFG-1342 (Q-1342-RELOAD, the DEV: "Show a Reload button"): the pure half of the update notice. An open page kept running the code
// from before a restart and printed "undefined" for the new server's new kind of chat entry. The server names its code (the
// build, aos/build.py): stamped into index.html (meta afos-build) and on every fleet-state poll. A poll with another build
// than the page's means the server was updated: the notice "AFOS was updated — Reload" appears once in the header next to the
// version (Q-1342-POS) and stays until clicked; nothing changes before that. No DOM; loaded as a classic script (global
// `Build`) and required by node for tests/build.test.mjs.
const Build = (() => {
  const TEXT = "AFOS was updated", BUTTON = "Reload";
  // the page's own build: the one it was stamped with, else (a page served without the stamp) the first one a poll reports
  const adopt = (mine, reported) => mine || reported || "";
  // an update: both known and different — an old server without the field, or one that could not read its tree, is none
  const updated = (mine, reported) => !!(mine && reported && mine !== reported);
  return { TEXT, BUTTON, adopt, updated };
})();
if (typeof module !== "undefined") module.exports = Build;
