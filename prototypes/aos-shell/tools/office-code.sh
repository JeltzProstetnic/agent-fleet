#!/usr/bin/env bash
# office-code.sh pin [tag] | install | start | stop | status | check | prove-egress | print | uninstall — Collabora Online (CODE) on the Z8 for
# AFOS's embedded office (CFG-1507 C2; design docs/design/cfg1507-collabora-in-afos.md §2; the owner 2026-12-13 "lets use collabora
# instead"; Q-1507-WHERE the Z8, Q-1507-NET host networking + loopback bind, Q-1507-JAIL copy mode first, Q-1507-PROOF no proof
# keys). Run BY HAND on the Z8 (README "The embedded office"); never by a test or a session elsewhere — tests run it against stubs.
#
#   pin [tag]    resolve docker.io/collabora/code:<tag> (default latest) to its digest — `skopeo inspect` when skopeo is there (no
#                pull), else `podman pull` + `podman image inspect` — and record AFOS_CODE_IMAGE=docker.io/collabora/code@sha256:…
#                (with the tag and the date) in ~/.config/afos/office-code.env. The unit's EnvironmentFile is REQUIRED: unpinned,
#                it never starts. Re-run `pin` to move to a newer build; `systemctl --user restart afos-office` takes it.
#   install      setup/config/systemd/afos-office.service copied verbatim into ~/.config/systemd/user/ (edit the repo's file),
#                daemon-reload, enable --now; AOS_OFFICE_URL=http://127.0.0.1:<port> and AOS_WOPI_PORT=<wopi port> into
#                ~/.config/afos/afos.env (afos.service reads it) — then: systemctl --user restart afos.service. Refuses without a pin.
#   start|stop|status   systemctl --user on afos-office.service
#   check        the unit active; the egress marker /run/afos-office-egress.loaded present (infrastructure's afos-office-egress.service
#                writes it when the table is loaded at boot; the unit FAILS CLOSED without it); the CODE port on 127.0.0.1 ONLY
#                (ss); GET /office/hosting/discovery answers WOPI discovery; the container's network mode and capabilities (podman
#                inspect); every container process in the DEDICATED uid slice (podman top; review HIGH-1 / INF-275); the table
#                inet afos_office_egress for that slice live (read-only `nft list ruleset` when this user may read it, else said
#                so); AFOS's WOPI listener answering /wopi/files/ only; and, while the container runs, probes from INSIDE it:
#                127.0.0.1:<wopi port> reachable, 127.0.0.1:8431, 127.0.0.53:53 (DNS) and an external host refused; then the slice
#                and the rule as infrastructure runs it, for the record. Exit 1 when a check fails.
#   prove-egress the unit's second ExecStartPre (Fable's fix check: a runtime `nft flush ruleset` drops the table but keeps the
#                marker): a throwaway container under the SAME idmap and network as the real one (`podman run --rm --network host
#                $AFOS_CODE_IDMAP --entrypoint bash $AFOS_CODE_IMAGE -c …`, bash's /dev/tcp, 3 s each) must find 127.0.0.53:53
#                (DNS) and <probe host>:443 REFUSED and 127.0.0.1:<wopi port> reachable — exit 0 = the rule is live for this
#                idmap and port (a drifted office-code.env fails here too); any probe wrong = non-zero = the unit does not start.
#                Under systemd the unit's Environment/EnvironmentFile values are used; by hand, office-code.env and the defaults.
#   print        the unit as installed; uninstall: disable --now, remove the copy (office-code.env is kept)
# Defaults: CODE port 9980 (AFOS_CODE_PORT in office-code.env overrides), AFOS's WOPI listener 8434 (AFOS_CODE_WOPI_PORT — keep it
# equal to afos.service's AOS_WOPI_PORT; install writes both from the same value), the slice's base 60001 (AFOS_CODE_UID_BASE: the
# intermediate id container root maps to; host uid = this user's subuid start + base - 1), the external probe host 1.1.1.1
# (AFOS_CODE_PROBE_HOST).
# Env (tests): AFOS_CODE_PODMAN, AFOS_CODE_SKOPEO, AFOS_CODE_SYSTEMCTL, AFOS_CODE_CURL, AFOS_CODE_SS, AFOS_CODE_NFT — stubs for the
# commands; AFOS_CODE_UNIT_DIR (~/.config/systemd/user), AFOS_CODE_ENV_FILE (~/.config/afos/office-code.env), AFOS_CODE_AFOS_ENV
# (~/.config/afos/afos.env), AFOS_CODE_SUBUID (/etc/subuid), AFOS_CODE_EGRESS_MARKER (/run/afos-office-egress.loaded).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
PODMAN="${AFOS_CODE_PODMAN:-podman}"
SKOPEO="${AFOS_CODE_SKOPEO:-skopeo}"
SYSTEMCTL="${AFOS_CODE_SYSTEMCTL:-systemctl}"
CURL="${AFOS_CODE_CURL:-curl}"
SS="${AFOS_CODE_SS:-ss}"
NFT="${AFOS_CODE_NFT:-nft}"
UNIT="afos-office.service"
UNIT_SRC="$REPO/setup/config/systemd/$UNIT"
UNIT_DIR="${AFOS_CODE_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
ENV_FILE="${AFOS_CODE_ENV_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/afos/office-code.env}"
AFOS_ENV="${AFOS_CODE_AFOS_ENV:-${XDG_CONFIG_HOME:-$HOME/.config}/afos/afos.env}"
SUBUID="${AFOS_CODE_SUBUID:-/etc/subuid}"
MARKER="${AFOS_CODE_EGRESS_MARKER:-/run/afos-office-egress.loaded}"   # written by infrastructure's afos-office-egress.service (INF-275)
EGRESS_TABLE="afos_office_egress"; EGRESS_FILE="/etc/afos-office-egress.nft"
IMAGE_NAME="docker.io/collabora/code"
DIGEST=""          # the pinned digest: EMPTY here on purpose — `pin` resolves it and records it in $ENV_FILE, never in this file
CONTAINER="afos-office"
SLICE_LO="" SLICE_HI=""   # the dedicated slice's host uid range (slice), for the checks and the rule text
# the unit's idmap (its Environment= line; the same text here so a hand-run prove-egress probes the same slice)
DEFAULT_IDMAP="--uidmap 0:60001:2000 --uidmap 53111:62001:1 --uidmap 65534:62002:1 --gidmap 0:60001:2000 --gidmap 53111:62001:1 --gidmap 65534:62002:1"

