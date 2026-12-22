#!/usr/bin/env bash
# afos-browser.sh install|rebuild|status|uninstall|print — the Z8 browser (CFG-1302 S3, design §2.2): neko with our own image
# layer (prototypes/aos-shell/browser/), run by rootless podman as a systemd USER unit, plus a weekly rebuild timer for the
# browser's security updates. Run BY HAND on the Z8 (README "The Z8 browser"); never by a test or a session elsewhere.
#
# install [--afos-port N] [--lan-ip IP] [--state DIR]
#   1. dirs, all 0700: ~/.local/share/afos-browser/{profile,build,managed}, ~/afos-downloads, ~/.config/afos
#   2. neko's member credential, made once: ~/.config/afos/neko.json {"username","password"} (AFOS reads it, 0600) and
#      ~/.config/afos/neko.env (neko's user + admin passwords, 0600, only the unit reads it)
#   3. afos-hands' signing key, made once: ~/.local/share/afos-browser/ext-key.pem (0600) — its public half is the manifest
#      `key` of the image's copy, so the extension id never changes; the PC's copy is untouched
#   4. the pairing as a managed policy (0600, mounted read-only): server ws://127.0.0.1:<afos-port>/api/hands?browser=z8 and the
#      token from <state>/hands/browsers/z8/pairing.token — AFOS must have started once (it makes the token)
#   5. podman build of localhost/afos-browser from browser/ + the extension copy; the unit and the timer; enable --now
#   6. ~/.config/afos/afos.env gets AOS_NEKO_URL (afos.service reads it): restart afos.service afterwards
# Defaults: --afos-port 8431 (AFOS's own loopback port ON THE Z8 — the PC's forward port, e.g. 8433, is not this one),
# --lan-ip <this machine's LAN address, default hostname -I>, --state ~/.local/state/afos. neko's HTTP binds 127.0.0.1:8090 (AFOS proxies it under /browser/);
# the only LAN listener is WebRTC's UDP mux on 59000, which answers only ICE checks with credentials from the signalling.
# Env (tests): AFOS_BR_PODMAN, AFOS_BR_SYSTEMCTL, AFOS_BR_OPENSSL — stubs for the three commands.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/browser"
EXT_SRC="$HERE/extension/afos-hands"
PODMAN="${AFOS_BR_PODMAN:-podman}"
SYSTEMCTL="${AFOS_BR_SYSTEMCTL:-systemctl}"
OPENSSL="${AFOS_BR_OPENSSL:-openssl}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/afos-browser"
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/afos"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
DOWNLOADS="$HOME/afos-downloads"
IMAGE="localhost/afos-browser:latest"
UNIT="afos-browser.service"
NEKO_BIND="127.0.0.1:8090"
UDP_MUX=59000
AFOS_PORT=8431
LAN_IP="${AFOS_BROWSER_LAN_IP:-}"   # default: this machine's first LAN address (hostname -I)
STATE="$HOME/.local/state/afos"

die() { echo "afos-browser.sh: $*" >&2; exit 1; }

