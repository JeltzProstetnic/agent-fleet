#!/usr/bin/env python3
"""mcp-render.py — render setup/config/mcp.json.template from the vault + this machine, or check a deployed MCP config (CFG-1518).

Why: on 2026-12-13 both MCP config copies held a test fixture's single dummy server and
`vault-manage.sh deploy` "succeeded" (it only writes tokens INTO servers already present); the
hand-made restore then left `__GOOGLE_EMAIL__` in the google-workspace server. The repo had no
renderer for the template's `__X__` placeholders. Now:

  mcp-render.py render --out FILE [--merge FILE] [--strict] [--vault FILE] [--template FILE]
                       [--repo DIR] [--machine NAME]
      Fill every placeholder of every template server. A server with a placeholder that has no
      value is LEFT OUT and reported (`WARNING: <server> LEFT OUT — no value for __X__ (…)`);
      never a half-filled server. --merge FILE keeps the servers of FILE that the template does
      not know (github-work, ris, …) verbatim. --strict: exit 4 and write nothing when a
      required server was left out. Zero renderable servers: exit 1, nothing written. The file
      is written mode 600 (it holds tokens).
  mcp-render.py check [--file FILE]... [--template FILE] [--repo DIR] [--machine NAME]
      One line per file: `OK: <file> — …` or `FAIL: MCP_<TAG> <file> — …` with measured values.
      Tags: MISSING_FILE, INVALID (not JSON / no mcpServers object), EMPTY (0 servers), MISSING
      (an expected server absent), PLACEHOLDER (a `__X__` left in a server); WARN:
      MCP_EXCLUDED_PRESENT (a server this machine excludes is still there). Extra servers are
      listed, never faulted (a project's own server, for one, lives in that project's config).
      Without --file: $CC_MIRROR_DIR/config/.mcp.json (default ~/.cc-mirror/mclaude) and
      ~/.mcp.json, each when present; neither → MISSING_FILE for the canonical path. Exit 1 on
      any FAIL.
  mcp-render.py placeholders [--template FILE]     every __X__ of the template with its source
  mcp-render.py expected [--repo DIR] [--machine NAME]   required / optional / excluded servers

Per-machine policy (setup/config/mcp-servers.conf = fleet default, plus
setup/config/machines/<machine>/mcp-servers.conf, additive; `#` comments):
  exclude <server>…      never rendered, never expected (e.g. WSL: memory — owner decision)
  optional <server>…     rendered when its values exist; its absence is never a FAIL
  set <PLACEHOLDER> <value>   a non-secret value for a placeholder (a machine path, a tool);
                              beats the vault; `__X__` and `X` both name the placeholder
Machine: --machine, else $FLEET_MACHINE, else $SCHED_MACHINE (the settings overlay sets it),
else the repo's sync-lib detect_machine_dir; unknown = fleet conf only.
Vault: --vault FILE or $MCP_VAULT_PLAIN (the decrypted vault.json). Values are read, never
printed: output carries server names, placeholder names, vault KEY names and file paths only.
Repo: --repo, else $CONFIG_REPO, else two directories above this file.
"""
import argparse
import json
import os
import re
import shutil
import stat
import subprocess
import sys

