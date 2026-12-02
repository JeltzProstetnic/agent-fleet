#!/usr/bin/env bash
#
# lib.sh - Shared utility library for Claude Code setup scripts
#
# This library provides logging, dry-run mode, backup/rollback, dependency
# checking, idempotency helpers, and argument parsing for installer scripts.
#
# Usage: source lib.sh
#

set -euo pipefail

# Guard against double-sourcing
[[ "${LIB_SH_LOADED:-}" == "true" ]] && return 0
readonly LIB_SH_LOADED="true"

# Source portable wrappers (_sed_i, _readlink_f, _to_native_path, etc.)
_LIB_SH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_LIB_SH_DIR}/../global/hooks/lib-portable.sh" 2>/dev/null || true
# Windows user PATH helpers for the native-Windows port (CFG-1169); ensure_windows_user_path copes when absent
source "${_LIB_SH_DIR}/lib-winpath.sh" 2>/dev/null || true

# ============================================================================
# GLOBALS
# ============================================================================

DRY_RUN="${DRY_RUN:-false}"
VERBOSE="${VERBOSE:-false}"
NO_COLOR="${NO_COLOR:-false}"
PATH_PREFIX="${PATH_PREFIX:-}"
RECONFIGURE_MCP="${RECONFIGURE_MCP:-false}"

# cc-mirror root (Claude Code installed via cc-mirror)
CC_MIRROR_DIR="${CC_MIRROR_DIR:-$HOME/.cc-mirror/mclaude}"

LOG_FILE=""
BACKUP_ROOT="${HOME}/.claude-setup/backups"
LOG_ROOT="${HOME}/.claude-setup/logs"
BACKUP_SESSION_ID=""

# ============================================================================
# COLOR DEFINITIONS
# ============================================================================

# Color codes (not readonly - log functions check NO_COLOR dynamically)
COLOR_RESET='\033[0m'
COLOR_RED='\033[0;31m'
COLOR_GREEN='\033[0;32m'
COLOR_YELLOW='\033[0;33m'
COLOR_BLUE='\033[0;34m'
COLOR_BOLD='\033[1m'

# ============================================================================
# LOGGING FUNCTIONS
# ============================================================================

# Initialize backup session ID
# Sets a shared timestamp for all backups in this session
backup_init() {
    BACKUP_SESSION_ID=$(date +%Y-%m-%d-%H%M%S)
}

# Initialize logging system
# Creates log directory and sets up tee to log file
log_init() {
    local timestamp
    timestamp=$(date +%Y-%m-%d-%H%M%S)
    mkdir -p "${LOG_ROOT}"
    LOG_FILE="${LOG_ROOT}/install-${timestamp}.log"

    # Write header to log file
    {
        echo "========================================"
        echo "Claude Code Setup - Log"
        echo "Started: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "========================================"
        echo ""
    } > "${LOG_FILE}"

    # Initialize backup session for this run
    backup_init

    log_info "Logging initialized: ${LOG_FILE}"
}

# Strip ANSI color codes from string (portable — avoids sed regex issues on SteamOS)
_strip_ansi() {
    local text="$*"
    # Use tr to delete ESC characters, then sed for the bracket sequences
    # This two-step approach avoids \x1b escaping issues across sed versions
    printf '%s\n' "${text}" | tr -d '\033' | sed 's/\[[0-9;]*m//g'
}

# Get timestamp for log entries
_timestamp() {
    date '+%Y-%m-%d %H:%M:%S'
}

# Log info message (green)
log_info() {
    local msg="$*"
    if [[ "${NO_COLOR:-false}" == "true" ]]; then
        echo -e "[INFO] ${msg}"
    else
        echo -e "${COLOR_GREEN}[INFO]${COLOR_RESET} ${msg}"
    fi
    [[ -n "${LOG_FILE}" ]] && { _strip_ansi "[INFO] $(_timestamp) ${msg}" >> "${LOG_FILE}" 2>/dev/null || true; } || true
}

