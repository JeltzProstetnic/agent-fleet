#!/usr/bin/env bash
# get.sh — install Agent Fleet with one line.
#
#   WSL (also behind Zscaler, Netskope & co):  curl.exe -fsSL https://github.com/JeltzProstetnic/agent-fleet/raw/main/get.sh | bash
#   Linux / macOS:                              curl -fsSL https://github.com/JeltzProstetnic/agent-fleet/raw/main/get.sh | bash
#
# Claude Code need not be installed: setup.sh installs it. What this adds in front of setup.sh:
#   1. When GitHub's certificate fails (a TLS-inspecting proxy), it fetches setup/scripts/corporate-ca.sh through
#      Windows' own curl.exe (which already trusts the proxy) and runs it, so WSL trusts the proxy too.
#   2. It clones the repo into ~/agent-fleet, or updates an existing checkout there; a folder there that is not a
#      git checkout is left alone (exit 2). The checkout can fetch from the repo but never push to it (CFG-1417).
#   3. It runs setup.sh with the keyboard (/dev/tty), because under `curl | bash` standard input is this script.
# Options after `bash -s --` and CLAUDE_CODE_VERSION reach setup.sh unchanged, e.g.
#   curl.exe -fsSL …/get.sh | CLAUDE_CODE_VERSION=2.1.280 bash
# Knobs (tests and forks): AGENT_FLEET_REPO, AGENT_FLEET_DIR (default ~/agent-fleet), AGENT_FLEET_RAW.
# Tests: setup/tests/test-get.sh
set -uo pipefail

REPO="${AGENT_FLEET_REPO:-https://github.com/JeltzProstetnic/agent-fleet}"
DIR="${AGENT_FLEET_DIR:-$HOME/agent-fleet}"
RAW="${AGENT_FLEET_RAW:-https://github.com/JeltzProstetnic/agent-fleet/raw/main}"

say() { printf '\033[1;36m[agent-fleet]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[agent-fleet]\033[0m %s\n' "$1" >&2; exit "${2:-1}"; }

command -v git >/dev/null 2>&1 || die "git is missing — install it first (Ubuntu/WSL: sudo apt install -y git curl), then run this line again."

# 1. Can git reach the repo? A certificate failure means a TLS-inspecting proxy.
probe() { git ls-remote "$REPO" HEAD >/dev/null 2>"$1"; }
err=$(mktemp); trap 'rm -f "$err"' EXIT
if ! probe "$err"; then
    grep -qi "certificate" "$err" || die "cannot reach $REPO: $(tail -1 "$err")"
    say "GitHub's certificate is not trusted here: a TLS-inspecting proxy. Trusting its root certificate…"
    CURLEXE=$(command -v curl.exe 2>/dev/null || echo /mnt/c/Windows/System32/curl.exe)   # WSL without Windows PATH
    [ -x "$CURLEXE" ] \
        || die "no curl.exe (not WSL): export the proxy's root certificate as PEM (ask IT) and run setup/scripts/corporate-ca.sh setup --root <file.pem> from a downloaded copy." 3
    "$CURLEXE" -fsSL "$RAW/setup/scripts/corporate-ca.sh" | tr -d '\r' > "$HOME/corporate-ca.sh" \
        || die "could not download corporate-ca.sh through curl.exe" 3
    bash "$HOME/corporate-ca.sh" setup || die "corporate-ca.sh could not find the proxy's root — export it as PEM (ask IT) and run: bash ~/corporate-ca.sh setup --root <file.pem>, then this line again." 3
    # shellcheck disable=SC1091
    [ -f "$HOME/.certs/corporate-ca.env" ] && . "$HOME/.certs/corporate-ca.env"
    probe "$err" || die "still cannot reach $REPO after trusting the proxy: $(tail -1 "$err")"
fi

# 2. Clone, or update what is there.
if [ -d "$DIR/.git" ]; then
    say "updating the existing checkout in $DIR"
    git -C "$DIR" pull --ff-only -q || say "could not fast-forward $DIR (local changes?) — continuing with it as it is"
elif [ -e "$DIR" ]; then
    die "$DIR exists but is not a git checkout — move it away (nothing was changed), then run this line again." 2
else
    say "cloning into $DIR"
    git clone -q "$REPO" "$DIR" || die "git clone failed"
fi

# 2b. Never push to the template (CFG-1417). This checkout becomes the user's private config repo: their
#     profile, personas and session log get committed into it. Every remote pointing at the repo cloned
#     from keeps fetching updates but gets a push URL nothing can be pushed to; setup.sh then renames such
#     an origin to 'upstream' (setup/install.sh). Running this line again repairs an older install.
NO_PUSH="no-push://public-agent-fleet-template"
_norm() { local u="${1%/}"; u="${u%.git}"; printf '%s' "${u%/}"; }
for r in $(git -C "$DIR" remote); do
    [ "$(_norm "$(git -C "$DIR" remote get-url "$r")")" = "$(_norm "$REPO")" ] || continue
    [ "$(git -C "$DIR" config --get-all "remote.$r.pushurl")" = "$NO_PUSH" ] && continue
    git -C "$DIR" config --replace-all "remote.$r.pushurl" "$NO_PUSH" \
        && say "pushing to the template is disabled for '$r' — your config can never be published by a push; updates still arrive from it"
done

# 3. setup.sh with the keyboard.
cd "$DIR" || die "cannot enter $DIR"
say "running setup.sh"
if { exec 3</dev/tty; } 2>/dev/null; then
    exec 3<&-
    exec bash setup.sh "$@" </dev/tty
fi
exec bash setup.sh "$@"
