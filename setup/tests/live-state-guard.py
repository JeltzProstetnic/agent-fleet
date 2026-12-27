#!/usr/bin/env python3
"""live-state-guard.py snapshot|verify <snapshot file | - (stdout/stdin)> — CFG-1798: no test run may write the live consent record or box
registry of the real user. Tests: setup/tests/test-live-state-guard.sh.

The real user's home comes from the passwd entry (a suite replaces $HOME); LIVE_STATE_GUARD_HOME is a test seam only.
verify exits 1 and prints LIVE STATE BREACH lines when, since the snapshot:
  - ~/.local/state/fleet-consent/answers.jsonl was rewritten (its old bytes changed, it shrank or vanished), or a complete
    line was appended that is not JSON or whose session has no Claude Code transcript (a test's session id — the real
    fleet's answers come from real sessions); a trailing line without its newline is a write in flight, not judged;
  - ~/.local/state/fleet-boxes/<name>.json appeared or changed without being a real box (container fleet-box-<name>).
Writes by the real fleet during a run (the user's answers, boxes made, used or removed) pass. Exit 2: usage, no snapshot.
"""
import glob, hashlib, json, os, pwd, re, sys

SID = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def live_home():
    return os.environ.get("LIVE_STATE_GUARD_HOME") or pwd.getpwuid(os.getuid()).pw_dir


def paths(home):
    state = os.path.join(home, ".local", "state")
    return os.path.join(state, "fleet-consent", "answers.jsonl"), os.path.join(state, "fleet-boxes")


def read(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError:
        return None


def sha(data):
    return hashlib.sha256(data).hexdigest()


def take(home):
    record, registry = paths(home)
    data = read(record)
    boxes = {}
    for p in glob.glob(os.path.join(registry, "*.json")):
        b = read(p)
        if b is not None:
            boxes[os.path.basename(p)] = sha(b)
    return {"home": home, "record": None if data is None else {"size": len(data), "sha": sha(data)}, "boxes": boxes}


def has_transcript(home, sid):
    pats = [os.path.join(home, ".cc-mirror", "*", "config", "projects", "*", sid + ".jsonl"),
            os.path.join(home, ".claude", "projects", "*", sid + ".jsonl")]
    return any(glob.glob(p) for p in pats)


def judge_line(home, raw):
    """'' for a real session's answer, else why the line is a test write."""
    try:
        d = json.loads(raw)
    except ValueError:
        return "a line that is not JSON: %r" % raw[:80]
    sid = d.get("session") if isinstance(d, dict) else None
    head = d.get("header") if isinstance(d, dict) else None
    if not isinstance(sid, str) or not SID.match(sid) or not has_transcript(home, sid):
        return "a line for session %r (no Claude Code transcript), header %r, answer %r" % (
            sid, head, str(d.get("answer") if isinstance(d, dict) else "")[:40])
    return ""


def check_record(home, before):
    record, _ = paths(home)
    data, out = read(record), []
    old = before or {"size": 0, "sha": sha(b"")}
    if data is None:
        return ["%s: removed (it existed at the snapshot)" % record] if before else []
    if len(data) < old["size"] or sha(data[:old["size"]]) != old["sha"]:
        return ["%s: rewritten — its %d bytes at the snapshot changed (now %d bytes)" % (record, old["size"], len(data))]
    for raw in data[old["size"]:].split(b"\n")[:-1]:      # the part after the last newline is in flight
        why = judge_line(home, raw.decode("utf-8", "replace")) if raw.strip() else ""
        if why:
            out.append("%s: %s" % (record, why))
    return out


def check_boxes(home, before):
    _, registry = paths(home)
    out = []
    for p in sorted(glob.glob(os.path.join(registry, "*.json"))):
        name, b = os.path.basename(p), read(p)
        if b is None or before.get(name) == sha(b):
            continue
        stem = name[:-len(".json")]
        try:
            d = json.loads(b)
        except ValueError:
            d = None
        if not (isinstance(d, dict) and d.get("name") == stem and d.get("container") == "fleet-box-" + stem):
            out.append("%s: %s without its container fleet-box-%s — a test fixture, not a real box" % (
                p, "appeared" if name not in before else "changed", stem))
    return out


def main(argv):
    if len(argv) != 3 or argv[1] not in ("snapshot", "verify"):
        print("usage: live-state-guard.py snapshot|verify <snapshot file>", file=sys.stderr)
        return 2
    home = live_home()
    if argv[1] == "snapshot":                         # "-": to stdout (callers keep it in a variable, no temp file)
        if argv[2] == "-":
            json.dump(take(home), sys.stdout)
            return 0
        with open(argv[2], "w") as fh:
            json.dump(take(home), fh)
        return 0
    try:
        if argv[2] == "-":
            snap = json.loads(sys.stdin.read())
        else:
            with open(argv[2]) as fh:
                snap = json.load(fh)
        if not isinstance(snap, dict):
            raise ValueError
    except (OSError, ValueError):
        print("live-state-guard: no snapshot at %s — verify needs one" % argv[2], file=sys.stderr)
        return 2
    found = check_record(home, snap.get("record")) + check_boxes(home, snap.get("boxes") or {})
    for f in found:
        print("LIVE STATE BREACH (CFG-1798): %s" % f, file=sys.stderr)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
