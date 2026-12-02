#!/usr/bin/env bash
# Shared shell aliases — deployed by agent-fleet sync.sh to ~/.cfg-aliases.sh
# Machine-specific aliases stay in machine-local files (e.g., ~/infrastructure/workstation/wsl/aliases.sh)

# DOS-style shortcuts
alias cls='clear'
alias md='mkdir -p'

# Fleet tools: NO `af` alias here (CFG-507). `af` is the ~/.local/bin/af link deploy_afleet makes
# through install_af_shortcut, which never installs over an unrelated af on PATH. An alias here
# was unguarded — it shadowed the user's own af in every interactive shell. Use `afleet`.

# claude-swap (`afx cswap-setup` installs the pinned version): multi-account switcher. cswap takes ~/.claude as
# the default profile, but the live config here is the mclaude mirror (the ~/.claude copy is dead), so every
# call goes through agent-fleet's setup/scripts/cswap-fleet.sh (shim HOME; `cswap confirm`; CFG-917).
# The repo: CFG_FLEET_DIR (explicit override), else CONFIG_REPO (the settings env every session carries),
# else ~/agent-fleet — a repo-name literal template-push rewrites downstream (sanitize=, CFG-1174).
cswap() {
    local f="${CFG_FLEET_DIR:-${CONFIG_REPO:-$HOME/agent-fleet}}/setup/scripts/cswap-fleet.sh"
    if [ -f "$f" ]; then bash "$f" "$@"; else command cswap "$@"; fi
}
