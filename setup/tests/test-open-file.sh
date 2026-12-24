#!/usr/bin/env bash
# test-open-file.sh — contract tests for setup/scripts/open-file.sh (CFG-560)
#
# The association table is the part that is testable without a GUI, so that is what
# this asserts. Every case runs with OPEN_FILE_DRY=1, which resolves the target
# application and prints the decision instead of launching anything — so the suite
# never spawns a browser on a developer's desktop and never hangs a CI box.
#
# OPEN_FILE_MACHINE overrides machine detection so one box can assert every machine's
# rows. Without it the script detects the real machine, which is what production does.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HELPER="$REPO_ROOT/setup/scripts/open-file.sh"

PASSED=0; FAILED=0; FAILURES=()
pass() { PASSED=$((PASSED + 1)); echo "  PASS $1"; }
fail() { FAILED=$((FAILED + 1)); FAILURES+=("$1"); echo "  FAIL $1"; }

_tmp="$(mktemp -d)"
trap 'rm -rf "$_tmp"' EXIT

echo "=== open-file.sh: the association table ==="

[ -f "$HELPER" ] || { echo "  FAIL open-file.sh does not exist"; exit 1; }

# Every probe needs a real file — "does the file exist" is checked before dispatch,
# and a test that passes a nonexistent path would assert the wrong branch.
_mk() { local f="$_tmp/$1"; : > "$f"; printf '%s' "$f"; }

# _decide <machine> <filename> → the resolved application token on stdout
_decide() {
    OPEN_FILE_DRY=1 OPEN_FILE_MACHINE="$1" bash "$HELPER" "$(_mk "$2")" 2>/dev/null
}

# ── WSL rows, exactly as the user approved them 2026-09-10 ──────────────────
# png/jpg/jpeg/gif/webp/svg/pdf/html → Chrome; txt/md/log → Notepad; else → VS Code.
_wsl_chrome_ok=1
for _ext in png jpg jpeg gif webp svg pdf html; do
    if ! _decide wsl "sample.$_ext" | grep -qi 'chrome'; then
        _wsl_chrome_ok=0
        fail "WSL .$_ext should open in Chrome"
    fi
done
[ "$_wsl_chrome_ok" -eq 1 ] && pass "WSL: images, PDF and HTML all route to Chrome"

_wsl_notepad_ok=1
for _ext in txt md log; do
    if ! _decide wsl "sample.$_ext" | grep -qi 'notepad'; then
        _wsl_notepad_ok=0
        fail "WSL .$_ext should open in Notepad"
    fi
done
[ "$_wsl_notepad_ok" -eq 1 ] && pass "WSL: txt, md and log route to Notepad"

# ── VS Code is retired, fleet-wide ─────────────────────────────────────────
# Owner decision 2026-09-10 ("no more vs code"), reaffirming the 2026-08-25 fleet-wide ruling.
# This asserts the retirement itself, so a future edit that reintroduces a `code` row
# goes red instead of quietly restoring a tool he has now removed twice.
if ! grep -vE '^[[:space:]]*#' "$HELPER" | grep -qE "\bcode\b"; then
    pass "WSL: no VS Code row survives anywhere in the executable code"
else
    fail "WSL: a VS Code reference is still live in open-file.sh"
fi

# ── The catch-all is a SPLIT, not a rename ─────────────────────────────────
# Routing every unmapped extension to Notepad would open .docx/.xlsx/.zip as binary
# garbage. Text-shaped files keep the convenience; binary ones degrade to the path.
_wsl_source_ok=1
for _ext in py sh json yml csv ts sql css; do
    if ! _decide wsl "sample.$_ext" | grep -qi 'notepad'; then
        _wsl_source_ok=0
        fail "WSL: source/config extension .$_ext did not route to Notepad"
        break
    fi
done
[ "$_wsl_source_ok" -eq 1 ] && pass "WSL: source and config extensions route to Notepad"

_wsl_binary_ok=1
for _ext in docx xlsx zip exe bin pptx; do
    if _decide wsl "sample.$_ext" | grep -qi 'notepad'; then
        _wsl_binary_ok=0
        fail "WSL: binary extension .$_ext was routed to Notepad — that renders as garbage"
        break
    fi
done
[ "$_wsl_binary_ok" -eq 1 ] && pass "WSL: binary extensions are NOT routed to Notepad"

# An unmapped extension must still RESOLVE — printing the path is a real outcome, an
# error is not. If the fallback errored, "open every file you produce" would quietly
# stop applying to anything unusual, which is most of what a session produces.
if _decide wsl "Makefile" >/dev/null 2>&1; then
    pass "WSL: a file with no extension at all still resolves"
else
    fail "WSL: a file with no extension did not resolve"
fi

# ── Extension matching is case-insensitive ─────────────────────────────────
# Cameras and scanners emit .JPG and .PNG constantly; a case-sensitive table sends
# every one of them to the editor, which is the wrong app and looks like a bug.
if _decide wsl "PHOTO.JPG" | grep -qi 'chrome'; then
    pass "extension matching is case-insensitive"
else
    fail ".JPG did not match the .jpg row"
fi

echo "=== headless machines degrade honestly ==="

# ── A machine with no GUI must say so, not pretend ─────────────────────────
# The user's wording: degrade to printing the path WITH A STATED REASON. A silent no-op
# would be worse than the path-reporting this whole rule exists to replace, because
# the session would believe it had shown him something.
_headless_ok=1
for _m in headless some-server-class; do
    _out="$(_decide "$_m" "sample.png")"
    if ! printf '%s' "$_out" | grep -qi 'path-only\|no gui\|headless'; then
        _headless_ok=0
        fail "$_m should degrade to path-only with a reason, got: $_out"
    fi
    if ! printf '%s' "$_out" | grep -q "$_tmp"; then
        _headless_ok=0
        fail "$_m degraded but did not print the path itself"
    fi
done
[ "$_headless_ok" -eq 1 ] && pass "headless machines print the path and say why"

# ── An unknown machine degrades rather than guessing ───────────────────────
# Launching a wrong GUI command on an unrecognised box can hang the tool call
# (the cmd.exe process-tree wait) — path-only is the safe default.
_out="$(_decide "some-new-box" "sample.png")"
if printf '%s' "$_out" | grep -qi 'path-only\|no gui\|headless\|unknown'; then
    pass "an unknown machine degrades to path-only instead of guessing"
else
    fail "unknown machine did not degrade safely: $_out"
fi

echo "=== safety: the three WSL traps are encoded ==="

# These three are why a rewrite that "looks right" hangs or leaks processes. They are
# asserted against the SOURCE because they concern how the launch is spelled, and a
# dry run cannot observe a process that was deliberately not started.

# Trap 1: cmd.exe /c start BLOCKS the calling Bash tool call (WSL waits on the whole
# detached process tree). Start-Process detaches and survives the tool-call boundary.
# Strip comments before asserting — the script documents the trap in prose, and a
# grep over the whole file would flag the warning as if it were the defect.
_code_only() { grep -vE '^[[:space:]]*#' "$HELPER"; }
# grep -c reads the whole pipe: with `grep -q` under pipefail the upstream grep died of SIGPIPE as often as not (measured 37 of 40
# runs against main's own script, 2026-12-23 while building CFG-1214), and this trap failed by chance
if _code_only | grep -c 'Start-Process' >/dev/null && ! _code_only | grep -cE 'cmd\.exe[[:space:]]+/c[[:space:]]+start' >/dev/null; then
    pass "uses powershell Start-Process, never 'cmd.exe /c start'"
