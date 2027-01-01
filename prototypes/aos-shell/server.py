#!/usr/bin/env python3
"""aos-shell — first agentic OS UI prototype (CFG-1194). Loopback only; reads the fleet's files at runtime."""
import argparse
import atexit
import getpass
import json
import mimetypes
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

from aos import agents, art, attachments, auth, authroutes, autocls, baskets, board, brains, browserproxy, build, chatcolours, confidential, console, constatus, corrections, deps, desktops, dock, edges, ending, endpoint, extcheck, facets, firstrun, hands, handspolicy, here, infra, machines, office, officedocs, officepc, officeproxy, insight, layout, learner, lmstudio, logo, messages, msgmail, nightcare, opens, origins, overlay, personachat, places, pstate, publicsrv, scratchpad, sources, transcript, viewer, voices, websites, weights, wopi, wsock  # noqa: F401
# Owner modules (CFG-1327 S1, Q-1327-13): imported only where present — the public template has none. The remote-windows
# seam (AFOS on another machine driving the PC's helpers over a key, CFG-1302 S1); the owner's voice assistant arrives
# through the overlay (voice_assistant below).
try:
    from aos import winremote
except ImportError:
    winremote = None
from aos.agif import Agif
from aos.personachat import Chats
from aos.dialog import TEXT_MAX, DialogClient, ask_open, ask_pending, option_pick, refusal_parts
from aos.fleet import LOGOUT_MSG, FleetClient, is_busy, parse_list, worktree_shown
from aos.fleet import logout_line as fleet_logout   # CFG-1547: a /logout line (or a slash prefix the command menu completes to it)
from aos.model import ModelClient
from aos import askslot   # a question HELD for AFOS by the session's hook: the card's source and where its answer goes (CFG-1395)
from aos import mailbox   # the ledger of his chat lines: page-minted send ids, deduped on disk (CFG-1705 S1)
from aos import permslot  # a tool PERMISSION request held the same way by afd-permission.sh (CFG-1542 S4)
from aos import probe     # a session list that failed or was slow is never "no session" (CFG-1766)
from aos import turn      # a record that says busy while Claude Code only waits for a Workflow it handed the prompt back from (CFG-1752)
from aos.dialog import _question as question_of   # one question of a round, normalised as the card shows it
from aos.dialog import norm as dialog_norm
from aos import panes   # chat tabs as panes on the desk (CFG-1373)
from aos import chatwidgets   # chat widgets beside the chat, each with its own tabs (CFG-1455)
from aos import roles   # each widget 'presentation' or 'agents'; documents and programs open in the presentation one (CFG-1715 S2, CFG-1741)
from aos import winshare   # which share name Windows uses for this distro: \\wsl.localhost or \\wsl$ (2026-12-19)
from aos import uictx   # the view line: what he is looking at, carried with his line (CFG-1441)
from aos import jobs   # a project's background jobs stopped properly from its chat tab's × (CFG-1472)
from aos import sourcelog   # where every open and signal came from: which page, its desktop, what kind of client (CFG-1478)
from aos import labwall   # a lab's display server, proxied, as the brain and wiring widgets (CFG-1313, UN-128)
from aos.apps import Apps, windows_apps
from aos.tree import Tree, windows_roots
from aos.voice import Transcriber, suffix as voice_suffix, trigger as voice_trigger
from aos.calendar import Agenda
from aos import kde
from aos.media import Media
from aos import services
from aos.recent import Recent
from aos.seeds import SeedStore, load_json, save_json

HERE = os.path.dirname(os.path.abspath(__file__))
STATIC = os.path.join(HERE, "static")
DEFAULT_PORT = 8431
# CFG-1507 (review 2026-12-31 HIGH-1): AFOS's WOPI listener — its own loopback port serving Collabora Online's three WOPI calls and
# NOTHING else (make_wopi). The CODE container runs on host networking and could reach every unauthenticated :8431 route (a malicious
# document → every /api and hop verb); with the WOPI calls on their own port, the nft rules on the unit's cgroup (tools/office-code.sh
# check) leave the container exactly this one door. 8432 is the tour's test copy, 8433 the PC's forward, 8440-8460 other services.
DEFAULT_WOPI_PORT = 8434
# CFG-1507 C3 (review 2026-12-31, C3 design note): the embedded editor's own listener — Collabora Online's editor is relayed under
# /office/ on THIS port and nowhere else, so the page's iframe runs in an origin of its own (http://127.0.0.1:8435) with no door to
# :8431's /api (a compromised editor cannot call AFOS as the page: CORS lets it read nothing there, every origin check refuses it)
DEFAULT_OFFICE_PORT = 8435
LOOPBACK = ("127.0.0.1", "::1", "localhost")
# What starts, opens or plays something on the user's PC. A test copy refuses them: the tour's close-click on :8432 really
# started the pinned "Citrix (Clean)" and Audacity (2026-12-03, Q-CITRIX-FIX). /api/open-url opens an address in Chrome
# (CFG-1230: a Website widget's ↗, and the site that cannot show inside the widget). /api/assistant/hush reaches the user's
# real voice assistant (CFG-1318), so a test copy must not hush it either.
HOST_ACTIONS = ("/api/launch", "/api/open", "/api/fs-open", "/api/media", "/api/open-url", "/api/assistant/hush")
# the PC's own windows and devices — its docked browser and office windows, the opens shown on the PC, the voice assistant's tray
# devices: they do not exist on the public listener (:8441), GET and POST (the M3(a) review's finding 5, the owner, Q-M3-HOST 2026-12-21:
# "no there is no use case for this"); on :8431 they answer as before, test copies included
PC_ONLY = ("/api/dock", "/api/office", "/api/opens", "/api/assistant/devices")
# CFG-1507 C3 (the owner's Q-1507-RETIRE "Yes to both", 2026-12-31): the desktop LibreOffice dock (CFG-1348/1469/1474, aos/office.py)
# is retired for documents — they open in the embedded office (aos/officedocs.py). Its code paths stay behind this switch: off, the
# Documents widget, the taskbar's Writer/Calc and a session's open route to /api/office-doc and /api/office's open and new say so
DESKTOP_DOCK = False
# the embedded office (CFG-1507): /api/office-doc on :8431 opens documents — not on the public listener yet (design §5: the plain-http
# tunnel and an https public origin cannot both get the right ws/wss; phone editing waits). The editor itself is relayed under
# /office/ on the office listener alone (make_office, C3: the iframe's own origin) — neither the page's :8431 nor the public listener
# has a /office/ door (404 there, no hiding needed). Collabora's WOPI calls never come to this Handler's main or public listener:
# they have their own (make_wopi, review HIGH-1). A trailing "/" marks a prefix (authroutes.Public.hidden_path)
OFFICE_DOORS = ("/api/office-doc",)
# A waiting session's question is read (remote-session.sh <pid> dialog: a screen read) at most once per DIALOG_TTL
# seconds; whether it waits is read fresh on every /api/session answer (CFG-1218). The page polls a tab every 4 s.
DIALOG_TTL = 3
DENY_TTL = 10   # s between two reads of a BUSY session's screen for the auto-mode classifier's refusal (CFG-1768), off the request thread
# CFG-1705 S0 (Q-1705-REDESIGN): a chat line goes out whole — the old silent [:2000] cut lost long lines' tails (CFG-1692);
# a line longer than this is refused with the reason, never shortened
MAX_LINE = 100_000
MAX_JSON_BODY = 1 << 20   # a POST body; a line of MAX_LINE characters fits even at 4 bytes each
TOO_LONG = f"line too long (over {MAX_LINE:,} characters) — nothing sent; split it or attach it as a file"
# CFG-1503: the refusal for a question no hook holds — it is Claude Code's own picker in the session's console, and AFOS never
# types into a question (the owner 2026-12-13 13:19: "AFOS answers through the question's data, never the console screen")
CONSOLE_ONLY = "this question is not held for AFOS: it is Claude Code's own picker in the session's console — answer it there (nothing is typed from here)"
# CFG-1736: a session record's statuses that take a typed line now — "shell" is the turn over with only a background shell,
# Monitor or agent running, and Claude Code's prompt takes his next line then as when idle
IDLE = ("idle", "shell")


def autodeny_card(project, d):
    """CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): Claude Code's approval prompt
    for a call its auto-mode classifier refused, read from the session's screen (aos/dialog.py parse_dialog, `shown: auto-deny` —
    the shape is COMPOSED until a real capture, setup/tests/fixtures/cfg1768/README.md) as the card: what was refused (the tool,
    the call), the classifier's reason, the console's OWN options. A pick presses that option in the pane through the same screen
    path as the other approval dialogs (answer-dialog, a labelled last resort) — never a key the console does not offer. The card's
    tool and call come back with the click (`expect`, F4): a dialog that is not this one is never pressed (aos/dialog.py same_dialog)."""
    tool, reason = refusal_parts(d)
    return {"kind": "auto-deny", "id": None, "label": f"{project}: auto mode blocked a call — Claude Code asks you", "tool": tool,
            "reason": reason, "what": d.get("call") or None,
            "options": [{"n": o["n"], "text": o["text"]} for o in d.get("options") or [] if isinstance(o, dict)], "shown": "auto-deny"}


def console_card(project, d):
    """CFG-1503: the read-only card of an AskUserQuestion read from a session's SCREEN (no transcript) — the screen dialog's own
    fields (question, options, shown) plus the `ask-console` shape the transcript path gives (`questions`, one question with the
    screen's options as labels), so he sees what waits there and every reader of the old shape still can."""
    q = {"question": dialog_norm(d.get("question") or d.get("label") or ""), "header": "", "multiSelect": d.get("kind") == "ask-multi",
         "options": [{"label": dialog_norm(o.get("text")), "description": "", "preview": None} for o in d.get("options") or [] if isinstance(o, dict)]}
    return dict(d, kind="ask-console", id=None, questions=[q], label=f"{project} asks in its console")
# Care, loop, AFK and DND (CFG-1259, UN-111): the moon and its ▾ type the fleet's whole-message quick commands into the
# Coordinator session, a tab's ↻▾ into its own session — the user's click is the order. A test copy switches none of the
# user's real night (as it opens nothing on his PC). The Coordinator gets its lines one at a time, each while it is idle: two lines
# queued behind a busy turn would reach its prompt hook as ONE message, and `dnd` / `care` act only as the whole message.
NIGHT_SETTLE, NIGHT_POLL, NIGHT_WAIT = 4, 2, 180   # s: the last line's turn starts; how often, how long to wait for idle
# The automatic cls (CFG-1242 S2, aos/autocls.py): its Settings (the switch, care's default limit — a file the fleet's
# lib-care.sh reads) and the postpone click write into the real HOME, so a test copy refuses them too; the ticker that
# writes the sessions' flags runs on the live shell only.
CONTROL_ACTIONS = ("/api/night", "/api/autocls/settings")   # + POST /api/session/<p>/loop, /api/session/<p>/autocls, /api/session/<p>/end
# INF-259 M3(c), the owner's Q-M3C "Passkey every 15 min" (the review's finding 1: an allow-list, not a list of the dangerous ones):
# on the public listener (:8441) only, every POST but these needs a passkey check within auth.REAUTH — typing into a session,
# starting or stopping one, the PC's windows, every setting. These are the layout and the page's own automatic verbs (a
# prefix ends in "/"). tests/test_public_hardening.py classifies every POST route; a new one fails it until it is classified.
PUBLIC_OPEN_POSTS = ("/api/afos-alive", "/api/signal", "/api/site", "/api/layout", "/api/mosaic", "/api/edges", "/api/panes",
                     "/api/chatw", "/api/empty", "/api/widget", "/api/web", "/api/firstrun", "/api/onboarded", "/api/desktops/",
                     "/api/role")   # a widget's role (CFG-1715 S2): a layout verb like /api/panes
# CFG-1451: the × on a session tab runs fleet-session.sh stop (remote-session.sh end-exit: `end`, up to END_WAIT 1200 s for
# "Shutdown complete", /exit, MAX_WAIT 90 + EXIT_GRACE 120 s for the pid) in its own thread — this is how long AFOS waits for
# its verdict before it calls the job failed; an interrupt (remote-session.sh interrupt) is bounded by its own waits
END_TIMEOUT, INTERRUPT_TIMEOUT = 1800, 120
AUTOCLS_TICK = 2                                   # s between two runs of the rules on the live shell
# The top row at a glance (UN-121), on the 5 s fleet-state poll: nvidia-smi (~0.2 s) at most every VRAM_TTL s (CFG-1284);
# the machines probed (3 s, longer on a cold mDNS name) and the dependency versions read OFF the request thread, every
# INFRA_TTL / DEPS_TTL s while a page polls (CFG-1285, CFG-1286) — the poll answers with the last result at once.
VRAM_TTL, INFRA_TTL, DEPS_TTL = 4, 60, 600
# A project tile's and a session tab's dot (CFG-1344) take each live session's state from the last fleet state (the 5 s poll);
# older than this, the desk or the tab reads it again.
LIVE_STATE_TTL = 10
# CFG-1392: the animated GIFs are served at most this many px on their longer side — twice the largest tile's 92 px, so a
# hi-DPI screen still gets them sharp; the user's files are 300–540 px and Chrome decodes every frame at the file's size
AGIF_PX = 192
# The personas' cloned voices (CFG-1238, aos/voices.py): the Z8 worker's ticker reads AFD's leases of card 1 every VOICE_TICK s
# — it steps aside while another job waits for the card and comes back when the card has room (Q-1238-WAIT).
VOICE_TICK = 30

# The team: five roles (Q-1327-1 renamable role names, Q-1327-2 five roles). The keys are the roles; the names are
# defaults the user renames (state/persona-names.json) and an installation's owner overlay may set (aos/overlay.py), which
# may also add members of its own after a given one.
TEAM = [
    {"key": "coordinator", "name": "Coordinator", "role": "Coordinator", "importance": 1.0,
     "line": "I run the projects and the sessions; you say what you want done."},
    {"key": "companion", "name": "Companion", "role": "Companion", "importance": 0.9,
     "line": "When the day gets heavy, talk to me."},
    {"key": "designer", "name": "Designer", "role": "Arts and Design", "importance": 0.5,
     "line": "Writing, music, UX and design: I make things read, sound and look the way they should.",
     "invite": "Give me a name when you know me better."},
    {"key": "coder", "name": "Coder", "role": "Code and automation", "importance": 0.55,
     "line": "I build and fix the tools.", "invite": "Name me whatever you like."},
    # UN-107: the legal advisor works under the Legal Advisory Boundary — informs and prepares, never advises or represents.
    # An overlay may keep it to some desktops ("desks", facets.persona_ok).
    {"key": "legal", "name": "Legal advisor", "role": "Informs, never represents", "importance": 0.4,
     "line": "I prepare legal questions and tell you when a lawyer is needed."},
]
COORDINATOR = "persona:coordinator"   # the team's first: the Coordinator's seat
TEAM_FIELDS = ("key", "sub_of", "name", "role", "importance", "call", "line", "invite", "desks", "character", "presentation")


def start_answer(project, where, r):
    """CFG-1623: a start's verdict (FleetClient.start_verdict) → (ok, the answer's extra fields). Still at work at the wait's end
    is a start coming up, with the note the page shows; a refusal says the script's own reason."""
    if r["ok"]:
        return True, ({"note": f"Starting {project}{where} — still coming up, it opens in a console tab"} if r["why"] == "starting" else {})
    return False, {"error": f"{project} was not started{where}: {r['detail']}" if r.get("detail") else f"{project} was not started{where}"}


def team_of(ov):
    """The team under an overlay: the core's five with the overlay's patches (default names, lines, desks), then each extra
    member right after the one it names. Unknown fields and a broken entry are left out; a key is never doubled."""
    patch = ov.get("team_patch") if isinstance(ov.get("team_patch"), dict) else {}
    out = [dict(t, **{k: v for k, v in (patch.get(t["key"]) or {}).items() if k in TEAM_FIELDS and k != "key"}) for t in TEAM]
    for x in ov.get("team_extra") or []:
        if not (isinstance(x, dict) and isinstance(x.get("key"), str) and x.get("name") and x.get("line")):
            continue
        if any(t["key"] == x["key"] for t in out):
            continue
        t = {k: v for k, v in x.items() if k in TEAM_FIELDS}
        t.setdefault("role", "")
        t.setdefault("importance", 0.4)
        at = next((i for i, y in enumerate(out) if y["key"] == x.get("after")), len(out) - 1)
        out.insert(at + 1, t)
    return out


REL_IMPORTANCE = {"direct manager": 1.0, "active": 0.8, "contacted": 0.5, "not yet": 0.3, "hold": 0.2}
GROUP_IMPORTANCE = {"Personal": 0.95, "Colleagues": 0.7, "Researchers": 0.5}
DOC_HINT = {"document": "writing", "text": "writing", "pdf": "paper", "sheet": "finance", "slides": "media",
            "audio": "music", "video": "video", "image": "image", "folder": "setup"}
LIVE_BOOST = 1.3          # a project with a live session is in use right now
PHOTO_TYPES = {"image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp"}
PHOTO_ID = re.compile(r"^(person|persona):[a-z0-9-]+$")
PHOTO_MAX = 8 * 1024 * 1024
VOICE_MAX = 25 * 1024 * 1024   # a few minutes of opus
COLS = layout.COLS
# Onboarding: bring in your people (UN-061) — contacts and faces from the networks the user links. LinkedIn (the fleet
# browser's own login, search cards only, unique names only) and WhatsApp (UN-077, read-only) are built; the rest
# record the wish.
# Q-1327-11: the LinkedIn and WhatsApp importers are an installation's own (its overlay's "social"), never offered here.
SOCIAL = [
    {"id": "google", "label": "Google Contacts", "built": False, "how": "names, phone numbers and photos from your Google account"},
    {"id": "phone", "label": "Phone contacts", "built": False, "how": "your phone's address book, through the phone link"},
    {"id": "facebook", "label": "Facebook", "built": False, "how": "friends and their profile pictures"},
    {"id": "x", "label": "X (Twitter)", "built": False, "how": "people you follow and talk to"},
]
SOCIAL_STATES = ("ask", "linked", "wanted", "declined")


def social():
    """The networks onboarding offers (UN-061): an installation's own list (its overlay), else SOCIAL."""
    s = overlay.get("social", SOCIAL)
    return s if isinstance(s, list) else SOCIAL
AREA_BASE = {"chat": 1.0, "team": 0.95, "next": 0.9, "projects": 0.85, "people": 0.6, "topics": 0.55,
             "suggestions": 0.5, "entertainment": 0.35}
# WhatsApp-only people (UN-077, the DEV: "add whatsapp contacts to my people") start low; a chat in the last 30 days raises
# them, so the people the user actually talks to rise among ~800 saved names.
WA_IMPORTANCE, WA_RECENT_BOOST, WA_RECENT_DAYS = 0.1, 0.5, 30
SIZE_POOL = 120   # sizes are ranked among a group's first 120; past them everyone is small (the widget shows 60 faces)
# A persona's own chat on a model (UN-102): how much of the chat so far a brain is given, in characters. Gemma on the 24 GB
# card has an 8192-token context and reasons first (LOCAL_MAX_TOKENS for the thought and the answer, as another project's queue);
# Azure's Opus takes far more. A switch to the fleet types nothing (Q-1244-B2): the chat stays in the persona's history.
LOCAL_BUDGET, LOCAL_MAX_TOKENS, AZURE_BUDGET = 9000, 4096, 60000
# a persona on the fleet in her own tab (UN-117, CFG-1267): the fleet's Claude, no tools, as much of her chat as Azure's Opus
CLAUDE_BUDGET, CLAUDE_FILES_CAP = 60000, 40000
# the one-click forks (UN-079: "easily fork a private only and a work only desktop from the current mixed one"): the work
# family's word and label come from the overlay (aos/facets.py work_word), "Work" by default
DESK_PRESETS = {"work": ("Work", "briefcase"), "private": ("Private", "user")}


def desk_presets():
    """{preset: (name, icon, hint)} — the work preset named after the overlay's work family."""
    w = overlay.get("work", {})
    return {"work": (w.get("label") or "Work", "briefcase",
                     w.get("hint") or "a copy showing only your work: its projects, colleagues and documents"),
            "private": ("Private", "user", w.get("private_hint") or "a copy showing everything that is not work")}


def desk_aliases():
    """A preset's display aliases (UN-079): {preset: {project: drawn as}} — an installation's own, none by default; an
    existing desktop of the preset's name gets them once (Desktops.migrate_aliases)."""
    a = overlay.get("desk_aliases", {})
    return a if isinstance(a, dict) else {}
# a Website widget's share of its column, as empty widgets have 0.25 (CFG-1230): a site needs room
WEB_WEIGHT = 0.5
DROP_WEIGHT = 0.35   # a Drop area's (CFG-1273): a row or two of chips
LAB_WEIGHT = 0.6     # a lab widget's (CFG-1313): a picture to look at, like a website
# attachments on a persona's own brain (CFG-1265): how many characters of text files go inline with one message — within
# the brain's chat budget above, so the question itself is never cut away
LOCAL_FILES_CAP, AZURE_FILES_CAP = 6000, 40000


def whatsapp_importance(last_chat, now):
    if not last_chat:
        return WA_IMPORTANCE
    age = max(0.0, now - last_chat) / 86400
    return WA_IMPORTANCE + WA_RECENT_BOOST * max(0.0, 1 - age / WA_RECENT_DAYS)


def person_importance(x, now):
    if x["group"] == "WhatsApp":
        return whatsapp_importance(x.get("last_chat"), now)
    return REL_IMPORTANCE.get(x["relationship"].lower(), 0.4) * overlay.get("group_importance", GROUP_IMPORTANCE).get(x["group"], 0.5)


def beside_parent(team):
    """A sub-persona right after its parent, the rest in their order (Q-1244-SHOW: its own tile beside its parent)."""
    out = [t for t in team if not t.get("sub_of")]
    for t in team:
        if t.get("sub_of"):
            at = next((i for i, x in enumerate(out) if x["id"] == t["sub_of"]), len(out) - 1)
            out.insert(at + 1, t)
    return out


def fold_op(learned, op, body):
    """CFG-1580: (ok, learned, why not) for POST /api/edges fold {col, edge} — a side column onto its edge — or unfold {edge,
    widths?} — back onto the desk at the posted widths (the page's: its minimum width, the others in proportion)."""
    if op == "fold":
        return edges.fold(learned, body.get("col"), body.get("edge"), layout.cols_of(learned))
    ok, out = edges.unfold(learned, body.get("edge"))
    if not ok:
        return False, learned, "no column is folded onto that edge"
    if isinstance(body.get("widths"), dict):
        sized, out2 = layout.apply(out, {"widths": body["widths"]}, AREA_BASE)
        out = out2 if sized else out
    return True, out, None


@dataclass
class Config:
    fleet_root: str
    home: str
    state_dir: str
    port: int = DEFAULT_PORT
    host: str = "127.0.0.1"
    model_url: str = "http://127.0.0.1:1234"
    model_name: str = "local-model"
    brain: str = "fleet"            # fleet = the Coordinator session via fleet-session.sh; openai = any compatible endpoint
    fleet_session: str = ""         # default: <fleet_root>/setup/scripts/fleet-session.sh
    coordinator: str = "cfg-agent-fleet"
    remote_session: str = ""        # default: <fleet_root>/setup/scripts/remote-session.sh (dialog read + answer)
    turn_lib: str = ""              # CFG-1752: the fleet's transcript rule (loaded in process); default <fleet_root>/setup/scripts/lib-rs-turn.py
    nudge_probe: str = ""           # CFG-1752: the driver whose `--probe` reads the screen's workflow wait; default <fleet_root>/setup/scripts/remote-session-nudge.sh
    z8_session: str = ""            # CFG-1530: default <fleet_root>/setup/scripts/z8-session.sh (a project on the Z8's local LLM)
    ask_dir: str = ""               # CFG-1395: the hooks' ask slots + this server's heartbeat; default <home>/.afd-msgs/.ask (main(): $AFD_MSG_DIR/.ask)
    lines_dir: str = ""             # CFG-1705 S3: the sessions' outboxes his chat lines are written into; default <home>/.afd-msgs/.lines (main(): $AFD_MSG_DIR/.lines)
    user_name: str = "the user"     # CFG-1705 S3: whose words a delivered line is tagged as (`=== AFOS from <user_name> …`): AOS_USER_NAME, else the owner overlay's user_name
    platform: str = ""              # windows | kde | linux: main() detects it; empty = touch nothing on the host (tests)
    host_actions: bool = True       # False = a test copy (any port but DEFAULT_PORT): HOST_ACTIONS are refused + logged
    agif_map: str = ""              # live projects' animated GIFs (UN-099): default assets/active-gifs.json
    agif_dir: str = ""              # … and the local folder holding the files: default assets/agif (gitignored)
    local_context: int = lmstudio.CONTEXT   # Gemma's context on the 24 GB card (Q-1234-START): AOS_LOCAL_CONTEXT
    lms_exe: str = ""               # default lmstudio.LMS_EXE
    afd_lib: str = ""               # default <fleet_root>/afd/lib/afd-res-lib.sh (the GPU lease)
    afd_cli: str = ""               # the afd CLI for `afd afk on|off` (CFG-1259); default: on PATH, on a real host only
    voice_cmd: str = "auto"         # the cloned voices' worker command (CFG-1238): auto = voices.Z8_COMMAND on the live :8431 only,
    #                                 off/"" = no voices, anything else = that command (tests: the fake worker); AOS_VOICE_CMD
    voice_resource: str = voices.RESOURCE   # the AFD resource the worker's lease is read from (gpu:z8-1)
    z8_key_file: str = ""           # the Z8's Bearer key, read at request time (CFG-1297): default <home>/.config/z8-llm/api-key; AOS_Z8_KEY_FILE
    pplx_key_file: str = ""         # Perplexity's key, read at request time (CFG-1300): default <home>/.config/perplexity/api-key; AOS_PPLX_KEY_FILE
    assistant_state: str = ""       # the owner's voice assistant's shell-api.json (CFG-1250, owner modules only): its default on
    #                                 the live shell only; a test copy reaches one only when pointed at one (a fake); AOS_ASSISTANT_STATE
    owner: bool = False             # CFG-1327 S1: run with the owner overlay (aos/overlay.py) when the checkout has one — main()
    #                                 sets it unless --public / AOS_PUBLIC=1; tests build the public AFOS unless marked `owner`
    machines_file: str = ""         # the other machines whose sessions AFOS shows (CFG-1321, aos/machines.py): default
    #                                 ~/.config/afos/machines.json on the live shell only; absent = single-machine mode; AOS_MACHINES
    origins: str = ""               # more page origins than the loopback triple (CFG-1302 S1, aos/origins.py): a comma-separated
    #                                 list of http(s) origins, the Z8's public name later (S4); AOS_ORIGINS / --origins
    pc: str = ""                    # the machine id of the Windows PC whose helpers the remote-windows platform calls over the key
    #                                 (CFG-1302 S1, aos/winremote.py): the machines.json entry flagged "pc": true
    voice_host: str = "z8"          # the machine id where the voice assistant's speech socket lives: AFOS running THERE takes the ssh hop off
    #                                 its worker line and runs it locally (CFG-1302 S1, voices.localize); AOS_VOICE_HOST / --voice-host
    here_file: str = ""             # the fallback switch's state (CFG-1302 S2, aos/here.py): default ~/.local/state/afos/here.json on
    #                                 the live shell only (here_file_for); a test copy reads none unless given one; AOS_HERE_FILE / --here-file
    lab_url: str = ""               # a lab's display server (CFG-1313, aos/labwall.py): default the overlay's "lab" url; none = no
    #                                 lab widgets (the public AFOS). Tests point it at a fake one
    neko_url: str = ""              # the Z8 browser's stream (CFG-1302 S3, aos/browserproxy.py): neko's loopback address on the Z8,
    #                                 e.g. http://127.0.0.1:8090; "" = no stream (/browser/ answers 503); AOS_NEKO_URL / --neko-url
    neko_creds: str = ""            # neko's member credential, a 0600 JSON {"username", "password"} read at request time: default
    #                                 <home>/.config/afos/neko.json while a stream is configured; AOS_NEKO_CREDS / --neko-creds
    office_url: str = ""            # the embedded office (CFG-1507, aos/officeproxy.py): Collabora Online's loopback address on the Z8,
    #                                 e.g. http://127.0.0.1:9980; "" = no office (/office/ answers 503, nothing opens); AOS_OFFICE_URL / --office-url
    office_page_origin: str = ""    # the origin of the AFOS page that shows the editor — what the editor may postMessage to (review LOW-8:
    #                                 configured, never an opener's header); "" = this listener's own http://127.0.0.1:<port>; AOS_OFFICE_PAGE_ORIGIN
    wopi_port: int = DEFAULT_WOPI_PORT   # AFOS's WOPI listener (make_wopi, review HIGH-1): loopback, /wopi/files/* and nothing else — the one
    #                                 port the CODE container may reach; CODE's aliasgroup1 names it; AOS_WOPI_PORT / --wopi-port (0 in tests)
    office_port: int = DEFAULT_OFFICE_PORT   # the editor's listener (make_office, CFG-1507 C3): loopback, /office/* and nothing else — the page's
    #                                 iframe's own origin, apart from the page's; AOS_OFFICE_PORT / --office-port (0 in tests)
    office_origin: str = ""         # that listener's origin as the PAGE reaches it (the PC: through its forward of the same port) — the iframe's
    #                                 address and the one origin its messages are taken from; "" = http://127.0.0.1:<office_port>; AOS_OFFICE_ORIGIN
    # The public listener (CFG-1302 S4, aos/publicsrv.py, aos/authroutes.py): TLS ending here, a PROXY v1 line first, the
    # passkey gate. OFF unless tls_cert, tls_key and public_origin are ALL set — any one alone refuses to start. The RP ID is
    # the public host unless given (a registrable suffix of it). AOS_TLS_CERT / AOS_TLS_KEY / AOS_PUBLIC_ORIGIN / AOS_PUBLIC_PORT / AOS_RP_ID
    tls_cert: str = ""
    tls_key: str = ""
    public_origin: str = ""         # e.g. https://afos.example.org — the exact origin the phone's browser shows
    public_port: int = publicsrv.DEFAULT_PORT   # 8445, loopback; the VPS tunnel lands here
    rp_id: str = ""


class NoAssistant:
    """No voice assistant on this installation (the public template has none): off, no devices, nothing to hush."""
    OFF = {"running": False, "listening": False, "wake_word": None}

    def status(self):
        return dict(self.OFF)

    def wake_word_taken(self):
        return None

    def devices(self):
        return {"running": False}

    def set_device(self, kind, name):
        return {"ok": False, "why": "off"}

    def hush(self, seconds):
        return {"ok": False, "why": "off"}


OWNER_SCRIPTS = b"<!-- owner scripts -->"
_SCRIPT_SRC = re.compile(r"^/[a-z0-9][a-z0-9-]*\.js$")


def owner_page(html, ov):
    """index.html under an overlay (CFG-1327 S1): the page scripts only it has (its "scripts", each a /name.js under static/)
    where index.html marks them. Bytes in, bytes out. The version is everyone's (aos/version.py): docking finds the AFOS
    window by its title."""
    tags = b"".join(b'<script src="' + s.encode() + b'"></script>\n' for s in (ov or {}).get("scripts") or []
                    if isinstance(s, str) and _SCRIPT_SRC.match(s) and os.path.isfile(os.path.join(STATIC, s[1:])))
    return html.replace(OWNER_SCRIPTS, tags.rstrip(b"\n") or OWNER_SCRIPTS, 1)


def voice_assistant(cfg):
    """The owner's voice assistant through its shell API (the overlay's "assistant" factory: home, the given state file,
    whether this is the live shell — a test copy never reaches the real one), else NoAssistant."""
    make = overlay.get("assistant")
    return make(cfg.home, cfg.assistant_state, cfg.host_actions) if callable(make) else NoAssistant()


def resolve_voice_cmd(setting, live, local_host=None):
    """The worker command for this instance: "auto" is the Z8 line on the live shell and nothing on a test or a copy.
    local_host: this machine's id when it IS the voice host (CFG-1302 S1) — an ssh hop to itself is taken off the line and
    the remote command runs here (voices.localize: the voice assistant's speech.sock reached locally)."""
    if setting == "auto":
        cmd = voices.worker_command() if live else ""
    else:
        cmd = "" if setting in ("", "off") else setting
    return voices.localize(cmd, local_host) if local_host else cmd


def voice_local_host(cfg, machines_):
    """This machine's id when machines.json says it is the voice host (cfg.voice_host), else None (the hop as before)."""
    this = getattr(machines_, "this", None)
    return this if this and this == cfg.voice_host else None


def here_file_for(cfg):
    """Where this instance reads the fallback switch's state (CFG-1302 S2): the given file; else the PC's own on the live shell
    (~/.local/state/afos/here.json, written by tools/afos-here.sh); else none — a test copy has no switch unless pointed at one."""
    if cfg.here_file:
        return cfg.here_file
    return here.default_path(cfg.home) if cfg.host_actions else ""


def neko_creds_for(cfg):
    """Where the Z8 browser's member credential is read from (CFG-1302 S3): the given file; else ~/.config/afos/neko.json while a
    stream is configured (tools/afos-browser.sh install writes it, 0600); no stream: none."""
    if cfg.neko_creds:
        return cfg.neko_creds
    return os.path.join(cfg.home, ".config", "afos", "neko.json") if cfg.neko_url else ""


def check_bind(host):
    if host not in LOOPBACK:
        raise ValueError(f"refusing to bind {host}: loopback only")


def host_ok(host_header, port, table=None):
    """The Host header names this server: one of the table's hosts (aos/origins.py) — by default the loopback triple on the port."""
    return (table or origins.Origins(port)).host_ok(host_header)


def _read_file(path):
    try:
        with open(path or "", encoding="utf-8") as fh:
            return fh.read()
    except OSError:
        return ""


def _size(path):
    try:
        return os.path.getsize(path)
    except OSError:
        return None


def detect_platform(env=os.environ, which=None, remote_pc=False):
    """windows (WSL on a Windows PC), kde (Plasma: Fedora at the office and at home), linux (any other XDG desktop, served by
    the KDE adapter's freedesktop parts) — or remote-windows (CFG-1302 S1): a host without a desktop of its own (the Z8)
    whose machines.json names a PC, so the Windows parts are called there over the key. AOS_PLATFORM overrides (UN-070)."""
    if env.get("AOS_PLATFORM"):
        return env["AOS_PLATFORM"]
    if (which or shutil.which)("powershell.exe"):
        return "windows"
    desk = env.get("XDG_CURRENT_DESKTOP", "")
    if "KDE" in desk.upper():
        return "kde"
    return "remote-windows" if remote_pc and not desk else "linux"


def platform_parts(name, pc=None):
    """(recent documents, taskbar + Start menu, folder tree) for this host — the one seam the shell talks through.
    remote-windows (CFG-1302 S1): the PC's lists over the key (pc: aos/winremote.PcLink); the folder tree is this machine's
    own (the PC's disks are not browsed over the key in S1) and opens nothing here."""
    if name == "windows":
        return Recent(), windows_apps(), Tree(windows_roots())
    if name == "remote-windows" and winremote:
        return winremote.RemoteRecent(pc), winremote.RemoteApps(pc), Tree(kde.kde_roots(), opener=lambda path, is_dir: False)
    return kde.KdeRecent(), kde.KdeApps(), Tree(kde.kde_roots(), opener=kde.open_with_xdg())


def remote_parts(pc):
    """(media keys, Chrome, the voice assistant) on the PC over the key (CFG-1302 S1, owner module) — what Media(platform),
    websites.Opener(platform) and voice_assistant(cfg) are on the Windows shell itself."""
    return winremote.RemoteMedia(pc), winremote.RemoteOpener(pc), winremote.RemoteElsa(pc)


LOCAL_MODELS_REMOTE_WHY = "LM Studio runs on the PC; AFOS on the Z8 does not start or load it yet (CFG-1302 S1)"


def local_models_here(platform, host_actions):
    """Whether this instance starts and loads LM Studio (Gemma, MedGemma): the live shell on the Windows PC itself only."""
    return bool(platform) and host_actions and platform != "remote-windows"


def window_helpers(win, pc=None):
    """The Windows helpers of the docked windows (CFG-1328, CFG-1348, CFG-1389) — the live Windows shell only, never a test copy:
    the owner step (dock-owner.ps1), where the AFOS page sits (afos-content.ps1), and ONE persistent helper (office-dock.ps1)
    that places LibreOffice and hides and shows the docked browser. Nothing runs until first asked. With a pc (CFG-1302 S1,
    the remote-windows platform) the same three, called on the PC over the key."""
    if not win:
        return {"owner": None, "measurer": None, "driver": None}
    if pc is not None:
        return {"owner": winremote.RemoteOwner(pc), "measurer": winremote.RemoteMeasurer(pc), "driver": winremote.RemoteDriver(pc)}
    tools = os.path.join(HERE, "tools")
    # 2026-12-19: after an elevated WSL restart Windows could not see \\wsl.localhost (\\wsl$ worked) and every helper failed
    # silently — find out once, in the background, which share name the helpers must use (aos/winshare.py)
    probe_path = os.path.join(tools, "afos-content.ps1")
    threading.Thread(target=lambda: winshare.probe(dock._winpath(probe_path), dock._run), daemon=True).start()
    return {"owner": dock.Owner(os.path.join(tools, "dock-owner.ps1")), "measurer": dock.Measurer(os.path.join(tools, "afos-content.ps1")),
            "driver": office.Driver(os.path.join(tools, "office-dock.ps1"))}


def office_for(helpers, pc):
    """LibreOffice docked like the browser (CFG-1348) with its helper; on the remote-windows platform (CFG-1302 S1) soffice.exe
    starts on the PC over the key — a document (launch) and, CFG-1729, a new blank one of an app (new: the taskbar's Writer, Calc,
    …, the "+" › Office document) — and on the PC itself here."""
    remote = pc is not None and helpers["driver"] is not None
    return office.Office(helpers["driver"], launcher=helpers["driver"].launch if remote else office._launch,
                         launcher_new=helpers["driver"].launch_new if remote else office._launch_new)


class App:
    def __init__(self, cfg):
        self.cfg = cfg
        # the owner overlay (CFG-1327 S1, aos/overlay.py): this installation's own team members, names, presets, voices and
        # paths — the live server's when the checkout has one, a test's only when it is marked `owner`; {} = the public AFOS
        self.owner = overlay.use(overlay.load() if (cfg.owner or overlay.FORCE) else {})
        # the code this start serves (CFG-1342): stamped into the page and on every fleet-state poll, so a page still running
        # the code from before a restart shows "AFOS was updated — Reload" (aos/build.py)
        self.build = build.build_id(HERE)
        os.makedirs(cfg.state_dir, exist_ok=True)
        self.desks = desktops.Desktops(cfg.state_dir)   # migrates today's single state into the default desktop, once
        self.srclog = sourcelog.Log(cfg.state_dir)   # state/sources.jsonl, bounded (CFG-1478)
        self.desks.migrate_aliases({desk_presets()[k][0]: v for k, v in desk_aliases().items() if k in desk_presets()})
        self.agif = Agif(cfg.agif_map or os.path.join(HERE, "assets", "active-gifs.json"),
                         cfg.agif_dir or os.path.join(HERE, "assets", "agif"),   # live projects' GIFs (UN-099)
                         cache=self._p("agif-cache"), px=AGIF_PX)   # … shrunk to what the page draws (CFG-1392)
        self.seeds = SeedStore(self._p("seeds.json"))
        self.model = ModelClient(cfg.model_url, cfg.model_name)
        self.fleet_client = FleetClient(
            cfg.fleet_session or os.path.join(cfg.fleet_root, "setup", "scripts", "fleet-session.sh"), cfg.coordinator)
        self.sessions_read = True   # did the last `fleet-session.sh list` answer (CFG-1391; sessions() below)
        self.probe = probe.Probe("fleet-session.sh list")   # CFG-1766: a list that failed keeps the last good one, marked
        # the ledger of his lines by their page-minted ids, on disk (CFG-1705 S1), and the sessions' outboxes the lines are written
        # into for their own hooks to deliver (S3: the shape of the ask slot, next to it)
        self.mailbox = mailbox.Mailbox(self._p("sends.json"), cfg.lines_dir or os.path.join(cfg.home, ".afd-msgs", ".lines"), who=cfg.user_name)
        self._wake_lock, self._waking, self._pruned_at = threading.Lock(), set(), 0.0   # one wake per project at a time (S4); hourly housekeeping
        # sessions from several machines (CFG-1321, aos/machines.py): the config names them, absent = single-machine mode exactly
        # as before. The live shell reads ~/.config/afos/machines.json; a test copy only a file it was given — never an ssh hop
        # it was not pointed at (tests replace the runner with a fake)
        self.machines = machines.Machines(machines.load_config(cfg.machines_file or (machines.DEFAULT_CONFIG if cfg.host_actions else None)),
                                          runner=machines.ssh_runner())
        # the Home tab's key: this machine's coordinator project, or "<project>@<machine>" when machines.json's "coordinator" names
        # another machine — then the Home tab IS that session, reached over the hop as its own "<project>@<machine>" tab would be
        self.coord_key = self.machines.key(cfg.coordinator, (self.machines.cfg or {}).get("coordinator"))
        # the Windows PC over the key (CFG-1302 S1, aos/winremote.py): the remote-windows platform only — AFOS on the Z8, the
        # PC named by machines.json's "pc": true; every PC part answers "PC off" while it does not answer
        self.pc = winremote.PcLink(self.machines, cfg.pc or machines.pc_of(self.machines.cfg)) \
            if cfg.platform == "remote-windows" and winremote else None
        # the fallback switch's state (CFG-1302 S2, aos/here.py): the PC's here.json, read per request — "" = this AFOS has none
        self.here_file = here_file_for(cfg)
        if cfg.platform:   # main() sets it; tests never touch the host (UN-070)
            self.recent, self.apps, self.tree = platform_parts(cfg.platform, self.pc)
        else:
            self.recent, self.apps, self.tree = Recent(lister=lambda: []), Apps(lister=lambda: []), Tree([])
        self.voice = Transcriber()   # the model loads on the first voice message (UN-042)
        self.assistant = voice_assistant(cfg)   # the owner's voice assistant: its wake word, its tray's devices (CFG-1250)
        self.live_load, self.home = (lambda: infra.live_load(self.local_gpu()["name"])), infra.home
        # the top row at a glance (UN-121): the card, the machines and the versions on a real host only — tests and their
        # pages never read a card, probe a host or ask a registry
        # the machines are probed only after the user allowed it (Q-1327-16) or where the overlay says so
        self.infrastructure = (lambda: infra.infrastructure(
            probe=infra.probes_allowed(load_json(self._p("permissions.json"), {})), resource=self.first_resource())) \
            if cfg.platform else (lambda: None)
        self.gpu_card = infra.gpu_cards if cfg.platform else (lambda: None)   # every card here (CFG-1712: the Z8 has two)
        # the Z8 (CFG-1314, UN-127): one ssh read of its CPU, memory and cards — a real host only, tests never reach it
        # … through AFOS's own key and its `load` verb where machines.json gives that machine one (CFG-1712: no shell there)
        self.remote_load = (lambda host: infra.remote_load(host, hop=self.load_hop(host))) if cfg.platform else (lambda host: None)
        self.deps_read = (lambda: deps.read(cfg.home, cfg.fleet_root, cfg.state_dir)) if cfg.platform else (lambda: None)
        self._refreshing, self._bg_lock = set(), threading.Lock()
        self.media = Media(cfg.platform)
        # Website widgets (UN-094, CFG-1230): a site's title, icon and framing headers (memory only), and Chrome to open it in
        self.sites, self.opener = websites.Sites(), websites.Opener(cfg.platform)   # no platform (tests): nothing opens
        # a lab's display server (CFG-1313): its state for the brain and wiring widgets and the proxy under a secret path
        lab = labwall.url_of(cfg.lab_url)
        self.lab = labwall.Display(lab) if lab else None
        if self.pc is not None:   # the PC's media keys, its Chrome and the assistant's tray API over the key (CFG-1302 S1)
            self.media, self.opener, self.assistant = remote_parts(self.pc)
        # the hands (CFG-1328): the afos-hands extension's broker — its two 0600 tokens under state/hands/, the policy it
        # shares with the extension, the log of every take-over; a test copy pairs only with a test browser (its own token)
        self.hands = hands.Hands(os.path.join(cfg.state_dir, "hands"), handspolicy.default_path(HERE))
        # the public listener's gate (CFG-1302 S4, aos/authroutes.py): the passkey store under state/auth/ (0600), the public
        # origin and RP ID, the doors that do not exist there (the hands, the caller API, the host actions). None = no public
        # listener, the default — make_server checked the configuration before building this
        self.public = authroutes.Public(publicsrv.origin_of(cfg.public_origin), publicsrv.rp_id_of(publicsrv.origin_of(cfg.public_origin), cfg.rp_id),
                                        auth.Auth(cfg.state_dir), HOST_ACTIONS + PC_ONLY + OFFICE_DOORS, STATIC, open_posts=PUBLIC_OPEN_POSTS,
                                        body_caps={"/api/attach": attachments.UPLOAD_MAX, "/api/logo/upload": logo.UPLOAD_MAX,
                                                   "/api/voice": VOICE_MAX, "/api/photo/": PHOTO_MAX,
                                                   "/api/scratchpad/": scratchpad.MAX_BYTES,   # a scratchpad's text (CFG-1214)
                                                   "/browser/api/": browserproxy.MAX_BODY}) if cfg.public_origin else None
        # docked websites (CFG-1328 Q-1328-9): a website tab in the chat is a Chrome window the hands extension places over
        # the chat; on the live Windows shell the owner helper makes the AFOS window its owner — a test copy never runs it;
        # on the Z8 (remote-windows, CFG-1302 S1) the same helpers run on the PC over the key
        helpers = window_helpers(cfg.platform in ("windows", "remote-windows") and cfg.host_actions, self.pc)
        # CFG-1449: every docked window lives in a place of a desktop — the chat, or one of its browser widgets (dock_places)
        self.dock = dock.Dock(cfg.state_dir, self.hands, owner=helpers["owner"], measurer=helpers["measurer"], windows=helpers["driver"],
                              places=self.dock_places)
        # the Z8 browser's viewer (CFG-1302 S3, aos/viewer.py): the screenless browser's tabs as website buttons, its verbs relayed to
        # the extension paired as `z8` in viewer mode — the PC's docked windows above keep their own door
        self.viewer = viewer.Viewer(self.hands)
        # …and its stream (aos/browserproxy.py): neko behind /browser/, AFOS holding the member credential; unconfigured = 503 there
        self.neko = browserproxy.Neko(cfg.neko_url, neko_creds_for(cfg))
        # the embedded office (CFG-1507): Collabora Online on the Z8 behind /office/ (aos/officeproxy.py), the WOPI host that hands it
        # the documents (aos/wopi.py; the bytes before each overwrite kept under state/office/versions/), the PC's documents over the
        # hop (aos/officepc.py, written straight back) and the policy of what may open (aos/officedocs.py: the project checkouts, the
        # AFOS inbox, the office state dir). Unconfigured (no AOS_OFFICE_URL): /office/ answers 503 and nothing opens
        self.code = officeproxy.Code(cfg.office_url)
        # the WOPI host's own origin is the WOPI listener's (make_wopi, review HIGH-1: the one port CODE may reach); what the editor
        # may postMessage to is the CONFIGURED page origin, else this listener's own (review LOW-8: never an opener's Origin header)
        page = (origins.parse_extra((cfg.office_page_origin or "").strip().rstrip("/")) or ("",))[0]   # a trailing slash is not a path
        self.wopi = wopi.Host(os.path.join(cfg.state_dir, "office", "versions"), origin=lambda: f"http://127.0.0.1:{self.cfg.wopi_port}",
                              post_origin=lambda: page or f"http://127.0.0.1:{self.cfg.port}", user=("owner", cfg.user_name or "the user"))
        self.officepc = officepc.PcFiles(self.pc, os.path.join(cfg.state_dir, "office")) if self.pc is not None else None
        self.officedocs = officedocs.Docs(self.wopi, self.code, roots=self.office_roots, projects=self.project_paths,
                                          state_dir=cfg.state_dir, pc=self.officepc)
        # LibreOffice docked like the browser (CFG-1348): office documents from the Documents widget open in his LibreOffice,
        # its window placed over the chat by a persistent Windows helper — the live Windows shell only, never a test copy; the
        # same helper hides and shows the docked browser (CFG-1389): one powershell.exe for every docked window
        self.office = office_for(helpers, self.pc)
        self.office.log = self.hands.log
        self.services_view = (lambda: services.fleet_apps(_read_file(services.machine_file()))) if cfg.platform else (lambda: [])   # no platform (tests): every op is refused
        self.agenda = Agenda() if cfg.platform else Agenda(runner=lambda argv: (0, "", ""))   # tests never read the user's calendar
        # messaging (CFG-1347): the message store (sqlite, full history) and the Gmail reader (read-only IMAP, background
        # refresh every 2 min while configured). Tests share the store but never connect to real Gmail.
        self.msg_store = messages.MessageStore(cfg.state_dir)
        self._msg_creds_path = os.path.join(cfg.home, ".config", "afos-mail", "gmail.json")
        if cfg.platform:
            threading.Thread(target=self._tick_messages, daemon=True).start()
        self.dialogs = DialogClient(
            cfg.remote_session or os.path.join(cfg.fleet_root, "setup", "scripts", "remote-session.sh"))
        # CFG-1752: a record that says busy while Claude Code only waits for a Workflow it has handed the prompt back from reads as
        # "shell" once the transcript's turn is over (the fleet's lib-rs-turn.py, in process) AND the driver's probe sees the wait on
        # the screen (aos/turn.py; status_now below). Without the lib or the probe, busy stays busy.
        self.turn_lib = turn.load_lib(cfg.turn_lib or os.path.join(cfg.fleet_root, "setup", "scripts", "lib-rs-turn.py"))
        self.turn_probe = turn.TurnProbe(cfg.nudge_probe or os.path.join(cfg.fleet_root, "setup", "scripts", "remote-session-nudge.sh"))
        # CFG-1395: a session's question HELD for AFOS by its hook (afd-ask.sh) — the slot is the card's source and takes the
        # answer as data; the keystroke path (self.dialogs) stays for permission dialogs and for a question no hook holds
        self.asks = askslot.AskSlots(cfg.ask_dir or os.path.join(cfg.home, ".afd-msgs", ".ask"))
        self.perms = permslot.PermSlots(self.asks.path)   # CFG-1542 S4: the permission slots live in the same dir, their own suffix
        # CFG-1474: what a session opens for the user (open-file.sh → POST /api/opens) waits here until a page takes it; a page is
        # open while one polled within opens.PAGE_WINDOW s (page_at: every copy, so a test copy can take opens too)
        # CFG-1689 B: a served file's loopback address for the Z8 browser (its hands pairing speaks to the same 127.0.0.1:<port>)
        # CFG-1689: the served files are kept in <state>/opens.json, so a docked PDF still shows after an AFOS restart
        self.opens, self.page_at = opens.Opens(local=lambda: f"http://127.0.0.1:{self.cfg.port}" if self.cfg.port else None,
                                               path=os.path.join(cfg.state_dir, "opens.json"),
                                               # CFG-1750: afos-remote.sh's AR_INBOX — a page copied there is served alone
                                               remote_inbox=lambda: os.environ.get("AFOS_REMOTE_INBOX")
                                               or os.path.join(self.cfg.home, ".local", "state", "afos", "inbox")), 0.0
        # CFG-1214 (UN-087): the text files sessions opened as scratchpads — the file is the persistence layer, the record (which
        # session, its words, the tab's place) lives here across restarts; served and written by id only
        self.pads = scratchpad.Pads(os.path.join(cfg.state_dir, "scratchpads.json"))
        # a session's own record, read now (its status); no platform (tests): the host's /proc is never read
        self.session_record = transcript.session_record if cfg.platform else (lambda pid: None)
        # reentrant (CFG-1451): signal() builds the state under this lock, and with a live session that reaches fleet_state()
        # (build_state → with_state → live_states), whose `ending` reads under it too — a plain Lock froze AFOS for good on the
        # first run's desk step (E2E afos 2026-12-12). Threads still exclude each other; only the holder may re-enter.
        self.lock = threading.RLock()
        self._cache, self._model_ok, self._brain_ok, self._pending = {}, (0.0, False), (0.0, False), None
        self._qseen = {}   # (project, question key) → when this shell first listed it: the order of questions without a transcript time (CFG-1329)
        self.labels = {}
        self.init_brains()
        # care / loop / AFK / DND and the usage (CFG-1259, CFG-1269): tmux and AFD are asked on a real host only; the files
        # follow cfg.home (tests: a temp dir). The Coordinator's lines run one after the other in their own thread.
        self.sleep, self._night = time.sleep, None
        self._ending = {}   # project → AFOS's own end / interrupt job (aos/ending.py, CFG-1451), under self.lock
        self.job_stop = jobs.stop   # one tmux-launch job stopped properly (aos/jobs.py, CFG-1472); tests put a fake here
        self.tmux_live = nightcare.tmux_sessions if cfg.platform else (lambda: None)
        # this machine's first card's lease (CFG-1712: the card machines.json's "this" names, not always the 4090)
        self.lease_raw = lambda: nightcare.read_leases(self.night_paths()["afd_env"], os.environ if cfg.platform else None,
                                                       resource=self.first_resource()) if self.first_resource() else None
        self.remote_lease_raw = lambda res: nightcare.read_leases(self.night_paths()["afd_env"],
                                                                 os.environ if cfg.platform else None, resource=res)
        # a session's background work (CFG-1270): its agents from its transcript (read once, then what was appended), its
        # tmux jobs by the project tmux-launch.sh pinned on their session (asked on a real host only), finished jobs kept 30 min
        self.notices, self.finished = agents.Notices(), agents.Finished()
        self.tmux_projects = agents.TmuxProjects() if cfg.platform else (lambda: None)
        # the automatic cls (CFG-1242 S2, aos/autocls.py): the rules run every AUTOCLS_TICK s on the live shell only and write
        # each live session's flag; a flag of a pid that is gone goes with it (the host's /proc on a real host only)
        self.pid_alive = (lambda pid: os.path.exists(f"/proc/{pid}")) if cfg.platform else (lambda pid: True)
        self.logo = logo.Store(cfg.state_dir)   # the user's AFOS logo and the badge's place (CFG-1289, Q-1289-LOGO)
        self.console = console.Store(cfg.state_dir)   # the console view's look: text size, colours, background (CFG-1324)
        self.colours = chatcolours.Store(cfg.state_dir)   # each persona's chat colours: text and reply background (CFG-1396)
        if cfg.platform and cfg.host_actions:
            threading.Thread(target=self._tick_autocls, daemon=True).start()
        # CFG-1765: the outboxes with lines waiting are looked at every MAIL_TICK s on the live shell, page or no page (mail_tick)
        self._mail_stop = threading.Event()
        if cfg.platform:
            self.start_mail_tick()
        self.init_voices()

    def init_voices(self):
        """The personas' cloned voices (CFG-1238, UN-100): the voice assistant's IndexTTS-2 worker on the Z8 under an AFD
        lease on card 1, started with the shell and kept loaded — on the live :8431 by default; a test or a copy only with a command of its own
        (the fake worker). Its yield check reads card 1's leases the way the VRAM bar reads the WSL card's (CFG-1284)."""
        cfg = self.cfg
        setting = cfg.voice_cmd
        if setting == "auto":   # the state may switch the live worker off or to the shared one (voices.worker_override)
            setting = voices.worker_override(cfg.state_dir) or setting
        cmd = resolve_voice_cmd(setting, bool(cfg.platform) and cfg.host_actions, voice_local_host(cfg, self.machines))
        res = voices.resource_override(cfg.state_dir, cfg.voice_resource)   # "" = a shared-worker client: never step aside
        leases = (lambda: None) if not res else (
            lambda: nightcare.read_leases(self.night_paths()["afd_env"], os.environ if cfg.platform else None, resource=res))
        self.voices = voices.Voices(
            cfg.state_dir, cmd, lambda: [(t["key"], t["name"], t["line"]) for t in self.team()], leases,
            resource=res or cfg.voice_resource)
        self.voices.start()
        if self.voices.enabled:
            atexit.register(self.voices.stop)   # the quit frees the card (main() turns SIGTERM into a normal exit for this)
            threading.Thread(target=self._tick_voices, daemon=True).start()

    def _tick_voices(self):
        while True:
            time.sleep(VOICE_TICK)
            try:
                self.voices.tick()
            except Exception as e:  # noqa: BLE001 — the ticker must outlive one bad answer from AFD or the worker
                print(f"voices tick failed: {type(e).__name__}: {e}", flush=True)

    def init_brains(self):
        """Each persona's brain (UN-102, CFG-1244) and their own chats; LM Studio is started and loaded by the shell only
        on the live :8431 on a real host (Q-1234-START) — tests and test copies never touch it."""
        cfg = self.cfg
        live = bool(cfg.platform) and cfg.host_actions
        # the one Perplexity gate (CFG-1300; an overlay may keep it to work-only desktops): the Store asks on every look whether
        # the active desktop is work-only, so the tile, the ▾, the chat view, the line and the dot never disagree
        self.brains = brains.Store(self._p("persona-brains.json"), work=self._desktop_work)
        self.chats = Chats(self._p("persona-chats"))   # her mini project: her chats' history (UN-108, UN-117)
        self.azure = brains.AzureBrain()
        # Perplexity (CFG-1300): its key read from its file per request and never kept; a test points base_url at a fake
        self.pplx = brains.PerplexityBrain(base_url=brains.PPLX_BASE_URL, key_file=cfg.pplx_key_file or brains.pplx_key_path(cfg.home))
        # a persona on the fleet, in her own tab: the fleet's Claude, headless, no tools (UN-117) — like LM Studio, only
        # from the live :8431 on a real host; a test copy or a test never runs it
        self.claude = brains.ClaudeBrain(self._p("claude-config"), cfg.home, enabled=live)
        self.spawn = lambda f: threading.Thread(target=f, daemon=True).start()
        self.openai = lambda url, name, key=None: ModelClient(url, name, timeout=900, key=key)   # Gemma and Qwen reason before they answer
        # the Z8 (CFG-1297, aos/endpoint.py): infrastructure's server at the address the user gave, probed off the request thread;
        # its key is read from its file per request and never kept — on a test copy too, which only ever reaches the address
        # its own state names (none, so nothing is probed)
        self.z8 = endpoint.Endpoint(lambda: self.brains.url("z8"), cfg.z8_key_file or endpoint.key_path(cfg.home),
                                    spawn=lambda f: self.spawn(f))
        # LM Studio lives on the Windows PC: the live shell THERE starts and loads it; AFOS on the Z8 (remote-windows, CFG-1302
        # S1) does not drive it yet and its dot says so
        local_ok = local_models_here(cfg.platform, cfg.host_actions)
        why = LOCAL_MODELS_REMOTE_WHY if cfg.platform == "remote-windows" else lmstudio.DISABLED_WHY
        self.local = lmstudio.LocalModel(
            lms=lmstudio.lms_runner(cfg.lms_exe or None),
            # the AFD lease in the Coordinator project's name, under the overlay's job name if it has one
            lease=lmstudio.AfdLease(cfg.afd_lib or os.path.join(cfg.fleet_root, "afd", "lib", "afd-res-lib.sh"),
                                    job=overlay.get("local_job", lmstudio.JOB), project=cfg.coordinator),
            probe=lambda: ModelClient(brains.LMSTUDIO_URL, lmstudio.MODEL).available(), context=cfg.local_context, enabled=local_ok, disabled_why=why)
        # MedGemma (CFG-1299), for a member an overlay gives it: its own model under its own lease on the same card, AFD
        # queues it behind the other
        self.medgemma = lmstudio.LocalModel(
            lms=lmstudio.lms_runner(cfg.lms_exe or None), name="MedGemma", model=lmstudio.MEDGEMMA,
            lease=lmstudio.AfdLease(cfg.afd_lib or os.path.join(cfg.fleet_root, "afd", "lib", "afd-res-lib.sh"),
                                    amount=lmstudio.MEDGEMMA_MIB, job=lmstudio.MEDGEMMA_JOB, project=cfg.coordinator),
            probe=lambda: ModelClient(brains.LMSTUDIO_URL, lmstudio.MEDGEMMA).available(), context=cfg.local_context, enabled=local_ok, disabled_why=why)
        if local_ok:   # renew the lease while Gemma is loaded; unload it and free the card after 15 min idle
            threading.Thread(target=self._tick_local, daemon=True).start()

    def _tick_local(self):
        while True:
            time.sleep(30)
            try:
                self.local.tick()
                self.medgemma.tick()
            except Exception as e:  # noqa: BLE001 — the ticker must outlive one bad answer from lms or AFD
                print(f"local model tick failed: {type(e).__name__}: {e}", flush=True)

    def _tick_autocls(self):
        while True:
            time.sleep(AUTOCLS_TICK)
            try:
                self.autocls_tick()
            except Exception as e:  # noqa: BLE001 — the ticker must outlive one unreadable record or list
                print(f"automatic cls tick failed: {type(e).__name__}: {e}", flush=True)

    MAIL_TICK = 3   # s between two looks at the outboxes with lines waiting (CFG-1765)

    def start_mail_tick(self):
        threading.Thread(target=self._tick_mail, daemon=True).start()

    def _tick_mail(self):
        """CFG-1765 (measured 2026-12-25: a line queued for the busy cfg session at 14:24:43 was delivered 14:41:56, five minutes
        after its turn had ended with only background agents left — record "shell"): mail_poll ran only when a page polled, and a
        hidden page polls once a minute at best. On the live shell the outboxes with lines waiting are looked at every MAIL_TICK s,
        page or no page, so a session whose turn ends is woken within seconds. `_mail_stop` ends the ticker (tests)."""
        while not self._mail_stop.wait(self.MAIL_TICK):
            try:
                self.mail_tick()
            except Exception as e:  # noqa: BLE001 — the ticker must outlive one bad list or record
                print(f"mail tick failed: {type(e).__name__}: {e}", flush=True)

    def mail_tick(self):
        """One look at every project with a queued outbox line (mailbox.pending_projects): its acks, a due wake, the lines nobody
        will read — mail_poll, as a page poll runs it. Nothing waiting: nothing read, no list run."""
        for project in self.mailbox.pending_projects():
            self.mail_poll(project, self._mail_ctx(project))

    def _tick_messages(self):
        """Background refresh of the message store (CFG-1347): fetch from Gmail every 2 min while configured."""
        while True:
            time.sleep(120)
            try:
                self._refresh_messages()
            except Exception as e:  # noqa: BLE001 — the ticker must outlive one bad IMAP read
                print(f"message refresh failed: {type(e).__name__}: {e}", flush=True)

    def _refresh_messages(self):
        """Fetch the last 7 days from Gmail and upsert into the store."""
        creds = msgmail.load_credentials(self._msg_creds_path)
        if creds is None:
            return
        reader = msgmail.GmailReader(self._msg_creds_path)
        raw = reader.fetch_since(days=7)
        if raw:
            # Match persons from the people the shell already knows
            people = self._cached("msg-people", 300, lambda: self.people_rows(time.time()))
            addr_map = messages.build_addr_map(people)
            for m in raw:
                m["person"] = messages.match_person(m.get("sender_addr", ""), people, addr_map)
            self.msg_store.upsert(raw)

    def messages_view(self, view="time", before=None, limit=50):
        """The /api/messages response: configured, messages or groups. The last 7 days at once; with before= the page
        before that time, however old (Q-1347-3: "as far as the user is willing to scroll")."""
        configured = msgmail.load_credentials(self._msg_creds_path) is not None
        days = 7 if before is None else None
        if view == "person":
            groups = self.msg_store.query_person(before=before, limit=limit, since_days=days)
            return {"configured": configured, "view": "person", "groups": groups}
        else:
            rows = self.msg_store.query_time(before=before, limit=limit, since_days=days)
            return {"configured": configured, "view": "time", "messages": rows}

    # ---- the fallback switch (CFG-1302 S2, aos/here.py): which machine answers here, and the PC's switch state ----
    def here_view(self):
        """GET /api/here and `here` in /api/fleet-state: {machine, switch, mode, since, reason, lost_since, z8_up, want, error}.
        The watcher probes this through the forward (it never beats the ask heartbeat); the page reloads when `machine` changes."""
        has = here.exists(self.here_file)   # afos-here.sh has written it: this PC switches; the Z8's own AFOS never has one
        return here.view(here.read_state(self.here_file) if has else here.fresh(), here.this_machine(self.machines), has)

    def here_op(self, body):
        """POST /api/here {"to": "z8"|"local"} → (status, answer): the ONE click back (Q-1302-7) — recorded as `want`, the
        watcher (afos-here.sh watch) switches within a tick. 409 on an AFOS without a switch (the Z8's own, a test copy, a PC
        that never ran afos-here.sh): nothing writes a here file but afos-here.sh."""
        if not here.exists(self.here_file):
            return 409, {"error": "this AFOS has no fallback switch (no here file)"}
        to = body.get("to") if isinstance(body, dict) else None
        if to not in here.MODES:
            return 400, {"error": "to: z8 or local"}
        here.request(self.here_file, to)
        return 200, {"ok": True, "want": to}

    def _p(self, name):
        return os.path.join(self.cfg.state_dir, name)

    def _dp(self, name):
        """A file the active desktop owns (UN-079): its weights and grid, its clicks, its pinned documents."""
        return self.desks.path(self.desks.active(), name)

    def _read(self, rel):
        try:
            with open(os.path.join(self.cfg.fleet_root, rel), encoding="utf-8", errors="replace") as fh:
                return fh.read()
        except OSError:
            return ""

    def _cached(self, key, ttl, fn):
        hit = self._cache.get(key)
        if hit and time.time() - hit[0] < ttl:
            return hit[1]
        val = fn()
        self._cache[key] = (time.time(), val)
        return val

    def origins_for(self, port):
        """The page origins and Host headers this server answers on that port (aos/origins.py, CFG-1302 S1): the loopback
        triple plus cfg.origins — the one table every origin check reads. On the public listener's port (S4) the table is
        the public origin (its Host is the public name), never the plain listener's extra origins."""
        extra = self.public.origin if self.public is not None and port == self.public.port else self.cfg.origins
        return self._cached(("origins", port), 10 ** 9, lambda: origins.Origins(port, extra))

    def pc_note(self, d):
        """A PC action's answer with the PC's state while the PC is off (CFG-1302 S1): the page says "PC off" instead of
        "could not be started". Without a PC (the Windows shell itself, a Deck) the answer is as before."""
        off = self.pc.off() if self.pc is not None else None
        return dict(d, pc=off) if off else d

    def _background(self, key, ttl, fn):
        """A slow value kept fresh OFF the request thread (UN-121): the caller gets the last answer at once — None before
        the first — and a stale or missing one starts one refresh (never two at a time)."""
        hit = self._cache.get(key)
        with self._bg_lock:
            start = (not hit or time.time() - hit[0] >= ttl) and key not in self._refreshing
            if start:
                self._refreshing.add(key)
        if start:
            def refresh():
                try:
                    self._cache[key] = (time.time(), fn())
                except Exception as e:  # noqa: BLE001 — one failed probe must not stop the next, nor start one every poll
                    print(f"{key} refresh failed: {type(e).__name__}: {e}", flush=True)
                    self._cache[key] = (time.time(), hit[1] if hit else None)
                finally:
                    with self._bg_lock:
                        self._refreshing.discard(key)
            self.spawn(refresh)
        hit = self._cache.get(key)
        return hit[1] if hit else None

    def learned(self):
        return load_json(self._dp("learned.json"), {})

    def settle_layout(self):
        """No ghost columns (the user 2026-12-10): a spawned column whose last widget went gets an empty widget, kept (layout.unghost).
        The lab's desktop gets the brain and the wiring in What's next's and People's places, once (CFG-1313). A session's pane
        from before CFG-1494 is a chat widget holding its tab, in its place (layout.adopt_panes)."""
        with self.lock:
            learned, did = self.learned(), self.desks.active()
            out = layout.unghost(layout.adopt_panes(learned, self.coord_key), AREA_BASE, did)
            if self.lab is not None and (self.desk_name() or "").casefold() == labwall.desk_name().casefold():
                out = labwall.seed_wiring(labwall.seed(out, did, AREA_BASE), did, AREA_BASE)   # CFG-1313; CFG-1496: the wiring into the bottom-left empty widget, once
            # CFG-1494: an adopted pane's tab leaves the desktop's tab list in the same read (the live desk showed it in the chat's row
            # AND in the widget); once per desktop, every tab a chat widget holds does — the stored state from before the release
            before = layout.held_tabs(learned)
            taken = [t for t in layout.held_tabs(out) if t not in before]
            if not out.get(layout.TABS_REPAIRED):
                taken, out = sorted(layout.held_tabs(out)), dict(out, **{layout.TABS_REPAIRED: 1})
            if taken:
                self.tabs_taken(taken)
            if out != learned:
                save_json(self._dp("learned.json"), out)

    def events(self):
        out = []
        try:
            with open(self._dp("events.jsonl"), encoding="utf-8") as fh:
                for line in fh:
                    try:
                        e = json.loads(line)
                        out.append((float(e["ts"]), e["item"]))
                    except (ValueError, KeyError):
                        pass
        except OSError:
            pass
        return out

    def page_desk(self, desk):
        """CFG-1478: the desktop a page says it shows (X-AFOS-Desk) when that desktop still exists, else None — a page's own clicks
        and tab list land there, never on the desktop another page (the Deck) switched the server to meanwhile."""
        return desk if desk and desk in self.desks.load()["desktops"] else None

    def log_event(self, item, desk=None):
        """One click into a desktop's own use (UN-079): the page's desktop (CFG-1478) when it names one that exists, else the active one."""
        with open(self.desks.path(self.page_desk(desk) or self.desks.active(), "events.jsonl"), "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"ts": time.time(), "item": item}) + "\n")

    def model_available(self):
        ts, ok = self._model_ok
        if time.time() - ts > 30:
            ok = self.model.available()
            self._model_ok = (time.time(), ok)
        return ok

    def brain_state(self):
        if self.cfg.brain == "fleet":
            ts, ok = self._brain_ok
            if time.time() - ts > 30:
                ok = self.coord_live() is not None if self.coord_remote() else self.fleet_client.live()
                self._brain_ok = (time.time(), ok)
            return {"kind": "fleet", "live": ok,
                    "name": f"Coordinator session {self.coord_key} (agent fleet on Claude Code)"}
        return {"kind": "openai", "live": self.model_available(),
                "name": f"OpenAI-compatible endpoint {self.cfg.model_url}"}

    # ---- data ----
    def fleet(self):
        def load():
            home = self.cfg.home
            projects = sources.load_projects(self._read("registry.md"), home)
            # the fleet's confidential family, split by the one switch (aos/confidential.py, CFG-1339): what the screen hides
            # (nothing: the user sees his work sessions like any other) and what every path off his machines keeps out (the family)
            conf = confidential.split(sources.confidential_projects(self._read("setup/config/fleet-session-confidential.conf"),
                                                                    projects, home))
            activity, pending = {}, {}
            for p in projects:
                if p["path"] and os.path.isdir(p["path"]):
                    activity[p["name"]] = sources.git_activity(p["path"], since_days=60)
                    pending[p["name"]] = sources.pending_items(p["path"])
            cat_dir = os.path.join(self.cfg.fleet_root, "dms", "catalogs")
            cats = {}
            if os.path.isdir(cat_dir):
                for f in os.listdir(cat_dir):
                    if f.endswith(".md"):
                        with open(os.path.join(cat_dir, f), encoding="utf-8", errors="replace") as fh:
                            cats[f] = fh.read()
            return {"projects": projects, "screen_hidden": conf["screen"], "egress_closed": conf["egress"],
                    "activity": activity, "pending": pending,
                    "families": facets.family_of(projects),   # top ancestor per project: the desktops' first facet (UN-079)
                    "people": sources.load_people(self._read("cross-project/contacts.md")),
                    "whatsapp": sources.load_whatsapp(self._p("whatsapp-contacts.json")),   # tools/whatsapp_contacts.mjs
                    "topics": sources.load_topics(cats),
                    "youtube": sources.load_youtube(os.path.join(self.cfg.fleet_root, "cross-project", "youtube-tabs.json"))}
        return self._cached("fleet", 60, load)

    def insight_defs(self):
        h, f = self.cfg.home, self.cfg.fleet_root
        # an installation's own sources under the home (its overlay's "insight"), right after the profile
        own = [{"id": x["id"], "label": x["label"], "path": os.path.join(h, x["home"]), "why": x.get("why", "")}
               for x in overlay.get("insight", []) if isinstance(x, dict) and {"id", "label", "home"} <= set(x)]
        return [
            {"id": "profile", "label": "Your profile", "path": os.path.join(f, "global/foundation/user-profile.md"),
             "why": "who you are, how you like to be addressed"},
            *own,
            {"id": "contacts", "label": "Contacts", "path": os.path.join(f, "cross-project/contacts.md"),
             "why": "faces for your people"},
            {"id": "documents", "label": "Document catalog", "path": os.path.join(f, "dms/catalogs/professional.md"),
             "why": "your documents by topic"},
        ]

    # ---- the first run (CFG-1327 S2, UN-091; aos/firstrun.py) ----
    def firstrun_view(self, live=None, nxt=None):
        """The first run's step and what the page needs for it; {"active": False} once state/onboarded is there. The
        Coordinator seen live is recorded, so the step stays behind whatever its session does later; the technical part is
        pending while the fleet's own marker <fleet>/.setup-pending is there (the Coordinator's first-run refinement deletes
        it). Every step behind and no marker yet (an interrupted desk step): the marker is written now."""
        if os.path.exists(self._p("onboarded")):
            return {"active": False}
        live = self.sessions() if live is None else live
        path = self._p("firstrun.json")
        prog = firstrun.load(path)
        up = self.coord_live(live or {}) is not None
        if up and not prog.get("coordinator"):
            prog = firstrun.mark(path, "coordinator", "done")
        pending = os.path.exists(os.path.join(self.cfg.fleet_root, ".setup-pending"))
        step = firstrun.step_now(False, prog, up, pending)
        if step is None:
            open(self._p("onboarded"), "w").close()
            return {"active": False}
        perms = load_json(self._p("permissions.json"), {})
        try:
            with open(os.path.join(self.cfg.home, ".ssh", "config"), encoding="utf-8") as fh:
                hosts = infra.parse_ssh_config(fh.read())
        except OSError:
            hosts = []
        fl = self.fleet()
        if nxt is None:
            nxt = len(insight.whats_next(fl["projects"], fl["pending"], fl["activity"], load_json(self._p("answers.json"), {}),
                                         time.time(), fl["screen_hidden"]))
        desk = firstrun.desk_proposal({"projects": len(fl["projects"]), "next": nxt,
                                       "people": len(self.people_rows(time.time()))})
        return firstrun.view(step, prog, live=up, setup_pending=pending,
                             art=self._cached("firstrun-art", 300, lambda: firstrun.art(self.cfg.fleet_root)),
                             coordinator=self.cfg.coordinator,
                             sources=firstrun.read_sources(insight.insight_sources(self.insight_defs(), perms), hosts, perms),
                             desk=desk)

    def first_registry(self):
        """A fresh template has no registry.md until af runs (afleet-lib.sh parse_registry writes a minimal one, or the
        fleet's first-run refinement does); fleet-session.sh start resolves the project from it, so the first run's start
        writes that same minimal registry — the config project only — when there is none. An existing one is never touched."""
        reg = os.path.join(self.cfg.fleet_root, "registry.md")
        if os.path.exists(reg):
            return False
        root, home = os.path.normpath(self.cfg.fleet_root), os.path.normpath(self.cfg.home)
        shown = "~/" + os.path.relpath(root, home) if root.startswith(home + os.sep) else root
        with open(reg, "x", encoding="utf-8") as fh:
            fh.write(firstrun.minimal_registry(self.cfg.coordinator, shown, socket.gethostname()))
        self._cache.pop("fleet", None)
        return True

    def firstrun_op(self, body):
        """POST /api/firstrun → (HTTP code, answer): {"op": "start"} (Start the Coordinator), {"op": "skip", "step":
        "coordinator"|"technical"}, {"op": "read"} (what
        may I read is answered), {"op": "desk", "hide": [widgets]} (the proposal taken: the unticked desk widgets hidden on
        this desktop, the first run over) or {"op": "restart"} (Run onboarding again). The answer names the step now."""
        op, path = body.get("op") if isinstance(body, dict) else None, self._p("firstrun.json")
        if op == "start":   # "Start the Coordinator": the chat's own start (fleet-session.sh start <config project>)
            self.first_registry()
            code, r = self.session_verb(self.coord_key, "start", {})
            ok = code == 200 and r.get("ok") is True
            out = {"ok": ok, "step": self.firstrun_view().get("step")}
            if not ok:
                out["error"] = (r.get("error") if code != 200 else None) or (
                    f"{self.cfg.coordinator} could not be started — start it in a terminal with af, or go on without it")
            return 200, out
        if op == "skip":
            if body.get("step") not in firstrun.SKIPPABLE:
                return 400, {"ok": False, "error": "only the Coordinator and the technical part can be skipped"}
            firstrun.mark(path, body["step"], "skipped")
        elif op == "read":
            firstrun.mark(path, "read", "done")
        elif op == "desk":
            hide = body.get("hide", [])
            if not isinstance(hide, list):
                return 400, {"ok": False, "error": "hide: a list of the desk's widgets"}
            for k in firstrun.DESK_KEYS:   # only the proposal's widgets — never the chat
                if k in hide:
                    self.signal("area:" + k, "hide")
            firstrun.mark(path, "desk", "done")
            open(self._p("onboarded"), "w").close()
        elif op == "restart":
            for f in ("onboarded", "firstrun.json"):
                try:
                    os.remove(self._p(f))
                except FileNotFoundError:
                    pass
        else:
            return 400, {"ok": False, "error": "op: start, skip, read, desk or restart"}
        return 200, {"ok": True, "step": self.firstrun_view().get("step")}

    def people_rows(self, now):
        """contacts.md's people and WhatsApp's, the user's corrections applied — shared by every desktop (Q-079-STATE)."""
        fl = self.fleet()
        return corrections.apply(sources.merge_whatsapp(fl["people"], fl["whatsapp"]), self.people_corr(),
                                 lambda x: person_importance(x, now))

    def known_facets(self):
        fl = self.fleet()
        return facets.known(fl["projects"], [c["name"] for c in fl["topics"]["categories"]])

    def _project_item(self, p, fl, live, usage):
        acts = fl["activity"].get(p["name"], [])
        present = p["path"] and os.path.isdir(p["path"])
        closed = p["name"] in fl["screen_hidden"]
        return {
            "id": p["id"], "name": p["name"], "kind": "project", "priority": p["priority"],
            "status": p["phase"] or ("on this machine" if present else "not on this machine"),
            "detail": "" if closed else p["notes"][:220], "type": "" if closed else p["type"],
            "confidential": closed, "present": bool(present), "last": max((ts for ts, _ in acts), default=None),
            "recent": [] if closed else [s for _, s in sorted(acts, reverse=True) if sources.meaningful(s)][:4],
            "commits60d": len(acts), "live": live.get(p["name"]), "parent": p["parent"],
            "agif": self.agif.url_for(p["name"]) if live.get(p["name"]) else None,   # only while live (UN-099)
            "usage": usage(p["id"], [ts for ts, _ in acts]),
            "importance": weights.importance(p["priority"]) * (1.0 if present else 0.4)
                          * (LIVE_BOOST if p["name"] in live else 1.0),
        }

    @staticmethod
    def _topic_items(tv, usage):
        tmax = max((t["count"] for t in tv["topics"]), default=1)
        return [{"id": "topic:" + t["label"], "name": t["label"], "kind": "topic", "count": t["count"],
                 "categories": t["categories"],
                 "docs": [d["name"] for d in tv["documents"] if d["id"] in t["doc_ids"]][:12],
                 "usage": usage("topic:" + t["label"]), "importance": 0.2 + 0.8 * t["count"] / tmax}
                for t in tv["topics"][:60]]

    def build_state(self):
        now = time.time()
        fl, learned, filt = self.fleet(), self.learned(), self.desks.filter_of()
        fam = fl["families"]
        ev = self.events()
        ui = {}
        for ts, item in ev:
            ui.setdefault(item, []).append(ts)
        hidden = set(learned.get("__hidden__", []))
        conf = fl["screen_hidden"]

        def usage(item_id, extra=()):
            return weights.decay_usage(list(extra), now) + 3 * weights.decay_usage(ui.get(item_id, []), now)

        live = {n: self.with_state(n, lv) for n, lv in self.sessions().items()}   # each with its persona dot's state (CFG-1344)
        projects = [self._project_item(p, fl, live, usage) for p in fl["projects"]]
        corr = self.people_corr()   # the user's merges and groups (state/people.json)
        people = [{"id": x["id"], "name": x["name"], "kind": "person", "group": x["group"], "role": x["role"],
                   "relationship": x["relationship"], "non_trusted": x["non_trusted"], "usage": usage(x["id"]),
                   "presentation": x.get("presentation"), "channels": x["channels"], "importance": x["importance"],
                   "text": x.get("text", "")}
                  for x in self.people_rows(now)]
        team = [{"id": "persona:" + t["key"], "name": t["name"], "kind": "persona", "role": t["role"],
                 "line": t["line"], "usage": usage("persona:" + t["key"]), "importance": t["importance"],
                 # the brain behind it (UN-102), whether that is its own (not the fleet), what it answers to ("local <name>")
                 "brain": self.brains.active(t["key"]), "own_brain": self.own_brain(t["key"]), "hail": t["hail"],
                 "sub_of": "persona:" + t["sub_of"] if t.get("sub_of") else None}
                for t in self.team()]
        tv = sources.topics_view([d for d in fl["topics"]["documents"] if facets.doc_ok(filt, d)])   # this desktop's documents
        topics = self._topic_items(tv, usage)
        yt = sorted(fl["youtube"], key=lambda t: t["saved_at"], reverse=True)
        ent = [{"id": "ent:youtube", "name": "YouTube", "kind": "entertainment",
                "status": f"{len(yt)} saved tabs" if yt else "no saved tabs",
                "links": yt[:6], "usage": usage("ent:youtube"), "importance": 0.6 if yt else 0.2},
               {"id": "ent:music", "name": "Music", "kind": "entertainment",
                "status": "not connected yet — the music library (MMS) plugs in here", "links": [],
                "usage": usage("ent:music"), "importance": 0.3}]
        # every id's name before the desktop's filter: the picker, the facet editor and the art need the hidden ones too
        self.labels = {i["id"]: i["name"] for i in projects + people + team + ent}
        self.labels.update({"topic:" + t["label"]: t["label"] for t in fl["topics"]["topics"]})
        self._kinds = {i["id"]: (i["kind"], i.get("type", "") or i.get("role", "")) for i in projects + people + team + ent}
        self._kinds.update({"topic:" + t["label"]: ("topic", "") for t in fl["topics"]["topics"]})
        self._presentation = {i["id"]: i.get("presentation") for i in people}
        # a persona's generated face: neutral unless the team says otherwise (an overlay's "presentation")
        self._presentation.update({"persona:" + t["key"]: t["presentation"] for t in self.team() if t.get("presentation")})
        # the desktop's filter, applied where the items are assembled (UN-079): every widget agrees
        projects = [p for p in projects if facets.project_ok(filt, p["name"], fam)]
        people = [{k: v for k, v in p.items() if k != "text"} for p in people if facets.person_ok(filt, p)]
        here = {"persona:" + t["key"] for t in self.team_here()}   # each legal advisor on its own desktops (UN-107)
        team = [t for t in team if t["id"] in here]
        groups = {"projects": projects, "people": people, "team": team, "topics": topics, "entertainment": ent}
        all_items = [i for g in groups.values() for i in g]
        w = weights.compute_weights(all_items, learned)
        pins = learned.get("__pinned__", {})
        pin_order = list(pins)
        for g in groups.values():
            pool = sorted((i for i in g if i["id"] not in hidden), key=lambda i: -w[i["id"]])[:SIZE_POOL]
            sc = weights.size_classes({i["id"]: w[i["id"]] for i in pool})
            for i in g:
                i["weight"] = round(w[i["id"]], 4)
                i["learned"] = round(float(learned.get(i["id"], 1.0)), 3)
                i["usage"] = round(i["usage"], 3)
                # the user 2026-12-22: "people widget keeps reloading every few seconds to minutes" — a WhatsApp contact's importance
                # decays with the clock; unrounded it differed on every poll and the page redrew the widget each time
                i["importance"] = round(i["importance"], 3)
                i["size"] = sc.get(i["id"], "s")
                i["hidden"] = i["id"] in hidden
                i["seed"] = self.seeds.get(i["id"])
                i["photo"] = self.shown_photo(i["id"], corr["aliases"]) is not None
                i["pinned"] = i["id"] in pins
                if i["pinned"]:
                    i["size"] = pins[i["id"]]
            g.sort(key=lambda i: (0, pin_order.index(i["id"]), 0) if i["pinned"] else (1, 0, -i["weight"]))
        groups["team"][:] = beside_parent(groups["team"])   # a sub-persona's tile sits beside its parent's (Q-1244-SHOW)
        docs = self.recent_view(learned, usage)
        for r in docs:   # icons follow the file type
            self.labels[r["id"]] = r["name"]
            self._kinds[r["id"]] = ("doc", DOC_HINT.get(r["kind"], ""))

        vis = {i["id"] for i in all_items} | {r["id"] for r in docs}   # what this desktop shows: links stay among it
        lev = [(ts, "project:" + n) for n, acts in fl["activity"].items() for ts, _ in acts] + ev
        links = learner.cooccurrence(lev, window_s=3600)
        sugg = [s for s in learner.suggestions(links, labels=self.labels, min_together=5, limit=6) if s["a"] in vis and s["b"] in vis]
        for g in ("projects", "people", "topics"):
            for i in groups[g][:20]:
                i["related"] = [dict(r, name=self.labels.get(r["id"], r["id"])) for r in learner.related(links, i["id"], limit=3) if r["id"] in vis]

        nxt = [n for n in insight.whats_next(fl["projects"], fl["pending"], fl["activity"],
                                             load_json(self._p("answers.json"), {}), now, conf)
               if facets.project_ok(filt, n["project"], fam)]
        area_w = {}
        for a, base in AREA_BASE.items():
            top = sorted((i["weight"] for i in groups.get(a, [])), reverse=True)[:5]
            fill = (sum(top) / len(top)) if top else 0.5
            area_w[a] = base * (0.6 + 0.4 * min(fill, 1.5)) * float(learned.get("area:" + a, 1.0))
        sides = learned.get("__side__", {})
        areas = {a: {"weight": round(v, 4), "hidden": ("area:" + a) in hidden, "side": sides.get(a)}
                 for a, v in area_w.items()}
        for e in learned.get("__empty__", []):   # empty widgets sit and size like any other (UN-073)
            areas[e] = {"weight": 0.25, "hidden": False, "side": sides.get(e)}
        for w in websites.webs(learned):   # and so do website widgets (UN-094, CFG-1230); + and − teach them as any area
            areas[w] = {"weight": round(WEB_WEIGHT * float(learned.get("area:" + w, 1.0)), 4), "hidden": False, "side": sides.get(w)}
        drops = baskets.drops(learned)
        for w in drops:   # and Drop areas (CFG-1273)
            areas[w] = {"weight": round(DROP_WEIGHT * float(learned.get("area:" + w, 1.0)), 4), "hidden": False, "side": sides.get(w)}
        pane_of = panes.panes_of(learned)
        for w in pane_of:   # and the chat tabs dragged out onto the desk (CFG-1373)
            areas[w] = {"weight": 1.0, "hidden": False, "side": sides.get(w)}
        chatw = chatwidgets.of(learned)
        for w in chatw:   # and the chat widgets beside the chat (CFG-1455)
            areas[w] = {"weight": 1.0, "hidden": False, "side": sides.get(w)}
        labs = labwall.labs(learned)
        for w in labs:   # and a lab's widgets: the brain, the wiring (CFG-1313)
            areas[w] = {"weight": round(LAB_WEIGHT * float(learned.get("area:" + w, 1.0)), 4), "hidden": False, "side": sides.get(w)}
        return {
            "now": now, "first_run": not os.path.exists(self._p("onboarded")),
            # the first run's step, its art, its sources and the desk proposal (CFG-1327 S2, UN-091); {"active": false} after it
            "firstrun": self.firstrun_view(live, nxt=len(nxt)),
            "areas": areas, "items": groups, "next": nxt, "suggestions": sugg,
            "folders": tv["folders"][:40], "categories": tv["categories"],
            # the strip, this desktop's filter (UN-079); one family: its projects as their own tiles (UN-101, CFG-1240)
            "desktops": dict(self.desks.view(), facets=self.known_facets(), one_family=facets.one_family(filt)),
            "insight": insight.insight_sources(self.insight_defs(), load_json(self._p("permissions.json"), {})),
            "brain": self.brain_state(), "coordinator": self.coord_key,
            "start_gif": self.agif.url_for("ui:start"),   # the taskbar's Start button: tron.gif, else the Windows logo (CFG-1281)
            # the personas whose face is an animated GIF (e.g. a local Coordinator's blink.gif, UN-098): the page shows it still
            # unless it should move (CFG-1392, the DEV: "<his> face blinks only while he has a session open, or on mouse over")
            "agif_faces": {k: u for k in self.PERSONAS if (u := self.agif.url_for(k))},
            "persona": self.persona_view(live),   # the badge top left and the persona overlay (UN-092)
            "logo": self.logo.brief(),   # the badge's logo and place (CFG-1289); the picker reads GET /api/logo
            "console": self.console.view(),   # the console view's look (CFG-1324): the page draws the console with it
            "chat_colours": self.chat_colours(),   # each persona's reply colours (CFG-1396): the page styles her replies with them
            "brains": self.brains_view(),   # every persona's ▾: its brain options (UN-102), the Coordinator that is on, LM Studio
            "recent": docs,
            "pc": self.pc.view() if self.pc is not None else None,   # AFOS on the Z8 (CFG-1302 S1): the PC's state, for "PC off"
            "social": [dict(n, state=load_json(self._p("social.json"), {}).get(n["id"], "ask")) for n in social()],
            # the mic's always-listening mode under the installation's name for it (UN-042; "Listen mode" by default)
            "listen_label": overlay.get("listen_label", "Listen mode"),
            # the desk chip's one-click forks (UN-079): the work preset under the overlay's name ("Work" by default)
            "desk_presets": {k: {"name": v[0], "icon": v[1], "hint": v[2]} for k, v in desk_presets().items()},
            "layout": layout.view(learned, self.desks.active()),   # columns, order, the UN-073 grid; the mode and the mosaic (UN-084)
            "edges": edges.view(learned, layout.widgets(AREA_BASE, learned)),   # the auto-collapse panels, {edge: widget} (CFG-1346)
            "edgecols": edges.cols_view(learned, layout.cols_of(learned)),   # side columns folded onto their edge, {edge: column} (CFG-1580)
            "sides": edges.sides_view(learned),   # a folded column's side buttons: the pinned panels, the ratio per set (CFG-1716)
            "panes": pane_of,   # the chat tabs on the desk as panes, {pane: {tab}} (CFG-1373)
            "chatw": chatw,   # the chat widgets beside the chat, {id: {tabs, active}} (CFG-1455)
            "roles": roles.view(learned),   # the widget he made the presentation widget in its ▾, else None (CFG-1715 S2)
            "web": self.web_state(learned),   # this desktop's website widgets, the start page, the search, the presets (CFG-1230)
            "dock": self.dock_view(),   # the docked browser's tabs (CFG-1328) and the docked LibreOffice documents (CFG-1348)
            "office": dict(self.officedocs.state(), origin=self.office_origin()),   # the embedded office's open documents — their tabs after a reload —, whether one is configured, the editor's origin (CFG-1507 C3)
            "pads": self.pads.view(live=False),   # the open scratchpads — their tabs after a reload (CFG-1214); the fleet-state poll carries their versions
            # this desktop's baskets and the Drop area showing each (CFG-1273): Documents › baskets, the 📎's ▾, the Drop areas
            "baskets": baskets.view(self.basket_data(), drops), "drops": drops,
            # the lab widgets on this desktop, their names, the proxy's secret path and — only while one is here — the wall's state (CFG-1313)
            "lab": self.lab_view(labs),
        }

    def lab_view(self, labs):
        """{on, base, widgets, titles} and, while this desktop holds a lab widget, {up, viewers, note}: the display server's
        state.json is read only then — every read tells it someone watches."""
        d = self.lab
        out = {"on": d is not None, "base": d.base if d else None, "widgets": labs, "titles": labwall.titles()}
        if labs:
            out.update(d.state() if d else {"up": False, "viewers": [], "note": labwall.UNSET_NOTE})
        return out

    # ---- recent documents: Windows' order, sized and pinned like people (UN-050, UN-057) ----
    def pinned_docs(self, learned=None):
        pins = (learned if learned is not None else self.learned()).get("__pinned__", {})
        kept = load_json(self._dp("pinned_docs.json"), {})
        return [kept[i] for i in pins if i in kept]

    # ---- the desktop's share of the calendar, the board and the fleet apps (UN-079: every view agrees) ----
    def calendar_view(self, days, first):
        raw = self._cached(f"calendar-{days}-{first}", 120, lambda: self.agenda.read(days=days, first=first))
        filt, fam = self.desks.filter_of(), self.fleet()["families"]
        return dict(raw, days=[dict(d, events=[e for e in d["events"] if facets.event_ok(filt, e, fam)]) for d in raw.get("days", [])])

    def board_view(self, project):
        fl, filt = self.fleet(), self.desks.filter_of()
        b = board.read_board(fl["projects"], fl["screen_hidden"], project)
        ok = lambda n: facets.project_ok(filt, n, fl["families"])   # noqa: E731
        return {"cards": [c for c in b["cards"] if ok(c["project"])], "projects": [p for p in b["projects"] if ok(p)],
                "confidential": [p for p in b["confidential"] if ok(p)]}

    def services_filtered(self):
        fl, filt = self.fleet(), self.desks.filter_of()
        return [s for s in self._cached("services", 30, self.services_view) if facets.project_ok(filt, s.get("project", ""), fl["families"])]

    def category_places(self):
        """Per document category the places its files live in (UN-101, CFG-1239): the user's file, else the example."""
        return places.load(self._p("category-places.json"), os.path.join(HERE, "assets", "category-places.example.json"))

    def desk_docs(self, docs):
        """The recent (or pinned) files this desktop shows: each with the categories of its place, by the filter's
        rule (facets.recent_ok) — so the cap of 14 counts what this desktop shows."""
        filt, where = self.desks.filter_of(), self.category_places()
        tagged = [dict(r, categories=places.categories_of(r.get("target", ""), where)) for r in docs]
        return [r for r in tagged if facets.recent_ok(filt, r, set(where))]

    def recent_view(self, learned, usage):
        hidden, pins = set(learned.get("__hidden__", [])), learned.get("__pinned__", {})
        cur = self.desk_docs([r for r in self._cached("recent", 60, self.recent.list) if r["id"] not in hidden])[:14]
        ids = {r["id"] for r in cur}
        docs = cur + self.desk_docs([d for d in self.pinned_docs(learned) if d["id"] not in ids and d["id"] not in hidden])
        out = []
        for k, r in enumerate(docs):
            rec = 1 - k / len(cur) if r["id"] in ids else 0.0
            f = float(learned.get(r["id"], 1.0))
            out.append(dict({x: r[x] for x in ("id", "name", "kind", "app", "when", "categories")}, learned=round(f, 3),
                            weight=round((weights.FLOOR + rec + min(1.0, usage(r["id"]))) * f, 4)))
        sc = weights.size_classes({d["id"]: d["weight"] for d in out})
        order = list(pins)
        for d in out:
            d["pinned"] = d["id"] in pins
            d["size"] = pins[d["id"]] if d["pinned"] else sc.get(d["id"], "s")
        out.sort(key=lambda d: order.index(d["id"]) if d["pinned"] else len(order))   # stable: unpinned keep Windows' order
        return out

    def open_doc(self, ident):
        return self.recent.open(ident, extra=self.pinned_docs())

    # ---- the active persona (UN-092): shared by every desktop, like the Coordinator chat ----
    @property
    def PERSONAS(self):   # noqa: N802 — every persona id of this installation's team, the Coordinator's first
        return tuple("persona:" + t["key"] for t in self.base_team())

    def base_team(self):
        """The team under this App's overlay, with its default names (before the user's own, team())."""
        return team_of(self.owner)

    def is_sub(self, pid):
        """A sub-persona (a local Coordinator): his own tile and tab, never the Coordinator's seat (Q-LOCAL-ON)."""
        p = self.persona(pid.split(":", 1)[1]) if isinstance(pid, str) and ":" in pid else None
        return bool(p and p.get("sub_of"))

    def persona_view(self, live):
        """Who is active (state/persona.json, else the Coordinator) and whether they are working: an answer on its way in one
        of their own chats (UN-117), or for a persona on the fleet the Coordinator session busy. A pick that is not on this
        desktop (a member the overlay keeps to work-only or to other desktops: UN-107) shows the Coordinator here and stays
        stored for its desktops; a sub-persona stored by an older shell (a local Coordinator, Q-1234-WAKE) shows the
        Coordinator too."""
        cur = load_json(self._p("persona.json"), {}).get("active")
        cur = cur if cur in self.PERSONAS and cur in self.personas_here() and not self.is_sub(cur) else self.PERSONAS[0]
        key = cur.split(":", 1)[1]
        busy = self.chats.busy(key)
        if busy or self.own_brain(key):
            return {"active": cur, "working": busy}
        cl = self.coord_live(live)
        status = (cl or {}).get("status")
        if cl and not self.coord_remote():   # CFG-1752: a local Coordinator's busy may be a workflow wait; a remote one's snapshot already says
            status = self.status_now(cl["pid"], status, self.transcript_for(cl["pid"]))
        return {"active": cur, "working": status == "busy"}   # CFG-1736: "shell" (a background job only) is idle

    def logo_view(self):
        return self.logo.view()

    def set_persona(self, pid):
        """The persona overlay's pick → the answer, or None for nobody. Only the shell's own state changes: the Coordinator
        session is not told. Q-LOCAL-ON (CFG-1297, supersedes Q-1234-WAKE): both Coordinators stay on — a pick of the local
        Coordinator opens his own tab and leaves the Coordinator's seat as it is. Only a persona on this desktop can be picked (UN-107:
        the overlay lists no other)."""
        if not isinstance(pid, str) or pid not in self.PERSONAS or pid not in self.personas_here():
            return None
        if self.is_sub(pid):
            return {"ok": True, "tab": pid}
        with self.lock:
            save_json(self._p("persona.json"), {"active": pid})
        return {"ok": True}

    # ---- each persona's brain (UN-102, CFG-1244) and her own chats on any brain (UN-117, CFG-1267) ----
    def own_brain(self, key):
        """Whether a persona runs on a brain of her own (not the fleet). Every persona has her own chats either way
        (UN-117); on the fleet they run on the fleet's Claude without tools, and the Coordinator tab is the fleet session."""
        return self.brains.active(key) != "fleet"

    def _desktop_work(self):
        """Whether the active desktop is work-only (aos/facets.py: "copy as work only", "only <work>", a desktop based on a work
        project) — the Store's gate for Perplexity where the overlay keeps it to work (CFG-1300)."""
        return facets.work_only(self.desks.filter_of(), self.known_facets())

    def brain_status(self, opt):
        """What a persona's own-brain engine is up to, for her tab and her dot: LM Studio's state, the Z8's (aos/endpoint.py),
        None for a cloud brain (Azure) or the fleet."""
        if opt["id"] == "lmstudio":
            return self.local.status()
        if opt["id"] == "z8":
            return self.z8.status()
        return None

    def brains_view(self):
        # her chats for her ▾ (UN-117: "a persona chat or several"), only the personas on this desktop (UN-107)
        return {"menus": {k: self.brains.menu(k) for k in self.brains.options},
                "local": self.local.status(), "chats": {t["key"]: self.chats.summary(t["key"]) for t in self.team_here()}}

    def persona(self, key):
        return next((t for t in self.team() if t["key"] == key), None)

    def trigger_persona(self, name):
        """(persona id, tab) a spoken name reaches (Listen mode's trigger). The Coordinator's name is the Coordinator,
        "local <name>" a local one (Q-LOCAL-ON) — each in his own tab when his brain is his own; any other name keeps today's
        path (the active tab). Only the team on this desktop answers to its names (UN-107: a member kept off a work-only
        desktop reaches nobody there)."""
        t = next((t for t in self.team_here() if t["hail"].lower() == (name or "").lower()), None)
        if not t:
            return None, None
        key = t["key"]
        return "persona:" + key, ("persona:" + key if key in self.brains.locals and self.own_brain(key) else None)

    def personas_md(self):
        """foundation/personas.md: ~/.claude's copy, else the fleet repo's (the same file, symlinked)."""
        return _read_file(os.path.join(self.cfg.home, ".claude", "foundation", "personas.md")) or \
            self._read("global/foundation/personas.md")

    def switch_brain(self, key, bid):
        """The ▾ pick: switch, remember, and hand the new brain the chat so far (Q-1244-SHOW). (status, body)."""
        if key not in self.brains.options:
            return 400, {"ok": False, "error": "unknown persona"}
        old = self.brains.option(key)
        ok, why = self.brains.set(key, bid)
        if not ok:
            return 400, {"ok": False, "error": why}
        out = {"ok": True, "tab": "persona:" + key}   # her own tab, whatever brain she is on (UN-117)
        if old["id"] != bid:
            out.update(self.hand_over(key, old, self.brains.option(key)))
        return 200, out

    def hand_over(self, key, old, new):
        name = self.persona(key)["name"]
        if new["kind"] == "perplexity" and not personachat.talked(self.chats.log(key)):
            # CFG-1300 (Q-1300-PII: nothing beyond her system prompt and her own chat goes to Perplexity): the Coordinator tab's
            # conversation is never seeded into a chat Perplexity will read — she starts from her own, empty one
            self.chats.add(key, {"role": "note", "text": f"{name} is on {new['label']} now. Nothing of the Coordinator's chat goes "
                                                         f"to Perplexity: it gets {name}'s character and this chat only."})
            return {"handed": False}
        if old["kind"] == "fleet" and not personachat.talked(self.chats.log(key)):
            # she never talked in her own tab: the Coordinator tab's visible conversation is the chat so far (Q-1244-SHOW);
            # once she has (UN-117), her own chat is, and nothing of the Coordinator's is mixed into it
            view = self.session_view(self.coord_key) or {}
            seed = [{"role": m["role"], "text": m["text"]} for m in view.get("messages") or []
                    if m.get("role") in ("user", "assistant") and not m.get("working")]
            self.chats.add(key, *seed, {"role": "note", "text": f"{name} is on {new['label']} now, with the chat so far."})
            return {"handed": bool(seed)}
        if new["kind"] != "fleet":   # her own chat goes on: the new brain gets it with the next line
            self.chats.add(key, {"role": "note", "text": f"{name} is on {new['label']} now, with the chat so far."})
            return {"handed": True}
        # Q-1244-B2 (the DEV 2026-12-03): "persona sessions go to the persona session history" — nothing is typed into the
        # Coordinator session; her own chat goes on with the fleet's Claude, no tools (UN-117, Q-PERSONA-OWNCHAT).
        self.chats.add(key, {"role": "note", "text": f"{name} is on the agent fleet now: this chat goes on with Claude, "
                                                     f"{name}'s character and no tools; the fleet session is the Coordinator tab."})
        return {"handed": True, "why": f"{name}'s own chat goes on with Claude; nothing was typed into {self.cfg.coordinator}"}

    def set_brain_url(self, bid, url):
        return self.brains.set_url(bid, url)

    def chat_of(self, cid):
        """(persona key, chat number, persona) of one of her chats, or None: a persona with brains, a number she may hold."""
        key, n = personachat.split(cid)
        p = self.persona(key) if key in self.brains.options else None
        return (key, n, p) if p else None

    def persona_chat_view(self, cid):
        """One of a persona's own chats (UN-117): her first ("companion") or another ("companion~2"), on her brain — on the fleet the
        lightweight Claude ("light")."""
        hit = self.chat_of(cid)
        if not hit:
            return None
        key, n, p = hit
        opt = self.brains.option(key)
        # a line's attachments as the page draws them (CFG-1265): names, kinds, sizes, links — their paths stay here
        msgs = [dict(m, files=[{k: f[k] for k in ("name", "kind", "size", "url") if k in f} for f in m["files"]])
                if isinstance(m.get("files"), list) else m for m in self.chats.log(cid)[-80:]]
        return {"persona": "persona:" + key, "chat": cid, "n": n, "name": p["name"], "own_brain": self.own_brain(key),
                "light": not self.own_brain(key), "messages": msgs,
                "brain": dict({k: opt.get(k) for k in ("id", "kind")}, label=brains.chat_label(opt)),
                "pending": bool(self.chats.pending.get(cid)), "warning": self.azure_warning(key, p["name"], opt),
                "status": self.brain_status(opt)}

    def new_chat(self, key):
        """POST /api/persona-chat/<key>/new: another chat with her (UN-117: "a persona chat or several") → (status, body)."""
        hit = self.chat_of(key)
        if not hit or hit[1] != 1:
            return 404, {"ok": False, "error": "unknown persona"}
        if "persona:" + key not in self.personas_here():   # UN-107, as for a line
            return 409, {"ok": False, "error": f"{hit[2]['name']} is not on this desktop"}
        cid = self.chats.new(key)
        if not cid:
            return 409, {"ok": False, "error": f"{hit[2]['name']} holds {personachat.MAX_CHATS} chats already"}
        return 200, {"ok": True, "chat": cid, "tab": "persona:" + cid}

    def azure_warning(self, key, name, opt):
        """Q-SANJAY-AZURE: "i switch manually, afos warns if azure context in private" — a persona on Azure in a private
        context: the desktop shows private things only, or the chat's project (a persona's chat lives in the Coordinator's
        project, UN-060) is not on azure-ai.py's allowlist. A warning only: sending still works, nothing switches."""
        if opt["kind"] != "azure":
            return None
        proj = self.cfg.coordinator
        path = next((p["path"] for p in self.fleet()["projects"] if p["name"] == proj), "")
        return brains.azure_warning(name, brains.private_desk(self.desks.filter_of(), self.known_facets()), proj,
                                    self.azure.allowed(path))

    def persona_send(self, cid, text, files=()):
        """A line in one of a persona's own chats → (status, body): every line to her brain — on the fleet the lightweight
        Claude (UN-117) — the answer arriving in that chat (the page polls GET /api/persona-chat/<chat>); never taken as a
        layout or filter command by the shell (CFG-1367). files: the line's attachments, resolved (CFG-1265) — the brain
        gets what it can take (brain_reply), the chat says at once what it cannot. Nothing is typed into any session (UN-108)."""
        hit = self.chat_of(cid)
        if not hit:
            return 404, {"ok": False, "error": "unknown persona"}
        key, _, p = hit
        if "persona:" + key not in self.personas_here():   # UN-107: work matters never reach a private member, private ones never the work one
            return 409, {"ok": False, "error": f"{p['name']} is not on this desktop"}
        text = str(text or "").strip()
        if len(text) > MAX_LINE:
            return 400, {"ok": False, "error": TOO_LONG}
        if not text and not files:
            return 400, {"ok": False, "error": "empty line"}
        self.chats.add(cid, *self.persona_line(key, p["name"], text, files))
        self.chats.pending[cid] = True
        if self.brains.option(key)["id"] == "lmstudio":
            self.local.ensure()   # the chat says at once: waiting for the GPU, or loading Gemma
        self.spawn(lambda: self._answer(cid))
        return 200, {"ok": True, "pending": True}

    @staticmethod
    def files_kind(opt):
        """(what a brain takes of attachments, its cap): Azure's Opus and the lightweight Claude pictures too (CFG-1265), and
        Perplexity (CFG-1300: the same image blocks, turned into OpenAI image_url parts in brain_reply)."""
        return {"azure": ("azure", AZURE_FILES_CAP), "fleet": ("claude", CLAUDE_FILES_CAP),
                "perplexity": ("azure", AZURE_FILES_CAP)}.get(opt["kind"], ("openai", LOCAL_FILES_CAP))

    def persona_line(self, key, name, text, files):
        """The user's line with its attachments, and the shell's notes on what its brain will not get (CFG-1265). On Azure
        in a private context (Q-SANJAY-AZURE's warning, azure_warning) no file goes at all: the line goes without them."""
        entry = {"role": "user", "text": text}
        if not files:
            return [entry]
        opt = self.brains.option(key)
        entry["files"] = [{k: f[k] for k in ("name", "kind", "size", "path", "url") if f.get(k) is not None} for f in files]
        names = ", ".join(f["name"] for f in files)
        if opt["kind"] == "azure" and self.azure_warning(key, name, opt):
            entry["withheld"] = True
            return [entry, {"role": "note", "text": f"Not sent to Azure: {names} — {name} is on your work's Azure AI and this chat "
                                                    f"is in a private context, so no file goes there; the line went without them."}]
        skipped = attachments.for_brain(files, *self.files_kind(opt))["skipped"]
        if not skipped:
            return [entry]
        return [entry, {"role": "note", "text": f"Files not passed to {brains.chat_label(opt)}: " + "; ".join(f"{n} — {why}" for n, why in skipped)}]

    def with_files(self, log, kind, cap):
        """(the chat with each recent line's text files inline before its words, the pictures of the newest line): what a
        persona's brain is handed (CFG-1265). Older pictures are not sent again; a withheld line's files never go."""
        out, images, last = list(log), [], max((i for i, e in enumerate(log) if e.get("role") == "user"), default=-1)
        for i in range(max(0, len(log) - 20), len(log)):
            e = log[i]
            if e.get("role") != "user" or not e.get("files") or e.get("withheld"):
                continue
            part = attachments.for_brain(e["files"], kind, cap)
            if part["text"]:
                out[i] = dict(e, text=part["text"] + ("\n\n" + e["text"] if e.get("text") else ""))
            if i == last:
                images = part["images"]
        return out, images

    def _answer(self, cid):
        """Her brain's answer into the chat; a session she suggests for work rides along as "suggest" (UN-108) — a button
        on the page, never a session started or typed into by the shell."""
        key = personachat.split(cid)[0]
        opt = self.brains.option(key)
        try:
            try:
                reply = self.brain_reply(cid, opt)
            except Exception as e:  # noqa: BLE001 — a persona with a fallback brain is answered by it (CFG-1299)
                fb = self.brains.fallback.get(key)
                if not fb or fb == opt["id"]:
                    self.log_brain_failure(key, opt["id"], e, None) if fb else None
                    raise
                self.log_brain_failure(key, opt["id"], e, fb)
                opt = dict(self.brains.all_options[fb], id=fb)
                try:
                    reply = self.brain_reply(cid, opt)
                except Exception as e2:  # noqa: BLE001
                    self.log_brain_failure(key, fb, e2, None)
                    raise
            # CFG-1300: Perplexity answers (text, sources); every other brain text — a MedGemma fallback's reply is a str
            raw, sources = reply if isinstance(reply, tuple) else (reply, None)
            text, proj = brains.split_suggestion(raw, [p["name"] for p in self.fleet()["projects"]])
            entry = {"role": "assistant", "text": text or "(no answer)", "brain": opt["id"]}
            if sources:   # Q-PPLX-SOURCES: stored on the entry, so they survive a reload and the page draws them
                entry["sources"] = sources
            self.chats.add(cid, dict(entry, suggest=proj) if proj else entry)
        except Exception as e:  # noqa: BLE001 — any provider failure is a line in the chat, never a crash
            why = str(e) if isinstance(e, brains.BrainError) else type(e).__name__
            self.chats.add(cid, {"role": "note", "text": f"{brains.chat_label(opt)} did not answer: {why}"})
        finally:
            self.chats.pending[cid] = False

    def log_brain_failure(self, key, brain, e, answered_by):
        """One line per failed brain in state/brain-failures.jsonl (the DEV Q-DOC-FALLBACK-NOTE: "failures are reported separately
        by the coordinator persona" — nothing in her own chat): when, who, which brain, why, who answered instead."""
        why = str(e) if isinstance(e, brains.BrainError) else type(e).__name__
        line = {"at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "persona": key, "brain": brain, "why": why[:300], "answered_by": answered_by}
        with open(os.path.join(self.cfg.state_dir, "brain-failures.jsonl"), "a", encoding="utf-8") as fh:
            fh.write(json.dumps(line) + "\n")

    def prompt_projects(self, opt):
        """The project names her brain is told, so she can name the session to start (UN-108): this desktop's projects,
        never the confidential family (the EGRESS set, aos/confidential.py: a brain is a path off his machines — the fleet's
        Claude, LM Studio, the Z8 at whatever address the user typed — so CFG-1339's screen switch does not reach here); none
        to the work's Azure, which gets nothing of the user's private projects, and none to Perplexity (CFG-1300, Q-1300-PII: nothing
        beyond her system prompt and her own chat)."""
        if opt["kind"] in ("azure", "perplexity"):
            return []
        fl, filt = self.fleet(), self.desks.filter_of()
        return [p["name"] for p in fl["projects"]
                if p["name"] not in fl["egress_closed"] and facets.project_ok(filt, p["name"], fl["families"])]

    def brain_reply(self, cid, opt):
        key = personachat.split(cid)[0]
        p = self.persona(key)
        heading = next(t["name"] for t in self.base_team() if t["key"] == (p.get("sub_of") or key))   # personas.md: the defaults
        system = brains.system_prompt(p, brains.persona_section(self.personas_md(), heading), self.prompt_projects(opt))
        log, images = self.with_files(self.chats.log(cid), *self.files_kind(opt))
        if opt["kind"] == "fleet":   # the lightweight chat (UN-117): her chat so far and the line as one message, no tools
            prompt = brains.transcript_prompt(brains.chat_messages(log, CLAUDE_BUDGET), p["name"])
            return self.claude.chat(system, [{"type": "text", "text": prompt}, *images] if images else prompt)
        if opt["kind"] == "azure":
            msgs = brains.chat_messages(log, AZURE_BUDGET)
            if images and msgs and msgs[-1]["role"] == "user":   # the newest line's pictures as image blocks (CFG-1265)
                msgs[-1] = {"role": "user", "content": [{"type": "text", "text": msgs[-1]["content"]}, *images]}
            return self.azure.chat(system, msgs)
        if opt["kind"] == "perplexity":   # CFG-1300 (Q-1300-PII): her system prompt without project names and her own chat, nothing else
            msgs = brains.chat_messages(log, AZURE_BUDGET)
            if images and msgs and msgs[-1]["role"] == "user":   # the newest line's pictures as image_url data URIs (CFG-1265)
                msgs[-1] = {"role": "user", "content": [{"type": "text", "text": msgs[-1]["content"]}, *brains.openai_image_parts(images)]}
            return self.pplx.chat(system, msgs, model=opt.get("model") or brains.PPLX_DEFAULT_MODEL)   # (text, sources)
        key_text = None
        lm = {"lmstudio": self.local, "medgemma": self.medgemma}.get(opt["id"])   # LM Studio here: Gemma, or MedGemma
        if lm:
            st = lm.ensure()
            st = lm.wait_ready() if st["state"] != "ready" else st
            if st["state"] != "ready":
                raise brains.BrainError(st["detail"] or st["state"])
            url, model = opt["url"], opt["model"]
        else:   # the Z8 (CFG-1297): a fresh look first — not set up, freed for another job or a refused key is a plain note, never
            # a fall-back to another engine; its key is read now and goes with this one request
            st = self.z8.probe()
            if st["state"] != "ready":
                raise brains.BrainError(st["detail"])
            url, model, key_text = opt["url"], st["model"], endpoint.read_key(self.z8.key_file)
        msgs = [{"role": "system", "content": system}] + brains.chat_messages(log, LOCAL_BUDGET)
        try:
            text = self.openai(url, model, key_text).chat(msgs, max_tokens=LOCAL_MAX_TOKENS)
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                raise brains.BrainError(endpoint.refused_detail(self.z8.key_file, key_text)) from None
            raise brains.BrainError(f"HTTP {e.code}") from None
        if lm:
            lm.touch()   # the 15-min idle clock starts after the answer
        return brains.clean_reply(text)

    # ---- sessions (tabs) ----
    def team(self):
        """The team with the names the user gave them (state/persona-names.json, e.g. {"coder": "Hans"}; Q-1327-1).
        A missing, broken, empty or over-long name keeps the default. Only an unnamed persona asks for a name ("invite")."""
        try:
            with open(os.path.join(self.cfg.state_dir, "persona-names.json"), encoding="utf-8") as fh:
                names = json.load(fh)
        except (OSError, ValueError):
            names = {}
        names = names if isinstance(names, dict) else {}
        ok = lambda n: isinstance(n, str) and 0 < len(n.strip()) <= 40   # noqa: E731
        def one(t):
            nk = t.get("sub_of") or t["key"]   # a sub-persona carries its parent's name (the local Coordinator is the Coordinator)
            if ok(names.get(nk)):
                t = dict(t, name=names[nk].strip())
            else:
                t = dict(t, line=(t["line"] + " " + t["invite"]) if t.get("invite") else t["line"])
            # what it answers to, spoken (listen mode) — a sub-persona to "<call> <name>" ("local Hans", Q-LOCAL-ON)
            return dict(t, hail=f"{t['call']} {t['name']}" if t.get("call") else t["name"])
        return [one(t) for t in self.base_team()]

    def chat_colours(self):
        """Every persona's reply colours (CFG-1396, aos/chatcolours.py) — the whole team, whatever the desktop: the setting is
        one for all, and Settings › Personas lists everyone — with the names a session reply opens with."""
        return self.colours.view(self.team())

    def team_here(self):
        """The team on the active desktop (UN-107, CFG-1252): a persona with desktops of its own ("desks": work-only or
        not-work-only) only there; the strip, the persona overlay, the badge, a pick and the names listen mode listens for."""
        work = facets.work_only(self.desks.filter_of(), self.known_facets())
        return [t for t in self.team() if facets.persona_ok(work, t)]

    def personas_here(self):
        return {"persona:" + t["key"] for t in self.team_here()}

    def sessions(self):
        """The live sessions here. CFG-1766: while the list fails or times out, the last good list, each entry carrying `stale`
        (aos/probe.py mark: since, why, label) — never an empty one; the label is computed on every read, so it ages."""
        return probe.marked(self._cached("sessions", 10, self._list_sessions), self.probe.mark())

    def _list_sessions(self):
        """fleet-session.sh list, remembering whether it answered (CFG-1391: the page closes a session's tab once its project has
        had nothing going for a while — so fleet-state says which it was). CFG-1766: a list that failed says nothing about the
        sessions — the last good one is kept (self.probe), and the failure goes to the log with its duration and reason."""
        t0 = time.monotonic()
        rc, out, err = self.fleet_client._call("list")
        secs = time.monotonic() - t0
        self.sessions_read = rc == 0
        if rc == 0:
            return self.probe.ok(parse_list(out), secs)
        return self.probe.failed(probe.why_of(rc, err, secs), secs) or {}

    def transcript_for(self, pid):
        return transcript.session_file(pid)

    def status_now(self, pid, status, path):
        """CFG-1752: a session record's status as AFOS acts on it — every reader that types into or labels a session (the mail
        path, the night lines' idle wait, the fleet state's dots and tiles, the persona badge, the chat and console views) goes
        through here; the automatic cls (aos/autocls.py, fleet_state's autocls rows) reads the raw record on purpose, as the
        fleet's care-watch does — a session waiting for a workflow is never restarted as idle.
        "busy" reads as "shell" (CFG-1736: a typed line taken, idle labels) when Claude Code only waits for a Workflow it has
        handed the prompt back from: the transcript's turn is over but for the Workflow call (aos/turn.py — the fleet's lib in
        process) AND the driver's read-only probe sees "Waiting for N dynamic workflow(s) to finish" at an idle input box (one
        pane read per pid per DIALOG_TTL). A session mid-turn stays busy and its screen is not read; every other status is
        returned as it is."""
        return self.status_wait(pid, status, path)[0]

    def status_wait(self, pid, status, path):
        """CFG-1756: status_now's word and, for a workflow wait, what the screen says about it — {"kind": "workflow", "name",
        "phase", "phases", "runtime", "tokens", "count", "label"} (aos/turn.py effective_wait) — else None. One probe, one cache
        entry, for both: the page's label ("waiting on workflow <name> · 1/2 · 55m50s") rides beside the status, never in it.
        CFG-1775 / CFG-1796: a busy OR shell record whose transcript says the turn ended with only background agents pending reads
        "shell" (free: his line is typed) with {"kind": "agents", …} — read in process, no probe (aos/turn.py agents_wait)."""
        if status not in ("busy", "shell") or not pid:
            return status, None
        # one entry per pid (DIALOG_TTL), good only for the status it was read under: a turn's end (busy → shell) is seen at once,
        # never after the busy read's TTL (CFG-1775, which brought shell records here)
        key, hit = f"turn-{pid}", self._cache.get(f"turn-{pid}")
        if hit and time.time() - hit[0] < DIALOG_TTL and isinstance(hit[1], tuple) and len(hit[1]) == 2 and hit[1][0] == status:
            return hit[1][1]
        val = turn.effective_wait(status, pid, path, self.turn_lib, self.turn_probe)
        self._cache[key] = (time.time(), (status, val))
        return val

    def live_now(self, live, path):
        """The listed session with its status as it is NOW (CFG-1218): the list is cached 10 s, so its own record is
        read again, and an unanswered AskUserQuestion in its transcript means "waiting" — Claude Code's record does
        not say so for the whole time a question is shown (CFG-1162). Before this the card came up to 10 s late, or
        not at all while the record said busy."""
        if not live:
            return live
        status, wait = self.status_wait(live["pid"], (self.session_record(live["pid"]) or {}).get("status") or live["status"], path)
        if status != "waiting" and path and (self.asks.held(askslot.sid_of(path)) or self.perms.held(askslot.sid_of(path)) or ask_pending(path)):   # a hook's hold is a question too (CFG-1395; a permission, S4)
            status, wait = "waiting", None
        # CFG-1756: a workflow wait (or None) — its own field beside the status word, for the tab's label and send hint;
        # CFG-1768: the auto-mode classifier's refusal on a busy session's screen (or None) — the console's in-turn indicator
        return {**live, "status": status, "wait": wait, "deny": self.deny_now(live["pid"], status)}

    def deny_now(self, pid, status):
        """CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): Claude Code's auto-mode
        classifier refused a call during the turn — the console shows `bash blocked by auto mode · /permissions · Auto mode: [<reason>`
        right above the input box while the spinner runs (a real 2.1.348 capture: setup/tests/fixtures/cfg1768/autodeny-turn.txt), and
        AFOS showed nothing. The driver's LIGHT read (`remote-session-nudge.sh <pid> --probe --deny`: the record and the pane once,
        no dialog guard, no transcript — its `deny <json>` line, lib-rs-screen.py autodeny) reads it off the BUSY session's screen,
        refreshed every DENY_TTL s OFF the request thread (the first look answers None, the next polls carry it): {"kind":
        "autodeny", "tool", "reason", …, "label"} or None. Only a busy record is probed — a refusal still on a finished turn's
        screen is Claude Code's own history — and no typing decision ever reads this: the CFG-1752 rule (a session mid-turn is
        never typed into, its screen not read for that) stands untouched."""
        if status != "busy" or not pid or self.turn_probe is None:
            return None
        d = self._background(f"deny-{pid}", DENY_TTL, lambda: self.turn_probe.deny(pid))
        return dict(d, label=turn.deny_label(d)) if isinstance(d, dict) and d.get("kind") == "autodeny" else None

    def question(self, project, live, confidential, path=None):
        """The card of a session that waits (UN-052); a confidential session's question never leaves its console. An
        AskUserQuestion comes from the transcript with every question of the round (CFG-1283); the screen is read only
        for permission and other dialogs, and "answer it in its console" is left for when neither can be read."""
        if confidential:
            return {"kind": "confidential"}
        pid = live["pid"]
        held = self.asks.held(askslot.sid_of(path)) if path else None   # CFG-1395: the hook holds it for AFOS — the exact tool input
        if held:
            card = askslot.AskSlots.card(held, project, question_of)
            if card:
                return card
        perm = self.perms.held(askslot.sid_of(path)) if path else None   # CFG-1542 S4: a tool permission request its hook holds
        if perm:
            return permslot.PermSlots.card(perm, project)
        ask = ask_open(path) if path else None
        if ask:   # CFG-1503: no hook holds it — Claude Code's own picker is up in the session's console; shown here, answered there
            return {"kind": "ask-console", "id": ask["id"], "questions": ask["questions"], "label": f"{project} asks in its console"}
        d = self._cached(f"dialog-{pid}", DIALOG_TTL, lambda: self.dialogs.read(pid))
        if d and d.get("kind") in ("ask-single", "ask-multi"):   # the same picker, read from the screen (no transcript): read-only too
            return console_card(project, d)
        if d and d.get("shown") == "auto-deny":   # CFG-1768: the auto-mode refusal's approval prompt — its own card, the console's options
            return autodeny_card(project, d)
        if d and d.get("kind") == "approval" and not d.get("shown"):   # CFG-1768 fail safe: a dialog the driver cannot name (a bare selector,
            return {"kind": "console-only", "label": f"{project} waits at a dialog AFOS cannot answer", "options": [], "question": None}   # a permission prompt no hook holds) — its console, never a wrong key
        return d or {"kind": "console-only", "label": f"{project} waits at a question", "options": [], "question": None}

    def answer_round(self, view, path, body):
        """POST /api/session/<p>/answer with {"id", "answers": [...]} — the card's Send answers (CFG-1283; a blank answer is a
        skipped question, Q-1322-SKIP) — or {"id", "decline": true} / {"id", "chat": "<line>"}: Claude Code's own two ways
        out of a round (Q-1322-DECLINE), the chat line travelling with the decision.
        CFG-1395: while the session's hook HOLDS the question for AFOS, the answer is written into its slot as data — the
        whole round, decline or chat — and nothing is typed; the hook maps it as Claude Code's own picker would, so a long
        text, a long question, a multiSelect and a skipped question all go through.
        CFG-1503 (the owner 2026-12-13 13:19: AFOS answers through the question's data, never by reading or typing into the
        console): the slot is the ONLY way. A question no live hook holds is Claude Code's own picker in the session's
        console; every answer, Decline and chat for it is refused (`console`) — the keystroke driver is never run for a
        question (in the lockout it refused every answer AND the Decline against a console that drew no picker)."""
        sid = askslot.sid_of(path)
        if "permission" in body:   # CFG-1542 S4: the permission card's Allow once / Always / Deny into afd-permission.sh's slot
            perm = self.perms.held(sid) if path else None
            if not perm:
                return {"ok": False, "why": "changed", "error": "this permission request is no longer held for AFOS — it was answered in its console or ended; nothing sent"}
            if body.get("id") != permslot.PermSlots.card_id(perm):
                return {"ok": False, "why": "changed", "error": "the permission request changed — nothing sent"}
            ok, why, err = self.perms.answer(sid, perm, body)
            return {"ok": True} if ok else {"ok": False, "why": why, "error": err}
        held = self.asks.held(sid) if path else None
        if not held:
            return {"ok": False, "why": "console", "error": CONSOLE_ONLY}
        if body.get("id") not in (held.get("tool_use_id"), "held-" + sid):
            return {"ok": False, "why": "changed", "error": "the question changed or was answered in its console — nothing sent"}
        ok, why, err = self.asks.answer(sid, held, body)
        return {"ok": True} if ok else {"ok": False, "why": why, "error": err}

    def asks_now(self, pid, path):
        """The ? flag (Q-1283-SIGNAL): an unanswered AskUserQuestion in the transcript, read at most every DIALOG_TTL s — or
        one its hook holds for AFOS right now (CFG-1395; a file test, not cached)."""
        return bool(path) and (bool(self.asks.held(askslot.sid_of(path))) or bool(self.perms.held(askslot.sid_of(path)))
                               or self._cached(f"askpend-{pid}", DIALOG_TTL, lambda: ask_pending(path)))

    def project_hue(self, name):
        """The project's colour where AFOS has one: the hue its tile's gradient starts with (art.icon_hue, the same seed and
        hint `art()` draws it with); None for a glyph of the overlay's own (a company's logo)."""
        key = "project:" + name
        if not self.labels:
            self.build_state()
        kind, hint = getattr(self, "_kinds", {}).get(key, ("", ""))
        return art.icon_hue(self.labels.get(key, name), self.seeds.get(key), f"{hint} {key}")

    def questions_view(self, sessions, live, conf, now):
        """Every waiting question across the live sessions, the one waited on longest first (CFG-1329, UN-130 — the DEV: "they
        should be presented to him no matter in which session he is, clearly indicated … which project the question is
        about"): the pinned card's source in every tab. Each entry carries the project, the card's kind and content (the same
        `question()` the session's own tab draws — a confidential session's is a kind only), `since` (the transcript's time
        for a round, else when this shell first listed it) and the project's hue. Every session flagged `question` is here
        and only those: the "?" badges and the card are one list, so a "?" always has a card behind it."""
        out, keep = [], set()
        for name, s in sessions.items():
            if not s.get("live") or not s.get("question"):
                continue
            lv = live[name]
            if self.machines.is_remote(name):   # a session on another machine: its card from the snapshot, else its screen over the hop
                d = self.remote_question(name, s)
            else:
                d = self.question(name, lv, name in conf, self.transcript_for(lv["pid"]))
            key = (name, d.get("id") or d.get("kind"))
            keep.add(key)
            since = s.get("asked_at")
            if since is None:
                since = self._qseen.setdefault(key, now)
            out.append({"project": name, "kind": d["kind"], "since": since, "hue": self.project_hue(machines.split_key(name)[0]), "dialog": d,
                        "machine": s.get("machine")})
        for key in [k for k in list(self._qseen) if k not in keep]:   # answered or gone: forgotten, so a later one is new again (two pages may poll at once)
            self._qseen.pop(key, None)
        out.sort(key=lambda q: (q["since"], q["project"]))
        return out

    # ---- each persona's sessions, accumulated (CFG-1289, UN-122; aos/pstate.py) ----
    def persona_names(self):
        """{lower-case name: key} of the personas a fleet session can be answered by — the names the user gave them count
        (persona-names.json); a sub-persona (a local Coordinator) is never a Claude Code session's voice."""
        return {t["name"].lower(): t["key"] for t in self.team() if not t.get("sub_of")}

    def pscan(self, pid, path, names):
        """The persona answering in a session now and when its open question was asked, read at most every DIALOG_TTL s."""
        return self._cached(f"pscan-{pid}", DIALOG_TTL, lambda: pstate.scan(path, names)) if path else {"persona": None, "asked_at": None}

    def personas_view(self, sessions):
        """Every persona on this desktop with her dots (Q-1289-WHERE): one per live session she answers in (its state, and for a
        question when it was asked) — the most urgent first — plus, on a brain of her own (UN-102), one for that brain."""
        out = {}
        for t in self.team_here():
            pid, key = "persona:" + t["key"], t["key"]
            dots = [{"kind": "session", "project": n, "state": s["state"], "since": s.get("asked_at"), "why": s.get("why"),
                     "wait": (s.get("wait") or {}).get("kind")}   # CFG-1756: "workflow" — the dot drawn as a ring, not plain idle
                    for n, s in sessions.items() if s.get("live") and s.get("persona") == pid]
            if self.own_brain(key):
                opt = self.brains.option(key)
                local = self.brain_status(opt)   # LM Studio's or the Z8's state; None for a cloud brain
                st = pstate.brain_state(local["state"] if local else None, busy=self.chats.busy(key))
                dots.append({"kind": "brain", "label": opt["label"], "state": st, "project": None, "since": None,
                             "why": (local or {}).get("detail") or None})
            out[pid] = {"dots": pstate.sort_dots(dots)}
        return out

    def session_view(self, project, console=False):
        if self.machines.is_remote(project):   # project@machine (CFG-1321): the other machine's session
            return self.remote_view(project, console)
        fl = self.fleet()
        known = {p["name"] for p in fl["projects"]}
        live = self.sessions().get(project)
        if project not in known and not live:
            return None
        path = self.transcript_for(live["pid"]) if live else None
        live = self.with_state(project, self.live_now(live, path))
        if live and live.get("worktree"):   # CFG-1531: the pane's badge; a confidential session's names stay in its console
            live = {**live, "worktree": worktree_shown(live["worktree"], project in fl["screen_hidden"])}
        if live and live.get("wait"):   # CFG-1756: so does its workflow's name
            live = {**live, "wait": turn.wait_shown(live["wait"], project in fl["screen_hidden"])}
        view = {"project": project, "live": live, "confidential": project in fl["screen_hidden"], "messages": [],
                "view": "console" if console else "chat", "dialog": None,
                "statusline": self.statusline(project, live) if live else None,
                "sends": self.sends_view(project)}   # his lines on their way, by their page ids, each saying what it waits on (CFG-1705 S1)
        if self.machines.enabled:   # where it runs (Q-1321-1), and that it can be typed into from here
            view.update(key=project, machine=self.machines.this, machine_label=self.machines.label(self.machines.this), reachable=True,
                        drivable=True, readonly=None)
        if live and live["status"] == "waiting":
            view["dialog"] = self.question(project, live, view["confidential"], path)
        if live and not view["confidential"]:
            if path:
                view["messages"] = transcript.console_view(path) if console else \
                    transcript.conversation(path, limit=60, busy=live["status"] == "busy", **self.reply_personas(path))
            # CFG-1705 S3 (behaviour 6): his lines the session's hook delivered — his user rows in both views, from the delivery
            # records (the outbox's .delivered files), never read off the pane; a session with no transcript yet (its first
            # prompt not processed) shows them all the same
            sid = (self.session_record(live["pid"]) or {}).get("sessionId") or askslot.sid_of(path)
            if sid:
                view["messages"] = mailbox.merge(view["messages"], self.mailbox.messages(sid), "kind" if console else "role")
        return view

    def reply_personas(self, path):
        """CFG-1456 (the user: "it should be the persona in all session chats"): what the chat view needs to name each reply's
        persona — the names a session's reply opens with ({lower-case name: "persona:<key>"}) and whom it started with: the
        SessionStart hook's PERSONA (its head never changes: read once per transcript), else the Coordinator, as its dot."""
        names = self.persona_names()
        key = self._cached(f"hookp-{path}", 3600, lambda: pstate.head_persona(path, names))
        return {"names": {n: "persona:" + k for n, k in names.items()}, "start": "persona:" + key if key else self.PERSONAS[0]}

    def statusline(self, project, live):
        """The console's status line (CFG-1271, UN-129): the statusline's sidecar of this session (model, exact tokens, the
        5-h and weekly windows) and cswap's status.json, composed by aos/constatus.py — numbers only, never a line of the
        transcript, so a confidential session's view carries it too."""
        p = self.night_paths()
        sid = (self.session_record(live["pid"]) or {}).get("sessionId")
        # CFG-1380: and the statusline's marks — persona, [AFK], cswap's pending switch, the GPI job — read on every request
        return {**constatus.line(project, live, constatus.read_sidecar(p["sidecars"], sid), nightcare.read_json(p["cswap"])),
                **constatus.marks(self.cfg.home, time.time(), self._cached("tmux", 10, self.tmux_live), os.environ)}

    def with_page(self, line, page):
        """CFG-1751 (Q-1751-ROUTE: "Caretaker when care is on"): a line typed below a docked browser, a document or the viewer
        goes to the caretaker's session while care is on — with the page it is about, as chat() gives the Coordinator's line;
        no page (every other session line), or one that is none of them: the line as it is."""
        ctx = (self.dock.page_line(page) or self.office.page_line(page) or self.officedocs.page_line(page) or self.viewer.page_line(page)) if page else None
        return f"{line} {ctx}" if ctx and line else line

    def session_verb(self, project, verb, body):
        """A tab's send / start / answer → (HTTP code, answer). A send refused at a question says so (CFG-1218)."""
        if self.machines.is_remote(project):   # a session on another machine (CFG-1321)
            return self.remote_verb(project, verb, body)
        if verb == "start" and self.machines.enabled:   # Start it ▾ (Q-1321-6): the picked machine, else the config's default
            mid = self.machines.start_target(body.get("machine"))
            if mid != self.machines.this:
                return self.remote_verb(f"{project}@{mid}", "start", body)
        view = self.session_view(project)
        if view is None:
            return 404, {"error": "unknown project"}
        if verb == "release":   # he dropped the refused line: the lines held behind it go in (CFG-1457 hold)
            return self.release_held(project, body)
        client, out = self.fleet_client.at(project), {}
        again = body.get("again")   # "send again" of a refused line: its send id (CFG-1457 hold; CFG-1705: the page's id)
        if verb == "answer" and (isinstance(body.get("answers"), list) or body.get("decline") or "chat" in body or "permission" in body):   # a whole round (CFG-1283 / CFG-1322), or a permission (S4)
            if not view["live"] or view["confidential"]:
                return 200, {"ok": False, "why": "closed", "error": "this session takes no answers from here"}
            out = self.answer_round(view, self.transcript_for(view["live"]["pid"]), body)
            ok = out.pop("ok")
            self._cache.pop(f"askpend-{view['live']['pid']}", None)
        elif verb == "answer":   # a screen dialog's pick (a permission prompt): the driver's answer-dialog
            picks = [int(p) for p in body.get("picks", []) if str(p).isdigit()]
            text = str(body.get("text") or "")[:TEXT_MAX].strip() or None   # the driver's own cap (CFG-1390: 500 cut the user's answers short)
            pid = view["live"]["pid"] if view["live"] else None
            d = self._cached(f"dialog-{pid}", DIALOG_TTL, lambda: self.dialogs.read(pid)) if pid else None
            if d and d.get("kind") in ("ask-single", "ask-multi"):   # CFG-1503: an AskUserQuestion on the screen is never typed into
                ok, out = False, {"why": "console", "error": CONSOLE_ONLY}
            else:   # expect (CFG-1768 F4): the dialog the card was drawn from — another one on the screen now is never pressed
                ok, why = self.dialogs.answer_why(pid, picks, text, expect=body.get("expect")) if pid and not view["confidential"] else (False, None)
                if why == "changed":
                    out = {"why": "changed", "error": "the dialog on its screen is not the one this card was drawn from — nothing pressed; look at its console"}
                elif why == "stale":   # a page older than AFOS sent the pick without the card's dialog: never pressed
                    out = {"why": "stale", "error": "this page is older than AFOS and named no dialog with the click — reload the page, then pick again; nothing pressed"}
        elif verb == "send":
            files, err = self.resolve_refs(body.get("files"))   # the chips (CFG-1265): ids AFOS listed, never a path
            if err:
                return 400, {"ok": False, "error": err}
            # CFG-1471: a line that is exactly an option of the one question the session waits at answers it; any other line to a
            # waiting session — the hook's held slot (CFG-1395: typed, it would become the console answer), the record's `waiting`,
            # an open AskUserQuestion — is held by send_line for the answer, never typed into the dialog
            if len(str(body.get("text", ""))) > MAX_LINE:
                return 400, {"ok": False, "error": TOO_LONG}
            hit = self.answer_by_line(project, str(body.get("text", ""))) if view["live"] and not files else None
            if hit:
                return 200, hit
            line = self.with_page(attachments.session_line(str(body.get("text", "")).strip(), files), body.get("page"))   # CFG-1751
            line = uictx.attach(line, body.get("ui"), self.desk_name())   # what he is looking at, last (CFG-1441)
            try:
                r, out = self.send_line(client, project, line, again=again, send=body.get("send")) if line else ({"ok": False, "why": "empty"}, {})
            except Exception as e:  # noqa: BLE001 — CFG-1366: logged and answered with its reason, never a dropped line
                self.log_send(project, "error", f"{type(e).__name__}: {e}"[:200], line)
                return 500, {"ok": False, "error": f"AFOS could not handle the line ({type(e).__name__}) — it was not sent"}
            ok = r["ok"]
            if r["why"] in ("dialog", "not-running", "empty"):   # the page can say "it waits for your answer" / "is the session running?"
                out["why"] = r["why"]
            elif r["why"] == "logout":   # CFG-1547: the page shows WHY, not "is the session running?"
                out["why"] = "logout"; out["error"] = r.get("detail") or "a /logout line is never typed into a session (CFG-1547)"
        elif body.get("model") == "z8":   # CFG-1530 (the owner 2026-12-14, P0): on the Z8's local LLM — no Claude tokens needed
            ok, out = self.start_on_z8(project)
        else:
            ok, out = start_answer(project, "", client.start_verdict(f"start {project} (clicked in aos-shell)"))
        self._cache.pop("sessions", None)
        if view["live"]:
            self._cache.pop(f"dialog-{view['live']['pid']}", None)
        return 200, {"ok": ok, **out}

    # ---- sessions on another machine (CFG-1321, aos/machines.py) ----
    def remote_view(self, key, console=False):
        """A session on another machine: what its snapshot carries plus its transcript view over the hop (cached VIEW_TTL s);
        a known project with no session there still gets a view, so its tab can offer Start it there. None for an unknown
        project or machine. `readonly` says why the input is off: "unreachable" (grey until it answers, Q-1321-3) or
        "outside-tmux" (no pane to type into there, Q-1321-7)."""
        project, mid = machines.split_key(key)
        self._background(f"snap-{mid}", machines.SNAP_TTL, lambda: self.machines.refresh(mid, self.persona_names()))   # fresh, off this thread
        s, rec, fl = self.machines.session(mid, project), self.machines.snapshot(mid), self.fleet()
        if not s and project not in {p["name"] for p in fl["projects"]}:
            return None
        up = rec["up"] is True
        view = {"project": project, "key": key, "machine": mid, "machine_label": self.machines.label(mid), "reachable": up, "since": rec["since"],
                "drivable": bool(s and s.get("drivable")), "live": None, "messages": [], "view": "console" if console else "chat",
                "confidential": bool(s and s.get("confidential")) or project in fl["screen_hidden"], "dialog": None,
                "statusline": (s or {}).get("statusline"), "readonly": None}
        if not s:
            return view
        view["live"] = self.with_state(key, {"status": s["status"], "pid": s["pid"], "context": s.get("context"), "worktree": s.get("worktree"),
                                             "wait": s.get("wait"),   # CFG-1756: the snapshot's workflow wait
                                             "stale": self.machines.stale(mid)})   # CFG-1766: that machine's probe failed — kept, marked
        view["readonly"] = "unreachable" if not up else None if s.get("drivable") else "outside-tmux"
        if s["status"] == "waiting":
            view["dialog"] = self.remote_question(key, s)
        if up and not view["confidential"]:
            kind = view["view"]
            view["messages"] = self._cached(f"view-{key}-{kind}", machines.VIEW_TTL,
                                            lambda: self.machines.transcript_view(mid, project, s["pid"], kind)) or []
        return view

    def remote_card(self, project, mid, d):
        """CFG-1511: the snapshot's AskUserQuestion as the card draws it. One its hook HOLDS there (`held`, with the session id) keeps
        its shape — answerable, the answer goes as data into that slot over the hop (ask.answer). One no hook holds — the transcript's
        open round (`ask-console`; a snapshot from before this change says `ask` without `held`) — is Claude Code's own picker in
        that console: read-only here, as locally since CFG-1503, and never typed into. The card names the machine (S3)."""
        label = self.machines.label(mid)
        if d.get("kind") == "permission" and d.get("held") and d.get("sid"):   # CFG-1542 S4: answered as data over the hop (perm.answer)
            return dict(d, label=f"{project} asks permission ({label})", machine=mid)
        if d.get("kind") == "ask" and d.get("held") and d.get("sid"):
            return dict(d, label=f"{project} asks ({label})", machine=mid)
        if d.get("kind") in ("ask", "ask-console"):
            return {"kind": "ask-console", "id": d.get("id"), "questions": d.get("questions") or [], "label": f"{project} asks in its console ({label})", "machine": mid}
        return dict(d, label=f"{project} asks ({label})", machine=mid)

    def remote_question(self, key, s):
        """The card of a waiting session on another machine: the snapshot's AskUserQuestion (every question of the round; held or
        read-only, remote_card); a permission or other dialog read from its screen over the hop (cached DIALOG_TTL s) — an
        AskUserQuestion read off that screen is read-only too (CFG-1511); a confidential session's is a kind only. The card names
        the machine (S3: the pinned card shows it)."""
        project, mid = machines.split_key(key)
        label = self.machines.label(mid)
        if s.get("confidential") or project in self.fleet()["screen_hidden"]:
            return {"kind": "confidential"}
        if s.get("dialog"):
            return self.remote_card(project, mid, s["dialog"])
        d = self._cached(f"dialog-{key}", DIALOG_TTL, lambda: machines.RemoteDialogClient(self.machines, mid).read(s["pid"]))
        if d and d.get("kind") in ("ask-single", "ask-multi"):   # a question on that screen: shown, never typed into (CFG-1503 / CFG-1511)
            return dict(console_card(project, d), label=f"{project} asks in its console ({label})", machine=mid)
        return dict(d, machine=mid) if d else {"kind": "console-only", "label": f"{project} waits at a question ({label})", "options": [],
                                               "question": None, "machine": mid}

    def remote_beat(self):
        """CFG-1511: the page's poll beats the other machines' hooks too — `ask.beat` over the hop once machines.BEAT_EVERY s have
        passed for that machine, off the request thread — so a question asked THERE is held for this card (afd-ask.sh there reads
        its own .afos exactly as the one here reads this machine's)."""
        for m in self.machines.remote:
            if self.machines.beat_due(m["id"]):
                self._background(f"askbeat-{m['id']}", 0, lambda mid=m["id"]: self.machines.beat(mid))

    def remote_gone(self):
        """The page's pagehide beacon, forwarded (`ask.gone`): "no viewer" there, as here; the next poll beats again at once."""
        for m in self.machines.remote:
            self._background(f"askgone-{m['id']}", 0, lambda mid=m["id"]: self.machines.gone(mid))

    def start_on_z8(self, project):
        """CFG-1530: `z8-session.sh <project>` opens tmux <project>-z8 on the Z8's Qwen4 → (ok, {"error": its reason})."""
        script = self.cfg.z8_session or os.path.join(self.cfg.fleet_root, "setup", "scripts", "z8-session.sh")
        try:
            r = subprocess.run([script, project], capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, {"error": f"could not start {project} on the Z8 ({type(e).__name__})"}
        if r.returncode == 0:
            return True, {"note": (r.stdout.strip().splitlines() or [""])[-1]}
        return False, {"error": (r.stderr.strip().splitlines() or [f"z8-session exit {r.returncode}"])[-1]}

    def remote_verb(self, key, verb, body, resolved=None):
        """A tab's send / start / answer for a session on another machine (S2, S3): the local answers plus why "unreachable"
        (nothing sent while the machine is down) and "readonly" (a session outside tmux there). Files go to that machine's
        inbox first (`put`, Q-1321-5) and the line names their paths THERE; the typing gate runs and logs on that machine."""
        project, mid = machines.split_key(key)
        label, view = self.machines.label(mid), self.remote_view(key)
        if view is None:
            return 404, {"error": "unknown project"}
        client, out = machines.RemoteFleetClient(self.machines, mid, project), {}
        if verb == "start":
            ok, out = start_answer(project, f" on {label}", client.start_verdict(f"start {project} on {label} (clicked in aos-shell)"))
            self._cache.pop(f"snap-{mid}", None)
            return 200, {"ok": ok, "machine": mid, **out}
        if not view["live"]:
            return 200, {"ok": False, "why": "not-running", "error": f"{project} has no live session on {label}"}
        if not view["reachable"]:
            return 200, {"ok": False, "why": "unreachable", "error": f"{label} is unreachable — nothing sent"}
        # CFG-1511: a round for a question its hook HOLDS goes into the slot as data — no pane is needed, so a session outside tmux
        # takes it (remote_answer still refuses an unheld one); a typed line and a screen dialog's pick need the pane as before
        slot_round = verb == "answer" and (isinstance(body.get("answers"), list) or body.get("decline") or "chat" in body)
        if not view["drivable"] and not slot_round:
            return 200, {"ok": False, "why": "readonly", "error": f"{project} on {label} runs outside tmux, so nothing can be typed into it from here — type in its terminal"}
        if verb == "answer":
            ok, out = self.remote_answer(key, view, body)
        else:
            # the chips (CFG-1265): ids AFOS listed, never a path — or, from Home (chat_remote), the ones /api/chat resolved
            files, err = (resolved, None) if resolved is not None else self.resolve_refs(body.get("files"))
            if err:
                return 400, {"ok": False, "error": err}
            try:
                files = self.machines.remote_files(mid, files)
            except machines.PutError as e:
                return 400, {"ok": False, "error": str(e)}
            if files is None:
                return 200, {"ok": False, "why": "unreachable", "error": f"{label} is unreachable — the files were not copied, nothing sent"}
            if len(str(body.get("text", ""))) > MAX_LINE:
                return 400, {"ok": False, "error": TOO_LONG}
            line = self.with_page(attachments.session_line(str(body.get("text", "")).strip(), files), body.get("page"))   # CFG-1751
            line = uictx.attach(line, body.get("ui"), self.desk_name())   # what he is looking at, last (CFG-1441)
            d = view.get("dialog") or {}
            if line and d.get("held") and d.get("sid"):   # CFG-1746: its hook holds a question or permission for AFOS there — a typed line would
                # reach that session's prompt hook as a console line and CLOSE it (lib-afd-askslot.sh's console rule); nothing goes over the
                # hop (the gate there refuses too, rs_hook_holds) — the page says: answer it in the card, then send the line again
                self.log_send(key, "refused", "dialog", line)
                return 200, {"ok": False, "why": "dialog", "error": f"{project} on {label} waits at a question held for AFOS — answer it in its card, then send your line again"}
            r = client.deliver(line) if line else {"ok": False, "why": "empty", "rc": 0, "detail": ""}
            self.log_send(key, "delivered" if r["ok"] else "refused", None if r["ok"] else r.get("why"), line)
            ok = r["ok"]
            if ok:
                out["sent"] = " ".join(line.split())
            elif r.get("detail"):
                out["error"] = r["detail"]
            if r["why"] in ("dialog", "unreachable"):
                out["why"] = r["why"]
        self._cache.pop(f"snap-{mid}", None)
        self._cache.pop(f"dialog-{key}", None)
        return 200, {"ok": ok, **out}

    def remote_answer(self, key, view, body):
        """(ok, extra) for an answer to a session on another machine. CFG-1511 (the owner, Q-1503-B5): a round — answers, Decline,
        "Chat about this" (its line in the record) — goes as DATA into the slot the session's hook holds THERE (`ask.answer` over
        the hop), after the question is read again: a round that changed gets nothing, one no hook holds is Claude Code's own picker
        in that console and is refused (`console`, as locally since CFG-1503) — the keystroke driver is never run for a question.
        A single pick still answers the SCREEN dialog the card showed (a permission prompt) through the driver's answer-dialog."""
        project, mid = machines.split_key(key)
        pid = view["live"]["pid"]
        if view["confidential"]:
            return False, {"why": "closed", "error": "this session takes no answers from here"}
        if "permission" in body:   # CFG-1542 S4: the permission card's answer into the slot afd-permission.sh holds THERE (perm.answer)
            d = self.machines.question_now(mid, project)
            if not d or d.get("kind") != "permission" or d.get("id") != body.get("id"):
                return False, {"why": "changed", "error": "the permission request changed or was answered in its console — nothing sent"}
            if not (d.get("held") and d.get("sid")):
                return False, {"why": "changed", "error": "this permission request is no longer held for AFOS — nothing sent"}
            r = self.machines.answer_slot(mid, d["sid"], d["id"], {"permission": body["permission"]}, verb="perm.answer")
            return bool(r.get("ok")), ({} if r.get("ok") else {"why": r.get("why") or "hop", "error": r.get("error") or "the answer did not reach the session"})
        if not (isinstance(body.get("answers"), list) or body.get("decline") or "chat" in body):
            d = self._cached(f"dialog-{key}", DIALOG_TTL, lambda: machines.RemoteDialogClient(self.machines, mid).read(pid))
            if d and d.get("kind") in ("ask-single", "ask-multi"):   # an AskUserQuestion on that screen is never typed into
                return False, {"why": "console", "error": CONSOLE_ONLY}
            picks = [int(p) for p in body.get("picks", []) if str(p).isdigit()]
            return machines.RemoteDialogClient(self.machines, mid).answer(pid, picks, str(body.get("text") or "")[:TEXT_MAX].strip() or None), {}
        ask = self.machines.question_now(mid, project)
        if not ask or ask.get("id") != body.get("id"):
            return False, {"why": "changed", "error": "the question changed or was answered in its console — nothing sent"}
        if not (ask.get("held") and ask.get("sid")):
            return False, {"why": "console", "error": CONSOLE_ONLY}
        r = self.machines.answer_slot(mid, ask["sid"], ask["id"], {k: body[k] for k in ("answers", "decline", "chat") if k in body})
        return bool(r.get("ok")), ({} if r.get("ok") else {"why": r.get("why") or "hop", "error": r.get("error") or "the answer did not reach the session"})

    # ---- care, loop, AFK and DND (CFG-1259, UN-111) and the usage (CFG-1269, UN-118) ----
    def night_paths(self):
        return nightcare.paths(self.cfg.home, os.environ)

    def user_info(self):
        """The account chip's name (UN-115): the fleet's user profile — the "Your profile" insight source — unless the user
        declined it, else the account the shell runs as."""
        declined = load_json(self._p("permissions.json"), {}).get("profile") == "declined"
        name = None if declined else nightcare.user_name(self._read("global/foundation/user-profile.md"))
        return {"name": name, "from": "profile"} if name else {"name": getpass.getuser().capitalize(), "from": "account"}

    def parked_all(self):
        """Every present project's parked decisions (Q-AFOS-PARKED) the user has not answered yet (CFG-1430: the record
        parked-answer-record.sh leaves closes one); a confidential one's are a count only."""
        fl, out = self.fleet(), {}
        answered = nightcare.answered_ids(self.night_paths()["answered"])
        for p in fl["projects"]:
            ds = nightcare.parked_in(p["path"], answered) if p["path"] and os.path.isdir(p["path"]) else []
            if ds:
                out[p["name"]] = [{"id": None, "text": None} for _ in ds] if p["name"] in fl["screen_hidden"] else ds
        return out

    def fleet_state(self):
        """GET /api/fleet-state, polled by the page: the moon, the account chip, the session tabs' ↻ ☾ badge and ring, the
        top line's long-running tasks (GPI jobs, GPU leases), the Coordinator lines being typed."""
        p, now = self.night_paths(), time.time()
        fl, live, care = self.fleet(), self.sessions(), nightcare.read_care(p["care"])
        by, conf = {x["name"]: x for x in fl["projects"]}, fl["screen_hidden"]
        parked = self._cached("parked", 30, self.parked_all)
        sessions, recs, flags = {}, {}, autocls.flag_dir(self.cfg.home, os.environ)
        # every card's leases are jobs (CFG-1679): this machine's card and each remote card, read off this thread as the glance does
        first = self.first_resource()
        raws = {**({first: self._cached("leases", 30, self.lease_raw)} if first else {}), **self._cached("remote-leases", 30, self.remote_leases)}
        names, leases = self.persona_names(), nightcare.all_lease_tasks(raws)
        for name in sorted(set(live) | set(parked)):
            lv, s = live.get(name), {"live": False, "loop": None, "care": False, "ctx": None, "parked": parked.get(name, []),
                                     "autocls": None, "idle_s": None, "question": False, "persona": None, "state": "off", "asked_at": None,
                                     "sid": None, "ending": None, "worktree": None, "wait": None, "deny": None, "stale": None}
            if lv:
                s["stale"] = lv.get("stale")   # CFG-1766: the list failed — kept from the last good one, "status unknown — probe slow (…)"
                s["worktree"] = worktree_shown(lv.get("worktree"), name in conf)   # CFG-1531: it runs in a worktree of its project — the tab's badge
                rec = recs[name] = self.session_record(lv["pid"]) or {}
                path = self.transcript_for(lv["pid"])
                # which session this is (CFG-1333): its pid and Claude Code session id — a tab closed for this one comes back
                # with the next (a new pid, or the same pid after /clear)
                s["sid"] = f"{lv['pid']}:{rec.get('sessionId') or ''}"
                # the ? badge on its tab and tile (Q-1283-SIGNAL): the record says waiting, or its transcript holds an open question
                st, wait = self.status_wait(lv["pid"], rec.get("status") or lv["status"], path)   # CFG-1752: a workflow wait reads as "shell"
                s["question"] = st == "waiting" or self.asks_now(lv["pid"], path)
                s["wait"] = None if s["question"] else turn.wait_shown(wait, name in conf)   # CFG-1756: name, phase, runtime — the tab's label
                s["deny"] = None if s["question"] else self.deny_now(lv["pid"], st)   # CFG-1768: the auto-mode refusal on a busy screen
                # whose session it is now (CFG-1289, Q-1289): the persona answering there, else the hook's, else the Coordinator
                sc = self.pscan(lv["pid"], path, names)
                s["persona"] = "persona:" + sc["persona"] if sc["persona"] else self.PERSONAS[0]
                s["asked_at"], s["_status"] = sc["asked_at"], st
                loop = nightcare.loop_view(nightcare.read_loop(p["loops"], lv["pid"]))
                if loop and name in conf:   # a confidential session: its status only, never its items
                    loop = dict(loop, items=[], left="looping" if loop["on"] else "loop ended")
                s.update(live=True, loop=loop, care=nightcare.covers(care, name, (by.get(name) or {}).get("path")),
                         caretaker=bool(care) and care["project"] == name,
                         ctx=nightcare.ring(lv.get("context"), nightcare.read_sidecar(p["sidecars"], rec.get("sessionId"))),
                         autocls=autocls.view(autocls.read_flag(flags, lv["pid"]), now), idle_s=autocls.idle_seconds(rec, now))
                # shutting down? (CFG-1451): AFOS's own job, a live remote-session driver, the user's own `end` armed as a watcher —
                # the tab's × blinks red from this, so a reloaded page shows it too; or restarting (CFG-1477): its ↻ blinks yellow
                s["ending"] = self.ending_now(lv["pid"], now, self._ending.get(name), rec, care)
                self.mail_poll(name, self._mail_ctx(name))   # CFG-1705: the acks its hook left, an idle session woken, the lines nobody will read
            sessions[name] = s
        # the other machines' sessions (CFG-1321), keyed project@machine — the same project here and there is two tabs
        # (Q-1321-2) — and every session says where it runs (Q-1321-1: a chip on each); the remote reads run off this thread
        asked = live
        if self.machines.enabled:
            for s in sessions.values():
                s["machine"], s["reachable"] = self.machines.this, True
            remote = self.machines.remote_sessions(names, self._background, self.PERSONAS[0])
            sessions.update(remote)
            asked = {**live, **self.machines.remote_live(remote)}
        status = nightcare.read_json(p["cswap"])
        gpi = nightcare.gpi_entries(nightcare.read_json(p["gpi"]), now, self._cached("tmux", 10, self.tmux_live))
        tasks = [j for j, _ in gpi] + (self.machines.remote_tasks() if self.machines.enabled else []) + leases   # CFG-1654: every machine's jobs
        bg = self.background(fl, live, recs, now, gpi, leases)
        self.set_states(sessions, bg, leases, conf)
        # every waiting question with its card, oldest first (CFG-1329): the pinned card in every tab; the flags above are
        # its only source, so the "?" on a tab, a tile or a face always has this card behind it
        questions = self.questions_view(sessions, asked, conf, now)
        dnd, afk = nightcare.read_flag(p["dnd"]), nightcare.read_flag(p["afk"])
        if self.coord_remote():   # CFG-1654: care, DND and AFK are the files on the Coordinator's machine, read there
            n = self.machines.night(machines.split_key(self.coord_key)[1]) or {}
            off = {"on": False, "since": None}
            care, dnd, afk = n.get("care"), n.get("dnd") or off, n.get("afk") or off
        st = self.autocls_settings()
        total, by_machine = self.machines.live_counts(sessions)   # the 3–5 warning counts both machines (Q-1321-10)
        return {"user": self._cached("user", 60, self.user_info), "dnd": dnd, "afk": afk,
                "machines": self.machines.view(), "live_total": total, "live_by_machine": by_machine,
                "care": care, "care_default": autocls.read_care_default(autocls.care_default_path(self.cfg.home, os.environ), os.environ),
                "night": dnd["on"], "autocls": {"on": st["auto_cls"], "care_threshold": st["care_threshold"]},
                "usage": nightcare.weekly(status), "accounts": nightcare.accounts(status), "tasks": tasks, "sessions": sessions, "questions": questions,
                # the list behind `sessions` answered (CFG-1391): a failed one is no session at all, which must not close a tab
                "sessions_read": self.sessions_read,
                # CFG-1766: whether this machine's list answered; failed: the label every kept session carries as `stale`
                "probe": {"ok": False, **self.probe.mark()} if self.probe.failing else {"ok": True},
                "parked": [dict(d, project=n) for n in sorted(parked) for d in parked[n]],
                "parked_total": sum(len(v) for v in parked.values()), "coordinator": self.coord_key,
                "opens": self.opens.pending(),   # what a session opened for him, waiting for a page to show it (CFG-1474)
                "pads": self.pads.view(),   # the open scratchpads with their files' versions: an outside save reaches the tab (CFG-1214)
                "sending": self.night_job(), "background": bg, "glance": self.glance(),
                "ending": self.ending_view(now),   # AFOS's own end / interrupt jobs: running, interrupting, done, failed, interrupted (CFG-1451)
                # each persona's dots (CFG-1289) and the order the page sorts and collapses them in (Q-1289-ONEDOT)
                "personas": self.personas_view(sessions), "urgency": list(pstate.URGENCY),
                "build": self.build,   # the served code (CFG-1342): another one than the page's → its Reload notice
                "hands_ext": self.hands_ext(),   # the paired afos-hands against the one that ships (CFG-1443): older → a notice
                "here": self.here_view()}   # which machine answers, the fallback switch (CFG-1302 S2): another machine → the page reloads

    def hands_ext(self):
        """CFG-1443 (the user: "... indicate also if the browser extension was included in the update and which browser
        extension"): None while no browser is paired, else {loaded, shipped, notice} — loaded the version the paired
        afos-hands said in its hello (None: a copy from before 0.12, which did not say it), shipped extension/afos-hands'
        manifest, notice the page's words while the loaded one is older (aos/extcheck.py), else None. CFG-1443 reopened: copy
        the version of the copy the browser loads from (C:\\AFOS\\afos-hands on WSL, AFOS_EXT_LOADED_DIR; None: not known) —
        a copy behind too must be copied before a reload helps, and the notice says so."""
        paired, loaded = self.hands.loaded_version()
        if not paired:
            return None
        shipped = self._cached("hands-shipped", 60, lambda: extcheck.manifest_version(os.path.join(HERE, "extension", "afos-hands")))
        root = extcheck.loaded_root()
        copy = self._cached("hands-copy:" + str(root), 60, lambda: extcheck.manifest_version(os.path.join(root, "afos-hands")) if root else None)
        return {"loaded": loaded, "shipped": shipped, "copy": copy,
                "notice": extcheck.notice(loaded, shipped, copy=copy, where=extcheck.copy_label(root, "afos-hands"))}

    def set_states(self, sessions, bg, leases, conf):
        """Each live session's state and why from the signals of the fleet state (CFG-1289, Q-1289-COLOURS) — what its
        persona dot shows — kept for its project tile and session tab too (CFG-1344)."""
        for name, s in sessions.items():
            if s["live"]:
                failed, gpu = pstate.failed_why(bg.get(name), name in conf), pstate.gpu_queue(leases, name)
                s["why"] = failed or gpu
                s["state"] = pstate.session_state(s.pop("_status"), question=s["question"], gpu=bool(gpu), failed=failed,
                                                  restarting=(s["autocls"] or {}).get("state") in ("woken", "running"))
                # CFG-1756: an error, the GPU queue or a restart says more; CFG-1796: an agents wait rides with idle too (the turn is over)
                if s.get("wait") and s["state"] != "idle":
                    s["wait"] = None
                if s.get("wait") and not s["why"]:   # the hover's why: "waiting on workflow <name> · 1/2 · 55m50s"
                    s["why"] = s["wait"].get("label")
                if s.get("deny") and s["state"] != "working":   # CFG-1768: the refusal is a working session's line; anything else says more
                    s["deny"] = None
                if s.get("deny") and not s["why"]:   # the hover's why: the console's own row
                    s["why"] = s["deny"].get("label")
        # CFG-1756 / CFG-1768: "wait" and "deny" only while there is one — a tile's and tab's live keeps its shape otherwise
        self._cache["live-states"] = (time.time(), {n: {"state": s["state"], "why": s["why"], **({"wait": s["wait"]} if s.get("wait") else {}),
                                                        **({"deny": s["deny"]} if s.get("deny") else {})}
                                                    for n, s in sessions.items() if s["live"]})

    def live_states(self):
        """{project: {"state", "why"}} of every live session, as its persona dot has it — from the last fleet state, which
        the page polls every 5 s, read again when older than LIVE_STATE_TTL s. CFG-1344: the DEV saw the Coordinator's dot for a
        project in error while that project's tile and tab said idle — "but then <it> should have shown the error dot as
        well"."""
        hit = self._cache.get("live-states")
        if not hit or time.time() - hit[0] >= LIVE_STATE_TTL:
            self.fleet_state()
            hit = self._cache["live-states"]
        return hit[1]

    def with_state(self, name, lv):
        """A live session as its project tile and session tab get it: its status and context, and its persona dot's state
        and why (CFG-1344) — none yet for a session the last fleet state did not list."""
        if not lv:
            return lv
        out = {**lv, "state": None, "why": None, **self.live_states().get(name, {})}
        if "wait" in lv:   # CFG-1756: live_now's own fresh read wins over the last fleet state's
            out["wait"] = lv["wait"]
        return out

    # ---- the top row at a glance (UN-121): under Performance, Infrastructure and Settings (Home's dots are placeholders) ----
    def glance(self):
        """The VRAM bar's numbers (CFG-1284: the whole card, the fleet's lease as the tick), one dot per probed machine
        plus AFD (CFG-1285) and the worst dependency dot (CFG-1286) — the last two from values refreshed off this thread."""
        return {"vram": infra.vram_segments(self._cached("vram", VRAM_TTL, self.gpu_card), self._cached("leases", 30, self.lease_raw),
                                            self.remote_loads(), self._cached("remote-leases", 30, self.remote_leases),
                                            machines=self.gpu_remotes(), here=self.local_gpu()),
                "infra": infra.infra_dots(self._background("infrastructure", INFRA_TTL, self.infrastructure)),
                "deps": deps.worst(self.deps_view())}

    # ---- the machines with cards (CFG-1712): this one is machines.json's "this", every other one is read over ssh ----
    def local_gpu(self):
        """This machine as Performance names it, with its cards' AFD leases (aos/infra.py local_machine)."""
        this = self.machines.this
        label = next((m["label"] for m in (self.machines.cfg or {}).get("machines", []) if m["id"] == this), None)
        return infra.local_machine(this, label)

    def first_resource(self):
        r = self.local_gpu()["resources"]
        return r[0] if r else None

    def gpu_remotes(self):
        return infra.remote_gpu_machines(self.machines.this)

    def load_hop(self, host):
        """machines.json's entry for the machine with cards at host when AFOS's own key reaches it, else None (the fleet key)."""
        m = next((x for x in self.gpu_remotes() if x["host"] == host), None)
        return infra.hop_of(m, self.machines.cfg) if m else None

    def remote_loads(self):
        """{host: its CPU, memory and cards} for the machines with cards besides this one (CFG-1314), each kept fresh off the
        request thread on the VRAM line's pace — None for one not answered yet or not reachable."""
        return {m["host"]: self._background("remote-" + m["host"], VRAM_TTL, lambda h=m["host"]: self.remote_load(h))
                for m in self.gpu_remotes()}

    def remote_leases(self):
        """{resource: AFD's answer} for every card but this machine's first (lease_raw reads that one)."""
        first, rest = self.first_resource(), self.local_gpu()["resources"][1:]
        return {r: self.remote_lease_raw(r) for r in (*rest, *(r for m in self.gpu_remotes() for r in m["resources"])) if r != first}

    def deps_view(self):
        """GET /api/deps: Settings' version rows (CFG-1286); None until the first read finished."""
        return self._background("deps", DEPS_TTL, self.deps_read)

    # ---- the automatic cls (CFG-1242 S2, aos/autocls.py): AFOS records, the session acts ----
    def autocls_settings(self):
        return autocls.load_settings(self._p("autocls.json"))

    def autocls_exempt(self, name, pid, care, by, loops):
        """Left to care (an active shift that covers the session, or the caretaker itself) or to its loop (Q-1242-WHO)."""
        lp = nightcare.read_loop(loops, pid)
        return nightcare.covers(care, name, (by.get(name) or {}).get("path")) or bool(care and care["project"] == name) \
            or bool(lp and lp["state"] == "active")

    def autocls_tick(self, now=None):
        """The rules on every live session, every AUTOCLS_TICK s on the live shell: each session's flag written, kept or
        removed (aos/autocls.py decide); flags of pids that are gone go too. Never types, never reads a chat."""
        now = int(now or time.time())
        p, st = self.night_paths(), self.autocls_settings()
        d = autocls.flag_dir(self.cfg.home, os.environ)
        fl, live, care = self.fleet(), self.sessions(), nightcare.read_care(p["care"])
        by, seen = {x["name"]: x for x in fl["projects"]}, set()
        for name, lv in live.items():
            pid = lv["pid"]
            seen.add(pid)
            rec = self.session_record(pid) or {}
            ctx = nightcare.ring(lv.get("context"), nightcare.read_sidecar(p["sidecars"], rec.get("sessionId")))
            flag = autocls.read_flag(d, pid)
            new = autocls.decide(flag, rec.get("sessionId"), ctx["pct"] if ctx else None, rec.get("status") or lv.get("status"),
                                 autocls.idle_seconds(rec, now), now, st["auto_cls"], self.autocls_exempt(name, pid, care, by, p["loops"]))
            if new is None and flag:
                autocls.remove_flag(d, pid)
            elif new is not None and new != flag:
                autocls.write_flag(d, pid, new)
        for pid in autocls.flag_pids(d):
            if pid not in seen and not self.pid_alive(pid):
                autocls.remove_flag(d, pid)

    def autocls_settings_op(self, body):
        """POST /api/autocls/settings: the switch (off by default) and care's default restart limit, which also goes to the
        fleet's ~/.afd-care-default so `care` and `loop` read it (the DEV: "that number goes under settings in afos")."""
        st, why = autocls.save_settings(self._p("autocls.json"), body)
        if why:
            return 400, {"ok": False, "error": why}
        if isinstance(body, dict) and "care_threshold" in body:
            autocls.write_care_default(autocls.care_default_path(self.cfg.home, os.environ), st["care_threshold"])
        return 200, {"ok": True, "settings": st}

    def autocls_op(self, project, body):
        """POST /api/session/<p>/autocls {"op": "postpone"}: the click on the countdown (Q-1242-CANCEL) — the cls moves to
        the end of that session's next turn, once. Nothing is typed: the session's hooks read the flag."""
        if not isinstance(body, dict) or body.get("op") != "postpone":
            return 400, {"ok": False, "error": "unknown action (postpone)"}
        lv = self.sessions().get(project)
        d = autocls.flag_dir(self.cfg.home, os.environ)
        flag = autocls.read_flag(d, lv["pid"]) if lv else None
        if not flag:
            return 404, {"ok": False, "error": f"no automatic cls is pending for {project}"}
        new, why = autocls.postpone(flag)
        if why:
            return 409, {"ok": False, "error": why}
        autocls.write_flag(d, lv["pid"], new)
        return 200, {"ok": True, "autocls": autocls.view(new, time.time())}

    def background(self, fl, live, recs, now, gpi, leases):
        """Each session's background work for its chat window (CFG-1270, UN-118: "the background agents are not visible from
        the chat window"): a live session's subagents (aos/agents.py) and any project's tmux jobs — GPI's, by the project
        tmux-launch.sh pinned on their tmux session. A confidential session's: what runs and since when, never what."""
        table = self._cached("tmux-projects", 10, self.tmux_projects)
        jobs = self.finished.keep(agents.jobs_by_project(gpi, table, fl["projects"], leases), now)
        out = {}
        for name in sorted(set(live) | set(jobs)):
            lv, rec = live.get(name), recs.get(name) or {}
            path = lv and self._cached(f"tpath-{lv['pid']}-{rec.get('sessionId')}", 60, lambda pid=lv["pid"]: self.transcript_for(pid))
            since = rec["startedAt"] / 1000 if isinstance(rec.get("startedAt"), (int, float)) else None
            b = {"agents": agents.agent_list(path, self.notices, now, since) if path else [], "jobs": jobs.get(name, [])}
            if b["agents"] or b["jobs"]:
                out[name] = agents.redact(b) if name in fl["screen_hidden"] else b
        return out

    def night_job(self):
        """The Coordinator lines being typed (or the last ones), as a copy: their thread changes them meanwhile."""
        job = self._night
        if not job:
            return None
        return {"op": job["op"], "done": job["done"], "started": job["started"], "lines": [dict(s) for s in list(job["lines"])]}

    # ---- the Coordinator by its key (self.coord_key): this machine's, or another machine's over the hop ----
    def coord_remote(self):
        return self.machines.is_remote(self.coord_key)

    def coord_client(self):
        """The fleet client that types into the Coordinator session: the local script, or the hop to its machine."""
        if self.coord_remote():
            proj, mid = machines.split_key(self.coord_key)
            return machines.RemoteFleetClient(self.machines, mid, proj)
        return self.fleet_client

    def coord_live(self, live=None):
        """The Coordinator's live row {status, pid, context}, or None: from `live` (this machine's list; read when None), or
        from its machine's last snapshot (refreshed off this thread) when it runs elsewhere."""
        if not self.coord_remote():
            return (self.sessions() if live is None else live or {}).get(self.coord_key)
        proj, mid = machines.split_key(self.coord_key)
        self._background(f"snap-{mid}", machines.SNAP_TTL, lambda: self.machines.refresh(mid, self.persona_names()))
        s = self.machines.session(mid, proj)
        return {"status": s["status"], "pid": s["pid"], "context": s.get("context")} if s else None

    def coord_peers(self):
        """The other live sessions on the Coordinator's machine (the care line's projects)."""
        if not self.coord_remote():
            return set(self.fleet_client.sessions()) - {self.coord_key}
        proj, mid = machines.split_key(self.coord_key)
        return {s["project"] for s in (self.machines.snapshot(mid)["data"] or {}).get("sessions", [])} - {proj}

    def coord_status(self):
        """The Coordinator's status now: its own record, else the session list's (both read fresh); over the hop the snapshot's."""
        if self.coord_remote():
            return (self.coord_live() or {}).get("status")
        lv = self.fleet_client.sessions().get(self.coord_key)
        if not lv:
            return None
        return self.status_now(lv["pid"], (self.session_record(lv["pid"]) or {}).get("status") or lv["status"], self.transcript_for(lv["pid"]))

    def wait_idle(self):
        for _ in range(int(NIGHT_WAIT / NIGHT_POLL)):
            if self.coord_status() != "busy":   # CFG-1736: "shell" takes the line too
                return True
            self.sleep(NIGHT_POLL)
        return False

    def night_op(self, body):
        """POST /api/night → (status, answer). The moon (Q-AFOS-NIGHT): on = good night (`dnd`, then `care`), off = good
        morning (`dnd off`, `care off`); its ▾'s switches: dnd, care (scope, limit) — each typed into the Coordinator
        session as the whole message, in its own thread, one line at a time while it is idle; afk through the afd CLI — or, with
        the Coordinator on another machine, typed there as `afk` / `afk off` (CFG-1654: `afd afk` writes ~/.afd-afk where it
        runs, and the hooks read it on the Coordinator's machine)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "afk" and not self.coord_remote():
            return self.afk_switch(bool(body.get("on")))
        what = {"on": "good night: the moon", "off": "good morning: the moon", "dnd": "do not disturb: the moon's ▾",
                "care": "care: the moon's ▾", "afk": "afk: the moon's ▾"}.get(op)
        if op == "afk":
            lines = ["afk" if body.get("on") else "afk off"]
        elif op == "care":
            line, why = nightcare.care_line(bool(body.get("on")), body.get("projects") or [], body.get("threshold"),
                                            self.coord_peers())
            if why:
                return 400, {"ok": False, "error": why}
            lines = [line]
        else:
            lines = nightcare.night_lines(op, on=bool(body.get("on"))) if what else None
        if not lines:
            return 400, {"ok": False, "error": "unknown night action (on, off, dnd, care, afk)"}
        c = self.coord_key
        if self.cfg.brain != "fleet":
            return 409, {"ok": False, "error": "AFOS talks to a model endpoint here, not to the Coordinator session, so nothing can switch care or DND"}
        if not self.coord_live(None if self.coord_remote() else self.fleet_client.sessions()):
            return 409, {"ok": False, "error": f"The Coordinator session ({c}) is not running, so nothing switched. Start it with: af {c}"}
        with self.lock:
            if self._night and not self._night["done"]:
                return 409, {"ok": False, "error": "still typing the last switch into the Coordinator — a moment, please"}
            job = self._night = {"op": op, "done": False, "started": time.time(),
                                 "lines": [{"line": l, "state": "waiting", "why": None} for l in lines]}
        self.spawn(lambda: self._run_night(job, what))
        return 200, {"ok": True, "lines": lines}

    def _run_night(self, job, what):
        try:
            for i, step in enumerate(job["lines"]):
                if i:
                    self.sleep(NIGHT_SETTLE)   # the last line's turn has started
                self.wait_idle()
                step["state"] = "typing"
                r = self.coord_client().deliver(step["line"], ordered=f"{step['line']} — {what}, clicked in aos-shell")
                if r["ok"]:
                    step["state"] = "sent"
                    continue
                step.update(state="failed", why=r["why"] or "other", detail=r["detail"])
                for rest in job["lines"][i + 1:]:
                    rest["state"] = "skipped"
                break
        except Exception as e:  # noqa: BLE001 — the job must end, whatever a script does
            for step in job["lines"]:
                if step["state"] in ("waiting", "typing"):
                    step.update(state="failed", why="other", detail=type(e).__name__)
        finally:
            job["done"] = True
            self._cache.pop("sessions", None)

    def afk_switch(self, on):
        """AFK alone (the ▾'s switch): `afd afk on|off`, as the fleet's `afk` quick command runs it — no turn of the
        Coordinator needed. On a real host the afd on PATH; in tests only a stub named in the config."""
        cli = self.cfg.afd_cli or ((shutil.which("afd") or os.path.expanduser("~/.local/bin/afd")) if self.cfg.platform else "")
        if not cli or not os.path.isfile(cli):
            return 409, {"ok": False, "error": "the afd CLI is not on this machine, so AFK is unchanged"}
        try:
            r = subprocess.run([cli, "afk", "on" if on else "off"], capture_output=True, text=True, timeout=15)
        except (OSError, subprocess.TimeoutExpired) as e:
            return 200, {"ok": False, "error": f"afd did not answer ({type(e).__name__}); AFK may be unchanged"}
        if r.returncode:
            return 200, {"ok": False, "error": ((r.stderr or r.stdout).strip()[-200:] or f"afd exited {r.returncode}")}
        return 200, {"ok": True, "afk": on}

    def loop_op(self, project, body):
        """A tab's ↻▾ (Q-AFOS-TABSTATE): `loop …` / `loop off` typed into THAT session as the whole message, through the
        path the tab's own send uses."""
        line, why = nightcare.loop_line(body)
        if why:
            return 400, {"ok": False, "error": why}
        if not self.sessions().get(project):
            return 409, {"ok": False, "error": f"{project} is not running: start its session first, then loop it"}
        r = self.fleet_client.at(project).deliver(line, ordered=f"{line} — the {project} tab's loop control, clicked in aos-shell")
        self._cache.pop("sessions", None)
        out = {"ok": r["ok"], "sent": line}
        if not r["ok"]:
            out.update(why=r["why"], error=r["detail"])
        return 200, out

    # ---- the × on a session tab (CFG-1451; aos/ending.py) ----
    def end_op(self, project, body):
        """POST /api/session/<p>/end {"op": "end" | "interrupt"}. end (his Yes to "Do you want to end this session?"): the
        session's OWN `end` — fleet-session.sh stop = remote-session.sh end-exit: `end`, the full shutdown with its handover
        pushed, then /exit once "Shutdown complete" is in its transcript — through the typing gate with the click as --ordered,
        in its own thread; the page watches `ending` in the fleet state and drops the tab once the driver reports the pid gone.
        The window is never killed. interrupt (his Yes to "Session is already shutting down. Interrupt the shutdown?"):
        fleet-session.sh interrupt — the driver ended, a pending watcher cancelled, ONE Esc, the session told — for a shutdown
        AFOS started or any other the fleet state shows (a driver's, the console's own `end`). A session on another machine
        (CFG-1321): its end goes over the hop as `stop`; its interrupt is not done over the hop yet (the job says so)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op not in ("end", "interrupt"):
            return 400, {"ok": False, "error": "an op, please: end or interrupt"}
        if self.cfg.brain != "fleet":
            return 409, {"ok": False, "error": "AFOS talks to a model endpoint here, not to the sessions, so nothing can end one"}
        remote = self.machines.is_remote(project)
        lv = (self.remote_view(project) or {}).get("live") if remote else self.sessions().get(project)
        if not lv:
            return 409, {"ok": False, "error": f"{project} is not running — nothing to end"}
        now = time.time()
        with self.lock:
            job = self._ending.get(project)
            cur = None if remote else self.ending_now(lv["pid"], now)
            under_way = ending.active(job) or cur is not None
            if op == "end":
                if under_way:   # CFG-1477: a clear-and-restart is said as one, never as a shutdown
                    restart = not ending.active(job) and cur["restart"]
                    return 409, {"ok": False, "error": f"{project} is restarting for fresh context — it can be ended once it has restarted"
                                 if restart else f"{project} is already shutting down"}
                job = self._ending[project] = ending.new_job(now)
                self.spawn(lambda: self._run_end(project, job))
                return 200, {"ok": True, "op": "end"}
            if not under_way:
                return 409, {"ok": False, "error": f"no shutdown is running in {project} — nothing to interrupt"}
            if not ending.active(job):   # a shutdown AFOS did not start: the interrupt alone is the job
                job = self._ending[project] = ending.new_job(now, end=False)
            if job["interrupt"] == "running":
                return 409, {"ok": False, "error": f"{project}'s shutdown is being interrupted already — a moment"}
            ending.interrupt_started(job, now)
        self.spawn(lambda: self._run_interrupt(project, job))
        return 200, {"ok": True, "op": "interrupt"}

    def ending_now(self, pid, now, job=None, rec=None, care=False):
        """`sessions[p].ending` for the live local session <pid> (CFG-1451, aos/ending.py of) with its `restart` (CFG-1477): the
        follow dir, plus what decides whether shutdown-follow types `startup` after its /clear — care (passed when already read;
        False = read it here), this pid's loop, AFOS's automatic-cls flag — and the session's id now (`rec`, its record: a watcher
        record that outlived its /clear)."""
        p = self.night_paths()
        rec = (self.session_record(pid) or {}) if rec is None else rec
        return ending.of(p["follow"], pid, now, job, care=nightcare.read_care(p["care"]) if care is False else care,
                         loop=nightcare.read_loop(p["loops"], pid), flag=autocls.read_flag(autocls.flag_dir(self.cfg.home, os.environ), pid),
                         sid=rec.get("sessionId"))

    def end_client(self, project, timeout=END_TIMEOUT):
        """The fleet-session client for an end / interrupt: the local script with a wait long enough for a whole shutdown, or
        the other machine's hop (CFG-1321)."""
        if self.machines.is_remote(project):
            proj, mid = machines.split_key(project)
            return machines.RemoteFleetClient(self.machines, mid, proj)
        return FleetClient(self.fleet_client.script, project, timeout)

    def _run_end(self, project, job):
        client = self.end_client(project)
        try:
            rc, _out, err = client._call("stop", machines.split_key(project)[0], "--ordered", ending.words("end", project))
            v = client.verdict(rc, err)
        except Exception as e:  # noqa: BLE001 — the job must end, whatever a script does
            v = {"ok": False, "detail": f"{type(e).__name__}: {e}"}
        with self.lock:
            ending.end_result(job, v["ok"], v.get("detail", ""), time.time())
        self._cache.pop("sessions", None)

    def _run_interrupt(self, project, job):
        client = self.end_client(project, INTERRUPT_TIMEOUT)
        try:
            rc, out, err = client._call("interrupt", machines.split_key(project)[0], "--ordered", ending.words("interrupt", project))
            ok = rc == 0
            detail = ((out or "").strip().splitlines() or [""])[-1] if ok else client.verdict(rc, err)["detail"]
        except Exception as e:  # noqa: BLE001
            ok, detail = False, f"{type(e).__name__}: {e}"
        with self.lock:
            ending.interrupt_result(job, ok, detail, time.time())
        self._cache.pop("sessions", None)

    # ---- the × on a tab whose session is gone while its jobs run (CFG-1472; aos/jobs.py) ----
    def project_jobs(self, project):
        """The tmux sessions of `project`'s RUNNING jobs, as its tab lists them (background: GPI's ops by the tmux session's project)."""
        p, now = self.night_paths(), time.time()
        gpi = nightcare.gpi_entries(nightcare.read_json(p["gpi"]), now, self._cached("tmux", 10, self.tmux_live))
        table = self._cached("tmux-projects", 10, self.tmux_projects)
        rows = agents.jobs_by_project(gpi, table, self.fleet()["projects"]).get(project, [])
        return [r["key"].rsplit("@", 1)[0] for r in rows if r["state"] == "running"]

    def jobs_op(self, project, body):
        """POST /api/session/<p>/jobs {"op": "kill"} — his "Kill the background processes" on the × of a tab whose session has ended
        (CFG-1472): every running job of the project is stopped properly (TERM to the pane's group, which the pane forwards to the
        job and then writes its EXIT_CODE line; KILL after jobs.TERM_WAIT s), one after the other, in this request. The page takes
        the tab once the answer is in; "Just hide the tab" never comes here."""
        op = body.get("op") if isinstance(body, dict) else None
        if op != "kill":
            return 400, {"ok": False, "error": "an op, please: kill"}
        out = [self.job_stop(name) for name in self.project_jobs(project)]
        for k in ("tmux", "tmux-projects"):   # the next fleet state reads the jobs as they are now
            self._cache.pop(k, None)
        return 200, {"ok": all(r.get("ok") for r in out), "stopped": out}

    def ending_view(self, now):
        """`ending` in the fleet state: each project's job as the page reads it; a finished one is kept KEEP s, then dropped."""
        out = {}
        with self.lock:
            for name, job in list(self._ending.items()):
                v = ending.job_view(job, now)
                if v:
                    out[name] = v
                elif not ending.active(job):
                    del self._ending[name]
        return out

    # ---- attachments (CFG-1265, UN-116, Q-ATTACH-HOW) and baskets (CFG-1273) ----
    def attach_root(self):
        """Where uploaded and pasted files and basket snippets are kept: AFOS's own local state, gitignored."""
        return os.path.join(self.cfg.state_dir, "attachments")

    def upload(self, raw_name, data):
        uid = attachments.save(self.attach_root(), raw_name, data)
        path = attachments.resolve(self.attach_root(), uid)
        return {"ok": True, "ref": {"up": uid}, "name": attachments.name_of(uid), "size": len(data), "kind": attachments.kind_of(path)}

    def resolve_ref(self, ref):
        """An attachment's {name, path | url, size, kind} for an id AFOS gave out — a saved upload, a Documents item (recent
        or pinned) it lists, a folder-tree node it listed, an item of one of this desktop's baskets — else None. The page
        never sends a path, so a page cannot make AFOS hand a session (or a basket) a file it did not list."""
        if not isinstance(ref, dict):
            return None
        keys = set(ref)
        if keys == {"up"}:
            p = attachments.resolve(self.attach_root(), ref["up"])
            return {"name": attachments.name_of(ref["up"]), "path": p, "size": os.path.getsize(p), "kind": attachments.kind_of(p)} if p else None
        if keys == {"doc"} and isinstance(ref["doc"], str):
            hit = next((r for r in [*self._cached("recent", 60, self.recent.list), *self.pinned_docs()] if r["id"] == ref["doc"]), None)
            if not hit:
                return None
            p = attachments.session_path(hit["target"])
            return {"name": hit["name"], "path": p, "size": _size(p), "kind": hit["kind"]}
        if keys == {"fs"}:
            node = self.tree.path_of(ref["fs"])
            if not node:
                return None
            p, is_dir = node
            return {"name": os.path.basename(p.rstrip("/")) or p, "path": p, "size": None if is_dir else _size(p),
                    "kind": "folder" if is_dir else attachments.kind_of(p)}
        if keys == {"basket", "item"}:
            it = baskets.item(self.basket_data(), ref["basket"], ref["item"])
            if not it:
                return None
            return {k: it[k] for k in ("name", "path", "url", "size") if it.get(k) is not None} | \
                {"kind": "link" if it["kind"] == "link" else it.get("type") or "text"}
        return None

    def resolve_refs(self, refs):
        """(files, None) for a message's chips, or (None, why) — one unknown chip refuses the whole message."""
        if refs in (None, []):
            return [], None
        if not isinstance(refs, list):
            return None, "attachments must be a list"
        if len(refs) > attachments.FILES_MAX:
            return None, f"too many attachments: at most {attachments.FILES_MAX} on one message"
        out = [self.resolve_ref(r) for r in refs]
        if not all(out):
            return None, "unknown attachment — it is gone or was never listed here; attach it again"
        return out, None

    def basket_data(self):
        return baskets.clean(load_json(self._dp("baskets.json"), None))

    def basket_items(self, refs):
        """A drop into a basket → its items (file, snippet, link), or None when any part is not one AFOS can take.
        Nothing is written before every part was checked; a snippet is then saved as a .txt beside the uploads."""
        if not isinstance(refs, list) or not refs or len(refs) > baskets.MAX_ITEMS:
            return None
        plan = []
        for r in refs:
            if isinstance(r, dict) and set(r) == {"text"}:
                t = r["text"].strip() if isinstance(r["text"], str) else ""
                if not 0 < len(t) <= attachments.TEXT_MAX:
                    return None
                plan.append(("text", t))
            elif isinstance(r, dict) and set(r) == {"url"}:
                if not websites.valid_url(r["url"]):
                    return None
                plan.append(("link", r["url"]))
            elif isinstance(r, dict) and set(r) == {"basket", "item"}:   # from another basket: a copy
                it = baskets.item(self.basket_data(), r["basket"], r["item"])
                if not it:
                    return None
                plan.append(("item", it))
            else:
                f = self.resolve_ref(r)
                if not f or not f.get("path"):
                    return None
                plan.append(("file", f))
        out = []
        for kind, v in plan:
            if kind == "text":
                uid = attachments.save(self.attach_root(), "snippet.txt", v.encode())
                out.append({"kind": "text", "name": attachments.preview(v), "type": "text", "size": len(v.encode()),
                            "path": attachments.resolve(self.attach_root(), uid)})
            elif kind == "link":
                out.append({"kind": "link", "name": attachments.link_name(v), "url": v})
            elif kind == "item":
                out.append(v)
            else:
                out.append({"kind": "file", "name": v["name"], "path": v["path"], "size": v.get("size"), "type": v.get("kind")})
        return out

    def basket_op(self, body):
        """POST /api/basket → (status, answer): new, add (to a basket, or "new" for a new one: Documents › baskets' drop
        target), remove one item, clear, delete. A basket a Drop area shows is not deleted: × on the Drop area first."""
        op, bid = body.get("op"), body.get("id")
        with self.lock:
            d = self.basket_data()
            if op == "new" or (op == "add" and bid == "new"):
                items = self.basket_items(body.get("items")) if op == "add" else []
                if items is None:
                    return 400, {"ok": False, "error": "nothing here AFOS can put into a basket"}
                d, bid = baskets.new(d)
                if not bid:
                    return 400, {"ok": False, "error": f"that is enough baskets ({baskets.MAX_BASKETS}) on this desktop"}
                d, ids = baskets.add(d, bid, items)
                save_json(self._dp("baskets.json"), d)
                return 200, {"ok": True, "id": bid, "added": ids}
            if not isinstance(bid, str) or bid not in d["baskets"]:
                return 400, {"ok": False, "error": "unknown basket"}
            if op == "add":
                items = self.basket_items(body.get("items"))
                if items is None:
                    return 400, {"ok": False, "error": "nothing here AFOS can put into a basket"}
                d, ids = baskets.add(d, bid, items)
                out = {"ok": True, "id": bid, "added": ids}
            elif op in ("remove", "clear"):
                ok, d = baskets.remove(d, bid, body.get("item")) if op == "remove" else baskets.clear(d, bid)
                if not ok:
                    return 400, {"ok": False, "error": "unknown item"}
                out = {"ok": True}
            elif op == "delete":
                shown = [w for w, b in baskets.drops(self.learned()).items() if b == bid]
                if shown:
                    return 400, {"ok": False, "error": "this basket is shown in a Drop area — close that Drop area (×) first; its basket stays"}
                d = baskets.delete(d, bid)[1]
                out = {"ok": True}
            else:
                return 400, {"ok": False, "error": "unknown basket action"}
            save_json(self._dp("baskets.json"), d)
            return 200, out

    # ---- photos (real portraits for people; generated portraits for personas later) ----
    def photo_path(self, item):
        if not PHOTO_ID.match(item or ""):
            return None
        for ext in PHOTO_TYPES.values():
            p = os.path.join(self.cfg.state_dir, "photos", item.replace(":", "_") + ext)
            if os.path.isfile(p):
                return p
        return None

    def save_photo(self, item, ctype, data):
        ext = PHOTO_TYPES[ctype]
        d = os.path.join(self.cfg.state_dir, "photos")
        os.makedirs(d, exist_ok=True)
        self.remove_photo(item)
        with open(os.path.join(d, item.replace(":", "_") + ext), "wb") as fh:
            fh.write(data)

    def remove_photo(self, item):
        while (p := self.photo_path(item)) is not None:
            os.remove(p)

    def shown_photo(self, item, aliases=None):
        """The person's own photo, else a merged-in alias's: its face only when the target has none of its own."""
        own = self.photo_path(item)
        if own or not (item or "").startswith("person:"):
            return own
        al = corrections.live_aliases(self.people_corr()["aliases"] if aliases is None else aliases)
        return next((p for a in sorted(al) if al[a] == item and (p := self.photo_path(a))), None)

    # ---- the user's corrections to his people: who is one person, who belongs where (state/people.json) ----
    def people_corr(self):
        return corrections.load(self._p("people.json"))

    def known_people(self):
        fl = self.fleet()
        return {p["id"] for p in sources.merge_whatsapp(fl["people"], fl["whatsapp"])}

    def merge_people(self, a, b):
        """`a` folds into `b` (the DEV: "<a nickname> and <a full name> are one person, merge"). None when saved, else why not."""
        known = self.known_people()
        with self.lock:
            corr = self.people_corr()
            err = corrections.merge_error(corr["aliases"], known, a, b)
            if not err:
                corr["aliases"][a] = b
                save_json(self._p("people.json"), corr)
            return err

    def set_group(self, pid, name):
        """A person's group, by a known group's name or first word (the DEV: "<a name> is <the work group>"). None or why not."""
        g = corrections.group_name(name)
        if not isinstance(pid, str) or pid not in self.known_people():
            return "unknown person"
        if not g:
            return "unknown group; one of: " + ", ".join(corrections.groups())
        with self.lock:
            corr = self.people_corr()
            corr["groups"][pid] = g
            save_json(self._p("people.json"), corr)
        return None

    def set_email(self, pid, email):
        """Add an email address to a person (CFG-1360: from the messages pane). None or why not."""
        if not isinstance(pid, str) or pid not in self.known_people():
            return "unknown person"
        if not isinstance(email, str) or not corrections._EMAIL_PATTERN.match(email):
            return "invalid email address"
        with self.lock:
            corr = self.people_corr()
            emails = corr.setdefault("emails", {})
            addrs = emails.setdefault(pid, [])
            low = email.lower()
            if low not in [a.lower() for a in addrs]:
                addrs.append(low)
            save_json(self._p("people.json"), corr)
        return None

    # ---- actions ----
    def art(self, key):
        """(bytes or str, content type): a real photo when the user gave one, else the generated artwork."""
        photo = self.shown_photo(key)
        if photo:
            with open(photo, "rb") as fh:
                return fh.read(), mimetypes.guess_type(photo)[0] or "image/jpeg"
        gif = self.agif.read(key) if key.startswith("persona:") else None   # e.g. a local Coordinator's blink.gif (UN-098)
        if gif:
            return gif, "image/gif"
        if not self.labels:
            self.build_state()
        label = self.labels.get(key, key.split(":", 1)[-1])
        seed = self.seeds.get(key)
        kind, hint = getattr(self, "_kinds", {}).get(key, ("", ""))
        if key.startswith(("person:", "persona:")):
            traits = {"presentation": getattr(self, "_presentation", {}).get(key)}   # explicit words in the contact
            traits.update({k: v for k, v in (load_json(self._p("traits.json"), {}).get(key) or {}).items()
                           if v not in (None, "", "auto")})                         # the user's own setting wins
            return art.face_svg(label, seed, traits), "image/svg+xml"
        return art.icon_svg(label, seed, f"{hint} {key}"), "image/svg+xml"

    def signal(self, item, op, before=None, desk=None):
        with self.lock:
            learned = self.learned()
            if op == "open":   # on the desktop the clicking page shows (CFG-1478)
                self.log_event(item, desk)
                return
            if item.startswith("area:") and op in ("left", "right"):
                learned = layout.place(learned, item[5:], op)
            else:
                st = self.build_state()
                w = {i["id"]: i["weight"] for g in st["items"].values() for i in g}
                for a, v in st["areas"].items():
                    w["area:" + a] = v["weight"]
                sizes = {i["id"]: i["size"] for g in st["items"].values() for i in g}
                sizes.update({d["id"]: d["size"] for d in st["recent"]})
                if item.startswith("doc:") and op in ("pin", "unpin"):   # a pinned document outlives Windows' list
                    kept = load_json(self._dp("pinned_docs.json"), {})
                    hit = next((r for r in self._cached("recent", 60, self.recent.list) if r["id"] == item), None)
                    if op == "unpin":
                        kept.pop(item, None)
                    elif hit:
                        kept[item] = hit
                    save_json(self._dp("pinned_docs.json"), kept)
                learned = weights.apply_signal(learned, w, item, op, before, size=sizes.get(item))
                if item.startswith("area:"):   # a dragged height steps with + and − too (UN-073)
                    learned = layout.scale_height(learned, item[5:], op)
            save_json(self._dp("learned.json"), learned)

    # ---- desktops (UN-079): the strip's verbs ----
    @staticmethod
    def _ok(ok, err):
        return (200, {"ok": True}) if ok else (400, {"ok": False, "error": err})

    def desktop_op(self, op, body, desk=None):
        """(status, body) for POST /api/desktops/<op>. desk: the desktop the page shows (X-AFOS-Desk, CFG-1478) — its tab list
        is that desktop's; a page naming one that is gone is refused rather than written onto the active one."""
        d, did = self.desks, body.get("id")
        with self.lock:
            if op == "switch":
                return self._ok(d.switch(did), "unknown desktop")
            if op == "fork":
                return self.fork_desktop(body)
            if op == "from-project":
                return self.desktop_from_project(str(body.get("project") or ""))
            if op == "rename":
                return self._ok(d.rename(did, body.get("name")), "a name of 1 to 40 characters, please")
            if op == "icon":
                return self._ok(d.set_icon(did, body.get("icon")), "unknown icon")
            if op == "delete":
                done, why = d.delete(did)
                if not done:
                    return self._ok(done, why)
        if op == "delete":   # CFG-1449: the websites that lived on that desktop close with it (outside the lock: the extension answers)
            self.dock.close_desk(did)
            return self._ok(True, None)
        with self.lock:
            if op == "filter":
                return self._ok(d.set_filter(did, body.get("filter")), "not a filter")
            if op == "alias":   # the page draws a project's name as the alias on that desktop; "" or null removes it
                return self._ok(d.set_alias(did, body.get("name"), body.get("alias")),
                                "unknown desktop, or not a project name and an alias of 1 to 40 characters")
            if op == "include":   # Q-079-SHIFT: added to that desktop's filter as an explicit include, and that desktop opens
                return self._ok(d.include(did, body.get("item"), body.get("label")) and d.switch(did), "unknown desktop or item")
            if op == "exclude":
                return self._ok(d.exclude(did, body.get("item")), "unknown desktop")
            if op == "widget":
                return self.copy_widget_to(did, body.get("widget"))
            if op == "tabs":   # the hand-opened tabs, and the 'closed until' memory of the automatic ones (CFG-1333)
                tabs, active = body.get("tabs"), body.get("active")
                if isinstance(tabs, list) and body.get("page") is None:
                    # CFG-1494: a list without the page marker comes from a page older than the chat widgets (live 2026-12-17: the
                    # Steam Deck's) — it must not put a tab a chat widget holds back into the row; the current page sends the
                    # marker, so its deliberate second window (CFG-1455) stays
                    held = {t for r in chatwidgets.of(self.learned()).values() for t in (r.get("tabs") or [])}
                    tabs = [t for t in tabs if t not in held]
                    active = None if active in held else active
                return self._ok(d.set_tabs(desk or d.active(), tabs, active, body.get("closed")),
                                "not a tab list, or a desktop that is gone")
        return 404, {"ok": False, "error": "unknown desktop action"}

    def fork_desktop(self, body):
        """A copy of a desktop (the DEV: "copy my current desktop config"); a preset is one of the one-click forks."""
        d = self.desks
        src, preset = body.get("id") or d.active(), body.get("preset")
        cur = next((x for x in d.view()["list"] if x["id"] == src), None)
        if not cur:
            return 400, {"ok": False, "error": "unknown desktop"}
        if preset in desk_presets():
            name, icon, _hint = desk_presets()[preset]
            filt, aliases = facets.preset(self.known_facets(), preset), desk_aliases().get(preset, {})
        else:
            name, icon, filt, aliases = body.get("name") or f"{cur['name']} copy", body.get("icon") or cur["icon"], None, None
        new = d.fork(src, name, icon, filt, aliases=aliases)
        return (200, {"ok": True, "id": new}) if new else (400, {"ok": False, "error": "a name of 1 to 40 characters and a known icon, please"})

    def desktop_from_project(self, name):
        """"New desktop based on this project" (the DEV): a copy of the active desktop filtered to the project's family, the
        people whose contact row names it and the labels that are its name."""
        fl = self.fleet()
        if name not in {p["name"] for p in fl["projects"]}:
            return 400, {"ok": False, "error": "unknown project"}
        people = self.people_rows(time.time())
        filt = facets.for_project(name, fl["families"], people, fl["topics"]["documents"])
        names = {p["id"]: p["name"] for p in people}
        labels = {i: names.get(i, i.split(":", 1)[-1]) for i in filt["include"]}
        new = self.desks.fork(self.desks.active(), name, "flask", filt, labels)
        return (200, {"ok": True, "id": new}) if new else (400, {"ok": False, "error": "could not create the desktop"})

    def copy_widget_to(self, did, widget):
        """Shift-click on a widget's header: the widget as shown here, onto the picked desktop, which then opens."""
        src = self.learned()
        known = widget in layout.MOVABLE or (desktops.is_empty_id(widget) and widget in src.get("__empty__", [])) \
            or (websites.is_web_id(widget) and widget in websites.webs(src)) \
            or (labwall.is_lab_id(widget) and widget in labwall.labs(src))   # a website or lab widget: a new one there (CFG-1230, CFG-1313)
        drop = baskets.is_drop_id(widget) and widget in baskets.drops(src)   # a Drop area: a new one with a copy of its basket
        if not (known or drop) or did not in {x["id"] for x in self.desks.view()["list"]}:
            return 400, {"ok": False, "error": "unknown desktop or widget"}
        if drop:
            return self.copy_drop_to(did, widget)
        path = self.desks.path(did, "learned.json")
        save_json(path, desktops.copy_widget(src, load_json(path, {}), widget))
        return self._ok(self.desks.switch(did), "unknown desktop")

    def widget_op(self, body):
        """× under Ctrl ("close": an empty widget keeps the place) and the picker in an empty widget ("fill") (CFG-1223);
        the active desktop's layout mode decides which arrangement changes."""
        op, eid, ok, wid = body.get("op") if isinstance(body, dict) else None, None, False, None
        if op == "fill" and body.get("key") == "drop":
            return self.fill_drop(body)
        if op == "fill" and str(body.get("key")).startswith("lab:"):
            return self.fill_lab(body)
        with self.lock:
            learned, did = self.learned(), self.desks.active()
            if op == "close":
                ok, learned, eid = layout.close_widget(learned, body, AREA_BASE, did)
            elif op == "fill" and body.get("key") in websites.PICKS:   # a NEW website widget there, never one moved (CFG-1230)
                preset = websites.PICKS[body["key"]]
                learned, wid = websites.add(learned, preset, s=self.web_settings())
                if wid:
                    ok, learned = layout.fill_widget(learned, dict(body, key=wid), AREA_BASE, did)
            elif op == "fill":   # "Chat" while the chat is on the desk: a chat widget of its own there (CFG-1455)
                before = set(chatwidgets.of(learned))
                ok, learned = layout.fill_widget(learned, body, AREA_BASE, did, coordinator=self.coord_key)
                wid = next((c for c in chatwidgets.of(learned) if c not in before), None) if ok else None
            if ok:
                save_json(self._dp("learned.json"), learned)
        if op == "close" and ok:
            if chatwidgets.is_id(body.get("key")):   # a chat widget's websites close with it, as a browser widget's (Q-1449-REMOVE); its
                # tabs go with it — the page's ✕ ended their sessions first (CFG-1494, Q-1494-X "Ask + end, like a tab")
                self.dock.close_place(did, body["key"])
            return {"ok": ok, "id": eid}
        if op == "fill" and ok and chatwidgets.is_id(wid):
            return {"ok": True, "key": wid}
        if wid and ok:
            self.log_web(wid, websites.webs(learned)[wid]["url"], "preset" if preset else "picked")   # UN-110
            return {"ok": True, "key": wid}
        if op == "fill" and body.get("key") in websites.PICKS and not wid:
            if websites.PICKS[body["key"]] and websites.PICKS[body["key"]] not in websites.presets():
                return {"ok": False, "error": "no Home Assistant address is set yet"}   # Q-1327-17: the preset waits for it
            return {"ok": False, "error": f"that is enough website widgets ({websites.MAX_WEB})"}
        return {"ok": ok}

    def fill_lab(self, body):
        """The picker's lab brain / lab wiring (CFG-1313): a NEW one in the empty widget's place."""
        kind = labwall.PICKS.get(body.get("key"))
        if self.lab is None or kind is None:
            return {"ok": False, "error": "no lab display server is set up here" if self.lab is None else "no such lab widget"}
        with self.lock:
            learned, did = self.learned(), self.desks.active()
            learned, wid = labwall.add(learned, kind)
            if not wid:
                return {"ok": False, "error": f"that is enough lab widgets ({labwall.MAX_LAB})"}
            ok, learned = layout.fill_widget(learned, dict(body, key=wid), AREA_BASE, did)
            if not ok:
                return {"ok": False}
            save_json(self._dp("learned.json"), learned)
        return {"ok": True, "key": wid}

    def fill_drop(self, body):
        """The picker's "Drop area" (CFG-1273): a NEW Drop area in the empty widget's place, showing a new basket of its own."""
        with self.lock:
            learned, did, d = self.learned(), self.desks.active(), self.basket_data()
            d, bid = baskets.new(d)
            learned, wid = baskets.add_drop(learned, bid) if bid else (learned, None)
            if not wid:
                return {"ok": False, "error": f"that is enough Drop areas ({baskets.MAX_DROP})" if bid
                        else f"that is enough baskets ({baskets.MAX_BASKETS}) on this desktop"}
            ok, learned = layout.fill_widget(learned, dict(body, key=wid), AREA_BASE, did)
            if not ok:
                return {"ok": False}
            save_json(self._dp("baskets.json"), d)
            save_json(self._dp("learned.json"), learned)
        return {"ok": True, "key": wid}

    def copy_drop_to(self, did, widget):
        """Shift-click on a Drop area's header: a new Drop area on that desktop, with a copy of its basket (CFG-1273)."""
        src = self.basket_data()["baskets"].get(baskets.drops(self.learned()).get(widget))
        if not src:
            return 400, {"ok": False, "error": "unknown Drop area"}
        side = self.learned().get("__side__", {}).get(widget)
        bp, lp = self.desks.path(did, "baskets.json"), self.desks.path(did, "learned.json")
        dst, nb = baskets.new(baskets.clean(load_json(bp, None)), src["name"])
        dst_l, wid = baskets.add_drop(load_json(lp, {}), nb) if nb else ({}, None)
        if not wid:
            return 400, {"ok": False, "error": "that desktop has enough Drop areas or baskets"}
        dst = baskets.add(dst, nb, src["items"])[0]
        save_json(bp, dst)
        save_json(lp, layout.place(dst_l, wid, side) if side else dst_l)
        return self._ok(self.desks.switch(did), "unknown desktop")

    # ---- website widgets (UN-094, CFG-1230) ----
    def web_settings(self):
        """The start page and the search (Q-1230 3/4: google.at), stored in state/web.json, shared by every desktop."""
        return websites.settings(load_json(self._p("web.json"), {}))

    def set_web_settings(self, body):
        parts = {k: body[k] for k in ("start", "search") if isinstance(body, dict) and k in body}
        if not parts or websites.settings(parts) != dict(websites.defaults(), **parts):   # every part sent must be valid
            return False
        with self.lock:
            save_json(self._p("web.json"), dict(load_json(self._p("web.json"), {}), **parts))
        return True

    def web_state(self, learned):
        return dict(self.web_settings(), presets=websites.presets(), widgets=websites.view(learned))

    def log_web(self, wid, url, how):
        """UN-110 (the DEV): website widgets on the desk are LOGGED but never actively read — every address a widget opens and
        how (picked, preset, typed, searched, back, reload, ↗ browser, the automatic Chrome tab) goes into the desktop's own
        event log, as the clicks do; nothing of the page is fetched, read or stored for it, and it goes nowhere else."""
        with open(self._dp("events.jsonl"), "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"ts": time.time(), "item": "web:" + wid, "widget": wid, "url": url, "how": how}) + "\n")

    def web_op(self, body):
        """A widget's address typed (go), ◀ (back: its own way back; with none left, its own address once more) and ⟳
        (reload) → (status, answer). Every address it opens is logged (UN-110). "opened": the page says Chrome opened the
        widget's address by itself — also where that open never reached this server (the tour answers it in its own
        browser) — so a reload never opens it again (Q-1230 7); nothing opened here, nothing logged."""
        op, wid = body.get("op"), body.get("id")
        with self.lock:
            learned = self.learned()
            w = websites.webs(learned).get(wid) if isinstance(wid, str) else None
            if not w or op not in ("go", "back", "reload", "opened"):
                return 400, {"ok": False, "error": "unknown website widget or action"}
            if op == "opened":
                if body.get("url") != w["url"]:
                    return 400, {"ok": False, "error": "not this widget's address"}
                save_json(self._dp("learned.json"), websites.mark_opened(learned, wid, w["url"]))
                return 200, {"ok": True}
            if op == "go":
                url, how = websites.normalize(str(body.get("text") or "")[:2048], self.web_settings())
                ok, learned = websites.go(learned, wid, url)
                if not ok:
                    return 400, {"ok": False, "error": "not an address"}
            elif op == "back":
                learned = websites.back(learned, wid)[1]
                url, how = websites.webs(learned)[wid]["url"], "back"
            else:
                url, how = w["url"], "reload"
            save_json(self._dp("learned.json"), learned)
        self.log_web(wid, url, how)
        return 200, {"ok": True, "url": url, "how": how}

    def open_url(self, body):
        """Chrome opens the address (a host action: never on a test copy). The automatic tab for a site that cannot show
        inside its widget (auto) opens at most once per address entered or picked (Q-1230 7) — marked before it opens,
        so two redraws cannot both open it; ↗ always opens it."""
        url, wid, auto = body.get("url"), body.get("id"), bool(body.get("auto"))
        if not websites.valid_url(url):
            return {"ok": False, "error": "an http(s) address, please"}
        known = isinstance(wid, str) and wid in websites.webs(self.learned())
        if auto:
            with self.lock:
                learned = self.learned()
                w = websites.webs(learned).get(wid) if isinstance(wid, str) else None
                if not w:
                    return {"ok": False, "error": "unknown website widget"}
                if w.get("opened") == url:
                    return {"ok": False, "error": "already opened in Chrome once for this address"}
                save_json(self._dp("learned.json"), websites.mark_opened(learned, wid, url))
        # a paired browser (CFG-1328) opens it as a tab of AFOS's — the hands may fill a form there later; else Chrome itself
        ok = bool(self.hands.open(url).get("ok")) if self.hands.connected() else bool(self.opener.open(url))
        if not ok:
            if auto:
                with self.lock:
                    save_json(self._dp("learned.json"), websites.mark_opened(self.learned(), wid, None))
            return self.pc_note({"ok": False, "error": "Chrome could not be started"})
        if known:
            self.log_web(wid, url, "auto-browser" if auto else "browser")
        return {"ok": True}

    def dock_view(self):
        """…and the tabs the fleet's hands are stopped in: their website buttons carry the red mark with Resume (Q-1328-11); and the
        Z8 browser's tabs with their own stops (CFG-1302 S3, aos/viewer.py)."""
        return dict(self.dock.view(), docs=self.office.view(), stopped=self.hands.stops(), z8=dict(self.viewer.view(), stream=self.neko.configured()))

    def office_place(self, body):
        """Where a document docks (CFG-1469): a chat widget of the active desktop named by `place`, else the chat."""
        place = body.get("place") if isinstance(body, dict) else None
        return place if chatwidgets.is_id(place) and place in chatwidgets.of(self.learned()) else office.CHAT

    def office_op(self, body):
        """POST /api/office (CFG-1348): open — an office document from the Documents widget (its id) in his LibreOffice, docked;
        {fallback: true} where there is no driver (not the live Windows shell) or it is no office file: the page opens it as
        before — new (CFG-1469): a blank document of `kind` (writer, calc, impress, draw) docked in `place` — place (CFG-1474): a
        docked document's button moves to `place` — or show / hide / close a docked document's window (aos/office.py)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op in ("open", "new") and not DESKTOP_DOCK:   # CFG-1507 C3 (Q-1507-RETIRE): documents open in the embedded office (/api/office-doc)
            return 200, {"ok": False, "retired": True, "error": office.RETIRED}
        if op == "new":
            if body.get("kind") not in office.MODULES:
                return 400, {"ok": False, "error": "a kind, please: writer, calc, impress or draw"}
            return 200, self.office.new(body["kind"], self.office_place(body))
        if op == "place":   # CFG-1474: the page showed a session's document elsewhere (its chat widget closed meanwhile): its button follows
            place = self.office_place(body)
            if not self.office.set_place(body.get("key"), place):
                return 400, {"ok": False, "error": "unknown document"}
            return 200, {"ok": True, "place": place}
        if op != "open":
            return self.office.op(body)
        hit = next((i for i in [*self.recent.list(), *self.pinned_docs()] if i.get("id") == body.get("id")), None)
        if not hit or not self.office.driver or not office.is_office(hit.get("target")):
            return 200, {"ok": False, "fallback": True}
        self.log_event(hit["id"])
        # CFG-1741: a document from the Documents widget opens in the presentation widget unless the page named a chat widget
        # (one docked already stays where its button is: nothing converted for it)
        here, was = (None, None) if isinstance(body.get("place"), str) or self.office.docked(hit["target"]) else self.present_place("office")
        place = here or self.office_place(body)
        r = self.office.open(hit["target"], place)
        return 200, dict(r, place=self.office.place_of(r["key"]) or place, **({"was": was} if was else {})) if r.get("ok") else r

    # ---- the embedded office (CFG-1507 C4/C5, the server half; the page's office tab is C3) ----
    def office_roots(self):
        """Where a Z8 document the embedded office opens may lie (aos/officedocs.py): the registry's project checkouts, the AFOS inbox
        afos-remote.sh's `put` fills; the office state dir is always a root."""
        inbox = os.environ.get("AFOS_REMOTE_INBOX") or os.path.join(self.cfg.home, ".local", "state", "afos", "inbox")
        return [p["path"] for p in self.fleet()["projects"] if p.get("path")] + [inbox]

    def project_paths(self):
        return {p["name"]: p["path"] for p in self.fleet()["projects"] if p.get("path")}

    def office_origin(self):
        """The editor's origin as the PAGE reaches it (CFG-1507 C3): the iframe's address and the one origin its messages are taken
        from — configured (AOS_OFFICE_ORIGIN: the PC reaches the Z8's office listener through its forward of the same port), else the
        office listener's own loopback origin. The office port must be the SAME on both sides of the forward (tools/afos-forward.sh:
        AFOS_FORWARD_OFFICE_PORT locally = AOS_OFFICE_PORT on the Z8): the office listener's own checks (_guard's Host,
        _office_origin_ok) take only the origins of its own port (origins_for), so AOS_OFFICE_ORIGIN feeds the iframe's address and the
        message filter, never what that listener accepts (C3 review finding 4)."""
        return (origins.parse_extra((self.cfg.office_origin or "").strip().rstrip("/")) or (f"http://127.0.0.1:{self.cfg.office_port}",))[0]

    def office_doc_op(self, body):
        """POST /api/office-doc: open {path | win | id, project?, place?} — a Z8 document by its path, a PC document by its Windows path or
        by its id in the recent list or the pinned documents (as /api/office resolves it) — new {kind, name, folder?, project?, place?}
        (Q-1507-NAME: without a name the answer says `need` and the default folder, the project's docs/), close {id}, flush (the
        write-backs waiting for the PC). The answer's `doc` carries the form post's token and ttl, the WOPISrc (the WOPI listener's)
        and the editor's page-relative address; never a path. Nothing of the request's headers reaches the record (review LOW-8)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "close":
            return self.officedocs.close(body.get("id"))
        if op == "flush":
            return self.officedocs.flush()
        if op == "renew":   # C3: the page's tab after a reload, a token about to expire — one more token for an open record
            return self.officedocs.renew(body.get("id"))
        if op == "place":   # C3 (CFG-1474): the widget chosen for it closed before the page took it — the record follows the page
            return self.officedocs.set_place(body.get("id"), self.office_place(body))
        if op not in ("open", "new"):
            return 400, {"ok": False, "error": "unknown action"}
        box = {}
        place = self._office_doc_place(body, box)
        if op == "new":
            st, out = self.officedocs.new(body, place)
        else:
            st, out = self._office_doc_open(body, place, body.get("project") if isinstance(body.get("project"), str) else None)
        return st, (dict(out, was=box["was"]) if st == 200 and box.get("was") else out)

    def _office_doc_place(self, body, box):
        """Where a document the page opens lands (CFG-1741, CFG-1715 S2): the chat widget the page named; else — asked only when it
        really opens (aos/officedocs.Docs._place: never for a refused open or a name still missing) — the presentation widget, a
        browser widget made a chat widget first (present_place; box["was"] names it for the page to rename its websites' place),
        else the chat."""
        if isinstance(body.get("place"), str):
            return self.office_place(body)

        def ask():
            here, was = self.present_place("office")
            box["was"] = was
            return here or office.CHAT
        return ask

    def _office_doc_open(self, body, place, project):
        """open {path | win | id}: a Z8 document by its path; a recent or pinned document by its id — one that lives on this machine
        (a `/` path) by its path, a PC document (`C:\\…`) over the hop; a PC document by its Windows path."""
        if isinstance(body.get("path"), str):
            return self.officedocs.open_path(body["path"], place, project)
        win = body.get("win") if isinstance(body.get("win"), str) else None
        if not win and isinstance(body.get("id"), str):
            hit = next((i for i in [*self.recent.list(), *self.pinned_docs()] if i.get("id") == body["id"]), None)
            target = hit.get("target") if hit else None
            if not isinstance(target, str) or not target:
                return 404, {"ok": False, "error": "not in the recent or pinned documents"}
            if target.startswith("/"):
                return self.officedocs.open_path(target, place, project)
            win = target
        if win:
            return self.officedocs.open_pc(win, place, project)
        return 400, {"ok": False, "error": "a path, a win path or a document id, please"}

    def launch(self, ident, win=None):
        """POST /api/launch (UN-062; CFG-1469, the user: "starting chrome or libreoffice apps through our duplicated taskbar should also
        launch the windows in the primary chat widget"): Chrome and the LibreOffice apps clicked in the taskbar mirror open DOCKED in
        the chat — the page is told what to dock: for Chrome what its own "On startup" setting opens (Q-1469-CHROME: its pages, else
        its new-tab page), for a LibreOffice app a new blank document of that kind (started here) — or, when that app already has a
        docked window, which one to bring forward (`docked`). Every other app, and LibreOffice without the Windows helper, starts as
        before: its shortcut, or its running window (`win`) brought forward."""
        k = self.apps.kind(ident)
        if k and k[0] == "chrome":   # CFG-1741: a program opens in the presentation widget (aos/roles.py), else the chat as before
            here, _was = self.present_place("web")
            front = self.dock.front_of(here or dock.CHAT)
            if front:
                return {"ok": True, "docked": {"kind": "web", "window": front[0], "place": front[1]}}
            self.log_event(ident)
            return {"ok": True, "dock": dict(self.apps.startup(), **({"place": here} if here else {}))}
        # CFG-1729: the page reloads the taskbar right after a launch (its icon's loading cue ends when the app is reported running) —
        # the 15-s copy of the list goes, so that reload asks the PC
        if k and k[0] == "office" and not DESKTOP_DOCK:   # CFG-1507 C3 (Q-1507-RETIRE): a new document in the embedded office — the page asks its name first
            self.log_event(ident)
            return {"ok": True, "office": {"kind": k[1]}}
        if k and k[0] == "office" and self.office.driver:
            same = self.office.find_module(k[1])
            if same:
                self.office.want_front(same)   # CFG-1729: its window to the foreground when the page shows it
                return {"ok": True, "docked": {"kind": "office", "key": same, "place": self.office.view_of(same)["place"]}}
            here, was = self.present_place("office")   # CFG-1741: the presentation widget, else the chat
            here = here or office.CHAT
            r = self.office.new(k[1], here)
            if not r.get("ok"):
                return self.pc_note(r)
            self.log_event(ident)
            self._cache.pop("apps", None)
            return {"ok": True, "dock": {"office": r["key"], "name": r["name"], "place": here, **({"was": was} if was else {})}}
        ok = self.apps.launch(win or ident)
        if ok:
            self.log_event(ident)
            self._cache.pop("apps", None)
        return self.pc_note({"ok": ok})

    def opens_op(self, body):
        """POST /api/opens (CFG-1474): request — open-file.sh hands a file (path, and win: its Windows path) or an address (url) to
        AFOS for the session named `project`, with the user's words (--ordered); AFOS says ok with where it lands (place: the chat
        widget showing that session, Q-1474-TAB — a document's too, opens_office; CFG-1689: web content in the desktop's browser
        widget when it has one; a text file as a scratchpad tab in the session's chat widget, CFG-1214) or refuses with why, and
        open-file.sh then launches the app itself — no page polled lately, no paired browser for a website, no LibreOffice helper
        for a document, a text file too large or not UTF-8 for a scratchpad, a kind nobody here shows. take — the page claims a
        pending open (the first page wins)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "take":
            rec = self.opens.take(body.get("id") if isinstance(body, dict) else None)
            return (200, {"ok": True, "open": rec}) if rec else (200, {"ok": False, "error": "taken already, or unknown"})
        if op != "request":
            return 400, {"ok": False, "error": "unknown action"}
        req, why = opens.check(body)
        if why:
            return 400, {"ok": False, "error": why}
        if time.monotonic() - self.page_at > opens.PAGE_WINDOW:
            return 200, {"ok": False, "error": opens.NO_PAGE}
        kind, key = req["kind"], None
        if kind is None:
            return 200, {"ok": False, "error": opens.CANNOT}
        if kind == "web" and not self.hands.connected():
            return 200, {"ok": False, "error": opens.NO_BROWSER}
        # CFG-1753 (Q-1753-BG): only an open he asked for (words, open-file.sh --ordered) reloads the page a pane shows; one a
        # session makes on its own never touches what is shown there — the page parks it as a background tab (opens-ui.js)
        hit = self.opens_pane(req["url"]) if kind == "web" and req["words"] else None
        if hit:   # CFG-1563: the browser pane already showing that origin has it now, reloaded
            rec = self.opens.add(kind, req["name"], hit["place"], req["project"], url=req["url"], words=req["words"], win=hit["win"])
            return 200, {"ok": True, "id": rec["id"], "kind": kind, "place": hit["place"], "name": rec["name"], "href": rec["href"], "key": None}
        with self.lock:   # Q-1474-TAB "The opening session's tab" — a document's; a website's when no browser widget is on the desk
            place = opens.place_for(req["project"], self.desks.view(), chatwidgets.of(self.learned()), self.coord_key)
        # CFG-1689 (the user 2026-12-22: "open pdfs and all review content in the central website/bhrowser widget"): web content
        # goes to the desktop's browser widget, a new website there (Q-1689-TAB "New tab, shown" — for the opens he asked for;
        # CFG-1753's Q-1753-BG replaced it for the rest: a background tab there, nothing shown or focused). CFG-1741 (CFG-1715 S2):
        # documents too, and into the widget he made the presentation widget (its ▾), else that first browser widget
        here, was = self.present_place(kind) if self.opens_new(req) else (None, None)   # refused or shown already: no widget changes
        place, notice = here or place, None
        if kind == "office":
            # CFG-1507 C3 (Q-1507-RETIRE): the embedded office, never the desktop dock; what it cannot take is a notice for the page
            r = self.opens_office(req["win"], place) if DESKTOP_DOCK else self.opens_officedoc(req, place)
            if not r["ok"]:
                return 200, r
            key, place, notice = r["key"], r["place"], r.get("notice")
        if kind == "text":   # CFG-1214 (UN-087): a scratchpad — its record here, its tab on the page; the same file again is the same pad, in its place
            r = self.pads.open(req["path"], req["project"], req["words"], place, keep=req.get("keep", False))
            if not r["ok"]:
                return 200, r
            key, place = r["id"], r["place"]
        # a scratchpad's file is never served under /open/: the tab reads and writes it by its pad id (/api/scratchpad/<id>)
        rec = self.opens.add(kind, req["name"], place, req["project"], path=None if kind == "text" else req["path"], url=req["url"], key=key,
                             words=req["words"], was=was if place == here else None, notice=notice)
        return 200, {"ok": True, "id": rec["id"], "kind": kind, "place": place, "name": rec["name"], "href": rec["href"], "key": key,
                     **({"notice": notice} if notice else {})}

    def pad_place(self, place):
        """A scratchpad's place (CFG-1214): a chat widget of the active desktop, else the chat — as office_place."""
        return place if chatwidgets.is_id(place) and place in chatwidgets.of(self.learned()) else scratchpad.CHAT

    def pad_op(self, pid, op, text, q):
        """POST /api/scratchpad/<id>?op=… (CFG-1214), the text as the body: save — the tab's text to the file while the file is still
        the version the tab loaded (base), else a conflict with the disk version — an autosave, a minor version; major — the same,
        his save (Ctrl+S, Save): a major version (Q-1214-SAVE); overwrite — the tab's text wins (a major); fork — the tab's text
        beside the file as <name>.fork-<n><ext>, a scratchpad of its own; merge — slice 2's (the opening session's LLM): said so;
        place — the tab's place as the page shows it; close — the tab goes, the file stays (a lasting pad keeps its history)."""
        if op in ("save", "major"):
            return self.pads.save(pid, text, q.get("base"), major=op == "major")
        if op == "overwrite":
            return self.pads.overwrite(pid, text)
        if op == "fork":
            return self.pads.fork(pid, text)
        if op == "merge":
            return (200, {"ok": False, "error": scratchpad.MERGE_LATER}) if self.pads.get(pid)[0] == 200 else (404, {"ok": False, "error": scratchpad.NO_PAD})
        if op == "place":
            place = self.pad_place(q.get("place"))
            return (200, {"ok": True, "place": place}) if self.pads.set_place(pid, place) else (404, {"ok": False, "error": scratchpad.NO_PAD})
        if op == "close":
            return (200, {"ok": True}) if self.pads.close(pid) else (404, {"ok": False, "error": scratchpad.NO_PAD})
        if op == "rename":   # CFG-1713: a scratchpad made from "+" gets its title — the body — as its file's name, in its own folder
            r = self.pads.rename(pid, text.strip())
            return (200 if r["ok"] else 404 if r["error"] == scratchpad.NO_PAD else 400), r
        return 400, {"ok": False, "error": "unknown action"}

    def pad_new(self, body):
        """POST /api/scratchpads {op: new, place, session} (CFG-1713, Q-1713-FILE: "if opened by or fromwithin a session then in the
        sesions project, else" ~/scratchpads): a new, empty scratchpad from the chat's "+" — `session` the project whose session the
        "+"'s widget or tab shows: the file in that project's folder (registry path)/scratchpads/, that project the pad's; none, or the
        coordinator (Home): ~/scratchpads/ on this machine. The page never names a path: a body naming one, an unknown project and
        a project whose folder is not on this machine are refused."""
        if not isinstance(body, dict) or body.get("op") != "new":
            return 400, {"ok": False, "error": "unknown action"}
        if any(k in body for k in ("path", "dir", "name", "root", "file")):
            return 400, {"ok": False, "error": "no path from the page: a scratchpad's folder is the session's project or ~/scratchpads"}
        session, project = body.get("session"), None
        root = os.path.join(self.cfg.home, scratchpad.DIR)
        if session not in (None, "") and session != self.coord_key:
            hit = next((p for p in self.fleet()["projects"] if isinstance(session, str) and p["name"] == session), None)
            if not hit:
                return 400, {"ok": False, "error": "no such project"}
            if not (hit["path"] and os.path.isabs(hit["path"]) and os.path.isdir(hit["path"])):
                return 400, {"ok": False, "error": f"{session}'s folder is not on this machine"}
            root, project = os.path.join(hit["path"], scratchpad.DIR), session
        r = self.pads.new(root, project, self.pad_place(body.get("place")))
        return 200, r

    def opens_pane(self, url):
        """CFG-1563, the owner 2026-12-17: "your renders open in the left tab on top of the console, they should go to the middle
        widget" — an address whose page (else its origin) a browser pane of the active desktop shows is loaded in that pane's tab
        (navigated, so reloaded), never docked anew over the session's chat: {place, win, tab}; None — today's place (no such
        pane, or the browser refused). Outside the App's lock: the extension answers in its own time."""
        if not url:
            return None
        with self.lock:
            p = self.dock_places()
        hit = opens.pane_for(url, self.dock.view()["windows"], [k for k in p["panes"] if not k.startswith("chatw-")], p["desk"])
        return hit if hit and self.dock.go(hit["win"], hit["tab"], url) else None

    def pane_to_chat(self, pid):
        """CFG-1715: the browser widget `pid` of the active desktop becomes a chat widget in its very place (layout.browser_to_chat),
        its websites with it (aos/dock.py rehome_place) and its role (the flag follows the id) → its chat widget id; None: no such
        browser widget, or the chat widgets' cap — nothing changed."""
        with self.lock:
            learned, cid = layout.browser_to_chat(self.learned(), pid)
            if cid is None:
                return None
            save_json(self._dp("learned.json"), learned)
        self.dock.rehome_place(self.desks.active(), pid, cid)   # outside the App's lock, as POST /api/panes tochat does
        return cid

    def present_place(self, kind):
        """CFG-1715 S2, CFG-1741 (the owner: "documents and programs should open in the centrt widget"): where an open or a docked
        program of `kind` lands — the desktop's presentation widget (aos/roles.py: his flag, else the first browser widget). A
        website docks in any of them; a document ("office", "text") needs a chat widget, so a browser widget becomes one in its
        place first (as its "+" does) — its websites stay its tabs (Q-1715-DOCOPEN "Becomes a tab beside it"). → (place, was: the
        browser widget it was, for the page to rename its windows' place, else None); place None: no presentation widget, or it
        could not take it — today's place."""
        with self.lock:
            p = roles.presentation(self.learned())
        if p is None or kind == "web" or not panes.is_pane_id(p):
            return p, None
        cid = self.pane_to_chat(p)
        return cid, (p if cid else None)

    def opens_new(self, req):
        """CFG-1715 (Q-1715-DOCOPEN): whether this open makes a new tab — a website always; a document only when it will open (a
        LibreOffice helper and its Windows path, not docked already; a text file that reads as a scratchpad, not open already),
        so a refused or already-shown document never converts the presentation widget."""
        if req["kind"] == "office":
            if not DESKTOP_DOCK:   # CFG-1507 C3: the embedded office takes it (up, under the roots, an editor for it, not open already)
                return self.officedocs.would_open(req["path"])
            return bool(self.office.driver and req["win"]) and not self.office.docked(req["win"])
        if req["kind"] == "text":
            return self.pads.opens_new(req["path"])
        return True

    def opens_officedoc(self, req, place):
        """CFG-1507 C3 (Q-1507-RETIRE "Yes to both"): a session's office document opens in the embedded office — the file by its path on
        this machine (a copy afos-remote.sh put into the inbox included), never in the desktop LibreOffice. One the office cannot take
        now (not running; a path outside the roots) is NOT refused to open-file.sh, which would launch the PC's LibreOffice itself: the
        open is accepted with a `notice` the page shows in the place, and nothing opens."""
        st, r = self.officedocs.open_path(req["path"], place, req["project"])
        if st != 200:
            return {"ok": True, "key": None, "place": place if isinstance(place, str) else opens.CHAT,
                    "notice": str(r.get("error") or "the embedded office did not open it")[:200]}
        return {"ok": True, "key": r["doc"]["id"], "place": r["doc"]["place"]}

    def opens_office(self, win, place):
        """A session's office document (CFG-1474): LibreOffice starts now, docked in `place` — the opening session's chat widget,
        its own document dock (CFG-1469), the main chat's only when that session's chat is open nowhere — and the page opens its
        tab there. A document docked already stays where its button is: LibreOffice only brings its window forward."""
        if not self.office.driver:
            return {"ok": False, "error": opens.NO_OFFICE}
        if not win:
            return {"ok": False, "error": opens.NO_WIN}
        r = self.office.open(win, place)
        if not r.get("ok"):
            return {"ok": False, "error": str(r.get("error") or "LibreOffice did not open it")[:200]}
        return {"ok": True, "key": r["key"], "place": self.office.place_of(r["key"]) or place}

    def tabs_taken(self, tabs):
        """CFG-1494: tabs a chat widget took — dragged out of the chat's row (layout.chat_out), dropped onto a widget (POST /api/chatw
        `took`), an adopted pane's (settle_layout) — leave the active desktop's tab list on the server in the same step, so the chat's
        row never shows one beside the widget after a reload; the chat shows Home when the active tab was one of them."""
        held = {t for t in tabs if isinstance(t, str)}
        if not held:
            return
        d = self.desks.view()
        keep = [t for t in d["tabs"] if t not in held]
        if len(keep) != len(d["tabs"]) or d["active_tab"] in held:
            self.desks.set_tabs(self.desks.active(), keep, None if d["active_tab"] in held else d["active_tab"])

    def pane_returned(self, tab):
        """A pane left the desk (POST /api/panes remove — the page's ✕, or a session through the API; CFG-1440): a session's or a
        persona chat's tab is back in the desktop's tab list on the server too — the page took it out when it became a pane, and
        only the page that asked put it back, so a removal it did not ask for left it with no entry. The Coordinator's tab is
        never listed (aos/desktops.py); a browser widget's websites are dock_pane_gone's (CFG-1449)."""
        if not isinstance(tab, str) or tab == self.coord_key or tab == dock.TAB:
            return
        d = self.desks.view()
        if tab not in d["tabs"]:
            self.desks.set_tabs(self.desks.active(), [*d["tabs"], tab][-desktops.TABS_MAX:], d["active_tab"])

    def dock_pane_gone(self, pid, keep=None):
        """CFG-1449, Q-1449-REMOVE "Close them": a browser widget that left the desk closes its websites — nothing goes to the
        chat; only his drag of it onto the chat (keep: "chat") hands them to the chat. Outside the App's lock: the extension
        answers in its own time."""
        desk = self.desks.active()
        return self.dock.move_place(desk, pid, dock.CHAT) if keep == dock.CHAT else self.dock.close_place(desk, pid)

    def dock_places(self):
        """The active desktop and its browser widgets (CFG-1449: where a docked window may live), from the server's own layout —
        and its chat widgets, whose websites are their own as the chat's are the chat's (CFG-1455)."""
        learned = self.learned()
        return {"desk": self.desks.active(), "panes": panes.panes_with(learned, dock.TAB) + list(chatwidgets.of(learned))}

    def dock_op(self, body):
        """POST /api/dock (CFG-1328 Q-1328-9): open a website as a docked Chrome window of its own — an address or words, the
        Website widget's rules, logged as its addresses are (UN-110); blank: his new-tab page ("+" › Website, the DEV); CFG-1449:
        in `place` — the chat or a browser widget of the active desktop; restore: a sleeping website's key, reopened where it
        was — or show / hide / move / close (aos/dock.py). CFG-1302 S3: `browser` "z8" — the page that sent it shows the Z8
        browser — is the viewer's verb (aos/viewer.py), relayed to that browser's extension; none or "pc" is the PC's docked window."""
        browser = hands.browser_of(body.get("browser")) if isinstance(body, dict) else hands.PC
        if browser is None:
            return 400, {"ok": False, "error": hands.UNKNOWN_BROWSER}
        if browser == hands.Z8:
            return self.viewer_op(body)
        if not isinstance(body, dict) or body.get("op") != "open":
            return self.dock.op(body)
        url = "" if body.get("blank") is True else websites.normalize(str(body.get("text") or "")[:2048], self.web_settings())[0]
        place = body.get("place") if isinstance(body.get("place"), str) else dock.CHAT
        restore = body.get("restore") if isinstance(body.get("restore"), str) else None
        tabs = body.get("tabs") if isinstance(body.get("tabs"), list) else None   # Chrome's further startup pages (CFG-1469)
        r = self.dock.open(url, body, owner_title=body.get("owner"), place=place, restore=restore, **({"tabs": tabs} if tabs else {}))
        if r.get("ok") and url:
            self.log_web("dock", url, "docked")
        return (400 if r.get("error") in (dock.BAD_URL, dock.BAD_GEO) else 200), r

    def viewer_op(self, body):
        """POST /api/dock for the Z8 browser (CFG-1302 S3): open an address or words (the Website widget's rules; blank: his new-tab
        page) as a tab there, logged as a docked one is (UN-110, how "z8"); show / close / hide (aos/viewer.py)."""
        if body.get("op") != "open":
            return self.viewer.op(body)
        url = "" if body.get("blank") is True else websites.normalize(str(body.get("text") or "")[:2048], self.web_settings())[0]
        st, r = self.viewer.op({"op": "open", "url": url})
        if r.get("ok") and url:
            self.log_web("z8", url, "z8")
        return st, r

    def site_info(self, body):
        """The widget's header (title, icon) and, without the AFOS frames extension, whether the site lets AFOS frame it."""
        return self.sites.info(str(body.get("url") or ""), set(self.origins_for(self.cfg.port).hands_origins), fresh=bool(body.get("fresh")))

    def chat(self, text, files=(), page=None, ui=None, again=None, send=None):
        """A line in the Coordinator tab: every line goes to the Coordinator — AFOS never takes one as a layout or desktop-
        filter command itself (CFG-1367, the DEV 2026-12-08: "make the team smaller" was applied as "Done — team shrink." and
        never sent). With attachments (CFG-1265) the session gets their paths. Typed below the docked browser (CFG-1328), it
        carries the Chrome tab he is viewing, so "fill the rest of this form" has its target (aos/dock.py page_line); with
        the page's view, the view line last (CFG-1441, aos/uictx.py)."""
        # Q-LOCAL-ON (CFG-1297): this tab is the Coordinator's on Claude, whatever a local Coordinator does in his own
        if self.cfg.brain == "fleet" and self.coord_remote():   # Home is another machine's Coordinator: its tab's own route
            return self.chat_remote(text, files, page, ui)
        if self.cfg.brain == "fleet" and not files:   # CFG-1471: exactly an option of the Coordinator's one waiting question answers it
            hit = self.answer_by_line(self.coord_key, text)
            if hit:
                return {**hit, "pending": False, "reply": ""}
        text = attachments.session_line(text, files)   # the Coordinator session gets the paths in its line
        ctx = self.dock.page_line(page) or self.office.page_line(page) or self.officedocs.page_line(page) or self.viewer.page_line(page)   # the page or the document he is looking at (the Z8 browser's tab: CFG-1302 S3; the embedded office's: CFG-1507 C3)
        text = f"{text} {ctx}" if ctx else text
        text = uictx.attach(text, ui, self.desk_name())   # what he is looking at (CFG-1441)
        if self.cfg.brain == "fleet":
            return self.chat_fleet(text, again, send)   # again: the refused line sent again goes before the held ones (CFG-1457 hold); send: the page's id (CFG-1705)
        if self.model_available():
            try:
                reply = self.model.chat([
                    {"role": "system", "content": f"You are {self.team()[0]['name']}, the Coordinator of the user's agentic OS. "
                                                  "Dry, short, helpful. Plain language, no technical stream."},
                    {"role": "user", "content": text}])
                return {"reply": reply}
            except Exception as e:  # noqa: BLE001 — any provider failure degrades to the local answer
                return {"reply": f"The local model did not answer ({type(e).__name__}). The shell keeps working without it."}
        return {"reply": f"The endpoint at {self.cfg.model_url} does not answer, so nobody can answer your line right now."}

    SENDS_MAX = 2_000_000   # bytes of chat-sends.jsonl before it is rolled to .1

    def desk_name(self):
        """The active desktop's name, for the view line (CFG-1441): the server's own state, never the page's word."""
        try:
            d = self.desks.view()
            return next((x["name"] for x in d["list"] if x["id"] == d["active"]), None)
        except Exception:  # noqa: BLE001 — a desktop state that cannot be read leaves the desktop out, never the line
            return None

    # ---- CFG-1471: no line into a waiting session (the user 2026-12-12: "can message queue be stopped from sending text while a
    # question is waiting so we dont kill question dialogs all the time, and only send the text right after") ----
    def waits(self, project):
        """(does `project`'s session wait at a question or dialog NOW, its live row, its transcript) — the hook's held slot, the
        record's `waiting`, or an open AskUserQuestion in its transcript: live_now's rule, read fresh."""
        lv = self.sessions().get(project)
        if not lv:
            return False, None, None
        path = self.transcript_for(lv["pid"])
        lv = self.live_now(lv, path)
        return lv["status"] == "waiting", lv, path

    def answer_by_line(self, project, text):
        """The exception: a line that is exactly an option's number or label of the ONE question `project` waits at answers it, as
        the card's pick would (aos/dialog.py option_pick) — {"ok", "answered": True, "sent"}; None when it is no such line (held
        then), or the round has several questions or takes several picks. CFG-1503: only a question the session's hook HOLDS
        (the answer goes into its slot); an unheld one is Claude Code's own picker — the line is held, never typed."""
        waiting, lv, path = self.waits(project)
        if not waiting or not path:
            return None
        held = self.asks.held(askslot.sid_of(path))
        ask = askslot.AskSlots.card(held, project, question_of) if held else None
        if not ask or len(ask["questions"]) != 1 or ask["questions"][0].get("multiSelect"):
            return None
        pick = option_pick(ask["questions"][0], text)
        if pick is None:
            return None
        r = self.answer_round({"live": lv, "project": project}, path, {"id": ask["id"], "answers": [{"picks": [pick], "text": ""}]})
        self._cache.pop("sessions", None)
        for k in (f"askpend-{lv['pid']}", f"dialog-{lv['pid']}"):
            self._cache.pop(k, None)
        if not r.get("ok"):
            return None
        self.log_send(project, "answered", None, text)
        return {"ok": True, "answered": True, "sent": " ".join(text.split())}

    # ---- CFG-1705 S3: the outbox — a line for a session on this machine is a file its own hook delivers (aos/mailbox.py) ----
    def _mail_ctx(self, project):
        """What the mail path needs to know about `project`'s session NOW: its live row (status read fresh), transcript, session
        id, and — when it waits at a question — since when and where it is asked (the hook's slot: AFOS or Telegram; else its
        own console)."""
        lv = self.sessions().get(project)
        if not lv:
            return {"live": None, "sid": None, "path": None, "question": None}
        path = self.transcript_for(lv["pid"])
        lv = self.live_now(lv, path)
        # the session id its hook will see: Claude Code's record first (the transcript is named by it; a brand-new session has the
        # record before the file), else the transcript's name
        sid = (self.session_record(lv["pid"]) or {}).get("sessionId") or askslot.sid_of(path) or None
        q = None
        if lv["status"] == "waiting":
            held = self.asks.held(sid) if sid else None
            perm = self.perms.held(sid) if sid and not held else None
            if held:   # where he is asked: the AFOS card, or the AFK relay's channel (its name stays out of AFOS: tests/test_confidential_switch.py)
                q = {"since": held.get("at"), "where": "AFK relay" if held.get("mode") == "afk" else "AFOS"}
            elif perm:
                q = {"since": perm.get("at"), "where": "AFOS", "what": "a permission prompt"}
            else:
                q = {"since": self.pscan(lv["pid"], path, self.persona_names())["asked_at"] if path else None, "where": "its console"}
        return {"live": lv, "sid": sid, "path": path, "question": q}

    def _mail_label(self, rec, ctx):
        """The tab's words for an outbox line (behaviour 8): what it waits on, counted from the outbox — never a predecessor's name."""
        if rec["state"] == "delivered":
            return "delivered"
        if rec["state"] == "typing":   # a command through the send verb, or (CFG-1768) his line being typed as the free session's prompt
            return "typing the command into its console" if self.TYPED.match(rec.get("line") or "") else "typing the line into its console"
        if rec["state"] != "queued":
            return None
        lv = ctx.get("live")
        if not lv or ctx.get("sid") != rec.get("sid"):
            return "queued — its session is not running"
        q = ctx.get("question")
        if q:
            since = q.get("since")
            when = f" since {time.strftime('%H:%M', time.localtime(since))}" if since else ""
            return f"waiting — at {q.get('what', 'a question')}{when} ({q['where']})"
        ahead = sum(1 for r in self.mailbox.pending(rec["project"]) if r.get("sid") == rec.get("sid") and r.get("seq", 0) < rec.get("seq", 0))
        tail = f", {ahead} ahead" if ahead else ""
        if lv["status"] == "busy":   # CFG-1736: "shell" gets an idle session's labels below
            return "queued — busy" + tail
        # CFG-1768: a free session's line is TYPED as its prompt (_type_line / _type_pending); queued here means it waits its turn or
        # could not be typed yet (his draft in the box, a dialog that just came up) — tried again every NUDGE_GAP
        if self._typing_now(rec["project"], rec.get("sid")):
            return "queued — idle, waits for the line being typed" + tail
        if rec.get("nudge_stop"):   # a reason that cannot clear while the session lives: no further attempt (NO_RETRY)
            return f"queued — idle, cannot type it: {rec.get('nudge_why')} — no further attempt, its hook takes it at the session's next step" + tail
        if rec.get("nudge_why"):
            return f"queued — idle, could not type it: {rec['nudge_why']}" + tail
        return "queued — idle, typing it" + tail

    NUDGE_GAP = 10.0      # s after the FIRST refused attempt to type a waiting line into the same free session (his draft in the box, a dialog) …
    NUDGE_GAP_MAX = 60.0  # … doubling per further refusal up to this: 10 → 20 → 40 → 60 s (the CFG-1768 review) — a draft may sit there for minutes
    TYPING_STALE = 120.0  # s after which a typing whose verdict never came (a driver that hangs) stops holding the session's next line back
    # a driver refusal that can never clear while the session lives — no further attempt; the line stays in the outbox for the hook
    NO_RETRY = ("has no tmux pane", "Linux/WSL only")

    # ---- CFG-1768: a FREE session gets his whole line typed as its prompt (the user 2026-12-25 16:3x, verbatim: "more refusals in a
    # project despite my explicit orders. afos commands must be on same level as direct console commands"). Since the CFG-1705
    # mailbox the idle session got ONE word typed and his line as hook text under it; Claude Code's auto-mode classifier saw the
    # prompt "afos" and his order as hook text, and refused what he had ordered (a project's deploy, four times). Now the driver
    # types the line itself (remote-session-nudge.sh --line: the record idle / shell / workflow wait, no dialog, no held question,
    # an empty box — every typing-gate rule kept — then the text, a long one as ONE bracketed paste, and Enter), so Claude Code
    # reads it as the user's own prompt. The outbox and the hook stay for a session mid-turn (its next tool step). ----
    def _typing_now(self, project, sid):
        """Is a line of `project`'s session being typed right now — a driver in flight on another thread (`_waking`), or one whose
        verdict is still unknown (a `typing` record of this session, CFG-1765's late case)? Then no second driver: the next line
        waits in the outbox and the poll types it once this one has settled — never two drivers into one pane."""
        with self._wake_lock:
            if project in self._waking:
                return True
        cut = time.time() - self.TYPING_STALE   # a verdict that never comes (CFG-1379: the driver is never killed) must not block the session for ever
        return any(r.get("state") == "typing" and r.get("typed") and r.get("sid") == sid and float(r.get("at") or 0) > cut
                   for r in self.mailbox.transient(project))

    def _queued_ahead(self, project, sid):
        """F2 (the CFG-1768 review): is a `.json` line of this session still in its outbox — parked after a refused typing, or mailed
        while it was busy? Then a new line parks behind it and the poll types them in the order he sent them (oldest first), never
        the newest past the oldest."""
        return any(r.get("sid") == sid for r in self.mailbox.pending(project))

    def _no_retry(self, why):
        """A driver refusal that can never clear while the session lives (NO_RETRY): no further typing attempt."""
        return any(m in (why or "") for m in self.NO_RETRY)

    def _drive(self, client, project, line, late):
        """One driver run for `project`: `nudge --line` through the gate with the line as the order (fleet.FleetClient.nudge) — one per
        project at a time (the tab's poll, the fleet state and the mail ticker run on their own threads); None when another run is
        in flight, the caller leaves the line queued."""
        with self._wake_lock:
            if project in self._waking:
                return None
            self._waking.add(project)
        try:
            return client.nudge(line, late=late, line=line)
        finally:
            with self._wake_lock:
                self._waking.discard(project)

    def _type_line(self, client, pid, project, ctx, norm, line):
        """His line into the FREE session as its prompt, now, from the POST. No outbox file is written for it: a file would reach the
        model a second time, as hook text, at the very prompt the typed line gives it. The driver's verdict in time: delivered, or
        refused (exit 3, nothing typed) — then the line is parked in the outbox (the hook delivers it should a turn begin) and the poll
        types it again, backed off (_park, _type_due); typed but not proven taken (exit 4, F3) — refused "press Enter there", never
        parked (_unproven); no verdict in time (CFG-1379 / CFG-1765): unknown — `typing` until the late verdict settles it
        (_typed_line_late). Another driver in flight for this session, a typing with its verdict unknown, or a `.json` line of this
        session still queued (F2: his order of lines): parked for the poll."""
        if self._typing_now(project, ctx["sid"]) or self._queued_ahead(project, ctx["sid"]):
            return self._park(pid, project, ctx["sid"], norm, line, None, ctx)
        self.mailbox.open(pid, project, norm, state="typing", typed=True, wait="idle", sid=ctx["sid"])
        v = self._drive(client, project, norm, lambda verdict: self._typed_line_late(project, pid, ctx["sid"], norm, line, verdict))
        if v is None:   # a driver started between the check and the lock
            return self._park(pid, project, ctx["sid"], norm, line, None, ctx)
        if v.get("why") == "timeout":
            self.log_send(project, "unknown", "timeout", line, send=pid, typed=True)
            return v, {"why": "timeout", "send": pid, "sent": norm, "label": "typing the line into its console"}
        if v["ok"]:
            self.mailbox.settle(pid, v)
            self.log_send(project, "delivered", None, line, send=pid, typed=True)
            return v, {"sent": norm, "send": pid, "label": "delivered"}
        if v.get("rc") == 4:
            return self._unproven(project, pid, line, v)
        return self._park(pid, project, ctx["sid"], norm, line, v, ctx)

    def _park(self, pid, project, sid, norm, line, verdict, ctx=None, late=False):
        """A line that is not typed now into the session's outbox (state queued): with the driver's `verdict` (a refusal, exit 3) its
        reason is kept for the label and the attempt counted — the poll tries again, backed off (_type_due), or not at all for a reason
        that cannot clear (NO_RETRY); without one it waits its turn behind the line being typed or queued ahead. The POST's answer
        shape: queued, with the label."""
        why = re.sub(r"^not (?:woken|typed): ", "", verdict.get("detail") or verdict.get("why") or "refused") if verdict else None
        rec = self.mailbox.put(pid, project, sid, norm, wait="idle")
        if why:
            rec = self.mailbox.update(pid, nudges=1, nudged_at=time.time(), nudge_why=why, nudge_stop=self._no_retry(why)) or rec
            self.log_send(project, "type-refused", why, line, send=pid, late=late)
        self.log_send(project, "queued", "idle", line, send=pid, late=late)
        label = self._mail_label(rec, ctx or self._mail_ctx(project))
        return {"ok": False, "why": "queued", "rc": None, "detail": ""}, {"why": "queued", "send": pid, "sent": norm, "label": label}

    def _unproven(self, project, pid, line, verdict, late=False):
        """F3 (the CFG-1768 review): the driver typed the line (exit 4) but could not prove the session took it — the Enter write
        failed, or the box did not clear: the text may sit in the box. Refused with the driver's words ("press Enter there"), its file
        gone (none from the POST; the claimed `.typing` of the poll) — NEVER parked as a `.json` (once he presses Enter the hook would
        hand the line to the model a second time) and never typed again by itself; his "send again" re-arms it (the box check refuses
        it while the text sits there)."""
        detail = verdict.get("detail") or "typed — press Enter there"
        self.mailbox.refuse(pid, "typed", detail)
        self.log_send(project, "type-unproven", detail, line, late=late, send=pid, typed=True)
        return {"ok": False, "why": "typed", "rc": 4, "detail": detail}, {"why": "typed", "send": pid, "error": detail}

    def _typed_line_late(self, project, pid, sid, norm, line, verdict):
        """The driver's verdict for a typing that outlived the client's wait (the reaper's thread): ok settles the line as delivered; a
        refusal — nothing was typed — parks it in the outbox for the poll; typed without proof (exit 4) refuses it (_unproven). A
        record that is no longer typing is left alone."""
        rec = self.mailbox.known(pid)
        if not rec or rec.get("state") != "typing":
            return
        if verdict["ok"]:
            self.mailbox.settle(pid, verdict)
            self.log_send(project, "delivered", None, line, late=True, send=pid, typed=True)
        elif verdict.get("rc") == 4:
            self._unproven(project, pid, line, verdict, late=True)
        else:
            self._park(pid, project, sid, norm, line, verdict, None, late=True)
        self._cache.pop("sessions", None)

    def _type_due(self, rec):
        """Is the poll's typing of a queued line due? At once for a line never tried; after a refused attempt NUDGE_GAP, doubling per
        further refusal up to NUDGE_GAP_MAX (10 → 20 → 40 → 60 s: his draft may sit in the box for minutes); never for a reason that
        cannot clear (nudge_stop — the hook takes the line at the session's next step)."""
        if rec.get("nudge_stop"):
            return False
        at, n = float(rec.get("nudged_at") or 0), int(rec.get("nudges") or 0)
        gap = min(self.NUDGE_GAP * 2 ** max(n - 1, 0), self.NUDGE_GAP_MAX)
        return not at or time.time() - at >= gap

    def _type_pending(self, client, project, rec):
        """The poll's typing of a queued line into a session that is free now: the file is taken back OUT of the outbox FIRST
        (mailbox.claim — the hook can no longer hand it to the model as hook text), then the driver types it; typed → delivered, no
        file (the transcript carries his row); refused → the file goes back (mailbox.unclaim) with the reason for the label and the
        next attempt after NUDGE_GAP; no verdict in time → `typing` until the late verdict (_typed_pending_late)."""
        if self._typing_now(project, rec.get("sid")):
            return
        got = self.mailbox.claim(rec["id"])
        if not got:   # the hook took it meanwhile: the next sync reads the ack
            return
        line = got["line"]
        v = self._drive(client, project, line, lambda verdict: self._typed_pending_late(project, rec["id"], line, verdict))
        if v is None:
            self.mailbox.unclaim(rec["id"], None)
            return
        if v.get("why") == "timeout":
            self.log_send(project, "unknown", "timeout", line, send=rec["id"], typed=True)
            return
        self._settle_typed(project, rec["id"], line, v, late=False)

    def _settle_typed(self, project, pid, line, verdict, late):
        """The poll's typing settled: typed and taken → delivered, the claimed file gone; typed but not proven taken (exit 4) → refused
        "press Enter there", the claimed file gone too (_unproven, F3); any other refusal → the file back in the outbox with the reason,
        logged once per reason (a draft in the box repeats for minutes), the next attempt backed off (_type_due) — none for a reason
        that cannot clear (NO_RETRY: the hook takes the line at the session's next step)."""
        if verdict["ok"]:
            self.mailbox.typed(pid)
            self.log_send(project, "delivered", None, line, late=late, send=pid, typed=True)
            return
        if verdict.get("rc") == 4:
            self._unproven(project, pid, line, verdict, late=late)
            return
        why = re.sub(r"^not (?:woken|typed): ", "", verdict.get("detail") or verdict.get("why") or "refused")
        prev = (self.mailbox.known(pid) or {}).get("nudge_why")
        self.mailbox.unclaim(pid, why, stop=self._no_retry(why))
        if why != prev:
            self.log_send(project, "type-refused", why, line, late=late, send=pid)

    def _typed_pending_late(self, project, pid, line, verdict):
        rec = self.mailbox.known(pid)
        if not rec or rec.get("state") != "typing":
            return
        self._settle_typed(project, pid, line, verdict, late=True)
        self._cache.pop("sessions", None)

    def _acked(self, project, sid):
        """The acknowledgements the session's hook left (`.delivered`): delivered, logged with ack_ms — the ids."""
        out = []
        for rec in self.mailbox.sync(sid):
            self.log_send(project, "delivered", None, rec["line"], late=True, send=rec["id"], ack_ms=rec.get("ack_ms"))
            out.append(rec["id"])
        return out

    def mail_poll(self, project, ctx):
        """On every look at `project` (its tab's poll, the fleet state, the mail ticker): the acknowledgements its hook left — synced
        BEFORE anything is typed; a FREE session (idle, shell, the workflow wait; no question held or up) whose oldest queued line is
        due (_type_due: at once, or NUDGE_GAP after a refused attempt) gets that line TYPED as its prompt (CFG-1768, _type_pending);
        and the lines nobody will read any more — their session ended or came back under a new id — are refused with "send again"
        (only when the session list answered: a list that failed says nothing)."""
        sid, lv = ctx.get("sid"), ctx.get("live")
        if time.time() - self._pruned_at > 3600:   # housekeeping: delivered files older than KEEP, once an hour
            self._pruned_at = time.time()
            self.mailbox.prune()
        if sid:
            self._acked(project, sid)
            pend = [r for r in self.mailbox.pending(project) if r.get("sid") == sid]
            if pend and lv and lv["status"] in IDLE and not ctx.get("question"):
                r0 = pend[0]
                if self._type_due(r0):
                    self._type_pending(self.fleet_client.at(project), project, r0)
        if not self.sessions_read:
            return
        for rec in self.mailbox.pending(project):
            if rec.get("sid") != sid:
                self.mailbox.refuse(rec["id"], "not-running", "the session ended before it read this line — send it again to the session that runs now")
                self.log_send(project, "refused", "not-running", rec["line"], late=True, send=rec["id"])

    # a Claude Code slash command (/clear, /exit, /model opus, /compact …), or a quick command the session's own hooks read off the
    # PROMPT (cls / end arm shutdown-follow.sh; afk / care / loop / dnd switch modes in afk-deactivate.sh) — as the whole message
    TYPED = re.compile(r"^(/|(cls|end|afk|care|loop|dnd)(\s|$))", re.I)

    def _type(self, client, pid, project, norm, line):
        """Console parity for COMMANDS: typed as before through the driver (the gate, the dialog guard and the /logout refusal of
        remote-session.sh untouched) — as mail they would be text the model reads and a hook that watches the prompt would never
        see. The ledger keeps them by their page id like any line: `typing` until the driver's verdict (its late one too)."""
        self.mailbox.open(pid, project, norm, state="typing", typed=True)
        r = client.deliver(line, late=lambda v: self._typed_late(project, pid, line, v))
        if r.get("why") == "timeout":   # the driver outlives the wait (CFG-1379): unknown, the verdict comes late
            self.log_send(project, "unknown", "timeout", line, send=pid, typed=True)
            return r, {"why": "timeout", "send": pid, "sent": norm, "label": "typing the command into its console"}
        self.mailbox.settle(pid, r)
        self.log_send(project, "delivered" if r["ok"] else "refused", None if r["ok"] else r.get("why"), line, send=pid, typed=True)
        return r, ({"sent": norm, "send": pid, "label": "delivered"} if r["ok"] else {"send": pid, "error": r.get("detail") or ""})

    def _typed_late(self, project, pid, line, verdict):
        self.mailbox.settle(pid, verdict)
        self.log_send(project, "delivered" if verdict["ok"] else "refused", None if verdict["ok"] else verdict.get("why"), line, late=True, send=pid, typed=True)
        self._cache.pop("sessions", None)

    def _refuse(self, pid, project, norm, line, why, detail, rc):
        """A line that cannot go anywhere now (no live session, no session id yet): refused in the ledger under its id — "send
        again" re-arms it — and logged."""
        self.mailbox.open(pid, project, norm, state="refused", why=why, detail=detail)
        self.log_send(project, "refused", why, line, send=pid)
        return {"ok": False, "why": why, "rc": rc, "detail": detail}, {"send": pid, "error": detail}

    def _mail(self, client, pid, project, ctx, norm, line):
        """The line for the session: a FREE session (idle, shell, the workflow wait — no question) gets it TYPED as its prompt, now
        (CFG-1768, _type_line: the user's own prompt, with his authority); a busy one gets it in its outbox — queued at once,
        labelled with what it waits on — and its own hook delivers it at its next tool step; one at a question the same, at the
        step right after the answer (the hook holds the lines while the question stands). No wait is added anywhere."""
        lv = ctx["live"]
        wait = "question" if ctx.get("question") else ("idle" if lv["status"] in IDLE else "busy")
        if wait == "idle":
            return self._type_line(client, pid, project, ctx, norm, line)
        rec = self.mailbox.put(pid, project, ctx["sid"], norm, wait=wait)
        self.log_send(project, "queued", wait, line, send=pid)
        extra = {"why": "queued", "send": pid, "sent": norm, "label": self._mail_label(rec, ctx)}
        if wait == "question":
            extra["hold"] = "question"
        return {"ok": False, "why": "queued", "rc": None, "detail": ""}, extra

    def sends_view(self, project):
        ctx = self._mail_ctx(project)
        self.mail_poll(project, ctx)
        return self.mailbox.of(project, lambda rec: self._mail_label(rec, ctx))

    def _dup(self, project, rec, line):
        """A line the ledger already has (his "send again", a replayed queue entry): its state as the first answer gave it — no
        second copy ever reaches the session (behaviour 1)."""
        norm, st = " ".join(line.split()), rec["state"]
        self.log_send(project, "dup", st, line, send=rec["id"])
        out = {"dup": True, "send": rec["id"], "sent": norm, "label": self._mail_label(rec, self._mail_ctx(project)),
               **({"hold": "question"} if rec.get("wait") == "question" and st == "queued" else {})}
        if st == "delivered":
            return {"ok": True, "why": None, "rc": 0, "detail": ""}, out
        why = "timeout" if st == "typing" else st   # a command still being typed: the page's "unknown" (CFG-1379)
        return {"ok": False, "why": why, "rc": None, "detail": ""}, {"why": why, **out}

    def send_line(self, client, project, line, again=None, send=None):
        """One line for `project`'s session, as MAIL (CFG-1705; the owner, Q-1705-REDESIGN): (the verdict in fleet.FleetClient's
        shape, the answer's extra fields). `send` is the PAGE's id for the line (aos/mailbox.py): a known id is answered from
        the ledger (`_dup`) unless its line was refused — then it goes again under the SAME id; the answer always names it
        (`send`), and the view's `sends` list it with what it waits on. A live session gets the line in its outbox and its own
        hook delivers it (`_mail`: busy → its next tool step; at a question → the step after the answer; idle → the prompt the
        one-word wake gives it, S4); no live session, or none whose session id is known yet, is a refusal with "send again"
        (`_refuse`). Nothing is typed but the wake word, nothing is read off the transcript to guess; `client` (the project's
        fleet client) is used for that wake alone. `again` (the page's "send again" id of an older design) is accepted and
        unused: the same id re-arms by itself."""
        # CFG-1504 / Q-1503-B6 (the owner: "just strip the leading exclamation mark so the session can see what the user really
        # intended"): a leading "!" is Claude Code's bash mode when typed — off the line in either path
        norm = re.sub(r"^[!\s]+", "", " ".join(line.split()))   # what the session gets, as its console shows it
        pid = self.mailbox.take_id(send)
        if not norm:
            return {"ok": False, "why": "empty", "rc": 0, "detail": ""}, {"send": pid}
        known = self.mailbox.known(pid)
        if known and known["state"] != "refused":
            return self._dup(project, known, line)
        if fleet_logout(norm):   # CFG-1547: a /logout line reaches no session in any form — not even as data (nothing to act on, nothing to misread)
            return self._refuse(pid, project, norm, line, "logout", LOGOUT_MSG, 0)
        ctx = self._mail_ctx(project)
        if not ctx["live"]:
            return self._refuse(pid, project, norm, line, "not-running", f"no live session has project '{project}' (not running) — start it first", 2)
        if self.TYPED.match(norm):   # a command: typed, as in the console (the driver reads the session by its project, no session id needed)
            if ctx.get("question"):   # CFG-1746: never into a session at a question — typed while its hook holds it, the line would CLOSE the
                q = ctx["question"]   # question (lib-afd-askslot.sh's console rule; 2026-12-24 19:41). Refused here, before the driver, with
                return self._refuse(pid, project, norm, line, "dialog",   # the page's "answer it, then send again"; a mailed line waits instead (_mail)
                                    f"{project} waits at {q.get('what', 'a question')} ({q['where']}) — a command is not typed into it, its keys would "
                                    f"close the question; answer it first, then send the command again", 3)
            return self._type(client, pid, project, norm, norm)
        if not ctx["sid"]:
            return self._refuse(pid, project, norm, line, "other", f"{project}'s session id is not known yet (no record, no transcript) — try again in a moment", 4)
        return self._mail(client, pid, project, ctx, norm, line)

    def release_held(self, project, body):
        """POST /api/session/<p>/release: the page's × on a refused line (CFG-1457 hold). Since CFG-1705 nothing is ever held
        behind a line — every line goes in by itself through its session's outbox — so there is nothing to release."""
        return 200, {"ok": False, "error": "nothing is held behind a line any more — every line goes in by itself (CFG-1705)"}

    def log_send(self, project, result, why, text, late=False, send=None, **extra):
        """CFG-1366 (2026-12-08: a line the user sent from AFOS never reached the typing gate, and AFOS logged nothing): one line
        per chat send and its outcome — time, project, queued | nudged | nudge-refused | delivered | refused | error | dup, why,
        the first 40 characters — in state/chat-sends.jsonl (0600), so the next lost line can be traced. `late` (CFG-1379):
        an outcome after the request answered (the hook's ack). `send` (CFG-1705 S1): the line's page-minted id, so a line can
        be followed by it; a delivered row carries `ack_ms` (S3): send → the hook's rename."""
        path = self._p("chat-sends.jsonl")
        rec = {"t": time.strftime("%Y-%m-%dT%H:%M:%S"), "project": project, "result": result, "why": why,
               "text": " ".join(str(text or "").split())[:40], **({"late": True} if late else {}), **({"send": send} if send else {}), **extra}
        try:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if os.path.exists(path) and os.path.getsize(path) > self.SENDS_MAX:
                os.replace(path, path + ".1")
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as fh:
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
            os.chmod(path, 0o600)
        except OSError:
            pass

    def chat_fleet(self, text, again=None, send=None):
        """The line goes to the Coordinator session. A refusal says why: a session waiting at a question is not "not
        running" (CFG-1218, the DEV 2026-12-03); it names its send, for "send again" (CFG-1457 hold; CFG-1705: the page's id)."""
        c = self.cfg.coordinator
        before = self.fleet_client.read()
        r, out = self.send_line(self.fleet_client, c, text, again=again, send=send)
        if r["ok"]:
            self._pending = {"since": before}
            return {"pending": True, "reply": "", "sent": " ".join(text.split()), **{k: out[k] for k in ("send", "dup") if k in out}}
        if r["why"] in ("queued", "timeout"):   # CFG-1705: in its outbox (or a command still being typed, CFG-1379), never refused — the
            self._pending = {"since": before}      # page follows the view's `sends`; the next finished reply is still its answer
            return {"ok": False, "reply": "", **out}
        sent = {"send": out["send"]} if out.get("send") else {}
        if r["why"] == "dialog":
            self._cache.pop("sessions", None)
            typed = " It was typed but not entered — look at its input line in the console before you send it " \
                    "again." if r["rc"] == 4 else ""
            return {"waiting": True, **sent,
                    "reply": f"The Coordinator ({c}) is waiting for your answer to a question, so your line was not "
                             f"sent. Answer it in the question card below (or in its console), then send your line "
                             f"again.{typed}"}
        if r["why"] == "not-running":
            return {**sent, "reply": f"The Coordinator session ({c}) is not running, so nobody can answer yet. Start it with: af {c}"}
        return {**sent, "reply": f"The Coordinator session ({c}) did not take your line: {r['detail']}"}

    def chat_remote(self, text, files, page, ui):
        """A Home line when the Coordinator runs on another machine: the send of its "<project>@<machine>" tab (remote_verb —
        files put into that machine's inbox, the gate there), answered in chat()'s shape; the reply arrives in its view."""
        c = self.coord_key
        ctx = self.dock.page_line(page) or self.office.page_line(page) or self.officedocs.page_line(page) or self.viewer.page_line(page)
        code, r = self.remote_verb(c, "send", {"text": f"{text} {ctx}" if ctx else text, "ui": ui}, resolved=files)
        if code == 200 and r.get("ok"):
            return {"pending": True, "reply": "", "sent": r.get("sent", "")}
        why = r.get("why")
        if why == "dialog":
            return {"waiting": True, "why": why, "reply": f"The Coordinator ({c}) is waiting for your answer to a question, so your "
                                                          "line was not sent. Answer it in the question card below, then send your line again."}
        if why == "not-running":
            return {"why": why, "reply": f"The Coordinator session ({c}) is not running, so nobody can answer yet. Start it from its tab."}
        return {"ok": False, **({"why": why} if why else {}), "reply": f"The Coordinator session ({c}) did not take your line: {r.get('error') or 'refused'}"}

    def chat_reply(self):
        """The Coordinator's next finished reply after the last line sent, or not yet."""
        if not self._pending:
            return {"done": True}
        r = self.fleet_client.read()
        if is_busy(r, self.cfg.coordinator) or r == self._pending["since"]:
            return {"done": False}
        self._pending = None
        return {"done": True, "reply": r}


class Handler(BaseHTTPRequestHandler):
    app = None
    server_version = "aos-shell/0.1"

    def log_message(self, fmt, *args):
        pass

    def setup(self):
        super().setup()
        if getattr(self.server, "public", False):   # CFG-1302 S4: every read cut at the connection's deadline (publicsrv.DeadlineFile)
            self.rfile.close()
            self.rfile = self.server.reader(self.connection)

    def version_string(self):
        """The Server header: on the public listener the shell's name alone — no Python version for the world to read."""
        return self.server_version if getattr(self.server, "public", False) else super().version_string()

    def _send(self, code, body, ctype="application/json", cache=False, extra=()):
        if isinstance(body, (dict, list)):
            body = json.dumps(body)
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        # frames: the stage's videos and the fleet's own apps (UN-069, UN-051) and, since the Website widget (UN-094,
        # CFG-1230: "many, each with its own address"), any http(s) page — never javascript:, data:, blob: or file:
        self.send_header("Content-Security-Policy", "default-src 'self'; img-src 'self' data:; "
                                                    "media-src 'self' blob:; "   # a persona's rendered line, played from a blob (CFG-1238)
                                                    "frame-src 'self' http: https:; "
                                                    "style-src 'self' 'unsafe-inline'; frame-ancestors 'none'")
        self.send_header("Cache-Control", "max-age=300" if cache else "no-store")
        if getattr(self.server, "public", False):   # the TLS listener (CFG-1302 S4): the browser keeps to https for the name
            self.send_header(*authroutes.HSTS)
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _open_file(self, oid, sub=""):
        """GET /open/<id>/<name> (CFG-1474): the bytes of a file a session opened for him, as the docked browser's page. Its own
        headers, not _send's page policy: an HTML or SVG file runs in a sandbox with no origin of its own (opens.SANDBOX_CSP), so a
        script in a produced report never speaks to this server as the AFOS page would; a PDF or an image gets none.
        CFG-1750: under an HTML page's id, /open/<id>/<sub> is a file of the page's own folder or below (its images, stylesheets),
        confined there by opens.sibling — refused 403, missing 404 (never the page), over the cap 413; every asset is sandboxed."""
        hit = self.app.opens.asset(oid, sub)
        if hit is None:
            return self._send(404, {"error": "not found"})
        if hit == opens.REFUSED:
            return self._send(403, {"error": "not served"})
        if hit == opens.TOO_LARGE:
            return self._send(413, {"error": "too large"})
        path, ctype = hit
        own = self.app.opens.file(oid)
        asset = own is None or own[0] != path
        try:
            if asset:   # the realpath opens.sibling checked: no link may be swapped in after the check
                with os.fdopen(os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)), "rb") as fh:
                    data = fh.read(opens.ASSET_MAX_BYTES + 1)
                if len(data) > opens.ASSET_MAX_BYTES:
                    return self._send(413, {"error": "too large"})
            else:
                with open(path, "rb") as fh:
                    data = fh.read()
        except OSError:
            return self._send(404, {"error": "not found"})
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Disposition", "inline")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        if ctype in opens.SANDBOXED or asset:
            self.send_header("Content-Security-Policy", opens.SANDBOX_CSP)
        self.end_headers()
        self.wfile.write(data)

    def _guard(self):
        # the request's path, percent-decoded ONCE, is the string the gate and every route judge (review 2026-12-18 #1: the gate
        # read the raw path while do_GET routed on the decoded one, so /api/%68ands/ext passed a gate that hides /api/hands/ext)
        self.route = unquote(urlparse(self.path).path)
        port = self.server.server_address[1]
        if not host_ok(self.headers.get("Host"), port, self.app.origins_for(port)):
            self._send(403, {"error": "host not allowed"})
            return False
        if getattr(self.server, "public", False):   # the public listener (CFG-1302 S4): the passkey gate before any route
            return self.app.public.gate(self)
        return True

    def _hands_key(self):
        key = self.headers.get("X-Hands-Key")
        if key is None and (self.headers.get("Authorization") or "").startswith("Bearer "):
            key = self.headers["Authorization"][len("Bearer "):].strip()
        return key

    def _lab(self, raw):
        """GET /lab/<token>/<rest> (CFG-1313, aos/labwall.py): the display server's answer, sandboxed — an opaque origin that
        reaches neither AFOS's API nor the page around it; frameable (a frame inside the sandboxed wall has no origin 'self'
        could match), so the secret path is what guards it. Anything else: 404, and the display server is never asked."""
        tok, sep, rest = raw[len("/lab/"):].partition("/")
        r = self.app.lab.proxy(tok, rest) if self.app.lab is not None and sep else None
        if r is None:
            return self._send(404, {"error": "not found"})
        code, ctype, body, extra = r
        self.send_response(code)
        for k, v in (("Content-Type", ctype), ("Content-Length", str(len(body))), ("X-Content-Type-Options", "nosniff"),
                     ("Content-Security-Policy", "sandbox allow-scripts"), ("Cache-Control", "no-store"),
                     ("Referrer-Policy", "no-referrer"), *extra):
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _browser_origin_ok(self, required):
        """The page's Origin on a /browser/ request is one of AFOS's own (aos/origins.py); `required`: it must be there (a WebSocket
        upgrade, a POST — a browser always sends it). → None, or the refusal already sent."""
        port = self.server.server_address[1]
        if not self.app.origins_for(port).origin_ok(self.headers.get("Origin"), required=required):
            return self._send(403, {"error": "the AFOS page's own origin only"})
        # a GET carries no Origin from a browser: another site's <img> or no-cors fetch is told apart by Sec-Fetch-Site
        if (self.headers.get("Sec-Fetch-Site") or "same-origin") not in ("same-origin", "none"):
            return self._send(403, {"error": "the AFOS page's own origin only"})
        return True

    def _browser_ws(self):
        """GET /browser/ws: neko's signalling WebSocket for the viewer (CFG-1302 S3, aos/browserproxy.py) — the page's own Origin
        only, then the upstream socket with AFOS's token, the upstream's 101 handed back as it came, then bytes both ways until
        either side closes. Nothing else is served on this connection."""
        h = self.headers
        key = h.get("Sec-WebSocket-Key")
        if "websocket" not in (h.get("Upgrade") or "").lower() or "upgrade" not in (h.get("Connection") or "").lower() or not key \
                or h.get("Sec-WebSocket-Version") != "13":
            return self._send(400, {"error": "a WebSocket upgrade, please"})
        if self._browser_origin_ok(required=True) is not True:
            return
        neko = self.app.neko
        if not neko.configured():
            return self._send(503, {"error": browserproxy.UNCONFIGURED})
        try:
            up, head, status, extra = neko.ws_connect(key)
        except browserproxy.NoCreds as e:
            return self._send(503, {"error": str(e)})
        except (browserproxy.Refused, browserproxy.Unreachable) as e:
            return self._send(502, {"error": str(e)})
        if status != 101:
            up.close()
            return self._send(502, {"error": f"the Z8 browser's stream answered {status} to the WebSocket"})
        self.close_connection = True
        try:
            self.connection.sendall(head + extra)   # the upstream's own 101 (its accept value is for the page's key)
        except OSError:
            up.close()
            return
        browserproxy.splice(self.connection, up)   # RFC 6455: the page sends no frame before the 101, so rfile holds nothing yet

    def _browser_api(self, method):
        """GET/POST /browser/api/<rest>: neko's REST API with AFOS's Bearer (aos/browserproxy.py); the page's cookies never travel,
        the upstream's never come back. A dot segment or an absolute path: 404, no call."""
        if self._browser_origin_ok(required=method == "POST") is not True:
            return
        neko = self.app.neko
        if not neko.configured():
            return self._send(503, {"error": browserproxy.UNCONFIGURED})
        path = browserproxy.api_path(self.route[len("/browser/api/"):])
        if path is None:
            return self._send(404, {"error": "not found"})
        query = urlparse(self.path).query
        body, ctype = None, None
        if method == "POST":
            n = int(self.headers.get("Content-Length") or 0)
            if n > browserproxy.MAX_BODY:
                return self._send(413, {"error": "too large"})
            body, ctype = self.rfile.read(n), self.headers.get("Content-Type") or "application/json"
        try:
            st, ct, data = neko.request(method, path + (f"?{query}" if query else ""), body, ctype)
        except browserproxy.NoCreds as e:
            return self._send(503, {"error": str(e)})
        except (browserproxy.Refused, browserproxy.Unreachable) as e:
            return self._send(502, {"error": str(e)})
        return self._send(st, data, ctype=ct)

    def _wopi_listener(self, method):
        """The WOPI listener (make_wopi, review HIGH-1): the one port Collabora Online's container may reach — it serves
        /wopi/files/<id>[/contents] and NOTHING else: no page, no /api, no /office relay, no static file. 404 for the rest."""
        if self.route.startswith("/wopi/files/"):
            return self._wopi(method)
        return self._send(404, {"error": "not found"})

    def _wopi(self, method):
        """GET/POST /wopi/files/<id>[/contents] on the WOPI listener (CFG-1507, aos/wopi.py): Collabora Online's CheckFileInfo, GetFile
        and PutFile for a document AFOS opened — the per-open token (query or Bearer) decides, never the page's origin (CODE calls
        from the Z8's loopback). A PutFile body is read only with a length (411 otherwise) within wopi.MAX_BYTES (413 before a byte is
        read). Nothing of the request — the token least of all — is logged (log_message is silent)."""
        query = {k: v[0] for k, v in parse_qs(urlparse(self.path).query).items()}
        body = b""
        if method == "POST":
            raw = (self.headers.get("Content-Length") or "").strip()
            if self.headers.get("Transfer-Encoding") is not None or not raw.isdigit():
                return self._send(411, {"error": "a Content-Length, please"})
            if int(raw) > wopi.MAX_BYTES:
                return self._send(413, {"error": wopi.TOO_LARGE})
            body = self.rfile.read(int(raw))
        st, out, ctype = self.app.wopi.route(method, self.route, query, dict(self.headers.items()), body)
        return self._send(st, out, ctype)

    def _office_listener(self, method):
        """The editor's listener (make_office, CFG-1507 C3): /office/<rest> relayed and NOTHING else — no page, no /api, no /wopi, no
        static file. 404 for the rest."""
        if self.route.startswith("/office/"):
            return self._office(method)
        return self._send(404, {"error": "not found"})

    def _office(self, method):
        """GET/POST /office/<rest> (CFG-1507, aos/officeproxy.py): Collabora Online's editor through AFOS on the office listener (C3: the
        iframe's own origin) — the AFOS page's origin and this listener's own only, the admin doors 404 before CODE is asked, the
        editor's WebSocket upgrade spliced to CODE, HTTP relayed with the RAW path (CODE's WebSocket path carries the percent-encoded
        WOPISrc as one segment) and a body within officeproxy.MAX_BODY. Unconfigured: 503; CODE silent: 502."""
        raw_path = urlparse(self.path).path
        if not officeproxy.path_ok(raw_path) or not officeproxy.decoded_ok(self.route):
            return self._send(404, {"error": "not found"})
        if self._office_origin_ok(method) is not True:
            return
        code = self.app.code
        if not code.configured():
            return self._send(503, {"error": officeproxy.UNCONFIGURED})
        query, headers, client = urlparse(self.path).query, dict(self.headers.items()), self.client_address[0]
        if method == "GET" and "websocket" in (self.headers.get("Upgrade") or "").lower():
            return self._office_ws(code, raw_path, query, headers, client)
        body = None
        if method == "POST":
            raw = (self.headers.get("Content-Length") or "").strip()
            if self.headers.get("Transfer-Encoding") is not None or not raw.isdigit():
                return self._send(411, {"error": "a Content-Length, please"})
            if int(raw) > officeproxy.MAX_BODY:
                return self._send(413, {"error": "too large"})
            body = self.rfile.read(int(raw))
        try:
            st, hdrs, data = code.request(method, raw_path, query, headers, body, client=client)
        except officeproxy.Unreachable as e:
            return self._send(502, {"error": str(e)})
        self.send_response(st)
        for k, v in hdrs:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _office_origin_ok(self, method):
        """Who may reach the relay (CFG-1507 C3): the AFOS page — its origins (the form post that loads the editor into the iframe:
        Sec-Fetch-Site same-site, another port of the same host) — and the editor's frame itself, this listener's own origin (its
        scripts, its WebSocket, insertfile: same-origin). A foreign page's Origin is refused, as is a POST without one and a
        cross-site GET (another site's <img> or <script>). → True, or the refusal already sent."""
        origin, need = self.headers.get("Origin"), method == "POST"
        page, own = self.app.origins_for(self.app.cfg.port), self.app.origins_for(self.server.server_address[1])
        if not (page.origin_ok(origin, required=need) or own.origin_ok(origin, required=need)):
            return self._send(403, {"error": "the AFOS page's own origin only"})
        if (self.headers.get("Sec-Fetch-Site") or "same-origin") not in ("same-origin", "same-site", "none"):
            return self._send(403, {"error": "the AFOS page's own origin only"})
        return True

    def _office_ws(self, code, raw_path, query, headers, client):
        """The editor's WebSocket (/office/cool/<doc>/ws): the upgrade handed to CODE with the page's own key, CODE's 101 given back as
        it came, then bytes both ways until either side closes; nothing else is served on this connection."""
        h = self.headers
        if "upgrade" not in (h.get("Connection") or "").lower() or not h.get("Sec-WebSocket-Key") or h.get("Sec-WebSocket-Version") != "13":
            return self._send(400, {"error": "a WebSocket upgrade, please"})
        try:
            up, head, status, extra = code.ws_connect(raw_path, query, headers, client=client)
        except officeproxy.Unreachable as e:
            return self._send(502, {"error": str(e)})
        if status != 101:
            up.close()
            return self._send(502, {"error": f"the embedded office answered {status} to the WebSocket"})
        self.close_connection = True
        try:
            self.connection.sendall(head + extra)
        except OSError:
            up.close()
            return
        officeproxy.splice(self.connection, up, idle=officeproxy.WS_IDLE)

    def _hands_ws(self):
        """GET /api/hands[?browser=pc|z8]: the afos-hands extension's WebSocket (CFG-1328) — its own origin only (a web page never
        gets the door), pinned per browser (CFG-1302 S3: the PC's Chrome, the Z8 browser; none named is the PC's), then the pairing
        with that browser's token and the link's whole life on this thread; nothing else is served on this connection."""
        origin = self.headers.get("Origin") or ""
        browser = hands.browser_of(parse_qs(urlparse(self.path).query).get("browser", [""])[0])
        if browser is None:
            return self._send(400, {"error": hands.UNKNOWN_BROWSER})
        if not self.app.hands.origin_ok(origin, browser):   # chrome-extension:// only, and once paired only that extension's id
            return self._send(403, {"error": "the AFOS hands extension only"})
        ws = wsock.accept(self)
        self.close_connection = True
        if ws is not None:
            port = self.server.server_address[1]
            self.app.hands.serve(ws, port, origin, self.app.origins_for(port), browser)

    def do_GET(self):
        if not self._guard():
            return
        if getattr(self.server, "wopi", False):   # the WOPI listener (CFG-1507, review HIGH-1): Collabora's three calls, nothing else
            return self._wopi_listener("GET")
        if getattr(self.server, "office", False):   # the editor's listener (CFG-1507 C3): /office/ relayed, nothing else
            return self._office_listener("GET")
        path = self.route
        # CFG-1395: a page is polling — the heartbeat the sessions' hooks read as "AFOS is running" (every poll of the page:
        # /api/persona every 3 s, the tab every 4 s, /api/fleet-state every 5 s, the state). The live shell only: a test copy
        # (the screenshot tour on :8432) must not make a hook hold a question for a card nobody looks at.
        if path in ("/api/state", "/api/fleet-state", "/api/persona", "/api/afos-alive") or path.startswith("/api/session/"):
            self.app.page_at = time.monotonic()   # a page is open (CFG-1474: an open waits for one; every copy)
            if self.app.cfg.host_actions:
                self.app.asks.beat()
                self.app.remote_beat()   # CFG-1511: and the other machines' hooks, over the hop (throttled there)
        if path == "/api/afos-alive":   # CFG-1392: a HIDDEN page polls nothing and beats this once a minute instead
            return self._send(200, {"ok": True, "live": bool(self.app.cfg.host_actions)})
        if path == "/api/here":   # CFG-1302 S2: which machine answers here + the fallback switch's state — the watcher's probe (no beat)
            return self._send(200, self.app.here_view())
        if path == "/auth/me":   # CFG-1302 S4: on the plain listener there is no passkey session — the page's pubauth.js stays idle
            return self._send(200, {"public": False})
        if path.startswith("/office/"):   # the editor lives on the office listener (CFG-1507 C3): no /office/ door on the page's port
            return self._send(404, {"error": "not found"})
        if path == "/api/office-doc":   # the embedded office's open documents and what waits for the PC (CFG-1507)
            return self._send(200, self.app.officedocs.view())
        if path == "/api/hands":   # the hands extension's door (CFG-1328)
            return self._hands_ws()
        if path == "/browser/ws":   # the Z8 browser's stream: neko's WebSocket, spliced (CFG-1302 S3)
            return self._browser_ws()
        if path.startswith("/browser/api/"):   # … and its API, with AFOS's token
            return self._browser_api("GET")
        if path == "/api/hands/ext":   # CFG-1443: the version the paired browser runs (versions only) — serve.sh's restart line asks it
            h = self.app.hands_ext()
            return self._send(200, {"paired": False} if h is None else {"paired": True, **h})
        if path == "/api/hands/status":   # a caller's look: is a browser paired, which tabs did the user stop
            if not self.app.hands.caller_ok(self._hands_key()):
                return self._send(401, {"error": "hands key required"})
            return self._send(200, self.app.hands.status())
        if path == "/api/state":
            self.app.settle_layout()
            return self._send(200, self.app.build_state())
        if path == "/api/firstrun":   # the first run's step (CFG-1327 S2, UN-091): the page asks every 4 s while it waits
            return self._send(200, self.app.firstrun_view())
        if path == "/api/opens":   # what sessions opened for him and no page has taken yet (CFG-1474; the fleet-state poll carries it too)
            return self._send(200, {"opens": self.app.opens.pending()})
        if path.startswith("/open/"):   # a file a session opened for him, served to its docked Chrome window (CFG-1474): by id only
            seg = path.split("/", 3)   # ["", "open", id, sub-path (CFG-1750: an HTML page's assets)]
            return self._open_file(seg[2] if len(seg) > 2 else "", seg[3] if len(seg) > 3 else "")
        if path.startswith("/api/scratchpad/"):   # a scratchpad's text and version, or /versions — its history, read-only — by its pad id only (CFG-1214)
            pid, *sub = path[len("/api/scratchpad/"):].split("/")
            if not scratchpad.is_tab(scratchpad.PREFIX + pid) or sub not in ([], ["versions"]):
                return self._send(404, {"ok": False, "error": scratchpad.NO_PAD})
            return self._send(*(self.app.pads.versions(pid) if sub else self.app.pads.get(pid)))
        if path == "/api/dock":   # the docked browser's tabs and the docked documents, every 2 s (CFG-1328, CFG-1348; dock-ui.js)
            return self._send(200, self.app.dock_view())
        if path == "/api/infra":
            return self._send(200, infra.collect(self.app.first_resource()))
        if path == "/api/performance":   # UN-067: a task manager's performance tab
            here = self.app.local_gpu()   # CFG-1712: this machine under its own name, every card with its own lease
            d = {k: v for k, v in self.app._cached("perf-slow", 15, lambda: infra.collect(self.app.first_resource())).items() if k != "home"}
            lv = dict(self.app.live_load())
            gpus = infra.card_leases(lv.pop("gpus", None) or [], here["resources"], self.app.remote_lease_raw)
            loads = self.app.remote_loads()   # the other machines too (CFG-1314); "pending" until its first read answered
            machines = infra.remote_machines(loads, self.app.remote_lease_raw, machines=self.app.gpu_remotes(),
                                             pending={h for h in loads if ("remote-" + h) not in self.app._cache})
            return self._send(200, dict(d, **lv, machine=here["name"], gpus=gpus, machines=machines))
        if path == "/api/infrastructure":   # shares the dots' probe (CFG-1285): fresh from the background, else probed now
            return self._send(200, self.app._cached("infrastructure", INFRA_TTL, self.app.infrastructure) or {"hosts": [], "afd": False})
        if path == "/api/deps":   # Settings' dependency versions (CFG-1286), read off the request thread
            return self._send(200, self.app.deps_view() or {"rows": None, "pending": True})
        if path == "/api/services":   # web apps the fleet built, for the stage (UN-051); this desktop's projects only
            return self._send(200, self.app.services_filtered())
        if path == "/api/home":
            return self._send(200, self.app._cached("home", 60, self.app.home))
        if path == "/api/apps":   # the taskbar mirror (UN-062, UN-063)
            return self._send(200, self.app._cached("apps", 15, self.app.apps.view))
        if path == "/api/calendar":   # what's next, led by the calendar (UN-054); the month tab asks for more days
            q = parse_qs(urlparse(self.path).query)
            days = int(q["days"][0]) if q.get("days", [""])[0].isdigit() else 7
            days = max(1, min(62, days))
            first = q.get("from", [""])[0]
            first = first if re.fullmatch(r"\d{4}-\d{2}-\d{2}", first) else None
            return self._send(200, self.app.calendar_view(days, first))   # the raw read is cached, the desktop's filter applied after
        if path == "/api/messages":   # the messages tab (CFG-1347): grouped by person or newest first
            q = parse_qs(urlparse(self.path).query)
            view = q.get("view", ["time"])[0]
            before_str = q.get("before", [""])[0]
            before = float(before_str) if before_str and re.fullmatch(r"\d+(\.\d+)?", before_str) else None
            limit_str = q.get("limit", ["50"])[0]
            limit = int(limit_str) if limit_str.isdigit() else 50
            return self._send(200, self.app.messages_view(view, before, min(limit, 200)))
        if path == "/api/board":   # the task board tab (UN-071), filterable by project; this desktop's projects only
            proj = parse_qs(urlparse(self.path).query).get("project", [""])[0] or None
            return self._send(200, self.app.board_view(proj))
        if path == "/api/tree":   # folders as an Explorer tree (UN-058); nodes by id only
            return self._send(200, self.app.tree.roots())
        if path.startswith("/api/tree/"):
            kids = self.app.tree.children(path[len("/api/tree/"):])
            return self._send(200, kids) if kids is not None else self._send(404, {"error": "unknown folder"})
        if path.startswith("/api/icon/") and path.endswith(".png"):
            img = self.app.apps.icon(path[len("/api/icon/"):-4])
            kind = "image/svg+xml" if img and img.lstrip()[:1] == b"<" else "image/png"   # KDE themes are mostly SVG
            return self._send(200, img, kind, cache=True) if img else self._send(404, {"error": "no icon"})
        if path == "/api/chat/reply":
            return self._send(200, self.app.chat_reply())
        if path == "/api/frame-probe":   # Website widgets (CFG-1230): readable in a frame only when the AFOS frames extension
            # (CFG-1229) removed these two headers — the page's same-origin test whether the extension is on
            return self._send(200, '<!doctype html><p id="afos-probe">framed</p>', "text/html; charset=utf-8",
                              extra=(("X-Frame-Options", "DENY"),))
        if path == "/api/fleet-state":   # the moon, the account chip, the tabs' ↻ ☾ badge and ring, the top line (CFG-1259, CFG-1269)
            return self._send(200, self.app.fleet_state())
        if path == "/api/persona":   # the badge's light poll: who is active, whether they are working (UN-092)
            return self._send(200, self.app.persona_view(self.app.sessions()))
        if path == "/api/voice/status":   # the cloned voices (CFG-1238): the worker, the fallback setting, each voice's state
            return self._send(200, self.app.voices.status())
        if path == "/api/assistant/devices":   # the mic's drop-up: the voice assistant's tray picks while it runs (CFG-1250, UN-042)
            return self._send(200, self.app.assistant.devices())
        if path.startswith("/api/voice/"):   # a persona's line (default: her fixed one) as WAV, from the cache or the Z8 worker;
            # 503 + {"why"} when she cannot speak now — the page shows the note, or the browser voice if the user chose that
            text = parse_qs(urlparse(self.path).query).get("text", [None])[0]
            return self._send(*self.app.voices.speak(path[len("/api/voice/"):], text))
        if path == "/api/logo":   # the logo picker (CFG-1289): the built-in marks, the upload, the pick, the badge's place
            return self._send(200, self.app.logo.view())
        if path == "/api/console":   # the console view's settings (CFG-1324): the gear's popover and Settings › Console read them
            return self._send(200, self.app.console.view())
        if path == "/api/chat-colours":   # each persona's reply colours (CFG-1396): Settings › Personas and her ▾ read them
            return self._send(200, self.app.chat_colours())
        if path == "/api/logo/upload":   # the user's own logo, from the shell's state dir
            up = self.app.logo.upload_path()
            if not up:
                return self._send(404, {"error": "no uploaded logo"})
            with open(up, "rb") as fh:
                return self._send(200, fh.read(), self.app.logo.upload_type() or "application/octet-stream")
        if path.startswith("/api/logo/") and path.endswith(".svg"):   # a built-in mark
            svg = logo.SVG.get(path[len("/api/logo/"):-4])
            return self._send(200, svg, "image/svg+xml", cache=True) if svg else self._send(404, {"error": "unknown logo"})
        if path.startswith("/api/persona-chat/"):   # a persona's own tab: its chat, its brain, LM Studio's state, a warning
            view = self.app.persona_chat_view(path[len("/api/persona-chat/"):])
            return self._send(200, view) if view else self._send(404, {"error": "unknown persona"})
        if path.startswith("/api/agif/") and path.endswith(".gif"):   # a live project's animated GIF (UN-099)
            gif = self.app.agif.read(path[len("/api/agif/"):-4])
            return self._send(200, gif, "image/gif", cache=True) if gif else self._send(404, {"error": "no gif"})
        if path.startswith("/api/agif/") and path.endswith(".png"):   # … its first frame, still: the tile while idle (CFG-1392)
            png = self.app.agif.still(path[len("/api/agif/"):-4])
            return self._send(200, png, "image/png", cache=True) if png else self._send(404, {"error": "no gif"})
        if path.startswith("/api/art/") and path.endswith(".svg"):
            body, ctype = self.app.art(path[len("/api/art/"):-4])
            return self._send(200, body, ctype)
        if path.startswith("/api/session/"):
            view = self.app.session_view(path[len("/api/session/"):],
                                         console="view=console" in (urlparse(self.path).query or ""))
            return self._send(200, view) if view else self._send(404, {"error": "unknown project"})
        if path.startswith("/lab/"):   # a lab's wall and viewers under the secret path (CFG-1313): the raw path, never unquoted
            return self._lab(urlparse(self.path).path)
        rel = "index.html" if path == "/" else path.lstrip("/")
        full = os.path.realpath(os.path.join(STATIC, rel))
        if not full.startswith(os.path.realpath(STATIC) + os.sep) or not os.path.isfile(full):
            return self._send(404, {"error": "not found"})
        with open(full, "rb") as fh:
            data = fh.read()
        if rel == "index.html":   # the page learns the build it was loaded with (CFG-1342)
            data = owner_page(build.stamp(data, self.app.build), self.app.owner)
        self._send(200, data, mimetypes.guess_type(full)[0] or "application/octet-stream")

    def do_POST(self):
        if not self._guard():
            return
        if getattr(self.server, "wopi", False):   # the WOPI listener (CFG-1507, review HIGH-1): PutFile with its own cap, nothing else
            return self._wopi_listener("POST")
        if getattr(self.server, "office", False):   # the editor's listener (CFG-1507 C3): the editor's own POSTs to CODE, nothing else
            return self._office_listener("POST")
        path = self.route   # decoded once in _guard, the same string the gate judged
        if path.startswith("/browser/api/"):   # the Z8 browser's API through AFOS (CFG-1302 S3): its own body rules, before the JSON gate
            return self._browser_api("POST")
        if path.startswith("/office/"):   # the editor lives on the office listener (CFG-1507 C3): no /office/ door on the page's port
            return self._send(404, {"error": "not found"})
        if path.startswith("/api/photo/"):
            return self._post_photo(path[len("/api/photo/"):])
        if path == "/api/voice":   # the query (trigger=1) is read inside
            return self._post_voice()
        if path == "/api/attach":   # a file's bytes for a chat or a basket (CFG-1265): raw, not JSON
            return self._post_attach()
        if path == "/api/logo/upload":   # the user's own AFOS logo (CFG-1289, Q-1289-LOGO): raw, not JSON
            return self._post_logo()
        if path.startswith("/api/scratchpad/"):   # a scratchpad's text to its file, by its pad id (CFG-1214): text/plain, not JSON
            return self._post_pad(path[len("/api/scratchpad/"):])
        if path == "/api/afos-alive":   # CFG-1392 / CFG-1395: the page's pagehide beacon {"gone": true} — sendBeacon sends it as
            # text/plain, so it is read before the JSON gate; the heartbeat goes at once (live shell only), and a hook holding a
            # question for the card releases it to the built-in box within one poll. text/plain needs no preflight: a foreign
            # Origin (another site, the office listener's) never ends his card's hold (C3 review finding 3)
            if not self.app.origins_for(self.server.server_address[1]).origin_ok(self.headers.get("Origin")):
                return self._send(403, {"error": "foreign origin"})
            raw = self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 4096))
            try:
                gone = bool((json.loads(raw or b"{}") or {}).get("gone"))
            except (ValueError, AttributeError):
                gone = b"gone" in raw
            if gone and self.app.cfg.host_actions:
                self.app.asks.gone()
                self.app.remote_gone()   # CFG-1511: the other machines' hooks lose their viewer too
            return self._send(200, {"ok": True, "gone": bool(gone and self.app.cfg.host_actions)})
        if not (self.headers.get("Content-Type") or "").startswith("application/json"):
            return self._send(415, {"error": "json only"})
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_JSON_BODY:   # CFG-1705 S0: refused whole, never read in part (the old 64 KB read cut a long line into bad JSON)
            return self._send(413, {"ok": False, "error": f"request too large (over {MAX_JSON_BODY:,} bytes) — nothing done"})
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except (ValueError, RecursionError):   # deep nesting raises RecursionError, not ValueError
            return self._send(400, {"error": "bad json"})
        app = self.app
        desk = sourcelog.token(self.headers.get(sourcelog.DESK_HEADER))   # the desktop the page shows (CFG-1478)
        if sourcelog.recorded(path, body):   # every open, signal and desktop verb: from which page, on which desktop, what client
            app.srclog.write(sourcelog.entry(path, body, self.headers, self.client_address[0], app.desks.active()))
        if path == "/api/hands/call":   # a caller's command to the hands broker (CFG-1328): the 0600 key, then the policy
            if not app.hands.caller_ok(self._hands_key()):
                return self._send(401, {"error": "hands key required"})
            return self._send(*app.hands.call(body))
        if path == "/api/hands/resume":   # his Resume on a stopped tab's button (Q-1328-11): the AFOS page only, never a caller
            why = app.hands.page_ok(self.headers, self.server.server_address[1], app.origins_for(self.server.server_address[1]))
            if why:
                return self._send(403, {"ok": False, "error": why})
            tab = body.get("tab") if isinstance(body, dict) else None
            if not isinstance(tab, int) or isinstance(tab, bool):
                return self._send(400, {"ok": False, "error": "a tab id, please"})
            browser = hands.browser_of(body.get("browser"))   # CFG-1302 S3: the Z8 browser's tab, or (unnamed) the PC's
            if browser is None:
                return self._send(400, {"ok": False, "error": hands.UNKNOWN_BROWSER})
            return self._send(200, app.hands.resume(tab, browser))
        if path in HOST_ACTIONS and not app.cfg.host_actions:
            print(f"refused on a test copy: {path} {json.dumps(body)[:200]}", flush=True)
            return self._send(200, {"ok": False, "error": f"test copy: {path} acts on the PC only from the live :{DEFAULT_PORT}"})
        loop = re.fullmatch(r"/api/session/([^/]+)/(loop|autocls|end|jobs)", path)
        if (path in CONTROL_ACTIONS or loop) and not app.cfg.host_actions:   # the user's real night: DND, AFK, care, loops, the automatic cls (CFG-1259, CFG-1242), ending a session (CFG-1451), stopping its jobs (CFG-1472)
            print(f"refused on a test copy: {path} {json.dumps(body)[:200]}", flush=True)
            return self._send(200, {"ok": False, "error": f"test copy: care, loop, AFK, DND, the automatic cls switch, ending a session and stopping its jobs only from the live :{DEFAULT_PORT}"})
        if path == "/api/here":   # the one click back to the Z8 (CFG-1302 S2, Q-1302-7): recorded for the watcher
            return self._send(*app.here_op(body))
        if path == "/api/night":   # the moon and its ▾ (Q-AFOS-NIGHT)
            return self._send(*app.night_op(body))
        if path == "/api/autocls/settings":   # Settings › Automatic cls: the switch, care's default limit (CFG-1242 S2)
            return self._send(*app.autocls_settings_op(body))
        if path == "/api/voice/settings":   # Settings › Voices: what happens when a cloned voice is unavailable (CFG-1238);
            if "persona" in body:            # with a persona: her pick among her voices, from her ▾ (UN-125, CFG-1309)
                return self._send(*app.voices.set_voice(body.get("persona"), body.get("voice")))
            return self._send(*app.voices.set_fallback(body.get("fallback")))
        if path == "/api/assistant/hush":   # before a persona's line plays: the voice assistant ignores its wake word meanwhile
            return self._send(200, app.assistant.hush(body.get("seconds")))   # (CFG-1318; over the key on another machine, CFG-1302 S1)
        if path == "/api/assistant/devices":   # a pick in its tray's menus, {"speaker"|"mic": name|"automatic"} → its answer (CFG-1250)
            kind, name = next(iter(body.items())) if isinstance(body, dict) and len(body) == 1 else (None, None)
            return self._send(200, app.assistant.set_device(kind, name))
        if loop and loop.group(2) == "autocls":   # the countdown clicked: postpone (Q-1242-CANCEL)
            return self._send(*app.autocls_op(loop.group(1), body))
        if loop and loop.group(2) == "end":   # the × on a session tab (CFG-1451): end it after his Yes, or interrupt its shutdown
            return self._send(*app.end_op(loop.group(1), body))
        if loop and loop.group(2) == "jobs":   # the × on a tab whose session is gone while its jobs run (CFG-1472): kill them
            return self._send(*app.jobs_op(loop.group(1), body))
        if loop:   # a session tab's ↻▾ (Q-AFOS-TABSTATE)
            return self._send(*app.loop_op(loop.group(1), body))
        if path.startswith("/api/desktops/"):   # the desktop strip's verbs (UN-079)
            return self._send(*app.desktop_op(path[len("/api/desktops/"):], body, desk))
        if path == "/api/signal":
            app.signal(str(body.get("item", "")), str(body.get("op", "")), body.get("before"), desk)
        elif path == "/api/reseed":
            return self._send(200, {"seed": app.seeds.reseed(str(body.get("item")))})
        elif path == "/api/seed-reset":
            app.seeds.reset(str(body.get("item")))
        elif path == "/api/permission" and body.get("state") in ("granted", "declined", "ask"):
            perms = load_json(app._p("permissions.json"), {})
            perms[str(body.get("source"))] = body["state"]
            save_json(app._p("permissions.json"), perms)
        elif path == "/api/answer" and body.get("answer") in ("yes", "later", "no"):
            ans = load_json(app._p("answers.json"), {})
            ans[str(body.get("id"))] = body["answer"]
            save_json(app._p("answers.json"), ans)
            if body["answer"] == "yes" and body.get("project"):
                app.signal("project:" + str(body["project"]), "grow")
                app.signal("project:" + str(body["project"]), "open")
        elif path == "/api/traits":
            tr = load_json(app._p("traits.json"), {})
            tr[str(body.get("item"))] = body.get("traits") or {}
            save_json(app._p("traits.json"), tr)
        elif path.startswith("/api/session/") and path.endswith(("/send", "/start", "/answer", "/release")):   # the key may be project%40machine (CFG-1321)
            return self._send(*app.session_verb(*path[len("/api/session/"):].rsplit("/", 1), body))
        elif path == "/api/open":
            ident = str(body.get("id", ""))
            ok = app.open_doc(ident)
            if ok:
                app.log_event(ident, desk)
            return self._send(200, app.pc_note({"ok": ok}))   # pc_note: "PC off" while the PC is away (CFG-1302 S1)
        elif path == "/api/media":   # previous / play-pause / next (UN-068)
            return self._send(200, app.pc_note({"ok": app.media.send(str(body.get("op", "")))}))
        elif path == "/api/fs-open":
            return self._send(200, {"ok": app.tree.open(str(body.get("id", "")))})
        elif path == "/api/launch":   # a taskbar or Start-menu entry; Chrome and the LibreOffice apps dock in the chat (CFG-1469)
            win = body.get("win")
            return self._send(200, app.launch(str(body.get("id", "")), str(win) if isinstance(win, str) and win.startswith("win:") else None))
        elif path == "/api/photo-remove":
            app.remove_photo(str(body.get("item", "")))
        elif path in ("/api/people/merge", "/api/people/group", "/api/people/email"):   # the user's corrections
            if path.endswith("merge"):
                err = app.merge_people(body.get("from"), body.get("into"))
            elif path.endswith("group"):
                err = app.set_group(body.get("id"), body.get("group"))
            else:   # /api/people/email (CFG-1360)
                err = app.set_email(body.get("id"), body.get("email"))
            return self._send(400, {"ok": False, "error": err}) if err else self._send(200, {"ok": True})
        elif path == "/api/social":   # the user's choice per network (UN-061)
            sid, st = str(body.get("id", "")), str(body.get("state", ""))
            ok = sid in {n["id"] for n in social()} and st in SOCIAL_STATES
            if ok:
                with app.lock:
                    soc = load_json(app._p("social.json"), {})
                    soc[sid] = st
                    save_json(app._p("social.json"), soc)
            return self._send(200, {"ok": ok})
        elif path == "/api/layout":   # column order, up/down order (UN-069); sides, widths, heights under Ctrl (UN-073)
            with app.lock:
                ok, learned = layout.apply(app.learned(), body, AREA_BASE)
                if ok:
                    save_json(app._dp("learned.json"), learned)
            return self._send(200, {"ok": ok})
        elif path == "/api/mosaic":   # Columns | Mosaic, the mosaic's sequence, dragged ratios, hover panels (UN-084)
            with app.lock:
                ok, learned = layout.apply_mosaic(app.learned(), body, AREA_BASE)
                if ok:
                    save_json(app._dp("learned.json"), learned)
            return self._send(200, {"ok": ok})
        elif path == "/api/edges":   # a widget onto an edge as an auto-collapse panel, or back onto the desk (CFG-1346)
            with app.lock:
                learned, op, key = app.learned(), body.get("op"), body.get("key")
                ok, why = False, "unknown action"
                if op == "put":
                    ok, learned, why = edges.put(learned, key, body.get("edge"), layout.widgets(AREA_BASE, learned))
                elif op == "back":
                    ok, learned = edges.back(learned, key)
                    why = None if ok else "that widget is on no edge"
                elif op in ("fold", "unfold"):   # a side column dragged below its minimum, or its strip dragged inward (CFG-1580)
                    ok, learned, why = fold_op(learned, op, body)
                elif op == "pins":   # a side button pinned or unpinned its panel (CFG-1716)
                    ok, learned, why = edges.set_pins(learned, body.get("edge"), body.get("keys"), layout.widgets(AREA_BASE, learned))
                elif op == "ratio":   # the divider between pinned panels dragged: that set's heights (CFG-1716)
                    ok, learned, why = edges.set_ratio(learned, body.get("keys"), body.get("shares"), layout.widgets(AREA_BASE, learned))
                if ok:
                    save_json(app._dp("learned.json"), learned)
            return self._send(200, {"ok": True}) if ok else self._send(400, {"ok": False, "error": why})
        elif path == "/api/panes":   # a chat tab dragged out onto the desk as a pane, or back into the tab row (CFG-1373)
            with app.lock:
                learned, op, tab = app.learned(), body.get("op"), None
                if op == "add":
                    ok, learned, pid, why = layout.pane_add(learned, body, AREA_BASE, app.coord_key, app.desks.active())
                    out = {"ok": True, "id": pid}
                elif op == "remove":
                    ok, learned, tab = layout.pane_remove(learned, body.get("id"))
                    out, why = {"ok": True, "tab": tab}, "no such pane"
                elif op == "tochat":   # CFG-1715: a browser widget's "+" opened more than a website — a chat widget in its place
                    learned, pid = layout.browser_to_chat(learned, body.get("id"))
                    ok, out = pid is not None, {"ok": True, "id": pid}
                    why = "that is no browser widget on this desktop" if body.get("id") not in panes.panes_with(learned, dock.TAB) \
                        else f"that is enough chat widgets ({chatwidgets.MAX})"
                else:
                    ok, why = False, "unknown action"
                if ok:
                    save_json(app._dp("learned.json"), learned)
                if ok and op == "add" and chatwidgets.is_id(pid):   # a session's tab is the widget's now (CFG-1494): off the desktop's tab list
                    app.tabs_taken([body.get("tab")])
                if ok and op == "remove":
                    app.pane_returned(tab)
            if ok and op == "remove" and tab == dock.TAB:   # a browser widget: its websites close — or his drag gave them to the chat
                out["closed" if body.get("keep") != dock.CHAT else "moved"] = app.dock_pane_gone(body.get("id"), body.get("keep"))
            if ok and op == "tochat":   # its websites live in the chat widget now, the same windows (outside the App's lock, as above)
                out["moved"] = app.dock.rehome_place(app.desks.active(), body.get("id"), out["id"])
            return self._send(200, out) if ok else self._send(400, {"ok": False, "error": why})
        elif path == "/api/role":   # CFG-1715 S2 (Q-1715-ROLE "Widget ▾ menu"): a widget's role — presentation moves the flag there
            with app.lock:
                ok, learned, why = roles.set_role(app.learned(), body.get("id"), body.get("role"))
                if ok:
                    save_json(app._dp("learned.json"), learned)
            return self._send(200, {"ok": True, "presentation": roles.presentation(learned)}) if ok else self._send(400, {"ok": False, "error": why})
        elif path == "/api/chatw":   # a chat widget's tabs and the one it shows, as the page has them now (CFG-1455); its own
            # chat | console switch (op "view", Q-1455-B1)
            cid, op = body.get("id"), body.get("op")
            if op not in ("tabs", "view") or not (chatwidgets.is_id(cid) and cid in chatwidgets.of(app.learned())) or \
                    (op == "view" and body.get("view") not in chatwidgets.VIEWS):
                return self._send(400, {"ok": False, "error": "a chat widget on this desktop and its tabs or its view, please"})
            with app.lock:
                learned = app.learned()
                save_json(app._dp("learned.json"), chatwidgets.set_view(learned, cid, body["view"]) if op == "view"
                          else chatwidgets.set_tabs(learned, cid, body.get("tabs"), body.get("active")))
                # CFG-1494: a tab dropped onto the widget (`took`, the page's chatwTake) leaves the desktop's tab list in the same request
                took = body.get("took") if op == "tabs" else None
                if isinstance(took, str) and took in chatwidgets.of(app.learned()).get(cid, {}).get("tabs", []):
                    app.tabs_taken([took])
            return self._send(200, {"ok": True})
        elif path == "/api/empty":   # an empty widget: free real estate (UN-073)
            with app.lock:
                learned, op = app.learned(), body.get("op")
                ok, eid = False, None
                if op == "add":
                    learned, eid = layout.add_empty(learned)
                    ok = eid is not None
                elif op == "remove":
                    ok, learned = layout.remove_empty(learned, str(body.get("id", "")))
                if ok:
                    save_json(app._dp("learned.json"), learned)
            return self._send(200, {"ok": ok, "id": eid} if op == "add" and ok else {"ok": ok})
        elif path == "/api/widget":   # × under Ctrl, the picker in an empty widget (CFG-1223)
            return self._send(200, app.widget_op(body))
        elif path == "/api/web":   # a Website widget's address, ◀ and ⟳ (CFG-1230); every address logged (UN-110)
            return self._send(*app.web_op(body))
        elif path == "/api/web/settings":   # the start page and the search (Q-1230 3)
            ok = app.set_web_settings(body)
            return self._send(200 if ok else 400, {"ok": ok} if ok else {"ok": False, "error": "an http(s) start page, a search URL with {q}"})
        elif path == "/api/dock":   # a website tab: open it, show / hide / close its docked Chrome window (CFG-1328)
            return self._send(*app.dock_op(body))
        elif path == "/api/office":   # an office document docked in LibreOffice: open, show, hide, close (CFG-1348)
            return self._send(*app.office_op(body))
        elif path == "/api/office-doc":   # the embedded office (CFG-1507): open a document, a new one, close, flush the PC write-backs
            return self._send(*app.office_doc_op(body))
        elif path == "/api/scratchpads":   # a new, empty scratchpad from the chat's "+" (CFG-1713)
            return self._send(*app.pad_new(body))
        elif path == "/api/opens":   # a session's open for him (open-file.sh), or the page taking one (CFG-1474)
            return self._send(*app.opens_op(body))
        elif path == "/api/site":   # title, icon, and whether it may be framed (memory only; POST: a cross-site page cannot ask)
            return self._send(200, app.site_info(body))
        elif path == "/api/open-url":   # Chrome opens it (a host action: refused above on a test copy)
            return self._send(200, app.open_url(body))
        elif path == "/api/persona":   # the persona overlay switches who is active (UN-092); a local Coordinator: his tab (Q-LOCAL-ON)
            r = app.set_persona(body.get("id"))
            return self._send(200, r) if r else self._send(400, {"ok": False, "error": "unknown persona"})
        elif path == "/api/logo":   # the logo picker's pick, the badge's place (CFG-1289)
            ok, why = app.logo.set(body)
            return self._send(200 if ok else 400, {"ok": ok, "logo": app.logo.view()} if ok else {"ok": False, "error": why})
        elif path == "/api/console":   # the console's text size, colours, background and opacity, or reset (CFG-1324)
            ok, why = app.console.set(body)
            return self._send(200 if ok else 400, {"ok": True, "console": app.console.view()} if ok else {"ok": False, "error": why})
        elif path == "/api/chat-colours":   # a persona's text or reply background colour, or reset (CFG-1396)
            ok, why = app.colours.set(body, {t["key"] for t in app.base_team()})
            return self._send(200 if ok else 400, {"ok": True, "chat_colours": app.chat_colours()} if ok else {"ok": False, "error": why})
        elif path == "/api/persona-brain":   # a persona's ▾: its brain (UN-102, Q-1244-SHOW)
            return self._send(*app.switch_brain(str(body.get("persona") or ""), str(body.get("brain") or "")))
        elif path == "/api/pplx-model":   # CFG-1300 (Q-PPLX-MODEL): a persona's Perplexity model, from her ▾, remembered
            ok, why = app.brains.set_pplx_model(str(body.get("persona") or ""), str(body.get("model") or ""))
            return self._send(200 if ok else 400, {"ok": True} if ok else {"ok": False, "error": why})
        elif path == "/api/brain-url":   # the Z8's address (Q-1234-Z8); "" forgets it
            ok = app.set_brain_url(body.get("brain"), body.get("url"))
            return self._send(200 if ok else 400, {"ok": ok} if ok else {"ok": False, "error": "an http(s) address, please"})
        elif path.startswith("/api/persona-chat/") and path.endswith("/send"):   # a line into one of her chats (UN-117)
            files, err = app.resolve_refs(body.get("files"))   # the chips (CFG-1265)
            if err:
                return self._send(400, {"ok": False, "error": err})
            return self._send(*app.persona_send(path[len("/api/persona-chat/"):-len("/send")], body.get("text"), files=files))
        elif path.startswith("/api/persona-chat/") and path.endswith("/new"):   # another chat with her (UN-117)
            return self._send(*app.new_chat(path[len("/api/persona-chat/"):-len("/new")]))
        elif path == "/api/basket":   # a basket's items: add, remove, clear; a new basket; delete one (CFG-1273)
            return self._send(*app.basket_op(body))
        elif path == "/api/reset-layout":   # the active desktop only (UN-079); its website widgets and Drop areas stay (their
            with app.lock:                  # addresses, their baskets), their places and shapes go with the rest (CFG-1230, CFG-1273)
                learned = app.learned()
                keep = {k: v for k, v in learned.items() if k in ("__web__", "__drop__") and v}
                # CFG-1449: its browser widgets stay too, their websites in them ("web pages should NOT move between layout
                # elements except if dragged by the user"); only their places go
                browsers = {pid: rec for pid, rec in panes.panes_of(learned).items() if rec["tab"] == dock.TAB}
                if browsers:
                    keep[panes.KEY] = browsers
                save_json(app._dp("learned.json"), keep)
                gone_chatw = list(chatwidgets.of(learned))   # the chat widgets go with the layout (CFG-1455) …
            for cid in gone_chatw:   # … their websites are the chat's then, never closed by a reset
                app.dock.move_place(app.desks.active(), cid, dock.CHAT)
        elif path == "/api/onboarded":
            open(app._p("onboarded"), "w").close()
        elif path == "/api/firstrun":   # the first run's steps (CFG-1327 S2): skip, read, desk, restart
            return self._send(*app.firstrun_op(body))
        elif path == "/api/chat":
            text = str(body.get("text", ""))
            if len(text) > MAX_LINE:
                app.log_send(app.coord_key, "refused", "too-long", text)
                return self._send(400, {"ok": False, "error": TOO_LONG, "reply": TOO_LONG})
            files, err = app.resolve_refs(body.get("files"))   # the chips (CFG-1265)
            if err:
                app.log_send(app.coord_key, "refused", "attachment", text)
                return self._send(400, {"ok": False, "error": err, "reply": err})
            try:
                return self._send(200, app.chat(text, files, body.get("page"), body.get("ui"), body.get("again"), body.get("send")))   # page: the docked tab he views; ui: his view (CFG-1441); again (CFG-1457 hold); send: the page's id (CFG-1705)
            except Exception as e:  # noqa: BLE001 — CFG-1366: a failure inside AFOS answers with its reason, never a dropped line
                why = f"{type(e).__name__}: {e}"[:200]
                app.log_send(app.coord_key, "error", why, text)
                return self._send(500, {"ok": False, "error": f"AFOS could not handle the line ({type(e).__name__}) — it was not sent"})
        else:
            return self._send(404, {"error": "unknown action"})
        self._send(200, {"ok": True})


def _is_image(data):
    return data.startswith(b"\x89PNG\r\n\x1a\n") or data.startswith(b"\xff\xd8\xff") or \
        (data[:4] == b"RIFF" and data[8:12] == b"WEBP")


def _post_photo(self, item):
    ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip()
    if ctype not in PHOTO_TYPES:
        return self._send(415, {"error": "png, jpeg or webp only"})
    if not PHOTO_ID.match(item):
        return self._send(400, {"error": "bad item"})
    n = int(self.headers.get("Content-Length") or 0)
    if n > PHOTO_MAX:
        return self._send(413, {"error": "photo larger than 8 MB"})
    data = self.rfile.read(n)
    if not _is_image(data):
        return self._send(400, {"error": "not an image"})
    self.app.save_photo(item, ctype, data)
    return self._send(200, {"ok": True})


Handler._post_photo = _post_photo


def _post_voice(self):
    ctype = self.headers.get("Content-Type") or ""
    if not voice_suffix(ctype):
        return self._send(415, {"error": "audio only"})
    n = int(self.headers.get("Content-Length") or 0)
    if n > VOICE_MAX:
        return self._send(413, {"error": "voice message too long"})
    r = self.app.voice.transcribe(self.rfile.read(n), ctype)
    if "trigger=1" in (urlparse(self.path).query or ""):   # listen mode: only speech that starts with a persona's name counts
        names = [t["hail"] for t in self.app.team_here()]   # this desktop's names (a renamed coder, "local <name>" …; UN-107)
        taken = self.app.assistant.wake_word_taken()   # UN-042: while a voice assistant listens, its wake word is its own (CFG-1250)
        hit = voice_trigger(r.get("text", ""), [n for n in names if not taken or n.lower() != taken.lower()])
        pid, tab = self.app.trigger_persona(hit[0]) if hit else (None, None)   # the Coordinator's name; a sub-persona: its own tab (Q-LOCAL-ON)
        r = dict(r, trigger=hit[0] if hit else None, message=hit[1] if hit else "", persona=pid, tab=tab)
    return self._send(200, r)


Handler._post_voice = _post_voice


def _post_attach(self):
    """A file's bytes for a chat or a basket (CFG-1265, Q-ATTACH-HOW): saved under state/attachments/ only. A cross-site
    page cannot send this: application/octet-stream and the X-File-Name header both need a CORS preflight this server never
    answers, and a foreign Origin is refused outright. Over UPLOAD_MAX it is refused before a byte is read."""
    port = self.server.server_address[1]
    if not self.app.origins_for(port).origin_ok(self.headers.get("Origin")):
        return self._send(403, {"error": "foreign origin"})
    if (self.headers.get("Content-Type") or "").split(";")[0].strip() != "application/octet-stream":
        return self._send(415, {"error": "application/octet-stream only"})
    name = self.headers.get("X-File-Name")
    if name is None:
        return self._send(400, {"error": "X-File-Name missing"})
    try:
        n = int(self.headers.get("Content-Length") or "")
    except ValueError:
        n = -1
    if n < 0:   # a missing or negative length would read until the client stops
        return self._send(411, {"error": "length required"})
    if n > attachments.UPLOAD_MAX:
        return self._send(413, {"error": f"a file larger than {attachments.UPLOAD_MAX // attachments.MB} MB"})
    data = self.rfile.read(n)
    try:
        return self._send(200, self.app.upload(unquote(name), data))
    except ValueError as e:
        return self._send(413, {"error": str(e)})


Handler._post_attach = _post_attach


def _post_pad(self, pid):
    """POST /api/scratchpad/<id>?op=save|overwrite|fork|merge|place|close[&base=<etag>][&place=<k>] (CFG-1214): the tab's text as a
    text/plain body (sendBeacon's shape too, for the save on the way out), at most scratchpad.MAX_BYTES, UTF-8; the page names
    the pad by its id, never a path. A foreign Origin never writes a file of his (text/plain needs no preflight)."""
    port = self.server.server_address[1]
    if not self.app.origins_for(port).origin_ok(self.headers.get("Origin")):
        return self._send(403, {"error": "foreign origin"})
    if not scratchpad.is_tab(scratchpad.PREFIX + pid):
        return self._send(404, {"ok": False, "error": scratchpad.NO_PAD})
    if (self.headers.get("Content-Type") or "").split(";")[0].strip() != "text/plain":
        return self._send(415, {"error": "text/plain only"})
    try:
        n = int(self.headers.get("Content-Length") or "")
    except ValueError:
        n = -1
    if n < 0:
        return self._send(411, {"error": "length required"})
    if n > scratchpad.MAX_BYTES:
        return self._send(413, {"error": scratchpad.TOO_LARGE})
    try:
        text = self.rfile.read(n).decode("utf-8")
    except UnicodeDecodeError:
        return self._send(400, {"ok": False, "error": scratchpad.NOT_TEXT})
    q = {k: v[0] for k, v in parse_qs(urlparse(self.path).query).items()}
    return self._send(*self.app.pad_op(pid, q.get("op"), text, q))


Handler._post_pad = _post_pad


def _post_logo(self):
    """The user's own AFOS logo (CFG-1289, Q-1289-LOGO: "Upload your own", PNG/SVG/GIF): saved as the one upload in the shell's
    state dir and made the active logo. A foreign Origin is refused; the type and the bytes must agree (aos/logo.py)."""
    port = self.server.server_address[1]
    if not self.app.origins_for(port).origin_ok(self.headers.get("Origin")):
        return self._send(403, {"error": "foreign origin"})
    ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip()
    if ctype not in logo.UPLOAD_TYPES:
        return self._send(415, {"error": "png, gif or svg only"})
    try:
        n = int(self.headers.get("Content-Length") or "")
    except ValueError:
        n = -1
    if n < 0:
        return self._send(411, {"error": "length required"})
    if n > logo.UPLOAD_MAX:   # drained (up to a few MB) so the page gets the answer instead of a broken pipe
        self.rfile.read(min(n, 8 * logo.UPLOAD_MAX))
        return self._send(413, {"error": f"a logo larger than {logo.UPLOAD_MAX // 1024} KB"})
    code, why = self.app.logo.upload(ctype, self.rfile.read(n))
    return self._send(code, {"ok": True, "logo": self.app.logo.view()} if code == 200 else {"ok": False, "error": why})


Handler._post_logo = _post_logo


def make_server(cfg):
    check_bind(cfg.host)
    publicsrv.check_config(cfg)   # a half-configured public listener refuses to start at all (CFG-1302 S4)
    handler = type("BoundHandler", (Handler,), {"app": App(cfg)})
    httpd = ThreadingHTTPServer((cfg.host, cfg.port), handler)
    cfg.port = httpd.server_address[1]
    return httpd


def make_wopi(cfg, httpd):
    """AFOS's WOPI listener (CFG-1507, review 2026-12-31 HIGH-1): the same Handler and App on its own loopback port, serving Collabora
    Online its three WOPI calls and nothing else — so the CODE container, which on host networking could reach any port of this
    machine, is given exactly one door (the nft rules `tools/office-code.sh check` prints allow only this port for its cgroup).
    Always made beside the plain listener; cfg.wopi_port 0 (tests) takes a free port and is updated."""
    srv = ThreadingHTTPServer(("127.0.0.1", cfg.wopi_port), httpd.RequestHandlerClass)
    srv.wopi = True
    cfg.wopi_port = srv.server_address[1]
    return srv


def make_office(cfg, httpd):
    """The editor's listener (CFG-1507 C3; review 2026-12-31, C3 design note): the same Handler and App on its own loopback port, relaying
    Collabora Online's editor under /office/ and NOTHING else — the page's iframe loads it from here, so the editor runs in an origin
    of its own (never the page's): a compromised editor reaches no /api on :8431 (CORS lets it read nothing there; every origin check
    refuses its origin) and :8431 has no /office/ door. Always made beside the plain listener; cfg.office_port 0 (tests) takes a
    free port and is updated."""
    srv = ThreadingHTTPServer(("127.0.0.1", cfg.office_port), httpd.RequestHandlerClass)
    srv.office = True
    cfg.office_port = srv.server_address[1]
    return srv


def make_public(cfg, httpd):
    """The public listener beside the plain one (CFG-1302 S4, aos/publicsrv.py): TLS, PROXY v1, the passkey gate — the same
    Handler and App. None unless the certificate, its key and the public origin are configured: off by default."""
    if not publicsrv.check_config(cfg):
        return None
    srv = publicsrv.PublicServer(cfg.public_port, httpd.RequestHandlerClass, publicsrv.TlsFiles(cfg.tls_cert, cfg.tls_key))
    httpd.RequestHandlerClass.app.public.port = cfg.public_port = srv.server_address[1]
    return srv


def config_from_args(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", type=int, default=int(os.environ.get("AOS_PORT", DEFAULT_PORT)))
    # the fleet repository this checkout lives in (prototypes/aos-shell → two levels up), whatever it is called
    ap.add_argument("--fleet-root", default=os.environ.get("AOS_FLEET_ROOT", os.path.dirname(os.path.dirname(HERE))))
    ap.add_argument("--state-dir", default=os.environ.get("AOS_STATE", os.path.join(HERE, "state")))
    ap.add_argument("--brain", choices=("fleet", "openai"), default=os.environ.get("AOS_BRAIN", "fleet"))
    # the Coordinator's project: the fleet repository's own name (its registry row), unless told otherwise (CFG-1327 S1)
    ap.add_argument("--coordinator", default=os.environ.get("AOS_COORDINATOR", ""))
    ap.add_argument("--model-url", default=os.environ.get("AOS_MODEL_URL", "http://127.0.0.1:1234"))
    ap.add_argument("--local-context", type=int, default=int(os.environ.get("AOS_LOCAL_CONTEXT", lmstudio.CONTEXT)))
    ap.add_argument("--voice-cmd", default=os.environ.get("AOS_VOICE_CMD", "auto"))   # CFG-1238: auto | off | a command
    ap.add_argument("--z8-key-file", default=os.environ.get("AOS_Z8_KEY_FILE", ""))   # CFG-1297: default ~/.config/z8-llm/api-key
    ap.add_argument("--pplx-key-file", default=os.environ.get("AOS_PPLX_KEY_FILE", ""))   # CFG-1300: default ~/.config/perplexity/api-key
    ap.add_argument("--assistant-state", default=os.environ.get("AOS_ASSISTANT_STATE", ""))   # CFG-1250: the voice assistant's shell-api.json (owner)
    # CFG-1327 S1: the public AFOS even where the checkout carries an owner overlay (aos/overlay.py)
    ap.add_argument("--public", action="store_true", default=os.environ.get("AOS_PUBLIC", "") == "1")
    ap.add_argument("--machines", default=os.environ.get("AOS_MACHINES", ""))   # CFG-1321: default ~/.config/afos/machines.json on :8431
    ap.add_argument("--origins", default=os.environ.get("AOS_ORIGINS", ""))   # CFG-1302 S1: more page origins (aos/origins.py)
    ap.add_argument("--voice-host", default=os.environ.get("AOS_VOICE_HOST", "z8"))   # CFG-1302 S1: where the speech socket lives
    ap.add_argument("--here-file", default=os.environ.get("AOS_HERE_FILE", ""))   # CFG-1302 S2: the fallback switch's state (aos/here.py)
    # CFG-1302 S3: the Z8 browser's stream (neko) behind /browser/, and its member credential file (aos/browserproxy.py)
    ap.add_argument("--neko-url", default=os.environ.get("AOS_NEKO_URL", ""))
    ap.add_argument("--neko-creds", default=os.environ.get("AOS_NEKO_CREDS", ""))
    # CFG-1507: the embedded office — Collabora Online's loopback address on the Z8 (tools/office-code.sh writes it into afos.env), the
    # page origin the editor may post to (review LOW-8), and the WOPI listener's port (review HIGH-1; the unit's aliasgroup1 names it)
    ap.add_argument("--office-url", default=os.environ.get("AOS_OFFICE_URL", ""))
    ap.add_argument("--office-page-origin", default=os.environ.get("AOS_OFFICE_PAGE_ORIGIN", ""))
    ap.add_argument("--wopi-port", type=int, default=int(os.environ.get("AOS_WOPI_PORT", DEFAULT_WOPI_PORT)))
    # CFG-1507 C3: the editor's own listener (the iframe's origin) and that origin as the page reaches it (the PC's forward)
    ap.add_argument("--office-port", type=int, default=int(os.environ.get("AOS_OFFICE_PORT", DEFAULT_OFFICE_PORT)))
    ap.add_argument("--office-origin", default=os.environ.get("AOS_OFFICE_ORIGIN", ""))
    # CFG-1302 S4: the public listener — OFF unless all three of cert, key and origin are given (aos/publicsrv.py)
    ap.add_argument("--tls-cert", default=os.environ.get("AOS_TLS_CERT", ""))
    ap.add_argument("--tls-key", default=os.environ.get("AOS_TLS_KEY", ""))
    ap.add_argument("--public-origin", default=os.environ.get("AOS_PUBLIC_ORIGIN", ""))   # https://<the public name>
    ap.add_argument("--public-port", type=int, default=int(os.environ.get("AOS_PUBLIC_PORT", publicsrv.DEFAULT_PORT)))
    ap.add_argument("--rp-id", default=os.environ.get("AOS_RP_ID", ""))   # default: the public host
    a = ap.parse_args(argv)
    ask_dir = os.path.join(os.environ["AFD_MSG_DIR"], ".ask") if os.environ.get("AFD_MSG_DIR") else ""   # the hooks' own override (CFG-1395)
    lines_dir = os.path.join(os.environ["AFD_MSG_DIR"], ".lines") if os.environ.get("AFD_MSG_DIR") else ""   # the sessions' outboxes (CFG-1705 S3)
    user_name = os.environ.get("AOS_USER_NAME") or (None if a.public else overlay.load().get("user_name")) or "the user"   # whose words a line is (CFG-1705)
    # the PC this host may call over the key (CFG-1302 S1): machines.json's "pc": true — read here so the platform can be
    # remote-windows on a host without a desktop of its own (the Z8); a test copy reads no machines file unless given one
    pc = machines.pc_of(machines.load_config(a.machines or (machines.DEFAULT_CONFIG if a.port == DEFAULT_PORT else ""))) or ""
    return Config(fleet_root=a.fleet_root, home=os.path.expanduser("~"), state_dir=a.state_dir, port=a.port,
                  model_url=a.model_url, brain=a.brain, coordinator=a.coordinator or os.path.basename(os.path.normpath(a.fleet_root)),
                  platform=detect_platform(remote_pc=bool(pc)),
                  host_actions=a.port == DEFAULT_PORT, local_context=a.local_context, voice_cmd=a.voice_cmd,
                  z8_key_file=a.z8_key_file, pplx_key_file=a.pplx_key_file, assistant_state=a.assistant_state, machines_file=a.machines,
                  ask_dir=ask_dir, lines_dir=lines_dir, user_name=user_name, origins=a.origins, pc=pc, voice_host=a.voice_host, here_file=a.here_file, owner=not a.public,
                  neko_url=a.neko_url, neko_creds=a.neko_creds, office_url=a.office_url, office_page_origin=a.office_page_origin, wopi_port=a.wopi_port,
                  office_port=a.office_port, office_origin=a.office_origin,
                  tls_cert=a.tls_cert, tls_key=a.tls_key, public_origin=a.public_origin, public_port=a.public_port, rp_id=a.rp_id)


def owner_startup(cfg, out=print):
    """What an installation's owner package runs once at each start, before the server is built (CFG-1327 S1): its state
    migration (owner/migrate.py), whose report lines are printed. Never fatal: a migration that refuses leaves the state as
    it was and says why; the server starts either way. Nothing without an owner package, or for the public AFOS."""
    if not cfg.owner:
        return None
    try:
        from owner import migrate
    except ImportError:
        return None
    try:
        rep = migrate.run(cfg.state_dir)
    except Exception as e:  # noqa: BLE001 — a broken migration must not keep AFOS from starting
        out(f"owner migration failed: {type(e).__name__}: {e} — the state was left as it was", flush=True)
        return None
    for line in rep.lines():
        out(line, flush=True)
    return rep


def main():
    cfg = config_from_args()
    owner_startup(cfg)
    httpd = make_server(cfg)
    if not cfg.host_actions:
        print(f"test copy: launch / open / media are refused (only :{DEFAULT_PORT} acts on the PC)", flush=True)
    where = f", the PC's parts over the key to {cfg.pc or '(no pc in machines.json)'}" if cfg.platform == "remote-windows" else ""
    print(f"aos-shell on http://127.0.0.1:{cfg.port}/  (loopback only; platform {cfg.platform}{where})", flush=True)
    wopi_srv = make_wopi(cfg, httpd)   # CFG-1507 (review HIGH-1): Collabora Online's one door — /wopi/files/ on its own loopback port
    threading.Thread(target=wopi_srv.serve_forever, daemon=True, name="wopi-listener").start()
    print(f"WOPI listener on 127.0.0.1:{cfg.wopi_port}  (/wopi/files/ only — the embedded office's one door; office {cfg.office_url or 'unconfigured'})", flush=True)
    office_srv = make_office(cfg, httpd)   # CFG-1507 C3: the editor's own origin — /office/ on its own loopback port, nothing else
    threading.Thread(target=office_srv.serve_forever, daemon=True, name="office-listener").start()
    print(f"office listener on 127.0.0.1:{cfg.office_port}  (/office/ only — the editor's own origin; the page reaches it as {httpd.RequestHandlerClass.app.office_origin()})", flush=True)
    public = make_public(cfg, httpd)   # CFG-1302 S4: None unless configured
    if public is not None:
        threading.Thread(target=public.serve_forever, daemon=True, name="public-listener").start()
        print(f"public listener on 127.0.0.1:{cfg.public_port}  (TLS + PROXY v1 + passkey; origin {httpd.RequestHandlerClass.app.public.origin})", flush=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))   # serve.sh stop: a normal exit, so the voices' worker is quit (its lease freed)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
