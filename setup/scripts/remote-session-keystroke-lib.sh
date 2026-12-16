#!/usr/bin/env bash
# remote-session-keystroke-lib.sh — the keystroke answer path DEMOTED to a labelled, logged last resort (CFG-1542 S6).
# Sourced by remote-session.sh after the dialog, round and held libs; not run.
#
# The owner's decisions (2026-12-16): Q-1542-9 "label now, delete later" — `answer`, `answer-all`, `decline` and `answer-dialog`
# may press keys in another session's console only as a LAST RESORT the caller names (`--last-resort "<why>"`), every use is
# logged as `KEYSTROKE_ANSWER <pid>@<project> <verb> <dialog> <why> | <outcome>` where remote-session logs (RS_GATE_LOG) and,
# while AFK is on, reported in one Telegram line; the verbs are deleted after a week with zero uses (`keystroke-report`).
# Q-1542-6 — the usage-limit menu MAY be answered by typing without the flag, still logged and warned each time. Q-1542-11 —
# /exit, /clear, `send` and the startup line are OUTSIDE "answering": untouched by this lib. The route that is not a last
# resort: a question the session's hook holds for AFOS is answered from the AFOS card, or by these verbs WITHOUT the flag (the
# driver's held path writes the slot, no key — remote-session-held-lib.sh; it runs before this gate, so a held question is
# never typed into whatever the caller passes); a folder-trust / MCP / imports dialog is prevented by the fleet's seeding.
# `chat-about` presses no key at all any more (remote-session-dialog-lib.sh rs_chat_ask). The typing gate (CFG-1028) still
# comes first: this lib adds a second condition, it never replaces the first.
#
# Overridable for tests: RS_GATE_LOG (the log, default ~/.claude/logs/remote-session.log — the gate lib's), RS_AFK_FILE
# (default ~/.afd-afk, the fleet's AFK flag), RS_NOTIFY_CMD (default `afd notify all`; run as
# `$RS_NOTIFY_CMD "<line>" --channel telegram`, the path afd-ask.sh uses for a question under AFK).

RS_KEYSTROKE_VERBS="answer answer-all decline answer-dialog"   # the verbs that may still press keys (chat-about: none)
RS_LAST_RESORT=""        # parse_args: --last-resort "<why>"
RS_KEYSTROKE_WHY=""      # rs_keystroke_gate: the reason that is logged
RS_KEYSTROKE_DIALOG=""   # rs_keystroke_gate: what the screen showed (rs_screen_dialog's name, or none)
RS_KEYSTROKE_ROUTE="the route that is not a last resort: a question the session's hook holds for AFOS is answered from the AFOS card, or by this verb WITHOUT --last-resort (it writes the hook's slot, no key); a folder-trust / MCP / imports dialog is prevented by the fleet's seeding (new-project.sh, configure-claude.sh)"

# rs_keystroke_gate <pid> <verb> — 0 when keys may go into <pid>: the screen shows the usage-limit menu (Q-1542-6, no flag
# needed), or the caller passed --last-resort "<why>"; else 3 with RS_REASON naming the flag and the route. Called by the
# driver once the typing gate passed and no hook holds the question (the held path answered before, without a key).
rs_keystroke_gate() {
    local pid="$1" verb="$2" shown
    RS_KEYSTROKE_WHY="" RS_KEYSTROKE_DIALOG=""
    shown=$(rs_screen_dialog "$pid" 2>/dev/null) || shown=none
    RS_KEYSTROKE_DIALOG="$shown"
    if [[ "$shown" == usage-limit ]]; then
        RS_KEYSTROKE_WHY="${RS_LAST_RESORT:-the usage-limit menu (Q-1542-6: typing allowed, warned on Telegram each time)}"
        return 0
    fi
    if [[ -z "$RS_LAST_RESORT" ]]; then
        RS_REASON="refused: $verb presses keys in pid $pid's console only as a labelled last resort (CFG-1542 S6, Q-1542-9) — pass --last-resort \"<why the slot route cannot answer this>\"; every use is logged as KEYSTROKE_ANSWER and, while AFK is on, reported on Telegram. $RS_KEYSTROKE_ROUTE — nothing typed"
        return 3
    fi
    RS_KEYSTROKE_WHY="$RS_LAST_RESORT"
}