else
    fail "must use Start-Process and must not use 'cmd.exe /c start' (it blocks the tool call)"
fi

# Trap 2: a \\wsl.localhost UNC path spawns zombie PowerShells (the 2026-03-10 lockout).
if grep -qi 'staging\|wslpath -w\|/mnt/c' "$HELPER"; then
    pass "stages files onto a Windows-native path instead of passing a UNC path"
else
    fail "no Windows-native staging — a UNC path will spawn zombie PowerShells"
fi

# Trap 3: Windows executables must be invoked from a /mnt cwd or the unc-path-guard
# refuses them.
if grep -q 'env -C /mnt\|cd /mnt' "$HELPER"; then
    pass "invokes Windows executables from a /mnt cwd"
else
    fail "Windows exe not invoked from a /mnt cwd — the unc-path-guard will refuse it"
fi

echo "=== argument handling ==="

# ── A missing file is an error, not a launch ───────────────────────────────
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "$_tmp/does-not-exist.png" >/dev/null 2>&1; then
    fail "a nonexistent file should not be dispatched"
else
    pass "a nonexistent file is refused"
fi

# ── No arguments is a usage error ──────────────────────────────────────────
if OPEN_FILE_DRY=1 bash "$HELPER" >/dev/null 2>&1; then
    fail "no arguments should be a usage error"
else
    pass "no arguments is a usage error"
fi

# ── Multiple files all dispatch ────────────────────────────────────────────
# The common real case is a batch of rendered proofs. If only the first opens, the
# session reports success having shown the user one of four images.
_a="$(_mk multi1.png)"; _b="$(_mk multi2.png)"; _c="$(_mk multi3.txt)"
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "$_a" "$_b" "$_c" 2>/dev/null)"
if [ "$(printf '%s\n' "$_out" | grep -ci 'chrome')" -eq 2 ] \
   && [ "$(printf '%s\n' "$_out" | grep -ci 'notepad')" -eq 1 ]; then
    pass "every file in a batch is dispatched, each by its own type"
else
    fail "batch dispatch wrong: $_out"
fi

# ── A path containing spaces survives ──────────────────────────────────────
_sp="$_tmp/a file with spaces.png"; : > "$_sp"
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "$_sp" 2>/dev/null | grep -qi 'chrome'; then
    pass "a path containing spaces is handled"
else
    fail "a path with spaces was mangled"
fi

# ── Dry run must not launch anything ───────────────────────────────────────
# The guard that lets this suite run on the user's desktop without opening 20 windows.
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "$(_mk dry.png)" 2>&1 \
   | grep -qiE 'would open|dry'; then
    pass "dry run announces the decision instead of launching"
else
    fail "dry run did not identify itself as a dry run"
fi

echo
# ══════════════════════════════════════════════════════════════════════════════
# CFG-681: one Chrome tab per SPACE in the filename
# ══════════════════════════════════════════════════════════════════════════════
# Measured 2026-09-23: two calls on "200 Software Project Assignment — AI First PDP.pdf"
# opened 16 junk tabs on the user's desktop. `-ArgumentList '$win'` hands PowerShell ONE string
# which it passes as the raw command line, so Chrome re-splits it on spaces and treats
# each of the 8 tokens as a URL.
#
# Asserted against the CONSTRUCTED PowerShell command, never by launching anything —
# launching is precisely what put 16 tabs on his screen, and a test must not do that to him.

echo ""
echo "=== open-file.sh: the Windows launch command (CFG-681) ==="

if ! grep -q '^_win_launch_cmd()' "$HELPER"; then
    fail "CFG-681: command construction is not factored into _win_launch_cmd (untestable without launching)"
else
    # shellcheck disable=SC1090
    _cmd=$(bash -c 'source <(sed -n "/^_win_launch_cmd()/,/^}/p" "$0"); _win_launch_cmd chrome.exe "C:\\temp\\cc-open\\200 Software Project Assignment.pdf"' "$HELPER")
    echo "  constructed: $_cmd"

    if printf '%s' "$_cmd" | grep -q -- "-ArgumentList '\"C:\\\\temp\\\\cc-open\\\\200 Software Project Assignment.pdf\"'"; then
        pass "CFG-681: a path with spaces is passed as ONE double-quoted argument"
    else
        fail "CFG-681: a path with spaces is passed as ONE double-quoted argument"
    fi

    # The two fallback branches were already correct — the path is the single-quoted
    # -FilePath positional, which handles spaces. Guard against 'fixing' them too.
    _fb=$(bash -c 'source <(sed -n "/^_win_launch_cmd()/,/^}/p" "$0"); _win_launch_cmd "" "C:\\temp\\a b.pdf"' "$HELPER")
    echo "  fallback:    $_fb"
    if [ "$_fb" = "Start-Process 'C:\\temp\\a b.pdf'" ]; then
        pass "CFG-681: the no-exe fallback stays a single-quoted -FilePath positional"
    else
        fail "CFG-681: the no-exe fallback stays a single-quoted -FilePath positional"
    fi
fi

# Second half of the same incident: the WSL launch path printed NOTHING on success, so the
# calling session could not tell whether it had fired, ran it again, and 8 tabs became 16.
if grep -qE '^[[:space:]]*(echo|printf).*launched' "$HELPER"; then
    pass "CFG-681: the launch path reports what it launched"
else
    fail "CFG-681: the launch path reports what it launched (silent success invites a second run)"
fi

# ── CFG-784: a DIRECTORY opens in the file manager (hand-off folders) ─────────
mkdir -p "$_tmp/handoff dir"
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "$_tmp/handoff dir" 2>&1)"
if printf '%s' "$_out" | grep -q 'would open with folder'; then
    pass "a directory is dispatched to the file manager on wsl"
else
    fail "a directory was not dispatched as a folder: $_out"
fi
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=xdg-desktop bash "$HELPER" "$_tmp/handoff dir" 2>&1)"
if printf '%s' "$_out" | grep -q 'would open with folder'; then
    pass "a directory is dispatched to the file manager on a Linux desktop"
else
    fail "xdg-desktop directory dispatch wrong: $_out"
fi
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=headless bash "$HELPER" "$_tmp/handoff dir" 2>&1)"
if printf '%s' "$_out" | grep -q 'path-only'; then
    pass "a directory degrades to its path on a headless box"
else
    fail "headless directory should be path-only: $_out"
fi

echo "=== WSL text editor: OPEN_FILE_TEXT_EXE override ==="

