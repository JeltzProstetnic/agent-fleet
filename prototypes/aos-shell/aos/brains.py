"""Every persona's brain, settable and switchable (UN-102, CFG-1244; the DEV 2026-12-03 ~21:4x: "every persona must be
settable or switchable to local ais or different providers").

A persona has brain options, one active, remembered in state/persona-brains.json (a missing or broken file = the defaults):
  fleet     the Coordinator session through fleet-session.sh (the Coordinator tab); in the persona's own tab (UN-117,
            Q-PERSONA-OWNCHAT "Lightweight persona chat") the fleet's Claude, headless, no tools (ClaudeBrain)
  lmstudio  LM Studio on this PC (UN-098), started and loaded by the shell itself (aos/lmstudio.py)
  z8        an OpenAI-compatible model server on the LAN (aos/endpoint.py), "not set up" until the user gives its address
  perplexity  Perplexity's API (CFG-1300): three models (Q-PPLX-MODEL), the key from ~/.config/perplexity/api-key; data limit
            Q-1300-PII: no project names, nothing beyond her system prompt and her own chat (PerplexityBrain, below)
Everyone is on the fleet by default. The designer's writer and the coder's cheap coder are listed but not built yet (UN-104,
CFG-1246). An installation's overlay (aos/overlay.py "brains") may add options (an Azure AI Foundry through
setup/scripts/azure-ai.py, CFG-861), members with options and defaults of their own, a fallback brain, and keep Perplexity
to work-only desktops (asked through Store.work). A sub-persona on a local model and the Coordinator are both on
(Q-LOCAL-ON): the Coordinator answers to its name, the local one to "local <name>" in its own tab.
"""
import importlib.util
import json
import os
import re
import subprocess
import urllib.error
import urllib.parse
import urllib.request

from aos import facets, lmstudio, outbound, overlay
from aos.seeds import load_json, save_json

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # prototypes/aos-shell
AZURE_PY = os.path.normpath(os.path.join(HERE, "..", "..", "setup", "scripts", "azure-ai.py"))
LMSTUDIO_URL = f"http://127.0.0.1:{lmstudio.PORT}"
COMING = "coming (CFG-1246)"
# CFG-1300: Perplexity's OpenAI-compatible API. Three models, switched per persona in her ▾ and remembered (Q-PPLX-MODEL:
# "the default is reasoning-pro"); the key in a file under the user's home, read per request (server Config.pplx_key_file
# overrides the path).
PPLX_MODELS = ["sonar-reasoning-pro", "sonar-pro", "sonar"]
PPLX_DEFAULT_MODEL = "sonar-reasoning-pro"
PPLX_BASE_URL = "https://api.perplexity.ai"
PPLX_KEY_FILE = (".config", "perplexity", "api-key")
PPLX_MAX_TOKENS = 4000
OPTIONS = {
    "fleet": {"kind": "fleet", "label": "Agent fleet (Claude Code)"},
    "lmstudio": {"kind": "openai", "label": "LM Studio (this PC)", "url": LMSTUDIO_URL, "model": lmstudio.MODEL},
    "z8": {"kind": "openai", "label": "Z8"},
    "cheap-coder": {"kind": "coming", "label": "cheap coder"},
    "writer": {"kind": "coming", "label": "writer"},
    # CFG-1299: MedGemma 2 on LM Studio here (its own LocalModel, lmstudio.MEDGEMMA), for a member an overlay gives it to
    "medgemma": {"kind": "openai", "label": "MedGemma (this PC)", "url": LMSTUDIO_URL, "model": lmstudio.MEDGEMMA},
    # CFG-1300: Perplexity, the one entry (a second key here would win silently)
    "perplexity": {"kind": "perplexity", "label": "Perplexity", "models": list(PPLX_MODELS), "default_model": PPLX_DEFAULT_MODEL},
}
BASE = ("fleet", "lmstudio", "z8")   # UN-102: every persona can run on any of them
_PPLX = ("perplexity",)   # CFG-1300: everyone with the base options
PERSONA_OPTIONS = {"coordinator": BASE + _PPLX, "companion": BASE + _PPLX, "legal": BASE + _PPLX,
                   "designer": BASE + _PPLX + ("writer",), "coder": BASE + _PPLX + ("cheap-coder",)}
