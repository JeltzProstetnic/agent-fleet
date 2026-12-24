#!/usr/bin/env bash
# open-file.sh — open a produced file for the user to LOOK AT (CFG-560)
#
# The user, 2026-09-10: "these image filesystem links do nothing for me, when i ask you to
# open stuff, open it." Reporting a path is not showing someone a file, and neither is
# SendUserFile — it delivers a reference and reports success, which is why it misleads.
#
# Usage:  bash open-file.sh [--ordered "<words>"] <path-or-http(s)-url> [<path-or-url> ...]
#
# AFOS first (CFG-1474; the owner, 2026-12-12: "these should always be opened within AFOS tabs
# whenever possible, not as separate browser windows on top"): while AFOS answers on its loopback
# port, a web page, PDF, image, HTML file or office document is handed to it (POST /api/opens) and
# lands in the chat widget showing the session that ran this script — else the primary chat widget
# (Q-1474-TAB) — and nothing is launched here. AFOS refusing (no page open, no paired browser, a
# kind it cannot show) or not answering within a few seconds: exactly the behaviour below. A text
# file (the Notepad row) lands in AFOS as a scratchpad tab (CFG-1214, UN-087) — see _afos_kind.
#
# CFG-1753 (the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me"): only an
# --ordered open is shown in front in AFOS; without --ordered AFOS gets it as a background tab. Q-1753-NOAFOS ("Open it where
# AFOS is absent"): when AFOS declines, does not answer or is not configured, the desktop app opens it as before, ordered or
# not. Every AFOS outcome is said; none falls through silently. Slice 3 (the user 21:48: "when afos is on, text files are
# opened in scratchpads, no more notepad"): while AFOS is on — it answered at all, or GET /api/here answers — a text file AFOS
# does not take is never Notepad, ordered or not: the path and the reason. AFOS absent: Notepad as before.
#
# Env:
#   OPEN_FILE_DRY=1        resolve and print the decision, launch nothing, ask no AFOS (tests)
#   OPEN_FILE_MACHINE=<m>  override machine detection (tests)
#   OPEN_FILE_WIN_STAGE=<dir>  Windows-native staging dir for WSL launches
#   OPEN_FILE_TEXT_EXE=<exe>   Windows editor for the notepad row (default notepad.exe)
#   OPEN_FILE_ORDERED_LOG=<path>  log file for --ordered opens (default: aos-shell state dir)
#   OPEN_FILE_AFOS_URL=<base>  the AFOS to ask first (default http://127.0.0.1:8431; empty = never ask)
#   OPEN_FILE_SESSION_PROJECT=<name>  the opening session's project (default: found from the claude
#                          process above this shell); OPEN_FILE_PROC, OPEN_FILE_START_PID and
#                          OPEN_FILE_CC_DIR replace /proc, $$ and the Claude config dir in that walk (tests)
#
# The file-type → application mapping is held as DATA, one row set per machine, so a
# new type is a table row rather than a new branch.

set -uo pipefail

# ── Machine detection ───────────────────────────────────────────────────────
# Mirrors the identity table in global/CLAUDE.md. Anything unrecognised degrades to
# path-only rather than guessing: launching a wrong GUI command on an unknown box can
# hang the calling tool call, which is a worse failure than printing a path.
# Detection is by CAPABILITY, not by hostname. Two reasons: a hostname table would put
# the fleet's machine names into a public template, and it would silently mis-handle any
# machine nobody had added a row for. Capability detection makes a new box correct by
# default, and a machine that wants explicit rows sets OPEN_FILE_MACHINE in its own file.
_detect_machine() {
    [ -n "${OPEN_FILE_MACHINE:-}" ] && { printf '%s' "$OPEN_FILE_MACHINE"; return; }
    # WSL: a Windows drive is mounted and the interop launcher is reachable.
    if [ -d /mnt/c ] && command -v powershell.exe >/dev/null 2>&1; then
        printf 'wsl'; return
    fi
    # Native Linux desktop: an actual display server is attached.
    if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
        printf 'xdg-desktop'; return
    fi
    # Headless: SSH-only boxes, servers, anything without a display.
    printf 'headless'
}

