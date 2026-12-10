"""The ONE table of where an AFOS page may come from (CFG-1302 S1, design §4: "four hard-coded origin checks of the form
http://127.0.0.1:{port} … plus host_ok … need to come from one configured list").

Default: the loopback triple on the bound port — exactly the checks the server made before, so a PC reaching the Z8's AFOS
through `ssh -L 127.0.0.1:8431:127.0.0.1:8431 z8` passes as it always did (its browser says Host: 127.0.0.1:8431). More
origins come from config (AOS_ORIGINS / --origins, a comma- or space-separated list of bare http(s) origins): the Z8's public
name once S4 puts a TLS listener in front. Anything that is not scheme://host[:port] — a path, userinfo, another scheme, a
word — is dropped, never guessed at.

Who reads it: the DNS-rebinding guard (Host), the attach and logo uploads and the hands' Resume (Origin), the extension's
`afos_origins` (what marks an AFOS page), and the Website widget's frame-ancestors test.
"""
import re
import urllib.parse

LOOPBACK = ("127.0.0.1", "localhost", "[::1]")
_SPLIT = re.compile(r"[\s,]+")


def parse_extra(text):
    """The configured origins as a tuple of normalised `scheme://host[:port]` strings (lower-cased, in order, no duplicates)."""
    out = []
    for tok in _SPLIT.split(text or ""):
        if not tok:
            continue
        try:
            u = urllib.parse.urlsplit(tok)
        except ValueError:
            continue
        if u.scheme not in ("http", "https") or not u.hostname or u.path or u.query or u.fragment or u.username or u.password:
            continue
        try:
            port = u.port
        except ValueError:
            continue
        host = f"[{u.hostname}]" if ":" in u.hostname else u.hostname
        o = f"{u.scheme}://{host}" + (f":{port}" if port else "")
        if o not in out:
            out.append(o.lower())
    return tuple(out)


class Origins:
    def __init__(self, port, extra=""):
        self.port = int(port)
        base = tuple(f"http://{h}:{self.port}" for h in LOOPBACK)
        self.origins = base + tuple(o for o in parse_extra(extra) if o not in base)
        self.hosts = tuple(dict.fromkeys(urllib.parse.urlsplit(o).netloc for o in self.origins))
        # what the hands extension marks AFOS pages by (hands.py's `afos_origins`): as before without the [::1] form
        self.hands_origins = tuple(o for o in self.origins if "[::1]" not in o)

    def host_ok(self, host_header):
        """The Host header names this server (the DNS-rebinding guard): one of the table's netlocs, hostnames case-insensitive."""
        return bool(host_header) and host_header.lower() in self.hosts

    def origin_ok(self, origin, required=False):
        """The Origin header is one of ours. Absent (a same-origin GET, curl, an old browser) passes unless `required`;
        "null" and anything else is refused."""
        if not origin:
            return not required
        return origin.lower() in self.origins

    def __iter__(self):
        return iter(self.origins)