# The notepad row's executable is per-machine preference, not fleet policy, so a machine
# overlay may name another editor. Asserted on the real launch path: powershell.exe and
# wslpath are stubbed on PATH and the stub logs the command it was asked to run.
_launch_log() {  # <OPEN_FILE_TEXT_EXE value or empty> → the logged powershell command
    local bin="$_tmp/bin" log="$_tmp/ps.log"
    mkdir -p "$bin" "$_tmp/stage"; : > "$log"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$log" > "$bin/powershell.exe"
    printf '#!/usr/bin/env bash\nprintf "C:\\\\stage\\\\%%s" "$(basename "$2")"\n' > "$bin/wslpath"
    chmod +x "$bin/powershell.exe" "$bin/wslpath"
    PATH="$bin:$PATH" OPEN_FILE_MACHINE=wsl OPEN_FILE_WIN_STAGE="$_tmp/stage" \
        OPEN_FILE_TEXT_EXE="$1" bash "$HELPER" "$(_mk editor.md)" >/dev/null 2>&1
    cat "$log"
}
if [ -d /mnt/c ]; then
    _out="$(_launch_log '')"
    if printf '%s' "$_out" | grep -q "Start-Process 'notepad.exe'"; then
        pass "no override: text files launch notepad.exe"
    else
        fail "no override should launch notepad.exe, got: $_out"
    fi
    _out="$(_launch_log 'C:\Program Files\Notepad++\notepad++.exe')"
    if printf '%s' "$_out" | grep -qF "Start-Process 'C:\Program Files\Notepad++\notepad++.exe'"; then
        pass "OPEN_FILE_TEXT_EXE: text files launch the named editor"
    else
        fail "OPEN_FILE_TEXT_EXE was not used, got: $_out"
    fi
else
    echo "  SKIP WSL launch tests: no /mnt/c on this host"
fi

echo ""
echo "=== open-file.sh: --ordered flag (UN-059) ==="

# ── --ordered without a value is a usage error ───────────────────────────
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" --ordered 2>/dev/null; then
    fail "UN-059: --ordered without a value should exit 2"
else
    _oc=$?
    if [ "$_oc" -eq 2 ]; then
        pass "UN-059: --ordered without a value is a usage error (exit 2)"
    else
        fail "UN-059: --ordered without a value should exit 2, got $_oc"
    fi
fi

# ── --ordered with empty string is a usage error ─────────────────────────
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" --ordered "" "$(_mk ordered-empty.png)" 2>/dev/null; then
    fail "UN-059: --ordered with empty string should exit 2"
else
    _oc=$?
    if [ "$_oc" -eq 2 ]; then
        pass "UN-059: --ordered with empty string is a usage error (exit 2)"
    else
        fail "UN-059: --ordered with empty string should exit 2, got $_oc"
    fi
fi

# ── --ordered with words containing quote and backslash → valid JSON ─────
_ordered_log="$_tmp/ordered-opens.jsonl"
_ordered_stage="$_tmp/ordered-stage"
mkdir -p "$_ordered_stage"
_ordered_file="$(_mk 'ordered test.png')"
OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl \
    OPEN_FILE_WIN_STAGE="$_ordered_stage" \
    OPEN_FILE_ORDERED_LOG="$_ordered_log" \
    bash "$HELPER" --ordered 'show me the "big\\plan"' "$_ordered_file" 2>/dev/null
if [ -f "$_ordered_log" ]; then
    # Must be valid JSON with the words intact (quote and backslash preserved)
    _words="$(python3 -c "import json,sys; d=json.loads(sys.stdin.readline()); print(d['words'])" < "$_ordered_log" 2>/dev/null)"
    if [ "$_words" = 'show me the "big\\plan"' ]; then
        pass "UN-059: --ordered writes valid JSON with special chars intact"
    else
        fail "UN-059: words in JSON were mangled: $_words"
    fi
    # Must have ts, path, win fields
    _has_fields="$(python3 -c "
import json,sys
d=json.loads(sys.stdin.readline())
print('ok' if all(k in d for k in ('ts','path','win','words')) else 'missing')
" < "$_ordered_log" 2>/dev/null)"
    if [ "$_has_fields" = "ok" ]; then
        pass "UN-059: JSON line has ts, path, win, words fields"
    else
        fail "UN-059: JSON line missing required fields"
    fi
else
    fail "UN-059: --ordered did not create the log file"
fi

# ── Without --ordered flag, no log line ──────────────────────────────────
_no_flag_log="$_tmp/no-flag-opens.jsonl"
: > "$_no_flag_log"
OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl \
    OPEN_FILE_ORDERED_LOG="$_no_flag_log" \
    bash "$HELPER" "$(_mk noflag.png)" 2>/dev/null
if [ -s "$_no_flag_log" ]; then
    fail "UN-059: without --ordered, log file should stay empty"
else
    pass "UN-059: without --ordered, no log line written"
fi

# ── CFG-1570: the default log is the fleet repo open-file.sh lives in, never a hard-coded repo name ──
# The public template carried "$HOME/cfg-agent-fleet/…" — the private repo's name, and a template install never logged.
_fleet="$_tmp/some-fleet"; mkdir -p "$_fleet/setup/scripts" "$_fleet/prototypes/aos-shell/state" "$_tmp/fake-home/cfg-agent-fleet/prototypes/aos-shell/state"
cp "$HELPER" "$_fleet/setup/scripts/open-file.sh"
( unset OPEN_FILE_ORDERED_LOG; HOME="$_tmp/fake-home" OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl OPEN_FILE_WIN_STAGE="$_ordered_stage" \
    bash "$_fleet/setup/scripts/open-file.sh" --ordered "open it" "$(_mk default-log.png)" >/dev/null 2>&1 )
if [ -s "$_fleet/prototypes/aos-shell/state/ordered-opens.jsonl" ] && [ ! -e "$_tmp/fake-home/cfg-agent-fleet/prototypes/aos-shell/state/ordered-opens.jsonl" ]; then
    pass "CFG-1570: default ordered log lands in the script's own fleet repo, not \$HOME/cfg-agent-fleet"
else
    fail "CFG-1570: default ordered log went to: $(ls "$_fleet/prototypes/aos-shell/state" "$_tmp/fake-home/cfg-agent-fleet/prototypes/aos-shell/state" 2>&1 | tr '\n' ' ')"
fi
if grep -q 'cfg-agent-fleet' "$HELPER"; then fail "CFG-1570: open-file.sh names the private repo: $(grep -n 'cfg-agent-fleet' "$HELPER" | head -2 | tr '\n' ' ')"
else pass "CFG-1570: open-file.sh names no repo"; fi

# ── Log directory missing → no file created but open still succeeds ──────
_missing_dir_log="$_tmp/nonexistent-dir/ordered-opens.jsonl"
_miss_file="$(_mk miss-test.txt)"
OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl \
    OPEN_FILE_ORDERED_LOG="$_missing_dir_log" \
    bash "$HELPER" --ordered "open this" "$_miss_file" 2>/dev/null
_miss_rc=$?
if [ "$_miss_rc" -eq 0 ] && [ ! -f "$_missing_dir_log" ]; then
    pass "UN-059: missing log dir → no file created, open still succeeds"
else
    fail "UN-059: missing log dir should not create file (rc=$_miss_rc, exists=$([ -f "$_missing_dir_log" ] && echo yes || echo no))"
fi

echo ""
# ══════════════════════════════════════════════════════════════════════════════
# CFG-1474: AFOS first — a file or address lands in the opening session's AFOS tab
# ══════════════════════════════════════════════════════════════════════════════
# The owner, 2026-12-12: "these should always be opened within AFOS tabs whenever possible, not as separate browser windows on
# top". When AFOS answers on its loopback port, open-file.sh hands it the file (POST /api/opens) and launches nothing itself;
# when AFOS refuses or does not answer, exactly today's behaviour. A FAKE AFOS answers here — the live one on :8431 is never
# asked by a test (OPEN_FILE_AFOS_URL names the fake; empty disables), and a dry run never asks any AFOS.
echo "=== open-file.sh: AFOS first (CFG-1474) ==="