# ── Association tables ──────────────────────────────────────────────────────
# WSL rows are user-approved verbatim (2026-09-10, revised the same evening):
#   png/jpg/jpeg/gif/webp/svg/pdf/html -> Chrome
#   txt/md/log + source/config text    -> Notepad
#   everything else                    -> print the path
#
# VS Code is RETIRED here. owner decision 2026-09-10 ("no more vs code"), reaffirming the
# fleet-wide 2026-08-25 ruling ("no more vs code, notepad preferred") over the
# narrower table approved earlier the same day. Do not reintroduce a `code` row.
#
# The catch-all is a SPLIT, not a rename, and that is the load-bearing part: routing
# every unmapped extension to Notepad would open .docx/.xlsx/.zip as binary garbage.
# Text-shaped files keep the convenience; genuinely binary ones degrade to the path.
_VIEWER_EXT="png jpg jpeg gif webp svg pdf html"
_TEXT_EXT="txt md log"
# Source and config formats: plain text, so Notepad renders them correctly.
# Extensions only — a file with NO extension (Makefile, LICENSE) resolves to the path,
# because guessing that an unknown extensionless file is text is how binary reaches Notepad.
_SOURCE_EXT="py sh bash zsh json yml yaml csv tsv ts js tsx jsx toml ini cfg conf env xml sql rb go rs c h cpp hpp java php pl lua r css scss diff patch tex bib gitignore"

# _assoc <machine> <ext> -> app token (chrome|notepad|xdg) or PATH_ONLY
_assoc() {
    local machine="$1" ext="$2"
    case "$machine" in
        wsl)
            if printf '%s ' $_VIEWER_EXT | grep -qw -- "$ext"; then printf 'chrome'
            elif printf '%s ' $_TEXT_EXT | grep -qw -- "$ext"; then printf 'notepad'
            elif printf '%s ' $_SOURCE_EXT | grep -qw -- "$ext"; then printf 'notepad'
            else printf 'PATH_ONLY'; fi
            ;;
        xdg-desktop)
            # Native Linux desktop. Per-extension rows are not individually approved, so
            # this defers to the desktop's own handler rather than inventing a mapping —
            # xdg-open is at least the user's own configured choice.
            printf 'xdg'
            ;;
        *)
            # Headless, or a machine class with no rows defined. Per the user's scoping these
            # degrade to printing the path with a stated reason.
            printf 'PATH_ONLY'
            ;;
    esac
}

_reason_for() {
    case "$1" in
        headless) printf 'no display server on this machine (SSH-only or server)' ;;
        *)        printf 'no GUI associations defined for this machine class' ;;
    esac
}

