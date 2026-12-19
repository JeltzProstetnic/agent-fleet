"""The AFOS hands extension (CFG-1328 slice 1) in a real Chrome, offline: a throwaway AFOS server pairs with the unpacked
extension (Playwright's Chromium, --load-extension), and the broker's callers fill forms in tabs AFOS opened — never in
another tab, never a secret field, the fleet never presses submit (a page that submits on its own is stopped and
reported); the user's Esc stops it. A second server with another pairing token
stands in for a stranger the extension must refuse."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def _server(tmp_path, name, never_stored=()):
    fleet = tmp_path / f"fleet-{name}"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    state = tmp_path / f"state-{name}"
    (state / "hands").mkdir(parents=True)
    (state / "hands" / "never-stored.json").write_text(json.dumps(list(never_stored)))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, str(state / "hands")


@pytest.fixture
def two_servers(tmp_path):
    a, hands_a = _server(tmp_path, "a", never_stored=["127.0.0.2"])   # 127.0.0.2 stands in for PayPal / ID Austria / a bank
    b, _ = _server(tmp_path, "b")
    yield a, b, hands_a
    a.shutdown()
    b.shutdown()


def _run(env):
    r = subprocess.run(["node", os.path.join(HERE, "hands_ext.check.mjs")], capture_output=True, text=True, timeout=240,
                       env={**os.environ, **env})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    return out


def test_hands_in_a_real_chrome(two_servers):
    a, b, hands_a = two_servers
    caller = open(os.path.join(hands_a, "caller.token")).read().strip()
    pairing = open(os.path.join(hands_a, "browsers", "pc", "pairing.token")).read().strip()
    r = _run({"AOS_HANDS_PORT_A": str(a.server_address[1]), "AOS_HANDS_PORT_B": str(b.server_address[1]),
              "AOS_HANDS_CALLER": caller, "AOS_HANDS_PAIRING": pairing})
    assert r["errors"] == [], r["errors"]
    # pairing: a wrong token and a stranger server are both refused by the extension; the right one connects
    assert r["wrong_token_state"] == "refused" and r["wrong_token_status"] == {"extension": False, "browsers": [], "stopped": [], "z8_stopped": []}
    assert r["stranger_state"] == "refused"
    assert r["paired_state"] == "connected" and r["paired_status"]["extension"] is True
    # tabs: the broker's open, and a tab at AFOS's own origin; a tab the user opened himself is neither listed nor readable
    assert r["opened_tab"] > 0 and r["form_tab_listed"] is True and r["afos_origin_tab_afos"] is True
    assert r["other_tab_listed"] is False and r["other_tab_read"]["ok"] is False and "not an AFOS tab" in r["other_tab_read"]["error"]
    # form.read: every frame, the cross-origin one included; secret fields are markers; the typed password is nowhere
    assert r["frames"] >= 2 and r["sub_frame_url"].startswith("http://localhost:")
    assert r["pw_flags"] == [True, True, False] and r["otp_flags"] == [True, True, False] and r["pin_flag"] is True   # [secret, filled, has value]
    assert r["secret_leak"] is False, "a secret-class value appeared in a form.read reply"
    assert r["name_flags"] == [False, True, False] and r["name_leak"] is False   # round 3: an ordinary value is not read either
    assert r["country_options"] == ["", "AT", "DE"] and r["hidden_listed"] is False
    # form.fill: without a reload, the user's own fields kept, React-style input satisfied, secret refused, bar + highlight shown
    assert r["fill"]["kept"] == [r["refs"]["name"]] and r["refs"]["pw"] in [x["ref"] for x in r["fill"]["refused"]]
    assert set(r["fill"]["filled"]) == {r["refs"][k] for k in ("city", "country", "news", "notes", "street")}
    assert r["after_fill"] == {"name": "Anna", "city": "Musterstadt", "state": "city=Musterstadt", "country": "AT", "news": True,
                               "notes": "hello", "street": "Beispielweg 1", "marker": "kept", "pw": "hunter2-secret"}
    assert "Coordinator is filling this form" in r["bar_text"] and "Stop" in r["bar_text"]
    assert r["highlight_seen"] is True and r["secret_outlines"] >= 2 and "type this yourself" in r["secret_badge"]
    # the cross-origin frame fills too, and its PIN is refused
    assert r["sub_fill"]["filled"] == [r["sub_refs"]["reference"]] and r["sub_after"] == "INV-1"
    assert r["sub_refs"]["cardPin"] in [x["ref"] for x in r["sub_fill"]["refused"]]
    # Esc: the fill stops midway, the bar goes, the banner "Fleet stopped here — Resume" comes; the next fill is refused; the
    # fleet's release no longer lifts it (Q-1328-11) — only his own Resume on the banner does, then it works again
    assert r["esc_fill"]["stopped"] is True and 0 <= len(r["esc_fill"]["filled"]) < 4, r["esc_fill"]
    assert r["bar_after_esc"] is None and r["fill_after_esc"]["ok"] is False and "stopped by the user" in r["fill_after_esc"]["error"]
    assert r["banner_after_esc"] == "Fleet stopped here — Resume", r["banner_after_esc"]
    assert r["released"]["ok"] is False and "Resume" in r["released"]["error"], r["released"]
    assert r["fill_after_release"]["ok"] is False and r["status_after_release"]["stopped"] == [r["opened_tab"]], r["fill_after_release"]
    assert r["banner_after_release"] == "Fleet stopped here — Resume"
    assert r["banner_after_resume"] is None and r["status_after_resume"]["stopped"] == [], r["status_after_resume"]
    assert r["fill_after_resume"]["ok"] is True and r["bar_after_release"] is None, r["fill_after_resume"]
    # never-stored origin: the other fields fill, the secret one is never read, touched or filled; it is outlined for him
    assert r["ns_pass"] == {"hidden": True, "has_filled": False, "has_value": False} and r["ns_never_stored"] is True   # not even filled
    assert r["ns_fill"]["filled"] == [r["ns_refs"]["email"]]
    assert r["ns_fill"]["refused"] == [{"ref": r["ns_refs"]["pass"], "why": "never-stored site: type this yourself"}]
    assert r["ns_after"] == {"email": "m@example.com", "pass": "", "focused": "pass"}
    # nobody submitted
    assert r["submitted"] is False
    _assert_review_round1(r)
    _assert_review_round2(r)
    _assert_review_round3(r)
    _assert_review_round4(r)
    _assert_review_round5(r)
    _assert_review_round6(r)


def _assert_review_round6(r):
    """Review round 6 (2026-12-07): his Send goes out untouched in every shape once his pointerdown (or a first Enter, held
    once) lifted the block — well before his click comes; the page's own doings lift nothing."""
    want = {"/u_plain": "POST /submitted?k=plain", "/u_svg": "POST /submitted?k=svg", "/u_shadow": "POST /submitted?k=shadow",
            "/u_trusted": "POST /save?k=trusted", "/u_enter": "POST /save?k=enter"}
    for path, hit in want.items():
        x = r["r6u"][path]
        assert x["filled"] == ["f0"] and x["hits"] == [hit], (path, x)
    lift = r["r6_lift"]   # his pointerdown → the rules gone, in the worker; a human click's up comes ≥ ~50 ms after the down
    print("R6 lift latency:", lift)
    assert lift and 0 <= lift["ms"] < 25, lift
    assert r["r6f_hits"] == [], r["r6f_hits"]   # label.click(), focus, select, synthetic events: the block stayed, the POST met it
    nx = r["r6f_next"]   # stopped: its requestSubmit() is a submit attempt, its later POST met the block
    assert nx["ok"] is False and ("send data" in nx["error"] or "tried to submit" in nx["error"]), nx