_afos_log="$_tmp/afos-requests.jsonl"; _afos_answer="$_tmp/afos-answer.json"; : > "$_afos_log"
printf '{"ok": true, "kind": "web", "place": "chatw-1"}' > "$_afos_answer"
_afos_port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 - "$_afos_port" "$_afos_log" "$_afos_answer" <<'PY' &
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
port, log, answer = int(sys.argv[1]), sys.argv[2], sys.argv[3]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        with open(log, "a") as fh:
            fh.write(json.dumps({"path": self.path, "ctype": self.headers.get("Content-Type"), "body": json.loads(body or b"{}")}) + "\n")
        data = open(answer, "rb").read()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
        self.end_headers(); self.wfile.write(data)
HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
_afos_pid=$!
trap 'kill "$_afos_pid" 2>/dev/null; rm -rf "$_tmp"' EXIT
for _i in 1 2 3 4 5 6 7 8 9 10; do python3 -c "import socket; socket.create_connection(('127.0.0.1', $_afos_port), 1).close()" 2>/dev/null && break; sleep 0.3; done
_AFOS="http://127.0.0.1:$_afos_port"
_last_req() { tail -1 "$_afos_log" 2>/dev/null; }
_req_field() { python3 -c "import json,sys; d=json.loads(sys.stdin.readline()); print(d$1)" 2>/dev/null; }

# a live (non-dry) run with the Windows side stubbed: powershell.exe and wslpath on PATH log what they are asked
_stub_bin="$_tmp/afosbin"; _ps_log="$_tmp/afos-ps.log"
mkdir -p "$_stub_bin" "$_tmp/afos-stage"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$_ps_log" > "$_stub_bin/powershell.exe"
printf '#!/usr/bin/env bash\nprintf "C:\\\\stage\\\\%%s" "$(basename "$2")"\n' > "$_stub_bin/wslpath"
chmod +x "$_stub_bin/powershell.exe" "$_stub_bin/wslpath"
_live() {   # <afos-url> <args…> → stdout+stderr of a live wsl run against the stubs
    PATH="$_stub_bin:$PATH" OPEN_FILE_MACHINE=wsl OPEN_FILE_WIN_STAGE="$_tmp/afos-stage" OPEN_FILE_ORDERED_LOG="$_tmp/afos-ordered.jsonl" \
        OPEN_FILE_AFOS_URL="$1" OPEN_FILE_SESSION_PROJECT=aiw bash "$HELPER" "${@:2}" 2>&1
}

# ── a PDF goes to AFOS: no Windows launch, the request names the file, the session and the owner's words ─────────────────
: > "$_ps_log"; : > "$_tmp/afos-ordered.jsonl"
_pdf="$(_mk 'paper one.pdf')"
_out="$(_live "$_AFOS" --ordered "show me the paper" "$_pdf")"
if printf '%s' "$_out" | grep -q "AFOS shows $_pdf (web in chatw-1)"; then
    pass "CFG-1474: a PDF is handed to AFOS and the line says where it landed"
else
    fail "CFG-1474: a PDF should land in AFOS, got: $_out"
fi
if [ ! -s "$_ps_log" ]; then pass "CFG-1474: nothing is launched on Windows when AFOS took it"; else fail "CFG-1474: Windows launch happened although AFOS took it: $(cat "$_ps_log")"; fi
_r="$(_last_req)"
if [ "$(printf '%s' "$_r" | _req_field '["path"]')" = "/api/opens" ] && [ "$(printf '%s' "$_r" | _req_field '["ctype"]')" = "application/json" ] \
   && [ "$(printf '%s' "$_r" | _req_field '["body"]["op"]')" = "request" ] && [ "$(printf '%s' "$_r" | _req_field '["body"]["path"]')" = "$_pdf" ] \
   && [ "$(printf '%s' "$_r" | _req_field '["body"]["project"]')" = "aiw" ] && [ "$(printf '%s' "$_r" | _req_field '["body"]["words"]')" = "show me the paper" ]; then
    pass "CFG-1474: POST /api/opens carries op, the absolute path, the session's project and the owner's words"
else
    fail "CFG-1474: the request to AFOS is wrong: $_r"
fi
if [ -s "$_tmp/afos-ordered.jsonl" ]; then pass "CFG-1474: an ordered open AFOS took is still logged for the Documents widget"; else fail "CFG-1474: the ordered log stayed empty"; fi

# ── AFOS refuses (no page open): today's behaviour, and the reason is said ──────────────────────────────────────────────────
printf '{"ok": false, "error": "no AFOS page is open"}' > "$_afos_answer"
if [ -d /mnt/c ]; then
    : > "$_ps_log"
    _out="$(_live "$_AFOS" --ordered "open the picture for me" "$(_mk refused.png)")"   # CFG-1753: only an ordered open falls back
    if grep -q "Start-Process 'chrome.exe'" "$_ps_log" && printf '%s' "$_out" | grep -q "no AFOS page is open"; then
        pass "CFG-1474: AFOS declining falls back to the Windows launch and says why"
    else
        fail "CFG-1474: fallback after a refusal wrong — ps: $(cat "$_ps_log") out: $_out"
    fi
else
    echo "  SKIP the Windows fallback launch: no /mnt/c on this host"
fi

# ── AFOS not running: today's behaviour, fast ───────────────────────────────────────────────────────────────────────────────
_closed="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
: > "$_ps_log"
_t0=$(date +%s); _out="$(_live "http://127.0.0.1:$_closed" "$(_mk silent.png)")"; _t1=$(date +%s)
# CFG-1753 (the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me") and the
# user 20:4x: "wingchun just opened a textfile in notepad instead of scratchpad stealing focus from my game": AFOS not answering
# is said — never a silent fall-through; Q-1753-NOAFOS ("Open it where AFOS is absent"): AFOS absent, the desktop app as before
if [ $((_t1 - _t0)) -le 5 ] && printf '%s' "$_out" | grep -q "AFOS did not answer (not running at http://127.0.0.1:$_closed" \
   && printf '%s' "$_out" | grep -q "launched chrome.exe"; then
    pass "CFG-1474: AFOS not answering → today's behaviour within $((_t1 - _t0)) s, and the reason is said (CFG-1753)"
else
    fail "CFG-1474: a dead AFOS port took $((_t1 - _t0)) s, stayed silent or did not launch: $_out ps: $(cat "$_ps_log")"
fi

# ── a text file is a scratchpad (CFG-1214, UN-087): AFOS first, as the web rows; it says where the tab landed, Notepad stays shut ──
printf '{"ok": true, "kind": "text", "place": "chatw-1"}' > "$_afos_answer"
: > "$_ps_log"
_md="$(_mk notes.md)"
_out="$(_live "$_AFOS" --ordered "have a look at the plan" "$_md")"
_r="$(_last_req)"
if printf '%s' "$_out" | grep -q "AFOS shows $_md (text in chatw-1)" && [ ! -s "$_ps_log" ] \
   && [ "$(printf '%s' "$_r" | _req_field '["body"]["path"]')" = "$_md" ] && [ "$(printf '%s' "$_r" | _req_field '["body"]["project"]')" = "aiw" ] \
   && [ "$(printf '%s' "$_r" | _req_field '["body"]["words"]')" = "have a look at the plan" ]; then
    pass "CFG-1214: a text file is handed to AFOS as a scratchpad — the line names its place, nothing launched on Windows"