args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --afos-port) AFOS_PORT="${2:-}"; shift 2 ;;
            --lan-ip) LAN_IP="${2:-}"; shift 2 ;;
            --state) STATE="${2:-}"; shift 2 ;;
            *) die "unknown option $1" ;;
        esac
    done
    [[ "$AFOS_PORT" =~ ^[0-9]{2,5}$ ]] || die "--afos-port: a port number, please"
    [[ -n "$LAN_IP" ]] || LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
    [[ "$LAN_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "--lan-ip: an IPv4 address, please"
}

private_dir() { mkdir -p "$1"; chmod 700 "$1"; }

# write stdin to a file that is 0600 from its first byte
private_file() { local f="$1"; ( umask 077; cat > "$f.tmp" ); chmod 600 "$f.tmp"; mv -f "$f.tmp" "$f"; }

secret() { "$OPENSSL" rand -hex 24; }

credentials() {
    [[ -s "$CONF/neko.json" && -s "$CONF/neko.env" ]] && return 0
    local user admin
    user="$(secret)"; admin="$(secret)"
    [[ ${#user} -ge 32 && ${#admin} -ge 32 ]] || die "could not make neko's passwords (openssl rand)"  # pragma: allowlist secret (a field name / fake test value)
    printf '{"username": "afos", "password": "%s"}\n' "$user" | private_file "$CONF/neko.json"  # pragma: allowlist secret (a field name / fake test value)
    printf 'NEKO_MEMBER_MULTIUSER_USER_PASSWORD=%s\nNEKO_MEMBER_MULTIUSER_ADMIN_PASSWORD=%s\n' "$user" "$admin" | private_file "$CONF/neko.env"  # pragma: allowlist secret (a field name / fake test value)
}

ext_key() {
    if [[ ! -s "$DATA/ext-key.pem" ]]; then
        ( umask 077; "$OPENSSL" genrsa -out "$DATA/ext-key.pem" 2048 2>/dev/null )
        chmod 600 "$DATA/ext-key.pem"
    fi
    "$OPENSSL" rsa -in "$DATA/ext-key.pem" -pubout -outform DER 2>/dev/null | base64 -w0
}

# the extension id Chromium derives from the key: sha256 of the DER public key, its first 32 hex digits as a–p
ext_id() { base64 -d <<<"$1" | sha256sum | cut -c1-32 | tr '0-9a-f' 'a-p'; }

build_context() {
    local pub="$1" b="$DATA/build"
    rm -rf "$b"; private_dir "$b"
    cp "$SRC/Containerfile" "$SRC/supervisord.chromium.conf" "$SRC/policies.json" "$SRC/chromium-unlock" "$b/"
    cp -r "$EXT_SRC" "$b/afos-hands"
    python3 -I - "$b/afos-hands/manifest.json" "$pub" <<'PY'
import json, sys
path, key = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    m = json.load(fh)
m["key"] = key
with open(path, "w", encoding="utf-8") as fh:
    json.dump(m, fh, indent=2)
PY
}

managed_policy() {
    local id="$1" tokf="$STATE/hands/browsers/z8/pairing.token" tok
    [[ -s "$tokf" ]] || die "no Z8 browser pairing token at $tokf — start AFOS on this machine once first (it makes the token)"
    tok="$(tr -d '[:space:]' < "$tokf")"
    python3 -I - "$id" "ws://127.0.0.1:$AFOS_PORT/api/hands?browser=z8" "$tok" <<'PY' | private_file "$DATA/managed/afos-hands.json"
import json, sys
ext, server, token = sys.argv[1:4]
print(json.dumps({"3rdparty": {"extensions": {ext: {"server": server, "token": token}}}}, indent=2))
PY
}

unit_text() {
    cat <<EOF
# The Z8 browser (CFG-1302 S3): neko + Chromium + afos-hands, rootless podman. Written by tools/afos-browser.sh install.
[Unit]
Description=AFOS - the Z8 browser (neko, CFG-1302 S3)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-$PODMAN rm -f afos-browser
ExecStart=$PODMAN run --rm --name afos-browser --network host --userns keep-id:uid=1000,gid=1000 --user 0:0 --shm-size 2g \\
  --env-file $CONF/neko.env \\
  -e NEKO_SERVER_BIND=$NEKO_BIND -e NEKO_SESSION_COOKIE_ENABLED=false -e NEKO_MEMBER_PROVIDER=multiuser \\
  -e NEKO_WEBRTC_UDPMUX=$UDP_MUX -e NEKO_WEBRTC_NAT1TO1=$LAN_IP -e NEKO_WEBRTC_ICELITE=true \\
  -e NEKO_DESKTOP_SCREEN=1920x1080@30 \\
  -v $DATA/profile:/home/neko/.config/chromium \\
  -v $DOWNLOADS:/home/neko/Downloads \\
  -v $DATA/managed/afos-hands.json:/etc/chromium/policies/managed/afos-hands.json:ro \\
  $IMAGE
ExecStop=$PODMAN stop -t 20 afos-browser
Restart=always
RestartSec=15

[Install]
WantedBy=default.target
EOF
}

timer_text() {
    cat <<EOF
# Weekly rebuild of the Z8 browser for Chromium security updates (CFG-1302 S3, design §2.2).
[Unit]
Description=AFOS - rebuild the Z8 browser weekly

[Timer]
OnCalendar=Sun 04:30
Persistent=true

[Install]
WantedBy=timers.target
EOF
}

rebuild_service_text() {
    cat <<EOF
[Unit]
Description=AFOS - rebuild the Z8 browser image

[Service]
Type=oneshot
ExecStart=$HERE/tools/afos-browser.sh rebuild
EOF
}

neko_url_env() {
    local f="$CONF/afos.env" rest=""
    [[ -f "$f" ]] && rest="$(grep -v '^AOS_NEKO_URL=' "$f" || true)"
    { [[ -n "$rest" ]] && printf '%s\n' "$rest"; echo "AOS_NEKO_URL=http://$NEKO_BIND"; } | private_file "$f"
}

build() { "$PODMAN" build --pull=newer -t "$IMAGE" "$DATA/build"; }

install() {
    args "$@"
    private_dir "$DATA"; private_dir "$DATA/profile"; private_dir "$DATA/managed"; private_dir "$DOWNLOADS"; private_dir "$CONF"
    credentials
    local pub id
    pub="$(ext_key)"; [[ -n "$pub" ]] || die "could not read the extension key"
    id="$(ext_id "$pub")"
    build_context "$pub"
    managed_policy "$id"
    build
    mkdir -p "$UNIT_DIR"
    unit_text > "$UNIT_DIR/$UNIT"
    timer_text > "$UNIT_DIR/afos-browser-rebuild.timer"
    rebuild_service_text > "$UNIT_DIR/afos-browser-rebuild.service"
    neko_url_env
    "$SYSTEMCTL" --user daemon-reload
    "$SYSTEMCTL" --user enable --now "$UNIT" afos-browser-rebuild.timer
    echo "installed: $UNIT (neko on $NEKO_BIND, WebRTC UDP $LAN_IP:$UDP_MUX), extension id $id"
    echo "next: systemctl --user restart afos.service  (it reads AOS_NEKO_URL from $CONF/afos.env)"
}

rebuild() {
    [[ -d "$DATA/build" ]] || die "not installed: run install first"
    local pub; pub="$(ext_key)"
    build_context "$pub"
    build
    "$SYSTEMCTL" --user restart "$UNIT"
}

status() { "$SYSTEMCTL" --user is-active "$UNIT"; }

uninstall() {
    "$SYSTEMCTL" --user disable --now "$UNIT" afos-browser-rebuild.timer || true
    rm -f "$UNIT_DIR/$UNIT" "$UNIT_DIR/afos-browser-rebuild.timer" "$UNIT_DIR/afos-browser-rebuild.service"
    "$SYSTEMCTL" --user daemon-reload
    echo "removed the units; kept: the profile ($DATA/profile, his logins), $DOWNLOADS, $CONF/neko.json"
}

cmd="${1:-}"; shift || true
case "$cmd" in
    install) install "$@" ;; rebuild) rebuild ;; status) status ;; uninstall) uninstall ;;
    print) args "$@"; unit_text ;;
    *) echo "usage: afos-browser.sh install [--afos-port N] [--lan-ip IP] [--state DIR] | rebuild | status | uninstall | print" >&2; exit 2 ;;
esac