# Log warning message (yellow)
log_warn() {
    local msg="$*"
    if [[ "${NO_COLOR:-false}" == "true" ]]; then
        echo -e "[WARN] ${msg}" >&2
    else
        echo -e "${COLOR_YELLOW}[WARN]${COLOR_RESET} ${msg}" >&2
    fi
    [[ -n "${LOG_FILE}" ]] && { _strip_ansi "[WARN] $(_timestamp) ${msg}" >> "${LOG_FILE}" 2>/dev/null || true; } || true
}

# Log error message (red)
log_error() {
    local msg="$*"
    if [[ "${NO_COLOR:-false}" == "true" ]]; then
        echo -e "[ERROR] ${msg}" >&2
    else
        echo -e "${COLOR_RED}[ERROR]${COLOR_RESET} ${msg}" >&2
    fi
    [[ -n "${LOG_FILE}" ]] && { _strip_ansi "[ERROR] $(_timestamp) ${msg}" >> "${LOG_FILE}" 2>/dev/null || true; } || true
}

# Log success message (green, bold)
log_success() {
    local msg="$*"
    if [[ "${NO_COLOR:-false}" == "true" ]]; then
        echo -e "[SUCCESS] ${msg}"
    else
        echo -e "${COLOR_GREEN}${COLOR_BOLD}[SUCCESS]${COLOR_RESET} ${msg}"
    fi
    [[ -n "${LOG_FILE}" ]] && { _strip_ansi "[SUCCESS] $(_timestamp) ${msg}" >> "${LOG_FILE}" 2>/dev/null || true; } || true
}

# Print numbered step header
log_step() {
    local step="$1"
    local total="$2"
    local description="$3"
    local header="=== [${step}/${total}] ${description} ==="
    echo ""
    if [[ "${NO_COLOR:-false}" == "true" ]]; then
        echo -e "${header}"
    else
        echo -e "${COLOR_BLUE}${COLOR_BOLD}${header}${COLOR_RESET}"
    fi
    [[ -n "${LOG_FILE}" ]] && echo "" >> "${LOG_FILE}" || true
    [[ -n "${LOG_FILE}" ]] && echo "${header}" >> "${LOG_FILE}" || true
}

# ============================================================================
# DRY-RUN MODE
# ============================================================================

# Execute command or print dry-run message
run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would execute: $*"
        [[ -n "${LOG_FILE}" ]] && echo "[DRY RUN] Would execute: $*" >> "${LOG_FILE}" || true
        return 0
    else
        if [[ "${VERBOSE}" == "true" ]]; then
            log_info "Executing: $*"
        fi
        "$@"
    fi
}

# Write file or print dry-run message
run_write() {
    local path="$1"
    local content="$2"

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would write: ${path}"
        [[ -n "${LOG_FILE}" ]] && echo "[DRY RUN] Would write: ${path}" >> "${LOG_FILE}" || true
        return 0
    else
        printf '%s\n' "${content}" > "${path}"
        log_info "Wrote: ${path}"
    fi
}

# ============================================================================
# BACKUP AND ROLLBACK
# ============================================================================

# Backup a file before modifying
backup_file() {
    local src_path="$1"

    [[ ! -f "${src_path}" ]] && return 0  # Nothing to backup

    local timestamp
    if [[ -n "${BACKUP_SESSION_ID}" ]]; then
        timestamp="${BACKUP_SESSION_ID}"
    else
        timestamp=$(date +%Y-%m-%d-%H%M%S)
    fi
    local backup_dir="${BACKUP_ROOT}/${timestamp}"
    local relative_path="${src_path#/}"  # Remove leading slash
    local backup_path="${backup_dir}/${relative_path}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would backup: ${src_path} -> ${backup_path}"
        return 0
    fi

    mkdir -p "$(dirname "${backup_path}")"
    cp -a "${src_path}" "${backup_path}"
    log_info "Backed up: ${src_path} -> ${backup_path}"
}