else
    fail "CFG-1214: a text file should land in AFOS as a scratchpad — out: $_out ps: $(cat "$_ps_log") req: $_r"
fi
# AFOS refuses it (too large, not UTF-8, no page open): Notepad as today, and the reason is said. The PowerShell stub logs the
# launch only where `env -C /mnt/c` can run (WSL); elsewhere the script's own launch line is the proof, as the chrome fallback above.
_notepad_launched() { { [ ! -d /mnt/c ] || grep -q "Start-Process 'notepad.exe'" "$_ps_log"; } && printf '%s' "$1" | grep -q "launched notepad.exe"; }
printf '{"ok": false, "error": "larger than 2 MiB: too large for a scratchpad"}' > "$_afos_answer"
# CFG-1753 slice 3, the user 2026-12-24 21:48: "when afos is on, text files are opened in scratchpads, no more notepad": AFOS
# answering at all — a decline included, "no AFOS page is open" too — means AFOS is on, so a text file it does not take is never
# Notepad, ordered or not: the path and the reason
_no_notepad() { [ ! -s "$_ps_log" ] && ! printf '%s' "$1" | grep -q "launched" && printf '%s' "$1" | grep -qF "$2"; }
for _ans in '{"ok": false, "error": "larger than 2 MiB: too large for a scratchpad"}' '{"ok": false, "error": "no AFOS page is open"}'; do
    printf '%s' "$_ans" > "$_afos_answer"
    for _words in "" "open my notes for me"; do
        : > "$_ps_log"
        _out="$(_live "$_AFOS" ${_words:+--ordered "$_words"} "$_md")"
        _why="$(printf '%s' "$_ans" | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"])')"
        if _no_notepad "$_out" "$_md" && printf '%s' "$_out" | grep -qF "AFOS declined ($_why) — printing the path"; then
            pass "CFG-1753: AFOS on and declining a text file (${_why%%:*}, ${_words:-unordered}) → no Notepad, the path and why"
        else
            fail "CFG-1753: AFOS on, a declined text file (${_why%%:*}, ${_words:-unordered}) reached Notepad or was silent — out: $_out ps: $(cat "$_ps_log")"
        fi
    done
done
# a web file AFOS declines still falls back to its desktop app (only text files are held to the scratchpad)
printf '{"ok": false, "error": "no AFOS page is open"}' > "$_afos_answer"
_out="$(_live "$_AFOS" "$(_mk declined-web.png)")"
if printf '%s' "$_out" | grep -q "AFOS declined (no AFOS page is open) — opening here" && printf '%s' "$_out" | grep -q "launched chrome.exe"; then
    pass "CFG-1753: a web file AFOS declines still opens in its desktop app (Q-1753-NOAFOS)"
else
    fail "CFG-1753: a declined web file should still fall back — out: $_out"
fi
printf '{"ok": false, "error": "larger than 2 MiB: too large for a scratchpad"}' > "$_afos_answer"
# AFOS not running: an ordered open is Notepad, and the line says AFOS did not answer (never silent)
: > "$_ps_log"
_out="$(_live "http://127.0.0.1:1" --ordered "open my notes for me" "$_md")"
if _notepad_launched "$_out" && printf '%s' "$_out" | grep -q "AFOS did not answer"; then
    pass "CFG-1753: an ordered text file with no AFOS answering opens in Notepad and says AFOS did not answer"
else
    fail "CFG-1753: a dead AFOS should leave an ordered Notepad open, said — out: $_out ps: $(cat "$_ps_log")"
fi
: > "$_ps_log"
_out="$(_live "http://127.0.0.1:1" "$_md")"
if _notepad_launched "$_out" && printf '%s' "$_out" | grep -q "AFOS did not answer"; then
    pass "CFG-1214: a text file with no AFOS answering opens in Notepad, and the line says AFOS did not answer (CFG-1753)"
else
    fail "CFG-1214: a dead AFOS should leave the Notepad row as it was, said — out: $_out ps: $(cat "$_ps_log")"
fi
# no AFOS configured at all (OPEN_FILE_AFOS_URL empty): said too, never a silent fall-through
: > "$_ps_log"
_out="$(_live "" "$_md")"
if _notepad_launched "$_out" && printf '%s' "$_out" | grep -q "no AFOS to ask"; then
    pass "CFG-1753: no AFOS configured → said, and the text file opens in Notepad"
else
    fail "CFG-1753: an empty AFOS URL fell through silently or did not launch — out: $_out ps: $(cat "$_ps_log")"
fi
# a dry run asks no AFOS and still names Notepad for the text row (the DRY checks above rely on it)
_n="$(wc -l < "$_afos_log")"
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl OPEN_FILE_AFOS_URL="$_AFOS" bash "$HELPER" "$_md" 2>&1)"
if [ "$(wc -l < "$_afos_log")" -eq "$_n" ] && printf '%s' "$_out" | grep -q "would open with notepad"; then
    pass "CFG-1214: a dry run never asks AFOS about a text file"
else
    fail "CFG-1214: a dry run asked AFOS or lost the Notepad row: $_out"
fi

# ── an office document is asked with its Windows path; a refusal leaves today's path-only answer ─────────────────────────
printf '{"ok": true, "kind": "office", "place": "chat"}' > "$_afos_answer"
_docx="$(_mk 'Angebot.docx')"
_out="$(_live "$_AFOS" "$_docx")"
_r="$(_last_req)"
if printf '%s' "$_out" | grep -q "AFOS has $_docx as a background tab (office in chat)" &&[ "$(printf '%s' "$_r" | _req_field '["body"]["win"]')" = 'C:\stage\Angebot.docx' ]; then
    pass "CFG-1474: an office document goes to AFOS with its Windows path"
else
    fail "CFG-1474: office hand-off wrong — out: $_out req: $_r"
fi
# CFG-1474 follow-up (Q-1474-TAB "The opening session's tab"): a document docks in the chat widget of the session that opened it,
# so the request names that session like any other, the staged copy goes as `win`, and the line says the widget AFOS chose
printf '{"ok": true, "kind": "office", "place": "chatw-2"}' > "$_afos_answer"
rm -f "$_tmp/afos-stage/Angebot.docx"
_out="$(_live "$_AFOS" "$_docx")"
_r="$(_last_req)"
if printf '%s' "$_out" | grep -q "AFOS has $_docx as a background tab (office in chatw-2)" &&[ "$(printf '%s' "$_r" | _req_field '["body"]["project"]')" = "aiw" ] \
   && [ "$(printf '%s' "$_r" | _req_field '["body"]["win"]')" = 'C:\stage\Angebot.docx' ] && [ -f "$_tmp/afos-stage/Angebot.docx" ]; then
    pass "CFG-1474: an office document names the opening session, goes as its staged copy, and the line names its chat widget"
else
    fail "CFG-1474: office hand-off to the session's widget wrong — out: $_out req: $_r"
