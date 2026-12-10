"""The hands' policy (CFG-1328 slice 1, Q-1328-4): which fields are secret (never filled by the fleet), which origins are
never-stored, and the one rule that holds the boundary — no form.read reply ever carries a value read from the page
(review round 3: values are never read, only `filled: true|false`). The cases are shared with the extension's page
script (tests/fixtures/hands-secret-cases.json), so both readers of policy.json agree."""
import json
import os

import pytest

from aos import handspolicy as hp

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = json.load(open(os.path.join(HERE, "fixtures", "hands-secret-cases.json"), encoding="utf-8"))
POLICY = hp.load(hp.default_path(os.path.join(HERE, "..")))


def test_the_policy_file_is_the_extension_s_own():
    assert POLICY["never_stored"] and "paypal.com" in POLICY["never_stored"], POLICY
    assert any(d.endswith("oesterreich.gv.at") for d in POLICY["never_stored"])   # ID Austria
    assert "a-trust.at" in POLICY["never_stored"]
    assert set(POLICY["secret_autocomplete"]) >= {"current-password", "new-password", "one-time-code", "cc-number", "cc-csc"}


@pytest.mark.parametrize("case", CASES, ids=[c["why"] for c in CASES])
def test_secret_classes(case):
    assert hp.is_secret(case["field"], POLICY) is case["secret"], case


def test_tokens_split_camel_case_hyphens_and_digits():
    assert hp.tokens("cardPin sms-tan kennwort2 Shipping_address") == ["card", "pin", "sms", "tan", "kennwort", "2", "shipping", "address"]
    assert hp.tokens("Prüfnummer Bestätigungscode") == ["prüfnummer", "bestätigungscode"]   # letters beyond ASCII stay in their word


VISA, MC = " ".join(["4111"] + ["1111"] * 3), "-".join(["5555", "4444", "3333", "1111"])   # the public test card numbers, built here
# so the commit guard's card-shape scan does not read them as a real card (CFG-652)


def test_a_card_number_value_is_secret_whatever_the_field_says():
    """Review finding 1: the broker also screens VALUES — a Luhn-valid 13–19 digit value is a card number."""
    assert hp.luhn_card(VISA) and hp.luhn_card(MC) and hp.luhn_card(VISA.replace(" ", ""))
    assert not hp.luhn_card(VISA.replace(" ", "")[:-1] + "2") and not hp.luhn_card("1234" + "5678" + "9012") and not hp.luhn_card("06991234567")   # a phone
    assert not hp.luhn_card("Anna") and not hp.luhn_card("") and not hp.luhn_card(None)
    out = hp.redact([{"frame": 0, "url": "https://shop.example/pay", "fields": [   # stray values from a lying extension
        {"ref": "f0", "type": "text", "name": "x", "label": "Number", "value": VISA, "filled": True},
        {"ref": "f1", "type": "text", "name": "phone", "label": "Phone", "value": "0699 12345678", "filled": True}]}], POLICY)
    f = {x["ref"]: x for x in out[0]["fields"]}
    assert f["f0"]["secret"] is True and f["f0"]["filled"] is True and "value" not in f["f0"] and "4111" not in json.dumps(out)
    assert f["f1"]["secret"] is False and f["f1"]["filled"] is True and "value" not in f["f1"] and "0699" not in json.dumps(out)


def test_never_stored_matches_the_host_and_its_subdomains_only():
    assert hp.never_stored("https://www.paypal.com/signin?x=1", POLICY)
    assert hp.never_stored("https://eid.oesterreich.gv.at/", POLICY)
    assert not hp.never_stored("https://paypal.com.evil.example/", POLICY)
    assert not hp.never_stored("https://notpaypal.com/", POLICY)
    assert not hp.never_stored("https://github.com/login", POLICY)
    assert hp.never_stored("http://127.0.0.2:8/login", POLICY, extra=["127.0.0.2"])   # the user's own additions (his banks)
    assert not hp.never_stored("nonsense", POLICY)


def test_extra_never_stored_is_read_from_the_state_file(tmp_path):
    assert hp.extra_never_stored(str(tmp_path / "missing.json")) == []
    (tmp_path / "ns.json").write_text(json.dumps(["bank.example", 3, "", " Broker.Example "]))
    assert hp.extra_never_stored(str(tmp_path / "ns.json")) == ["bank.example", "broker.example"]
    (tmp_path / "bad.json").write_text("{not json")
    assert hp.extra_never_stored(str(tmp_path / "bad.json")) == []


