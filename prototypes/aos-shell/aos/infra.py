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


def _run(argv, timeout=8, input=None):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, input=input).stdout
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
    included), the tick what the fleet's jobs hold under the card's AFD lease; None hides it (no card)."""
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


def gpu_cards(run=None):
    """Every card nvidia-smi lists, each with its index ([] without a card): this machine's cards (CFG-1712)."""
    return parse_gpus((run or _run)(GPU_QUERY, timeout=4))


# CFG-1314 (UN-127), CFG-1712: the machines with cards, keyed by their machines.json id — each its name, its ssh host and its
# AFD leases, one resource per card in nvidia-smi's index order (CFG-1293). The one AFOS runs on (machines.json "this") is THIS
# machine, read here; every other one is read in ONE ssh call: /proc/stat twice (CPU per core), meminfo, nvidia-smi. The owner
# 2026-12-23 after the move to the Z8: "the performance dropdown shows "this pc" 80 cpu cores and then below again the z8. the
# 4090 is no longer reported on" — this machine was hard-coded as WSL and the remote list as the Z8.
GPU_MACHINES = ()   # [{"id": machines.json id, "name", "host", "resources": (AFD resource per card)}]: the overlay's "gpu_machines"
DEFAULT_RESOURCE = "gpu:wsl-4090"   # this machine's card lease in single-machine mode (no machines.json "this"), as before
DEFAULT_NAME = "this PC"


def gpu_machines():
    return tuple(_host("gpu_machines", GPU_MACHINES))


def local_machine(this=None, label=None):
    """The machine AFOS runs on: the entry whose id is machines.json's "this"; one the table does not list keeps its label and
    no lease (never another machine's); without "this" (single-machine mode) the public default."""
    for m in gpu_machines():
        if this and m.get("id") == this:
            return dict(m, resources=tuple(m.get("resources") or ()))
    if this:
        return {"id": this, "name": label or this, "host": None, "resources": ()}
    return {"id": None, "name": DEFAULT_NAME, "host": None, "resources": (DEFAULT_RESOURCE,)}


def remote_gpu_machines(this=None):
    """Every machine with cards but the one AFOS runs on."""
    return tuple(m for m in gpu_machines() if not this or m.get("id") != this)


def hop_of(m, cfg):
    """machines.json's entry for a machine with cards that is reached through AFOS's forced-command key (it names a key), else
    None — that key runs no shell, only afos-remote.sh's verbs."""
    return next((x for x in (cfg or {}).get("machines", []) if m.get("id") and x["id"] == m["id"] and x.get("key")
                 and x["id"] != cfg.get("this")), None)


_REMOTE_READ = ("cat /proc/stat; echo @@; sleep 0.25; cat /proc/stat; echo @@; cat /proc/meminfo; echo @@; "
                + " ".join(GPU_QUERY))


def _hop_read(hop, run):
    """The same read through afos-remote.sh's `load` verb (CFG-1712): its JSON answer's "out", None when refused or unread."""
    from . import machines
    try:
        d = json.loads((run or _run)(machines.ssh_argv(hop, "load"), timeout=10, input="{}") or "")
    except ValueError:
        return None
    out = d.get("out") if isinstance(d, dict) and d.get("ok") is True else None
    return out if isinstance(out, str) else None


def remote_load(host, run=None, hop=None):
    """{"cpu", "memory", "gpus"} of a fleet machine over ssh (BatchMode; the fleet key, or with hop — its machines.json entry —
    AFOS's own key and the `load` verb), None when it does not answer."""
    if hop:
        out = _hop_read(hop, run)
    else:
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


def _machine_parts(m, cards, raw_of):
    """One machine's VRAM parts: one per card or lease, whichever is more — a machine with one card names the card ("RTX 4090",
    its own name while unread), one with more numbers them ("Z8 card 0")."""
    res, n, out = tuple(m.get("resources") or ()), max(len(cards), len(m.get("resources") or ())), []
    for i in range(n):
        r, card = res[i] if i < len(res) else None, cards[i] if i < len(cards) else None
        label = (_short(card.get("name")) if card else m["name"]) if n == 1 else f"{m['name']} card {i}"
        base = {"machine": m["name"], "label": label, "resource": r}
        v = vram_view(card, raw_of(r)) if card else None
        out.append(dict(v, **base, up=True) if v else dict(base, up=False))
    return out


