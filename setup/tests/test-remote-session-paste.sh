#!/usr/bin/env bash
# test-remote-session-paste.sh — CFG-1670 / CFG-1692: a long line into a tmux-hosted session goes in as ONE bracketed
# paste (tmux load-buffer from stdin, paste-buffer -p -d), fast and whole, and an arrival that is not the text is never
# reported delivered.
# Layer T: a fake `claude` (a bash copy) in a REAL tmux pane on a PRIVATE tmux server (-L <socket>, -f /dev/null): its
# keyboard (tkeys.py) reads the pane's pty raw and tokenizes as Claude Code 2.1.280 does — a control byte acts only in a
# read of fewer than 64 bytes — and takes a bracketed paste (ESC[200~ … ESC[201~) as text whatever its size; Enter
# submits the input box as a user row into the transcript, or, with <recv>.busy, as a queue-operation enqueue (a busy
# session queues the prompt); <recv>.truncate N drops the box's last N characters first (a tail lost on the way, the
# user's 2026-12-22 line — CFG-1692). No real Claude Code session and no real tmux server is ever touched.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session paste into a tmux pane (CFG-1670 / CFG-1692)"

# ── Layer T fixtures ──────────────────────────────────────────────────────────
TP_PID=""
tp_write_fake() {   # <dir> — claude (bash), tfake.sh (the session), tkeys.py (its keyboard)
    mkdir -p "$1"; cp /bin/bash "$1/claude"
    cat > "$1/tfake.sh" <<'FAKE'
out="$1"; json="$CC_DIR/sessions/$$.json"; tr="$CC_DIR/projects/-fake/sid-tp.jsonl"
mkdir -p "$CC_DIR/sessions" "$CC_DIR/projects/-fake"; : > "$tr"
printf '{"pid":%s,"sessionId":"sid-tp","status":"idle"}\n' "$$" > "$json"
printf '\033[?2004h'   # bracketed paste on, as Claude Code's terminal setup does: tmux brackets paste-buffer -p from now on
row() { python3 -c 'import json,sys
d = {"type": "queue-operation", "operation": "enqueue", "content": sys.argv[1]} if sys.argv[2] == "busy" \
    else {"type": "user", "message": {"role": "user", "content": sys.argv[1]}}
print(json.dumps(d))' "$1" "$2" >> "$tr"; }
while IFS= read -r -u 3 line; do   # one line per prompt tkeys.py submitted (fd 3: fd 0 stays the pty)
  if [[ -f "$out.busy" ]]; then row "$line" busy; else row "$line" idle; fi
done 3< <(python3 "${0%/*}/tkeys.py" "$out")
FAKE
    cat > "$1/tkeys.py" <<'KEYS'
import os, select, sys, termios, time
out, settle = sys.argv[1], float(os.environ.get("FAKE_SETTLE", "0.02"))
a = termios.tcgetattr(0)
a[0] &= ~(termios.ICRNL | termios.INLCR | termios.IGNCR | termios.IXON)
a[3] &= ~(termios.ICANON | termios.ECHO | termios.ISIG | termios.IEXTEN)
a[6][termios.VMIN], a[6][termios.VTIME] = 1, 0
termios.tcsetattr(0, termios.TCSANOW, a)
open(out + ".ready", "w").close()
START, END = b"\x1b[200~", b"\x1b[201~"
box, paste, carry = b"", None, b""   # paste: the bytes of an open bracketed paste; carry: a read's tail that may begin a marker
def submit():
    global box
    line = box.decode("utf-8", "replace"); box = b""
    if os.path.exists(out + ".truncate"):   # CFG-1692: the session lost the line's tail on the way
        n = int(open(out + ".truncate").read().strip() or 0); line = line[:len(line) - n] if n else line
    with open(out, "a") as f: f.write(line + "\n")
    if line: print(line, flush=True)
def keys(chunk):   # outside a paste: CC 2.1.280's rule — control bytes act only in a read of < 64 bytes
    global box
    if len(chunk) >= 64: box += bytes(b for b in chunk if b >= 32 and b != 127); return
    for b in chunk:
        if b == 0x15: box = b""
        elif b == 0x0D: submit()
        elif b >= 32 and b != 127: box += bytes([b])
def feed(chunk):
    global paste, box
    while chunk:
        if paste is None:
            i = chunk.find(START)
            if i < 0: keys(chunk); return
            if i: keys(chunk[:i])
            paste, chunk = b"", chunk[i + len(START):]
        else:
            j = chunk.find(END)
            if j < 0: paste += chunk; return
            paste += chunk[:j]; box += paste   # every byte of a paste is text: nothing in it acts as a key
            with open(out + ".pastes", "a") as f: f.write("%d\n" % len(paste))
            paste, chunk = None, chunk[j + len(END):]
def on_read(data):
    global carry
    data, carry = carry + data, b""
    for k in range(min(5, len(data)), 0, -1):   # a marker split across two reads: hold its head for the next read
        if START.startswith(data[-k:]) or END.startswith(data[-k:]): carry, data = data[-k:], data[:-k]; break
    feed(data)
while True:
    try:
        r, _, _ = select.select([0], [], [], 0.2 if carry else None)
        if not r:
            data, carry = carry, b""; feed(data); continue
        time.sleep(settle); chunk = os.read(0, 65536)
        if not chunk: break
        with open(out + ".reads", "a") as f: f.write("%d\n" % len(chunk))
        on_read(chunk)
    except (OSError, BrokenPipeError): break
KEYS
}

# tp_setup — the fake in a pane of a private tmux server; RS_TMUX is a wrapper that pins every tmux call to that server.
# Production RS_KEY_GAP / RS_SUBMIT_WAIT / clear defaults stay (the measured times are the shipped ones); RS_POLL 0.2.
# 1 when no server or no fake came up (the caller skips).
tp_setup() {
    TP_DIR="$TEST_TMPDIR/tp"; TP_CC="$TEST_TMPDIR/cc"; TP_RECV="$TP_DIR/recv.txt"; TP_TR="$TP_CC/projects/-fake/sid-tp.jsonl"
    mkdir -p "$TP_CC/sessions" "$TEST_TMPDIR/sf"
    export RS_PROC=/proc RS_CC_DIR="$TP_CC" RS_WSL=0 RS_QDBUS=/bin/true RS_POLL=0.2 RS_RECORD_CACHE="$TEST_TMPDIR/records"
    export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf" RS_GATE_LOG="$TEST_TMPDIR/gate.log" RS_TMUX="$TEST_TMPDIR/tmux"
    printf '#!/usr/bin/env bash\nexec env -u TMUX tmux -L %s "$@"\n' "cfg1670-$$-$RANDOM" > "$RS_TMUX"; chmod +x "$RS_TMUX"
    source "$LIB"
    tp_write_fake "$TP_DIR"
    "$RS_TMUX" -f /dev/null new-session -d -s fake -x 200 -y 50 "CC_DIR='$TP_CC' exec '$TP_DIR/claude' '$TP_DIR/tfake.sh' '$TP_RECV'" || return 1
    local i f; for i in $(seq 1 100); do [[ -f "$TP_RECV.ready" ]] && break; sleep 0.1; done
    [[ -f "$TP_RECV.ready" ]] || return 1
    for f in "$TP_CC"/sessions/*.json; do TP_PID=$(basename "$f" .json); done
    [[ "$TP_PID" =~ ^[0-9]+$ ]] && kill -0 "$TP_PID" 2>/dev/null || return 1
    sleep 0.2   # tmux has parsed the fake's bracketed-paste request by now
}
tp_teardown() {
    "$RS_TMUX" kill-server 2>/dev/null; [[ -n "$TP_PID" ]] && kill "$TP_PID" 2>/dev/null; TP_PID=""
    unset RS_PROC RS_CC_DIR RS_WSL RS_QDBUS RS_POLL RS_RECORD_CACHE SHUTDOWN_FOLLOW_DIR RS_GATE_LOG RS_TMUX
}
# tp_text <n> <file> — n characters into <file>: starts with '-', holds ';' '\' quotes '$' '%' umlauts, an em dash and €,
# ends with ';' (what tmux's own command parser would mangle in send-keys, CFG-1564) — never a control character
tp_text() {
    python3 -c 'import sys
base = "-llm brief; the user wrote: \"Ärger & Öl\" \\ $HOME ‘quotes’ — 100% café € umlaut äöü ok, "
s = (base * (int(sys.argv[1]) // len(base) + 1))[:int(sys.argv[1]) - 1] + ";"
sys.stdout.write(s)' "$1" > "$2"
}
# tp_last <file> — the content of the transcript's LAST row (a user prompt or an enqueue) into <file>, byte for byte
tp_last() {
    python3 -c 'import json,sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
d = rows[-1] if rows else {}
c = d.get("content") if d.get("type") == "queue-operation" else (d.get("message") or {}).get("content", "")
sys.stdout.write(c or "")' "$TP_TR" > "$1"
}
tp_elapsed() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", b - a }'; }
tp_chars() { python3 -c 'import sys; print(len(open(sys.argv[1], encoding="utf-8").read()))' "$1"; }

# ── the tests ─────────────────────────────────────────────────────────────────
# The user's 2026-12-22 report: ~2,000 characters took longer than AFOS's 30-s wait (15 characters per write, 0.1 s
# apart: ~17 s of typing) and one such line lost its last ~19 characters. Here: 200 and 2,000 characters each go in
# whole, as ONE bracketed paste, and the whole submit (clear, text, Enter, transcript confirmation) ends within 8 s with
# the shipped RS_KEY_GAP and clear (their floor measured 4.6 s), the 2,000 characters costing under 2 s more than the
# 200 — the typing no longer grows with the text (the chunked path added ~1 s per 120 characters).
test_tmux_long_line_whole_and_fast() {
    tp_setup || { skip_test "tmux paste: 200 / 2,000 characters" "no private tmux server or fake session came up"; return 0; }
    local n text rc t0 t1 el pastes el200=""
    for n in 200 2000; do
        tp_text "$n" "$TP_DIR/text.$n"; text=$(cat "$TP_DIR/text.$n")
        : > "$TP_RECV"; rm -f "$TP_RECV.pastes" "$TP_RECV.reads"
        rs_gate_arm "$TP_PID"
        t0=$(date +%s.%N); rs_submit_line "$TP_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?; t1=$(date +%s.%N)
        el=$(tp_elapsed "$t0" "$t1"); [[ -n "$el200" ]] || el200="$el"
        assert_eq "0 submitted 1" "$rc $RS_SUBMIT_STATE $RS_SUBMIT_TRIES" "$n chars: confirmed submitted with one Enter (rc $rc, state $RS_SUBMIT_STATE, $RS_SUBMIT_TRIES Enter; $(head -c 300 "$TEST_TMPDIR/err"))"
        assert_eq 1 "$(awk -v e="$el" 'BEGIN { print (e < 8) }')" "$n chars: the whole submit took under 8 s (measured ${el} s)"
        assert_eq 1 "$(awk -v e="$el" -v f="$el200" 'BEGIN { print (e - f < 2) }')" "$n chars: no more than 2 s over the 200-character submit (measured ${el} s vs ${el200} s)"
        tp_last "$TP_DIR/got.$n"
        assert_eq "$(sha256sum < "$TP_DIR/text.$n")" "$(sha256sum < "$TP_DIR/got.$n")" \
            "$n chars: the session's prompt IS the text, byte for byte (sent $(tp_chars "$TP_DIR/text.$n") chars, recorded $(tp_chars "$TP_DIR/got.$n"))"
        pastes=$(cat "$TP_RECV.pastes" 2>/dev/null | paste -sd, -)
        assert_eq "$(stat -c %s "$TP_DIR/text.$n")" "$pastes" "$n chars: the text arrived as ONE bracketed paste of all its bytes (measured paste sizes: ${pastes:-none})"
        assert_eq 0 "$("$RS_TMUX" list-buffers 2>/dev/null | grep -c .)" "$n chars: no tmux buffer keeps the text afterwards"
        echo "  measured: $n characters submitted and confirmed in ${el} s"
    done
    tp_teardown
}
run_test "tmux: 200 and 2,000 characters go in as ONE bracketed paste, whole, confirmed within 8 s and alike" test_tmux_long_line_whole_and_fast

# CFG-1692: the session recorded the line without its last 19 characters. The driver must say so — ALTERED, rc 4 —
# never "submitted": a verdict of delivered for a prompt that is not the text is the data loss the user reported.
test_tmux_truncated_arrival_is_not_delivered() {
    tp_setup || { skip_test "tmux paste: a truncated arrival" "no private tmux server or fake session came up"; return 0; }
    local text rc; tp_text 2000 "$TP_DIR/text"; text=$(cat "$TP_DIR/text"); echo 19 > "$TP_RECV.truncate"
    rs_gate_arm "$TP_PID"
    rs_submit_line "$TP_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?
    tp_last "$TP_DIR/got"
    assert_eq "$(( $(tp_chars "$TP_DIR/text") - 19 ))" "$(tp_chars "$TP_DIR/got")" "the fixture: the recorded prompt is the text minus its last 19 characters"
    assert_eq "4 altered" "$rc $RS_SUBMIT_STATE" "a truncated prompt is NOT delivered: rc 4, state altered (measured rc $rc, state $RS_SUBMIT_STATE)"
    assert_file_contains "$TEST_TMPDIR/err" "ALTERED" "the reason says the line went out ALTERED"
    assert_file_not_contains "$TEST_TMPDIR/err" "submitted (confirmed" "and never calls it submitted"
    assert_eq 1 "$RS_SUBMIT_TRIES" "Enter was pressed once: an altered prompt is out, no retry types it again (measured $RS_SUBMIT_TRIES)"
    tp_teardown
}
run_test "CFG-1692: a prompt recorded without its last 19 characters is reported ALTERED (rc 4), never delivered" test_tmux_truncated_arrival_is_not_delivered

# A busy session queues the prompt: its transcript shows an enqueue of exactly the text; that is "queued", rc 0, one Enter.
test_tmux_busy_session_queues_the_whole_line() {
    tp_setup || { skip_test "tmux paste: a busy session" "no private tmux server or fake session came up"; return 0; }
    local text rc t0 t1; tp_text 2000 "$TP_DIR/text"; text=$(cat "$TP_DIR/text"); touch "$TP_RECV.busy"
    rs_gate_arm "$TP_PID"
    t0=$(date +%s.%N); rs_submit_line "$TP_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?; t1=$(date +%s.%N)
    tp_last "$TP_DIR/got"
    assert_eq "0 queued 1" "$rc $RS_SUBMIT_STATE $RS_SUBMIT_TRIES" "busy: rc 0, state queued, one Enter (measured rc $rc, $RS_SUBMIT_STATE, $RS_SUBMIT_TRIES; $(head -c 200 "$TEST_TMPDIR/err"))"
    assert_eq "$(sha256sum < "$TP_DIR/text")" "$(sha256sum < "$TP_DIR/got")" "busy: the queued entry IS the text, byte for byte"
    assert_eq 1 "$(awk -v e="$(tp_elapsed "$t0" "$t1")" 'BEGIN { print (e < 8) }')" "busy: confirmed queued within 8 s (measured $(tp_elapsed "$t0" "$t1") s)"
    tp_teardown
}
run_test "tmux: a busy session gets the whole line as one queued prompt, confirmed within 8 s" test_tmux_busy_session_queues_the_whole_line

# The dialog guard is read right before the paste: a session at a dialog gets no byte of the text (and no clearing key).
test_tmux_paste_refused_while_dialog_up() {
    tp_setup || { skip_test "tmux paste: dialog guard" "no private tmux server or fake session came up"; return 0; }
    local text rc; tp_text 2000 "$TP_DIR/text"; text=$(cat "$TP_DIR/text")
    printf '{"pid":%s,"sessionId":"sid-tp","status":"waiting"}\n' "$TP_PID" > "$TP_CC/sessions/$TP_PID.json"
    rs_gate_arm "$TP_PID"
    rs_submit_line "$TP_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?
    sleep 0.3
    assert_eq 3 "$rc" "a dialog is up → rc 3 (measured $rc)"
    assert_file_not_exists "$TP_RECV.reads" "not one byte reached the pane"
    assert_file_contains "$TEST_TMPDIR/err" "shows a dialog" "the reason names the dialog"
    tp_teardown
}
run_test "tmux: nothing is pasted while the session shows a dialog (rc 3, no byte reaches the pane)" test_tmux_paste_refused_while_dialog_up

# A tmux server that is gone (the session's pane outlived its server, a stale socket): the paste fails at once with the
# tmux command's rc — nothing hangs on a client waiting for a server, and no buffer is left behind.
test_tmux_paste_dead_server_fails_fast() {
    local w="$TEST_TMPDIR/tmux-dead" rc t0 t1
    printf '#!/usr/bin/env bash\nexec env -u TMUX tmux -L %s "$@"\n' "cfg1670-gone-$$-$RANDOM" > "$w"; chmod +x "$w"
    t0=$(date +%s.%N); ( source "$LIB"; RS_TMUX="$w"; rs_tmux_paste %0 "$(printf 'x%.0s' $(seq 1 100))" ) 2>/dev/null; rc=$?; t1=$(date +%s.%N)
    assert_eq 1 "$(( rc != 0 ))" "no server → rs_tmux_paste fails (measured rc $rc)"
    assert_eq 1 "$(awk -v e="$(tp_elapsed "$t0" "$t1")" 'BEGIN { print (e < 2) }')" "and at once (measured $(tp_elapsed "$t0" "$t1") s)"
}
run_test "tmux: a paste into a pane whose tmux server is gone fails at once with a non-zero rc" test_tmux_paste_dead_server_fails_fast

suite_summary
