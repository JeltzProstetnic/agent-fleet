#!/usr/bin/env python3
"""fleet-session-peers.py — fleet-session.sh's reach to the sessions of the fleet's OTHER machines (CFG-1731).

`fleet-session.sh send <project>` on one machine said "no live session" while the project's session ran on the other one,
and the caller filed the line to the inbox. This helper finds the machine where it runs and carries the verb there over the
path AFOS already uses: `ssh -i <the pair's key> <host> <verb>` with ONE JSON object on stdin, answered by that machine's
setup/scripts/afos-remote.sh (the key's forced command) with {"ok": true, "rc", "out", "err"} — the remote fleet-session.sh's
exit code, stdout and stderr — or {"ok": false, "error"} when its dispatcher refused. The typing gate runs THERE and logs the
user's words there, exactly as for AFOS. The machines and their keys: ~/.config/afos/machines.json (aos/machines.py's shape:
{"this": id, "machines": [{"id", "label", "host", "user"?, "key"?}, …]}); no file, or no other machine = nothing to reach.

  list                              every other machine's `list` (in parallel): "on <label>: <its line>" per session;
                                    "on <label>: not reachable (<why>)" for a machine that did not answer. Exit 0.
  route <verb> <project> [k=v …]    the ONE other machine whose `list` names <project> (case-insensitive), then <verb> there with
                                    {"project": <project>, k: v, …} (wait=<seconds> as a number): stdout line 1 = that machine's label, then its stdout;
                                    its stderr; exit = its exit code (4 when the hop failed or was refused). Exit 1, nothing on
                                    stdout, "<label> did not answer" lines on stderr, when no machine runs it; exit 2 when several do.
Env: FLEET_SESSION_MACHINES (the config), FLEET_SESSION_SSH (the ssh binary — tests give a fake), FLEET_SESSION_HOP_TIMEOUT (20 s,
plus a read's wait). Tests: setup/tests/test-fleet-session-peers-lib.sh
"""
import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

LINE = re.compile(r"^([^:\s]+): (\w+), pid (\d+)")   # a fleet-session.sh list line


def machines():
    path = os.path.expanduser(os.environ.get("FLEET_SESSION_MACHINES") or "~/.config/afos/machines.json")
    try:
        with open(path, encoding="utf-8") as fh:
            c = json.load(fh)
        this, ms = c["this"], c["machines"]
    except (OSError, ValueError, KeyError, TypeError):
        return []
    out = []
    for m in ms if isinstance(ms, list) else []:
        if isinstance(m, dict) and m.get("id") != this and isinstance(m.get("host"), str) and m["host"]:
            out.append({"id": str(m.get("id")), "label": str(m.get("label") or m.get("id")), "host": m["host"],
                        "user": m.get("user") if isinstance(m.get("user"), str) else "",
                        "key": m.get("key") if isinstance(m.get("key"), str) else ""})
    return out


def hop(m, verb, payload, extra=0):
    """(rc, out, err) of the verb over there; rc None + the reason in err when the machine did not answer or refused."""
    argv = [os.environ.get("FLEET_SESSION_SSH") or "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "IdentitiesOnly=yes"]
    if m["key"]:
        argv += ["-i", os.path.expanduser(m["key"])]
    argv += [f"{m['user']}@{m['host']}" if m["user"] else m["host"], verb]
    timeout = int(os.environ.get("FLEET_SESSION_HOP_TIMEOUT") or 20) + extra
    try:
        r = subprocess.run(argv, input=json.dumps(payload), capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None, "", f"{m['label']} did not answer within {timeout} s"
    except OSError as e:
        return None, "", f"ssh could not run ({e})"
    try:
        a = json.loads(r.stdout)
    except ValueError:
        why = (r.stderr.strip().splitlines() or [f"ssh exit {r.returncode}"])[-1]
        return None, "", f"{m['label']} did not answer ({why[:160]})"
    if not isinstance(a, dict) or a.get("ok") is not True:
        return None, "", f"{m['label']} refused: {(a or {}).get('error', 'no reason') if isinstance(a, dict) else 'not an answer'}"
    return int(a.get("rc", 4)), str(a.get("out", "")), str(a.get("err", ""))


def lists(ms):
    with ThreadPoolExecutor(max_workers=max(1, len(ms))) as ex:
        return list(zip(ms, ex.map(lambda m: hop(m, "list", {}), ms)))


def do_list():
    for m, (rc, out, err) in lists(machines()):
        if rc is None or rc != 0:
            print(f"on {m['label']}: not reachable ({err.strip().splitlines()[-1] if err.strip() else f'exit {rc}'})")
            continue
        for line in out.splitlines():
            if LINE.match(line.strip()):
                print(f"on {m['label']}: {line.strip()}")
    return 0


def do_route(verb, project, args):
    hits, notes = [], []
    for m, (rc, out, err) in lists(machines()):
        if rc is None:
            notes.append(err)
            continue
        if any((x := LINE.match(l.strip())) and x.group(1).lower() == project.lower() for l in out.splitlines()):
            hits.append(m)
    if not hits:
        for n in notes:
            print(n, file=sys.stderr)
        return 1
    if len(hits) > 1:
        print(f"'{project}' runs on {' and '.join(m['label'] for m in hits)} — nothing done", file=sys.stderr)
        return 2
    m = hits[0]
    rc, out, err = hop(m, verb, {"project": project, **args}, extra=int(args.get("wait", 0) or 0))
    if rc is None:
        print(err, file=sys.stderr)
        return 4
    print(m["label"])
    sys.stdout.write(out)
    sys.stderr.write(err)
    return rc


def main(argv):
    if argv[:1] == ["list"] and len(argv) == 1:
        return do_list()
    if argv[:1] == ["route"] and len(argv) >= 3 and all("=" in a for a in argv[3:]):
        args = dict(a.split("=", 1) for a in argv[3:])
        if "wait" in args:
            if not args["wait"].isdigit():
                print("wait must be seconds", file=sys.stderr)
                return 2
            args["wait"] = int(args["wait"])
        return do_route(argv[1], argv[2], args)
    print("usage: fleet-session-peers.py list | route <verb> <project> [<key>=<value> …]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
