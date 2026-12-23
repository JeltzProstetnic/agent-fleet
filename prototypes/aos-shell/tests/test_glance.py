"""UN-121 on the server: the top row at a glance — the VRAM bar's data under Performance (CFG-1284), one dot per probed
machine plus AFD under Infrastructure (CFG-1285), the worst dependency dot under Settings (CFG-1286) — riding on GET
/api/fleet-state, and the Settings section's rows on GET /api/deps. nvidia-smi, the AFD lease, the host probe and the
version reader are injected fakes: nothing here reaches a real card, host, AFD or registry.

The public core knows no other machine with cards and no often-off device (CFG-1327 S1: an installation's overlay names
them, "host"); the tests here name their own — MACHINES and OFTEN_OFF below, passed in or patched in as the module's
defaults. The owner's own (from its overlay) are tests/test_owner_glance.py's."""
import json
import threading
import time
import urllib.request

import pytest

import server
from aos import infra

RAW_LEASES = {"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": 2_000_000,
              "active": [{"project": "notes", "job": "voice-batch", "amount": 8700, "granted_at": 1_400_000, "secret": "x"}],
              "queue": [{"project": "lab", "job": "twin", "amount": 12000, "position": 1}]}
GPU = {"name": "NVIDIA GeForce RTX 4090", "used": 14746, "total": 24564, "util": 37, "temp": 52}
INFRA = {"hosts": [{"name": "vps", "host": "203.0.113.7", "port": 22, "up": True, "ms": 31},
                   {"name": "nuc", "host": "10.0.0.199", "port": 22, "up": False, "ms": None},
                   {"name": "deck", "host": "deck.local", "port": 22, "up": False, "ms": None},
                   {"name": "hostinger", "host": "198.51.100.4", "port": 65002, "up": True, "ms": 48},
                   {"name": "robot", "host": "robot.local", "port": 22, "up": True, "ms": 9}],
         "afd": True, "afd_at": {"host": "afd.example.org", "ms": 120}}
# a test installation's own machines: one more machine with two cards (each its own AFD lease), and the often-off devices
MACHINES = ({"id": "z8", "name": "Z8", "host": "z8", "resources": ("gpu:z8-0", "gpu:z8-1")},)
OFTEN_OFF = ("deck", "deck2", "robot")


@pytest.fixture
def installation(monkeypatch):
    """MACHINES and OFTEN_OFF as the module's defaults — what an overlay's "host" would give (the server reads them there)."""
    monkeypatch.setattr(infra, "GPU_MACHINES", MACHINES)   # no machines.json in a test server: every entry is another machine
    monkeypatch.setattr(infra, "OFTEN_OFF", OFTEN_OFF)


# CFG-1314 (UN-127, the DEV 2026-12-05: "performance needs to show the z8 data as well, and the vram usage line should have 3
# parts, 1st is the 4090, second and third the z8"): one ssh read of the Z8 — /proc/stat twice, meminfo, both cards
STAT1 = "cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 50 0 50 400 0 0 0 0 0 0\ncpu1 50 0 50 400 0 0 0 0 0 0\n"
STAT2 = "cpu  300 0 200 1300 0 0 0 0 0 0\ncpu0 200 0 100 600 0 0 0 0 0 0\ncpu1 100 0 100 700 0 0 0 0 0 0\n"
MEMINFO = "MemTotal:       262144000 kB\nMemAvailable:   196608000 kB\nSwapTotal:       8388608 kB\nSwapFree:        8388608 kB\n"
Z8_SMI = "NVIDIA RTX PRO 4500 Blackwell, 21800, 32623, 12, 41\nNVIDIA RTX PRO 4500 Blackwell, 30100, 32623, 88, 63\n"
Z8_OUT = STAT1 + "@@\n" + STAT2 + "@@\n" + MEMINFO + "@@\n" + Z8_SMI
RAW_Z8_0 = {"capacity": 32000, "used": 21500, "free": 10500, "unit": "MiB", "server_now": 2_000_000, "queue": [],
            "active": [{"project": "infrastructure", "job": "z8-llm", "amount": 21500, "granted_at": 1_000_000, "secret": "y"}]}