# Backup a directory before modifying
backup_dir() {
    local src_path="$1"

    [[ ! -d "${src_path}" ]] && return 0  # Nothing to backup

    local timestamp
    if [[ -n "${BACKUP_SESSION_ID}" ]]; then
        timestamp="${BACKUP_SESSION_ID}"
    else
        timestamp=$(date +%Y-%m-%d-%H%M%S)
    fi
    local backup_dir="${BACKUP_ROOT}/${timestamp}"
    local relative_path="${src_path#/}"
    local backup_path="${backup_dir}/${relative_path}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would backup: ${src_path} -> ${backup_path}"
        return 0
    fi

    mkdir -p "$(dirname "${backup_path}")"
    cp -a "${src_path}" "${backup_path}"
    log_info "Backed up: ${src_path} -> ${backup_path}"
}

# Show available backup sets
rollback_show() {
    echo -e "${COLOR_BOLD}Available backup sets:${COLOR_RESET}"
    if [[ ! -d "${BACKUP_ROOT}" ]] || [[ -z "$(ls -A "${BACKUP_ROOT}" 2>/dev/null)" ]]; then
        echo "  (no backups found)"
        return 0
    fi

    for backup_set in "${BACKUP_ROOT}"/*; do
        [[ -d "${backup_set}" ]] || continue
        local timestamp
        timestamp=$(basename "${backup_set}")
        local file_count
        file_count=$(find "${backup_set}" -type f | wc -l)
        echo "  ${timestamp} (${file_count} files)"
    done
}

# Restore from most recent backup
rollback_last() {
    [[ ! -d "${BACKUP_ROOT}" ]] && { log_error "No backups found"; return 1; }

    local latest_backup
    latest_backup=$(ls -1t "${BACKUP_ROOT}" | head -n1)

    [[ -z "${latest_backup}" ]] && { log_error "No backups found"; return 1; }

    local backup_path="${BACKUP_ROOT}/${latest_backup}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would restore from: ${backup_path}"
        return 0
    fi

    log_info "Restoring from backup: ${latest_backup}"

    # Restore all files from backup
    while IFS= read -r backup_file; do
        local relative_path="${backup_file#${backup_path}/}"
        local target_path="/${relative_path}"

        # Validate target falls within expected directories (defence-in-depth against
        # path traversal via crafted backup filenames containing ".." components)
        local allowed=false
        for allowed_prefix in "${HOME}/.claude/" "${HOME}/.cc-mirror/" "${HOME}/.claude-setup/"; do
            if [[ "${target_path}" == "${allowed_prefix}"* ]]; then
                allowed=true
                break
            fi
        done
        if [[ "${allowed}" != "true" ]]; then
            log_warn "Skipping backup file with unexpected target path: ${target_path}"
            continue
        fi

        mkdir -p "$(dirname "${target_path}")"
        cp -a "${backup_file}" "${target_path}"
        log_info "Restored: ${target_path}"
    done < <(find "${backup_path}" -type f)

    log_success "Rollback completed from ${latest_backup}"
}

# ============================================================================
# DEPENDENCY CHECKING
# ============================================================================

# Require command exists in PATH
require_cmd() {
    local cmd="$1"
    local hint="${2:-}"

    if ! command -v "${cmd}" &> /dev/null; then
        log_error "Required command not found: ${cmd}"
        [[ -n "${hint}" ]] && log_error "Install hint: ${hint}"
        exit 1
    fi

    if [[ "${VERBOSE}" == "true" ]]; then
        log_info "Found required command: ${cmd}"
    fi
}

# Require file exists
require_file() {
    local path="$1"
    local description="${2:-${path}}"

    if [[ ! -f "${path}" ]]; then
        log_error "Required file not found: ${description}"
        log_error "  Path: ${path}"
        exit 1
    fi

    if [[ "${VERBOSE}" == "true" ]]; then
        log_info "Found required file: ${description}"
    fi
}

# Require directory exists
require_dir() {
    local path="$1"
    local description="${2:-${path}}"

    if [[ ! -d "${path}" ]]; then
        log_error "Required directory not found: ${description}"
        log_error "  Path: ${path}"
        exit 1
    fi

    if [[ "${VERBOSE}" == "true" ]]; then
        log_info "Found required directory: ${description}"
    fi
}

# ============================================================================
# NON-INTERACTIVE PATH RESOLUTION
# ============================================================================

# Guard against duplicate calls
_ENSURE_TOOL_PATHS_DONE="${_ENSURE_TOOL_PATHS_DONE:-false}"

# Best-effort PATH augmentation for non-interactive shells (e.g. SSH).
# In non-interactive sessions, .bashrc / NVM init scripts aren't sourced,
# so node/npm/npx/cc-mirror may not be in PATH. This function:
#   1. Prepends PATH_PREFIX (from --path-prefix flag) if set
#   2. Auto-detects NVM installation and adds the latest node version to PATH
# Call this BEFORE require_cmd checks. It is idempotent.
ensure_tool_paths() {
    # Idempotency: skip if already ran
    if [[ "${_ENSURE_TOOL_PATHS_DONE}" == "true" ]]; then
        return 0
    fi
    _ENSURE_TOOL_PATHS_DONE="true"

    # Step 1: Apply --path-prefix if set
    if [[ -n "${PATH_PREFIX:-}" ]]; then
        if [[ ":${PATH}:" != *":${PATH_PREFIX}:"* ]]; then
            export PATH="${PATH_PREFIX}:${PATH}"
        fi
    fi

    # Step 2: If node is in PATH, check if NVM should take priority.
    # When both system Node and NVM exist, NVM's node must come first —
    # otherwise npm install -g uses the system prefix (EACCES).
    local nvm_dir="${NVM_DIR:-${HOME}/.nvm}"
    if command -v node &>/dev/null; then
        local current_node
        current_node="$(command -v node)"
        # If node is already under NVM, we're good
        if [[ "${current_node}" == "${nvm_dir}"* ]]; then
            return 0
        fi
        # If node comes from --path-prefix, trust the explicit override
        if [[ -n "${PATH_PREFIX:-}" ]] && [[ "${current_node}" == "${PATH_PREFIX}"* ]]; then
            return 0
        fi
        # System node found (e.g. /usr/bin/node from package manager).
        # If NVM is installed, fall through to prepend NVM's node.
        if [[ ! -d "${nvm_dir}/versions/node" ]]; then
            return 0  # No NVM versions installed, system node is fine
        fi
        # Fall through to Step 3: NVM exists and should take priority
    fi

    # Step 3: Auto-detect NVM and add to PATH
    if [[ ! -d "${nvm_dir}" ]]; then
        return 0
    fi

    local node_bin_dir=""

    # Try NVM "default" alias first
    local default_alias="${nvm_dir}/alias/default"
    if [[ -f "${default_alias}" ]]; then
        local default_version
        default_version="$(cat "${default_alias}" | tr -d '[:space:]')"
        # Resolve: alias might be "lts/*", "node", or a version like "v22.0.0"
        # Only handle direct version references (v*)
        if [[ "${default_version}" == v* ]]; then
            local candidate="${nvm_dir}/versions/node/${default_version}/bin"
            if [[ -d "${candidate}" ]] && [[ -x "${candidate}/node" ]]; then
                node_bin_dir="${candidate}"
            fi
        fi
    fi

    # Fallback: scan versions directory, pick latest by version sort
    if [[ -z "${node_bin_dir}" ]] && [[ -d "${nvm_dir}/versions/node" ]]; then
        local latest_version=""
        latest_version="$(ls -1 "${nvm_dir}/versions/node/" 2>/dev/null | _sort_versions | tail -n1)"
        if [[ -n "${latest_version}" ]]; then
            local candidate="${nvm_dir}/versions/node/${latest_version}/bin"
            if [[ -d "${candidate}" ]] && [[ -x "${candidate}/node" ]]; then
                node_bin_dir="${candidate}"
            fi
        fi
    fi

    # Add discovered path
    if [[ -n "${node_bin_dir}" ]]; then
        if [[ ":${PATH}:" != *":${node_bin_dir}:"* ]]; then
            export PATH="${node_bin_dir}:${PATH}"
        fi
    fi
}

# ============================================================================
# IDEMPOTENCY HELPERS
# ============================================================================

# Check if file contains pattern
# Safe under set -e: always returns 0 (found) or 1 (not found), never crashes.
file_contains() {
    local file="$1"
    local pattern="$2"

    [[ ! -f "${file}" ]] && return 1
    grep -qF "${pattern}" "${file}" 2>/dev/null || return 1
    return 0
}

# Check if file exists and is non-empty
file_exists_nonempty() {
    local path="$1"
    [[ -f "${path}" ]] && [[ -s "${path}" ]]
}

# Check if two files are identical (by sha256 hash)
files_identical() {
    local file1="${1}" file2="${2}"
    [[ -f "${file1}" ]] && [[ -f "${file2}" ]] || return 1
    local hash_cmd="sha256sum"
    [[ "$(uname -s)" == "Darwin" ]] && hash_cmd="shasum -a 256"
    [[ "$($hash_cmd "${file1}" | cut -d' ' -f1)" == "$($hash_cmd "${file2}" | cut -d' ' -f1)" ]]
}

# ============================================================================
# PORTABLE WRAPPERS (GNU ↔ BSD/macOS)
# ============================================================================

# Portable sed in-place edit. Usage: _sed_i 's/old/new/' file
_sed_i() {
    if [[ "$(uname -s)" == "Darwin" ]]; then
        sed -i '' "$@"
    else
        sed -i "$@"
    fi
}

# Portable readlink -f (follows all symlinks to canonical path).
_readlink_f() {
    readlink -f "$1" 2>/dev/null && return
    local target="$1"
    [ "${target#/}" = "$target" ] && target="$PWD/$target"
    while [ -L "$target" ]; do
        local link
        link=$(readlink "$target") || break
        [ "${link#/}" = "$link" ] && link="$(dirname "$target")/$link"
        target="$link"
    done
    local dir
    dir=$(cd "$(dirname "$target")" 2>/dev/null && pwd -P) || return 1
    echo "$dir/$(basename "$target")"
}

# Portable stat: modification time (epoch seconds).
_stat_mtime() {
    stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null
}

# Portable stat: file size (bytes).
_stat_size() {
    stat -c %s "$1" 2>/dev/null || stat -f %z "$1" 2>/dev/null
}

# Portable version sort (replacement for GNU sort -V).
# Reads lines from stdin, outputs sorted lines.
# Tries sort -V first (GNU), falls back to dot-separated numeric sort.
_sort_versions() {
    local input
    input=$(cat)
    printf '%s\n' "$input" | sort -V 2>/dev/null && return
    # macOS fallback: strip leading 'v', sort by dot-separated numeric fields, restore 'v'
    printf '%s\n' "$input" | sed 's/^v/0v/' | sort -t. -k1,1n -k2,2n -k3,3n | sed 's/^0v/v/'
}

# ============================================================================
# FLEET SHORTCUT (CFG-507)
# ============================================================================

# Install `af`, the standard short name for `afleet`, at <target> (normally ~/.local/bin/af).
# Usage: install_af_shortcut <copy source> <target>
#   <copy source> is only used on MSYS/Cygwin, where af is a COPY: pass afleet-wrapper.sh
#   (self-contained, finds the repo itself). A raw afleet.sh copy resolves its own directory
#   to ~/.local/bin, finds no afleet-lib.sh there and drops into the DEGRADED launch.
# Returns 0 when installed/refreshed. Returns 1 when an unrelated `af` is in the way,
# printing its path on stdout for the caller's warning.
# ⛔ Never clobbers or shadows someone else's `af`: an existing <target> is replaced only when
#    it is already ours — a link to afleet/afleet.sh, or a copy carrying afleet's own header —
#    and an unrelated `af` anywhere on PATH wins. If our own <target> is already there (an
#    earlier, unguarded deploy made it), it is withdrawn so it stops shadowing that `af`.
#    Both install.sh and sync.sh's deploy_afleet (setup + every SessionEnd deploy) go
#    through here — a second, unguarded writer is what made this guard dead (CFG-507 repair).
install_af_shortcut() {
    local src="$1" target="$2" other
    if [[ -L "$target" || -e "$target" ]]; then
        if ! _af_is_ours "$target"; then
            echo "$target"; return 1
        fi
    fi
    if other="$(_af_unrelated_on_path "$target")"; then
        if [[ -L "$target" || -e "$target" ]]; then
            rm -f "$target"
        fi
        echo "$other"; return 1
    fi
    mkdir -p "$(dirname "$target")"
    if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
        rm -f "$target"
        cp -f "$src" "$target"
    else
        ln -sfn "afleet" "$target"
    fi
}

# True when <path> is the fleet's own af: a link to afleet/afleet.sh (dangling or not), or a
# copy carrying afleet's (or afleet-wrapper.sh's) own header.
_af_is_ours() {
    local path="$1"
    if [[ -L "$path" ]]; then
        case "$(basename "$(readlink "$path")")" in
            afleet|afleet.sh) return 0 ;;
            *) return 1 ;;
        esac
    fi
    head -n 3 "$path" 2>/dev/null | grep -qE '^# afleet(-wrapper\.sh)? — '
}

# Prints the first `af` file on PATH that is neither <target> itself nor ours; 1 if none.
# Only files count — a user's alias or function does not (the fleet ships no `af` alias).
_af_unrelated_on_path() {
    local target="$1" cand
    while IFS= read -r cand; do
        [[ "$cand" == /* ]] || continue
        [[ "$cand" -ef "$target" ]] && continue
        _af_is_ours "$cand" && continue
        echo "$cand"; return 0
    done < <(type -a -P af 2>/dev/null || true)
    return 1
}

# Install `swap`, the account command (setup/scripts/swap.sh, CFG-1174 D2), at <target> (normally
# ~/.local/bin/swap) as a link to <src>. Same contract and guard as install_af_shortcut: 0 when
# installed/refreshed; 1 with the path of an unrelated `swap` on stdout — at <target>, or anywhere
# on PATH, in which case our own earlier link is withdrawn — and nothing installed; 2 on native
# Windows, where swap.sh refuses to run (CFG-1178), so no link is made. Ours = a link to a swap.sh.
install_swap_shortcut() {
    local src="$1" target="$2" other
    if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then return 2; fi
    if [[ -L "$target" || -e "$target" ]]; then
        _swap_is_ours "$target" || { echo "$target"; return 1; }
    fi
    if other="$(_swap_unrelated_on_path "$target")"; then
        if [[ -L "$target" || -e "$target" ]]; then rm -f "$target"; fi
        echo "$other"; return 1
    fi
    mkdir -p "$(dirname "$target")"
    ln -sfn "$src" "$target"
}
_swap_is_ours() { [[ -L "$1" ]] && [[ "$(basename "$(readlink "$1")")" == swap.sh ]]; }
_swap_unrelated_on_path() {   # the first `swap` on PATH that is neither <target> nor ours; 1 if none
    local target="$1" cand
    while IFS= read -r cand; do
        [[ "$cand" == /* ]] || continue
        [[ "$cand" -ef "$target" ]] && continue
        _swap_is_ours "$cand" && continue
        echo "$cand"; return 0
    done < <(type -a -P swap 2>/dev/null || true)
    return 1
}

# ============================================================================
# DISTRO DETECTION
# ============================================================================

# Cached distro family
DETECTED_DISTRO=""

# Detect distro family from /etc/os-release
# Returns: debian, arch, fedora, or unknown
detect_distro() {
    if [[ -n "${DETECTED_DISTRO}" ]]; then
        echo "${DETECTED_DISTRO}"
        return
    fi
    if [[ "$(uname -s)" == "Darwin" ]]; then
        DETECTED_DISTRO="macos"
    elif [[ -f /etc/os-release ]]; then
        # shellcheck source=/dev/null
        . /etc/os-release
        case "${ID:-}" in
            ubuntu|debian|linuxmint|pop) DETECTED_DISTRO="debian" ;;
            arch|steamos|endeavouros|manjaro) DETECTED_DISTRO="arch" ;;
            fedora|rhel|centos|rocky|alma) DETECTED_DISTRO="fedora" ;;
            *) DETECTED_DISTRO="unknown" ;;
        esac
    else
        DETECTED_DISTRO="unknown"
    fi
    echo "${DETECTED_DISTRO}"
}

# Portable hostname — works on SteamOS (no hostname binary), macOS, WSL, etc.
get_hostname() {
    hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo "unknown"
}

# Check if running on SteamOS (Arch-based, immutable root FS)
is_steamos() {
    [[ -f /etc/os-release ]] && grep -qi 'steamos\|holo' /etc/os-release 2>/dev/null
}

# Check if running on WSL
is_wsl() {
    grep -qi microsoft /proc/version 2>/dev/null
}

# Cross-distro package installed check
check_pkg_installed() {
    local pkg="$1"
    local distro
    distro=$(detect_distro)
    case "${distro}" in
        debian) dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "install ok installed" ;;
        arch)
            # pacman -Qi doesn't work on package groups (e.g. base-devel).
            # Try individual package first, then check as group.
            pacman -Qi "${pkg}" &>/dev/null || { pacman -Sg "${pkg}" &>/dev/null && pacman -Qg "${pkg}" &>/dev/null; } ;;
        fedora) rpm -q "${pkg}" &>/dev/null ;;
        macos)  brew list --formula "${pkg}" &>/dev/null ;;
        *)      command -v "${pkg}" &>/dev/null ;;
    esac
}

# ============================================================================
# SHELL RC FILE DETECTION
# ============================================================================

# Detect the user's shell RC file path (.zshrc on macOS or when SHELL is zsh,
# .bashrc otherwise). Returns the full path (e.g., /home/user/.zshrc).
detect_shell_rc() {
    local distro
    distro=$(detect_distro)

    # macOS defaults to zsh since Catalina (10.15)
    if [[ "${distro}" == "macos" ]]; then
        echo "${HOME}/.zshrc"
        return
    fi

    # On Linux, check the user's login shell
    if [[ "${SHELL:-/bin/bash}" == */zsh ]]; then
        echo "${HOME}/.zshrc"
    else
        echo "${HOME}/.bashrc"
    fi
}