# ── WSL launch ──────────────────────────────────────────────────────────────
# Three traps, all from knowledge/wsl-known-issues.md (formerly machines/wsl.md). A rewrite that drops any of them appears to
# work and then hangs the tool call or leaks PowerShell processes:
#
#   1. `cmd.exe /c start` BLOCKS the calling Bash tool call — WSL's Win32 interop waits
#      on the entire detached process tree. Start-Process detaches properly and the
#      launched process survives the tool-call boundary (measured 2026-08-27:
#      a CC-launched overlay lived 17 minutes past the call and rendered on screen).
#   2. A `\\wsl.localhost\...` UNC path spawns zombie PowerShells — the 2026-03-10
#      lockout, 9 PowerShell + 3 cmd zombies froze the Windows session. So anything
#      not already under /mnt is copied to a Windows-native staging dir first.
#   3. Windows executables must be invoked from a /mnt cwd or the unc-path-guard
#      refuses them.
_win_stage() {
    local src="$1" stage base
    case "$src" in
        /mnt/*) printf '%s' "$src"; return 0 ;;   # already Windows-native
    esac
    # Deliberately username-free so this file is byte-identical in the public template.
    # Override with OPEN_FILE_WIN_STAGE if a machine wants its own staging directory.
    stage="${OPEN_FILE_WIN_STAGE:-/mnt/c/temp/cc-open}"
    mkdir -p "$stage" 2>/dev/null || return 1
    base="$(basename "$src")"
    if [ -d "$src" ]; then
        # A hand-off folder (CFG-784): replace any earlier staged copy of the same folder.
        rm -rf "${stage:?}/$base" 2>/dev/null
        cp -rf "$src" "$stage/$base" 2>/dev/null || return 1
    else
        cp -f "$src" "$stage/$base" 2>/dev/null || return 1
    fi
    printf '%s' "$stage/$base"
}

# Build the PowerShell -Command string for a Windows launch.
#
# Factored out so it can be ASSERTED WITHOUT LAUNCHING ANYTHING: the defect this exists to
# prevent (CFG-681) was found because two calls put 16 Chrome tabs on the user's desktop, so a
# test that launches is the one thing a test here must never do.
#
# The bug: `-ArgumentList '$win'` hands PowerShell ONE string, which it passes through as
# the raw command line — Chrome then re-splits it on spaces and opens every token as a URL.
# "200 Software Project Assignment — AI First PDP.pdf" is 8 tokens, hence 8 tabs per call.
# Embedded double quotes make Windows' command-line parser see exactly one argument.
#
# The no-exe form is NOT affected and must stay as it is: there the path is the -FilePath
# positional as a single-quoted PowerShell string, which already handles spaces.
_win_launch_cmd() {  # <exe|""> <windows-path>
    local _exe="$1" _win="$2"
    if [ -n "$_exe" ]; then
        printf "Start-Process '%s' -ArgumentList '\"%s\"'" "$_exe" "$_win"
    else
        printf "Start-Process '%s'" "$_win"
    fi
}

_launch_wsl() {
    local app="$1" path="$2" staged win

    # No `code` branch: VS Code was retired fleet-wide by the user on 2026-09-10. Every
    # remaining app is a Windows executable, so all of them go through staging.
    staged="$(_win_stage "$path")" || { echo "open-file: could not stage $path" >&2; return 1; }
    win="$(wslpath -w "$staged" 2>/dev/null)" || { echo "open-file: wslpath failed for $staged" >&2; return 1; }

    local exe
    case "$app" in
        chrome)  exe='chrome.exe' ;;
        notepad) exe="${OPEN_FILE_TEXT_EXE:-notepad.exe}" ;;  # editor is per-machine preference; set it in a machine overlay
        *)       exe='' ;;
    esac

    if [ -n "$exe" ]; then
        env -C /mnt/c powershell.exe -NoProfile -Command "$(_win_launch_cmd "$exe" "$win")" >/dev/null 2>&1 \
        || env -C /mnt/c powershell.exe -NoProfile -Command "$(_win_launch_cmd "" "$win")" >/dev/null 2>&1
    else
        env -C /mnt/c powershell.exe -NoProfile -Command "$(_win_launch_cmd "" "$win")" >/dev/null 2>&1
    fi
    # Report it. MEASURED 2026-09-23: this path printed NOTHING on success, so a session
    # that piped the call through `tail -3`, saw nothing and could not tell whether it had
    # fired simply ran it again — 8 junk tabs became 16 on the user's desktop. A launch that
    # reports itself cannot be repeated by a caller that is guessing.
    printf 'open-file: launched %s -> %s\n' "${exe:-<default app>}" "$path"
}

# ── AFOS first (CFG-1474) ───────────────────────────────────────────────────
# What AFOS can show: the Chrome row as a docked website, these as a docked LibreOffice document
# (aos/office.py), the Notepad rows as a scratchpad tab (`text`, aos/scratchpad.py, CFG-1214).
_OFFICE_EXT="docx xlsx pptx odt ods odp odg doc xls ppt rtf"   # odg: Draw, docked like the others (AFOS "+" › Office document has it)
_AFOS_URL="${OPEN_FILE_AFOS_URL-http://127.0.0.1:8431}"   # an explicit empty value disables the ask

_afos_kind() {   # <ext> → web | office | text | "" (the row's kind, by the kind of app that shows it)
    if printf '%s ' $_VIEWER_EXT | grep -qw -- "$1"; then printf 'web'
    elif printf '%s ' $_TEXT_EXT $_SOURCE_EXT | grep -qw -- "$1"; then printf 'text'   # CFG-1214: a scratchpad tab in AFOS, Notepad when it declines
    elif printf '%s ' $_OFFICE_EXT | grep -qw -- "$1"; then printf 'office'
    fi
}

# The opening session: the nearest claude process above this shell (comm or argv[0] `claude` / `claude.exe`, as
# remote-session-lib.sh counts them), its project = the name of its working directory — from its own session record
# (<config dir>/sessions/<pid>.json, written by Claude Code; readable without ptrace), else /proc/<pid>/cwd; a `.claude/worktrees/…`
# checkout counts as its project (fleet-session.sh fs_label). A plain shell has no claude above it: nothing, and AFOS takes the
# primary chat widget.
_afos_project() {
    [ -n "${OPEN_FILE_SESSION_PROJECT:-}" ] && { printf '%s' "$OPEN_FILE_SESSION_PROJECT"; return; }
    local proc="${OPEN_FILE_PROC:-/proc}" cc="${OPEN_FILE_CC_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}" p="${OPEN_FILE_START_PID:-$$}" i s comm a0 cwd=""
    for i in $(seq 1 32); do
        [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null || return 0
        comm="$(cat "$proc/$p/comm" 2>/dev/null)"; a0="$(tr '\0' '\n' < "$proc/$p/cmdline" 2>/dev/null | head -1)"; a0="${a0##*/}"
        case "$comm" in claude|claude.exe) break ;; esac
        case "$a0" in claude|claude.exe) break ;; esac
        s="$(cat "$proc/$p/stat" 2>/dev/null)" || return 0; s="${s##*) }"; set -- $s; p="$2"
    done
    [ "$i" -lt 32 ] || return 0
    cwd="$(python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("cwd", ""))