fi
# a Draw file is an office document too ("+" › Office document includes Draw, CFG-1469): AFOS docks it like the others
printf '{"ok": true, "kind": "office", "place": "chat"}' > "$_afos_answer"
_odg="$(_mk 'Skizze.odg')"
_out="$(_live "$_AFOS" "$_odg")"
_r="$(_last_req)"
if printf '%s' "$_out" | grep -q "AFOS has $_odg as a background tab (office in chat)" &&[ "$(printf '%s' "$_r" | _req_field '["body"]["win"]')" = 'C:\stage\Skizze.odg' ]; then
    pass "CFG-1474: a Draw file (.odg) goes to AFOS with its Windows path, like a Writer file"
else
    fail "CFG-1474: a .odg should go to AFOS as an office document — out: $_out req: $_r"
fi
printf '{"ok": false, "error": "no LibreOffice helper here"}' > "$_afos_answer"
_out="$(_live "$_AFOS" "$_docx")"
if printf '%s' "$_out" | grep -q "path-only" && printf '%s' "$_out" | grep -q "AFOS declined (no LibreOffice helper here) — printing the path" \
   && ! printf '%s' "$_out" | grep -q "opening here"; then
    pass "CFG-1474: a refused office document degrades to the path, as today"
else
    fail "CFG-1474: refused office document should be path-only: $_out"
fi

# ── an http(s) address is a row of its own: AFOS first, else the browser; headless prints it; dry never asks ──────────────
printf '{"ok": true, "kind": "web", "place": "chat"}' > "$_afos_answer"
_url="https://example.org/paper?x=1"
_out="$(_live "$_AFOS" "$_url")"
if printf '%s' "$_out" | grep -q "AFOS has $_url as a background tab (web in chat)" &&[ "$(_last_req | _req_field '["body"]["url"]')" = "$_url" ]; then
    pass "CFG-1474: an address is handed to AFOS as a url"
else
    fail "CFG-1474: address hand-off wrong: $_out / $(_last_req)"
fi
if [ -d /mnt/c ]; then
    : > "$_ps_log"
    _out="$(_live "http://127.0.0.1:$_closed" "$_url")"
    if grep -qF "Start-Process '$_url'" "$_ps_log" && printf '%s' "$_out" | grep -q "launched"; then
        pass "CFG-1474: without AFOS an address opens in the Windows default browser, and says so"
    else
        fail "CFG-1474: address fallback wrong — ps: $(cat "$_ps_log") out: $_out"
    fi
fi
# CFG-1753: an address with AFOS not answering — the reason is said before the browser fallback, never silence
_out="$(_live "http://127.0.0.1:$_closed" "$_url")"
if printf '%s' "$_out" | grep -q "AFOS did not answer (not running at http://127.0.0.1:$_closed"; then
    pass "CFG-1753: an address with AFOS not answering says so before the browser fallback"
else
    fail "CFG-1753: an address with a dead AFOS fell back silently — out: $_out"
fi
# a folder opens in the file manager, ordered or not (Q-1753-NOAFOS: AFOS does not show folders)
mkdir -p "$_tmp/handoff dir"
for _words in "" "open the folder for me"; do
    _out="$(_live "$_AFOS" ${_words:+--ordered "$_words"} "$_tmp/handoff dir")"
    if printf '%s' "$_out" | grep -q "launched <default app> -> $_tmp/handoff dir"; then
        pass "CFG-1753: a folder opens in the file manager (${_words:-unordered})"
    else
        fail "CFG-1753: a folder should launch (${_words:-unordered}) — out: $_out"
    fi
done
_n="$(wc -l < "$_afos_log")"
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl OPEN_FILE_AFOS_URL="$_AFOS" bash "$HELPER" "$_url" 2>&1)"
if printf '%s' "$_out" | grep -q "would open with browser: $_url" && [ "$(wc -l < "$_afos_log")" -eq "$_n" ]; then
    pass "CFG-1474: a dry run names the browser for an address and asks no AFOS"
else
    fail "CFG-1474: dry address run wrong: $_out"
fi
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl OPEN_FILE_AFOS_URL="$_AFOS" bash "$HELPER" "$(_mk dryafos.pdf)" 2>&1)"
if printf '%s' "$_out" | grep -q "would open with chrome" && [ "$(wc -l < "$_afos_log")" -eq "$_n" ]; then
    pass "CFG-1474: a dry run of a file asks no AFOS either (it would open a tab)"
else
    fail "CFG-1474: dry file run asked AFOS or changed its line: $_out"
fi
_out="$(OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=headless bash "$HELPER" "$_url" 2>&1)"
if printf '%s' "$_out" | grep -q "path-only" && printf '%s' "$_out" | grep -qF "$_url"; then
    pass "CFG-1474: a headless box prints the address with the reason"
else
    fail "CFG-1474: headless address handling wrong: $_out"
fi
if OPEN_FILE_DRY=1 OPEN_FILE_MACHINE=wsl bash "$HELPER" "ftp://example.org/x" >/dev/null 2>&1; then
    fail "CFG-1474: only http(s) addresses are addresses — ftp:// should be refused like a missing file"
else
    pass "CFG-1474: a non-http(s) scheme is refused like a missing file"
fi
if [ -d /mnt/c ]; then
    : > "$_ps_log"
    _out="$(_live "http://127.0.0.1:$_closed" "https://example.org/it's" )"
    if [ ! -s "$_ps_log" ] && printf '%s' "$_out" | grep -qi "not a clean"; then
        pass "CFG-1474: an address that would break the PowerShell line is refused, never launched"
    else
        fail "CFG-1474: a quote in an address reached PowerShell: $(cat "$_ps_log") $_out"
    fi
fi

# ── a headless box with AFOS on it (the Z8, CFG-1689): PDFs and addresses go to AFOS first, office files and folders do not ──
# The user 2026-12-22 20:54: "i need local and remote pdfs opening on the afos browser". AFOS runs on the headless server, so a
# session there must hand it the file — before, a headless machine printed the path and never asked AFOS.
_live_headless() {   # <afos-url> <args…> → stdout+stderr of a live headless run
    OPEN_FILE_MACHINE=headless OPEN_FILE_ORDERED_LOG="$_tmp/afos-ordered.jsonl" OPEN_FILE_AFOS_URL="$1" \
        OPEN_FILE_SESSION_PROJECT=aiw bash "$HELPER" "${@:2}" 2>&1
}
printf '{"ok": true, "kind": "web", "place": "chat"}' > "$_afos_answer"
_hpdf="$(_mk 'headless paper.pdf')"
_out="$(_live_headless "$_AFOS" --ordered "open the pdf" "$_hpdf")"
if printf '%s' "$_out" | grep -q "AFOS shows $_hpdf (web in chat)" && [ "$(_last_req | _req_field '["body"]["path"]')" = "$_hpdf" ]; then
    pass "CFG-1689: on a headless box a PDF is handed to AFOS"
else
    fail "CFG-1689: headless PDF should go to AFOS, got: $_out / $(_last_req)"
fi
_out="$(_live_headless "$_AFOS" "https://example.org/remote.pdf")"
if printf '%s' "$_out" | grep -q "AFOS has https://example.org/remote.pdf as a background tab (web in chat)"; then
    pass "CFG-1689: on a headless box an address (a remote PDF) is handed to AFOS"