def _assert_review_round5(r):
    """Review round 5 (2026-12-07): his own Send after the fill goes out; a page's own late submit does not; a cover of the
    Stop bar's side of the page stops the take-over."""
    assert r["r5l_fill"]["ok"] is True and r["r5l_hits"] == [], (r["r5l_fill"], r["r5l_hits"])   # no input from him: blocked at 3.6 s
    nx = r["r5l_next"]
    assert nx["ok"] is False and ("tried to submit" in nx["error"] or "send data" in nx["error"]), nx
    c2 = r["r5_cover2"]
    assert c2.get("stopped") is True and len(c2.get("filled") or []) < 4, c2


def _assert_review_round4(r):
    """Review round 4 (2026-12-07): the rule outlives every fill by 3 s and covers the page's service worker; echoes of a
    field in a label or option are not reported; a closed-shadow PDF over the view stops the take-over."""
    assert r["r4_sw_controlled"] is True, "the service-worker case needs a controlled page"
    for path, x in r["r4s"].items():
        assert x["stopped"] is True and ("send data" in (x["reason"] or "") or "tried to submit" in (x["reason"] or "")), (path, x)
    assert "send data" in r["r4s"]["/debounce"]["reason"] and "send data" in r["r4s"]["/swpage"]["reason"], r["r4s"]
    assert r["r4s_hits"] == [], r["r4s_hits"]   # the POST submit, the debounced POST and the worker's POST: none arrived
    assert r["r4e_leak"] is False, r["r4e_fields"]
    f = {x[0]: x[1:] for x in r["r4e_fields"]}
    assert f["nm"][0] == "(hidden: echoes a field)" and f["sel"][1] == ["-", "(hidden: echoes a field)"], f
    assert r["r4_pdf"]["stopped"] is True and len(r["r4_pdf"].get("filled") or []) < 4, r["r4_pdf"]