except Exception: pass' "$cc/sessions/$p.json" 2>/dev/null)"
    [ -n "$cwd" ] || cwd="$(readlink "$proc/$p/cwd" 2>/dev/null)"
    cwd="${cwd%%/.claude/worktrees/*}"
    printf '%s' "${cwd##*/}"
}

# _afos_ask <path|""> <win|""> <url|""> → 0 and "kind place" on stdout when AFOS took it; 1 and the reason on stdout when it
# refused; 2 silently when nothing answered (not running, the PC away, slow): one python3, one request, three seconds at most —
# this script must never hang on AFOS.
_afos_ask() {
    AFOS_URL="$_AFOS_URL" python3 -I - "$1" "$2" "$3" "$(_afos_project)" "$_ORDERED_WORDS" <<'PY'
import json, os, sys, urllib.request
path, win, url, project, words = sys.argv[1:6]
body = {"op": "request", "project": project, "words": words}
if url:
    body["url"] = url
else:
    body["path"] = path
    if win:
        body["win"] = win
import base64, subprocess, urllib.error
BASE = os.environ["AFOS_URL"].rstrip("/")
def silent_why(e, timeout):   # CFG-1753: what "no answer" was — said on stdout with exit 2, never silence
    r = getattr(e, "reason", e)
    if isinstance(r, ConnectionRefusedError):
        return f"not running at {BASE} (connection refused)"
    if isinstance(r, TimeoutError) or "timed out" in str(r):
        return f"no answer within {timeout} s at {BASE}"
    if isinstance(e, ValueError):
        return f"{BASE} answered something that is not AFOS's JSON"
    return f"{BASE}: {type(r).__name__}: {str(r)[:120]}"
ANSWERED = []   # CFG-1753 slice 3: AFOS answered this run at all — it is on
def probe():   # a quick look whether AFOS runs at all while it does not answer the open (busy): any HTTP answer from /api/here
    try:
        with urllib.request.urlopen(BASE + "/api/here", timeout=2):
            return True
    except urllib.error.HTTPError:
        return True
    except Exception:   # noqa: BLE001
        return False
def ask(b, timeout=3, after=""):   # one POST /api/opens; a 4xx/5xx answer with a JSON body is AFOS refusing (CFG-1648: say it)
    req = urllib.request.Request(BASE + "/api/opens", data=json.dumps(b).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            got = json.loads(r.read() or b"{}")
            ANSWERED.append(1)
            return got
    except urllib.error.HTTPError as e:
        ANSWERED.append(1)
        try:
            return json.loads(e.read() or b"{}")
        except Exception:   # noqa: BLE001
            return {"ok": False, "error": f"HTTP {e.status}"}
    except Exception as e:   # noqa: BLE001 — not running, refused connection, slow, not JSON: the reason (CFG-1753), and
        # exit 3 when AFOS is on nonetheless (it answered earlier this run, or its probe answers), 2 when it is absent
        print(silent_why(e, timeout) + after)
        sys.exit(3 if ANSWERED or probe() else 2)
def copy_over(path):   # CFG-1648: AFOS runs on another machine (GET /api/here) → the file goes there with the AFOS put verb
    try:
        with urllib.request.urlopen(BASE + "/api/here", timeout=3) as r:
            mid = json.loads(r.read() or b"{}").get("machine")
        cfg = json.load(open(os.path.expanduser(os.environ.get("OPEN_FILE_AFOS_MACHINES") or "~/.config/afos/machines.json")))
    except Exception:   # noqa: BLE001
        return None, None, "no other machine named"
    m = next((x for x in cfg.get("machines", []) if isinstance(x, dict) and x.get("id") == mid), None)
    if not mid or mid == cfg.get("this") or not m or not m.get("host"):
        return None, None, "no other machine named"
    size = os.path.getsize(path)
    if size > 50 * 1024 * 1024:
        return mid, None, f"larger than 50 MiB, not copied to {mid}"
    payload = json.dumps({"name": os.path.basename(path), "data": base64.b64encode(open(path, "rb").read()).decode("ascii")})
    hop = os.environ.get("OPEN_FILE_AFOS_HOP")
    if hop:
        argv = [hop, mid, "put"]
    else:
        argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "IdentitiesOnly=yes"]
        argv += ["-i", os.path.expanduser(m["key"])] if m.get("key") else []
        argv += [f"{m['user']}@{m['host']}" if m.get("user") else m["host"], "put"]
    try:
        r = subprocess.run(argv, input=payload, capture_output=True, text=True, timeout=max(20, size // 200_000 + 10))
        j = json.loads((r.stdout.strip().splitlines() or ["{}"])[-1])
    except Exception:   # noqa: BLE001 — unreachable, timed out, no JSON
        return mid, None, f"could not be copied to {mid}"
    if isinstance(j, dict) and j.get("ok") and isinstance(j.get("path"), str):
        return mid, j["path"], None
    return mid, None, f"could not be copied to {mid}: {(j.get('error') if isinstance(j, dict) else None) or 'no path given'}"
a = ask(body)
if not isinstance(a, dict):
    a = {}
note = ""
if not a.get("ok") and a.get("error") == "no such file" and path and os.path.isfile(path):
    mid, there, why = copy_over(path)
    if there:
        body["path"] = there
        body.pop("win", None)
        # CFG-1753 (measured: a WSL .md on the Z8's AFOS fell to Notepad): the file is there already and the far AFOS opens a
        # scratchpad under its own lock — give that answer 10 s, not the first ask's 3, and say it when it still does not come
        a, note = ask(body, timeout=10, after=f"; the file was copied to {mid} ({there}) first"), f" {mid} {there}"
        if not isinstance(a, dict):
            a = {}
    elif why != "no other machine named":
        a = {"ok": False, "error": f"no such file; {why}"}
if a.get("ok"):
    print(f"{a.get('kind') or 'web'} {a.get('place') or 'chat'}{note}")
    sys.exit(0)
print(a.get("error") or "refused")
sys.exit(1)
PY
}

# _afos_try <kind> <abs-path|""> <win|""> <url|""> → 0 when AFOS has it (said on stdout); 1 otherwise, and every reason is said and
# kept in _AFOS_WHY (CFG-1753, the user 20:4x: "wingchun just opened a textfile in notepad instead of scratchpad stealing focus
# from my game" — an answer that never came was silent, rc 2, and the script launched Notepad). Q-1753-BG: an open he did not
# order is a background tab in AFOS, so the line says so instead of "shows".
_AFOS_WHY=""
_AFOS_THEN="opening here"   # what follows a refusal: "printing the path" where nothing is opened (headless, a PATH_ONLY row)
_AFOS_ON=0
_afos_try() {
    _AFOS_WHY=""; _AFOS_ON=0
    [ -z "${OPEN_FILE_DRY:-}" ] || return 1   # a dry run asks nothing: an ask opens a tab
    if [ -z "$_AFOS_URL" ]; then
        _AFOS_WHY="no AFOS to ask (OPEN_FILE_AFOS_URL is empty)"; printf 'open-file: %s — %s\n' "$_AFOS_WHY" "$_AFOS_THEN"; return 1
    fi
    local out rc
    out="$(_afos_ask "$2" "$3" "$4")"; rc=$?
    # CFG-1753 slice 3 (the user 21:48: "when afos is on, text files are opened in scratchpads, no more notepad"): AFOS is on when
    # it answered at all (rc 1: a decline, "no AFOS page is open" too) or its probe answered (rc 3); then a text file is never Notepad
    case "$rc" in 1|3) _AFOS_ON=1 ;; esac
    [ "$_AFOS_ON" = 1 ] && [ "$1" = "text" ] && _AFOS_THEN="printing the path — AFOS is on, a text file opens only as its scratchpad"
    case "$rc" in
        0) local kind place rest; read -r kind place rest <<< "$out"
           [ -n "$rest" ] && printf 'open-file: copied to %s for AFOS (%s)\n' "${rest%% *}" "${rest#* }"   # CFG-1648
           if [ -n "$_ORDERED_WORDS" ]; then printf 'open-file: AFOS shows %s (%s in %s)\n' "${4:-$2}" "$kind" "$place"
           else printf 'open-file: AFOS has %s as a background tab (%s in %s) — not shown: nobody asked for it to open\n' "${4:-$2}" "$kind" "$place"; fi
           return 0 ;;
        1) _AFOS_WHY="declined: ${out:-no reason given}"
           printf 'open-file: AFOS declined (%s) — %s\n' "${out:-no reason given}" "$_AFOS_THEN"; return 1 ;;
        *) _AFOS_WHY="did not answer: ${out:-no reason given (exit $rc)}"
           printf 'open-file: AFOS did not answer (%s) — %s\n' "${out:-exit $rc, no reason given}" "$_AFOS_THEN"; return 1 ;;
    esac
}