def test_the_vram_bar_is_the_whole_card_with_a_tick_for_the_fleets_lease():
    v = infra.vram_view(GPU, RAW_LEASES)
    print(json.dumps(v))
    assert (v["used"], v["total"], v["pct"], v["util"], v["temp"]) == (14746, 24564, 60.0, 37, 52)
    assert v["leased"] == 8700 and v["lease_pct"] == 35.4 and v["lease_ok"] is True
    assert v["holders"] == [{"project": "notes", "job": "voice-batch", "amount": 8700}], "who holds what — never ids or secrets"
    assert v["queued"] == [{"project": "lab", "job": "twin", "amount": 12000}]
    assert "secret" not in json.dumps(v)
    nolease = infra.vram_view(GPU, None)
    assert nolease["leased"] is None and nolease["lease_ok"] is False and nolease["holders"] == []
    assert infra.vram_view(None, RAW_LEASES) is None, "no NVIDIA card or nvidia-smi failed: hidden"
    assert infra.vram_view({**GPU, "total": 0}, None) is None



def test_the_z8_is_read_in_one_ssh_call_cpu_memory_and_both_cards():
    seen = []

    def run(argv, timeout=8):
        seen.append((argv, timeout))
        return Z8_OUT
    r = infra.remote_load("z8", run)
    print(json.dumps(r))
    argv, timeout = seen[0]
    assert len(seen) == 1 and argv[0] == "ssh" and "BatchMode=yes" in argv and "z8" in argv and timeout <= 8
    assert r["cpu"] == infra.cpu_percent(STAT1, STAT2) and len(r["cpu"]["cores"]) == 2
    assert r["memory"] == infra.parse_meminfo(MEMINFO)
    assert [(g["index"], g["used"], g["total"], g["util"]) for g in r["gpus"]] == [(0, 21800, 32623, 12), (1, 30100, 32623, 88)]
    assert infra.remote_load("z8", lambda a, timeout=8: "") is None, "ssh failed or the Z8 is off"
    assert infra.remote_load("z8", lambda a, timeout=8: "garbage") is None


def test_the_vram_line_has_three_parts_the_4090_then_z8_card_0_and_card_1():
    z8 = infra.remote_load("z8", lambda a, timeout=8: Z8_OUT)
    segs = infra.vram_segments(GPU, RAW_LEASES, {"z8": z8}, {"gpu:z8-0": RAW_Z8_0, "gpu:z8-1": None}, machines=MACHINES)
    print(json.dumps(segs))
    assert [(s["machine"], s["label"], s["resource"], s["up"]) for s in segs] == [
        ("this PC", "RTX 4090", "gpu:wsl-4090", True), ("Z8", "Z8 card 0", "gpu:z8-0", True), ("Z8", "Z8 card 1", "gpu:z8-1", True)]
    assert segs[0]["used"] == 14746 and segs[0]["leased"] == 8700, "the 4090 as before (no machines.json: this machine is the default)"
    assert segs[1]["used"] == 21800 and segs[1]["pct"] == 66.8 and segs[1]["leased"] == 21500 and segs[1]["lease_ok"] is True
    assert segs[1]["holders"] == [{"project": "infrastructure", "job": "z8-llm", "amount": 21500}] and "secret" not in json.dumps(segs)
    assert segs[2]["used"] == 30100 and segs[2]["lease_ok"] is False and segs[2]["leased"] is None
    down = infra.vram_segments(GPU, RAW_LEASES, {"z8": None}, {}, machines=MACHINES)
    assert [s["up"] for s in down] == [True, False, False], "the Z8 unreachable: its two parts stay, greyed"
    assert down[1] == {"machine": "Z8", "label": "Z8 card 0", "resource": "gpu:z8-0", "up": False}
    nolocal = infra.vram_segments(None, None, {"z8": z8}, {}, machines=MACHINES)
    assert [s["up"] for s in nolocal] == [False, True, True] and nolocal[0]["label"] == "this PC", "an unread single card: the machine's name"
    assert infra.vram_segments(None, None, {}, {}, machines=MACHINES) is None, "no card anywhere: the bar is hidden"
    # the public core names no other machine: this PC's card alone, whatever was read elsewhere
    alone = infra.vram_segments(GPU, RAW_LEASES, {"z8": z8}, {"gpu:z8-0": RAW_Z8_0})
    assert [(s["label"], s["up"]) for s in alone] == [("RTX 4090", True)]
    assert infra.vram_segments(None, None, {"z8": z8}, {}) is None, "and no card here: hidden"