die() { echo "office-code.sh: $*" >&2; exit 1; }

# write stdin to a file that is 0600 from its first byte
private_file() { local f="$1"; mkdir -p "$(dirname "$f")"; ( umask 077; cat > "$f.tmp" ); chmod 600 "$f.tmp"; mv -f "$f.tmp" "$f"; }

# the settings: the environment first (under systemd the unit's Environment= and EnvironmentFile), the defaults, then the
# recorded file (the pin, overrides) — read into variables; nothing else runs from that file
load_env() {
    AFOS_CODE_IMAGE="${AFOS_CODE_IMAGE:-}" AFOS_CODE_PORT="${AFOS_CODE_PORT:-9980}" AFOS_CODE_WOPI_PORT="${AFOS_CODE_WOPI_PORT:-8434}"
    AFOS_CODE_TAG="${AFOS_CODE_TAG:-}" AFOS_CODE_UID_BASE="${AFOS_CODE_UID_BASE:-60001}" AFOS_CODE_PROBE_HOST="${AFOS_CODE_PROBE_HOST:-1.1.1.1}"
    AFOS_CODE_IDMAP="${AFOS_CODE_IDMAP:-$DEFAULT_IDMAP}"
    if [[ -f "$ENV_FILE" ]]; then
        local k v
        while IFS='=' read -r k v; do
            case "$k" in AFOS_CODE_IMAGE|AFOS_CODE_PORT|AFOS_CODE_WOPI_PORT|AFOS_CODE_TAG|AFOS_CODE_UID_BASE|AFOS_CODE_PROBE_HOST|AFOS_CODE_IDMAP) printf -v "$k" '%s' "$v" ;; esac
        done < "$ENV_FILE"
    fi
}

