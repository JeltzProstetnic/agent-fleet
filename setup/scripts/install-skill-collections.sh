#!/usr/bin/env bash
#
# install-skill-collections.sh — Clone and register skill collection marketplaces
# ==================================================================================
# Clones skill collection repos as Claude Code plugin marketplaces and registers
# them in settings.json. Also clones raw skill repos for discovery/browsing.
#
# Usage:
#   bash install-skill-collections.sh [--dry-run] [--verbose] [--no-color]
#
# What this script does:
#   1. Clones marketplace repos into plugins/marketplaces/ (Claude Code plugin format)
#   2. Clones raw skill repos into ~/.local/share/skill-collections/ (for browsing)
#   3. Enables NO plugin globally — neither in the live settings.json nor in the repo's settings template
#      (token budget rule; per-project enablement via setup-project-roster.sh). CFG-1294 removed a step that
#      wrote all entries into setup/config/settings.json, which the next `sync.sh deploy` then enabled globally.
#
# Idempotent: safe to re-run. Skips already-cloned repos.
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source lib.sh if available (for logging helpers), otherwise define minimal stubs
if [[ -f "${SCRIPT_DIR}/../lib.sh" ]]; then
    source "${SCRIPT_DIR}/../lib.sh"
elif [[ -f "${SCRIPT_DIR}/../../setup/lib.sh" ]]; then
    source "${SCRIPT_DIR}/../../setup/lib.sh"
else
    # Minimal stubs
    DRY_RUN="${DRY_RUN:-false}"
    log_info()    { echo "[INFO]  $*"; }
    log_success() { echo "[OK]    $*"; }
    log_warn()    { echo "[WARN]  $*"; }
    log_error()   { echo "[ERROR] $*" >&2; }
    print_header() { echo ""; echo "=== $* ==="; echo ""; }
fi

# ============================================================================
# CONFIGURATION
# ============================================================================

# Auto-detect Claude Code config directory (cc-mirror variant or stock)
CC_MIRROR_VARIANT="mclaude"
if [[ -d "${HOME}/.cc-mirror/${CC_MIRROR_VARIANT}/config" ]]; then
    CONFIG_DIR="${HOME}/.cc-mirror/${CC_MIRROR_VARIANT}/config"
else
    CONFIG_DIR="${HOME}/.claude"
fi
MARKETPLACE_DIR="${CONFIG_DIR}/plugins/marketplaces"
SKILL_COLLECTIONS_DIR="${HOME}/.local/share/skill-collections"
SETTINGS_FILE="${CONFIG_DIR}/settings.json"

# Convert paths for native Python on Windows/MSYS (CFG-336)
_PY_SETTINGS_FILE=$(_to_native_path "${SETTINGS_FILE}" 2>/dev/null || echo "${SETTINGS_FILE}")

# Marketplace repos — cloned into plugins/marketplaces/<dir-name>/
# Format: "dir-name|git-url"
MARKETPLACE_REPOS=(
    "getsentry|https://github.com/getsentry/skills"
    "superpowers-marketplace|https://github.com/obra/superpowers"
    "trailofbits|https://github.com/trailofbits/skills"
)

# Skill collection repos — cloned into ~/.local/share/skill-collections/<dir-name>/
# These are for browsing/discovery, not directly registered as marketplaces.
# Format: "dir-name|git-url"
SKILL_COLLECTION_REPOS=(
    "anthropic-skills|https://github.com/anthropics/skills"
    "voltagent-skills|https://github.com/VoltAgent/awesome-agent-skills"
)

# Plugin enablement entries for settings.json
# Format: "key|enabled(true/false)"
# These map to plugins discovered inside the marketplace repos.
PLUGIN_ENTRIES=(
    "sentry-skills@getsentry|true"
    "superpowers@superpowers-marketplace|true"
    "ask-questions-if-underspecified@trailofbits|true"
    "modern-python@trailofbits|true"
    "property-based-testing@trailofbits|true"
    "second-opinion@trailofbits|false"
    "git-cleanup@trailofbits|true"
    "static-analysis@trailofbits|true"
    "differential-review@trailofbits|true"
)

# ============================================================================
# ARGUMENT PARSING
# ============================================================================

# Initialize logging if lib.sh was sourced
if type -t log_init &>/dev/null; then
    log_init
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)  DRY_RUN=true; shift ;;
        --verbose)  VERBOSE=true; shift ;;
        --no-color) NO_COLOR=true; shift ;;
        --help|-h)
            echo "Usage: bash install-skill-collections.sh [--dry-run] [--verbose] [--no-color]"
            echo ""
            echo "Clones skill collection repos and registers them as Claude Code plugins."
            echo "Idempotent — safe to re-run."
            exit 0
            ;;
        *) log_warn "Unknown argument: $1"; shift ;;
    esac
