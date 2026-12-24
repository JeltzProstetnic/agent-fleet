#!/usr/bin/env bash
# CFG-1664 (review H3) — ONE fleet machine id per host, deployed into ~/.afd-env as AFD_MACHINE:
#   - setup/scripts/afd-machine-id.sh derives it from the machine overlay, or from the hostname where the overlay is
#     shared (setup/config/machines/<overlay>/afd-machine = @hostname: both Decks get distinct ids, never "steamos");
#   - secrets/vault-manage.sh deploy_afd_token writes the AFD_MACHINE line (it rewrites ~/.afd-env wholesale);
#   - sync-lib/deploy.sh deploy_afd_machine upserts the line at every deploy (no vault unlock needed).
# Fixtures only: a sandbox repo under TEST_TMPDIR with a generic machine map, a fake HOME; the real map, the real
# ~/.afd-env and the vault are never touched. Hostnames come from MACHINE_OVERRIDE.
source "$(dirname "$0")/test-helpers.sh"

ID_SCRIPT="$REPO_ROOT/setup/scripts/afd-machine-id.sh"
VAULT_SCRIPT="$REPO_ROOT/secrets/vault-manage.sh"
DEPLOY_SH="$REPO_ROOT/sync-lib/deploy.sh"

suite_header "afd-machine-id.sh + the AFD_MACHINE writers (CFG-1664 H3)"

# _stage <dir> — a sandbox repo: the real sync-lib/ and global/ linked in, the id script copied, a fixture map
# with generic hosts, overlays wsl / z8 / handheld-os (shared: afd-machine = @hostname) / lab (literal id)
_stage() {
    local d="$1"
    mkdir -p "$d/setup/scripts" "$d/setup/config/machines/"{wsl,z8,handheld-os,lab} "$d/home" "$d/secrets"
    ln -s "$REPO_ROOT/sync-lib" "$d/sync-lib"
    ln -s "$REPO_ROOT/global" "$d/global"
    cp "$ID_SCRIPT" "$d/setup/scripts/afd-machine-id.sh"
    cat > "$d/setup/config/machines/machine-map.conf" <<'MAP'
# fixture map — generic hosts, never the owner's
winbox-*            wsl
bigiron:alice       z8
handheld*           handheld-os
console*            handheld-os
labpc:bob           lab
MAP
    printf '# shared overlay\n@hostname\n' > "$d/setup/config/machines/handheld-os/afd-machine"
    printf 'lab-bench   # a literal id\n' > "$d/setup/config/machines/lab/afd-machine"
}

id_for() {  # <host:user> [extra env…] — the id the sandbox script prints for that host
    local d="$TEST_TMPDIR/repo" pair="$1"; shift
    env -u FLEET_MACHINE -u AFD_MACHINE -u SCHED_MACHINE MACHINE_OVERRIDE="$pair" "$@" bash "$d/setup/scripts/afd-machine-id.sh" 2>/dev/null
}

test_overlay_names_the_id() {
    _stage "$TEST_TMPDIR/repo"
    assert_eq "wsl" "$(id_for winbox-7:me)" "a one-machine overlay (wsl) is the id"
    assert_eq "z8" "$(id_for bigiron:alice)" "overlay z8 → z8"
}
run_test "afd-machine-id: the machine overlay names the id" test_overlay_names_the_id

test_shared_overlay_uses_the_hostname() {
    _stage "$TEST_TMPDIR/repo"
    local a b c
    a=$(id_for handheld:deck); b=$(id_for handheld2:deck); c=$(id_for console-9.lan:deck)
    assert_eq "handheld" "$a" "shared overlay (afd-machine @hostname): the first Deck is its hostname, not handheld-os"
    assert_eq "handheld2" "$b" "…the second Deck is ITS hostname"
    assert_neq "$a" "$b" "two machines on the shared overlay never get the same id"
    assert_eq "console-9" "$c" "the short (first-label), lowercase hostname"
    assert_not_contains "$a$b$c" "handheld-os" "the overlay's own name is never an id on a shared overlay"
}
run_test "afd-machine-id: a shared overlay derives each machine's id from its hostname" test_shared_overlay_uses_the_hostname