pinned() { load_env; [[ "$AFOS_CODE_IMAGE" =~ ^docker\.io/collabora/code@sha256:[0-9a-f]{64}$ ]]; }

resolve_digest() {
    local ref="$IMAGE_NAME:$1" d=""
    if command -v "$SKOPEO" >/dev/null 2>&1; then
        d="$("$SKOPEO" inspect --format '{{.Digest}}' "docker://$ref" 2>/dev/null || true)"
    fi
    if [[ -z "$d" ]]; then
        "$PODMAN" pull "$ref" >/dev/null || die "could not pull $ref"
        d="$("$PODMAN" image inspect --format '{{.Digest}}' "$ref" 2>/dev/null || true)"
    fi
    [[ "$d" =~ ^sha256:[0-9a-f]{64}$ ]] || die "no digest for $ref (got '${d:0:40}')"
    printf '%s' "$d"
}

pin() {
    local tag="${1:-latest}" d rest=""
    [[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || die "a plain image tag, please"
    d="$(resolve_digest "$tag")"
    [[ -f "$ENV_FILE" ]] && rest="$(grep -Ev '^AFOS_CODE_(IMAGE|TAG|PINNED)=' "$ENV_FILE" || true)"
    { [[ -n "$rest" ]] && printf '%s\n' "$rest"
      echo "AFOS_CODE_IMAGE=$IMAGE_NAME@$d"; echo "AFOS_CODE_TAG=$tag"; echo "AFOS_CODE_PINNED=$(date -u +%FT%TZ)"; } | private_file "$ENV_FILE"
    echo "pinned $IMAGE_NAME:$tag = $d  (recorded in $ENV_FILE)"
    echo "next: $0 install   (or systemctl --user restart $UNIT when it is installed already); then re-check the image's file owners"
    echo "      against the uid map: podman run --rm --entrypoint find $IMAGE_NAME@$d / -xdev -uid +1999 -not -uid 53111 -not -uid 65534"
}

# afos.service's env: the office address and the WOPI listener's port, from the same values the unit gets
afos_env() {
    local rest=""
    [[ -f "$AFOS_ENV" ]] && rest="$(grep -Ev '^AOS_(OFFICE_URL|WOPI_PORT)=' "$AFOS_ENV" || true)"
    { [[ -n "$rest" ]] && printf '%s\n' "$rest"; echo "AOS_OFFICE_URL=http://127.0.0.1:$AFOS_CODE_PORT"; echo "AOS_WOPI_PORT=$AFOS_CODE_WOPI_PORT"; } | private_file "$AFOS_ENV"
}

install() {
    pinned || die "not pinned: run '$0 pin [tag]' first — the unit starts only with a digest in $ENV_FILE"
    [[ -f "$UNIT_SRC" ]] || die "no unit at $UNIT_SRC"
    mkdir -p "$UNIT_DIR"
    cp "$UNIT_SRC" "$UNIT_DIR/$UNIT"
    afos_env
    "$SYSTEMCTL" --user daemon-reload
    "$SYSTEMCTL" --user enable --now "$UNIT"
    echo "installed $UNIT_DIR/$UNIT — CODE $AFOS_CODE_IMAGE on 127.0.0.1:$AFOS_CODE_PORT (loopback only), WOPI on 127.0.0.1:$AFOS_CODE_WOPI_PORT; journal: journalctl --user -u afos-office"
    echo "next: systemctl --user restart afos.service  (it reads AOS_OFFICE_URL and AOS_WOPI_PORT from $AFOS_ENV); then: $0 check — the nft rules for the uid slice (infrastructure, INF-275) must be live before any document opens"
}

uninstall() {
    "$SYSTEMCTL" --user disable --now "$UNIT" || true
    rm -f "$UNIT_DIR/$UNIT"
    "$SYSTEMCTL" --user daemon-reload
    echo "removed $UNIT_DIR/$UNIT; kept $ENV_FILE (the pin) and the AOS_OFFICE_URL / AOS_WOPI_PORT lines in $AFOS_ENV"
}

status() { "$SYSTEMCTL" --user is-active "$UNIT"; }

# one check line: ok/FAIL, the words; a FAIL sets RC=1
RC=0
line() { if [[ "$1" == ok ]]; then echo "  ok   $2"; else echo "  FAIL $2"; RC=1; fi; }

# the dedicated slice's host uid range from this user's subordinate range: container 0-1999 → base..base+1999, 53111 → base+2000,
# 65534 → base+2001 (intermediate ids; host = subuid start + id - 1)
slice() {
    local start
    start="$(awk -F: -v u="${USER:-$(id -un)}" '$1 == u {print $2; exit}' "$SUBUID" 2>/dev/null || true)"
    [[ "$start" =~ ^[0-9]+$ ]] || return 1
    SLICE_LO=$(( start + AFOS_CODE_UID_BASE - 1 )); SLICE_HI=$(( SLICE_LO + 2001 ))
}

check_listen() {
    local lines
    lines="$("$SS" -ltnH 2>/dev/null | awk -v p=":$AFOS_CODE_PORT" '$4 ~ p"$"' || true)"
    if [[ -z "$lines" ]]; then line FAIL "nothing listens on port $AFOS_CODE_PORT"; return; fi
    if printf '%s\n' "$lines" | awk '{print $4}' | grep -qv '^127\.0\.0\.1:'; then
        line FAIL "port $AFOS_CODE_PORT is open beyond 127.0.0.1: $(printf '%s\n' "$lines" | awk '{print $4}' | tr '\n' ' ')"
    else
        line ok "port $AFOS_CODE_PORT listens on 127.0.0.1 only"
    fi
}

check_discovery() {
    local body
    body="$("$CURL" -fsS --max-time 10 "http://127.0.0.1:$AFOS_CODE_PORT/office/hosting/discovery" 2>/dev/null || true)"
    if [[ "$body" == *"<wopi-discovery"* ]]; then line ok "GET /office/hosting/discovery answers WOPI discovery (service_root /office)"
    else line FAIL "no WOPI discovery at http://127.0.0.1:$AFOS_CODE_PORT/office/hosting/discovery (started ~1 min ago? journalctl --user -u afos-office)"; fi
}

check_container() {
    local net caps
    net="$("$PODMAN" inspect "$CONTAINER" --format '{{.HostConfig.NetworkMode}}' 2>/dev/null || true)"
    [[ "$net" == host ]] && line ok "network mode host (the loopback bind above keeps it off the LAN)" || line FAIL "network mode '$net' (expected host)"
    caps="$("$PODMAN" inspect "$CONTAINER" --format '{{.HostConfig.CapDrop}} {{.HostConfig.CapAdd}}' 2>/dev/null || true)"
    if [[ "$caps" == *ALL* && "$caps" != *SYS_ADMIN* ]]; then line ok "capabilities: ALL dropped, no SYS_ADMIN (copy-mode jail): $caps"
    else line FAIL "capabilities: $caps (expected ALL dropped, no SYS_ADMIN)"; fi
}

# every process of the container runs as a host uid of the dedicated slice (review HIGH-1 / INF-275: what the nft rules match)
check_uids() {
    local rows bad="" h u
    if ! slice; then line FAIL "no subordinate uid range for $(id -un) in $SUBUID: the slice cannot be placed"; return; fi
    rows="$("$PODMAN" top "$CONTAINER" huser user 2>/dev/null | tail -n +2 || true)"
    if [[ -z "$rows" ]]; then line FAIL "podman top shows no process of $CONTAINER (not running?)"; return; fi
    while read -r h u; do
        [[ "$h" =~ ^[0-9]+$ ]] || continue
        (( h >= SLICE_LO && h <= SLICE_HI )) || bad="$bad $h($u)"
    done <<< "$rows"
    if [[ -z "$bad" ]]; then line ok "every container process runs as a host uid in the dedicated slice $SLICE_LO-$SLICE_HI: $(awk '{print $1"("$2")"}' <<<"$rows" | sort -u | tr '\n' ' ')"
    else line FAIL "container processes OUTSIDE the slice $SLICE_LO-$SLICE_HI (the nft rules miss them; the uid map in the unit?):$bad"; fi
}

# the fail-closed marker: infrastructure's afos-office-egress.service writes it when the table is loaded at boot; the unit's
# ExecStartPre refuses to start the container without it
check_marker() {
    if [[ -e "$MARKER" ]]; then line ok "egress marker $MARKER present (table $EGRESS_TABLE loaded at boot; the unit may start)"
    else line FAIL "egress marker $MARKER missing — the unit fails closed (ExecStartPre) until infrastructure's afos-office-egress.service has loaded $EGRESS_FILE"; fi
}

# infrastructure's table for the slice, read-only — when this user may read the ruleset at all
check_nft() {
    local rules
    [[ -n "$SLICE_LO" ]] || return 0
    if ! rules="$("$NFT" list ruleset 2>/dev/null)"; then
        echo "  note  nft list ruleset is not readable as $(id -un): cannot see whether table $EGRESS_TABLE for uids $SLICE_LO-$SLICE_HI is live — ask infrastructure"
        return
    fi
    if grep -q "table inet $EGRESS_TABLE" <<<"$rules" && grep -q "skuid $SLICE_LO-$SLICE_HI" <<<"$rules" && grep -q "dport $AFOS_CODE_WOPI_PORT" <<<"$rules"; then
        line ok "nft: table $EGRESS_TABLE live for skuid $SLICE_LO-$SLICE_HI, allowing 127.0.0.1:$AFOS_CODE_WOPI_PORT"
    else
        line FAIL "nft: no table $EGRESS_TABLE with skuid $SLICE_LO-$SLICE_HI and dport $AFOS_CODE_WOPI_PORT in the ruleset (INF-275, $EGRESS_FILE) — the container must not serve documents"
    fi
}

# the slice and the rule as infrastructure runs it, for the record (nothing here installs or changes it)
egress_rules() {
    echo "  rules egress (INF-275, infrastructure's): the container's uids are the dedicated slice host ${SLICE_LO:-?}-${SLICE_HI:-?} (= subuid start + $(( AFOS_CODE_UID_BASE - 1 )) … + $(( AFOS_CODE_UID_BASE + 2000 )));"
    echo "        table inet $EGRESS_TABLE from $EGRESS_FILE, loaded at boot by afos-office-egress.service (marker $MARKER): ONLY 127.0.0.1:$AFOS_CODE_WOPI_PORT"
    echo "        (AFOS's WOPI listener) plus the replies on CODE's own :$AFOS_CODE_PORT are allowed; everything else is rejected — internet, LAN, 127.0.0.53 DNS."
}

# AFOS's WOPI listener (review HIGH-1): the one port the container may reach must be worth nothing beyond WOPI
check_wopi() {
    local a b base="http://127.0.0.1:$AFOS_CODE_WOPI_PORT"
    a="$("$CURL" -s -o /dev/null -w '%{http_code}' --max-time 5 "$base/wopi/files/x" 2>/dev/null || true)"
    b="$("$CURL" -s -o /dev/null -w '%{http_code}' --max-time 5 "$base/api/state" 2>/dev/null || true)"
    if [[ "$a" == 401 && "$b" == 404 ]]; then line ok "AFOS's WOPI listener on 127.0.0.1:$AFOS_CODE_WOPI_PORT serves /wopi/files/ only (401 there, 404 for /api/state)"
    else line FAIL "AFOS's WOPI listener on 127.0.0.1:$AFOS_CODE_WOPI_PORT: /wopi/files/x answered '$a' (want 401), /api/state '$b' (want 404) — afos.service restarted with this build and AOS_WOPI_PORT?"; fi
}

# from INSIDE the running container (bash's /dev/tcp, 5 s each): the WOPI port opens, :8431 and the outside world do not
probe() { "$PODMAN" exec "$CONTAINER" timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2" >/dev/null 2>&1; }

check_probe() {
    local running
    running="$("$PODMAN" inspect "$CONTAINER" --format '{{.State.Running}}' 2>/dev/null || true)"
    if [[ "$running" != true ]]; then echo "  note  the container is not running: the egress probes from inside are skipped"; return; fi
    probe 127.0.0.1 "$AFOS_CODE_WOPI_PORT" && line ok "from inside: 127.0.0.1:$AFOS_CODE_WOPI_PORT (the WOPI listener) reachable" \
        || line FAIL "from inside: 127.0.0.1:$AFOS_CODE_WOPI_PORT not reachable — CODE cannot fetch documents"
    probe 127.0.0.1 8431 && line FAIL "from inside: 127.0.0.1:8431 (AFOS's page listener) REACHABLE — the egress rules are not in effect (HIGH-1)" \
        || line ok "from inside: 127.0.0.1:8431 refused"
    probe 127.0.0.53 53 && line FAIL "from inside: 127.0.0.53:53 (DNS) REACHABLE — the egress rules are not in effect (HIGH-1)" \
        || line ok "from inside: 127.0.0.53:53 (DNS) refused"
    probe "$AFOS_CODE_PROBE_HOST" 443 && line FAIL "from inside: $AFOS_CODE_PROBE_HOST:443 REACHABLE — egress to the outside is open (HIGH-1)" \
        || line ok "from inside: $AFOS_CODE_PROBE_HOST:443 refused (nothing off-host)"
}

check() {
    load_env
    echo "afos-office check ($(date -u +%FT%TZ)):"
    pinned && line ok "pinned: $AFOS_CODE_IMAGE (tag ${AFOS_CODE_TAG:-?})" || line FAIL "not pinned ($ENV_FILE)"
    check_marker
    if "$SYSTEMCTL" --user is-active --quiet "$UNIT"; then line ok "$UNIT active"; else line FAIL "$UNIT not active"; fi
    check_listen
    check_discovery
    check_container
    check_uids
    check_nft
    check_wopi
    check_probe
    egress_rules
    [[ "$RC" == 0 ]] && echo "all checks passed" || echo "some checks FAILED"
    return "$RC"
}

# a throwaway container under the same idmap and network as the real one: `probe_slice <host> <port>` → 0 when the port opened
probe_slice() {
    # shellcheck disable=SC2086 — the idmap is a list of podman flags
    "$PODMAN" run --rm --network host $AFOS_CODE_IDMAP --entrypoint bash "$AFOS_CODE_IMAGE" -c "timeout 3 bash -c 'exec 3<>/dev/tcp/$1/$2'" >/dev/null 2>&1
}

# the unit's second ExecStartPre: PROVE the egress rule for this idmap and port before CODE starts (exit 0 = live)
prove_egress() {
    load_env
    pinned || die "prove-egress: not pinned — nothing to probe with"
    local target
    for target in "127.0.0.53 53" "$AFOS_CODE_PROBE_HOST 443"; do
        # shellcheck disable=SC2086
        if probe_slice $target; then
            echo "office-code.sh prove-egress: ${target/ /:} REACHABLE from the slice — table $EGRESS_TABLE is not in effect for idmap '$AFOS_CODE_IDMAP' (a runtime nft flush? a drifted office-code.env?); the container does not start" >&2
            return 1
        fi
    done
    if ! probe_slice 127.0.0.1 "$AFOS_CODE_WOPI_PORT"; then
        echo "office-code.sh prove-egress: 127.0.0.1:$AFOS_CODE_WOPI_PORT (AFOS's WOPI listener) NOT reachable from the slice — the rule allows another port, or afos.service is down; the container does not start" >&2
        return 1
    fi
    echo "prove-egress: DNS 127.0.0.53:53 and $AFOS_CODE_PROBE_HOST:443 refused, 127.0.0.1:$AFOS_CODE_WOPI_PORT open from the slice — table $EGRESS_TABLE live"
}

print_unit() { load_env; sed -e "s|\${AFOS_CODE_IMAGE}|${AFOS_CODE_IMAGE:-<unpinned: run pin>}|" "$UNIT_SRC"; }

cmd="${1:-}"; shift || true
case "$cmd" in
    pin) pin "$@" ;; install) install ;; start) "$SYSTEMCTL" --user start "$UNIT" ;; stop) "$SYSTEMCTL" --user stop "$UNIT" ;;
    status) status ;; check) check ;; prove-egress) prove_egress ;; print) print_unit ;; uninstall) uninstall ;;
    *) echo "usage: office-code.sh pin [tag] | install | start | stop | status | check | prove-egress | print | uninstall" >&2; exit 2 ;;
esac
