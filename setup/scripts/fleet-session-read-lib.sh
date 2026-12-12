#!/usr/bin/env bash
# fleet-session-read-lib.sh — fleet-session.sh's `read` verb and its reply judge, moved out of the script verbatim at its
# 400-line limit (CFG-1451, when the `interrupt` verb came). Sourced by fleet-session.sh; not run. Reads its globals
# (TARGET, WAIT, FS_MAX, FS_PID, FS_CWD) and uses its helpers (fs_resolve, fs_label, fs_conf, fs_confidential, fs_wait_idle, die).

# The reply judge: the text blocks written after the latest real user prompt (not a meta line) and after the last
# tool result — the final assistant text of that turn. Tool output, a preamble before a tool call, earlier turns
# and thinking never count. Cut at FS_MAX characters, saying how much is missing.
FS_READ_PY='import json, os, sys
cap, texts = int(os.environ.get("FS_MAX", "4000")), []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    try: d = json.loads(line)
    except Exception: continue
    t, c = d.get("type"), (d.get("message") or {}).get("content")
    if t == "user":
        if not d.get("isMeta"): texts = []
    elif t == "assistant":
        if isinstance(c, str): c = [{"type": "text", "text": c}]
        for b in c or []:
            if isinstance(b, dict) and b.get("type") == "text" and (b.get("text") or "").strip(): texts.append(b["text"].strip())
out = "\n".join(texts)
if len(out) > cap: print(out[:cap]); print("(cut after %d characters; %d more in its transcript)" % (cap, len(out) - cap))
elif out: print(out)'

# do_read — read-only: nothing is typed, so no --ordered. The confidential family (D6) → status only (E49).
do_read() {
    fs_resolve "$TARGET" || die "$FS_REASON" 2
    local label status tr text; label=$(fs_label "$FS_CWD"); fs_conf
    [[ -z "$WAIT" ]] || fs_wait_idle "$FS_PID" "$WAIT" || true
    status=$(rs_session_field "$FS_PID" status); status="${status:-unknown}"
    if fs_confidential "$FS_CWD"; then echo "$label: $status (a confidential session: its content stays there, status only)"; return 0; fi
    if [[ "$status" == busy ]]; then
        echo "$label: ${WAIT:+still }busy${WAIT:+ after $WAIT s}, no finished reply yet"; return 0
    fi
    tr=$(rs_transcript_of "$FS_PID") && text=$(FS_MAX="$FS_MAX" python3 -I -c "$FS_READ_PY" "$tr" 2>/dev/null) || text=""
    [[ "$status" != waiting ]] || echo "$label: waiting at a dialog (a question or a permission prompt is up); its last finished reply:"
    if [[ -n "$text" ]]; then echo "$text"; else echo "$label: $status, no reply yet"; fi
}