def _assert_review_round3(r):
    """Review round 3 (2026-12-07): values are never read; sends during a fill are blocked; his input in any frame stops it."""
    # 1: not one form.read reply of the whole run carried a field value; a random marker and the reviewer's cases come back empty
    assert r["reads"] >= 15 and r["read_value_keys"] == [], r["read_value_keys"][:5]
    assert r["r3m_leak"] is False and all(f[1] is True and f[2] is False for f in r["r3m_flags"]), r["r3m_flags"]
    assert r["r3c_leaks"] == [], r["r3c_leaks"]
    sec = set(r["r3c_hidden"])   # still decides what the fleet never fills
    assert sec >= {"q1", "q2", "q3", "q4", "q5", "a0", "a1", "a2", "j0", "j1", "j2", "j3"} | {f"n{i}" for i in range(6)}, (sorted(sec), r["r3c_ids"])
    # 2: a fetch autosave (named function, addEventListener), form.submit() and location= during the fill: nothing reached the
    # server, the take-over stopped and said why; no rule is left once the fills ended, and the page's own POST works again
    for path, x in r["r3s"].items():
        assert x["stopped"] is True and ("send data" in (x["reason"] or "") or "tried to submit" in (x["reason"] or "")), (path, x)
    assert "send data" in r["r3s"]["/fn"]["reason"] and "send data" in r["r3s"]["/ael"]["reason"], r["r3s"]
    assert r["r3s_hits"] == [], r["r3s_hits"]
    assert r["r3s_rules_after"] == [] and r["r3s_post_after"] == 200, (r["r3s_rules_after"], r["r3s_post_after"])
    # 3: his click lands in an iframe inside a closed shadow root, or in a frame that navigated and was then resized by CSSOM
    for k in ("r3_shadow", "r3_cssom"):
        x = r[k]
        assert x.get("stopped") is True and len(x.get("filled") or []) < 4, (k, x)