def vram_segments(local_gpu, local_leases, loads, remote_leases, machines=None, here=None):
    """The VRAM line's parts (the DEV 2026-12-05: "3 parts, 1st is the 4090, second and third the z8"): this machine's cards
    (here: local_machine(); local_gpu one card or the list; local_leases the first card's AFD answer), then every remote card in
    index order (loads: {host: remote_load()}; remote_leases: {resource: AFD's answer} for every other card), each a vram_view
    with its machine, label and lease resource; a card that cannot be read stays as a greyed part ({"up": False}) so the line
    keeps its shape. None when no card answers anywhere."""
    here, raws = here or local_machine(), remote_leases or {}
    cards = local_gpu if isinstance(local_gpu, list) else [local_gpu] if local_gpu else []
    first = here["resources"][0] if here["resources"] else None
    segs = _machine_parts(here, cards, lambda r: local_leases if r == first and r not in raws else raws.get(r))
    for m in remote_gpu_machines() if machines is None else machines:
        segs += _machine_parts(m, ((loads or {}).get(m["host"]) or {}).get("gpus") or [], raws.get)
    return segs if any(s["up"] for s in segs) else None


def card_leases(gpus, resources, lease_raw):
    """Each card (index order) with its AFD resource and that lease; a card past the named resources has neither."""
    res = tuple(resources or ())
    return [dict(g, resource=res[g["index"]] if g["index"] < len(res) else None,
                 lease=lease_summary(lease_raw(res[g["index"]])) if g["index"] < len(res) else None) for g in gpus or []]


def remote_machines(loads, lease_raw, machines=None, pending=()):
    """Performance's other machines (CFG-1314): each one's CPU, memory and cards, every card with its lease; {"name",
    "up": False} when it does not answer, plus "pending": True while its first read is still under way (pending: hosts)."""
    out = []
    for m in remote_gpu_machines() if machines is None else machines:
        d = loads.get(m["host"])
        if not d:
            out.append(dict({"name": m["name"], "up": False}, **({"pending": True} if m["host"] in pending else {})))
            continue
        out.append({"name": m["name"], "up": True, "cpu": d.get("cpu"), "memory": d.get("memory"),
                    "gpus": card_leases(d.get("gpus"), m["resources"], lease_raw)})
    return out


def _lease_path(resource):
    return "/api/resources/" + urllib.parse.quote(resource, safe="")


def collect(resource=DEFAULT_RESOURCE):
    """The slow half of Performance; leases: this machine's first card's lease (resource; None = it has none)."""
    status = None
    try:
        with open(os.path.expanduser("~/.local/state/cswap-fleet/status.json"), encoding="utf-8") as fh:
            status = json.load(fh)
    except (OSError, ValueError):
        pass
    return {
        "gpu": parse_gpu(_run(GPU_QUERY)),
        "leases": lease_summary(_afd_get(_lease_path(resource))) if resource else None,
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


def live_load(name=None):
    """The fast half of Performance, read on every refresh: CPU per core, memory, every card ("gpu" the first, as before);
    scope names this machine (name: its local_machine name, CFG-1712)."""
    s1 = _read("/proc/stat")
    time.sleep(0.25)
    gpus = gpu_cards()
    return {"cpu": cpu_percent(s1, _read("/proc/stat")), "memory": parse_meminfo(_read("/proc/meminfo")),
            "gpu": {k: v for k, v in gpus[0].items() if k != "index"} if gpus else None, "gpus": gpus,
            "scope": "the Linux side of this PC (WSL)" if os.path.isdir("/mnt/c/Windows") else (name or DEFAULT_NAME)}


def probes_allowed(permissions):
    """Q-1327-16: the machines in ~/.ssh/config are probed only after the user allowed it (state/permissions.json
    "probes": "granted" — the first run's "what may I read", CFG-1327 S2 — or S1's "allowed"), or where the installation's
    overlay says they may ("host": {"probes": true})."""
    return bool(_host("probes", False)) or (isinstance(permissions, dict) and permissions.get("probes") in ("granted", "allowed"))


def infrastructure(probe=True, resource=None):
    """The machines (~/.ssh/config's hosts and the overlay's extra ones) probed, and AFD (asked for resource, this machine's
    first card lease, else the default); probe=False: no host is probed."""
    hosts = (parse_ssh_config(_read(os.path.expanduser("~/.ssh/config"))) + list(_host("extra_hosts", EXTRA_HOSTS))) if probe else []
    t = time.time()
    afd = _afd_get(_lease_path(resource or DEFAULT_RESOURCE)) is not None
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