DEFAULTS = {k: "fleet" for k in PERSONA_OPTIONS}
LOCALS = ("coordinator",)   # who answers in its own tab when its brain is its own (Q-LOCAL-ON): the Coordinator + an overlay's
URL_MAX = 200
TOOLS_NOTE = ("You have no fleet tools: you cannot run commands, read or write files, or start sessions. The shell itself "
              "carries out layout sentences such as \"people bigger\", \"hide entertainment\" or \"team on the left\" and "
              "desktop sentences such as \"only work\" or \"private only\" before they reach you; when the user wants one "
              "of those, tell them to say it that way. Answer in plain language and short.")


def brain_setup(ov=None):
    """(all options, persona → options, defaults, fallback, locals, Perplexity work-only?, Perplexity everywhere) under an
    overlay's "brains" (aos/overlay.py): extra options and extra base options for everyone, members with options and defaults
    of their own, a fallback brain per member (CFG-1299: nothing is said in her chat, the shell logs it), Perplexity kept to
    work-only desktops but for some. Without an overlay the core's."""
    b = overlay.get("brains", {}, ov)
    b = b if isinstance(b, dict) else {}
    opts = dict(OPTIONS, **{k: v for k, v in (b.get("extra_options") or {}).items() if isinstance(v, dict) and v.get("kind")})
    extra = tuple(x for x in b.get("base_extra") or () if x in opts)
    per = {}
    for k, v in PERSONA_OPTIONS.items():   # the base options first, then the extras, then her own (Perplexity, writer …)
        per[k] = tuple(dict.fromkeys(BASE + extra + v[len(BASE):]))
    for k, v in (b.get("persona_options") or {}).items():
        per[k] = tuple(x for x in v if x in opts)
    defaults = dict(DEFAULTS, **{k: v for k, v in (b.get("defaults") or {}).items() if v in per.get(k, ())})
    defaults.update({k: per[k][0] for k in per if defaults.get(k) not in per[k]})
    fallback = {k: v for k, v in (b.get("fallback") or {}).items() if v in opts}
    locals_ = tuple(dict.fromkeys(LOCALS + tuple(b.get("locals") or ())))
    return opts, per, defaults, fallback, locals_, bool(b.get("pplx_work_only")), set(b.get("pplx_everywhere") or ())


# UN-108 (the DEV: "persona can access project knowledge but suggests starting a session when work is ordered or things get
# complicated"): the persona's own chat is her mini project, never a project session. The marker line is read by the shell
# (split_suggestion) and drawn as a button; starting the session stays the user's click.
SUGGEST = "START SESSION:"
WORK_NOTE = ("This is your own chat with the user, not a project session: nothing is carried out here. When the user orders "
             "work (building, fixing, writing or changing files, running, sending or ordering something) or the matter gets "
             "complicated, do not do it and do not pretend to: say which project's session should do it and end your answer "
             f"with that project's name on a last line of its own, exactly \"{SUGGEST} <project>\". The user starts it with "
             "one click; nothing you write here is typed into it.")
LIGHT_LABEL = "Claude (chat only)"   # a persona on the fleet, in her own tab: the fleet's Claude, no tools (UN-117)


class BrainError(Exception):
    pass


def clean_url(url):
    """An OpenAI-compatible base address the user typed (http or https, a host, no credentials), or None."""
    if not isinstance(url, str) or not 0 < len(url) <= URL_MAX:
        return None
    p = urllib.parse.urlsplit(url.strip())
    if p.scheme not in ("http", "https") or not p.hostname or p.username or p.password:
        return None
    return url.strip().rstrip("/")


WORK_ONLY_WHY = "work desktop only"


