"""CFG-1712 (the owner 2026-12-23: "the performance dropdown shows "this pc" 80 cpu cores and then below again the z8. the 4090 is
no longer reported on"): Performance and the VRAM line show every machine ONCE, under its own name. The machine AFOS runs on is
machines.json's "this"; its name and its cards' AFD leases come from the installation's "gpu_machines" entry with that id —
never a hard-coded WSL — and every OTHER entry is read as a remote machine. A machine reached through AFOS's forced-command key
(machines.json gives it a key) is read with afos-remote.sh's read-only `load` verb, since that key runs no shell. Fakes only:
no card, no ssh, no AFD."""
import json
import os
import stat
import threading
import urllib.request

import pytest

import server
from aos import infra, machines, nightcare
from test_glance import MEMINFO, RAW_LEASES, RAW_Z8_0, STAT1, STAT2, Z8_OUT

GPUS = ({"id": "z8", "name": "Z8", "host": "z8", "resources": ("gpu:z8-0", "gpu:z8-1")},
        {"id": "wsl", "name": "PC", "host": "wsl", "resources": ("gpu:wsl-4090",)})
Z8_CARDS = [{"index": 0, "name": "NVIDIA RTX PRO 4500 Blackwell", "used": 21800, "total": 32623, "util": 12, "temp": 41},
            {"index": 1, "name": "NVIDIA RTX PRO 4500 Blackwell", "used": 30100, "total": 32623, "util": 88, "temp": 63}]
PC_SMI = "NVIDIA GeForce RTX 4090, 14746, 24564, 37, 52\n"
PC_OUT = STAT1 + "@@\n" + STAT2 + "@@\n" + MEMINFO + "@@\n" + PC_SMI
RAW_W = {"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": 2_000_000, "queue": [],
         "active": [{"project": "notes", "job": "voice-batch", "amount": 8700, "granted_at": 1_400_000}]}
WSL_HOP = {"id": "wsl", "label": "WSL", "host": "wsl", "user": "jeltz", "key": "~/.ssh/afos_wsl_ed25519", "pc": True}
CONF_Z8 = {"this": "z8", "machines": [{"id": "z8", "label": "Z8"}, WSL_HOP], "coordinator": "z8"}
CONF_WSL = {"this": "wsl", "machines": [{"id": "wsl", "label": "WSL"},
                                        {"id": "z8", "label": "Z8", "host": "z8", "user": "jeltz", "key": "~/.ssh/afos_z8_ed25519"}]}
FS = "#!/usr/bin/env bash\n[[ \"$1\" == list ]] && exit 0\nexit 0\n"


@pytest.fixture
def cards(monkeypatch):
    monkeypatch.setattr(infra, "GPU_MACHINES", GPUS)


# ---- the machine table ----
def test_this_machine_is_the_entry_with_machines_json_this_and_every_other_is_remote(cards):
    assert infra.local_machine("z8") == {"id": "z8", "name": "Z8", "host": "z8", "resources": ("gpu:z8-0", "gpu:z8-1")}
    assert [m["id"] for m in infra.remote_gpu_machines("z8")] == ["wsl"], "on the Z8 the PC is the other machine, never the Z8 again"
    assert infra.local_machine("wsl")["name"] == "PC" and infra.local_machine("wsl")["resources"] == ("gpu:wsl-4090",)
    assert [m["id"] for m in infra.remote_gpu_machines("wsl")] == ["z8"], "AFOS back on WSL: the Z8 is the other one again"
    # a machine the table does not list: its machines.json label, no card lease of another machine
    assert infra.local_machine("nuc", "NUC") == {"id": "nuc", "name": "NUC", "host": None, "resources": ()}
    assert [m["id"] for m in infra.remote_gpu_machines("nuc")] == ["z8", "wsl"]


def test_without_machines_json_this_machine_is_the_public_default():
    d = infra.local_machine(None)
    assert d["name"] == "this PC" and d["resources"] == (infra.DEFAULT_RESOURCE,) and infra.remote_gpu_machines(None) == ()
    assert "WSL" not in json.dumps(d)


# ---- the VRAM line ----
def test_on_the_z8_the_line_is_its_two_cards_then_the_pcs_4090(cards):
    pc = infra.remote_load("wsl", lambda a, timeout=8: PC_OUT)
    segs = infra.vram_segments([dict(c) for c in Z8_CARDS], RAW_Z8_0, {"wsl": pc}, {"gpu:z8-1": None, "gpu:wsl-4090": RAW_W},
                               machines=infra.remote_gpu_machines("z8"), here=infra.local_machine("z8"))
    print(json.dumps(segs))
    assert [(s["machine"], s["label"], s["resource"], s["up"]) for s in segs] == [
        ("Z8", "Z8 card 0", "gpu:z8-0", True), ("Z8", "Z8 card 1", "gpu:z8-1", True), ("PC", "RTX 4090", "gpu:wsl-4090", True)]
    assert segs[0]["leased"] == 21500 and segs[1]["lease_ok"] is False and segs[2]["used"] == 14746 and segs[2]["leased"] == 8700
    down = infra.vram_segments([dict(c) for c in Z8_CARDS], RAW_Z8_0, {"wsl": None}, {}, machines=infra.remote_gpu_machines("z8"),
                               here=infra.local_machine("z8"))
    assert [s["up"] for s in down] == [True, True, False], "the PC off: its part stays, greyed"
    nolocal = infra.vram_segments(None, None, {"wsl": pc}, {}, machines=infra.remote_gpu_machines("z8"), here=infra.local_machine("z8"))
    assert [(s["label"], s["up"]) for s in nolocal] == [("Z8 card 0", False), ("Z8 card 1", False), ("RTX 4090", True)]
    assert down[2] == {"machine": "PC", "label": "PC", "resource": "gpu:wsl-4090", "up": False}, "one card, unread: the machine's name"


