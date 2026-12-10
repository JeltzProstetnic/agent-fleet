#!/usr/bin/env bash
# lib-template-remote.sh — a config repo never pushes to the public agent-fleet template (CFG-1417).
#
# Sourced, never run. A clone of the template becomes the user's config repo: the SessionEnd hook
# commits their user profile, personas, session log and pending files into it, so a push to the
# template would publish them. A one-line install once left origin = the template for fetch AND
# push, and only a missing GitHub login stopped the push. Both layers live here, so every caller
# agrees on what "the template" is:
#   protect_template_remote <repo>       install time (setup/install.sh): an origin that points at
#                                        the template becomes 'upstream' (updates still come from it,
#                                        setup/upgrade.sh), and every remote pointing at the template
#                                        gets a push URL nothing can be pushed to. Idempotent; prints
#                                        only what it changed.
#   config_push_refusal <repo> <remote>  push time (config-auto-sync.sh, git-sync-check.sh,
#                                        project-conformance.sh, filtered-push.sh): prints ONE line and
#                                        returns 0 when <remote> must not be pushed — it does not
#                                        exist, its push URL is the template, or pushing it was
#                                        disabled; returns 1, silent, when the push may go ahead.
# "The template", as grep -iE patterns over a URL: always the canonical public template (any host
# or path ending in its owner/name, so a local bare repo can stand in for it in tests), plus the
# patterns of <repo>/.template-orgs (one per line, gitignored) or, without that file, TEMPLATE_ORGS
# (pipe-separated) — a fork that hands out its own template lists it there.
# Safe under set -euo pipefail. Tests: setup/tests/test-lib-template-remote.sh

TEMPLATE_PUBLIC_URL='https://github.com/JeltzProstetnic/agent-fleet'
TEMPLATE_NO_PUSH_URL='no-push://public-agent-fleet-template'

# template_url_patterns [repo] → the grep -iE alternation for "the template"
template_url_patterns() {
    local repo="${1:-}" extra=""
    if [[ -n "$repo" && -f "$repo/.template-orgs" ]]; then
        extra=$(grep -v '^[[:space:]]*#' "$repo/.template-orgs" | grep -v '^[[:space:]]*$' | tr '\n' '|' | sed 's/|$//' || true)
    fi
    [[ -n "$extra" ]] || extra="${TEMPLATE_ORGS:-}"
    printf '[/:]%s(\\.git)?/?$%s\n' "${TEMPLATE_PUBLIC_URL#https://github.com/}" "${extra:+|$extra}"
}

# is_template_url <url> [repo] → 0 when <url> is the template
is_template_url() {
    [[ -n "${1:-}" ]] || return 1
    printf '%s\n' "$1" | grep -qiE "$(template_url_patterns "${2:-}")"
}

# _template_push_disabled <url> → 0 for the URL protect_template_remote sets, or a hand-set DISABLED… one
_template_push_disabled() {
    case "${1:-}" in no-push:*|DISABLED*) return 0 ;; esac
    return 1
}

# _url_redact <url> → the URL without user name or token, for anything that is printed or recorded
_url_redact() { printf '%s' "$1" | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@]*@#\1#'; }

protect_template_remote() {
    local repo="$1" url r
    url=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
    if [[ -n "$url" ]] && is_template_url "$url" "$repo"; then
        if git -C "$repo" remote get-url upstream >/dev/null 2>&1; then
            git -C "$repo" remote remove origin
        else
            git -C "$repo" remote rename origin upstream
        fi
        echo "Origin pointed at the public template — renamed to 'upstream': updates still come from it."
        echo "  A private repo of your own, if you want your config backed up, becomes 'origin' (git remote add origin <url>)."
    fi
    for r in $(git -C "$repo" remote 2>/dev/null || true); do
        url=$(git -C "$repo" remote get-url "$r" 2>/dev/null || true)
        is_template_url "$url" "$repo" || continue
        [[ "$(git -C "$repo" config --get-all "remote.$r.pushurl" 2>/dev/null || true)" == "$TEMPLATE_NO_PUSH_URL" ]] && continue
        git -C "$repo" config --replace-all "remote.$r.pushurl" "$TEMPLATE_NO_PUSH_URL"
        echo "Pushing to the template is disabled for '$r': nothing in this repo can be published by a push."
    done
    return 0
}

config_push_refusal() {
    local repo="$1" remote="$2" urls u
    if ! git -C "$repo" remote get-url "$remote" >/dev/null 2>&1; then
        printf "not pushed: %s has no remote '%s' — its commits stay on this machine; to back them up, add a private repo of your own: git -C %s remote add %s <url> (CFG-1417)\n" \
            "$repo" "$remote" "$repo" "$remote"
        return 0
    fi
    urls=$(git -C "$repo" remote get-url --push --all "$remote" 2>/dev/null || true)
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        if _template_push_disabled "$u"; then
            printf "not pushed: pushing '%s' is disabled (%s) because it is the public agent-fleet template — %s stays on this machine until it has a private remote of its own (CFG-1417)\n" \
                "$remote" "$u" "$repo"
            return 0
        fi
        if is_template_url "$u" "$repo"; then
            printf "refused to push %s to the public agent-fleet template ('%s' = %s): that would publish your private config — it stays on this machine until it has a private remote of its own (CFG-1417)\n" \
                "$repo" "$remote" "$(_url_redact "$u")"
            return 0
        fi
    done <<< "$urls"
    return 1
}
