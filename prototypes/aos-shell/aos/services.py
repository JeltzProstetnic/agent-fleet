"""Web apps the fleet built, previewable from the shell (UN-051): the machine file's "Local Service Ports" table.

Each machine file keeps that table so a new project never takes a port another one uses; the shell reads it, checks
which apps answer on loopback right now, and opens one on its stage. The shell itself is left out.
"""
import os
import re

from aos import infra

SELF = ("aos-shell",)


def parse_ports(md):
    out, inside = [], False
    for line in (md or "").splitlines():
        if line.startswith("## "):
            inside = line.strip() == "## Local Service Ports"
            continue
        m = re.match(r"^\|\s*(\d{2,5})\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|", line) if inside else None
        if m and not any(s in m.group(3) for s in SELF):
            out.append((int(m.group(1)), m.group(2), re.sub(r"\s*\(.*?\)", "", m.group(3).split(" — ")[0]).replace("`", "").strip()))
    return out


def machine_file(home=os.path.expanduser("~")):
    """The machine file this PC's CLAUDE.local.md imports (`@~/.claude/machines/<name>.md`)."""
    try:
        with open(os.path.join(home, "CLAUDE.local.md"), encoding="utf-8") as fh:
            m = re.search(r"@~/(\S+\.md)", fh.read())
    except OSError:
        return None
    path = os.path.join(home, m.group(1)) if m else None
    return path if path and os.path.isfile(path) else None


def fleet_apps(md, probe=infra.probe_hosts):
    ports = parse_ports(md)
    hits = probe([(svc, "127.0.0.1", port) for port, _, svc in ports], timeout=1.0)
    return [{"id": f"svc:{port}", "name": svc, "project": proj, "port": port, "url": f"http://127.0.0.1:{port}/", "up": h["up"]}
            for (port, proj, svc), h in zip(ports, hits)]