def _assert_review_round1(r):
    """The adversarial review's findings 1, 2, 3, 4, 6 and 9 (2026-12-07), from the same Chrome run."""
    # review 2026-12-07, finding 1: card number without autocomplete, "Security code", prefixed autocomplete tokens,
    # "Verification code", "Passphrase", one-digit OTP boxes, text masked by -webkit-text-security, a Luhn-valid value
    assert r["r1_leaks"] == [], r["r1_leaks"]   # round 3: not one typed value, the card holder's name included
    assert r["r1_who"] == [False, True, False] and r["r1_secret_ids"] == ["bcn", "bcsc", "cn", "d1", "d2", "masked", "nb", "otc", "pp", "sc", "vc"]
    # finding 9: a page's <div id="__afosHands"> or <div id="afos-hands-bar"> changes nothing
    assert r["r9_fields"] == ["name"] and r["r9_filled"] and len(r["r9_bar"]) == 2
    assert any(t.startswith("Coordinator is filling this form") and closed for t, closed in r["r9_bar"])   # ours: closed shadow root
    # finding 3: a page that swallows key and mouse events cannot swallow his Esc or his click
    assert r["r3_esc_fill"]["stopped"] is True and len(r["r3_esc_fill"]["filled"]) < 4, r["r3_esc_fill"]
    assert r["r3_resumed"]["stopped"] == [], r["r3_resumed"]   # Q-1328-11: his Resume on the banner, through the page's swallowing
    assert r["r3_click_fill"]["stopped"] is True and len(r["r3_click_fill"]["filled"]) < 4, r["r3_click_fill"]
    # finding 4: a select that submits its form on change — the fill aborts and says so, the tab is stopped
    assert r["r4_fill"]["stopped"] is True and "tried to submit" in r["r4_fill"]["reason"], r["r4_fill"]
    assert r["r4_next"]["ok"] is False and "tried to submit" in r["r4_next"]["error"] and "release" in r["r4_next"]["error"]
    # finding 6: the stop is remembered by the extension (chrome.storage.local since CFG-1388: an extension reload keeps it,
    # tests/test_dock_chrome.py reloads one) and by the broker across a reconnect
    assert r["r6_esc"]["stopped"] is True and r["r6_session"] and r["r6_reconnected"] == "connected"
    assert r["r6_status"]["stopped"] and r["r6_fill"]["ok"] is False and "stopped by the user: he took over" in r["r6_fill"]["error"]
    assert r["r6_c"] == ""
    # finding 2: a user tab's window.open(AFOS origin) then location=<attacker> is not an AFOS tab
    assert r["r2_evil_listed"] is False and r["r2_evil_read"]["ok"] is False and "not an AFOS tab" in r["r2_evil_read"]["error"]


def _assert_review_round2(r):
    """Review round 2 (2026-12-07), N1-N4, from the same Chrome run."""
    # round 2, N1: plain numeric Code, SMS-Code, Authentifizierungscode, boxes in wrappers, a split card number, Kartenprüfnummer
    assert r["n1_leaks"] == [], r["n1_leaks"]
    assert set(r["n1_hidden"]) >= {"c1", "c2", "c3", "kp", "fm", "kw", "ar", "ph"} | {f"w{i}" for i in range(6)} | {f"k{i}" for i in range(4)}, r["n1_hidden"]
    assert r["n1_readable"] == [[False, True, False], [False, True, False]]   # a phone and a reference: fillable, filled, no value
    # N2: pointerdown+preventDefault with a swallowed click still stops; a frame inserted over the page aborts the take-over
    assert r["n2_click"]["stopped"] is True and len(r["n2_click"]["filled"]) < 4, r["n2_click"]
    o = r["n2_overlay"]   # the frame appears as the bar does, so the stop usually lands before the first field: the refusal shape
    assert o["stopped"] is True and len(o.get("filled", [])) < 4 and "inserted a frame" in (o.get("reason") or o.get("error")), o
    # N2: in an about:srcdoc frame that swallows input once loaded, his Esc still stops (the guard runs there at document_start)
    s = r.get("n2_srcdoc")
    assert s and s["stopped"] is True and len(s["filled"]) < 4 and s["reason"] == "the user took over this tab", (s, r["n2_srcdoc_frames"])
    # N3: a field whose inline handler submits, navigates or saves on change is skipped by name; nothing left the page
    for path, x in r["n3"].items():
        assert x["filled"] == [] and len(x["refused"]) == 1 and "fill it yourself" in x["refused"][0]["why"], (path, x)
        assert x["url"] == path, (path, x)
    assert r["n3_server_hits"] == [], r["n3_server_hits"]
    # N4: a popup bounced off the AFOS origin never yields its content, however the read races the redirect
    assert r["n4_leak"] is False and r["n4_final_url"].endswith("/evil2"), r["n4_seen"][-3:]
    assert all(("not an AFOS tab" in s) or s.startswith(f"http://127.0.0.1:") or s == "empty" for s in r["n4_seen"]), r["n4_seen"][:5]


