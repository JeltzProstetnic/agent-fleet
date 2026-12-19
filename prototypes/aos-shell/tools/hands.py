#!/usr/bin/env python3
"""hands.py — a console session's way to the AFOS hands broker (CFG-1328 slice 1): fill a form in a tab AFOS opened,
while the user watches. Reads the caller key from the server's state dir (<state>/hands/caller.token; AOS_STATE or
--state, default prototypes/aos-shell/state) and prints the broker's JSON answer. Exit 0 = ok, 1 = the broker refused,
2 = no key file, 3 = the server is not reachable.

    hands.py status                      is an extension paired? which tabs did the user stop?
    hands.py pair                        where the pairing token file is, and the address the extension's options page wants
    hands.py tabs                        the tabs AFOS opened (id, title, site)
    hands.py open URL                    the paired browser opens it; the tab counts as AFOS's
    hands.py read TAB                    every frame's fields: label, type, secret, filled true|false — never a value
    hands.py fill TAB FRAME --field REF=VALUE ... [--overwrite REF ...] [--who Coordinator] [--pace MS]
    hands.py highlight TAB FRAME REF [--ms 1500]
    hands.py release TAB                 the take-over ends (the bar goes); ends a stop the PAGE caused — never the user's:
                                         after his Esc, key or click only his own Resume (AFOS's tab button or the page's
                                         banner) lets the fleet fill that tab again (Q-1328-11)
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_STATE = os.path.join(HERE, "..", "state")


def parse_field(text):
    """REF=VALUE: the first = splits; true/false become booleans, everything else stays text."""
    ref, sep, value = text.partition("=")
    if not sep or not ref:
        raise argparse.ArgumentTypeError(f"expected REF=VALUE, got {text!r}")
    return {"ref": ref, "value": True if value == "true" else False if value == "false" else value}


def build(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=int(os.environ.get("AOS_PORT", 8431)))
    ap.add_argument("--state", default=os.environ.get("AOS_STATE", DEFAULT_STATE))
    # CFG-1302 S3 (design §2.4): which browser — the PC's Chrome (pc) or the Z8's screenless browser (z8); none named: the Z8
    # browser once it is paired, else the one browser there is
    ap.add_argument("--browser", choices=("pc", "z8"), default=os.environ.get("AOS_HANDS_BROWSER") or None)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("status", "pair", "tabs"):
        sub.add_parser(name)
    sub.add_parser("open").add_argument("url")
    sub.add_parser("read").add_argument("tab", type=int)
    f = sub.add_parser("fill")
    f.add_argument("tab", type=int)
    f.add_argument("frame", type=int)
    f.add_argument("--field", action="append", type=parse_field, default=[], metavar="REF=VALUE")
    f.add_argument("--overwrite", action="append", default=[], metavar="REF", help="replace what is in this field already")
    f.add_argument("--who", default="Coordinator", help="the name on the bar")
    f.add_argument("--pace", type=int, default=None, help="ms per field (default 350)")
    h = sub.add_parser("highlight")
    h.add_argument("tab", type=int)
    h.add_argument("frame", type=int)
    h.add_argument("ref")
    h.add_argument("--ms", type=int, default=None)
    sub.add_parser("release").add_argument("tab", type=int)
    return ap.parse_args(argv)


def body_of(a):
    return {**_body(a), **({"browser": a.browser} if getattr(a, "browser", None) else {})}


def _body(a):
    if a.cmd == "fill":
        fields = [dict(f, overwrite=True) if f["ref"] in a.overwrite else f for f in a.field]
        return {"cmd": "form.fill", "tab": a.tab, "frame": a.frame, "fields": fields, "who": a.who,
                **({"pace": a.pace} if a.pace is not None else {})}
    if a.cmd == "highlight":
        return {"cmd": "highlight", "tab": a.tab, "frame": a.frame, "ref": a.ref, **({"ms": a.ms} if a.ms is not None else {})}
    if a.cmd == "read":
        return {"cmd": "form.read", "tab": a.tab}
    if a.cmd == "open":
        return {"cmd": "open", "url": a.url}
    return {"cmd": a.cmd, **({"tab": a.tab} if hasattr(a, "tab") else {})}


def request(port, path, key, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data,
                                 headers={"X-Hands-Key": key, **({"Content-Type": "application/json"} if data else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def main(argv=None):
    a = build(argv)
    hands_dir = os.path.join(a.state, "hands")
    if a.cmd == "pair":
        print(f"pairing token file (the PC's Chrome): {os.path.join(hands_dir, 'browsers', 'pc', 'pairing.token')}\n"
              f"pairing token file (the Z8 browser):  {os.path.join(hands_dir, 'browsers', 'z8', 'pairing.token')}\n"
              f"server address for the extension's options page: ws://127.0.0.1:{a.port}/api/hands\n"
              "Open the token file (Notepad), copy its one line into the options page of the AFOS hands extension, Save.\n"
              "The Z8 browser's copy gets its token from tools/afos-browser.sh install (a managed policy), no paste.")
        return 0
    key_file = os.path.join(hands_dir, "caller.token")
    try:
        with open(key_file, encoding="utf-8") as fh:
            key = fh.read().strip()
    except OSError:
        print(f"no caller key: {key_file} is missing — is the AFOS server on :{a.port} running with this state dir?", file=sys.stderr)
        return 2
    try:
        if a.cmd == "status":
            code, ans = request(a.port, "/api/hands/status", key)
        else:
            code, ans = request(a.port, "/api/hands/call", key, body_of(a))
    except (urllib.error.URLError, OSError) as e:
        print(f"the AFOS server on :{a.port} is not reachable ({e})", file=sys.stderr)
        return 3
    print(json.dumps(ans, indent=2, ensure_ascii=False))
    return 0 if code == 200 and ans.get("ok", True) is not False else 1


if __name__ == "__main__":
    sys.exit(main())
