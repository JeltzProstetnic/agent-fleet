#!/usr/bin/env python3
"""cc-account-holders.py — live Claude Code processes whose CLAUDE_CONFIG_DIR is a claude-swap profile dir (CFG-946).

Called by cc-account-store.sh `holders`. Such a claude (a bare `cswap run <acct>`; until CFG-1635, 2026-12-21, also
`af --account <acct>`, which now pins the per-session store and stays on the mirror) runs on the
account's PROFILE dir — the token lineage itself, which no per-session store link can fold — so activating that
account as the default puts one refresh generation into two places (2026-11-11: a session lost its login
5 min after `swap global <acct>`). Two signals, unioned:
  1. every process whose EXECUTABLE is the Claude Code binary (`claude` / `claude.exe`, ` (deleted)` tolerated — never
     a command-line pattern, which would match the shell running this, cf. pkill-guard) and whose environ says
     CLAUDE_CONFIG_DIR is in scope;
  2. Claude Code's own <profile>/sessions/<pid>.json records (pid alive, procStart = /proc/<pid>/stat field 22),
     which also catch a node/cli.js claude or one whose exe link is unreadable.
Not a holder: a process whose CLAUDE_SECURESTORAGE_CONFIG_DIR is a live fleet store link (<state>/sess-*, every
af session since CFG-926a, `af --account X` included) — unpin-all folds that link onto the mirror, so it survives the switch; our own
fleetLease records; dead or reused pids. An unreadable environ is reported on stderr, never skipped silently.
Never reads a credential value.  Tests: setup/tests/test-cc-account-store.sh ("holders").

usage: cc-account-holders.py --proc <root> --state <stores-dir> (--dir <profile-dir> | --under <sessions-root>)
output: "<pid> <slot> <cwd>" per holder (slot = leading number of the profile dir name), sorted by pid
"""
import glob
import json
import os
import sys

CLAUDE_EXES = ("claude", "claude.exe")


def warn(msg):
    print(f"holders: {msg}", file=sys.stderr)


def ticks(proc, pid):  # /proc/<pid>/stat field 22 (start time), as Claude Code and cswap stamp it; None = no such pid
    try:
        return open(f"{proc}/{pid}/stat").read().rpartition(")")[2].split()[19]
    except (OSError, IndexError):
        return None


def environ(proc, pid):  # dict, or None when unreadable (another user's process)
    try:
        raw = open(f"{proc}/{pid}/environ", "rb").read()
    except OSError:
        return None
    return dict(os.fsdecode(e).split("=", 1) for e in raw.split(b"\0") if b"=" in e)


def fleet_store(sec, state):  # a live per-session store link under <state>: unpin-all folds it, the session survives
    return bool(sec) and os.path.islink(sec) and os.path.basename(sec).startswith("sess-") \
        and os.path.realpath(os.path.dirname(sec)) == state


def proc_cwd(proc, pid):
    try:
        return os.readlink(f"{proc}/{pid}/cwd")
    except OSError:
        return "?"


def slot(profile):
    return os.path.basename(profile).split("-", 1)[0]


def scope_of(o):  # → (profile dirs to read records from, in_scope(realpath) → profile dir or None)
    if "--dir" in o:
        d = os.path.realpath(o["--dir"])
        return [d], (lambda p: p if p == d else None)
    root = os.path.realpath(o["--under"])
    dirs = sorted(os.path.realpath(d) for d in glob.glob(os.path.join(root, "*")) if os.path.isdir(d))

    def in_scope(p):
        if not p.startswith(root + os.sep):
            return None
        first = p[len(root) + 1:].split(os.sep)[0]
        return os.path.join(root, first) if first else None
    return dirs, in_scope


def by_executable(proc, state, in_scope, holders):
    try:
        pids = sorted((p for p in os.listdir(proc) if p.isdigit()), key=int)
    except OSError:
        pids = []
    for pid in pids:
        try:
            exe = os.readlink(f"{proc}/{pid}/exe")
        except OSError:
            continue
        if exe.endswith(" (deleted)"):  # binary replaced by a CC update, session still up
            exe = exe[:-10]
        if os.path.basename(exe) not in CLAUDE_EXES:  # npm layout: bin/claude.exe; native: claude
            continue
        env = environ(proc, pid)
        if env is None:
            warn(f"pid {pid} ({os.path.basename(exe)}): environ unreadable — cannot tell its account (another user's process?)")
            continue
        ccd = env.get("CLAUDE_CONFIG_DIR")
        prof = in_scope(os.path.realpath(ccd)) if ccd else None
        if not prof or fleet_store(env.get("CLAUDE_SECURESTORAGE_CONFIG_DIR"), state):
            continue
        holders[int(pid)] = (slot(prof), proc_cwd(proc, pid))


def by_records(proc, state, dirs, holders):
    for prof in dirs:
        for f in glob.glob(os.path.join(prof, "sessions", "*.json")):
            try:
                r = json.load(open(f))
            except (OSError, ValueError):
                continue
            if r.get("fleetLease") or not str(r.get("pid", "")).isdigit():
                continue
            pid, t = int(r["pid"]), ticks(proc, r["pid"])
            ps = str(r.get("procStart", ""))
            if t is None or (ps.isdigit() and ps != t) or pid in holders:  # exited, pid reused, or already found
                continue
            env = environ(proc, pid)
            if env is None:
                warn(f"pid {pid} (Claude Code record in {prof}/sessions): environ unreadable — counted as a holder")
            elif fleet_store(env.get("CLAUDE_SECURESTORAGE_CONFIG_DIR"), state):
                continue
            holders[pid] = (slot(prof), r.get("cwd") or proc_cwd(proc, pid))


def main(argv):
    o = dict(zip(argv[::2], argv[1::2]))
    proc, state = o.get("--proc", "/proc"), os.path.realpath(o.get("--state", ""))
    dirs, in_scope = scope_of(o)
    holders = {}
    by_executable(proc, state, in_scope, holders)
    by_records(proc, state, dirs, holders)
    for pid in sorted(holders):
        print(pid, *holders[pid])


if __name__ == "__main__":
    main(sys.argv[1:])