def test_no_web_page_can_message_the_worker():
    """Q-1328-11: a resume reaches the worker from the extension's own content scripts only (chrome.runtime.onMessage) —
    no externally_connectable, so no web page can send one, and no page of the extension is web-accessible to frame."""
    m = json.load(open(os.path.join(HERE, "..", "extension", "afos-hands", "manifest.json"), encoding="utf-8"))
    assert "externally_connectable" not in m and "web_accessible_resources" not in m, sorted(m)
    src = open(os.path.join(HERE, "..", "extension", "afos-hands", "background.js"), encoding="utf-8").read()
    assert "onMessageExternal" not in src and "onConnectExternal" not in src


def test_the_page_script_alone_holds_the_policy(tmp_path):
    """page.js, the code the extension injects, classifies the shared cases like the broker does and never returns a
    value read from the page — measured with no broker and no extension around it (a plain page loads the file)."""
    r = subprocess.run(["node", os.path.join(HERE, "hands_page.check.mjs")], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:2000])
    assert out["errors"] == []
    assert out["mismatches"] == [], out["mismatches"]
    # round 3, by design: no field carries a value or a checked state, secret or not; the typed values and a random marker
    # typed into ordinary fields are nowhere in the reply
    assert out["value_keys"] == [] and out["leak"] == [], (out["value_keys"], out["leak"])
    assert out["ns_pass"] == {"hidden": True, "has_filled": False, "never": True} and out["ns_email_filled"] is False   # not even filled
    assert out["ns_fill_refused"] is True and out["ns_other_filled"] is True and out["hidden_listed"] is False
    _assert_page_classes(out)
    _assert_page_fill(out)
    _assert_page_banner(out)


def _assert_page_banner(out):
    """Q-1328-11 / Q-1328-11-WHERE: "Fleet stopped here — Resume" in the stopped page — the extension's own UI in a closed
    shadow root; only his trusted press on its Resume asks the worker to resume (the worker also wants his press relayed)."""
    assert out["banner"] == [["Fleet stopped here — Resume", True]] and out["banner_again"] == 1, out["banner"]
    assert out["banner_found"] is True
    assert out["banner_fake"] == 0, out["banner_fake"]   # synthetic events, .click(), a label around it: nothing
    assert out["banner_elsewhere"] == 0 and out["banner_trusted"] == 1, (out["banner_elsewhere"], out["banner_trusted"])
    assert out["banner_sent"][-2:] == ["input", "resume"], out["banner_sent"]   # his press relayed first, then the resume
    assert out["banner_still"] == 1 and out["banner_off"] == [] and out["banner_after_release"] == [], out
    # review F3 (2026-12-08): clickjacking — hidden by the page's CSS, under a click-through decoy, shrunk under its own
    # button, filtered away: his click on the spot asks for nothing; the banner back to normal, his press counts again
    # Every styling attack either changes nothing he sees (same: the top of the page pixel-identical to the clean banner — its
    # own shadow stylesheet wins) and his click on an honest banner counts, or it shows and his click asks for nothing.
    # Review round 2 (2026-12-08, /tmp/resume-review/banner_cj.mjs): moved, its words blanked by inherited text properties,
    # shrunk, faded, filtered, clipped — all neutralized; covered words, a clip or transform on <html>, a reparented host, a
    # click-through decoy — shown, and his click asks for nothing.
    styled = {**out["cj"], **{k: v for k, v in out["cj2"].items() if isinstance(v, dict)}}
    for name, v in styled.items():
        assert v["same"] is True or v["n"] == 0, (name, v)
    neutralized = {"opacity", "tiny", "filter", "moved", "moved_blank", "fill_transparent", "text_security", "font_zero", "inline_moved", "clip_host",
                   "selection_blank", "selection_barcolour", "selection_host_only", "direction_rtl"}   # round 3: the selection highlight, direction
    assert all(styled[k]["same"] is True for k in neutralized), {k: styled[k] for k in neutralized}
    assert all(styled[k] == {"n": 0, "same": False} for k in ("decoy", "cover_words", "html_clip", "html_transform", "reparent", "quirks_narrow")), styled
    # round 3: a refused press right after a window swap says so in the banner, and is relayed as his press
    assert "once more" not in (out["swap_note"][0] or "") and "click Resume once more" in (out["swap_note"][1] or ""), out["swap_note"]
    assert out["swap_relayed"] >= 1, out["swap_relayed"]
    assert out["cj_honest"] == 1, out["cj_honest"]
    # the page focusing it for his Tab; another window in front or just swapped away; pointer lock let go just before; a
    # press dragged away — nothing. In front again for a while, the lock long gone: his click counts.
    cj2 = {k: v for k, v in out["cj2"].items() if not isinstance(v, dict)}
    after_swap, after_lock = cj2.pop("after_swap"), cj2.pop("after_lock")
    # round 3: a stall of the page's own — a press stamped before it (the control counts), a swap hidden behind it
    assert (cj2.pop("cdp_click"), cj2.pop("stall_click"), cj2.pop("stall_swap"), cj2.pop("after_stall")) == (1, 0, 0, 1), out["cj2"]
    assert out["lock_taken"] is True, "the page could not even take the pointer lock: the case proves nothing"
    assert out["swap_unfocused"] is True, "the popup did not take the focus: the swap cases prove nothing"
    assert all(v == 0 for v in cj2.values()) and after_swap == 1 and after_lock == 1, out["cj2"]
    assert out["banner_tabindex"] == "-1", out["banner_tabindex"]
    assert out["banner_kept_by_release"] == 1, out["banner_kept_by_release"]
    # AFOS's own Resume: a completed press and release on it, the window in front 0.5 s, no lock — or Enter on it
    a = out["afos"]
    assert a["lock_taken"] is True, a
    assert (a["fake"], a["click"], a["dragged"], a["enter"]) == (0, 1, 0, 1), a
    assert (a["behind_window"], a["window_swap"], a["after_swap"], a["lock_exit"]) == (0, 0, 1, 0), a


