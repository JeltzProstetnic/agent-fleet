// AFOS hands (CFG-1328 slice 1), the part that runs inside the page: injected by the worker into every frame of a tab AFOS
// opened (isolated world, no reload), once per frame — a second injection is a no-op. Holds the policy the worker passes
// (policy.json plus the server's never-stored list) and applies it here, before anything leaves the page:
// read()  — the visible fields with ref, id, name, label, type, options and `filled: true|false` — NEVER a value (review
//           round 3: what anyone typed into a page does not leave it; a never-stored site's secret field not even `filled`;
//           round 4: reported text that echoes what an ordinary field holds — a mirrored label, option, placeholder,
//           title, path — comes back as "(hidden: echoes a field)"; round 6: secret fields are never compared at all).
//           Secret — never filled by the fleet, outlined for him — by attribute (type, autocomplete tokens, words, phrases,
//           compounds such as Authentifizierungscode or Bestätigungs-Code, a bare numeric or short "Code"), by VALUE (a
//           Luhn-valid card number, also joined from neighbouring all-digit fields) and by STRUCTURE (four or more
//           one-character boxes, a run of fields four to six characters long = a split card number, text masked by
//           -webkit-text-security) — review 2026-12-07, findings 1, N1 and round 3;
// fill()  — native value setter + input/change/blur (what React and Angular listen to); keeps what the user already
//           filled; refuses secret, disabled and read-only fields and the parts of a card number split across neighbouring
//           fields; skips a field whose inline handler submits, navigates or saves on change (N3, best effort: the worker
//           blocks every send while a fill runs); one field at a time, briefly highlighted; `landed` per field says whether
//           it holds what was set, never the value; stops when the user stops (also between take() and fill(), finding 7),
//           when the page tries to submit (finding 4) or when it inserts a frame or covers the view (N2); then focuses the
//           first secret field left for him;
// take()  — the slim bar at the top ("<who> is filling this form — Stop") in a closed shadow root, the secret fields
//           outlined "type this yourself", the submit/unload watch, the DOM watch; the user's Esc, key, pointer or click
//           comes through guard.js (document_start) or, in a frame without it, listeners installed here;
// highlight(), release(), stop(). Every answer carries the frame's origin (N4). The fleet never presses submit; a page
// that submits or saves on its own when a field changes is stopped and reported. State lives under Symbols (finding 9).
(() => {
  const K = Symbol.for("afos.hands"), KC = Symbol.for("afos.hands.core");
  if (globalThis[K]) return;
  let core = globalThis[KC];
  if (!core) {   // no guard (page.js loaded on its own; the worker injects guard.js first): the same listeners, registered late
    const S0 = { active: false, stop: false, reason: "", who: "Coordinator", policy: {}, refs: [], bar: null, marks: [], leave: null };
    core = { S: S0, onUserStop: null, onAbort: null, watch: (f) => { core.onAbort = f; }, unwatch: () => { core.onAbort = null; } };
    const ours = (e) => !!(core.onPress && core.onPress(e));   // the stopped tab's banner Resume (Q-1328-11)
    const onInput = (e) => { if (e.isTrusted && !ours(e) && S0.active && core.onUserStop) core.onUserStop(); };
    for (const t of ["keydown", "pointerdown", "mousedown", "click", "pointerup"]) window.addEventListener(t, onInput, true);
    core.relayNow = (at) => { try { if (typeof chrome !== "undefined" && chrome.runtime && chrome.runtime.id) chrome.runtime.sendMessage({ type: "input", at }); } catch {} };
    globalThis[KC] = core;
  }
  const S = core.S;
  S.cardParts = new Set(); S.oneChars = 0;
  const USER_STOP = "the user took over this tab", SUBMIT_STOP = "the page tried to submit — stopped";
  const SELF_SUBMIT = "this field submits on change — fill it yourself";
  const SKIP = new Set(["hidden", "submit", "button", "reset", "image", "file"]);
  const NUMERIC_MODES = ["numeric", "tel", "decimal"], NUMERIC_TYPES = ["tel", "number"], CODE_MAXLEN = 8;
  const HANDLER_ATTRS = ["onchange", "oninput", "onblur", "onfocus", "onfocusin", "onfocusout", "onkeyup", "onkeydown", "onkeypress", "onselect"];
  const SUBMITS = /submit|requestSubmit|location|fetch|XMLHttpRequest|sendBeacon|\.href|window\.open|\.click\(/i;

  const tokens = (t) => (t || "").replace(/(\p{Ll})(\p{Lu})/gu, "$1 $2").replace(/(\p{L})(\p{N})/gu, "$1 $2")
    .replace(/(\p{N})(\p{L})/gu, "$1 $2").toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  const joined = (t) => tokens((t || "").replace(/(\p{L}+)-(\p{L}+)/gu, (_, a, b) => (a + b).toLowerCase()));   // Bestätigungs-Code
  const text = (n) => (n && n.textContent || "").replace(/\s+/g, " ").trim();
  function labelOf(el) {
    let t = el.labels && el.labels.length ? [...el.labels].map(text).join(" ") : "";
    const by = el.getAttribute("aria-labelledby");
    if (!t && by) t = by.split(/\s+/).map((id) => text(document.getElementById(id))).join(" ");
    if (!t) { const p = el.closest("label"); if (p) t = text(p); }
    return t.slice(0, 120);
  }
  const masked = (el) => { const v = getComputedStyle(el).getPropertyValue("-webkit-text-security"); return !!v && v !== "none"; };
  const oneChar = (el) => el.tagName === "INPUT" && el.maxLength === 1;
  const digital = (el) => NUMERIC_MODES.includes((el.getAttribute("inputmode") || "").toLowerCase()) || NUMERIC_TYPES.includes(el.type) ||
    /\\d|0-9/.test(el.getAttribute("pattern") || "") || /^\d$/.test(el.value || "");
  function otpBox(el) {   // one-character boxes: four or more anywhere on the page (round 3: div›span›input, no form); two beside
    if (!oneChar(el)) return false;   // each other; three numeric under a common grandparent or in the nearest form or fieldset
    if (S.oneChars >= 4) return true;
    const parent = el.parentElement, grand = parent && parent.parentElement;
    if (parent && [...parent.children].filter(oneChar).length >= 2) return true;
    const many = (boxes) => boxes.filter(digital).length >= 3 || boxes.length >= 4;
    if (grand && many([...grand.querySelectorAll("input")].filter((b) => oneChar(b) && (b.parentElement === grand || b.parentElement.parentElement === grand)))) return true;
    const scope = el.closest("form, fieldset");
    return !!scope && many([...scope.querySelectorAll("input")].filter(oneChar));
  }
  const meta = (el) => ({
    type: el.tagName === "SELECT" ? "select" : el.tagName === "TEXTAREA" ? "textarea" : (el.getAttribute("type") || "text").toLowerCase(),
    name: el.getAttribute("name") || "", id: el.id || "", label: labelOf(el), placeholder: el.getAttribute("placeholder") || "",
    aria: el.getAttribute("aria-label") || "", autocomplete: (el.getAttribute("autocomplete") || "").trim().toLowerCase(),
    maxlength: el.maxLength > 0 ? el.maxLength : 0, inputmode: (el.getAttribute("inputmode") || "").toLowerCase(), pattern: el.getAttribute("pattern") || "",
    masked: el.tagName === "INPUT" && masked(el), otp_box: otpBox(el), card_part: S.cardParts.has(el) });
  function luhn(v) {
    const d = String(v == null ? "" : v).replace(/[ -]/g, "");
    if (!/^\d{13,19}$/.test(d)) return false;
    let sum = 0;
    for (let i = 0; i < d.length; i++) { let n = Number(d[d.length - 1 - i]); if (i % 2) n = n > 4 ? n * 2 - 9 : n * 2; sum += n; }
    return sum % 10 === 0;
  }
  const numericHint = (m) => NUMERIC_MODES.includes(m.inputmode) || NUMERIC_TYPES.includes(m.type) || /\\d|0-9/.test(m.pattern);
  function compound(tok, toks, p) {   // a word ending in a secret word, with the exceptions that keep Gutscheincode and zeppelin readable
    for (const end of p.secret_endings || []) {
      if (!tok.endsWith(end) || tok.length <= end.length) continue;
      const stem = tok.slice(0, -end.length);
      if (end === "code") return !(p.code_excludes || []).some((x) => stem === x || stem.endsWith(x));
      if (end === "pin" || end === "tan") return (p.pin_tan_prefixes || []).some((x) => stem === x || stem.endsWith(x));
      if (end === "nummer" || end === "number") return (p.card_words || []).some((c) => stem.includes(c)) || toks.some((t) => (p.card_words || []).includes(t));
      return true;
    }
    return false;
  }
  const bareCode = (toks, m, p) => toks.includes("code") && !toks.some((t) => t !== "code" && (p.code_excludes || []).includes(t)) &&
    (numericHint(m) || (m.maxlength > 0 && m.maxlength <= CODE_MAXLEN));
  function isSecret(m, p, value) {
    if (m.type === "password" || m.masked || m.otp_box || m.card_part) return true;
    if (m.autocomplete.split(/\s+/).some((t) => (p.secret_autocomplete || []).includes(t))) return true;
    const all = [m.name, m.id, m.label, m.placeholder, m.aria, m.autocomplete].join(" "), toks = tokens(all), more = toks.concat(joined(all));
    if (more.some((t) => (p.secret_tokens || []).includes(t))) return true;
    const line = " " + toks.join(" ") + " ";
    if ((p.secret_phrases || []).some((ph) => line.includes(" " + tokens(ph).join(" ") + " "))) return true;
    const low = all.toLowerCase();
    if ((p.secret_substrings || []).some((s) => low.includes(s))) return true;
    if (more.some((t) => compound(t, toks, p)) || bareCode(toks, m, p)) return true;
    return typeof value === "string" && luhn(value);
  }
  const neverStored = (p) => { const h = location.hostname.toLowerCase(); return (p.never_stored || []).some((d) => h === d || h.endsWith("." + d)); };
  function visible(el) {
    if ((el.getAttribute("type") || "").toLowerCase() === "hidden") return false;
    const r = el.getBoundingClientRect();
    if (!r.width && !r.height) return false;
    const cs = getComputedStyle(el);
    return cs.visibility !== "hidden" && cs.display !== "none";
  }
  const candidates = () => [...document.querySelectorAll("input, select, textarea")]
    .filter((el) => !SKIP.has((el.getAttribute("type") || "text").toLowerCase()) && visible(el));
  function cardGroups(vals) {   // indices of neighbouring all-digit values (two or more) that join to a Luhn-valid card number
    const out = [], digits = (v) => typeof v === "string" && /^\d+$/.test(v.trim());
    for (let i = 0; i < vals.length; i++) {
      let s = "";
      for (let j = i; j < vals.length && digits(vals[j]) && s.length < 19; j++) {
        s += vals[j].trim();
        if (j > i && s.length >= 13 && s.length <= 19 && luhn(s)) out.push(Array.from({ length: j - i + 1 }, (_, k) => i + k));
      }
    }
    return out;
  }
  function markCardRuns(els) {   // a split card number, every part hidden: three or more consecutive fields four to six characters
    S.cardParts = new Set(); S.oneChars = els.filter(oneChar).length;   // long (4×4, Amex 4-6-5), or neighbouring digits that join
    let run = [];                                                          // to one (round 3: 4×4 without maxlength)
    for (const el of [...els, null]) {
      const part = el && el.tagName === "INPUT" && el.maxLength >= 4 && el.maxLength <= 6 && ["text", "tel", "number"].includes(el.type);
      if (part) { run.push(el); continue; }
      if (run.length >= 3) for (const x of run) S.cardParts.add(x);
      run = [];
    }
    for (const g of cardGroups(els.map((el) => el.tagName === "INPUT" ? el.value : ""))) for (const i of g) S.cardParts.add(els[i]);
  }
  const isToggle = (m) => m.type === "checkbox" || m.type === "radio";
  const isEmpty = (el, m) => isToggle(m) ? !el.checked : !String(el.value || "").trim();
  const secretEl = (el, p) => { const m = meta(el); return isSecret(m, p, isToggle(m) ? "" : el.value); };

  // Round 4: a page can mirror what is typed into what we DO report (a label "(you typed …)", an option, a placeholder, the
  // title or path). Any reported text that holds what an ORDINARY typeable field holds now — 4+ characters, any case — is
  // replaced. Secret fields are never compared with anything (round 6: the round-5 piece scrub on them was an oracle — which
  // country names hid told which letter pairs the password held); a hostile page that mirrors a typed secret into its own
  // labels is a known limit (README).
  const ECHO = "(hidden: echoes a field)", UNTYPED = new Set([...SKIP, "checkbox", "radio", "range", "color"]);
  const typeable = () => [...document.querySelectorAll("input, textarea")].filter((el) => !UNTYPED.has((el.getAttribute("type") || "text").toLowerCase()));
  const echoes = (p) => typeable().filter((el) => !secretEl(el, p))   // compared here, never sent
    .map((el) => String(el.value || "").trim().toLowerCase()).filter((v) => v.length >= 4);
  const scrub = (s, typed) => typeof s === "string" && typed.some((v) => s.toLowerCase().includes(v)) ? ECHO : s;
  const SCRUBBED = ["id", "name", "label", "placeholder", "aria", "autocomplete", "pattern"];

  function report(el, i, p, never, typed) {   // one field as it leaves the page: attributes, secret, filled — never a value
    const m = meta(el), sec = secretEl(el, p);
    const f = { ref: "f" + i, ...m, required: !!el.required, disabled: !!el.disabled, readonly: !!el.readOnly, secret: sec };
    for (const k of SCRUBBED) f[k] = scrub(f[k], typed);
    if (el.tagName === "SELECT") f.options = [...el.options].slice(0, 50).map((o) => ({ value: scrub(o.value, typed), text: scrub(text(o).slice(0, 80), typed) }));
    if (!(sec && never)) f.filled = !isEmpty(el, m);   // a never-stored site's secret field: not even that
    return f;
  }
  function read(policy) {   // round 3: no value of any field leaves this function — only whether it is filled
    const p = S.policy = policy || S.policy, never = neverStored(p);
    S.refs = candidates();
    markCardRuns(S.refs);
    const typed = echoes(p), fields = S.refs.map((el, i) => report(el, i, p, never, typed));
    const path = scrub(location.pathname, typed) === location.pathname ? location.pathname : "/";
    return { origin: location.origin, url: location.origin + path, title: scrub(document.title.slice(0, 200), typed), fields, never_stored: never };
  }

  function submitsOnChange(el) {   // N3, best effort: inline handlers on the field, its ancestors and its form that submit, navigate or save
    const nodes = [el, ...(el.form ? [el.form] : [])];
    for (let n = el.parentElement; n && n !== document.documentElement; n = n.parentElement) nodes.push(n);
    return nodes.some((n) => HANDLER_ATTRS.some((a) => SUBMITS.test(n.getAttribute(a) || "")));
  }
  function setNative(el, v) {
    const proto = el.tagName === "SELECT" ? HTMLSelectElement.prototype : el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const d = Object.getOwnPropertyDescriptor(proto, "value");
    if (d && d.set) d.set.call(el, v); else el.value = v;
  }
  const fire = (el, type, Ctor) => el.dispatchEvent(new Ctor(type, { bubbles: true }));
  function put(el, m, v) {   // sets the field; returns what it should hold now (for `landed`), or null: no such option
    el.scrollIntoView({ block: "center", behavior: "instant" });
    el.focus();
    if (m.type === "checkbox") { const want = v === true || v === "true" || v === 1; if (el.checked !== want) el.click(); return want; }
    if (m.type === "radio") { if (!el.checked) el.click(); return true; }
    if (el.tagName === "SELECT") {
      const s = String(v).trim().toLowerCase(), opts = [...el.options];
      const o = opts.find((x) => x.value === String(v)) || opts.find((x) => x.value.toLowerCase() === s || text(x).toLowerCase() === s);
      if (!o) return null;
      setNative(el, o.value); fire(el, "input", Event); fire(el, "change", Event); el.blur(); return o.value;
    }
    setNative(el, String(v)); fire(el, "input", InputEvent); fire(el, "change", Event); el.blur(); return String(v);
  }
  const holds = (el, m, want) => isToggle(m) ? el.checked === want : String(el.value) === want;   // compared here, never sent
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  function glow(el, on) {
    if (on) { el.setAttribute("data-afos-hands-filling", "1"); el.__afosOutline = el.style.outline; el.style.outline = "3px solid #ffb000"; el.style.outlineOffset = "2px"; S.marks.push({ el, kind: "glow" }); }
    else { el.removeAttribute("data-afos-hands-filling"); el.style.outline = el.__afosOutline || ""; el.style.outlineOffset = ""; }
  }
  const refEl = (ref) => { const i = /^f(\d+)$/.test(ref || "") ? Number(ref.slice(1)) : -1; const el = S.refs[i]; return el && el.isConnected ? el : null; };
  const stoppedResult = (out) => { out.stopped = true; out.reason = S.reason || USER_STOP; return out; };
  function splitCard(items) {   // the refs of a card number the caller split across neighbouring fields (by ref order)
    const vals = [];
    for (const it of items) if (/^f\d+$/.test(it.ref || "") && typeof it.value === "string") vals[Number(it.ref.slice(1))] = it.value;
    return new Set(cardGroups(Array.from(vals)).flat().map((i) => "f" + i));
  }
  function refuse(el, p, never, item, split) {
    if (secretEl(el, p) || luhn(item.value) || split.has(item.ref)) return never ? "never-stored site: type this yourself" : "secret field: type this yourself";
    if (el.disabled || el.readOnly) return "disabled or read-only";
    if (submitsOnChange(el)) return SELF_SUBMIT;
    return null;
  }

  async function fill(a) {
    const p = S.policy = a.policy || S.policy, never = neverStored(p), items = a.fields || [], split = splitCard(items);
    const pace = Math.max(0, Math.min(Number(a.pace) || 350, 3000));
    const out = { origin: location.origin, filled: [], kept: [], refused: [], landed: {}, stopped: false };
    if (!S.active || S.stop) return stoppedResult(out);   // his Esc between take() and fill() counts (finding 7)
    for (const item of items) {
      if (S.stop) return stoppedResult(out);
      const el = refEl(item.ref);
      if (!el) { out.refused.push({ ref: item.ref, why: "unknown field: read the form first" }); continue; }
      const m = meta(el), why = refuse(el, p, never, item, split);
      if (why) { out.refused.push({ ref: item.ref, why }); continue; }
      if (!isEmpty(el, m) && item.overwrite !== true && m.type !== "radio") { out.kept.push(item.ref); continue; }
      glow(el, true);
      await sleep(Math.min(pace, 400));
      if (S.stop) { glow(el, false); return stoppedResult(out); }
      const want = put(el, m, item.value);
      await sleep(Math.max(0, pace - 400));
      glow(el, false);
      if (S.stop) return stoppedResult(out);   // the page tried to submit on that change (finding 4)
      if (want === null) { out.refused.push({ ref: item.ref, why: "no such option" }); continue; }
      out.filled.push(item.ref); out.landed[item.ref] = holds(el, m, want);
    }
    focusSecret(p);
    return out;
  }
  function focusSecret(p) {   // Q-1328-4: the secret fields are his — put the cursor into the first empty one
    const el = candidates().find((x) => secretEl(x, p) && isEmpty(x, meta(x)) && !x.disabled && !x.readOnly);
    if (el) el.focus();
  }

  function bar(note) {   // the take-over's bar; with a note, the note alone (round 6: "Ready — press Enter again")
    const label = note || `${S.who} is filling this form — `, attr = note || label + "Stop";
    if (!note && S.bar && S.bar.isConnected && !S.note) { S.bar.setAttribute("data-afos-hands-text", attr); S.barText.textContent = label; return; }
    clearNote();
    const host = document.createElement("div"); host.id = "afos-hands-bar"; host.setAttribute("data-afos-hands-text", attr);
    host.setAttribute("style", "all:initial;position:fixed;top:0;left:0;right:0;z-index:2147483647;display:block");
    const root = host.attachShadow({ mode: "closed" });   // the page cannot read or restyle what is in here
    const b = document.createElement("div");
    b.setAttribute("style", "background:#1d1d1f;color:#fff;font:14px/1.4 system-ui,sans-serif;padding:7px 14px;display:flex;align-items:center;gap:10px;box-shadow:0 2px 8px rgba(0,0,0,.4)");
    const s = document.createElement("span"); s.textContent = label;
    const btn = document.createElement("button"); btn.textContent = "Stop"; btn.type = "button";
    btn.setAttribute("style", "background:#ffb000;color:#000;border:0;border-radius:4px;padding:3px 12px;font:inherit;font-weight:600;cursor:pointer");
    btn.addEventListener("click", userStop);
    const hint = document.createElement("span"); hint.textContent = "Esc, or any key or click of yours, stops it"; hint.style.opacity = ".7";
    if (note) b.append(s); else b.append(s, btn, hint);
    root.appendChild(b);
    S.bar = host; S.barText = s; S.stopBtn = note ? null : btn; S.note = !!note;   // set before it enters the DOM: ours
    document.documentElement.appendChild(host);
  }
  function clearNote() { if (S.note && S.bar) { S.bar.remove(); S.bar = null; } S.note = false; }
  function ready(key) { clearMarks(); bar(`Ready — press ${key} again`); setTimeout(() => { if (S.note) clearNote(); }, 8000); }
  function outline(p) {
    for (const el of candidates()) {
      if (!secretEl(el, p) || S.marks.some((m) => m.kind === "secret" && m.el === el)) continue;
      el.setAttribute("data-afos-hands-secret", "1"); const was = el.style.outline; el.style.outline = "2px dashed #d33";
      const badge = document.createElement("span"); badge.className = "afos-hands-badge"; badge.textContent = "type this yourself";
      badge.setAttribute("style", "font:11px system-ui,sans-serif;color:#d33;margin-left:6px;vertical-align:middle");
      el.insertAdjacentElement("afterend", badge);
      S.marks.push({ el, kind: "secret", was, badge });
    }
  }
  function clearMarks() {
    if (S.bar) { S.bar.remove(); S.bar = null; }
    for (const m of S.marks) {
      if (m.kind === "secret") { m.el.removeAttribute("data-afos-hands-secret"); m.el.style.outline = m.was || ""; m.badge.remove(); }
      else glow(m.el, false);
    }
    S.marks = [];
  }
  function watchLeave() {   // finding 4: a submit, or the page leaving, during a take-over aborts it
    if (S.leave) return;
    const onSubmit = (e) => { if (!S.active) return; e.preventDefault(); e.stopImmediatePropagation(); abort(SUBMIT_STOP); };
    const onLeave = () => { if (S.active) abort(SUBMIT_STOP); };
    S.leave = { onSubmit, onLeave };
    window.addEventListener("submit", onSubmit, true);
    window.addEventListener("beforeunload", onLeave, true);
    window.addEventListener("pagehide", onLeave, true);
  }
  function unwatchLeave() {
    if (!S.leave) return;
    window.removeEventListener("submit", S.leave.onSubmit, true);
    window.removeEventListener("beforeunload", S.leave.onLeave, true);
    window.removeEventListener("pagehide", S.leave.onLeave, true);
    S.leave = null;
  }
  function take(a) {
    S.who = a.who || S.who; S.policy = a.policy || S.policy; S.active = true; S.stop = false; S.reason = "";
    markCardRuns(candidates());
    if (window === window.top) bar();
    outline(S.policy);
    watchLeave();
    core.onUserStop = userStop;
    core.watch(abort);   // N2: a frame inserted or the view covered during the take-over ends it
    core.held = true;    // the worker's send block is up for this tab: his first Enter or Space is held once (round 6)
    return { ok: true, origin: location.origin };
  }
  function abort(reason) {
    if (!S.active) return;
    S.stop = true; S.active = false; S.reason = reason; clearMarks();
    try { if (typeof chrome !== "undefined" && chrome.runtime && chrome.runtime.id) chrome.runtime.sendMessage({ type: "stopped", reason }); } catch {}
  }
  function userStop() { abort(USER_STOP); }
  function stop(reason) {   // the worker's stop names why (his input in another frame, a blocked send); the first reason stands
    if (typeof reason === "string" && reason && !S.reason) S.reason = reason;
    S.stop = true; S.active = false; clearMarks(); core.unwatch(); return true;
  }
  function release(o) {   // o.keepBanner: a release that still waits (the worker) leaves the stopped tab's banner up until it lifts
    stop(); S.stop = false; S.reason = ""; unwatchLeave();
    if (!(o && o.keepBanner)) dropBanner();
    return { ok: true, origin: location.origin };
  }

  // Q-1328-11 / Q-1328-11-WHERE (the DEV): a stopped tab says so — a thin banner "Fleet stopped here — Resume" at the top, the
  // extension's own UI in a closed shadow root (the page cannot reach its button), put up and taken down by the worker. Only
  // his own press on Resume asks for the resume — a trusted pointerdown AND pointerup inside the button, mouse only (review
  // round 2: a page that focuses the banner would get his Tab and Space; the keyboard's Resume is AFOS's own), seen by
  // guard.js first in line (core.onPress): synthetic events, .click(), a label around it do nothing, and a page that swallows
  // events at window capture comes after the guard. The press is relayed first; the worker wants it (a press of his in this
  // top frame after the stop) before it lifts the stop and takes the banner down.
  // Clickjacking (review F3 and round 2, 2026-12-08). The banner's own stylesheet, inside the shadow root, pins it: `:host`
  // with `all: initial !important` and its place — top 0, full width — !important (the shadow tree's !important beats the
  // page's, inline or not), every element inside reset with `all: initial`, so no inherited text property (fill colour,
  // text-security, indent, size) reaches its words. A press counts only while (a) the whole bar has been really visible for
  // VISIBLE_MS — IntersectionObserver v2 on the bar: unoccluded (a click-through decoy counts), unfiltered, opacity 1 — and
  // nothing but the banner is hit along it; (b) the bar is at the top, full width, the button inside it at least
  // MIN_W×MIN_H; (c) the host is a child of <html> and nothing on it or above it has opacity, a filter, a transform, a clip,
  // a mask, a blend mode or a zoom; (d) this window is settled (guard.js: focused for 0.5 s, no pointer lock now or in the
  // last 0.5 s — another window swapped away on the first press of a double-click, or a lock parked on the button).
  // Round 3: `all` resets neither direction nor the highlight pseudo-elements — the page selected everything and styled
  // ::selection (the host's is inherited inside) to blank the words. So the banner's text cannot be selected at all
  // (user-select: none), its ::selection, ::target-text, ::spelling-error and ::grammar-error are pinned to its own colours,
  // and direction is pinned too. A refused press of his on Resume because the window was not settled says so in the banner
  // ("click Resume once more", NOTE_MS) and is still relayed as his press in this tab (the worker makes the stop his).
  const BANNER = "Fleet stopped here — Resume", ARM_MS = 3000, VISIBLE_MS = 500, MIN_W = 30, MIN_H = 12, BAR_H = 18, NOTE_MS = 4000;
  const HINT = "only your Resume lets the fleet act in this tab again", ONCE_MORE = "this window had just come to the front — click Resume once more";
  const pinHi = (sel, colour) => ["::selection", "::target-text", "::spelling-error", "::grammar-error"].map((p) => `${sel}${p}`).join(", ") +
    ` { color: ${colour} !important; -webkit-text-fill-color: ${colour} !important; background: transparent !important; background-color: transparent !important;` +
    " text-shadow: none !important; text-decoration: none !important; -webkit-text-stroke: 0 !important; }";
  const BANNER_CSS = `:host { all: initial !important; display: block !important; position: fixed !important; top: 0 !important;
  left: 0 !important; right: 0 !important; bottom: auto !important; width: auto !important; height: auto !important; margin: 0 !important;
  z-index: 2147483647 !important; opacity: 1 !important; transform: none !important; filter: none !important; zoom: 1 !important;
  clip-path: none !important; visibility: visible !important; pointer-events: auto !important; direction: ltr !important;
  unicode-bidi: isolate !important; user-select: none !important; -webkit-user-select: none !important; }
div, span, button { all: initial !important; direction: ltr !important; unicode-bidi: normal !important; user-select: none !important;
  -webkit-user-select: none !important; -webkit-text-fill-color: currentcolor !important; -webkit-text-security: none !important; }
${pinHi(":host", "#fff")}
${pinHi("", "#fff")}
${pinHi(".hint", "#e9b8ba")}
.bar { display: flex !important; align-items: center !important; gap: 10px !important; padding: 3px 12px !important;
  background: #5a1014 !important; color: #fff !important; font: 13px/1.3 system-ui, sans-serif !important;
  box-shadow: 0 2px 6px rgba(0,0,0,.4) !important; white-space: nowrap !important; overflow: hidden !important; }
.words, .hint { display: inline !important; color: #fff !important; font: inherit !important; }
.hint { color: #e9b8ba !important; }
.go { display: inline-block !important; background: #e5484d !important; color: #fff !important; border-radius: 4px !important;
  padding: 2px 12px !important; font: inherit !important; font-weight: 600 !important; cursor: pointer !important; }`;
  const ANCESTOR = { opacity: "1", filter: "none", transform: "none", visibility: "visible", mixBlendMode: "normal", clipPath: "none",
    maskImage: "none", zoom: "1", backdropFilter: "none", perspective: "none", contain: "none", contentVisibility: "visible" };
  const near = (a, b) => Math.abs(a - b) <= 1;
  // the viewport's width, not <html>'s (round 3: without a doctype documentElement.clientWidth is <html>'s own width)
  const viewWidth = () => window.visualViewport ? window.visualViewport.width * window.visualViewport.scale : window.innerWidth;
  function shown(sb) {   // what he sees: the whole banner, in place, unobstructed (the window's state is core.settled's)
    if (!(sb.seen > 0 && Date.now() - sb.seen >= VISIBLE_MS)) return false;
    if (sb.host.parentNode !== document.documentElement) return false;
    const bar = sb.bar.getBoundingClientRect(), r = sb.btn.getBoundingClientRect();
    if (!near(bar.top, 0) || !near(bar.left, 0) || !near(bar.width, viewWidth()) || bar.height < BAR_H) return false;
    if (r.width < MIN_W || r.height < MIN_H || r.left < bar.left || r.right > bar.right || r.top < bar.top || r.bottom > bar.bottom) return false;
    for (let n = sb.host; n && n.nodeType === 1; n = n.parentElement) {
      const cs = getComputedStyle(n);
      if (Object.entries(ANCESTOR).some(([k, v]) => cs[k] !== undefined && cs[k] !== "" && cs[k] !== v)) return false;
    }
    const y = bar.top + bar.height / 2;   // along the bar, nothing of the page's in front (an opaque bar over its words)
    for (let i = 0; i <= 10; i++) if (document.elementFromPoint(bar.left + 2 + (bar.width - 4) * i / 10, y) !== sb.host) return false;
    return true;
  }
  function banner(on) {
    const out = { ok: true, origin: location.origin };
    if (window !== window.top) return out;
    if (!on) { dropBanner(); return out; }
    if (S.stopBanner && S.stopBanner.host.isConnected) return out;
    dropBanner();
    const host = document.createElement("div"); host.id = "afos-hands-stopped"; host.setAttribute("data-afos-hands-text", BANNER);
    const root = host.attachShadow({ mode: "closed" });
    const css = document.createElement("style"); css.textContent = BANNER_CSS;
    const b = document.createElement("div"); b.className = "bar";
    const s = document.createElement("span"); s.className = "words"; s.textContent = "Fleet stopped here — ";
    const btn = document.createElement("button"); btn.type = "button"; btn.className = "go"; btn.textContent = "Resume";
    btn.setAttribute("data-afos-hands-resume", ""); btn.tabIndex = -1;   // mouse only: out of the Tab order
    const hint = document.createElement("span"); hint.className = "hint"; hint.textContent = HINT;
    b.append(s, btn, hint);
    root.append(css, b);
    const sb = S.stopBanner = { host, root, bar: b, btn, hint, armed: 0, seen: 0, io: null, noteT: 0 };   // set before it enters the DOM: ours
    if (typeof IntersectionObserver === "function") {   // no IntersectionObserver v2: never "seen", the AFOS Resume still works
      sb.io = new IntersectionObserver((es) => { for (const x of es) sb.seen = x.isVisible === true ? (sb.seen || Date.now()) : 0; },
        { trackVisibility: true, delay: 100 });
      sb.io.observe(b);
    }
    document.documentElement.appendChild(host);
    return out;
  }
  function dropBanner() {
    if (!S.stopBanner) return;
    if (S.stopBanner.io) S.stopBanner.io.disconnect();
    clearTimeout(S.stopBanner.noteT); S.stopBanner.host.remove(); S.stopBanner = null;
  }
  function note(sb) {   // a press of his refused while the window was not settled: tell him, inside the banner, for a moment
    sb.hint.textContent = ONCE_MORE; clearTimeout(sb.noteT);
    sb.noteT = setTimeout(() => { sb.hint.textContent = HINT; }, NOTE_MS);
  }
  function askResume() {
    if (core.relayNow) core.relayNow(Date.now());   // his press first: the worker wants it
    try { if (typeof chrome !== "undefined" && chrome.runtime && chrome.runtime.id) chrome.runtime.sendMessage({ type: "resume" }); } catch {}
  }
  core.onPress = (e) => {   // → true: the event was on our Resume (taken, the page never sees it)
    const sb = S.stopBanner;
    if (!sb || !sb.host.isConnected || e.target !== sb.host || e.type === "keydown") return false;   // mouse only
    const r = sb.btn.getBoundingClientRect();
    if (!(e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom)) { if (e.type === "pointerup") sb.armed = 0; return false; }
    const calm = !!(core.settled && core.settled(e));
    if (e.type === "pointerdown") {
      if (core.relayNow) core.relayNow(Date.now());   // his press in this tab, whatever comes of it (round 3: the stop is his)
      sb.armed = e.button === 0 && calm && shown(sb) ? Date.now() : 0;
      if (e.button === 0 && !calm) note(sb);
    } else if (e.type === "pointerup" && sb.armed) {
      const ok = Date.now() - sb.armed <= ARM_MS && calm && shown(sb);
      sb.armed = 0;
      if (ok) askResume(); else if (!calm) note(sb);
    }
    return true;
  };
  function highlight(a) {
    const el = refEl(a.ref);
    if (!el) return { ok: false, error: "unknown field: read the form first", origin: location.origin };
    if (secretEl(el, a.policy || S.policy)) return { ok: false, error: "secret field: type this yourself", origin: location.origin };
    el.scrollIntoView({ block: "center", behavior: "instant" }); glow(el, true);
    setTimeout(() => glow(el, false), Math.max(100, Math.min(Number(a.ms) || 1500, 5000)));
    return { ok: true, origin: location.origin };
  }
  core.onUserStop = userStop; core.onReady = ready; core.clearNote = clearNote;
  globalThis[K] ={ read, fill, take, highlight, release, stop, banner };
})();
