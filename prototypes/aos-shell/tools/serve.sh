#!/usr/bin/env bash
# serve.sh start|stop|restart [port] [state-dir] — run aos-shell as a fleet tmux service on 127.0.0.1.
# stop ends the systemd scope tmux-launch put the server in and the tmux session, then SIGTERMs any server left (one
# started by the tmux-launch of CFG-1437, whose pane kept the hang-up from its job; CFG-1463). restart ends
# with one line on the browser extensions (extensions, below); `serve.sh extensions` prints that line alone.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
CMD="${1:-start}" PORT="${2:-8431}" STATE="${3:-}"
NAME="aos-shell"; [ "$PORT" = 8431 ] || NAME="aos-shell-$PORT"

# The server process itself: "<python> server.py --port <PORT> …". A bare "server.py --port <PORT>" also matches the pane
# shell, which outlives the server for a moment, and a tmux server whose first client was this launch (its command line
# holds the command) — stopping that one's scope or reading it as "still running" would be wrong.
server_pids() { pgrep -f "^[^ ]*python[^ ]* server\.py --port $PORT( |\$)" || true; }

stop() {
    local pid scope left i
    for pid in $(server_pids); do
        scope=$(sed -n 's#.*/\(run-[^/]*\.scope\)$#\1#p' "/proc/$pid/cgroup" 2>/dev/null || true)
        [ -n "$scope" ] && systemctl --user stop "$scope"
    done
    tmux kill-session -t "=$NAME" 2>/dev/null || true
    # Outside a scope (no user systemd: a container, the template's E2E) only the session's hang-up ends the server, and a
    # server launched by the tmux-launch of CFG-1437 never got it (its pane trapped it; CFG-1463). So SIGTERM whatever is
    # left (server.py exits normally on it), SIGKILL it after 10 s — stop never depends on how tmux ends a job.
    left=$(server_pids)
    if [ -n "$left" ]; then
        kill -TERM $left 2>/dev/null || true
        for i in $(seq 1 20); do left=$(server_pids); [ -z "$left" ] && break; sleep 0.5; done
        [ -n "$left" ] && { kill -KILL $left 2>/dev/null || true; sleep 0.5; }
    fi
    [ -n "$(server_pids)" ] && { echo "still running on $PORT" >&2; return 1; }
    echo "stopped $PORT"
}

# A test instance is a real server: a click in a test can open programs and files on the user's Windows desktop (Audacity
# did, 2026-12-03). The DEV: "just make sure in the future i am warned before sth like this happens" — every instance but
# the live 8431 warns him first: a Windows notification (AOS_NOTIFY overrides it, the text arrives on stdin) and stdout.
toast() {   # the text on stdin → a Windows toast through PowerShell's own app id; never blocks or fails the start
    local text ps
    text=$(tr -d "'\r" | tr '\n' ' ')
    ps="[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > \$null;
\$x = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02);
\$t = \$x.GetElementsByTagName('text'); [void]\$t.Item(0).AppendChild(\$x.CreateTextNode('agentic OS test instance'));
[void]\$t.Item(1).AppendChild(\$x.CreateTextNode('$text'));
\$id = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe';
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier(\$id).Show([Windows.UI.Notifications.ToastNotification]::new(\$x))"
    command -v powershell.exe >/dev/null 2>&1 || return 0
    env -C /mnt/c timeout 20 powershell.exe -NoProfile -NonInteractive -EncodedCommand \
        "$(printf '%s' "$ps" | iconv -t UTF-16LE | base64 -w0)" >/dev/null 2>&1 || true
}

warn() {
    [ "$PORT" = 8431 ] && return 0
    local text="Test instance :$PORT starts now. Its tests may open programs or files on your desktop until it stops."
    echo "WARNING: $text"
    if [ -n "${AOS_NOTIFY:-}" ]; then printf '%s\n' "$text" | bash -c "$AOS_NOTIFY"; else printf '%s\n' "$text" | toast; fi
}

# The server's interpreter never follows the launching shell's PATH (the DEV 2026-12-05: the calendar's "No module named
# 'icalendar'" — a restart from a shell with miniconda 3.13 first on PATH lost the user-site packages of /usr/bin/python3).
server_python() {
    if [ -n "${AOS_PYTHON:-}" ]; then echo "$AOS_PYTHON"
    elif [ -x /usr/bin/python3 ]; then echo /usr/bin/python3
    else command -v python3; fi
}

start() {
    warn
    local extra="" py; [ -n "$STATE" ] && extra=" --state-dir $STATE"
    py=$(server_python)
    bash "$HERE/../../setup/scripts/tmux-launch.sh" "$NAME" "aos-shell prototype :$PORT" --service \
        --log "/tmp/$NAME.log" "env -C $HERE $py server.py --port $PORT$extra"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -s -o /dev/null "http://127.0.0.1:$PORT/" && { curl -s -o /dev/null "http://127.0.0.1:$PORT/api/state"; echo "up: http://127.0.0.1:$PORT/"; return 0; }
        sleep 1
    done
    echo "did not come up — see /tmp/$NAME.log" >&2; return 1
}

# CFG-1443 (the user: "when afos has update, indicate also if the browser extension was included in the update and which browser
# extension"): after a restart ONE line names each extension and whether the copy the browser loads is behind what ships
# (aos/extcheck.py; the copies: AFOS_EXT_LOADED_DIR, else C:\AFOS on WSL). It never fails the restart.
# CFG-1443 reopened (it said "afos-hands 0.13 unchanged" — the copy — while Chrome still ran 0.12): the server on $PORT is
# asked which afos-hands the paired browser RUNS (GET /api/hands/ext) and the line names it beside the copy. After a restart
# the extension comes back on its own backoff, so the question is repeated once a second until it has paired, for at most
# AFOS_EXT_PAIR_WAIT seconds (default 20); no server answering: the line without the browser's part.
paired_browser() {
    local wait="${AFOS_EXT_PAIR_WAIT:-20}" i=0 j
    while :; do
        j=$(curl -s --max-time 2 "http://127.0.0.1:$PORT/api/hands/ext" 2>/dev/null) || j=""
        [ -n "$j" ] || return 0
        case "$j" in *'"paired": true'*|*'"paired":true'*) break ;; esac
        [ "$i" -lt "$wait" ] || break
        sleep 1; i=$((i + 1))
    done
    printf '%s' "$j"
}
extensions() {
    local h; h=$(paired_browser)
    "$(server_python)" -I "$HERE/aos/extcheck.py" "$HERE/extension" ${h:+--hands "$h"} 2>/dev/null || echo "Extensions: could not be compared"
}

case "$CMD" in
    start) start ;; stop) stop ;; restart) stop || true; rc=0; start || rc=$?; extensions; exit "$rc" ;;
    warn) warn ;; python) server_python ;; extensions) extensions ;;
    *) echo "usage: serve.sh start|stop|restart|warn|python|extensions [port] [state-dir]" >&2; exit 2 ;;
esac