def _assert_page_classes(out):
    """What the page treats as secret (never filled, outlined for him) — values and structure decide it inside the page."""
    v, s, sec = out["flags"], out["structure"], [True, True]
    assert v["pw"] == sec and v["nb"] == sec and v["masked"] == sec and v["d1"] == sec and v["d2"] == sec, v   # finding 1
    assert v["ph"] == [False, True] and v["tel"] == [False, True] and v["email"] == [False, True], v           # ordinary: filled, no value
    assert all(v[i] == sec for i in ("c1", "c2", "kp", "k0", "k1", "k2", "k3", "w0", "w5")), v               # N1
    # round 3: div›span›input boxes with no form (one-character inputs counted across the document, so the initial here too),
    # Amex 4-6-5 by length, a 4×4 split without maxlength by its joined digits
    assert all(v[i] == sec for i in ("n0", "n3", "n5", "ini", "a0", "a1", "a2", "j0", "j1", "j2", "j3")), v
    assert s == {"masked": True, "d1": True, "k2": True, "n3": True, "j2": True, "a1": True}, s
    assert v["e0"] == [False, False], v   # an empty field beside them stays fillable
    assert dict((i, (sc, fl)) for i, sc, fl in out["lone"]) == {"nm": (False, False), "ini": (False, True), "em": (False, False)}, out["lone"]
    # round 4: a label, placeholder or option that holds what an ORDINARY field holds (≥ 4 characters, any case) is not reported
    e, hid = out["echo"], "(hidden: echoes a field)"
    f = {x[0]: x[1:] for x in e["fields"]}
    assert e["leak"] is False, e
    assert f["nm"][0] == hid and f["up"][1] == hid and f["city"][1] == hid, f   # mirror span, upper-cased placeholder, e.g. <value>
    assert f["sel"][2] == ["-", hid] and f["pw"][0] == "Passwort" and f["city"][0] == "City", f
    # round 6: what a secret field holds changes nothing in the reply (the round-5 piece scrub was an oracle on it)
    assert out["oracle"] == {"hunter2xyz": True, "Germany": True, "Austria": True, "Peru": True, "Street": True}, out["oracle"]
    # round 6: the page's own label.click(), focus, select, button.click() and synthetic events are not his input — the take-over
    # goes on and nothing is relayed; his first Enter while the block is up is held once and the bar says so; the second goes through
    assert out["keys_fake"]["inputs"] == 0 and out["keys_fake"]["active"] is True, out["keys_fake"]
    k1, k2 = out["keys_first"], out["keys_second"]
    assert k1["enters"] == 0 and k1["inputs"] == 1 and k1["active"] is False and k1["bar"] == ["Ready — press Enter again"], k1
    assert k2["enters"] == 1 and k2["bar"] == [], k2


