"""The Z8's model server as a persona on it sees it (aos/endpoint.py; UN-098 "Always on, on the Z8", CFG-1297): unset / off /
refused / ready, the key read from its file at request time and never kept, the probe off the request thread and at most
every TTL s, the model back by itself. Fakes only: no real Z8, no network."""
import json
import os
import urllib.error

from aos import endpoint


class Clock:
    def __init__(self, t=1000.0):
        self.t = t

    def __call__(self):
        return self.t


def _ep(tmp_path, url="http://10.0.0.207:8080/v1", found=(), raise_code=None, key="k-one\n", spawn=None, clock=None):
    keyfile = tmp_path / ".config" / "z8-llm" / "api-key"
    if key is not None:
        keyfile.parent.mkdir(parents=True, exist_ok=True)
        keyfile.write_text(key)
    elif keyfile.exists():
        keyfile.unlink()
    calls = []

    def models(u, k):
        calls.append((u, k))
        if raise_code:
            raise urllib.error.HTTPError(u, raise_code, "nope", {}, None)
        return list(found)
    ep = endpoint.Endpoint(lambda: url, str(keyfile), models=models, clock=clock or Clock(), spawn=spawn, ttl=15)
    return ep, calls, keyfile


def test_without_an_address_it_is_not_set_up_and_nothing_is_asked(tmp_path):
    ep, calls, _ = _ep(tmp_path, url=None)
    st = ep.status()
    assert st == {"state": "unset", "detail": endpoint.NOT_SET_UP, "model": None} and ep.probe() == st
    assert "not set up" in st["detail"] and "Switch model" in st["detail"] and calls == []


def test_a_served_model_is_ready_and_the_first_one_is_used(tmp_path):
    ep, calls, _ = _ep(tmp_path, found=["qwen4-35b-a3b-uncensored", "other"])
    assert ep.status() == {"state": "ready", "detail": "", "model": "qwen4-35b-a3b-uncensored"}
    assert calls == [("http://10.0.0.207:8080/v1", "k-one")], "the key is the file's first line, without its newline"


def test_no_answer_or_no_model_is_off_with_the_freed_note(tmp_path):
    """The DEV: "only if <another project> needs the gpu, we remove either the llm or the voice stack or both for it" — a Z8
    that does not answer is not an error: the model was freed for another job, or is starting."""
    ep, _, _ = _ep(tmp_path, found=[])
    st = ep.status()
    assert st["state"] == "off" and st["model"] is None and st["detail"] == endpoint.NOT_LOADED
    assert "not loaded" in st["detail"] and "freed for" in st["detail"] and "starting" in st["detail"]


def test_a_refused_key_says_so_and_names_the_file_never_the_key(tmp_path):
    ep, _, keyfile = _ep(tmp_path, raise_code=401, key="k-secret-9\n")
    st = ep.status()
    assert st["state"] == "refused" and "refused the key" in st["detail"] and str(keyfile) in st["detail"], st
    assert "k-secret-9" not in json.dumps(st) and "k-secret-9" not in json.dumps({k: str(v) for k, v in vars(ep).items()})
    ep2, _, _ = _ep(tmp_path, raise_code=403)
    assert ep2.status()["state"] == "refused"
    ep3, _, keyfile3 = _ep(tmp_path, raise_code=401, key=None)
    assert "no key" in ep3.status()["detail"] and str(keyfile3) in ep3.status()["detail"], ep3.status()


def test_the_key_is_read_from_its_file_at_request_time_and_never_kept(tmp_path):
    ep, calls, keyfile = _ep(tmp_path, found=["m"], key="k-one\n")
    ep.probe()
    keyfile.write_text("k-two\n")
    ep.probe()
    os.remove(keyfile)
    ep.probe()
    assert [k for _, k in calls] == ["k-one", "k-two", None], calls
    assert endpoint.read_key(str(keyfile)) is None and endpoint.read_key(None) is None
    keyfile.write_text("  k-three  \n\nignored second line\n")
    assert endpoint.read_key(str(keyfile)) == "k-three"
    assert "k-three" not in json.dumps({k: str(v) for k, v in vars(ep).items()}) and "k-three" not in json.dumps(ep.status())


def test_status_is_the_last_probe_refreshed_off_the_thread_at_most_every_ttl(tmp_path):
    later, clock = [], Clock()
    ep, calls, _ = _ep(tmp_path, found=["m"], spawn=later.append, clock=clock)
    assert ep.status()["state"] == "ready" and len(calls) == 1 and later == [], "the first look at an address is now (no guess)"
    assert ep.status()["state"] == "ready" and len(calls) == 1, "within TTL: the last probe, no request"
    clock.t += 15
    st = ep.status()
    assert st["state"] == "ready" and len(calls) == 1 and len(later) == 1, "stale: the last result at once, the probe off the thread"
    clock.t += 1
    assert ep.status()["state"] == "ready" and len(later) == 1, "one probe at a time"
    later.pop()()
    assert len(calls) == 2 and ep.status()["state"] == "ready" and later == []
    # the answer path looks now, whatever the clock says
    assert ep.probe()["state"] == "ready" and len(calls) == 3


def test_an_endpoint_that_comes_back_is_ready_again_by_itself(tmp_path):
    clock, found = Clock(), []
    keyfile = tmp_path / "api-key"
    keyfile.write_text("k\n")
    ep = endpoint.Endpoint(lambda: "http://z8:8080/v1", str(keyfile), models=lambda u, k: list(found), clock=clock, spawn=lambda f: f(), ttl=15)
    assert ep.status()["state"] == "off"
    found.append("qwen4-35b-a3b-uncensored")
    assert ep.status()["state"] == "off", "within TTL nothing is asked again"
    clock.t += 15
    assert ep.status() == {"state": "ready", "detail": "", "model": "qwen4-35b-a3b-uncensored"}
    found.clear()
    clock.t += 15
    assert ep.status()["state"] == "off", "freed for another job: off again, no error"


def test_a_changed_address_is_looked_at_now(tmp_path):
    url, clock = ["http://a:8080/v1"], Clock()
    ep, calls, _ = _ep(tmp_path, found=["m"], spawn=lambda f: f(), clock=clock)
    ep.url_of = lambda: url[0]
    assert ep.status()["state"] == "ready" and calls[-1][0] == "http://a:8080/v1"
    url[0] = "http://b:8080/v1"
    assert ep.status()["state"] == "ready" and calls[-1][0] == "http://b:8080/v1" and len(calls) == 2
    url[0] = None
    assert ep.status()["state"] == "unset" and len(calls) == 2