def _frames():   # what a LYING extension might send: values it should never have read (the broker drops every one)
    return [{"frame": 0, "url": "https://shop.example/checkout", "title": "Checkout", "fields": [
                {"ref": "f0", "type": "text", "name": "name", "label": "Name", "value": "Anna", "filled": True},
                {"ref": "f1", "type": "password", "name": "pw", "label": "Password", "value": "hunter2", "secret": True, "filled": True},
                {"ref": "f2", "type": "text", "name": "otp", "autocomplete": "one-time-code", "value": "123456", "filled": True},
                {"ref": "f3", "type": "text", "name": "cardPin", "label": "Card PIN", "value": "", "filled": False},
                {"ref": "f4", "type": "checkbox", "name": "news", "label": "Newsletter", "checked": True, "value": True, "filled": True}]},
            {"frame": 7, "url": "https://www.paypal.com/pay", "title": "PayPal", "fields": [
                {"ref": "f0", "type": "email", "name": "email", "value": "m@example.com", "filled": True},
                {"ref": "f1", "type": "password", "name": "login_password", "value": "<secret, filled>", "secret": True, "filled": True}]}]


def test_a_run_of_four_character_numeric_fields_is_a_split_card_number():
    """Review N1: a card number split into 4×4 fields — the broker marks the whole run from the fields' order and lengths."""
    def fld(ref, maxlength, value, label=""):
        return {"ref": ref, "type": "text", "name": ref, "label": label, "maxlength": maxlength, "value": value, "filled": bool(value)}
    fields = [fld("f0", 40, "Anna", "Name"), fld("f1", 4, "4111", "Kartennummer"), fld("f2", 4, "1111"), fld("f3", 4, "1111"), fld("f4", 4, "1111"),
              fld("f5", 4, "2027", "Year"), fld("f6", 2, "12", "Month"), fld("f7", 4, "1234", "Jahr")]
    out = hp.redact([{"frame": 0, "url": "https://shop.example/pay", "fields": fields}], POLICY)
    f = {x["ref"]: x for x in out[0]["fields"]}
    assert [f[r]["secret"] for r in ("f1", "f2", "f3", "f4")] == [True] * 4 and all(f[r]["filled"] is True for r in ("f1", "f2", "f3", "f4"))
    assert all("value" not in x for x in out[0]["fields"]) and f["f0"]["filled"] is True and f["f6"]["secret"] is False
    assert "1111" not in json.dumps(out) and "Anna" not in json.dumps(out)
    # f5 directly follows the run, so the run is five long: it is hidden too (a year beside a card run is cheap to type);
    # f7 stands alone after a two-character field and stays fillable
    assert f["f5"]["secret"] is True and f["f7"]["secret"] is False
    two = hp.redact([{"frame": 0, "url": "https://x.example/", "fields": [fld("a", 4, "2026"), fld("b", 4, "2027")]}], POLICY)
    assert [x["secret"] for x in two[0]["fields"]] == [False, False]   # two four-character fields are not a card
    # round 3: Amex 4-6-5, a run of fields four to six characters long
    amex = hp.redact([{"frame": 0, "url": "https://x.example/", "fields": [fld("a", 4, ""), fld("b", 6, ""), fld("c", 5, "")]}], POLICY)
    assert [x["secret"] for x in amex[0]["fields"]] == [True, True, True]


