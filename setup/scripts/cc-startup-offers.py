#!/usr/bin/env python3
"""cc-startup-offers.py — answer Claude Code's one-time startup offers in a config dir's .claude.json (CFG-1596).

A fleet session has nobody at the console to answer a dialog: an offer Claude Code draws holds the session. Today one
offer: 2.1.348's "Teach auto mode about your environment?" (Yes / Not now / Don't show again), drawn after a turn in auto
mode once the account's remote flag tengu_auto_mode_config.envOnboarding is on, numStartups >= 5 and the auto-mode
classifier has denied >= 5 actions. Measured on the 2.1.348 candidate 2026-12-18 (setup/testbox/cc-contract/tui_probe.py
scenarios dialog-env-onboarding / env-onboarding): "Don't show again" writes autoModeEnvSetup.dismissed = true and the
offer never comes back; "Not now" writes only autoModeEnvSetup.dismissedAt, and a dismissedAt older than 7 days draws the
offer again. So this writes `dismissed: true` — the answer the binary itself records — and nothing else: the binary's
own keys under autoModeEnvSetup (denials, dismissedAt) stay, and every other key of the file is untouched.

  cc-startup-offers.py ensure <.claude.json>...   per file: DISMISSED (written), UNCHANGED (already answered), ABSENT (no
                                                  file — Claude Code creates its own, the next ensure answers it), SKIPPED
                                                  <why> (unreadable, not a Claude Code config, autoModeEnvSetup not an
                                                  object, or the config lock held). Exit 0, 1 when any file was skipped.
  cc-startup-offers.py check <.claude.json>...    OK / MISSING (with the fix) / ABSENT; reads only. Exit 1 on a MISSING.

A symlinked file is written at its target (the link stays). The write is cswap-approvals.py's: Claude Code's directory
lock <file>.lock (never taken over; CSWAP_APPROVALS_LOCK_WAIT seconds, default 2), a fresh read under it, a temp file
renamed in only while the file is still the one read. Callers: cc-update.sh (every update, and "already up to date"),
the cswap shim (cswap-fleet.sh, before each account-profile launch). Tests: setup/tests/test-cc-startup-offers.sh; the
live proof is test-cc-contract-pty.sh (cc-contract.sh pty runs the env-onboarding gate with this script as --seed-cmd).
"""
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("cswap_approvals", os.path.join(HERE, "cswap-approvals.py"))
ca = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ca)

KEY, ANSWER = "autoModeEnvSetup", "dismissed"


def state(data):
    """'answered', 'open' (the seeder may add the answer) or 'odd' (autoModeEnvSetup is neither absent/null nor an object)."""
    v = data.get(KEY)
    if v is None:
        return "open"
    if not isinstance(v, dict):
        return "odd"
    return "answered" if v.get(ANSWER) is True else "open"


def ensure_one(path):
    """(verdict word, detail) for one file."""
    target = os.path.realpath(path)
    if not os.path.exists(target):
        return "ABSENT", "no file — nothing created"
    data, _ = ca.load(target, "the", follow=False)
    st = state(data)
    if st == "answered":
        return "UNCHANGED", "already answered"
    if st == "odd":
        raise ca.Skip("%s is not an object — left as it is" % KEY)
    lock_dir = target + ".lock"
    held = ca.lock(lock_dir, float(os.environ.get("CSWAP_APPROVALS_LOCK_WAIT", "2")))
    try:
        data, ident = ca.load(target, "the", follow=False)   # fresh, under the lock
        st = state(data)
        if st == "answered":
            return "UNCHANGED", "already answered"
        if st == "odd":
            raise ca.Skip("%s is not an object — left as it is" % KEY)
        data[KEY] = dict(data.get(KEY) or {}, **{ANSWER: True})
        ca.write(target, data, ident, lock_dir, held)
    finally:
        try:
            if os.stat(lock_dir).st_mtime_ns == held:   # still ours
                os.rmdir(lock_dir)
        except OSError:
            pass
    return "DISMISSED", "%s.%s = true (the offer 'Teach auto mode about your environment?' is answered)" % (KEY, ANSWER)


def check_one(path):
    target = os.path.realpath(path)
    if not os.path.exists(target):
        return "ABSENT", "no file"
    data, _ = ca.load(target, "the", follow=True)
    if state(data) == "answered":
        return "OK", "%s.%s = true" % (KEY, ANSWER)
    return "MISSING", "the auto-mode environment offer can hold a session; fix: python3 %s ensure %s" % (
        os.path.join(HERE, "cc-startup-offers.py"), path)


def main(argv):
    if len(argv) < 3 or argv[1] not in ("ensure", "check"):
        print("usage: cc-startup-offers.py ensure|check <.claude.json>...", file=sys.stderr)
        return 2
    verb, rc = argv[1], 0
    for path in argv[2:]:
        try:
            word, detail = (ensure_one if verb == "ensure" else check_one)(path)
        except ca.Skip as e:
            word, detail = "SKIPPED", " ".join(str(e).split())
        except Exception as e:  # never let a surprise stop a launch or an update
            word, detail = "SKIPPED", "%s: %s" % (type(e).__name__, e)
        if word in ("SKIPPED", "MISSING"):
            rc = 1
        print("%s %s: %s" % (word, path, detail))
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