def test_on_wsl_the_line_is_the_4090_then_the_z8_as_before(cards):
    z8 = infra.remote_load("z8", lambda a, timeout=8: Z8_OUT)
    segs = infra.vram_segments({"name": "NVIDIA GeForce RTX 4090", "used": 14746, "total": 24564, "util": 37, "temp": 52}, RAW_LEASES,
                               {"z8": z8}, {"gpu:z8-0": RAW_Z8_0}, machines=infra.remote_gpu_machines("wsl"), here=infra.local_machine("wsl"))
    assert [(s["machine"], s["label"], s["resource"]) for s in segs] == [
        ("PC", "RTX 4090", "gpu:wsl-4090"), ("Z8", "Z8 card 0", "gpu:z8-0"), ("Z8", "Z8 card 1", "gpu:z8-1")]


# ---- reading the other machine through the forced-command key ----
def test_a_machine_behind_the_afos_key_is_read_with_the_load_verb():
    seen = []

    def run(argv, timeout=8, input=None):
        seen.append((argv, input, timeout))
        return json.dumps({"ok": True, "rc": 0, "out": PC_OUT, "err": ""})
    r = infra.remote_load("wsl", run, hop=WSL_HOP)
    argv, body, timeout = seen[0]
    print(argv)
    assert argv == machines.ssh_argv(WSL_HOP, "load") and argv[-1] == "load" and argv[-2] == "jeltz@wsl", "the verb alone, no shell"
    assert "-i" in argv and argv[argv.index("-i") + 1].endswith("afos_wsl_ed25519") and body == "{}" and timeout <= 10
    assert r["cpu"] == infra.cpu_percent(STAT1, STAT2) and [g["name"] for g in r["gpus"]] == ["NVIDIA GeForce RTX 4090"]
    # nvidia-smi missing there still gives CPU and memory (its rc is not the read's verdict)
    nosmi = infra.remote_load("wsl", lambda a, timeout=8, input=None: json.dumps(
        {"ok": True, "rc": 127, "out": STAT1 + "@@\n" + STAT2 + "@@\n" + MEMINFO + "@@\n", "err": "nvidia-smi: not found"}), hop=WSL_HOP)
    assert nosmi["gpus"] == [] and nosmi["memory"] == infra.parse_meminfo(MEMINFO)
    for bad in ("", "garbage", json.dumps({"ok": False, "error": "unknown verb"}), json.dumps({"ok": True, "rc": 0, "out": 5})):
        assert infra.remote_load("wsl", lambda a, timeout=8, input=None, b=bad: b, hop=WSL_HOP) is None, bad


def test_live_load_names_this_machine_and_reads_every_card(monkeypatch):
    monkeypatch.setattr(infra, "_read", lambda p: STAT1 if "stat" in p else MEMINFO)
    monkeypatch.setattr(infra.time, "sleep", lambda s: None)
    monkeypatch.setattr(infra.os.path, "isdir", lambda p: False)
    monkeypatch.setattr(infra, "_run", lambda argv, timeout=8: "".join(
        f"{c['name']}, {c['used']}, {c['total']}, {c['util']}, {c['temp']}\n" for c in Z8_CARDS))
    d = infra.live_load("Z8")
    assert d["scope"] == "Z8" and [g["index"] for g in d["gpus"]] == [0, 1] and d["gpu"]["used"] == 21800
    assert infra.live_load()["scope"] == "this PC"


