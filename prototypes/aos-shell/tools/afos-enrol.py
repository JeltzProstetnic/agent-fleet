#!/usr/bin/env python3
"""afos-enrol — enrol a device's passkey for AFOS's public listener, list and revoke (CFG-1302 S4, design §4 "Enrolment").

  afos-enrol.py link [--label <text>] [--qr] [--qr-invert]
                                           print a one-time link, valid 10 minutes, for ONE device: open it on that device;
                                           --qr prints it as a QR code too (aos/qrterm.py — the first passkey is enrolled by
                                           scanning the console, design D6); --qr-invert for a light terminal
  afos-enrol.py list                       the enrolled passkeys (id, label, algorithm, created, last used)
  afos-enrol.py revoke <credential id>     drop a passkey and every session it made
  afos-enrol.py sessions                   the live sessions (short id, kind, label, created, last seen, locked)
  afos-enrol.py logout <short id> | --all  end a session, or every session

The state dir is --state-dir / AOS_STATE, else the --state-dir of the installed user unit afos.service (the Z8 runs
~/.local/state/afos — CFG-1311 S1 closed the footgun of a token written to the checkout's state/ while the unit read
another dir), else the shell's own `state/` (a server run by hand); the dir in use is said on stderr. The public origin for
the link is --origin / AOS_PUBLIC_ORIGIN (https only — the same value the server runs with). Runs on the machine that runs
AFOS; it writes the same state/auth/ files the server reads (mode 0600). Exit 2 for a usage error, 1 when there is
nothing to do (an unknown id)."""
import argparse
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
from aos import auth, publicsrv, qrterm  # noqa: E402


def default_state_dir(env=os.environ):
    """The state dir the running server uses: AOS_STATE; else the `--state-dir` of the installed user unit
    ~/.config/systemd/user/afos.service (XDG_CONFIG_HOME honoured, %h expanded); else the checkout's state/."""
    if env.get("AOS_STATE"):
        return env["AOS_STATE"]
    home = env.get("HOME") or os.path.expanduser("~")
    unit = os.path.join(env.get("XDG_CONFIG_HOME") or os.path.join(home, ".config"), "systemd", "user", "afos.service")
    try:
        with open(unit, encoding="utf-8") as fh:
            for line in fh:
                m = re.search(r"--state-dir[ =](\S+)", line) if line.startswith("ExecStart=") else None
                if m:
                    return m.group(1).replace("%h", home)
    except OSError:
        pass
    return os.path.join(os.path.dirname(HERE), "state")


def _utf8_console():
    try:
        "█▀▄".encode(sys.stdout.encoding or "ascii")
        return True
    except (UnicodeEncodeError, LookupError):
        return False


def _when(t):
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(t)) if t else "-"


def _origin(text):
    """The server's own normaliser (publicsrv.origin_of), so the link's origin is the one the server will compare."""
    try:
        return publicsrv.origin_of(text)
    except ValueError:
        print("afos-enrol: the public origin must be https://<host>[:port] (--origin or AOS_PUBLIC_ORIGIN)", file=sys.stderr)
        raise SystemExit(2)


def cmd_link(a, args):
    origin = _origin(args.origin)
    tok = a.enrol_token(args.label)
    link = f"{origin}/enrol#t={tok}"
    print(link)
    if args.qr:
        print()
        print(qrterm.render(qrterm.encode(link), invert=args.qr_invert, ascii=not _utf8_console()))
        print()
    print(f"Open this link on the device to enrol ({args.label or 'no label'}); it is good for ONE device and 10 min.")
    return 0


def cmd_list(a, args):
    rows = a.credentials()
    if not rows:
        print("no passkeys enrolled")
    for c in rows:
        print(f"{c['id']}  {c['alg']:6}  {c['label'] or '-':20}  created {_when(c['created'])}  last used {_when(c['last_used'])}")
    return 0


def cmd_revoke(a, args):
    if not a.revoke(args.id):
        print(f"afos-enrol: no passkey {args.id}", file=sys.stderr)
        return 1
    print(f"revoked {args.id} and its sessions")
    return 0


def cmd_sessions(a, args):
    rows = a.sessions()
    if not rows:
        print("no sessions")
    for s in rows:
        print(f"{s['id']}  {s['kind']:7}  {s['label'] or '-':20}  since {_when(s['created'])}  seen {_when(s['seen'])}{'  LOCKED' if s['locked'] else ''}")
    return 0


def cmd_logout(a, args):
    if args.all:
        print(f"ended {a.logout_all()} session(s)")
        return 0
    if not args.id:
        print("afos-enrol: logout needs a short id or --all", file=sys.stderr)
        return 2
    n = a.revoke_session(args.id)
    print(f"ended {n} session(s)")
    return 0 if n else 1


def main(argv=None):
    ap = argparse.ArgumentParser(prog="afos-enrol", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--state-dir", default=None, help="default: AOS_STATE, else the installed afos.service's, else the checkout's state/")
    ap.add_argument("--origin", default=os.environ.get("AOS_PUBLIC_ORIGIN", ""))
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("link")
    p.add_argument("--label", default="")
    p.add_argument("--qr", action="store_true")
    p.add_argument("--qr-invert", action="store_true")
    sub.add_parser("list")
    sub.add_parser("revoke").add_argument("id")
    sub.add_parser("sessions")
    p = sub.add_parser("logout")
    p.add_argument("id", nargs="?")
    p.add_argument("--all", action="store_true")
    args = ap.parse_args(argv)
    state = args.state_dir or default_state_dir()
    print(f"afos-enrol: state {state}", file=sys.stderr)
    a = auth.Auth(state)
    return {"link": cmd_link, "list": cmd_list, "revoke": cmd_revoke, "sessions": cmd_sessions, "logout": cmd_logout}[args.cmd](a, args)


if __name__ == "__main__":
    sys.exit(main())