PLACEHOLDER_RE = re.compile(r"__([A-Z][A-Z0-9_]*)__")
PASTE_PREFIX = "PASTE"
TOOL, VAULT, PATHKIND, ALIAS = "tool", "vault", "path", "alias"
# Every placeholder the template may carry → where its value comes from.
SOURCES = {
    "NPX_CMD": (TOOL, "npx"),
    "UVX_CMD": (TOOL, "uvx"),
    "SERENA_CMD": (ALIAS, "UVX_CMD"),       # serena runs as `uvx --from git+… serena start-mcp-server`
    "JIRA_CMD": (ALIAS, "UVX_CMD"),         # mcp-atlassian runs as `uvx mcp-atlassian`
    "PATH": (PATHKIND, ""),
    "GITHUB_TOKEN": (VAULT, "github_personal.token"),
    "GOOGLE_CLIENT_ID": (VAULT, "google_workspace.client_id"),
    "GOOGLE_CLIENT_SECRET": (VAULT, "google_workspace.client_secret"),  # vault key name — pragma: allowlist secret
    "GOOGLE_EMAIL": (VAULT, "google_workspace.gmail_email"),   # the Gmail account the OAuth token is for (CFG-1554), never .email
    "TWITTER_API_KEY": (VAULT, "twitter.api_key"),
    "TWITTER_API_SECRET": (VAULT, "twitter.api_secret"),  # vault key name — pragma: allowlist secret
    "TWITTER_ACCESS_TOKEN": (VAULT, "twitter.access_token"),
    "TWITTER_ACCESS_SECRET": (VAULT, "twitter.access_secret"),  # vault key name — pragma: allowlist secret
    "JIRA_URL": (VAULT, "jira.url"),
    "JIRA_USERNAME": (VAULT, "jira.username"),
    "JIRA_API_TOKEN": (VAULT, "jira.api_token"),
    "POSTGRES_URL": (VAULT, "postgres.url"),
    "LINKEDIN_SERVER_PATH": (VAULT, "linkedin.server_path"),
    "LINKEDIN_CLIENT_ID": (VAULT, "linkedin.client_id"),
    "LINKEDIN_CLIENT_SECRET": (VAULT, "linkedin.client_secret"),  # vault key name — pragma: allowlist secret
    "LINKEDIN_ACCESS_TOKEN": (VAULT, "linkedin.access_token"),
}
SYSTEM_PATH = ["/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin"]


def die(msg, rc=1):
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(rc)


# ── repo, machine, conf ──────────────────────────────────────────────────────────────────────────

def resolve_repo(arg):
    cands = [arg, os.environ.get("CONFIG_REPO"),
             os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))]
    for c in cands:
        if c and os.path.isfile(os.path.join(c, "setup", "config", "mcp.json.template")):
            return os.path.abspath(c)
    return cands[-1]


def resolve_machine(arg, repo):
    for v in (arg, os.environ.get("FLEET_MACHINE"), os.environ.get("SCHED_MACHINE")):
        if v:
            return v.strip()
    common = os.path.join(repo, "sync-lib", "common.sh")
    if not os.path.isfile(common):
        return ""
    script = ('set +eu; SCRIPT_DIR="$1"; GLOBAL_DIR="$1/global"; '
              'source "$1/sync-lib/common.sh" >/dev/null 2>&1 || exit 0; detect_machine_dir 2>/dev/null')
    try:
        out = subprocess.run(["bash", "-c", script, "_", repo], capture_output=True, text=True, timeout=5)
        lines = [ln.strip() for ln in out.stdout.splitlines() if ln.strip()]
        return lines[-1] if lines else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def read_conf(path, conf):
    """Add one conf file's directives to conf (dict: exclude, optional, set, files)."""
    if not os.path.isfile(path):
        return
    conf["files"].append(path)
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = re.sub(r"(^|\s)#.*$", "", raw).strip()
            if not line:
                continue
            parts = line.split()
            verb, args = parts[0].lower(), parts[1:]
            if verb in ("exclude", "optional") and args:
                conf[verb].update(args)
            elif verb == "set" and len(args) >= 2:
                conf["set"][args[0].strip("_")] = " ".join(args[1:])
            else:
                print("WARNING: %s: ignored line %r" % (path, raw.rstrip()), file=sys.stderr)


def load_conf(repo, machine):
    conf = {"exclude": set(), "optional": set(), "set": {}, "files": []}
    read_conf(os.path.join(repo, "setup", "config", "mcp-servers.conf"), conf)
    if machine:
        read_conf(os.path.join(repo, "setup", "config", "machines", machine, "mcp-servers.conf"), conf)
    return conf


def load_template(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        servers = data["mcpServers"]
        if not isinstance(servers, dict):
            raise TypeError
        return servers
    except (OSError, ValueError, KeyError, TypeError) as e:
        die("template %s unreadable or not {\"mcpServers\": {…}} (%s)" % (path, e.__class__.__name__))


def load_vault(arg):
    path = arg or os.environ.get("MCP_VAULT_PLAIN")
    if not path:
        print("[NOTE] no vault given (--vault FILE or MCP_VAULT_PLAIN): credential servers will be left out")
        return {}
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError) as e:
        die("vault %s unreadable (%s)" % (path, e.__class__.__name__))
    return data if isinstance(data, dict) else {}


