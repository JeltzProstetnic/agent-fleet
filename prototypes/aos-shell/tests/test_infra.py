import json

from aos import infra


def test_gpu_from_nvidia_smi():
    g = infra.parse_gpu("NVIDIA GeForce RTX 4090, 4255, 24564, 100, 61\n")
    assert g == {"name": "NVIDIA GeForce RTX 4090", "used": 4255, "total": 24564, "util": 100, "temp": 61}
    assert infra.parse_gpu("") is None


def test_leases_keep_who_and_how_much_never_ids_or_secrets():
    raw = {"id": "gpu:wsl-4090", "capacity": 18420, "used": 12000, "free": 6420, "unit": "MiB", "server_now": 2_000_000,
           "active": [{"id": "0a20", "project": "lab", "job": "bash", "amount": 12000, "granted_at": 1_000_000,
                       "session_id": "3c3a", "pid": 1, "secret": "x"}],
           "queue": [{"id": "q1", "project": "notes", "job": "tts", "amount": 8700, "position": 1, "secret": "y"}]}
    s = infra.lease_summary(raw)
    assert s["capacity"] == 18420 and s["used"] == 12000 and s["free"] == 6420
    assert s["active"] == [{"project": "lab", "job": "bash", "amount": 12000, "minutes": 17}]
    assert s["queue"] == [{"project": "notes", "job": "tts", "amount": 8700, "position": 1}]
    assert "secret" not in json.dumps(s) and "0a20" not in json.dumps(s) and "3c3a" not in json.dumps(s)
    assert infra.lease_summary(None) is None


def test_disks_from_df():
    out = ("Mounted on 1G-blocks Used Avail Use%\n/ 1007G 412G 544G 44%\n/mnt/nas 3600G 3200G 381G 90%\n"
           "/mnt/wsl/data8tb 7300G 5400G 1800G 75%\n")
    d = infra.parse_df(out, labels={"/": "WSL", "/mnt/nas": "NAS", "/mnt/wsl/data8tb": "ext8tb"})
    assert d == [{"label": "WSL", "mount": "/", "size": 1007, "free": 544, "pct": 44},
                 {"label": "NAS", "mount": "/mnt/nas", "size": 3600, "free": 381, "pct": 90},
                 {"label": "ext8tb", "mount": "/mnt/wsl/data8tb", "size": 7300, "free": 1800, "pct": 75}]


def test_the_public_core_labels_the_root_disk_only():
    # CFG-1327 S1: an installation names its own disks through its overlay ("host": "disk_labels"); without one, the root
    assert infra.disk_labels() == {"/": "System"}
    d = infra.parse_df("Mounted on 1G-blocks Used Avail Use%\n/ 1007G 412G 544G 44%\n/mnt/nas 3600G 3200G 381G 90%\n")
    assert d == [{"label": "System", "mount": "/", "size": 1007, "free": 544, "pct": 44}], "a mount no label names is left out"


def test_jobs_from_tmux():
    j = infra.parse_tmux("lab-night 1796250000\naos-shell 1796280000\n", now=1796286000)
    assert j == [{"name": "lab-night", "hours": 10.0}, {"name": "aos-shell", "hours": 1.7}]


def test_accounts_from_cswap_status():
    st = {"accounts": [{"alias": "ultra", "active": True, "usage": {"sevenDay": {"pct": 52.0, "countdown": "5d 13h"}}},
                       {"alias": "max", "active": False, "usage": {"sevenDay": {"pct": 97.0, "countdown": "8h"}}},
                       {"alias": "broken", "usage": {}}]}
    assert infra.parse_accounts(st) == [
        {"alias": "ultra", "active": True, "pct": 52.0, "resets_in": "5d 13h"},
        {"alias": "max", "active": False, "pct": 97.0, "resets_in": "8h"},
        {"alias": "broken", "active": False, "pct": None, "resets_in": ""}]


STAT1 = "cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 50 0 50 400 0 0 0 0 0 0\ncpu1 50 0 50 400 0 0 0 0 0 0\nintr 1\n"
STAT2 = "cpu  200 0 200 1000 0 0 0 0 0 0\ncpu0 150 0 100 450 0 0 0 0 0 0\ncpu1 50 0 100 550 0 0 0 0 0 0\nintr 2\n"


def test_cpu_load_per_core_from_two_proc_stat_samples():
    c = infra.cpu_percent(STAT1, STAT2)
    assert c["total"] == 50.0 and c["cores"] == [75.0, 25.0]
    assert infra.cpu_percent("", STAT2) is None


def test_memory_from_meminfo():
    m = infra.parse_meminfo("MemTotal:       16000000 kB\nMemFree:  1000 kB\nMemAvailable:    4000000 kB\nSwapTotal: 8000000 kB\nSwapFree: 6000000 kB\n")
    assert m == {"total_gb": 15.3, "used_gb": 11.4, "pct": 75.0, "swap_used_gb": 1.9}
    assert infra.parse_meminfo("") is None


SSH = """Host vps
    HostName 203.0.113.7
    User root
Host nuc
    HostName 10.0.0.199
Host hostinger
    HostName 198.51.100.4
    Port 65002
Host github.com
    HostName github.com
Host *
    ServerAliveInterval 30
Host nas
    HostName MYCLOUDEX2ULTRA
"""


def test_servers_come_from_the_ssh_config_minus_wildcards_and_code_hosts():
    assert infra.parse_ssh_config(SSH) == [("vps", "203.0.113.7", 22), ("nuc", "10.0.0.199", 22),
                                           ("hostinger", "198.51.100.4", 65002), ("nas", "MYCLOUDEX2ULTRA", 22)]


def test_the_ssh_hosts_are_probed_only_after_the_user_allowed_it():
    # Q-1327-16: the machines in ~/.ssh/config are probed only once the user said yes (state/permissions.json, asked at
    # onboarding) — or where the installation's overlay allows it ("host": {"probes": true})
    assert infra.probes_allowed({}) is False and infra.probes_allowed(None) is False
    assert infra.probes_allowed({"probes": "denied"}) is False and infra.probes_allowed({"probes": True}) is False
    assert infra.probes_allowed({"probes": "allowed"}) is True


def test_the_public_core_knows_no_afd_address_no_extra_machine_and_no_house_device(monkeypatch):
    # CFG-1327 S1: AFD's address, the machines with cards, extra hosts and House's devices are an installation's own
    monkeypatch.delenv("AFD_URL", raising=False)
    assert infra._afd_url({}) == "" and infra._afd_url({"AFD_URL": "https://afd.example.org"}) == "https://afd.example.org"
    assert infra.remote_gpu_machines() == () and infra.dot_state("deck", False) == "down", "no often-off list: down is red"
    probed = []
    monkeypatch.setattr(infra, "probe_hosts", lambda hosts, timeout=2.0: probed.append(list(hosts)) or [])
    assert infra.home()["devices"] == [] and probed == [[]], "House: nothing to probe"


def test_reachability_is_a_port_check_never_a_login():
    seen = []

    def conn(addr, timeout):
        seen.append((addr, timeout))
        if addr[0] == "down":
            raise OSError("refused")
        return type("S", (), {"close": lambda self: None})()
    hosts = [("up1", "up", 22), ("dn", "down", 22)]
    r = infra.probe_hosts(hosts, connector=conn, timeout=1.5)
    assert [(h["name"], h["up"]) for h in r] == [("up1", True), ("dn", False)]
    assert isinstance(r[0]["ms"], int) and r[1]["ms"] is None and seen[0] == (("up", 22), 1.5)