# An http(s) address (CFG-1474): AFOS first — a docked website in the opening session's chat widget — else the machine's own
# browser; a headless box prints it. The address goes into a single-quoted PowerShell string, so one that could break out of it
# (a quote, whitespace, a control character) is refused rather than launched.
_open_url() {
    local url="$1"
    case "$url" in *"'"*|*[[:space:][:cntrl:]]*) echo "open-file: not a clean http(s) address: $url" >&2; return 1 ;; esac
    if [ "$_machine" = "headless" ]; then   # CFG-1689: AFOS may run on this server (the Z8) — it shows the address; else the path
        _AFOS_THEN="printing the path"
        [ -z "${OPEN_FILE_DRY:-}" ] && _afos_try web "" "" "$url" && return 0
        echo "open-file: path-only on '$_machine' — $(_reason_for "$_machine"):"; echo "  $url"; return 0
    fi
    if [ -n "${OPEN_FILE_DRY:-}" ]; then echo "open-file: [dry] would open with browser: $url"; return 0; fi
    case "$_machine" in wsl|xdg-desktop) _AFOS_THEN="opening here" ;; *) _AFOS_THEN="printing the path" ;; esac
    _afos_try web "" "" "$url" && return 0
    case "$_machine" in
        wsl)         env -C /mnt/c powershell.exe -NoProfile -Command "$(_win_launch_cmd "" "$url")" >/dev/null 2>&1 || return 1
                     printf 'open-file: launched <default browser> -> %s\n' "$url" ;;
        xdg-desktop) xdg-open "$url" >/dev/null 2>&1 & ;;
        *)           echo "open-file: path-only on '$_machine' — $(_reason_for "$_machine"):"; echo "  $url" ;;
    esac
}