# ── value resolution ─────────────────────────────────────────────────────────────────────────────

class Resolver:
    def __init__(self, vault, conf, which=shutil.which, home=None):
        self.vault, self.conf, self.which = vault, conf, which
        self.home = home or os.path.expanduser("~")
        self.notes = []

    def describe(self, name):
        if name in self.conf["set"]:
            return "conf `set %s`" % name
        kind, src = SOURCES.get(name, (None, None))
        if kind == VAULT:
            return "vault key %s" % src
        if kind == TOOL:
            return "tool %s on PATH, or conf `set %s <path>`" % (src, name)
        if kind == ALIAS:
            return "alias of __%s__ (%s)" % (src, self.describe(src))
        if kind == PATHKIND:
            return "the machine PATH"
        return "unmapped — add `set %s <value>` to the machine conf or map it in mcp-render.py" % name

    def vault_value(self, dotted):
        node = self.vault
        for part in dotted.split("."):
            node = node.get(part) if isinstance(node, dict) else None
        if isinstance(node, str) and node and not node.startswith(PASTE_PREFIX):
            return node
        return None

    def tool_value(self, tool, name):
        found = self.which(tool)
        if found:
            return found
        note = "[NOTE] %s not on PATH — wrote bare %r for __%s__ (install it, or `set %s <path>` in the machine conf)" % (tool, tool, name, name)
        if note not in self.notes:
            self.notes.append(note)
        return tool

    def path_value(self):
        parts = [os.path.join(self.home, ".local", "bin"), os.path.join(self.home, ".npm-global", "bin")] + SYSTEM_PATH
        for tool in ("node", "npx", "uvx"):
            found = self.which(tool)
            d = os.path.dirname(found) if found else ""
            if d and d not in parts:
                parts.insert(0, d)
        return ":".join(parts)

    def resolve(self, name):
        if name in self.conf["set"]:
            return self.conf["set"][name]
        kind, src = SOURCES.get(name, (None, None))
        if kind == VAULT:
            return self.vault_value(src)
        if kind == TOOL:
            return self.tool_value(src, name)
        if kind == ALIAS:
            return self.resolve(src)
        if kind == PATHKIND:
            return self.path_value()
        return None


def fill(node, resolver, missing):
    """Deep-copy node with every __X__ replaced; names without a value go to `missing` (ordered)."""
    if isinstance(node, dict):
        return {k: fill(v, resolver, missing) for k, v in node.items()}
    if isinstance(node, list):
        return [fill(v, resolver, missing) for v in node]
    if not isinstance(node, str):
        return node

    def sub(m):
        val = resolver.resolve(m.group(1))
        if val is None:
            if m.group(1) not in missing:
                missing.append(m.group(1))
            return m.group(0)
        return val
    return PLACEHOLDER_RE.sub(sub, node)


def placeholders_in(node, where, out):
    """Collect (where, __X__) for every placeholder left in node."""
    if isinstance(node, dict):
        for k, v in node.items():
            placeholders_in(v, where + "." + str(k), out)
    elif isinstance(node, list):
        for i, v in enumerate(node):
            placeholders_in(v, where + "[%d]" % i, out)
    elif isinstance(node, str):
        for m in PLACEHOLDER_RE.finditer(node):
            out.append((where, m.group(0)))


# ── verbs ────────────────────────────────────────────────────────────────────────────────────────

def cmd_placeholders(args):
    servers = load_template(args.template)
    names = sorted({m.group(1) for m in PLACEHOLDER_RE.finditer(json.dumps(servers))})
    resolver = Resolver({}, {"set": {}, "exclude": set(), "optional": set(), "files": []})
    for n in names:
        print("__%s__  %s" % (n, resolver.describe(n)))
    print("%d placeholder(s) in %s" % (len(names), args.template))
    return 0


