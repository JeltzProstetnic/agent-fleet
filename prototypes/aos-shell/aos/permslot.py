"""A session's tool PERMISSION request (Claude Code's "Do you want to proceed?") HELD for AFOS by its PermissionRequest hook
(global/hooks/afd-permission.sh, CFG-1542 S4; the permission part of CFG-1523): the card's source and where its answer goes — as
data, never a key pressed in the session's window.

Files, shared with global/hooks/lib-afd-permslot.sh, under the same slot dir as the question slots (aos/askslot.py), with their
own suffix so no question reader ever takes a permission (the statusline's "?→AFOS" mark, the console answer rule, the driver's
held report all read <sid>.json):
  <sid>.perm.json    {"pid", "kind": "permission", "sid", "project", "cwd", "prompt_id", "mode", "tool_name", "tool_input",
                      "permission_suggestions", "permission_mode"} — the exact payload fields the binary sent (measured
                      2026-12-17 on 2.1.280 and 2.1.348; neither sends a reason field).
  <sid>.perm.answer  {"kind": "allow", "always": bool, "via": "afos"} | {"kind": "deny", "text": "<words>", "via": "afos"}
The card is `kind: "permission"` with `held: true` (the owner, Q-1542-1): the tool, the command or file (`what`), the description, the
reason when the binary ever sends one (none today), and the buttons Allow once / Deny (with words) — plus "Always allow …" only
when the binary itself offered permission_suggestions (`always` carries their meaning in words). Measured: Claude Code draws its
own console dialog alongside, and a console answer kills the hook — so a card whose slot went reads `changed`, never typed into.
"""
import json
import os

from aos import askslot

WHAT_KEYS = ("command", "file_path", "notebook_path", "path", "url", "pattern", "query", "prompt", "skill")
WHERE = {"session": "for this session", "localSettings": "in this project (local settings)",
         "projectSettings": "in this project (shared settings)", "userSettings": "for every project (user settings)"}


def what(tool_input):
    """The one line the card shows under the tool: the command, the file, the URL … else the input without its description."""
    t = tool_input if isinstance(tool_input, dict) else {}
    for k in WHAT_KEYS:
        if isinstance(t.get(k), str) and t[k].strip():
            return " ".join(t[k].split())
    return json.dumps({k: v for k, v in t.items() if k != "description"}, ensure_ascii=False)[:300]


def always_label(suggestions):
    """What "Always allow" would grant, in words (the same rule as lib-afd-permslot.sh); "" when the binary offered nothing."""
    parts = []
    for s in suggestions if isinstance(suggestions, list) else []:
        if not isinstance(s, dict):
            continue
        where = WHERE.get(s.get("destination"), str(s.get("destination") or ""))
        if s.get("type") == "addDirectories":
            parts.append("access to " + ", ".join(map(str, s.get("directories") or [])) + " " + where)
        elif s.get("type") in ("addRules", "replaceRules"):
            rules = ["%s(%s)" % (r.get("toolName", ""), r.get("ruleContent", "")) if isinstance(r, dict) and r.get("ruleContent")
                     else str(r.get("toolName", "") if isinstance(r, dict) else r) for r in (s.get("rules") or [])]
            parts.append("%s %s %s" % (s.get("behavior", "allow"), ", ".join(rules), where))
        elif s.get("type") == "setMode":
            parts.append("switch to %s mode %s" % (s.get("mode", "?"), where))
        else:
            parts.append(json.dumps(s, ensure_ascii=False)[:120])
    return "; ".join(p.strip() for p in parts if p.strip())


class PermSlots(askslot.AskSlots):
    SUFFIX = ".perm"

    @staticmethod
    def card_id(slot):
        return "perm-" + str(slot.get("sid", "")) + "-" + str(slot.get("prompt_id") or slot.get("at") or "")

    @staticmethod
    def card(slot, project):
        """The permission card from the slot (the owner, Q-1542-1): tool, what, description, reason (when sent), the always label."""
        t = slot.get("tool_input") if isinstance(slot.get("tool_input"), dict) else {}
        desc = t.get("description") if isinstance(t.get("description"), str) else ""
        reason = slot.get("reason") or slot.get("decision_reason") or ""
        return {"kind": "permission", "id": PermSlots.card_id(slot), "tool": slot.get("tool_name") or "?", "what": what(t),
                "description": " ".join(desc.split()), "reason": " ".join(str(reason).split()) or None,
                "always": always_label(slot.get("permission_suggestions")) or None,
                "mode": slot.get("permission_mode") or "", "label": f"{project} asks permission", "held": True}

    @staticmethod
    def check(slot, body):
        """The answer record for the card's POST {"permission": {"allow": true, "always": bool} | {"deny": true, "text": "…"}}."""
        p = body.get("permission") if isinstance(body, dict) else None
        if not isinstance(p, dict):
            raise ValueError("a permission answer needs permission: {allow} or {deny}")
        if p.get("allow") is True and not p.get("deny"):
            always = bool(p.get("always"))
            if always and not always_label(slot.get("permission_suggestions")):
                raise ValueError("Claude Code offered no 'always allow' for this request — allow it once or deny it")
            return {"kind": "allow", "always": always}
        if p.get("deny") is True and not p.get("allow"):
            return {"kind": "deny", "text": " ".join(str(p.get("text") or "").split())}
        raise ValueError("a permission answer is exactly one of allow or deny")
