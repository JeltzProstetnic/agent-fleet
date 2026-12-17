#!/usr/bin/env bash
# remote-session-perm-lib.sh — the driver and a tool PERMISSION request held for AFOS (CFG-1542 S4; the permission part of
# CFG-1523). Sourced by remote-session-held-lib.sh (so after remote-session-dialog-lib.sh); not run.
#
# afd-permission.sh (global/hooks) holds a session's "Do you want to proceed?" as $AFD_MSG_DIR/.ask/<sid>.perm.json while AFOS
# runs; the AFOS card answers it as data (<sid>.perm.answer). Claude Code draws its own console dialog alongside (measured
# 2026-12-17 on 2.1.280 and 2.1.348), so a key typed from here would race the card: `answer-dialog` refuses while the slot is
# live (rs_perm_refuse, exit 3), `answer-dialog permission` is a usage error naming the routes (rs_perm_label_error), and `dialog`
# reports the slot instead of the screen (rs_perm_report). Tests: setup/tests/test-remote-session-held-lib.sh (9, 10).

RS_PERM_SLOT=""   # rs_perm_slot: the slot file

# rs_perm_slot <pid> — 0 while <pid>'s hook holds its permission request (a live holder pid); RS_PERM_SLOT = the slot path.
# A dead hook's slot and answer are removed. Pure bash.
rs_perm_slot() {
    local sid s line pid
    RS_PERM_SLOT=""
    sid=$(rs_session_field "$1" sessionId "$(rs_cc_dir_of "$1")" 2>/dev/null); [[ -n "$sid" ]] || return 1
    s="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask/$sid.perm.json"
    [[ -f "$s" ]] || return 1
    { read -r line < "$s" || [[ -n "$line" ]]; } 2>/dev/null || return 1
    [[ "$line" =~ \"pid\":[[:space:]]*([0-9]+) ]] && pid="${BASH_REMATCH[1]}" || return 1
    if kill -0 "$pid" 2>/dev/null; then RS_PERM_SLOT="$s"; return 0; fi
    rm -f "$s" "${s%.json}.answer"
    return 1
}

# rs_perm_refuse <pid> <action> — before any key: `answer-dialog` on a pid whose permission request is held for AFOS dies (exit
# 3, nothing typed) naming the slot and the route; every other action, or no hold, passes (0).
rs_perm_refuse() {
    [[ "${2:-}" == answer-dialog ]] && rs_perm_slot "$1" \
        && die "pid $1's tool permission prompt is held for AFOS by its hook (slot $RS_PERM_SLOT): answer it from the AFOS card (Allow once / Deny) — answer-dialog types nothing into it (CFG-1542 S4)" 3
    return 0
}

# rs_perm_label_error <label> <labels> — the usage error for an answer-dialog label that is not one of <labels>: the permission
# prompt's names its routes, any other label the list.
rs_perm_label_error() {
    if [[ "$1" == permission ]]; then
        echo "answer-dialog never answers a tool permission prompt: while its hook holds it for AFOS the AFOS card answers it (CFG-1542 S4), else the session's own console does"
    else
        echo "answer-dialog answers $2 — not '$1'"
    fi
}

# rs_perm_report <pid> — `dialog` on a held permission request: what it asks, and that the AFOS card answers it. 0 printed; 1 no hold.
rs_perm_report() {
    rs_perm_slot "$1" || return 1
    RS_PERM_PID="$1" python3 -I - "$RS_PERM_SLOT" <<'PY'
import json, os, sys
slot = json.load(open(sys.argv[1])); pid = os.environ["RS_PERM_PID"]
t = slot.get("tool_input") if isinstance(slot.get("tool_input"), dict) else {}
norm = lambda x: " ".join(str(x or "").split())
what = next((norm(t[k]) for k in ("command", "file_path", "notebook_path", "path", "url", "pattern", "query", "prompt", "skill") if isinstance(t.get(k), str) and t[k].strip()), json.dumps({k: v for k, v in t.items() if k != "description"})[:300])
print("pid %s shows a tool permission prompt (\"Do you want to proceed?\") held for AFOS by its hook (afd-permission.sh, CFG-1542 S4) — answered from the AFOS card (Allow once / Deny with words%s), never typed from here:" % (pid, " / Always allow" if slot.get("permission_suggestions") else ""))
print("  tool: %s" % norm(slot.get("tool_name") or "?"))
print("  what: %s" % what)
if t.get("description"):
    print("  description: %s" % norm(t.get("description")))
print("  mode: %s" % norm(slot.get("permission_mode") or "?"))
print("answer-dialog does not answer it: answer it in AFOS, or at the session's own console (its dialog is drawn there too)")
PY
}

# rs_perm_dry <pid> — the dry-run line while the permission request is held
rs_perm_dry() {
    rs_perm_slot "$1" && echo "  (pid $1's tool permission prompt is held for AFOS by its hook: the AFOS card answers it, no key — answer-dialog refuses)"
    return 0
}
