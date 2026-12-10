"""Devices, GPU leases, jobs, accounts and storage for the top-bar dropdown (UN-053). Read-only probes.

Lease and session ids, pids and secrets never leave this module; the browser sees who holds what and for how long.
"""
import concurrent.futures
import json
import os
import socket
import subprocess
import time
import urllib.parse
import urllib.request

from aos import outbound, overlay

DISK_LABELS = {"/": "System"}


def _host(key, default):
    """One of this machine's facts from the installation's overlay ("host": disk labels, AFD's address, the machines with
    cards, extra hosts and devices, the often-off ones), else the public default."""
    h = overlay.get("host", {})
    v = h.get(key) if isinstance(h, dict) else None
    return default if v is None else v


def disk_labels():
    return dict(_host("disk_labels", DISK_LABELS))


def parse_gpu(csv):
    line = (csv or "").strip().splitlines()[:1]
    if not line:
        return None
    p = [x.strip() for x in line[0].split(",")]
    num = lambda x: int(round(float(x)))   # noqa: E731 — the Z8's driver prints "33.62" °C (2026-12-05), the 4090's "52"
    try:
        return {"name": p[0], "used": num(p[1]), "total": num(p[2]), "util": num(p[3]), "temp": num(p[4])}
    except (IndexError, ValueError):
        return None


def lease_summary(raw):
    if not isinstance(raw, dict):
        return None
    now = raw.get("server_now") or time.time() * 1000
    return {
        "capacity": raw.get("capacity"), "used": raw.get("used"), "free": raw.get("free"), "unit": raw.get("unit", "MiB"),
        "active": [{"project": a.get("project"), "job": a.get("job"), "amount": a.get("amount"),
                    "minutes": round((now - (a.get("granted_at") or now)) / 60000)} for a in raw.get("active") or []],
        "queue": [{"project": q.get("project"), "job": q.get("job"), "amount": q.get("amount"),
                   "position": q.get("position")} for q in raw.get("queue") or []],
    }


def parse_df(out, labels=None):
    labels = disk_labels() if labels is None else labels
    rows = []
    for line in (out or "").splitlines()[1:]:
        p = line.split()
        if len(p) < 5 or p[0] not in labels:
            continue
        try:
            rows.append({"label": labels[p[0]], "mount": p[0], "size": int(p[1].rstrip("G")),
                         "free": int(p[3].rstrip("G")), "pct": int(p[4].rstrip("%"))})
        except ValueError:
            continue
    return rows


def parse_tmux(out, now=None):
    now = now or time.time()
    jobs = []
    for line in (out or "").splitlines():
        name, _, created = line.strip().partition(" ")
        if name and created.isdigit():
            jobs.append({"name": name, "hours": round((now - int(created)) / 3600, 1)})
    return jobs


def parse_accounts(status):
    out = []
    for a in (status or {}).get("accounts", []):
        sd = (a.get("usage") or {}).get("sevenDay") or {}
        out.append({"alias": a.get("alias") or str(a.get("number")), "active": bool(a.get("active")),
                    "pct": sd.get("pct"), "resets_in": sd.get("countdown", "")})
    return out


def _run(argv, timeout=8):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def _afd_env():
    env = {}
    try:
        with open(os.path.expanduser("~/.afd-env"), encoding="utf-8") as fh:
            for line in fh:
                k, _, v = line.strip().partition("=")
                env[k] = v
    except OSError:
        return None
    return env


def _afd_url(env=None):
    env = env if env is not None else (_afd_env() or {})
    # "" without one anywhere: _afd_get's request then fails as a ValueError and reads as "AFD does not answer"
    return os.environ.get("AFD_URL") or env.get("AFD_URL") or _host("afd_url", "")


def _afd_get(path):
    env = _afd_env()
    if env is None:
        return None
    req = urllib.request.Request(_afd_url(env) + path,   # CFG-1343: AFD is on the Internet, so AFOS's UA + Accept
                                 headers=outbound.headers({"Authorization": "Bearer " + (env.get("AFD_TOKEN") or "")}))
    try:
        with urllib.request.urlopen(req, timeout=4) as r:
            return json.loads(r.read())
    except (OSError, ValueError):
        return None


