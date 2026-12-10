"""Which projects AFOS keeps confidential, and from whom — the ONE switch (CFG-1339).

The fleet's confidential family (setup/config/fleet-session-confidential.conf — the work projects; sources.confidential_projects
resolves it) used to be hidden on the user's own screen as well: status only, its question "stays in its console", its board
cards unread, its parked decisions a count, its jobs unnamed. The DEV 2026-12-08, seeing "<a work project> is confidential:
status only — busy, 30 % context": "LOL WTF … i should be able to see <it> just like other <work> sessions". The rule he
approved the same day (global/CLAUDE.md, the corporate content boundary): work content MAY be handled on his machines by the
coordinator — cfg's session and AFOS with its local brains — read and shown on his screen; it must NEVER leave his machines
except by the listed routes (the fleet's Claude, the employer's own systems, its Azure AI Foundry, Perplexity under the DPA,
the VPS for work prototypes, the work send policy); Telegram and AFK questions are not routes.

So the family is split into two sets, each named for what it gates, and every caller says which one it uses:
  screen  what AFOS hides on his own screen — nothing while SHOW_ON_SCREEN is True, the whole family when it is False.
          server.fleet()["screen_hidden"]: the session views, the question card, the board, what's next, parked decisions,
          background work, error dots, tiles and tabs.
  egress  what stays out of every path whose output can leave his machines — always the whole family.
          server.fleet()["egress_closed"]: today the persona brains' system prompt (server.prompt_projects).
Headless callers of the conf (setup/scripts/fleet-session.sh read, the fleet's Telegram and AFK relays) read it themselves and
are not touched by this switch.
"""
SHOW_ON_SCREEN = True   # CFG-1339 (the DEV 2026-12-08): False = the status-only screen of before


def split(family):
    """{"screen": what the screen hides, "egress": what every outbound path keeps out} for the conf's family."""
    family = set(family or ())
    return {"screen": set() if SHOW_ON_SCREEN else set(family), "egress": set(family)}