# Return just the filename (.zshrc or .bashrc) without the full path
detect_shell_rc_name() {
    basename "$(detect_shell_rc)"
}

# Ensure ~/.local/bin is on PATH for future shells (CFG-336, agent-fleet GH#3). Linux distros
# usually add it; Git Bash (MSYS2/Cygwin) does not, and afleet, af and git-credential-mcp live
# there. Appends a marked block to <shellrc> once; skips when the directory is already on this
# shell's PATH or the marker is present. Honours DRY_RUN. Git for Windows login shells source
# ~/.bashrc (its /etc/profile.d/bash_profile.sh creates a ~/.bash_profile that loads it).
# On native Windows it then also lists the folder on the Windows user PATH (CFG-1169): PowerShell
# and cmd never read a shell rc, and afx.cmd lives in that folder. Off native Windows nothing else runs.
ensure_local_bin_path() {
    local shellrc="$1"
    _ensure_local_bin_in_shellrc "$shellrc"
    if declare -F _is_native_windows >/dev/null && _is_native_windows; then
        ensure_windows_user_path
    fi
}

_ensure_local_bin_in_shellrc() {
    local shellrc="$1" marker="# agent-fleet: local bin path"
    if echo "$PATH" | tr ':' '\n' | grep -qxF "$HOME/.local/bin"; then
        return 0
    fi
    if grep -qF "$marker" "${shellrc}" 2>/dev/null; then
        return 0
    fi
    backup_file "${shellrc}"
    if [[ "${DRY_RUN}" == "false" ]]; then
        printf '\n%s\nexport PATH="$HOME/.local/bin:$PATH"\n' "$marker" >> "${shellrc}"
        log_success "Added ~/.local/bin to PATH in $(basename "${shellrc}")"
    else
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would add ~/.local/bin to PATH in $(basename "${shellrc}")"
    fi
}