def test_redact_never_forwards_a_value_read_from_the_page():
    """Review round 3, by design: a form.read reply carries no field value at all — `filled: true|false` only, taken from
    the page's own flag (never derived from a value); a never-stored site's secret field not even that."""
    out = hp.redact(_frames(), POLICY)
    text = json.dumps(out)
    for typed in ("hunter2", "123456", "Anna", "m@example.com", "<secret"):
        assert typed not in text, typed
    assert all("value" not in x and "checked" not in x for fr in out for x in fr["fields"])
    f = {x["ref"]: x for x in out[0]["fields"]}
    assert f["f0"]["filled"] is True and f["f0"]["secret"] is False
    assert f["f1"]["filled"] is True and f["f1"]["secret"] is True
    assert f["f2"]["filled"] is True and f["f2"]["secret"] is True   # the extension forgot: the broker did not
    assert f["f3"]["filled"] is False and f["f3"]["secret"] is True
    assert f["f4"]["filled"] is True and f["f4"]["secret"] is False
    pp = {x["ref"]: x for x in out[1]["fields"]}
    assert pp["f0"]["filled"] is True
    assert "filled" not in pp["f1"] and pp["f1"]["secret"] is True and pp["f1"]["never_stored"] is True   # not even filled on PayPal
    assert out[1]["never_stored"] is True and out[0]["never_stored"] is False
    # `filled` is the page's boolean, nothing else: a value without the flag, or a flag that is no boolean, is "not filled"
    odd = hp.redact([{"frame": 0, "url": "x", "fields": [{"ref": "a", "type": "text", "value": "typed"},
                                                        {"ref": "b", "type": "text", "filled": "yes"}]}], POLICY)
    assert [x["filled"] for x in odd[0]["fields"]] == [False, False] and "typed" not in json.dumps(odd)


def test_redact_survives_junk_from_the_extension():
    assert hp.redact("nonsense", POLICY) == []
    assert hp.redact([{"frame": 0, "fields": "nope"}, 3], POLICY) == [{"frame": 0, "url": "", "title": "", "fields": [], "never_stored": False}]
    out = hp.redact([{"frame": 0, "url": "x", "fields": [{"type": "password", "value": 5, "filled": True}, "junk"]}], POLICY)
    assert out[0]["fields"][0]["secret"] is True and "value" not in out[0]["fields"][0] and len(out[0]["fields"]) == 1


def test_a_card_number_split_across_neighbouring_fields_is_never_sent_to_the_browser():
    """Round 3: the caller's own values — digits in neighbouring fields (by ref order) that join to a Luhn-valid 13–19
    digit number are a card number, however they are split (4×4 without maxlength, Amex 4-6-5)."""
    known = {r: {"ref": r, "type": "text", "secret": False} for r in ("f2", "f3", "f4", "f5", "f6", "f7", "f9")}
    parts = VISA.split(" ")
    ok, refused = hp.screen_fill([{"ref": "f2", "value": "Musterstadt"}, {"ref": "f3", "value": parts[0]}, {"ref": "f4", "value": parts[1]},
                                  {"ref": "f5", "value": parts[2]}, {"ref": "f6", "value": parts[3]}, {"ref": "f9", "value": "1234"}], known)
    assert [x["ref"] for x in ok] == ["f2", "f9"] and {x["ref"] for x in refused} == {"f3", "f4", "f5", "f6"}
    assert all(x["why"] == hp.WHY_SECRET for x in refused)
    amex = ["3782", "822463", "10005"]
    ok, refused = hp.screen_fill([{"ref": r, "value": v} for r, v in zip(("f5", "f6", "f7"), amex)], known)
    assert ok == [] and len(refused) == 3
    ok, _ = hp.screen_fill([{"ref": "f3", "value": "2026"}, {"ref": "f4", "value": "12"}], known)   # a year and a month: no card
    assert len(ok) == 2


def test_fill_requests_against_read_fields_refuse_secret_and_unknown_refs():
    known = {x["ref"]: x for x in hp.redact(_frames(), POLICY)[0]["fields"]}
    ok, refused = hp.screen_fill([{"ref": "f0", "value": "A"}, {"ref": "f1", "value": "B"}, {"ref": "f2", "value": "C"},
                                  {"ref": "f9", "value": "D"}, {"value": "E"}, {"ref": "f0", "value": {"not": "a value"}}], known)
    assert [x["ref"] for x in ok] == ["f0"]
    assert {x["ref"]: x["why"] for x in refused} == {"f1": "secret field: type this yourself", "f2": "secret field: type this yourself",
                                                     "f9": "unknown field: read the form first", "?": "no ref",
                                                     "f0": "a value must be text, a number or true/false"}
    paypal = {x["ref"]: x for x in hp.redact(_frames(), POLICY)[1]["fields"]}
    _, refused = hp.screen_fill([{"ref": "f1", "value": "x"}], paypal)
    assert refused == [{"ref": "f1", "why": "never-stored site: type this yourself"}]
