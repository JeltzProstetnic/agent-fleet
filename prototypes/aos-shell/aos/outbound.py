"""How AFOS names itself to an API on the Internet (CFG-1343 part 2). Measured 2026-12-07: api.perplexity.ai (Cloudflare in
front) answered 403 to a urllib request with urllib's default User-Agent and 200 to the same request with one set. Every client
in aos/ that leaves the LAN builds its headers here: the Perplexity brain (brains.PerplexityBrain) and the AFD reads
(infra._afd_get, nightcare.read_leases). Loopback and LAN clients (LM Studio, the Z8, the voice assistant's shell API) do not; deps.py names
itself already, websites.py sends a browser's. The User-Agent names the app only: no person, machine or address in it."""
USER_AGENT = "afos/0.1 (+agent-fleet)"


def headers(extra=None):
    """AFOS's User-Agent and Accept: application/json, plus the request's own headers (those win on a clash)."""
    return {"User-Agent": USER_AGENT, "Accept": "application/json", **(extra or {})}