def expected_sets(template_servers, conf):
    names = list(template_servers)
    excluded = sorted(n for n in names if n in conf["exclude"])
    optional = sorted(n for n in names if n in conf["optional"] and n not in conf["exclude"])
    required = sorted(n for n in names if n not in conf["exclude"] and n not in conf["optional"])
    return required, optional, excluded


def cmd_expected(args):
    servers = load_template(args.template)
    conf = load_conf(args.repo, args.machine)
    required, optional, excluded = expected_sets(servers, conf)
    print("machine: %s" % (args.machine or "unknown"))
    print("conf: %s" % (", ".join(conf["files"]) or "none"))
    print("required (%d): %s" % (len(required), " ".join(required)))
    print("optional (%d): %s" % (len(optional), " ".join(optional)))
    print("excluded (%d): %s" % (len(excluded), " ".join(excluded)))
    return 0


def render_servers(template_servers, conf, resolver, machine):
    """→ (rendered dict in template order, dropped_required list). Prints one line per server."""
    rendered, dropped = {}, []
    for name, spec in template_servers.items():
        if name in conf["exclude"]:
            print("[SKIP] %s — excluded on %s" % (name, machine or "this fleet"))
            continue
        missing = []
        out = fill(spec, resolver, missing)
        if not missing:
            rendered[name] = out
            print("[OK] %s" % name)
            continue
        why = "; ".join("no value for __%s__ (%s)" % (m, resolver.describe(m)) for m in missing)
        if name in conf["optional"]:
            print("[SKIP] %s — optional, %s" % (name, why))
        else:
            dropped.append(name)
            print("WARNING: %s LEFT OUT — %s. Add the value, or `exclude %s` / `optional %s` in "
                  "setup/config/machines/%s/mcp-servers.conf" % (name, why, name, name, machine or "<machine>"))
    return rendered, dropped


def merge_extras(rendered, merge_path, template_servers, conf):
    if not merge_path:
        return
    try:
        with open(merge_path, encoding="utf-8") as fh:
            old = json.load(fh).get("mcpServers") or {}
    except (OSError, ValueError, AttributeError):
        print("[NOTE] --merge %s is not a readable MCP config — nothing kept from it" % merge_path)
        return
    if not any(n in template_servers for n in old):
        # the 2026-12-13 fixture file: a config sharing no server with the template is not a predecessor of ours
        print("[NOTE] --merge %s shares no server with the template — nothing kept from it (its servers: %s)"
              % (merge_path, ", ".join(sorted(old)) or "none"))
        return
    for name, spec in old.items():
        if name in template_servers or name in conf["exclude"]:
            continue
        rendered[name] = spec
        print("[KEEP] %s — not in the template, kept from %s" % (name, merge_path))


def write_config(path, servers):
    parent = os.path.dirname(os.path.abspath(path)) or "."
    if not os.path.isdir(parent):
        die("cannot write %s: directory %s does not exist" % (path, parent))
    tmp = os.path.join(parent, ".%s.tmp-%d" % (os.path.basename(path), os.getpid()))
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, stat.S_IRUSR | stat.S_IWUSR)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump({"mcpServers": servers}, fh, indent=2)
            fh.write("\n")
        os.chmod(tmp, stat.S_IRUSR | stat.S_IWUSR)
        os.replace(tmp, path)
    except OSError as e:
        if os.path.exists(tmp):
            os.unlink(tmp)
        die("cannot write %s (%s)" % (path, e.__class__.__name__))


def cmd_render(args):
    template_servers = load_template(args.template)
    conf = load_conf(args.repo, args.machine)
    resolver = Resolver(load_vault(args.vault), conf)
    print("machine: %s; conf: %s" % (args.machine or "unknown", ", ".join(conf["files"]) or "none"))
    rendered, dropped = render_servers(template_servers, conf, resolver, args.machine)
    for note in resolver.notes:
        print(note)
    merge_extras(rendered, args.merge, template_servers, conf)
    if not rendered:
        die("0 server(s) renderable from %s — nothing written to %s" % (args.template, args.out))
    if dropped and args.strict:
        die("--strict: %d required server(s) left out (%s) — nothing written" % (len(dropped), ", ".join(dropped)), 4)
    write_config(args.out, rendered)
    tail = []
    if dropped:
        tail.append("left out: " + ", ".join(dropped))
    excluded = [n for n in template_servers if n in conf["exclude"]]
    if excluded:
        tail.append("excluded: " + ", ".join(excluded))
    print("Rendered %d server(s) → %s%s" % (len(rendered), args.out, (" (" + "; ".join(tail) + ")") if tail else ""))
    return 0


