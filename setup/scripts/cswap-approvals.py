#!/usr/bin/env python3
"""cswap-approvals.py — carry the mclaude mirror's per-project APPROVALS into a claude-swap profile (CFG-1022).

cswap session mode (`cswap run <acct>`; until CFG-1635, 2026-12-21, also what `af --account <acct>` ran — af now pins
the per-session store and stays on the mirror) runs Claude Code with the account's PROFILE dir as CLAUDE_CONFIG_DIR, and
that profile's .claude.json has a `projects` map of its own. On 2026-11-14 the max profile knew 2 projects, the mirror
51, so `remote-session.sh start life --account max` stopped at the folder-trust dialog, then at the CLAUDE.md
external-imports dialog — answers long since given on the mirror. The bin/claude shim (cswap-fleet.sh build_shim)
runs this right before it execs Claude Code on a profile.

What is carried — for EVERY mirror project, because Claude Code keys project config by the git root or cwd and looks
for trust up the tree (2.1.280: a trusted ~/work covers ~/work/sub, whose own entry says false), and
the shim cannot know which key a launch will use:
  hasTrustDialogAccepted — a true the profile lacks;
  hasClaudeMdExternalIncludesApproved + ...WarningShown — both true, unless the profile already ANSWERED the
    imports dialog (WarningShown true): a decline made there stays a decline.
Nothing else. Claude Code 2.1.280 reads .mcp.json server answers from settings files only, moves legacy
projects.<dir> MCP lists into <project>/.claude/settings.local.json on every launch and deletes them, and strips
hasCompletedProjectOnboarding on every save: carrying any of those would rewrite the file on every launch and write
stale answers into settings.local.json (review 2026-11-14, F2). Grant-only: nothing is set false, removed or flipped;
no key outside projects.<dir>.<those three> is touched. A project the profile lacks is created from Claude Code's own
empty entry (2.1.280 `Eoe`), as Claude Code itself does when it first records trust. A project whose entry (on either
side) is not an object or holds an approval that is neither boolean nor null is skipped alone and named in one stderr
line that says whether anything else was carried (F5, N3); a null approval is no answer and is granted like a missing one.

Concurrency: Claude Code writes .claude.json under a proper-lockfile DIRECTORY lock `<file>.lock` (stale after 10 s)
and re-reads the file under it before applying its own change (2.1.280 saveConfigWithLock). This takes the same lock
(as cswap's own _sync_mcp_servers does), never takes one over — stale or not — and gives up after
CSWAP_APPROVALS_LOCK_WAIT seconds (default 2), naming a stale lock's age (F6). Under the lock it re-reads the file
(recording inode, mtime and size from fstat), writes a temp file in the same dir with the file's mode, and renames it
over the file only if a fresh lstat still shows that identity: a writer that ignores the lock (Claude Code's fallback
write takes none) wins, and ours is dropped (F3). The common case (nothing missing) takes no lock and writes nothing.

Usage: cswap-approvals.py <mirror .claude.json> <profile .claude.json>
       cswap-approvals.py --grant <absolute project dir> <.claude.json>   (CFG-1619: one project trusted + imports approved)
Exit 0 carried or nothing missing (one stderr line when an odd project was skipped); 1 skipped (one stderr line — the
launch goes on); 2 usage. Never prints to stdout. CSWAP_APPROVALS_TEST_HOOK=<prefix> is a TEST seam only: after the
under-lock read it creates <prefix>.ready and waits up to 5 s for <prefix>.go. Tests: setup/tests/test-cswap-fleet.sh.
"""
import copy
import errno
import json
import os
import stat
import sys
import tempfile
import time

# Claude Code 2.1.280's empty project entry (`Eoe` in the bundle); a project it first records starts as this. Its
# empty MCP lists are no migration trigger: Claude Code moves only non-empty ones.
EMPTY_PROJECT = {"allowedTools": [], "mcpContextUris": [], "mcpServers": {}, "enabledMcpjsonServers": [],
                 "disabledMcpjsonServers": [], "hasTrustDialogAccepted": False,
                 "hasClaudeMdExternalIncludesApproved": False, "hasClaudeMdExternalIncludesWarningShown": False}
TRUST = "hasTrustDialogAccepted"
IMPORTS_OK, IMPORTS_SEEN = "hasClaudeMdExternalIncludesApproved", "hasClaudeMdExternalIncludesWarningShown"
APPROVAL_KEYS = (TRUST, IMPORTS_OK, IMPORTS_SEEN)
LOCK_STALE_S = 10.0   # proper-lockfile's default, which Claude Code's config lock keeps


