// AFOS hands options (CFG-1328): the server address and the pairing token go into chrome.storage.local; the worker
// reconnects on the change (storage.onChanged) and writes its state back, shown here. The token is never displayed.
const DEFAULT_SERVER = "ws://127.0.0.1:8431/api/hands";
const $ = (id) => document.getElementById(id);
const WORDS = {
  unpaired: "Not paired yet — paste the pairing token and save.",
  pairing: "Pairing with the server…",
  connected: "Paired and connected: the fleet can fill forms in tabs AFOS opened.",
  refused: "Refused: the token here and the server's pairing.token differ.",
  replaced: "Another copy of this extension paired; this one stepped back.",
  disconnected: "Not connected: is the AFOS server running at that address?",
};
function show(s) {
  const st = (s && s.state) || "unpaired";
  $("state").textContent = WORDS[st] || st;
  $("state").className = st;
}
chrome.storage.local.get(["server", "token", "state"]).then((s) => {
  $("server").value = s.server || DEFAULT_SERVER;
  $("token").placeholder = s.token ? "(a token is stored — paste a new one to replace it)" : "paste the token here";
  show(s.state);
});
chrome.storage.onChanged.addListener((changes, area) => { if (area === "local" && changes.state) show(changes.state.newValue); });
$("save").addEventListener("click", async () => {
  const server = $("server").value.trim() || DEFAULT_SERVER, token = $("token").value.trim();
  if (!/^wss?:\/\/(127\.0\.0\.1|localhost|\[::1\])(:\d+)?\/api\/hands$/.test(server)) { $("state").textContent = "The server address must be ws://127.0.0.1:<port>/api/hands"; return; }
  const cur = await chrome.storage.local.get("token");
  await chrome.storage.local.set({ server, token: token || cur.token || "" });
  $("token").value = "";
  if (!token && !cur.token) show({ state: "unpaired" });
});