else
    fail "CFG-1689: headless address should go to AFOS, got: $_out"
fi
_n="$(wc -l < "$_afos_log")"
_out="$(_live_headless "$_AFOS" "$(_mk 'headless letter.docx')")"
if [ "$(wc -l < "$_afos_log")" -eq "$_n" ] && printf '%s' "$_out" | grep -q "path-only"; then
    pass "CFG-1689: an office file on a headless box is not offered to AFOS (its LibreOffice is the PC's) — path-only"
else
    fail "CFG-1689: headless office file wrong: $_out"
fi
# CFG-1214 on a headless box: a text file is a scratchpad there too — the AFOS server on this machine reads and writes it
printf '{"ok": true, "kind": "text", "place": "chat"}' > "$_afos_answer"
_htxt="$(_mk 'headless notes.md')"
_out="$(_live_headless "$_AFOS" "$_htxt")"
if printf '%s' "$_out" | grep -q "AFOS has $_htxt as a background tab (text in chat)" &&[ "$(_last_req | _req_field '["body"]["path"]')" = "$_htxt" ]; then
    pass "CFG-1214: on a headless box a text file is handed to AFOS (a scratchpad)"
else
    fail "CFG-1214: headless text file should go to AFOS, got: $_out / $(_last_req)"
fi
printf '{"ok": true, "kind": "web", "place": "chat"}' > "$_afos_answer"
_out="$(_live_headless "http://127.0.0.1:$_closed" "$(_mk 'no afos.pdf')")"
if printf '%s' "$_out" | grep -q "path-only" && printf '%s' "$_out" | grep -qF "no afos.pdf" \
   && printf '%s' "$_out" | grep -q "AFOS did not answer (.*) — printing the path" && ! printf '%s' "$_out" | grep -q "opening here"; then
    pass "CFG-1689: a headless box without AFOS still prints the path and the reason"
else
    fail "CFG-1689: headless without AFOS wrong: $_out"
fi

# ── the opening session: the claude process above this shell, its project from its own session record ───────────────────
_proc="$_tmp/proc"; _cc="$_tmp/cc"
mkdir -p "$_proc/100" "$_proc/200" "$_proc/300" "$_proc/400" "$_cc/sessions"
printf '%s\n' "100 (claude) S 1 100 100 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 1 0 0" > "$_proc/100/stat"; printf 'claude\n' > "$_proc/100/comm"
printf '/home/u/.local/bin/claude\0--resume\0' > "$_proc/100/cmdline"
printf '%s\n' "200 (bash) S 100 200 100 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 1 0 0" > "$_proc/200/stat"; printf 'bash\n' > "$_proc/200/comm"
printf '/bin/bash\0' > "$_proc/200/cmdline"
printf '%s\n' "300 (bash) S 1 300 300 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 1 0 0" > "$_proc/300/stat"; printf 'bash\n' > "$_proc/300/comm"
printf '%s\n' "400 (bash) S 100 400 100 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 1 0 0" > "$_proc/400/stat"; printf 'bash\n' > "$_proc/400/comm"
printf '{"pid": 100, "cwd": "/home/u/alpha/.claude/worktrees/b77", "status": "busy"}' > "$_cc/sessions/100.json"
_project() {   # <start pid> [cc dir] → the project open-file.sh names for that shell
    PATH="$_stub_bin:$PATH" OPEN_FILE_MACHINE=wsl OPEN_FILE_WIN_STAGE="$_tmp/afos-stage" OPEN_FILE_AFOS_URL="$_AFOS" \
        OPEN_FILE_PROC="$_proc" OPEN_FILE_START_PID="$1" OPEN_FILE_CC_DIR="${2:-$_cc}" bash "$HELPER" "$(_mk proj.png)" >/dev/null 2>&1
    _last_req | _req_field '["body"].get("project", "")'
}
printf '{"ok": true, "kind": "web", "place": "chat"}' > "$_afos_answer"
if [ "$(_project 200)" = "alpha" ]; then
    pass "CFG-1474: the session's project comes from the claude above the shell — its record's cwd, a worktree counted as its project"
else
    fail "CFG-1474: project from the record wrong: $(_project 200)"
fi
ln -s /home/u/beta "$_proc/100/cwd"
if [ "$(_project 400 "$_tmp/no-such-cc")" = "beta" ]; then
    pass "CFG-1474: without a record the claude's working directory names the project"
else
    fail "CFG-1474: project from /proc cwd wrong: $(_project 400 "$_tmp/no-such-cc")"
fi
if [ "$(_project 300)" = "" ]; then
    pass "CFG-1474: a plain shell (no claude above it) names no project — AFOS takes the primary chat widget"
else
    fail "CFG-1474: a plain shell should name no project, got: $(_project 300)"
fi

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1648: AFOS on another machine (S1: :8431 is the forward to the Z8's AFOS)
# ══════════════════════════════════════════════════════════════════════════════
# The Z8's AFOS checks the path on the Z8: a WSL file is "no such file" there (HTTP 400). open-file.sh then copies the file to
# the machine AFOS names (GET /api/here) with the AFOS `put` verb over that machine's key (~/.config/afos/machines.json), asks
# again with the path there, and says so; every refusal — a 400 included — gets its "AFOS declined" line.
echo "=== open-file.sh: AFOS on another machine (CFG-1648) ==="
_r_log="$_tmp/remote-afos.jsonl"; : > "$_r_log"
_r_port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 - "$_r_port" "$_r_log" <<'PY' &
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
port, log = int(sys.argv[1]), sys.argv[2]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, d):
        data = json.dumps(d).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
        self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        self._send(200, {"machine": "z8"} if self.path == "/api/here" else {"error": "not found"})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        with open(log, "a") as fh: fh.write(json.dumps(body) + "\n")
        p = str(body.get("path", ""))
        if p.startswith("/z8/inbox/") and p.endswith(".md"):   # CFG-1753: a scratchpad open on the Z8 that answers slowly
            import time
            time.sleep(12 if "stall" in p else 5)
            self._send(200, {"ok": True, "kind": "text", "place": "chatw-2"})
        elif p.startswith("/z8/inbox/"):
            self._send(200, {"ok": True, "kind": "web", "place": "chatw-2"})
        else:
            self._send(400, {"ok": False, "error": "no such file"})
HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
_r_pid=$!
trap 'kill "$_afos_pid" "$_r_pid" 2>/dev/null; rm -rf "$_tmp"' EXIT
for _i in 1 2 3 4 5 6 7 8 9 10; do python3 -c "import socket; socket.create_connection(('127.0.0.1', $_r_port), 1).close()" 2>/dev/null && break; sleep 0.3; done
_RAFOS="http://127.0.0.1:$_r_port"
# the machines config and the hop stand-in: records "<machine> <verb>" and the body, answers as afos-remote.sh's put does
_mcfg="$_tmp/machines.json"; _hop="$_tmp/hop.sh"; _hop_log="$_tmp/hop.log"
printf '{"this": "wsl", "machines": [{"id": "wsl", "label": "WSL", "pc": true}, {"id": "z8", "label": "Z8", "host": "z8-afos", "user": "jeltz"}]}' > "$_mcfg"
cat > "$_hop" <<EOF
#!/usr/bin/env bash
body=\$(cat); printf '%s %s %s\n' "\$1" "\$2" "\$(printf '%s' "\$body" | python3 -c 'import json,sys,base64; d=json.load(sys.stdin); print(d["name"], len(base64.b64decode(d["data"])))')" >> "$_hop_log"
[[ -f "$_hop.down" ]] && { echo "ssh: connect to host z8-afos: No route to host" >&2; exit 255; }
printf '{"ok": true, "path": "/z8/inbox/2026-12-22/ab12-%s", "size": 3}\n' "\$(printf '%s' "\$body" | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])')"
EOF
chmod +x "$_hop"
_rlive() { OPEN_FILE_AFOS_MACHINES="$_mcfg" OPEN_FILE_AFOS_HOP="$_hop" _live "$@"; }

