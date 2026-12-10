// AFOS frames (CFG-1229). rules.json covers a frame the AFOS page opens (its initiator is 127.0.0.1). A link clicked
// INSIDE an embedded site is started by that site, so this worker also keeps one session rule for the tabs that show
// AFOS: every frame in those tabs may embed. Tabs that do not show AFOS are never touched.
const AFOS = /^https?:\/\/(127\.0\.0\.1|localhost):843\d\//;
const RULE = 2;
const afosTabs = new Set();

async function sync() {
  await chrome.declarativeNetRequest.updateSessionRules({
    removeRuleIds: [RULE],
    addRules: afosTabs.size ? [{
      id: RULE, priority: 1,
      action: { type: "modifyHeaders", responseHeaders: [
        { header: "x-frame-options", operation: "remove" },
        { header: "content-security-policy", operation: "remove" }] },
      condition: { tabIds: [...afosTabs], resourceTypes: ["sub_frame"] },
    }] : [],
  });
}

function note(tabId, url) {
  if (!url) return;
  const was = afosTabs.has(tabId);
  if (AFOS.test(url)) afosTabs.add(tabId); else afosTabs.delete(tabId);
  if (was !== afosTabs.has(tabId)) sync();
}

async function scan() {
  for (const t of await chrome.tabs.query({})) if (t.url && AFOS.test(t.url)) afosTabs.add(t.id);
  await sync();
}

chrome.tabs.onUpdated.addListener((id, info, tab) => note(id, info.url || tab.url));
chrome.tabs.onRemoved.addListener((id) => { if (afosTabs.delete(id)) sync(); });
chrome.runtime.onInstalled.addListener(scan);
chrome.runtime.onStartup.addListener(scan);
scan();