class Store:
    def __init__(self, path, work=None, ov=None):
        """work: whether the active desktop is work-only (the server gives facets.work_only), asked on every look — the one
        gate for Perplexity where the overlay keeps it to work (CFG-1300) in active(), option(), menu() and set(), so no caller
        can forget it; none given (tests, an old caller) counts as not work-only. ov: the overlay (default: the one in force)."""
        self.path, self.work = path, work or (lambda: False)
        (self.all_options, self.options, self.defaults, self.fallback, self.locals,
         self.pplx_work_only, self.pplx_everywhere) = brain_setup(ov)

    def _load(self):
        d = load_json(self.path, {})
        d = d if isinstance(d, dict) else {}
        raw, urls, pplx = d.get("brains"), d.get("urls"), d.get("pplx_models")
        raw, urls = (raw if isinstance(raw, dict) else {}), (urls if isinstance(urls, dict) else {})
        pplx = pplx if isinstance(pplx, dict) else {}   # CFG-1300: each persona's Perplexity model (Q-PPLX-MODEL)
        # anything else in the file (an older key, Q-1234-WAKE) is read without complaint and not carried on
        return {"brains": {k: v for k, v in raw.items() if k in self.options and isinstance(v, str)},
                "urls": {k: clean_url(v) for k, v in urls.items() if k == "z8" and clean_url(v)},
                "pplx_models": {k: v for k, v in pplx.items() if k in self.options and v in PPLX_MODELS}}

    def _why_not(self, bid, urls, key, work):
        if self.all_options[bid]["kind"] == "coming":
            return self.all_options[bid].get("note", COMING)
        if bid == "z8" and not urls.get("z8"):
            return "not set up"
        # CFG-1300: an overlay may keep Perplexity to work-only desktops, with members it reaches everywhere
        if bid == "perplexity" and self.pplx_work_only and key not in self.pplx_everywhere and not work:
            return WORK_ONLY_WHY
        return None

    def active(self, key):
        d = self._load()
        b = d["brains"].get(key)
        return b if b in self.options.get(key, ()) and not self._why_not(b, d["urls"], key, self.work()) \
            else self.defaults.get(key, "fleet")

    def set(self, key, bid):
        if key not in self.options:
            return False, "unknown persona"
        if bid not in self.options[key]:
            return False, f"{bid} is not an option for this persona"
        d = self._load()
        why = self._why_not(bid, d["urls"], key, self.work())   # Perplexity off a work desktop (overlay): refused, not just hidden
        if why:
            return False, f"{self.all_options[bid]['label']}: {why}"
        d["brains"][key] = bid
        save_json(self.path, d)
        return True, None

    def option(self, key):
        """The active option, resolved: its id, kind, label, and for an endpoint its address and model."""
        bid, d = self.active(key), self._load()
        o = dict(self.all_options[bid], id=bid)
        if bid == "z8":
            o["url"] = d["urls"].get("z8")
        if bid == "perplexity":   # CFG-1300 (Q-PPLX-MODEL): her model, sonar-reasoning-pro unless she switched it
            o["model"] = d["pplx_models"].get(key) or PPLX_DEFAULT_MODEL
        return o

    def menu(self, key):
        d, on, wk = self._load(), self.active(key), self.work()
        out = []
        for bid in self.options.get(key, ()):
            why = self._why_not(bid, d["urls"], key, wk)
            if bid == "perplexity" and why == WORK_ONLY_WHY:
                continue   # CFG-1300: hidden off a work desktop, not greyed
            entry = dict(self.all_options[bid], id=bid, on=bid == on, disabled=bool(why), why=why,
                         url=d["urls"].get("z8") if bid == "z8" else self.all_options[bid].get("url"),
                         model=self.all_options[bid].get("model"))
            if bid == "perplexity":   # Q-PPLX-MODEL: the active model beside the three (OPTIONS "models"), for the ▾'s sub-buttons
                entry["active_model"] = d["pplx_models"].get(key) or PPLX_DEFAULT_MODEL
            out.append(entry)
        return out

    def set_pplx_model(self, key, model):
        """Q-PPLX-MODEL: a persona's Perplexity model, remembered — for one who has the option (she may be on another brain
        today); an unknown persona, one without Perplexity or an unknown model is refused and nothing is written."""
        if key not in self.options:
            return False, "unknown persona"
        if "perplexity" not in self.options[key]:
            return False, "Perplexity is not an option for this persona"
        if model not in PPLX_MODELS:
            return False, f"{model} is not a Perplexity model"
        d = self._load()
        d["pplx_models"][key] = model
        save_json(self.path, d)
        return True, None

    def set_url(self, bid, url):
        """The Z8's address (Q-1234-Z8: the item shows "not set up" with a URL field); "" forgets it."""
        if bid != "z8" or not isinstance(url, str):
            return False
        d = self._load()
        if url.strip() == "":
            d["urls"].pop("z8", None)
        elif clean_url(url):
            d["urls"]["z8"] = clean_url(url)
        else:
            return False
        save_json(self.path, d)
        return True

    def url(self, bid):
        """The address the user gave an endpoint (today only the Z8's), or None."""
        return self._load()["urls"].get(bid)