# ── Ordered-open logging (UN-059) ──────────────────────────────────────────
# When the USER orders a file opened (--ordered "their words"), the open is recorded so the
# aos-shell can distinguish it from agent-internal staging (which also lands in cc-open).
# One JSON line per file, written with python3 json.dumps so quotes and backslashes in the
# user's words are escaped correctly. The log directory must already exist — the script never
# creates it, so on machines without aos-shell this is a silent no-op.
_ORDERED_WORDS=""
# CFG-1570: the fleet repo this script lives in (<repo>/setup/scripts), not a hard-coded repo name
_ORDERED_LOG="${OPEN_FILE_ORDERED_LOG:-$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../prototypes/aos-shell/state/ordered-opens.jsonl}"

_log_ordered() {   # <abs-linux-path> <windows-path-or-empty>
    local lpath="$1" wpath="$2"
    [ -n "$_ORDERED_WORDS" ] || return 0
    local logdir; logdir="$(dirname "$_ORDERED_LOG")"
    [ -d "$logdir" ] || return 0
    python3 -I -c "
import json, sys, time
print(json.dumps({'ts': int(time.time()), 'path': sys.argv[1],
                  'win': sys.argv[2], 'words': sys.argv[3]}))
" "$lpath" "$wpath" "$_ORDERED_WORDS" >> "$_ORDERED_LOG" 2>/dev/null
}