test_literal_marker_and_fallbacks() {
    _stage "$TEST_TMPDIR/repo"
    assert_eq "lab-bench" "$(id_for labpc:bob)" "an afd-machine file with a literal name is the id (comment stripped)"
    assert_eq "some-host" "$(id_for Some_Host.example.org:nobody)" "no overlay matches → the normalised short hostname"
    assert_eq "z8" "$(env -u MACHINE_OVERRIDE -u AFD_MACHINE FLEET_MACHINE=z8 bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" 2>/dev/null)" \
        "FLEET_MACHINE (the one-shell overlay override) is honoured"
    assert_eq "wsl" "$(id_for winbox-7:me SCHED_MACHINE=handheld-os AFD_MACHINE=stale)" "SCHED_MACHINE / an old AFD_MACHINE in the environment never decide the id"
    local out
    out=$(env -u FLEET_MACHINE MACHINE_OVERRIDE="winbox-7:me" bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" --explain)
    assert_contains "$out" "wsl the machine overlay" "--explain names the id and why"
}
run_test "afd-machine-id: literal marker, no-overlay fallback, FLEET_MACHINE, --explain" test_literal_marker_and_fallbacks


# ── writer 1: vault-manage.sh deploy_afd_token writes AFD_MACHINE ──
_vault_fixture='{"afd": {"url": "http://afd.example", "token": "FIXTURE_AFD_TOKEN"}, "telegram_bartl": {"bot_token": "PASTE_ME", "chat_id": "1"}}'
_stage_vault() {  # the two functions under test, extracted; run from the sandbox's secrets/ as the real script does
    local d="$1"
    _stage "$d"
    printf '%s\n' "$_vault_fixture" > "$d/secrets/vault.json"
    { sed -n '/^_vault_afd_machine()/,/^}/p' "$VAULT_SCRIPT"
      sed -n '/^deploy_afd_token()/,/^}/p' "$VAULT_SCRIPT"; } > "$d/secrets/fn.sh"
    grep -q '^_vault_afd_machine()' "$d/secrets/fn.sh" || { echo "  _vault_afd_machine() is not defined in $VAULT_SCRIPT"; return 1; }
    grep -q '^deploy_afd_token()' "$d/secrets/fn.sh" || { echo "  deploy_afd_token() is not defined in $VAULT_SCRIPT"; return 1; }
}
test_vault_deploy_writes_afd_machine() {
    local d="$TEST_TMPDIR/vault"
    _stage_vault "$d" || return 1
    ( cd "$d/secrets" && HOME="$d/home" env -u FLEET_MACHINE -u AFD_MACHINE MACHINE_OVERRIDE="handheld2:deck" \
        bash -c 'set -eu; source ./fn.sh; deploy_afd_token' ) > "$TEST_TMPDIR/vault.out" 2>&1
    assert_file_exists "$d/home/.afd-env" "deploy_afd_token wrote ~/.afd-env"
    assert_file_contains "$d/home/.afd-env" "AFD_MACHINE=handheld2" "…with AFD_MACHINE = this host's fleet id (the shared overlay → the hostname)"
    assert_file_contains "$d/home/.afd-env" "AFD_TOKEN=FIXTURE_AFD_TOKEN" "…and the token as before"
    assert_eq "1" "$(grep -c '^AFD_MACHINE=' "$d/home/.afd-env")" "exactly one AFD_MACHINE line"
    assert_eq "600" "$(stat -c %a "$d/home/.afd-env")" "mode 600"
    assert_contains "$(cat "$TEST_TMPDIR/vault.out")" "AFD_MACHINE" "the deploy says which id it wrote"
}
run_test "vault-manage deploy_afd_token writes AFD_MACHINE into ~/.afd-env" test_vault_deploy_writes_afd_machine