: > "$_ps_log"; : > "$_hop_log"
_rpdf="$(_mk 'remote paper.pdf')"
_out="$(_rlive "$_RAFOS" "$_rpdf")"
if printf '%s' "$_out" | grep -q "copied to z8 for AFOS" && printf '%s' "$_out" | grep -q "AFOS has .* as a background tab (web in chatw-2)"; then
    pass "CFG-1648: a WSL file the Z8's AFOS cannot see is copied there with put and shown"
else
    fail "CFG-1648: copy-and-show wrong: $_out (hop: $(cat "$_hop_log"))"
fi
if grep -q "^z8 put remote paper.pdf " "$_hop_log"; then pass "CFG-1648: the hop names the machine, the put verb and the file's name"; else fail "CFG-1648: hop log: $(cat "$_hop_log")"; fi
if [ ! -s "$_ps_log" ]; then pass "CFG-1648: nothing launched on Windows when the remote AFOS took it"; else fail "CFG-1648: Windows launch happened: $(cat "$_ps_log")"; fi
if [ "$(tail -1 "$_r_log" | _req_field '["path"]')" = "/z8/inbox/2026-12-22/ab12-remote paper.pdf" ]; then
    pass "CFG-1648: the second ask names the path on the Z8"
else
    fail "CFG-1648: second ask: $(tail -1 "$_r_log")"
fi

: > "$_hop.down"; : > "$_hop_log"
_out="$(_rlive "$_RAFOS" "$(_mk unreachable.pdf)")"
if printf '%s' "$_out" | grep -q "AFOS declined (no such file; .*could not be copied to z8" ; then
    pass "CFG-1648: the machine unreachable → one AFOS declined line naming both reasons"
else
    fail "CFG-1648: unreachable case: $_out"
fi
rm -f "$_hop.down"

_out="$(OPEN_FILE_AFOS_MACHINES="$_tmp/none.json" OPEN_FILE_AFOS_HOP="$_hop" _live "$_RAFOS" "$(_mk noconfig.pdf)")"
if printf '%s' "$_out" | grep -q "AFOS declined (no such file"; then
    pass "CFG-1648: a 400 refusal is said as AFOS declined, never silently (no machines config: no copy)"
else
    fail "CFG-1648: a 400 left no declined line: $_out"
fi

# CFG-1753, the user 2026-12-24 20:4x: "wingchun just opened a textfile in notepad instead of scratchpad stealing focus from my
# game" — a WSL .md opened without --ordered while AFOS ran on the Z8: copied there, then the second ask got no answer within its
# 3 s, which was silent (rc 2), and Notepad was launched. Now the ask after a copy waits longer, and no answer is said, never Notepad.
: > "$_ps_log"; : > "$_hop_log"
_rmd="$(_mk 'wc2-questions.md')"
_out="$(HTTPS_PROXY= _rlive "$_RAFOS" "$_rmd")"
if printf '%s' "$_out" | grep -q "copied to z8 for AFOS" && printf '%s' "$_out" | grep -q "AFOS has $_rmd as a background tab (text in chatw-2)" \
   && [ ! -s "$_ps_log" ] && ! printf '%s' "$_out" | grep -q "launched"; then
    pass "CFG-1753: a WSL text file copied to the Z8 lands as a scratchpad although the Z8 took 5 s to answer"
else
    fail "CFG-1753: the slow remote scratchpad open fell through — out: $_out ps: $(cat "$_ps_log")"
fi
: > "$_ps_log"
_smd="$(_mk 'stall-notes.md')"
_t0=$(date +%s); _out="$(_rlive "$_RAFOS" "$_smd")"; _t1=$(date +%s)
# it answered the first ask, so AFOS is on (slice 3, "no more notepad"): no Notepad — the path and the reason
if printf '%s' "$_out" | grep -q "AFOS did not answer (.*copied to z8.*) — printing the path" && _no_notepad "$_out" "$_smd" && [ $((_t1 - _t0)) -le 15 ]; then
    pass "CFG-1753: the Z8 never answering after the copy is said ($((_t1 - _t0)) s); AFOS is on, so no Notepad"
else
    fail "CFG-1753: a stalled remote ask was silent, slow ($((_t1 - _t0)) s) or reached Notepad — out: $_out ps: $(cat "$_ps_log")"
fi
sleep 3   # the fake still sleeps on the stalled request; let it finish before the next test asks

# slice 3: "AFOS is on" when its first ask gets no answer in time but a quick probe of the same AFOS (GET /api/here) does — a
# busy AFOS: no Notepad for a text file; a web file still opens in its desktop app
_s_port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 - "$_s_port" <<'PY' &
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        data = json.dumps({"machine": "wsl"}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
        self.end_headers(); self.wfile.write(data)
    def do_POST(self):
        time.sleep(6)
        self.send_response(204); self.end_headers()
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
_s_pid=$!
trap 'kill "$_afos_pid" "$_r_pid" "$_s_pid" 2>/dev/null; rm -rf "$_tmp"' EXIT
for _i in 1 2 3 4 5 6 7 8 9 10; do python3 -c "import socket; socket.create_connection(('127.0.0.1', $_s_port), 1).close()" 2>/dev/null && break; sleep 0.3; done
: > "$_ps_log"
_out="$(_live "http://127.0.0.1:$_s_port" "$_md")"
if printf '%s' "$_out" | grep -q "AFOS did not answer (no answer within 3 s.*) — printing the path" && _no_notepad "$_out" "$_md"; then
    pass "CFG-1753: a busy AFOS (no answer, the probe answers) is on — a text file gets no Notepad, the path and why"
else
    fail "CFG-1753: a busy AFOS let a text file reach Notepad or was silent — out: $_out ps: $(cat "$_ps_log")"
fi
_out="$(_live "http://127.0.0.1:$_s_port" "$(_mk busy-web.png)")"
if printf '%s' "$_out" | grep -q "AFOS did not answer (.*) — opening here" && printf '%s' "$_out" | grep -q "launched chrome.exe"; then
    pass "CFG-1753: a busy AFOS leaves a web file's desktop fallback as it was"
else
    fail "CFG-1753: a busy AFOS changed the web fallback — out: $_out"
fi

echo "── Summary ──"
echo "  Total:   $((PASSED + FAILED))"
echo "  Passed:  $PASSED"
[ "$FAILED" -gt 0 ] && { echo "  Failed:  $FAILED"; printf '  FAIL: %s\n' "${FAILURES[@]}"; exit 1; }
exit 0