class Skip(Exception):
    """Nothing is carried this launch; the message is the one stderr line."""


def load(path, what, follow):
    """(JSON object at path, (inode, mtime_ns, size) from fstat at the read). follow=False (the profile): a symlink is
    refused (O_NOFOLLOW) — a rename would detach it, and cswap never writes through one either. O_NONBLOCK + an
    fstat check refuse a FIFO or device before a read could hang."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | (0 if follow else os.O_NOFOLLOW))
    except FileNotFoundError:
        raise Skip("%s %s does not exist" % (what, path))
    except OSError as e:
        if e.errno == errno.ELOOP:
            raise Skip("%s %s is a symlink (never written through)" % (what, path))
        raise Skip("%s %s cannot be opened (%s)" % (what, path, e.strerror))
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(f.fileno())
        if not stat.S_ISREG(st.st_mode):
            raise Skip("%s %s is not a regular file" % (what, path))
        try:
            data = json.loads(f.read().decode("utf-8"))
        except ValueError as e:   # JSONDecodeError and UnicodeDecodeError
            raise Skip("%s %s is unreadable or not JSON (%s)" % (what, path, type(e).__name__))
    if not isinstance(data, dict) or not isinstance(data.get("projects", {}), dict):
        raise Skip("%s %s is not a Claude Code config (no object, or projects is not a map)" % (what, path))
    return data, (st.st_ino, st.st_mtime_ns, st.st_size)


def odd(entry):
    """An entry that is not an object, or holds an approval key that is neither a boolean nor null: never merged into.
    A null is no answer (re-review N3): it reads as unanswered and is granted like an absent key."""
    return not isinstance(entry, dict) or any(
        entry.get(k) is not None and not isinstance(entry[k], bool) for k in APPROVAL_KEYS)


def project_grants(mine, have):
    """The approval values to set in one profile entry (have: {} when absent) from the mirror's entry."""
    out = {TRUST: True} if mine.get(TRUST) is True and have.get(TRUST) is not True else {}
    if mine.get(IMPORTS_OK) is True and have.get(IMPORTS_SEEN) is not True:
        out.update({IMPORTS_OK: True, IMPORTS_SEEN: True})
    return out


def plan(mirror, profile):
    """({dir: {key: value}} to set — empty when nothing is missing, [dirs skipped as odd])."""
    have_all, out, skipped = profile.get("projects", {}), {}, []
    for d, mine in mirror.get("projects", {}).items():
        have = have_all.get(d, {})
        if odd(mine) or odd(have):
            skipped.append(d)
            continue
        g = project_grants(mine, have)
        if g:
            out[d] = g
    return out, skipped


def apply(profile, grants):
    projects = profile.setdefault("projects", {})
    for d, g in grants.items():
        entry = projects.get(d)
        if entry is None:
            entry = projects[d] = copy.deepcopy(EMPTY_PROJECT)
        entry.update(g)


def lock(path, wait):
    """Claude Code's config lock: mkdir <file>.lock. Never taken over; Skip after `wait` seconds. → its mtime_ns."""
    end = time.monotonic() + wait
    while True:
        try:
            os.mkdir(path)
            return os.stat(path).st_mtime_ns
        except FileExistsError:
            if time.monotonic() >= end:
                raise Skip(held_why(path))
            time.sleep(0.05)
        except OSError as e:
            raise Skip("cannot take %s (%s)" % (path, e))


def held_why(path):
    """Why a held lock was not waited out: a live writer, or a stale lock with its age (F6)."""
    try:
        age = time.time() - os.stat(path).st_mtime
    except OSError:
        age = 0.0
    if age > LOCK_STALE_S:
        return ("%s is %d s old: a stale lock left by a Claude Code that died — it clears at the next Claude Code "
                "save; not taken over" % (path, age))
    return "%s is held (a Claude Code is writing this profile's config); not waiting longer" % path


def encode(data):
    """The file's bytes as Claude Code writes them (2-space indent, raw UTF-8). A lone surrogate cannot be UTF-8:
    retry with \\u escapes (same JSON value). NaN / Infinity are not JSON Claude Code can parse: Skip."""
    try:
        text = json.dumps(data, indent=2, ensure_ascii=False, allow_nan=False)
    except ValueError:
        raise Skip("the profile's config holds NaN or Infinity, which is not JSON — left as it is")
    try:
        return text.encode("utf-8")
    except UnicodeEncodeError:
        return json.dumps(data, indent=2, ensure_ascii=True, allow_nan=False).encode("ascii")