# rs_keystroke_log <pid> <verb> <outcome> — one `KEYSTROKE_ANSWER <pid>@<project> <verb> <dialog> <why> | <outcome>` line in the
# remote-session log and, while AFK is on, one Telegram line. The driver calls it once keys WENT IN (the verb returned 0 or 4),
# never on a refusal (3: nothing typed — no use to count). Never fails the caller.
rs_keystroke_log() {
    local pid="$1" verb="$2" outcome="$3" proj f t line
    proj=$(basename "$(rs_cwd "$pid" 2>/dev/null)" 2>/dev/null); proj="${proj:-?}"
    f="${RS_GATE_LOG:-$HOME/.claude/logs/remote-session.log}"; mkdir -p "${f%/*}" 2>/dev/null; printf -v t '%(%FT%T)T' -1
    line="KEYSTROKE_ANSWER $pid@$proj $verb ${RS_KEYSTROKE_DIALOG:-none} ${RS_KEYSTROKE_WHY//[[:cntrl:]]/ } | ${outcome//[[:cntrl:]]/ }"
    echo "$t $line" >> "$f" 2>/dev/null
    [[ -f "${RS_AFK_FILE:-$HOME/.afd-afk}" ]] || return 0
    ${RS_NOTIFY_CMD:-afd notify all} "[$proj] keys answered a console dialog — a labelled last resort (CFG-1542 S6): $verb on ${RS_KEYSTROKE_DIALOG:-none}, because $RS_KEYSTROKE_WHY — $outcome" --channel telegram >/dev/null 2>&1 || true
    return 0
}

# rs_keystroke_dry <pid> — the --dry-run line: whether a real run would press keys at all
rs_keystroke_dry() {
    if [[ -n "$RS_LAST_RESORT" ]]; then echo "  (keys as a labelled last resort — logged as KEYSTROKE_ANSWER, Telegram under AFK: $RS_LAST_RESORT)"
    else echo "  (a real run presses NO key without --last-resort \"<why>\" — exit 3 — unless the screen shows the usage-limit menu; CFG-1542 S6)"; fi
    return 0
}

# rs_keystroke_report [days] — the KEYSTROKE_ANSWER lines of the last <days> (default 7) from the remote-session log: a header
# `KEYSTROKE_REPORT days=<N> total=<M>`, one `<count> <verb> <dialog>` line per pair (most first), then the newest 20 lines —
# the "zero for a week → delete the keystroke verbs" count (Q-1542-9). 0 always (no log = total 0); 2 on a bad <days>.
rs_keystroke_report() {
    local days="${1:-7}" f since out
    [[ "$days" =~ ^[0-9]+$ ]] || { RS_REASON="keystroke-report takes --days <N>"; return 2; }
    f="${RS_GATE_LOG:-$HOME/.claude/logs/remote-session.log}"
    printf -v since '%(%FT%T)T' $(( $(printf '%(%s)T' -1) - days * 86400 ))
    out=$(awk -v since="$since" '$2 == "KEYSTROKE_ANSWER" && $1 >= since { n++; c[$4 " " $5]++; last[++k] = $0 }
        END { printf "T %d\n", n; for (key in c) printf "C %d %s\n", c[key], key
              for (i = (k > 20 ? k - 19 : 1); i <= k; i++) print "L " last[i] }' "$f" 2>/dev/null) || out="T 0"
    echo "KEYSTROKE_REPORT days=$days total=${out#T }" | head -1
    grep '^C ' <<<"$out" | cut -c3- | sort -rn
    grep '^L ' <<<"$out" | cut -c3-
    return 0
}
