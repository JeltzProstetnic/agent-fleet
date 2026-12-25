#!/usr/bin/env bash
# lib-afd-permwf.sh — the Telegram/record summary of a Workflow tool PERMISSION request (CFG-1744). A Workflow call's tool_input
# is a whole JavaScript script (`script`, or `scriptPath` to a file) or a named workflow (`name`); the generic summary in
# lib-afd-permslot.sh printed its first 300 JSON characters — "garbled partial code" on the user's phone (#3438). This lib
# holds the python (prepended to lib-afd-permslot.sh's for a Workflow payload only) that prints instead:
#   Workflow: <meta.name>  /  <meta.description>  /  Phases: A → B → C  /  agent() calls: N  /  script: inline | <scriptPath>
# meta is read as a PURE literal (`export const meta = { name: '…', description: '…', phases: [{ title: '…' }] }`): no
# spreads, calls, shorthand or ${} — anything else is "Workflow (could not read its meta)" plus the count when known. The
# count is static: `agent(` / `x.agent(` outside strings and comments. A scriptPath file is read only when it exists and is
# under 512 KB. Never the raw code. Sourced by lib-afd-permslot.sh; tested in setup/tests/test-afd-permission.sh.

[[ "${_LIB_AFD_PERMWF_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_PERMWF_LOADED="true"

# the same top-level tool_name match afd-permission.sh uses (an escaped "tool_name" inside a command never matches)
_AFD_PERMWF_RE='"tool_name"[[:space:]]*:[[:space:]]*"Workflow"'

IFS= read -r -d '' _AFD_PERMWF_PY <<'PY' || true
import json, os, re
_WF_ID = re.compile(r"[A-Za-z_$][\w$]*")
_WF_NUM = re.compile(r"-?(?:0[xXoObB][0-9a-fA-F_]+|(?:\d[\d_]*(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)")
_WF_ESC = {"n": "\n", "t": "\t", "r": "\r", "b": "\b", "f": "\f", "v": "\v", "0": "\0"}
_WF_MAX = 512 * 1024
class _WfErr(Exception):
    pass
def _wf_clean(s, n):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[:n - 1] + "…"
def _wf_code(s):
    # the script with string, template-text and comment contents blanked, same length (indexes stay valid)
    out = list(s); n = len(s); i = 0; depth = []
    def blank(a, b):
        for k in range(a, min(b, n)):
            if out[k] != "\n":
                out[k] = " "
    while i < n:
        c = s[i]
        if s.startswith("//", i):
            j = s.find("\n", i); j = n if j < 0 else j; blank(i, j); i = j
        elif s.startswith("/*", i):
            j = s.find("*/", i + 2); j = n if j < 0 else j + 2; blank(i, j); i = j
        elif c in "'\"":
            j = i + 1
            while j < n and s[j] != c and s[j] != "\n":
                j += 2 if s[j] == "\\" else 1
            blank(i + 1, j); i = j + 1
        elif c == "`" or (c == "}" and depth and depth[-1] == 0):
            if c == "}":
                depth.pop()
            j = i + 1
            while j < n and s[j] != "`" and not s.startswith("${", j):
                j += 2 if s[j] == "\\" else 1
            blank(i + 1, j)
            if j < n and s[j] == "`":
                i = j + 1
            else:
                depth.append(0); i = j + 2
        else:
            if depth and c == "{":
                depth[-1] += 1
            elif depth and c == "}":
                depth[-1] -= 1
            i += 1
    return "".join(out)
def _wf_skip(s, i):
    n = len(s)
    while i < n:
        if s[i].isspace():
            i += 1
        elif s.startswith("//", i):
            j = s.find("\n", i); i = n if j < 0 else j + 1
        elif s.startswith("/*", i):
            j = s.find("*/", i + 2)
            if j < 0:
                raise _WfErr("comment")
            i = j + 2
        else:
            break
    return i
def _wf_string(s, i):
    q = s[i]; i += 1; out = []
    while i < len(s):
        c = s[i]
        if c == "\\":
            e = s[i + 1]
            if e == "u" and s[i + 2] == "{":
                j = s.index("}", i + 2); out.append(chr(int(s[i + 3:j], 16))); i = j + 1
            elif e == "u":
                out.append(chr(int(s[i + 2:i + 6], 16))); i += 6
            elif e == "x":
                out.append(chr(int(s[i + 2:i + 4], 16))); i += 4
            elif e == "\n":
                i += 2
            else:
                out.append(_WF_ESC.get(e, e)); i += 2
        elif c == q:
            return "".join(out), i + 1
        elif q == "`" and s.startswith("${", i):
            raise _WfErr("template expression")
        elif c == "\n" and q != "`":
            raise _WfErr("newline in string")
        else:
            out.append(c); i += 1
    raise _WfErr("unterminated string")
def _wf_value(s, i):
    i = _wf_skip(s, i); c = s[i:i + 1]
    if not c:
        raise _WfErr("end")
    if c in "{[":
        close = "}" if c == "{" else "]"; val = {} if c == "{" else []; i += 1
        while True:
            i = _wf_skip(s, i)
            if s[i:i + 1] == close:
                return val, i + 1
            if c == "{":
                if s[i:i + 1] in ("'", '"'):
                    key, i = _wf_string(s, i)
                else:
                    m = _WF_ID.match(s, i) or _WF_NUM.match(s, i)
                    if not m:
                        raise _WfErr("key")
                    key = m.group(0); i = m.end()
                i = _wf_skip(s, i)
                if s[i:i + 1] != ":":
                    raise _WfErr("not a pure literal")
                v, i = _wf_value(s, i + 1); val[key] = v
            else:
                v, i = _wf_value(s, i); val.append(v)
            i = _wf_skip(s, i)
            if s[i:i + 1] == ",":
                i += 1
            elif s[i:i + 1] != close:
                raise _WfErr("separator")
    if c in "'\"`":
        return _wf_string(s, i)
    m = _WF_NUM.match(s, i)
    if m:
        return m.group(0), m.end()
    m = _WF_ID.match(s, i)
    if m and m.group(0) in ("true", "false", "null", "undefined"):
        return {"true": True, "false": False}.get(m.group(0)), m.end()
    raise _WfErr("not a literal")
def _wf_meta(src, code):
    m = re.search(r"(?<![\w$])(?:export\s+)?const\s+meta\s*=", code)
    if not m:
        return None
    v, j = _wf_value(src, m.end())
    rest = code[_wf_skip(code, j):_wf_skip(code, j) + 1]
    if rest not in ("", ";", "\n") and not rest.isspace() and not _WF_ID.match(rest):
        raise _WfErr("trailing expression")
    return v if isinstance(v, dict) else None
def wf_summary(d):
    t = d.get("tool_input") if isinstance(d.get("tool_input"), dict) else {}
    def text(k):
        v = t.get(k)
        return v if isinstance(v, str) and v.strip() else None
    script, path, name = text("script"), text("scriptPath"), text("name")
    src = None
    if script is not None:
        where, src = "inline", script
    elif path is not None:
        where = _wf_clean(path, 300)
        p = path if os.path.isabs(path) else os.path.join(str(d.get("cwd") or ""), path)
        try:
            if os.path.isfile(p) and os.path.getsize(p) < _WF_MAX:
                with open(p, encoding="utf-8", errors="replace") as f:
                    src = f.read(_WF_MAX)
        except (OSError, ValueError):
            src = None
    elif name is not None:
        return "Workflow: %s (a named workflow)" % _wf_clean(name, 120)
    else:
        return "Workflow (could not read its meta)"
    meta = agents = None
    if src is not None:
        try:
            code = _wf_code(src)
            agents = len(re.findall(r"(?<![\w$])agent\s*\(", code)) - len(re.findall(r"\bfunction\s+agent\s*\(", code))
            meta = _wf_meta(src, code)
        except Exception:
            meta = None
    lines = []
    if isinstance(meta, dict):
        mn = meta.get("name")
        lines.append("Workflow: " + (_wf_clean(mn, 120) if isinstance(mn, str) and mn.strip() else "(no name in its meta)"))
        if isinstance(meta.get("description"), str) and meta["description"].strip():
            lines.append(_wf_clean(meta["description"], 500))
        ph = meta.get("phases") if isinstance(meta.get("phases"), list) else []
        titles = [_wf_clean(p["title"], 80) for p in ph if isinstance(p, dict) and isinstance(p.get("title"), str) and p["title"].strip()]
        if titles:
            lines.append("Phases: " + " → ".join(titles[:12]) + (" (+%d more)" % (len(titles) - 12) if len(titles) > 12 else ""))
    else:
        lines.append("Workflow (could not read its meta)" if name is None else "Workflow: %s (could not read its meta)" % _wf_clean(name, 120))
    if agents is not None:
        lines.append("agent() calls: %d" % agents)
    lines.append("script: " + where)
    return "\n".join(lines)
PY