def test_pause():
    """CSWAP_APPROVALS_TEST_HOOK=<prefix> — tests only: announce <prefix>.ready, wait up to 5 s for <prefix>.go."""
    hook = os.environ.get("CSWAP_APPROVALS_TEST_HOOK")
    if not hook:
        return
    open(hook + ".ready", "w").close()
    end = time.monotonic() + 5
    while not os.path.exists(hook + ".go") and time.monotonic() < end:
        time.sleep(0.02)


def write(path, data, ident, lock_dir, lock_mtime):
    """Temp file beside path with the file's mode, fsync, rename — only while the file is still the one read under
    the lock (ident: inode, mtime_ns, size) and our lock is still the lock (F3)."""
    blob = encode(data)
    mode = stat.S_IMODE(os.lstat(path).st_mode)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(path)), prefix=".claude.json.cswap-", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(blob)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        test_pause()
        now = os.lstat(path)
        if (now.st_ino, now.st_mtime_ns, now.st_size) != ident:
            raise Skip("%s changed after it was read under the lock (another writer) — its version kept" % path)
        if os.stat(lock_dir).st_mtime_ns != lock_mtime:
            raise Skip("%s changed while held (taken over?) — not writing" % lock_dir)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def carry(mirror_path, profile_path):
    """Carry what is missing; return (projects written, dirs skipped as odd)."""
    if os.path.realpath(mirror_path) == os.path.realpath(profile_path):
        return 0, []  # the profile IS the mirror
    mirror, _ = load(mirror_path, "the mirror's", follow=True)   # Claude Code renames its writes in: no lock to read it
    return carry_from(mirror, profile_path)


def grant_dir(project_dir, profile_path):
    """CFG-1619: trust + CLAUDE.md imports approved for ONE project (fleet-care's first start has no mirror entry to copy):
    the same grant-only plan and lock as a carry, from a one-project 'mirror' that approves both."""
    return carry_from({"projects": {project_dir: {TRUST: True, IMPORTS_OK: True}}}, profile_path)


def carry_from(mirror, profile_path):
    """Carry what `mirror` (a parsed .claude.json) approves and the profile lacks; (projects written, dirs skipped)."""
    grants, skipped = plan(mirror, load(profile_path, "the profile's", follow=False)[0])
    if not grants:
        return 0, skipped
    lock_dir = profile_path + ".lock"
    held = lock(lock_dir, float(os.environ.get("CSWAP_APPROVALS_LOCK_WAIT", "2")))
    try:
        profile, ident = load(profile_path, "the profile's", follow=False)   # fresh, under the lock
        grants, skipped = plan(mirror, profile)
        if grants:
            apply(profile, grants)
            write(profile_path, profile, ident, lock_dir, held)
    finally:
        try:
            if os.stat(lock_dir).st_mtime_ns == held:   # still ours: a lock taken over is never removed by us
                os.rmdir(lock_dir)
        except OSError:
            pass
    return len(grants), skipped


def warn(why):
    print("cswap: approvals not carried into this account's profile — Claude Code may ask about folder trust or "
          "CLAUDE.md imports: %s" % " ".join(why.split()), file=sys.stderr)


def main(argv):
    grant = len(argv) == 4 and argv[1] == "--grant"
    if not (len(argv) == 3 or grant) or (grant and not os.path.isabs(argv[2])):
        print("usage: cswap-approvals.py <mirror .claude.json> <profile .claude.json> | --grant <absolute project dir> "
              "<.claude.json>", file=sys.stderr)
        return 2
    try:
        carried, skipped = grant_dir(argv[2], argv[3]) if grant else carry(argv[1], argv[2])
    except Skip as e:
        warn(str(e))
        return 1
    except Exception as e:  # never let a surprise stop the launch
        warn("%s: %s" % (type(e).__name__, e))
        return 1
    if skipped:   # says what was carried: this line comes on every launch while such an entry exists (N3)
        shown = ", ".join(skipped[:6]) + (" and %d more" % (len(skipped) - 6) if len(skipped) > 6 else "")
        done = "approvals carried for %d project(s)" % carried if carried else "nothing carried"
        print("cswap: %s; %d project(s) skipped — the entry is not an object or holds a non-boolean approval, left as "
              "it is: %s" % (done, len(skipped), shown), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