def check_file(path, required, conf, machine):
    """Print the verdict lines for one file; → True when it passes."""
    if not os.path.isfile(path):
        print("FAIL: MCP_MISSING_FILE %s — no MCP config here" % path)
        return False
    try:
        with open(path, encoding="utf-8") as fh:
            servers = json.load(fh)["mcpServers"]
        if not isinstance(servers, dict):
            raise TypeError
    except (OSError, ValueError, KeyError, TypeError):
        print("FAIL: MCP_INVALID %s — not JSON, or no mcpServers object" % path)
        return False
    present = sorted(servers)
    if not present:
        print("FAIL: MCP_EMPTY %s — 0 servers (expected %d for %s: %s)" % (path, len(required), machine or "this fleet", ", ".join(required)))
        return False
    ok = True
    missing = [n for n in required if n not in servers]
    if missing:
        print("FAIL: MCP_MISSING %s — lacks %d of %d expected server(s) for %s: %s (present: %s)"
              % (path, len(missing), len(required), machine or "this fleet", ", ".join(missing), ", ".join(present)))
        ok = False
    left = []
    for name, spec in servers.items():
        placeholders_in(spec, name, left)
    if left:
        print("FAIL: MCP_PLACEHOLDER %s — %d unfilled: %s" % (path, len(left), ", ".join("%s=%s" % (w, p) for w, p in left)))
        ok = False
    excluded_present = sorted(n for n in present if n in conf["exclude"])
    if excluded_present:
        print("WARN: MCP_EXCLUDED_PRESENT %s — %s excluded on %s but present (a `deploy --rebuild-mcp` removes it)"
              % (path, ", ".join(excluded_present), machine or "this fleet"))
    if ok:
        extras = sorted(n for n in present if n not in required and n not in conf["optional"] and n not in conf["exclude"])
        print("OK: %s — %d server(s), all %d expected for %s present%s"
              % (path, len(present), len(required), machine or "this fleet", (" (extras: %s)" % ", ".join(extras)) if extras else ""))
    return ok


def default_files():
    mirror = os.environ.get("CC_MIRROR_DIR") or os.path.join(os.path.expanduser("~"), ".cc-mirror", "mclaude")
    canonical = os.path.join(mirror, "config", ".mcp.json")
    home_copy = os.path.join(os.path.expanduser("~"), ".mcp.json")
    files = [p for p in (canonical, home_copy) if os.path.isfile(p)]
    return files or [canonical]


def cmd_check(args):
    template_servers = load_template(args.template)
    conf = load_conf(args.repo, args.machine)
    required, _optional, _excluded = expected_sets(template_servers, conf)
    results = [check_file(p, required, conf, args.machine) for p in (args.file or default_files())]
    return 0 if all(results) else 1


def main(argv):
    p = argparse.ArgumentParser(prog="mcp-render.py", description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="verb")
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--template")
    common.add_argument("--repo")
    common.add_argument("--machine")
    r = sub.add_parser("render", parents=[common])
    r.add_argument("--out", required=True)
    r.add_argument("--merge")
    r.add_argument("--vault")
    r.add_argument("--strict", action="store_true")
    c = sub.add_parser("check", parents=[common])
    c.add_argument("--file", action="append")
    sub.add_parser("placeholders", parents=[common])
    sub.add_parser("expected", parents=[common])
    args = p.parse_args(argv)
    if not args.verb:
        p.print_usage(sys.stderr)
        return 2
    args.repo = resolve_repo(args.repo)
    args.template = args.template or os.path.join(args.repo, "setup", "config", "mcp.json.template")
    if args.verb != "placeholders":
        args.machine = resolve_machine(args.machine, args.repo)
    return {"render": cmd_render, "check": cmd_check, "placeholders": cmd_placeholders, "expected": cmd_expected}[args.verb](args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
