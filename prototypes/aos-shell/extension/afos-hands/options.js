// AFOS hands options (CFG-1328): the server address and the pairing token go into chrome.storage.local; the worker
// reconnects on the change (storage.onChanged) and writes its state back, shown here. The token is never displayed.
// CFG-1302 S3 (the DEV 2026-12-18: AFOS twice side by side — WSL's and the Z8's through a forward — "cant each have his own chrome
// window(s)?"): a second row pairs this browser with a second AFOS at once (server2 / token2); each AFOS gets the windows it opens.
const DEFAULT_SERVER = "ws://127.0.0.1:8431/api/hands";
const SERVER = /^wss?:\/\/(127\.0\.0\.1|localhost|\[::1\])(:\d+)?\/api\/hands(\?browser=(pc|z8))?$/;
const $ = (id) => document.getElementById(id);
const WORDS = {
  unpaired: "Not paired yet — paste the pairing token and save.",
  pairing: "Pairing with the server…",
  connected: "Paired and connected: the fleet can fill forms in tabs AFOS opened.",
  refused: "Refused: the token here and the server's pairing.token differ.",
  replaced: "Another copy of this extension paired; this one stepped back.",
  disconnected: "Not connected: is the AFOS server running at that address?",
};
function show(el, s, empty) {
  const st = (s && s.state) || "unpaired";
  el.textContent = empty || WORDS[st] || st;
  el.className = empty ? "" : st;
}
async function render() {
  const s = await chrome.storage.local.get(["server", "token", "state", "server2", "token2", "states"]);
  show($("state"), s.state);
  const st2 = s.server2 && s.states ? s.states[s.server2] : null;
  show($("state2"), st2, s.server2 ? "" : "No second AFOS.");
  if (s.server2 && st2) show($("state2"), st2);
  return s;
}
chrome.storage.local.get(["server", "token", "server2", "token2"]).then((s) => {
  $("server").value = s.server || DEFAULT_SERVER;
  $("token").placeholder = s.token ? "(a token is stored — paste a new one to replace it)" : "paste the token here";
  $("server2").value = s.server2 || "";
  $("token2").placeholder = s.token2 ? "(a token is stored — paste a new one to replace it)" : "paste the second AFOS's token here";
  render();
});
chrome.storage.onChanged.addListener((changes, area) => { if (area === "local" && (changes.state || changes.states)) render(); });
$("save").addEventListener("click", async () => {
  const server = $("server").value.trim() || DEFAULT_SERVER, token = $("token").value.trim();
  const server2 = $("server2").value.trim(), token2 = $("token2").value.trim();
  if (!SERVER.test(server)) { $("state").textContent = "The server address must be ws://127.0.0.1:<port>/api/hands"; return; }
  if (server2 && !SERVER.test(server2)) { $("state2").textContent = "The second address must be ws://127.0.0.1:<port>/api/hands"; return; }
  if (server2 && server2 === server) { $("state2").textContent = "The second AFOS must be another address than the first"; return; }
  const cur = await chrome.storage.local.get(["token", "token2"]);
  await chrome.storage.local.set({ server, token: token || cur.token || "", server2,
    token2: server2 ? token2 || cur.token2 || "" : "" });
  $("token").value = ""; $("token2").value = "";
  if (!token && !cur.token) show($("state"), { state: "unpaired" });
  render();
});