# ---- what a brain is told, and what of its answer is shown ----
def persona_section(text, name):
    """The "### <name>" section of foundation/personas.md, without its heading; "" when there is none."""
    m = re.search(rf"^###\s+{re.escape(name)}\s*$(.*?)(?=^#{{1,3}}\s|\Z)", text or "", re.M | re.S)
    return m.group(1).strip() if m else ""


def system_prompt(persona, section, projects=()):
    """Who she is, her character (her personas.md section), what she cannot do, and when she suggests a project's session
    instead (UN-108) — with the user's project names, where her brain may be told them."""
    who = f"You are {persona['name']}, {persona['role']} in the user's agentic OS (AFOS)."
    work = WORK_NOTE + (f" The user's projects: {', '.join(projects)}." if projects else "")
    character = section or persona.get("character")   # personas.md, else the persona's own (the Doctor: AFOS only, CFG-1299)
    return "\n\n".join([who, ("Your personality:\n" + character) if character else persona.get("line", ""), TOOLS_NOTE, work])


def chat_label(opt):
    """What a persona's own tab runs on: her brain, or on the fleet the lightweight Claude (UN-117)."""
    return LIGHT_LABEL if opt.get("kind") == "fleet" else opt.get("label", "")


_SUGGEST = re.compile(rf"^[\s*_`>]*{re.escape(SUGGEST)}[\s*_`]*(.+?)[\s*_`.\"']*$", re.I)


def split_suggestion(text, projects):
    """(the answer without its marker line, the project whose session she suggests or None). Only the last line counts;
    a name that is not one of the user's projects is dropped with the marker."""
    lines = (text or "").rstrip().split("\n")
    m = _SUGGEST.match(lines[-1]) if lines else None
    if not m:
        return (text or "").strip(), None
    name = m.group(1).strip("*_`\"' .").lower()
    proj = next((p for p in projects if p.lower() == name), None)
    return "\n".join(lines[:-1]).strip(), proj


def transcript_prompt(msgs, name):
    """The chat so far and the new line as the one message a headless Claude is given: alone, the line itself; with a
    history, the history named ("User:" / "<name>:"), then the new line last."""
    if len(msgs) <= 1:
        return msgs[0]["content"] if msgs else ""
    who = {"user": "User", "assistant": name}
    past = "\n\n".join(f"{who[m['role']]}: {m['content']}" for m in msgs[:-1])
    return f"The chat so far, oldest first:\n\n{past}\n\nThe user's new message:\n\n{msgs[-1]['content']}"


_THINK = re.compile(r"<(think|thinking)>.*?</\1>", re.S | re.I)
_OPEN = re.compile(r"<(think|thinking)>.*", re.S | re.I)


def clean_reply(text):
    """The answer without the model's reasoning (the DEV: text intelligence first, so Gemma reasons; it is never shown)."""
    return _OPEN.sub("", _THINK.sub("", text or "")).strip()


def chat_messages(log, budget):
    """The chat so far as alternating user / assistant messages, the newest that fit `budget` characters, starting with
    the user (notes are the shell's own lines and stay out)."""
    msgs = []
    for e in log:
        role, text = e.get("role"), (e.get("text") or "").strip()
        if role not in ("user", "assistant") or not text:
            continue
        if msgs and msgs[-1]["role"] == role:
            msgs[-1]["content"] += "\n\n" + text
        else:
            msgs.append({"role": role, "content": text})
    out, used = [], 0
    for m in reversed(msgs):
        if used + len(m["content"]) > budget:
            if not out:
                out.append({"role": m["role"], "content": m["content"][-budget:]})
            break
        out.insert(0, m)
        used += len(m["content"])
    while out and out[0]["role"] != "user":
        out.pop(0)
    return out