GPU_QUERY = ["nvidia-smi", "--query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu", "--format=csv,noheader,nounits"]


def gpu_card(run=None):
    """The card as nvidia-smi sees it (~0.2 s): None without an NVIDIA card or when nvidia-smi fails."""
    return parse_gpu((run or _run)(GPU_QUERY, timeout=4))


def vram_view(gpu, leases):
    """The VRAM bar under Performance (CFG-1284, Q-VRAM-BAR): the fill is the whole card's memory in use (Windows apps
    included), the tick what the fleet's jobs hold under the AFD lease gpu:wsl-4090; None hides it (no card)."""
    if not gpu or not gpu.get("total"):
        return None
    s, total = lease_summary(leases), gpu["total"]
    leased = None
    if s:
        leased = s["used"] if isinstance(s.get("used"), (int, float)) else sum(a.get("amount") or 0 for a in s["active"])
    return {"name": gpu.get("name"), "used": gpu["used"], "total": total, "pct": round(100.0 * gpu["used"] / total, 1),
            "util": gpu.get("util"), "temp": gpu.get("temp"), "leased": leased, "lease_ok": s is not None,
            "lease_pct": round(100.0 * leased / total, 1) if leased is not None else None,
            "holders": [{"project": a["project"], "job": a["job"], "amount": a["amount"]} for a in (s or {}).get("active", [])],
            "queued": [{"project": q["project"], "job": q["job"], "amount": q["amount"]} for q in (s or {}).get("queue", [])]}


def parse_gpus(csv):
    """Every card nvidia-smi listed, in its order, each with its index; [] when none parses."""
    out = []
    for line in (csv or "").strip().splitlines():
        g = parse_gpu(line)
        if g:
            out.append(dict(g, index=len(out)))
    return out


# CFG-1314 (UN-127): the other machine with cards — the Z8 — read in ONE ssh call: /proc/stat twice (CPU per core), meminfo,
# nvidia-smi for both cards. Its AFD leases are one resource per card (CFG-1293), in nvidia-smi's index order.
REMOTE_GPU_MACHINES = ()   # [{"name", "host", "resources": (AFD resource per card, in index order)}]: the overlay's


def remote_gpu_machines():
    return tuple(_host("remote_gpu_machines", REMOTE_GPU_MACHINES))


LOCAL_RESOURCE = "gpu:wsl-4090"
_REMOTE_READ = ("cat /proc/stat; echo @@; sleep 0.25; cat /proc/stat; echo @@; cat /proc/meminfo; echo @@; "
                + " ".join(GPU_QUERY))


