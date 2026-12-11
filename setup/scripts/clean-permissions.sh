#!/usr/bin/env bash
# Remove ACCUMULATED permission rules (`permissions.allow`) from project
# settings.local.json files.
#
# Why this exists: when Claude Code asks "Allow this tool?" and the user clicks
# Allow, it appends the pattern to the project's settings.local.json under
# permissions.allow. Per knowledge/claude-code-permissions.md a project-level
# `permissions` key REPLACES the global one rather than merging with it, so an
# accumulated allow-list silently shadows the whole global allow-list and every
# other command starts prompting.
#
# What goes, what stays (CFG-1179): only `permissions.allow` is stripped.
# `permissions.deny`, `permissions.ask` and every other key under `permissions`
# (`additionalDirectories`, CFG-1029) are deliberate and stay exactly as found —
# a `"deny": ["Artifact"]` used to be wiped together with the accumulated allow.
# An empty `deny: []` / `ask: []` carries no rule and is dropped with the allow;
# a block with nothing left in it is removed. A block without `allow` is not
# touched at all.
#
# Why the marker exists: stripping is right for rules nobody meant to create
# and wrong for ones the user wrote on purpose. This script used to delete both.
# The user authored a project allow-list on 2026-08-15 so an unattended run would not
# stop on prompts; it was deleted at the next session start, because the script
# runs unconditionally from SessionStart check 4.1. An authored block could not
# survive one session boundary.
#
#   To protect a project's permissions block:
#       touch <project>/.claude/.permissions-authored
#
#   Trade-off that comes with it, stated once: a protected block still REPLACES
#   the global permissions for that project. It must therefore be COMPLETE — any
#   command not listed in it will prompt, global settings notwithstanding.
#
# Anything not protected is still cleaned, but the whole `permissions` block as it
# was before the strip is first written to
#   ${XDG_STATE_HOME:-$HOME/.local/state}/agent-fleet/permissions-backups/<project>/.permissions-backup-<timestamp>.json
# (root overridable with CLEAN_PERMS_BACKUP_ROOT), so the operation is recoverable
# rather than final. OUTSIDE the project on purpose (CFG-1180): the backup used to
# land in <project>/.claude/, an untracked file in a git repo, and in ~/agent-fleet
# it made the shutdown template-push abort ("Template repo has uncommitted
# changes") on every shutdown from 2026-11-30 on.
#
# Usage: bash clean-permissions.sh [search_root]
#   search_root defaults to $HOME

set -uo pipefail   # deliberately NOT -e: one unreadable project must not abort
                   # the sweep, and this runs from a SessionStart hook.

SEARCH_ROOT="${1:-$HOME}"
MARKER_NAME=".permissions-authored"
BACKUP_ROOT="${CLEAN_PERMS_BACKUP_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-fleet/permissions-backups}"
CLEANED=0
PROTECTED=0

_strip_permissions() {
    # Strip permissions.allow from $1, writing the pre-strip block to $2 first.
    # rc 0 = stripped, 1 = nothing to do / unparseable (file left untouched).
    if command -v python3 >/dev/null 2>&1; then
        _strip_permissions_py "$1" "$2"
    elif command -v node >/dev/null 2>&1; then
        _strip_permissions_node "$1" "$2"
    else
        return 1
    fi
}

_strip_permissions_py() {
    python3 -I - "$1" "$2" <<'PY' 2>/dev/null
import json, sys
src, backup = sys.argv[1], sys.argv[2]
try:
    with open(src) as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)                      # unparseable: leave the file exactly as found
perms = data.get('permissions') if isinstance(data, dict) else None
if not isinstance(perms, dict) or 'allow' not in perms:
    sys.exit(1)                      # nothing accumulated (or not a block we understand)
original = dict(perms)               # the block as found — what the backup holds
del perms['allow']
for k in ('deny', 'ask'):            # an empty list is no rule: leave no husk behind
    if perms.get(k) == []:
        del perms[k]
if not perms:
    del data['permissions']
with open(backup, 'w') as fh:        # back up BEFORE the destructive write
    json.dump({'permissions': original}, fh, indent=2)
    fh.write('\n')
with open(src, 'w') as fh:
    json.dump(data, fh, indent=2)
    fh.write('\n')
PY
}

_strip_permissions_node() {
    node -e '
const fs = require("fs");
const [src, backup] = process.argv.slice(1);
let data;
try { data = JSON.parse(fs.readFileSync(src, "utf8")); } catch (e) { process.exit(1); }
const isObj = v => typeof v === "object" && v !== null && !Array.isArray(v);
const perms = isObj(data) ? data.permissions : undefined;
if (!isObj(perms) || !("allow" in perms)) process.exit(1);
const original = Object.assign({}, perms);
delete perms.allow;
for (const k of ["deny", "ask"]) if (Array.isArray(perms[k]) && perms[k].length === 0) delete perms[k];
if (Object.keys(perms).length === 0) delete data.permissions;
fs.writeFileSync(backup, JSON.stringify({permissions: original}, null, 2) + "\n");
fs.writeFileSync(src, JSON.stringify(data, null, 2) + "\n");
' "$1" "$2" 2>/dev/null
}

while IFS= read -r slj; do
    [ -f "$slj" ] || continue
    grep -q '"permissions"' "$slj" 2>/dev/null || continue

    claude_dir="$(dirname "$slj")"

    # User-authored block — never touched, and no backup churn either.
    if [ -e "$claude_dir/$MARKER_NAME" ]; then
        PROTECTED=$((PROTECTED + 1))
        continue
    fi

    # Backup OUTSIDE the project (CFG-1180): <root>/<project-name>/. If the dir cannot be
    # made, the backup write fails and the strip is skipped — never strip unbacked.
    backup_dir="$BACKUP_ROOT/$(basename "$(dirname "$claude_dir")")"
    mkdir -p "$backup_dir" 2>/dev/null || true
    backup="$backup_dir/.permissions-backup-$(date +%Y%m%dT%H%M%S).json"
    if _strip_permissions "$slj" "$backup"; then
        CLEANED=$((CLEANED + 1))
    else
        rm -f "$backup" 2>/dev/null || true   # nothing removed ⇒ no stray backup
    fi
done < <(find "$SEARCH_ROOT" -maxdepth 3 -path '*/.claude/settings.local.json' -type f 2>/dev/null)

if [[ $CLEANED -gt 0 ]]; then
    echo "Cleaned permissions.allow from $CLEANED settings.local.json file(s) (deny/ask kept; backups under $BACKUP_ROOT/<project>/)"
    echo "  To keep one: touch <project>/.claude/$MARKER_NAME"
fi
if [[ $PROTECTED -gt 0 ]]; then
    echo "Kept $PROTECTED user-authored permissions block(s) ($MARKER_NAME present)"
fi

exit 0