def _assert_page_fill(out):
    """The fill in the page alone: `landed`, no echo, a split card number refused, the N2/N3 stops."""
    ld, refs = out["landed"], out["refs"]
    assert ld["filled"] == [refs["nick2"], refs["up"]] and ld["landed"] == {refs["nick2"]: True, refs["up"]: False}, ld   # the page upper-cased it
    assert "Anni" not in ld["text"] and "abc" not in ld["text"] and "ABC" not in ld["text"], ld["text"]
    assert {x["ref"] for x in ld["refused"]} == set(refs["e"]) and all(x["why"] == "secret field: type this yourself" for x in ld["refused"]), ld
    assert ld["e"] == ["", "", "", ""], ld
    # round 4: a frame over the view inside a closed shadow root stops the take-over; scrolling field to field does not
    sh, sc = out["shadow_stop"], out["scroll_ok"]
    assert sh["stopped"] is True and sh["filled"] == [] and "covered the view" in sh["reason"], sh
    bc = out["bar_cover"]   # round 5: over the Stop bar alone
    assert bc["stopped"] is True and bc["filled"] == [] and "Stop bar" in bc["reason"], bc
    pc, fs = out["part_cover"], out["frame_scroll_ok"]   # round 5: the left 45 % stops; a frame there all along does not
    assert pc["stopped"] is True and pc["filled"] == [] and "covered" in pc["reason"], pc
    assert fs["stopped"] is False and fs["filled"] == 1 and fs["scrolled"] is True and fs["still"] is True, fs
    assert sc["stopped"] is False and sc["filled"] == 2 and sc["scrolled"] is True, sc
    # review N3: fields whose inline handler submits / navigates / saves on change are skipped by name, nothing changed, nowhere navigated
    p = out["presub"]
    assert {x["ref"] for x in p["refused"]} == {out["refs"]["save"], out["refs"]["sel"]} and all("fill it yourself" in x["why"] for x in p["refused"]), p
    assert p["filled"] == [out["refs"]["tel"]] and p["save"] == "" and p["sel"] == "" and p["url"] == "/", p
    # review N2: pointerdown+preventDefault / swallowed click still stop; an inserted frame aborts the take-over
    assert out["pointer_stop"]["stopped"] is True and out["pointer_stop"]["filled"] == [], out["pointer_stop"]
    assert out["overlay_stop"]["stopped"] is True and "frame" in out["overlay_stop"]["reason"] and out["overlay_stop"]["filled"] == [] and out["overlay_stop"]["bar"] is False, out["overlay_stop"]
    # N2, a frame that was there before, hidden, and is shown over the view during the take-over stops it too
    rv = out["reveal_stop"]
    assert rv["stopped"] is True and rv["filled"] == [] and ("frame" in rv["reason"] or "covered" in rv["reason"]), rv
    # N3, an ancestor's onfocusout that saves: the field is skipped by name and keeps its empty value
    pf = out["presub_focusout"]
    assert pf["filled"] == [] and [x["ref"] for x in pf["refused"]] == [out["refs"]["fo"]] and "fill it yourself" in pf["refused"][0]["why"] and pf["fo"] == "", pf
    # finding 9 / 3: the page's own #__afosHands and #afos-hands-bar elements change nothing; our bar is a closed shadow root
    assert any(t.startswith("Coordinator is filling this form") and closed and n == 0 for t, closed, n in out["bar"]), out["bar"]
    # finding 7: Esc between take() and fill() stops the fill
    assert out["late"]["stopped"] is True and out["late"]["filled"] == [] and out["late"]["email"] == "a@b.c", out["late"]
    assert not any(t.startswith("Coordinator") for t in out["late"]["bars"])
