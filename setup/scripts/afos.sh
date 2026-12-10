#!/usr/bin/env bash
# afos.sh — the `afos` command: AFOS alpha 0.1, the agent fleet's desktop in the browser (CFG-1327 S1, UN-131).
#
#   afos start [port]      start AFOS on 127.0.0.1 (default 8431) as a tmux service (prototypes/aos-shell/tools/serve.sh)
#   afos stop [port]       stop it
#   afos restart [port]
#   afos status [port]     running or not (exit 1 when nothing answers on the port)
#   afos open [port]       open it in the browser
#   afos version           the release label (prototypes/aos-shell/aos/version.py)
#   afos offer             the installer's question (Q-1327-9): asks, default NO, never starts anything
#   afos install           say yes without the question: the command into ~/.local/bin, the marker ~/.config/afos/installed
#
# Nothing starts by itself (Q-1327-9: no autostart). The marker is how care (CFG-1325) will recognise an AFOS install.
# Test seams: AFOS_SERVE (serve.sh's path), AFOS_ANSWER (the offer's answer instead of a prompt), AFOS_INSTALL=1 (a yes
# without a terminal).
set -euo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
REPO="$(cd "$(dirname "$SELF")/../.." && pwd)"
SHELL_DIR="$REPO/prototypes/aos-shell"
SERVE="${AFOS_SERVE:-$SHELL_DIR/tools/serve.sh}"
PORT_DEFAULT=8431
BIN="$HOME/.local/bin/afos"
MARKER="$HOME/.config/afos/installed"

usage() {
    echo "usage: afos start|stop|restart|status|open [port] | version | offer | install" >&2
}

version() {
    local v
    v=$(sed -nE 's/^VERSION = "([^"]+)".*/\1/p' "$SHELL_DIR/aos/version.py" 2>/dev/null | head -1)
    echo "AFOS ${v:-alpha}"
}

installed() { [[ -f "$MARKER" && -e "$BIN" ]]; }

install_cmd() {
    mkdir -p "$(dirname "$BIN")" "$(dirname "$MARKER")"
    if [[ -e "$BIN" && "$(readlink -f "$BIN")" != "$SELF" ]]; then
        echo "afos: $BIN exists and is something else — left as it is; run $SELF directly" >&2
    else
        ln -sf "$SELF" "$BIN"
    fi
    printf 'installed %s\nrepo %s\n' "$(date +%F)" "$REPO" > "$MARKER"
    echo "$(version) installed: run 'afos start', then 'afos open' (http://127.0.0.1:$PORT_DEFAULT/). It never starts by itself."
}

offer() {
    if installed; then
        echo "$(version) is already installed ('afos start' to run it)."
        return 0
    fi
    local answer=""
    if [[ "${AFOS_INSTALL:-}" == "1" ]]; then
        answer=y
    elif [[ -n "${AFOS_ANSWER+set}" ]]; then
        answer="$AFOS_ANSWER"
    elif [[ -t 0 && "${NON_INTERACTIVE:-false}" != "true" ]]; then
        echo ""
        echo "$(version) — the agent fleet's desktop in your browser: the chat with your Coordinator, your sessions and"
        echo "their questions, projects, what's next, desktops and websites. Optional; it runs on 127.0.0.1 only and never"
        echo "starts by itself."
        read -r -p "Install the 'afos' command? [y/N]: " answer || answer=""
    fi
    if [[ "$answer" =~ ^[Yy] ]]; then
        install_cmd
    else
        echo "$(version) not installed (the default). Later: bash $SELF install"
    fi
}

status() {
    local port="$1"
    if curl -s -o /dev/null --max-time 3 "http://127.0.0.1:$port/"; then
        echo "$(version) is running: http://127.0.0.1:$port/"
    else
        echo "$(version) is not running on port $port ('afos start')"
        return 1
    fi
}

open_page() {
    local url="http://127.0.0.1:$1/"
    if command -v cmd.exe >/dev/null 2>&1; then
        env -C /mnt/c cmd.exe /c start "" "$url" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$url" >/dev/null 2>&1 &
    elif command -v open >/dev/null 2>&1; then
        open "$url"
    else
        echo "open $url in your browser"
    fi
}

cmd="${1:-}"; shift || true
port="${1:-$PORT_DEFAULT}"
[[ "$port" =~ ^[0-9]{1,5}$ ]] || { echo "afos: not a port: $port" >&2; exit 2; }
case "$cmd" in
    start|stop|restart) bash "$SERVE" "$cmd" "$port" ;;
    status)  status "$port" ;;
    open)    open_page "$port" ;;
    version) version ;;
    offer)   offer ;;
    install) install_cmd ;;
    *)       usage; exit 2 ;;
esac