# Native Windows only (CFG-1169; MG Q-AFX-WINPATH (a), 2026-12-01). Lists %USERPROFILE%\.local\bin on the
# Windows USER PATH — HKCU\Environment\Path, no admin needed — once, and says so in one line; nothing when the
# folder is already there in any spelling (case, trailing backslash, literal or %USERPROFILE% form). The value
# is read raw and written back as REG_EXPAND_SZ with the entry appended (setup/lib-winpath.sh), so existing
# %VARS% survive; setx (1024-char truncation) is never used. Honours DRY_RUN. Never fails the installer: when
# PowerShell does not answer or does not confirm, one warning names the manual step.
ensure_windows_user_path() {
    # shown: the log functions print with echo -e, which would read the \b of \bin as a backspace
    local entry='%USERPROFILE%\.local\bin' shown='%USERPROFILE%\\.local\\bin' raw
    local manual="add ${shown} to it yourself so that PowerShell and cmd find afx"
    if ! declare -F _winpath_read >/dev/null; then
        log_warn "setup/lib-winpath.sh not found — the Windows user PATH was left alone; ${manual}"
        return 0
    fi
    if ! raw=$(_winpath_read); then
        log_warn "Could not read the Windows user PATH (powershell.exe did not answer) — ${manual}"
        return 0
    fi
    if _winpath_contains "$raw" "$entry"; then
        return 0
    fi
    if [[ "${DRY_RUN}" != "false" ]]; then
        echo -e "${COLOR_YELLOW}[DRY RUN]${COLOR_RESET} Would add ${shown} to the Windows user PATH"
        return 0
    fi
    if _winpath_write "$(_winpath_append "$raw" "$entry")"; then
        log_success "Added ${shown} to your Windows user PATH — open a new PowerShell or cmd window to use afx"
    else
        log_warn "Could not add ${shown} to the Windows user PATH (powershell.exe did not confirm the write) — ${manual}"
    fi
}