def test_the_card_is_read_through_nvidia_smi_and_hidden_when_it_fails():
    seen = []

    def run(argv, timeout=8):
        seen.append((argv[0], timeout))
        return "NVIDIA GeForce RTX 4090, 14746, 24564, 37, 52\n"
    assert infra.gpu_card(run) == GPU and seen == [("nvidia-smi", 4)]
    assert infra.gpu_card(lambda argv, timeout=8: "") is None
    assert infra.gpu_card(lambda argv, timeout=8: "NVIDIA-SMI has failed because it couldn't communicate with the driver\n") is None


DOWN = {"hosts": [{"name": "nas", "host": "nas.local", "port": 22, "up": False, "ms": None},
                  {"name": "deck2", "host": "deck2.local", "port": 22, "up": False, "ms": None},
                  {"name": "robot", "host": "robot.local", "port": 22, "up": False, "ms": None},
                  {"name": "router", "host": "10.0.0.1", "port": 2222, "up": False, "ms": None}], "afd": False}


def test_one_dot_per_machine_and_afd_green_red_grey_in_the_panels_order(installation):
    d = infra.infra_dots(INFRA)
    print(json.dumps(d))
    assert [(x["name"], x["state"]) for x in d] == [("vps", "up"), ("nuc", "down"), ("deck", "off"), ("hostinger", "up"),
                                                   ("robot", "up"), ("AFD", "up")]
    assert d[0] == {"name": "vps", "host": "203.0.113.7", "port": 22, "up": True, "ms": 31, "state": "up"}
    assert d[-1] == {"name": "AFD", "host": "afd.example.org", "port": None, "up": True, "ms": 120, "state": "up"}
    down = infra.infra_dots(DOWN)
    assert [x["state"] for x in down] == ["down", "off", "off", "down", "down"], "always-on red, often-off grey, AFD red"
    assert down[-1]["name"] == "AFD" and down[-1]["ms"] is None
    assert infra.infra_dots(None) is None


def test_without_an_often_off_list_every_machine_down_is_red():
    # the public core names no often-off device (an installation's overlay does): a machine down is a machine down
    assert [x["state"] for x in infra.infra_dots(DOWN)] == ["down", "down", "down", "down", "down"]
    assert [x["state"] for x in infra.infra_dots(INFRA)] == ["up", "down", "down", "up", "up", "up"]


def test_infrastructure_times_afd_and_names_its_address(monkeypatch, tmp_path):
    monkeypatch.setattr(infra, "_read", lambda path: "Host vps\n    HostName 203.0.113.7\n")
    monkeypatch.setattr(infra, "probe_hosts", lambda hosts, timeout=2.0: [{"name": h[0], "host": h[1], "port": h[2], "up": True, "ms": 5} for h in hosts])
    monkeypatch.setattr(infra, "_afd_get", lambda path: {"capacity": 1})
    monkeypatch.setattr(infra, "_afd_url", lambda: "https://afd.example.org")
    r = infra.infrastructure()
    print(json.dumps(r))
    assert [h["name"] for h in r["hosts"]] == ["vps"] and r["afd"] is True, "the public core adds no host of its own"
    assert r["afd_at"]["host"] == "afd.example.org" and isinstance(r["afd_at"]["ms"], int)
    # an installation's extra hosts (an overlay's "extra_hosts": not in ~/.ssh/config) come after the ssh config's
    monkeypatch.setattr(infra, "EXTRA_HOSTS", [("robot", "robot.local", 22)])
    assert [h["name"] for h in infra.infrastructure()["hosts"]] == ["vps", "robot"]
    # Q-1327-16: no consent, no probe — not one host, and AFD still answers for itself
    r = infra.infrastructure(probe=False)
    assert r["hosts"] == [] and r["afd"] is True and r["afd_at"]["host"] == "afd.example.org"