# ---- through the server ----
def _app(tmp_path, conf):
    fs = tmp_path / "fs.sh"
    fs.write_text(FS)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "fleet" / "cross-project").mkdir(parents=True)
    (tmp_path / "machines.json").write_text(json.dumps(conf))
    cfg = server.Config(fleet_root=str(tmp_path / "fleet"), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(fs), remote_session=str(fs), machines_file=str(tmp_path / "machines.json"))
    httpd = server.make_server(cfg)
    a = httpd.RequestHandlerClass.app
    a.machines.run = lambda m, v, p: (None, "", "no ssh in tests")
    a.session_record = lambda pid: None
    a.spawn = lambda f: f()
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, a, f"http://127.0.0.1:{httpd.server_address[1]}"


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def test_performance_on_the_z8_shows_the_z8_once_then_the_pc_with_its_4090(tmp_path, monkeypatch, cards):
    httpd, a, base = _app(tmp_path, CONF_Z8)
    try:
        asked = []
        monkeypatch.setattr(infra, "collect", lambda resource=None: asked.append(resource) or {
            "leases": {"used": 1}, "jobs": [], "accounts": [], "disks": [], "gpu": None, "home": {}})
        a.live_load = lambda: {"cpu": {"total": 5.0, "cores": [5.0] * 80}, "memory": {"pct": 10.0}, "scope": "Z8",
                               "gpu": dict(Z8_CARDS[0]), "gpus": [dict(c) for c in Z8_CARDS]}
        loads = []
        a.remote_load = lambda host: loads.append(host) or (infra.remote_load(host, lambda x, timeout=8: PC_OUT) if host == "wsl" else None)
        a.remote_lease_raw = lambda res: {"gpu:z8-0": RAW_Z8_0, "gpu:wsl-4090": RAW_W}.get(res)
        p = _get(base + "/api/performance")
        print(json.dumps({k: p[k] for k in ("machine", "scope", "gpus", "machines")}))
        assert p["machine"] == "Z8" and p["scope"] == "Z8" and asked == ["gpu:z8-0"]
        assert [(g["index"], g["resource"], (g["lease"] or {}).get("used")) for g in p["gpus"]] == [(0, "gpu:z8-0", 21500), (1, "gpu:z8-1", None)]
        assert [m["name"] for m in p["machines"]] == ["PC"], "the Z8 once, never again below"
        assert [(g["name"], g["resource"], g["lease"]["used"]) for g in p["machines"][0]["gpus"]] == [("NVIDIA GeForce RTX 4090", "gpu:wsl-4090", 8700)]
        assert "z8" not in loads, "no ssh from the Z8 to itself"
        a.remote_load = lambda host: None
        a._cache.clear()
        assert _get(base + "/api/performance")["machines"] == [{"name": "PC", "up": False}], "the PC off: the does-not-answer line"
        # the hop for the PC is machines.json's entry with AFOS's key; the Z8 itself has none
        assert a.load_hop("wsl") == WSL_HOP and a.load_hop("z8") is None
    finally:
        httpd.shutdown()


def test_the_glance_and_the_jobs_on_the_z8_read_its_own_cards_leases(tmp_path, monkeypatch, cards):
    httpd, a, base = _app(tmp_path, CONF_Z8)
    try:
        read = []
        monkeypatch.setattr(nightcare, "read_leases", lambda path, env=None, resource=nightcare.LEASE_RESOURCE, timeout=4:
                            read.append(resource) or {"gpu:z8-0": RAW_Z8_0, "gpu:wsl-4090": RAW_W}.get(resource))
        a.gpu_card = lambda: [dict(c) for c in Z8_CARDS]
        a.remote_load = lambda host: infra.remote_load(host, lambda x, timeout=8: PC_OUT) if host == "wsl" else None
        g = a.glance()["vram"]
        assert [(s["machine"], s["label"], s["resource"]) for s in g] == [
            ("Z8", "Z8 card 0", "gpu:z8-0"), ("Z8", "Z8 card 1", "gpu:z8-1"), ("PC", "RTX 4090", "gpu:wsl-4090")]
        assert g[0]["leased"] == 21500 and g[2]["leased"] == 8700
        assert sorted(set(read)) == ["gpu:wsl-4090", "gpu:z8-0", "gpu:z8-1"]
        tasks = [(t["project"], t["resource"]) for t in _get(base + "/api/fleet-state")["tasks"] if t["kind"] == "lease"]
        assert ("infrastructure", "gpu:z8-0") in tasks and ("notes", "gpu:wsl-4090") in tasks, tasks
    finally:
        httpd.shutdown()


def test_performance_on_wsl_shows_the_pc_then_the_z8(tmp_path, monkeypatch, cards):
    httpd, a, base = _app(tmp_path, CONF_WSL)
    try:
        monkeypatch.setattr(infra, "collect", lambda resource=None: {"leases": None, "jobs": [], "accounts": [], "disks": [], "gpu": None, "home": {}})
        a.live_load = lambda: {"cpu": None, "memory": None, "scope": "the Linux side of this PC (WSL)", "gpu": None, "gpus": []}
        a.remote_load = lambda host: infra.remote_load(host, lambda x, timeout=8: Z8_OUT) if host == "z8" else None
        a.remote_lease_raw = lambda res: RAW_Z8_0 if res == "gpu:z8-0" else None
        p = _get(base + "/api/performance")
        assert p["machine"] == "PC" and [m["name"] for m in p["machines"]] == ["Z8"]
        assert a.local_gpu()["resources"] == ("gpu:wsl-4090",) and a.load_hop("z8")["key"] == "~/.ssh/afos_z8_ed25519"
    finally:
        httpd.shutdown()