# ============================================================================
# ARGUMENT PARSING
# ============================================================================

# Parse common command-line arguments
parse_common_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)
                DRY_RUN=true
                log_info "Dry-run mode enabled"
                shift
                ;;
            --verbose|-v)
                VERBOSE=true
                shift
                ;;
            --no-color)
                NO_COLOR=true
                shift
                ;;
            --reconfigure-mcp)
                RECONFIGURE_MCP=true
                export RECONFIGURE_MCP
                shift
                ;;
            --path-prefix)
                if [[ $# -lt 2 ]]; then
                    log_error "--path-prefix requires a value"
                    return 1
                fi
                PATH_PREFIX="$2"
                shift 2
                ;;
            --help|-h)
                return 1  # Signal caller to show help
                ;;
            *)
                log_warn "Unknown argument: $1"
                shift
                ;;
        esac
    done
    return 0
}

# ============================================================================
# UI HELPERS
# ============================================================================

# Prompt user for yes/no confirmation
prompt_yes_no() {
    local prompt="${1}" default="${2:-n}"
    local response
    if [[ "${default}" == "y" ]]; then
        read -r -p "${prompt} [Y/n]: " response
        [[ "${response}" =~ ^[Nn] ]] && return 1 || return 0
    else
        read -r -p "${prompt} [y/N]: " response
        [[ "${response}" =~ ^[Yy] ]] && return 0 || return 1
    fi
}

# Print bold header
print_header() {
    local msg="$*"
    echo ""
    echo -e "${COLOR_BOLD}${COLOR_BLUE}========================================${COLOR_RESET}"
    echo -e "${COLOR_BOLD}${COLOR_BLUE}${msg}${COLOR_RESET}"
    echo -e "${COLOR_BOLD}${COLOR_BLUE}========================================${COLOR_RESET}"
    echo ""
}

# Print step indicator
print_step() {
    local msg="$*"
    echo -e "${COLOR_BLUE}▶${COLOR_RESET} ${msg}"
}

# Print success message
print_success() {
    local msg="$*"
    echo -e "${COLOR_GREEN}✓${COLOR_RESET} ${msg}"
}

# Print warning message
print_warning() {
    local msg="$*"
    echo -e "${COLOR_YELLOW}⚠${COLOR_RESET} ${msg}"
}

# Print error message
print_error() {
    local msg="$*"
    echo -e "${COLOR_RED}✗${COLOR_RESET} ${msg}"
}