# ── writer 2: sync-lib/deploy.sh deploy_afd_machine upserts the line ──
_run_deploy_afd_machine() {  # <sandbox repo> <home> <host:user>
    ( set +eu
      SCRIPT_DIR="$1"; GLOBAL_DIR="$1/global"; export HOME="$2"
      source "$1/sync-lib/common.sh" >/dev/null 2>&1
      declare -F log_info >/dev/null || log_info() { echo "INFO $*"; }    # sync.sh's loggers, stubbed as test-machine-overlay does
      declare -F log_warn >/dev/null || log_warn() { echo "WARN $*"; }
      source "$DEPLOY_SH" >/dev/null 2>&1 || { echo "cannot source deploy.sh"; exit 1; }
      declare -F deploy_afd_machine >/dev/null || { echo "deploy_afd_machine is not defined in sync-lib/deploy.sh"; exit 1; }
      unset FLEET_MACHINE AFD_MACHINE SCHED_MACHINE
      export MACHINE_OVERRIDE="$3"
      deploy_afd_machine )
}
test_sync_deploy_upserts_afd_machine() {
    local d="$TEST_TMPDIR/repo" h="$TEST_TMPDIR/home"
    _stage "$d"; mkdir -p "$h"
    local out
    # 1. no ~/.afd-env yet → created, 600, the one line
    out=$(_run_deploy_afd_machine "$d" "$h" "winbox-7:me" 2>&1); local rc=$?
    assert_eq "0" "$rc" "deploy_afd_machine succeeds without a prior ~/.afd-env (out: $out)"
    assert_file_exists "$h/.afd-env" "…and creates it"
    assert_eq "AFD_MACHINE=wsl" "$(cat "$h/.afd-env")" "…holding exactly AFD_MACHINE=wsl"
    assert_eq "600" "$(stat -c %a "$h/.afd-env")" "…mode 600"
    # 2. an existing file with tokens and a STALE id → other lines kept byte for byte, the id replaced, one line
    printf 'AFD_URL=http://afd.example\nAFD_TOKEN=FIXTURE_TOKEN\nAFD_MACHINE=steamos\nAFD_TELEGRAM_CHAT_ID=1\n' > "$h/.afd-env"
    chmod 600 "$h/.afd-env"
    _run_deploy_afd_machine "$d" "$h" "handheld2:deck" >/dev/null 2>&1
    assert_eq "AFD_URL=http://afd.example|AFD_TOKEN=FIXTURE_TOKEN|AFD_MACHINE=handheld2|AFD_TELEGRAM_CHAT_ID=1" "$(paste -sd'|' "$h/.afd-env")" \
        "a stale AFD_MACHINE (the shared overlay name) is replaced in place; the other lines are untouched"
    assert_eq "600" "$(stat -c %a "$h/.afd-env")" "…still 600"
    # 3. already right → the file is not rewritten
    touch -d '2020-01-01 00:00:00' "$h/.afd-env"
    _run_deploy_afd_machine "$d" "$h" "handheld2:deck" >/dev/null 2>&1
    assert_eq "2020" "$(date -r "$h/.afd-env" +%Y)" "an up-to-date line leaves the file untouched (mtime kept)"
}
run_test "sync-lib deploy_afd_machine upserts AFD_MACHINE into ~/.afd-env (create / replace / no-op)" test_sync_deploy_upserts_afd_machine

# ── exit code: authoritative vs fallback (CFG-1667) ──
test_exit_code_authoritative_vs_fallback() {
    _stage "$TEST_TMPDIR/repo"
    local rc
    # Map match (overlay wsl) → authoritative, exit 0
    env -u FLEET_MACHINE MACHINE_OVERRIDE="winbox-7:me" bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a map/overlay match exits 0 (authoritative)"
    # Shared overlay with @hostname → authoritative, exit 0
    env -u FLEET_MACHINE MACHINE_OVERRIDE="handheld2:deck" bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a shared overlay (@hostname) exits 0 (authoritative)"
    # Literal afd-machine file → authoritative, exit 0
    env -u FLEET_MACHINE MACHINE_OVERRIDE="labpc:bob" bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a literal afd-machine file exits 0 (authoritative)"
    # No overlay match → fallback, exit 10
    env -u FLEET_MACHINE MACHINE_OVERRIDE="random-box:nobody" bash "$TEST_TMPDIR/repo/setup/scripts/afd-machine-id.sh" >/dev/null 2>&1; rc=$?
    assert_eq "10" "$rc" "no overlay match exits 10 (hostname fallback)"
}
run_test "afd-machine-id: exit code distinguishes authoritative (0) from hostname fallback (10)" test_exit_code_authoritative_vs_fallback

# ── deploy_afd_machine: fallback protection (CFG-1667) ──
test_deploy_fallback_keeps_existing() {
    local d="$TEST_TMPDIR/repo" h="$TEST_TMPDIR/home"
    _stage "$d"; mkdir -p "$h"
    # Seed an existing AFD_MACHINE from a previous authoritative deploy
    printf 'AFD_URL=http://afd.example\nAFD_TOKEN=tok\nAFD_MACHINE=wsl\n' > "$h/.afd-env"
    chmod 600 "$h/.afd-env"
    local out
    # Deploy with a host that has NO overlay match (fallback)
    out=$(_run_deploy_afd_machine "$d" "$h" "random-box:nobody" 2>&1)
    assert_file_contains "$h/.afd-env" "AFD_MACHINE=wsl" "fallback + existing value → existing kept"
    assert_not_contains "$(cat "$h/.afd-env")" "AFD_MACHINE=random-box" "…the fallback hostname is NOT written"
    assert_contains "$out" "keeping existing" "…a warning is printed"
}
run_test "deploy_afd_machine: hostname fallback does not overwrite an existing AFD_MACHINE" test_deploy_fallback_keeps_existing