# Predict the Windows path that _win_stage + wslpath would produce, without actually staging.
# Used in dry mode so the log records the win value a real open would have written.
_predict_win() {   # <abs-linux-path> → stdout
    local src="$1" stage base
    case "$src" in /mnt/*) ;; *) stage="${OPEN_FILE_WIN_STAGE:-/mnt/c/temp/cc-open}"; src="$stage/$(basename "$src")" ;; esac
    wslpath -w "$src" 2>/dev/null || printf ''
}

# ── Main ────────────────────────────────────────────────────────────────────
[ "$#" -ge 1 ] || { echo "usage: open-file.sh [--ordered \"<words>\"] <path-or-url> [<path-or-url> ...]" >&2; exit 2; }

# Parse --ordered before the paths. It consumes two positional args.
if [ "$1" = "--ordered" ]; then
    if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "open-file: --ordered requires a non-empty value" >&2
        exit 2
    fi
    _ORDERED_WORDS="$2"
    shift 2
    [ "$#" -ge 1 ] || { echo "usage: open-file.sh --ordered \"<words>\" <path> [<path> ...]" >&2; exit 2; }
fi

_machine="$(_detect_machine)"
_rc=0

for _path in "$@"; do
    _AFOS_WHY=""   # one path's AFOS reason never names the next one's
    # CFG-1474: an http(s) address is a row of its own — AFOS first, else the browser.
    case "$_path" in http://?*|https://?*) _open_url "$_path" || _rc=1; continue ;; esac
    # CFG-784: a directory opens in the file manager (Explorer on WSL, xdg-open on a
    # Linux desktop) — the output rule stages hand-offs in a folder and opens it.
    if [ -d "$_path" ]; then
        _abs="$(cd "$_path" && pwd)"
        if [ "$_machine" = "headless" ]; then
            echo "open-file: path-only on '$_machine' — $(_reason_for "$_machine"):"
            echo "  $_abs"
        elif [ -n "${OPEN_FILE_DRY:-}" ]; then
            echo "open-file: [dry] would open with folder: $_abs"
            _log_ordered "$_abs" "$(_predict_win "$_abs" 2>/dev/null || printf '')"
        else
            case "$_machine" in
                wsl)         _launch_wsl folder "$_abs" || _rc=1 ;;
                xdg-desktop) xdg-open "$_abs" >/dev/null 2>&1 & ;;
            esac
            _log_ordered "$_abs" "$(wslpath -w "$_abs" 2>/dev/null || printf '')"
        fi
        continue
    fi
    if [ ! -f "$_path" ]; then
        echo "open-file: no such file: $_path" >&2
        _rc=1
        continue
    fi

    _abs="$(cd "$(dirname "$_path")" && pwd)/$(basename "$_path")"
    _ext="${_path##*.}"
    # A filename with no dot leaves _ext equal to the whole name; normalise it to empty
    # so it falls through to the catch-all row instead of matching a bogus extension.
    [ "$_ext" = "$(basename "$_path")" ] && _ext=""
    _ext="$(printf '%s' "$_ext" | tr '[:upper:]' '[:lower:]')"

    _app="$(_assoc "$_machine" "$_ext")"

    # CFG-1474: AFOS first, for what it can show — a web file as a docked website (AFOS serves the file itself), an office
    # document in its document dock (LibreOffice is a Windows program: on WSL it gets the staged Windows path). Before the
    # PATH_ONLY row on purpose: office documents have no app of their own here, and AFOS is where they now open.
    _kind="$(_afos_kind "$_ext")"
    # CFG-1689: a headless server may run AFOS itself (the Z8) — its web files (PDFs, pages, images) go there too; its office
    # files do not: the docked LibreOffice is the PC's and cannot read a file on this machine. CFG-1214 (UN-087): the Notepad
    # rows (text) ask AFOS too, on both — a scratchpad tab in the session's chat widget, read and written by the AFOS server on
    # this machine; refused (too large, not UTF-8, no page), Notepad (or the path, headless) as before.
    if { [ "$_machine" != "headless" ] && { [ "$_kind" = "web" ] || [ "$_kind" = "office" ] || [ "$_kind" = "text" ]; }; } \
        || { [ "$_machine" = "headless" ] && { [ "$_kind" = "web" ] || [ "$_kind" = "text" ]; }; }; then
        _win=""
        if [ "$_kind" = "office" ] && [ "$_machine" = "wsl" ] && [ -z "${OPEN_FILE_DRY:-}" ]; then
            _staged="$(_win_stage "$_abs")" && _win="$(wslpath -w "$_staged" 2>/dev/null || printf '')"
        fi
        if [ "$_machine" = "headless" ] || [ "$_app" = "PATH_ONLY" ]; then _AFOS_THEN="printing the path"; else _AFOS_THEN="opening here"; fi
        if _afos_try "$_kind" "$_abs" "$_win" ""; then
            _log_ordered "$_abs" "${_win:-$(_predict_win "$_abs" 2>/dev/null || printf '')}"
            continue
        fi
        if [ "$_kind" = "text" ] && [ "$_AFOS_ON" = 1 ]; then   # CFG-1753 slice 3: AFOS is on — no Notepad, ordered or not
            printf '  %s\n' "$_abs"
            continue
        fi
    fi

    if [ "$_app" = "PATH_ONLY" ]; then
        # Say why. A silent no-op would be worse than the path-reporting this rule
        # exists to replace, because the session would believe it had shown something.
        echo "open-file: path-only on '$_machine' — $(_reason_for "$_machine"):"
        echo "  $_abs"
        continue
    fi

    if [ -n "${OPEN_FILE_DRY:-}" ]; then
        echo "open-file: [dry] would open with $_app: $_abs"
        _log_ordered "$_abs" "$(_predict_win "$_abs" 2>/dev/null || printf '')"
        continue
    fi

    case "$_machine" in
        wsl)         _launch_wsl "$_app" "$_abs" || _rc=1
                     # The staged Windows path: predict it from the same staging dir _launch_wsl used.
                     _log_ordered "$_abs" "$(_predict_win "$_abs" 2>/dev/null || printf '')"
                     ;;
        xdg-desktop) xdg-open "$_abs" >/dev/null 2>&1 &
                     _log_ordered "$_abs" ""
                     ;;
    esac
done

exit "$_rc"