# ---- the server: the glance on the 5 s poll, never blocked by the 3 s probe ----
@pytest.fixture
def app(tmp_path, monkeypatch):
    for k in ("AFD_URL", "AFD_TOKEN", "GPI_STATE", "CARE_FILE"):
        monkeypatch.delenv(k, raising=False)
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
                                       "|---|---|---|---|---|---|---|---|---|\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        fleet_session=str(tmp_path / "nofs.sh"))
    httpd = server.make_server(cfg)
    a = httpd.RequestHandlerClass.app
    a.session_record = lambda pid: None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"app": a, "base": f"http://127.0.0.1:{httpd.server_address[1]}"}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def test_a_test_server_reads_no_card_probes_no_host_and_reads_no_version(app):
    a = app["app"]
    assert a.gpu_card() is None and a.infrastructure() is None and a.deps_read() is None
    assert a.remote_load("z8") is None, "a test server never reaches the Z8"
    g = _get(app["base"] + "/api/fleet-state")["glance"]
    print(g)
    assert g == {"vram": None, "infra": None, "deps": None}


def test_the_glance_rides_on_fleet_state(app, installation):
    a = app["app"]
    a.gpu_card = lambda: dict(GPU)
    a.lease_raw = lambda: RAW_LEASES
    a.remote_load = lambda host: infra.remote_load(host, lambda argv, timeout=8: Z8_OUT)
    a.remote_lease_raw = lambda res: RAW_Z8_0 if res == "gpu:z8-0" else None
    a.infrastructure = lambda: INFRA
    a.deps_read = lambda: {"rows": [{"id": "claude-code", "label": "Claude Code", "installed": "2.1.280", "latest": "2.1.336",
                                     "state": "yellow", "why": "x"}]}
    a.spawn = lambda f: f()   # the background refresh, inline here
    g = _get(app["base"] + "/api/fleet-state")["glance"]
    print(json.dumps(g))
    assert [v["label"] for v in g["vram"]] == ["RTX 4090", "Z8 card 0", "Z8 card 1"]
    assert g["vram"][0]["used"] == 14746 and g["vram"][0]["leased"] == 8700
    assert g["vram"][1]["used"] == 21800 and g["vram"][1]["leased"] == 21500 and g["vram"][2]["used"] == 30100
    assert [x["state"] for x in g["infra"]] == ["up", "down", "off", "up", "up", "up"]
    assert g["deps"]["state"] == "yellow" and "Claude Code 2.1.280 → 2.1.336" in g["deps"]["title"]
    rows = _get(app["base"] + "/api/deps")
    assert rows["rows"][0]["id"] == "claude-code"


def test_jobs_list_the_leases_of_every_card_not_only_this_machines(app, installation):
    # CFG-1679 (the user 2026-12-22 13:45: "the jobs top bar item now shows one job, the cru one on the 4090. still no further jobs
    # show"): the Z8's leases are jobs too, each named with its card
    a = app["app"]
    a.lease_raw = lambda: RAW_LEASES
    a.remote_lease_raw = lambda res: RAW_Z8_0 if res == "gpu:z8-0" else None
    a.spawn = lambda f: f()
    tasks = _get(app["base"] + "/api/fleet-state")["tasks"]
    leases = [(t["project"], t.get("resource")) for t in tasks if t["kind"] == "lease"]
    print(leases)
    assert ("notes", "gpu:wsl-4090") in leases and ("lab", "gpu:wsl-4090") in leases
    assert ("infrastructure", "gpu:z8-0") in leases, "the Z8's lease is a job as well"
    assert "y" not in [t.get("secret") for t in tasks]