test_deploy_fallback_writes_when_absent() {
    local d="$TEST_TMPDIR/repo" h="$TEST_TMPDIR/home"
    _stage "$d"; mkdir -p "$h"
    # No .afd-env at all
    local out
    out=$(_run_deploy_afd_machine "$d" "$h" "random-box:nobody" 2>&1); local rc=$?
    assert_eq "0" "$rc" "deploy succeeds"
    assert_file_exists "$h/.afd-env" "…creates the file"
    assert_file_contains "$h/.afd-env" "AFD_MACHINE=random-box" "fallback + no existing → the hostname is written"
}
run_test "deploy_afd_machine: hostname fallback writes when no prior AFD_MACHINE exists" test_deploy_fallback_writes_when_absent

test_deploy_map_replaces_existing() {
    local d="$TEST_TMPDIR/repo" h="$TEST_TMPDIR/home"
    _stage "$d"; mkdir -p "$h"
    # Seed a stale AFD_MACHINE
    printf 'AFD_MACHINE=old-stale-value\n' > "$h/.afd-env"
    chmod 600 "$h/.afd-env"
    _run_deploy_afd_machine "$d" "$h" "winbox-7:me" >/dev/null 2>&1
    assert_file_contains "$h/.afd-env" "AFD_MACHINE=wsl" "map answer + existing different → replaced"
    assert_not_contains "$(cat "$h/.afd-env")" "old-stale-value" "…the old value is gone"
}
run_test "deploy_afd_machine: a map/overlay answer replaces an existing different value" test_deploy_map_replaces_existing

# ── vault deploy_afd_token: fallback protection (CFG-1667) ──
test_vault_fallback_keeps_existing() {
    local d="$TEST_TMPDIR/vault"
    _stage_vault "$d" || return 1
    # Seed existing AFD_MACHINE in ~/.afd-env
    printf 'AFD_MACHINE=wsl\n' > "$d/home/.afd-env"
    chmod 600 "$d/home/.afd-env"
    local out
    # Deploy with a host that has no overlay match (fallback)
    out=$( env -C "$d/secrets" HOME="$d/home" env -u FLEET_MACHINE -u AFD_MACHINE MACHINE_OVERRIDE="random-box:nobody" \
        bash -c 'set -eu; source ./fn.sh; deploy_afd_token' 2>&1 )
    assert_file_contains "$d/home/.afd-env" "AFD_MACHINE=wsl" "fallback + existing → existing kept"
    assert_not_contains "$(cat "$d/home/.afd-env")" "AFD_MACHINE=random-box" "…fallback hostname not written"
    assert_contains "$out" "keeping existing" "…a warning is printed"
}
run_test "vault deploy_afd_token: hostname fallback does not overwrite existing AFD_MACHINE" test_vault_fallback_keeps_existing

test_vault_fallback_writes_when_absent() {
    local d="$TEST_TMPDIR/vault"
    _stage_vault "$d" || return 1
    local out
    out=$( env -C "$d/secrets" HOME="$d/home" env -u FLEET_MACHINE -u AFD_MACHINE MACHINE_OVERRIDE="random-box:nobody" \
        bash -c 'set -eu; source ./fn.sh; deploy_afd_token' 2>&1 )
    assert_file_contains "$d/home/.afd-env" "AFD_MACHINE=random-box" "fallback + no existing → hostname written"
}
run_test "vault deploy_afd_token: hostname fallback writes when no prior AFD_MACHINE" test_vault_fallback_writes_when_absent

test_vault_map_replaces_existing() {
    local d="$TEST_TMPDIR/vault"
    _stage_vault "$d" || return 1
    # Seed existing AFD_MACHINE
    printf 'AFD_MACHINE=old-value\n' > "$d/home/.afd-env"
    chmod 600 "$d/home/.afd-env"
    local out
    out=$( env -C "$d/secrets" HOME="$d/home" env -u FLEET_MACHINE -u AFD_MACHINE MACHINE_OVERRIDE="handheld2:deck" \
        bash -c 'set -eu; source ./fn.sh; deploy_afd_token' 2>&1 )
    assert_file_contains "$d/home/.afd-env" "AFD_MACHINE=handheld2" "map answer + existing different → replaced"
    assert_not_contains "$(cat "$d/home/.afd-env")" "old-value" "…old value gone"
}
run_test "vault deploy_afd_token: map answer replaces existing AFD_MACHINE" test_vault_map_replaces_existing

suite_summary