done

# ============================================================================
# CLONE HELPERS
# ============================================================================

clone_repo() {
    local target_dir="$1"
    local dir_name="$2"
    local git_url="$3"
    local dest="${target_dir}/${dir_name}"

    if [[ -d "${dest}/.git" ]]; then
        log_info "${dir_name}: already cloned, pulling latest..."
        if [[ "${DRY_RUN}" == "false" ]]; then
            git -C "${dest}" pull --quiet 2>/dev/null || log_warn "${dir_name}: git pull failed (network?)"
        else
            echo "  [DRY RUN] Would git pull in ${dest}"
        fi
        return 0
    fi

    if [[ -d "${dest}" ]]; then
        log_warn "${dir_name}: directory exists but is not a git repo — skipping"
        return 0
    fi

    log_info "${dir_name}: cloning from ${git_url}..."
    if [[ "${DRY_RUN}" == "false" ]]; then
        mkdir -p "${target_dir}"
        if git clone --quiet --depth 1 "${git_url}" "${dest}" 2>/dev/null; then
            log_success "${dir_name}: cloned successfully"
        else
            log_warn "${dir_name}: clone failed (private repo or network issue) — skipping"
        fi
    else
        echo "  [DRY RUN] Would clone ${git_url} → ${dest}"
    fi
}

# ============================================================================
# STEP 1: CLONE MARKETPLACE REPOS
# ============================================================================

print_header "Step 1: Clone Marketplace Repos"

log_info "Target: ${MARKETPLACE_DIR}"
mkdir -p "${MARKETPLACE_DIR}"

cloned_count=0
skipped_count=0

for entry in "${MARKETPLACE_REPOS[@]}"; do
    dir_name="${entry%%|*}"
    git_url="${entry#*|}"
    if [[ -d "${MARKETPLACE_DIR}/${dir_name}/.git" ]]; then
        skipped_count=$((skipped_count + 1))
    else
        cloned_count=$((cloned_count + 1))
    fi
    clone_repo "${MARKETPLACE_DIR}" "${dir_name}" "${git_url}"
done

log_success "Marketplaces: ${cloned_count} new, ${skipped_count} already present"

# ============================================================================
# STEP 2: CLONE SKILL COLLECTION REPOS
# ============================================================================

print_header "Step 2: Clone Skill Collection Repos (for discovery)"

log_info "Target: ${SKILL_COLLECTIONS_DIR}"
mkdir -p "${SKILL_COLLECTIONS_DIR}"

cloned_count=0
skipped_count=0

for entry in "${SKILL_COLLECTION_REPOS[@]}"; do
    dir_name="${entry%%|*}"
    git_url="${entry#*|}"
    if [[ -d "${SKILL_COLLECTIONS_DIR}/${dir_name}/.git" ]]; then
        skipped_count=$((skipped_count + 1))
    else
        cloned_count=$((cloned_count + 1))
    fi
    clone_repo "${SKILL_COLLECTIONS_DIR}" "${dir_name}" "${git_url}"
done

log_success "Skill collections: ${cloned_count} new, ${skipped_count} already present"

# ============================================================================
# STEP 3: PLUGIN ENABLEMENT (per-project only)
# ============================================================================

print_header "Step 3: Plugin Enablement"

log_info "Plugins are NOT enabled globally (token budget rule)."
log_info "Per-project enablement: run setup-project-roster.sh for each project."
log_info "Global enabledPlugins in settings.json stays empty by design."

log_success "Plugin registration complete (marketplace cached, per-project enablement deferred)"


# ============================================================================
# SUMMARY
# ============================================================================

print_header "Skill Collections Installed"

echo "Marketplaces (Claude Code plugins):"
for entry in "${MARKETPLACE_REPOS[@]}"; do
    dir_name="${entry%%|*}"
    if [[ -d "${MARKETPLACE_DIR}/${dir_name}/.git" ]]; then
        echo "  + ${dir_name}"
    else
        echo "  - ${dir_name} (failed)"
    fi
done

echo ""
echo "Skill collections (for discovery):"
for entry in "${SKILL_COLLECTION_REPOS[@]}"; do
    dir_name="${entry%%|*}"
    if [[ -d "${SKILL_COLLECTIONS_DIR}/${dir_name}/.git" ]]; then
        echo "  + ${dir_name}"
    else
        echo "  - ${dir_name} (failed)"
    fi
done

echo ""
echo "No plugin is enabled globally (token budget rule)."
echo "Enable plugins per project: setup-project-roster.sh, or the project's .claude/settings.local.json"
echo ""

if [[ "${DRY_RUN}" == "true" ]]; then
    echo "[DRY RUN] No changes were made."
fi