def test_the_slow_probe_never_blocks_the_poll_and_runs_once_a_minute(app):
    a = app["app"]
    gate, calls = threading.Event(), []

    def slow():
        calls.append(time.time())
        gate.wait(5)
        return INFRA
    a.infrastructure = slow
    t = time.time()
    g = _get(app["base"] + "/api/fleet-state")["glance"]
    took = time.time() - t
    print(f"first poll with a 5 s probe in flight: {took:.2f} s, infra={g['infra']}")
    assert took < 2.0 and g["infra"] is None, "the first poll answers at once, before the first probe"
    _get(app["base"] + "/api/fleet-state")
    assert len(calls) == 1, "one probe in flight at a time"
    gate.set()
    for _ in range(50):
        if a._cache.get("infrastructure"):
            break
        time.sleep(0.05)
    g = _get(app["base"] + "/api/fleet-state")["glance"]
    assert [x["name"] for x in g["infra"]][-1] == "AFD" and len(calls) == 1, "fresh for 60 s: no second probe"
    a._cache["infrastructure"] = (time.time() - 61, INFRA)
    _get(app["base"] + "/api/fleet-state")
    for _ in range(50):
        if len(calls) == 2:
            break
        time.sleep(0.05)
    assert len(calls) == 2, "stale after 60 s: probed again, in the background"


def test_nvidia_smi_is_cached_briefly_between_polls(app):
    a = app["app"]
    n = []
    a.gpu_card = lambda: n.append(1) or dict(GPU)
    for _ in range(3):
        _get(app["base"] + "/api/fleet-state")
    assert len(n) == 1, f"nvidia-smi ran {len(n)} times for 3 polls inside its cache window"
    a._cache["vram"] = (time.time() - server.VRAM_TTL - 1, GPU)
    _get(app["base"] + "/api/fleet-state")
    assert len(n) == 2


def test_api_deps_says_pending_before_the_first_read(app):
    a = app["app"]
    gate = threading.Event()
    a.deps_read = lambda: gate.wait(5) and None
    r = _get(app["base"] + "/api/deps")
    gate.set()
    print(r)
    assert r == {"rows": None, "pending": True}


def test_performance_lists_the_z8_and_says_reading_before_its_first_answer():
    z8 = infra.remote_load("z8", lambda a, timeout=8: Z8_OUT)
    m = infra.remote_machines({"z8": z8}, lambda res: RAW_Z8_0 if res == "gpu:z8-0" else None, machines=MACHINES)
    assert [(x["name"], x["up"]) for x in m] == [("Z8", True)]
    assert [(g["index"], g["resource"], (g["lease"] or {}).get("used")) for g in m[0]["gpus"]] == [(0, "gpu:z8-0", 21500), (1, "gpu:z8-1", None)]
    assert "secret" not in json.dumps(m)
    assert infra.remote_machines({"z8": None}, lambda res: None, machines=MACHINES) == [{"name": "Z8", "up": False}]
    assert infra.remote_machines({"z8": None}, lambda res: None, machines=MACHINES, pending={"z8"}) == [{"name": "Z8", "up": False, "pending": True}]
    assert infra.remote_machines({"z8": z8}, lambda res: None) == [], "the public core lists no other machine"


def test_performance_on_the_server_lists_no_other_machine_in_the_public_core(app):
    a = app["app"]
    a.remote_load = lambda host: infra.remote_load(host, lambda argv, timeout=8: Z8_OUT)
    assert a.remote_loads() == {} and a.remote_leases() == {}
    assert a.glance()["vram"] is None, "a test server reads no card, and no other machine is named"


def test_a_driver_that_reports_fractional_temperatures_still_reads():
    # measured on the Z8 2026-12-05 (driver 620.70): nvidia-smi prints "33.62" for the temperature; an int() parse dropped
    # both cards, so the Z8's parts of the VRAM line read "not reachable" while the machine answered
    out = "NVIDIA RTX PRO 4500 Blackwell, 29728, 32623, 0, 33.62\nNVIDIA RTX PRO 4500 Blackwell, 20580, 32623, 0, 42.66\n"
    g = infra.parse_gpus(out)
    assert [(x["index"], x["used"], x["total"], x["util"], x["temp"]) for x in g] == [(0, 29728, 32623, 0, 34), (1, 20580, 32623, 0, 43)]
    assert infra.parse_gpu("NVIDIA GeForce RTX 4090, 14746, 24564, 37.0, 52\n")["util"] == 37