def remote_load(host, run=None):
    """{"cpu", "memory", "gpus"} of a fleet machine over ssh (BatchMode, the fleet key), None when it does not answer."""
    out = (run or _run)(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", host, _REMOTE_READ], timeout=6)
    parts = (out or "").split("@@\n")
    if len(parts) != 4:
        return None
    cpu, memory, gpus = cpu_percent(parts[0], parts[1]), parse_meminfo(parts[2]), parse_gpus(parts[3])
    if not (cpu or memory or gpus):
        return None
    return {"cpu": cpu, "memory": memory, "gpus": gpus}


def _short(name):
    return (name or "").replace("NVIDIA GeForce ", "").replace("NVIDIA ", "") or "GPU"


def vram_segments(local_gpu, local_leases, loads, remote_leases, machines=None):
    """The VRAM line's parts (the DEV 2026-12-05: "3 parts, 1st is the 4090, second and third the z8"): this PC's card, then
    every remote card in index order (loads: {host: remote_load()}), each a vram_view with its machine, label and lease
    resource; a card that cannot be read stays as a greyed part ({"up": False}) so the line keeps its shape. None when no
    card answers anywhere."""
    lv = vram_view(local_gpu, local_leases)
    base = {"machine": "WSL", "label": _short(local_gpu.get("name")) if local_gpu else "RTX 4090", "resource": LOCAL_RESOURCE}
    segs = [dict(lv, **base, up=True) if lv else dict(base, up=False)]
    for m in remote_gpu_machines() if machines is None else machines:
        cards = ((loads or {}).get(m["host"]) or {}).get("gpus") or []
        for i, res in enumerate(m["resources"]):
            base = {"machine": m["name"], "label": f"{m['name']} card {i}", "resource": res}
            v = vram_view(cards[i], (remote_leases or {}).get(res)) if i < len(cards) else None
            segs.append(dict(v, **base, up=True) if v else dict(base, up=False))
    return segs if any(s["up"] for s in segs) else None


def remote_machines(loads, lease_raw, machines=None, pending=()):
    """Performance's other machines (CFG-1314): each one's CPU, memory and cards, every card with its lease; {"name",
    "up": False} when it does not answer, plus "pending": True while its first read is still under way (pending: hosts)."""
    out = []
    for m in remote_gpu_machines() if machines is None else machines:
        d = loads.get(m["host"])
        if not d:
            out.append(dict({"name": m["name"], "up": False}, **({"pending": True} if m["host"] in pending else {})))
            continue
        gpus = [dict(g, resource=m["resources"][g["index"]] if g["index"] < len(m["resources"]) else None,
                     lease=lease_summary(lease_raw(m["resources"][g["index"]])) if g["index"] < len(m["resources"]) else None)
                for g in d.get("gpus") or []]
        out.append({"name": m["name"], "up": True, "cpu": d.get("cpu"), "memory": d.get("memory"), "gpus": gpus})
    return out


def collect():
    status = None
    try:
        with open(os.path.expanduser("~/.local/state/cswap-fleet/status.json"), encoding="utf-8") as fh:
            status = json.load(fh)
    except (OSError, ValueError):
        pass
    return {
        "gpu": parse_gpu(_run(GPU_QUERY)),
        "leases": lease_summary(_afd_get("/api/resources/gpu%3Awsl-4090")),
        "jobs": parse_tmux(_run(["tmux", "ls", "-F", "#{session_name} #{session_created}"])),
        "accounts": parse_accounts(status),
        "disks": parse_df(_run(["df", "-BG", "--output=target,size,used,avail,pcent", *disk_labels()])),
        "home": {"connected": False, "note": "Home Assistant plugs in here (infrastructure project)."},
    }


# ---- UN-067: Home, Performance, Infrastructure (three panels at the top centre) ----
EXTRA_HOSTS = []    # (label, host, port) probed beside ~/.ssh/config's hosts: the overlay's "extra_hosts"
HOME_DEVICES = []   # (label, host, port) under House: the overlay's "home_devices"
CODE_HOSTS = ("github", "gitlab", "bitbucket")


def _cpu_rows(stat):
    rows = []
    for line in (stat or "").splitlines():
        if line.startswith("cpu"):
            f = [int(x) for x in line.split()[1:9]]
            rows.append((sum(f), f[3] + f[4]))
    return rows


def cpu_percent(stat1, stat2):
    a, b = _cpu_rows(stat1), _cpu_rows(stat2)
    if not a or len(a) != len(b):
        return None
    pct = [round(100.0 * (1 - (b[i][1] - a[i][1]) / ((b[i][0] - a[i][0]) or 1)), 1) for i in range(len(a))]
    return {"total": pct[0], "cores": pct[1:]}


def parse_meminfo(text):
    kv = {}
    for line in (text or "").splitlines():
        k, _, v = line.partition(":")
        if v.strip().endswith("kB"):
            kv[k] = int(v.split()[0])
    if "MemTotal" not in kv or "MemAvailable" not in kv:
        return None
    gb = lambda kb: round(kb / 1024 / 1024, 1)   # noqa: E731
    used = kv["MemTotal"] - kv["MemAvailable"]
    return {"total_gb": gb(kv["MemTotal"]), "used_gb": gb(used), "pct": round(100.0 * used / kv["MemTotal"], 1),
            "swap_used_gb": gb(kv.get("SwapTotal", 0) - kv.get("SwapFree", 0))}


def parse_ssh_config(text):
    out, cur = [], None
    for line in (text or "").splitlines():
        p = line.split()
        if not p or p[0].startswith("#"):
            continue
        key = p[0].lower()
        if key == "host":
            cur = None
            alias = p[1] if len(p) > 1 else ""
            if alias and not any(c in alias for c in "*?!"):
                cur = [alias, alias, 22]
                out.append(cur)
        elif cur and key == "hostname" and len(p) > 1:
            cur[1] = p[1]
        elif cur and key == "port" and len(p) > 1 and p[1].isdigit():
            cur[2] = int(p[1])
    return [tuple(h) for h in out if not any(c in h[1].lower() for c in CODE_HOSTS)]


def probe_hosts(hosts, connector=socket.create_connection, timeout=2.0):
    def one(h):
        name, host, port = h
        t = time.time()
        try:
            connector((host, port), timeout).close()
            return {"name": name, "host": host, "port": port, "up": True, "ms": int(1000 * (time.time() - t))}
        except OSError:
            return {"name": name, "host": host, "port": port, "up": False, "ms": None}
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
        return list(ex.map(one, hosts))


def _read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except OSError:
        return ""


def live_load():
    """The fast half of Performance, read on every refresh: CPU per core, memory, the GPU card."""
    s1 = _read("/proc/stat")
    time.sleep(0.25)
    return {"cpu": cpu_percent(s1, _read("/proc/stat")), "memory": parse_meminfo(_read("/proc/meminfo")),
            "gpu": gpu_card(), "scope": "the Linux side of this PC (WSL)" if os.path.isdir("/mnt/c/Windows") else "this PC"}


def probes_allowed(permissions):
    """Q-1327-16: the machines in ~/.ssh/config are probed only after the user allowed it (state/permissions.json
    "probes": "granted" — the first run's "what may I read", CFG-1327 S2 — or S1's "allowed"), or where the installation's
    overlay says they may ("host": {"probes": true})."""
    return bool(_host("probes", False)) or (isinstance(permissions, dict) and permissions.get("probes") in ("granted", "allowed"))


def infrastructure(probe=True):
    """The machines (~/.ssh/config's hosts and the overlay's extra ones) probed, and AFD; probe=False: no host is probed."""
    hosts = (parse_ssh_config(_read(os.path.expanduser("~/.ssh/config"))) + list(_host("extra_hosts", EXTRA_HOSTS))) if probe else []
    t = time.time()
    afd = _afd_get("/api/resources/gpu%3Awsl-4090") is not None
    afd_at = {"host": urllib.parse.urlparse(_afd_url()).hostname or "", "ms": int(1000 * (time.time() - t)) if afd else None}
    return {"hosts": probe_hosts(hosts, timeout=3.0), "afd": afd, "afd_at": afd_at}


# the microdots under Infrastructure (CFG-1285, Q-INFRA-DOTS): green reachable; red an always-on machine down; grey an
# often-off device off. The overlay names the often-off ones ("often_off"); any other machine counts as always-on.
OFTEN_OFF = ()


def dot_state(name, up):
    return "up" if up else "off" if (name or "").split()[0].lower() in tuple(_host("often_off", OFTEN_OFF)) else "down"


def infra_dots(data):
    """One dot per probed machine, in the panel's order, then AFD (always-on); None until the first probe answered."""
    if not data:
        return None
    dots = [{"name": h["name"], "host": h["host"], "port": h["port"], "up": bool(h["up"]), "ms": h["ms"],
             "state": dot_state(h["name"], h["up"])} for h in data.get("hosts") or []]
    at = data.get("afd_at") or {}
    up = bool(data.get("afd"))
    return dots + [{"name": "AFD", "host": at.get("host") or "", "port": None, "up": up, "ms": at.get("ms") if up else None,
                    "state": "up" if up else "down"}]


def home():
    return {"automation": {"connected": False, "note": "Home Assistant plugs in here (infrastructure project)."},
            "devices": probe_hosts(list(_host("home_devices", HOME_DEVICES)), timeout=3.0)}