# ---- the Azure warning (Q-SANJAY-AZURE: "i switch manually, afos warns if azure context in private") ----
def private_desk(filt, known):
    """A desktop that shows no work project family is a private context ("private" is everything that is not work)."""
    fams = filt.get("families")
    if fams is None:
        return False
    return not set(fams) & facets.work_families(known)


def azure_warning(name, desk_private, project, project_ok):
    if desk_private:
        why = "this desktop shows private things only"
    elif not project_ok:
        why = f"{project} is not on the Azure allowlist (the work projects and the fleet repository only)"
    else:
        return None
    return (f"{name} is on your work's Azure AI and this chat is in a private context: {why}. What you write here goes to "
            f"Azure; switch {name}'s brain in ▾ if it is private.")


# ---- Azure: the fleet's own client (setup/scripts/azure-ai.py), its allowlist respected, the key never shown ----
def load_azure(path=AZURE_PY):
    spec = importlib.util.spec_from_file_location("azure_ai", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class AzureBrain:
    MAX_TOKENS = 4000

    def __init__(self, module=None, caller=None, here=HERE):
        self._mod, self.caller, self.here = module, caller, here

    @property
    def mod(self):
        if self._mod is None:
            self._mod = load_azure()
        return self._mod

    def allowed(self, path):
        """Whether a project tree is on azure-ai.py's allowlist (its own check, AZURE_AI_ALLOWLIST_FILE respected)."""
        if not path:
            return False
        try:
            self.mod.check_allowlist(path)
            return True
        except self.mod.UsageError:
            return False

    def chat(self, system, messages):
        az, key = self.mod, ""
        try:
            az.check_allowlist(self.here)   # the shell lives in cfg-agent-fleet: azure-ai.py's own gate, as for any caller
            endpoint = az.validate_endpoint(os.environ.get("AZURE_AI_ENDPOINT", az.DEFAULT_ENDPOINT))
            key = az.resolve_key()
            body = {"model": os.environ.get("AZURE_AI_MODEL", az.DEFAULT_MODEL), "max_tokens": self.MAX_TOKENS,
                    "system": system, "messages": messages}
            data = (self.caller or az.call)(endpoint, key, body)
        except (az.UsageError, az.ProviderError) as e:
            raise BrainError(az.redact(str(e), [key])) from None
        except Exception as e:  # noqa: BLE001 — a timeout or a broken answer is a message for the chat, the key never in it
            raise BrainError(az.redact(f"{type(e).__name__}: {e}", [key])[:300]) from None
        blocks = (data or {}).get("content") if isinstance(data, dict) else None
        return "".join(b.get("text", "") for b in blocks or [] if isinstance(b, dict) and b.get("type") == "text").strip()


# ---- the lightweight persona chat (UN-117, Q-PERSONA-OWNCHAT): the fleet's Claude, headless, no tools ----
# The recipe the voice assistant's brain measured (its docs/measurements-2026-11-25.md, scripts/brain.sh): the mclaude mirror's
# binary, `-p` with stream-json in and out, `--tools ""` (no tool at all), its own empty CLAUDE_CONFIG_DIR — no fleet hooks,
# CLAUDE.md or MCP servers, ~500 tokens a request instead of ~37k — the fleet's login borrowed from the mirror through
# CLAUDE_SECURESTORAGE_CONFIG_DIR, started outside HOME (inside it Claude Code walks up into the fleet's CLAUDE.md), and no
# session persistence: her history is her own file (personachat.py), handed over with every line.
CLAUDE_BIN = os.path.join(".cc-mirror", "mclaude", "npm", "node_modules", "@anthropic-ai", "claude-code", "bin", "claude.exe")
CLAUDE_LOGIN = os.path.join(".cc-mirror", "mclaude", "config")
CLAUDE_MODEL = os.environ.get("AOS_PERSONA_MODEL", "claude-opus-5-5")
CLAUDE_EFFORT = os.environ.get("AOS_PERSONA_EFFORT", "low")   # the voice assistant's Q-LVA-EFFORT: quick answers for talk
CLAUDE_CWD = "/tmp/aos-persona-chat"


def run_claude(argv, stdin, env, cwd, timeout):
    """(rc, stdout, stderr) of one headless Claude Code run; 127 when the binary is not on this machine."""
    if not os.path.isfile(argv[0]):
        return 127, "", f"{argv[0]} not found"
    os.makedirs(cwd, exist_ok=True)
    os.makedirs(env["CLAUDE_CONFIG_DIR"], exist_ok=True)
    try:
        r = subprocess.run(argv, input=stdin, capture_output=True, text=True, env=env, cwd=cwd, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise TimeoutError from None
    return r.returncode, r.stdout, r.stderr


def parse_claude(rc, out, err):
    """The answer of a stream-json run: its result event's text, or the reason there is none."""
    result = None
    for raw in (out or "").splitlines():
        try:
            d = json.loads(raw)
        except ValueError:
            continue
        if isinstance(d, dict) and d.get("type") == "result":
            result = d
    if result is None:
        if rc == 127:
            raise BrainError("Claude Code is not installed here (the mclaude mirror's binary)")
        last = (err or "").strip().splitlines()[-1:]
        raise BrainError(f"Claude Code ended ({rc}) with no answer" + (f": {last[0][:200]}" if last else ""))
    if result.get("is_error"):
        raise BrainError(str(result.get("result") or result.get("subtype") or "an error")[:300])
    return str(result.get("result") or "").strip()


class ClaudeBrain:
    """A persona's own chat on the fleet: one headless Claude Code run per line, the chat so far in its one message (text,
    or text and pictures as image blocks). enabled=False (tests, a test copy) never runs it."""
    TIMEOUT = 300

    def __init__(self, config_dir, home, runner=None, enabled=True):
        self.config_dir, self.home, self.runner, self.enabled = config_dir, home, runner or run_claude, enabled

    def argv(self, system):
        return [os.environ.get("AOS_CLAUDE_BIN") or os.path.join(self.home, CLAUDE_BIN), "-p",
                "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--model", CLAUDE_MODEL, "--effort", CLAUDE_EFFORT, "--system-prompt", system,
                "--tools", "", "--strict-mcp-config", "--no-session-persistence"]

    def env(self):
        """Only what it needs (the voice assistant's `env -i`): no fleet variable, no API key, the mirror's login."""
        return {"HOME": self.home, "PATH": f"{self.home}/.local/bin:/usr/local/bin:/usr/bin:/bin",
                "LANG": os.environ.get("LANG") or "C.UTF-8", "USER": os.environ.get("USER", ""),
                "CLAUDE_CONFIG_DIR": self.config_dir, "CLAUDE_SECURESTORAGE_CONFIG_DIR": os.path.join(self.home, CLAUDE_LOGIN),
                "DISABLE_AUTOUPDATER": "1"}

    def chat(self, system, content):
        if not self.enabled:
            raise BrainError("this copy of the shell runs no Claude (a test copy); the live :8431 does")
        line = json.dumps({"type": "user", "message": {"role": "user", "content": content}})
        try:
            rc, out, err = self.runner(self.argv(system), line + "\n", self.env(), CLAUDE_CWD, self.TIMEOUT)
        except TimeoutError:
            raise BrainError(f"Claude did not answer within {self.TIMEOUT // 60} minutes") from None
        return parse_claude(rc, out, err)


# ---- Perplexity (CFG-1300, the DEV: "I also want a perplexity option for all personas in the <work> desktop via the
# perplexity api"; public: on every desktop, an installation's overlay may limit it to work desktops): POST
# https://api.perplexity.ai/chat/completions (OpenAI-compatible), the key read from its file at request time and never kept,
# logged or sent to the page; the [1] [2] markers stay in the answer, the sources go under it as numbered links
# (Q-PPLX-SOURCES). Data limit (Q-1300-PII, the employer's data policy): no personal, special-category or health data of anyone
# but the user — the request gets NO project names (server.prompt_projects returns [] for it) and nothing beyond her system prompt and her
# own chat, with the files attached there (pictures as OpenAI image_url data URIs). ----
def pplx_key_path(home):
    """~/.config/perplexity/api-key — the default key file; the server's Config.pplx_key_file (--pplx-key-file,
    AOS_PPLX_KEY_FILE) names another."""
    return os.path.join(home, *PPLX_KEY_FILE)


def _read_key(path):
    """The key file's first non-empty line, or None (no path, no file, unreadable, empty)."""
    if not path:
        return None
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.strip():
                    return line.strip()
    except (OSError, UnicodeDecodeError):
        return None
    return None


def source_url(url):
    """A source's address as the page may link it: a str http(s) URL with a host — else None (a javascript: or data: URL would
    be a clickable link, a number a TypeError)."""
    if not isinstance(url, str) or not url:
        return None
    p = urllib.parse.urlsplit(url)
    return url if p.scheme in ("http", "https") and p.hostname else None


def parse_pplx_sources(data):
    """Q-PPLX-SOURCES (the DEV: "Numbered links under the answer"): [{n, title, site, url}] from the response's search_results
    (title, url) when present, else its citations (urls; the hostname as title). n is the source's position — the [n] marker
    in the text — so one dropped for want of a usable URL leaves the others' numbers alone."""
    if not isinstance(data, dict):
        return []
    sr, cit = data.get("search_results"), data.get("citations")
    if isinstance(sr, list) and sr:
        rows = [(r.get("title"), r.get("url")) if isinstance(r, dict) else (None, None) for r in sr]
    else:
        rows = [(None, u) for u in cit] if isinstance(cit, list) else []
    out = []
    for i, (title, url) in enumerate(rows, 1):
        url = source_url(url)
        if not url:
            continue
        host = urllib.parse.urlsplit(url).hostname or ""
        out.append({"n": i, "title": title if isinstance(title, str) and title else host, "url": url, "site": host})
    return out


def openai_image_parts(blocks):
    """Anthropic image blocks (attachments.for_brain) as OpenAI image_url parts carrying a data URI — what Perplexity's
    OpenAI-compatible API takes for a picture (CFG-1265: the newest line's pictures go along)."""
    return [{"type": "image_url", "image_url": {"url": f"data:{b['source']['media_type']};base64,{b['source']['data']}"}}
            for b in blocks if isinstance(b, dict) and b.get("type") == "image" and isinstance(b.get("source"), dict)]


class PerplexityBrain:
    """A persona's Perplexity brain (CFG-1300): one POST per line, the key read from its file at request time, never kept or
    shown. The base URL is injectable (tests point it at a local fake)."""
    TIMEOUT = 120

    def __init__(self, base_url=PPLX_BASE_URL, key_file=""):
        self.base_url, self.key_file = base_url.rstrip("/"), key_file

    def chat(self, system, messages, model=PPLX_DEFAULT_MODEL):
        """(text, sources): the answer without the model's thinking (sonar-reasoning-pro reasons in <think>, clean_reply), its
        [n] markers kept, and the numbered sources. Raises BrainError with a plain note on any failure — the key never in it."""
        key = _read_key(self.key_file)
        if not key:   # the DEV's wording, no path in it (the path is the shell's configuration, not the chat's business)
            raise BrainError("Perplexity is not set up (no API key on this machine)")
        body = json.dumps({"model": model, "max_tokens": PPLX_MAX_TOKENS,
                           "messages": [{"role": "system", "content": system}] + list(messages)}).encode()
        req = urllib.request.Request(f"{self.base_url}/chat/completions", data=body,   # CFG-1343: AFOS's UA, else Cloudflare 403s
                                     headers=outbound.headers({"Content-Type": "application/json", "Authorization": f"Bearer {key}"}))
        try:
            with urllib.request.urlopen(req, timeout=self.TIMEOUT) as r:
                data = json.loads(r.read())
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                raise BrainError("Perplexity refused the key") from None
            raise BrainError(f"HTTP {e.code}") from None
        except Exception as e:  # noqa: BLE001 — a timeout or a network error is a message for the chat, the key never in it
            raise BrainError(f"{type(e).__name__}: {e}".replace(key, "<key>")[:300]) from None
        choices = data.get("choices") if isinstance(data, dict) else None
        first = choices[0] if isinstance(choices, list) and choices and isinstance(choices[0], dict) else {}
        text = (first.get("message") or {}).get("content") if isinstance(first.get("message"), dict) else ""
        return clean_reply(text if isinstance(text, str) else ""), parse_pplx_sources(data)
