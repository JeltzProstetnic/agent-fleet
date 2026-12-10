#!/usr/bin/env bash
# E2E: AFOS alpha 0.1 on a fresh install, its first run end to end (CFG-1327 S2, UN-091; S1 for the install). Runs inside the
# e2e-podman.sh container (`e2e-podman.sh --test afos [--source <tree>]`), never on a machine of yours.
#
#   - the installer's default is no: no ~/.config/afos/installed after a non-interactive setup.sh (Q-1327-9)
#   - `afos.sh install` puts the `afos` command in ~/.local/bin; `afos start` serves on 127.0.0.1:8431
#   - no owner overlay in the install; the team is the five roles
#   - the first run (fleet-session.sh replaced by a stub Coordinator for the test): the chat only, the DON'T PANIC art;
#     "Start the Coordinator" = fleet-session.sh start <config project>, after the minimal registry a fresh template lacks;
#     the technical part while .setup-pending is there;
#     "what may I read" offers only sources that exist; the desk proposal; the desk step ends it, the unticked widget hidden;
#     "Run onboarding again" starts it over
#   - `afos stop` stops it
#
# Expects: agent-fleet at ~/agent-fleet, setup.sh already run (e2e-podman.sh does both). Needs python3, curl, tmux (installed
# with dnf here when missing).
set -euo pipefail

REPO="$HOME/agent-fleet"
PORT=8431
BASE="http://127.0.0.1:$PORT"
COORD="$(basename "$REPO")"
FS="$REPO/setup/scripts/fleet-session.sh"
STUB_DIR="$(mktemp -d)"

# Safety: this test replaces fleet-session.sh and starts AFOS on the live port — a container only.
if [[ -f "$HOME/cfg-agent-fleet/.git/HEAD" || ! -d "$REPO" ]]; then
    echo "ERROR: not an E2E container (a personal config repo here, or no ~/agent-fleet)." >&2
    echo "Run only in isolation: bash setup/scripts/e2e-podman.sh --test afos [--source <agent-fleet tree>]" >&2
    exit 1
fi
if curl -s -o /dev/null --max-time 2 "$BASE/"; then
    echo "ERROR: something already answers on $BASE — refusing to touch it." >&2
    exit 1
fi

PASS=0
FAIL=0
ERRORS=""
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); ERRORS="${ERRORS}\n  FAIL: $1"; echo "  FAIL $1"; }
assert() {   # assert <what> <expected> <actual>
    if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi
}
# j <python expression over d> — reads JSON on stdin
j() { python3 -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }
get() { curl -s --max-time 30 "$BASE$1"; }
post() { curl -s --max-time 60 -H 'Content-Type: application/json' -d "$2" "$BASE$1"; }
step_now() { get /api/firstrun | j 'd.get("step")'; }
wait_step() {   # wait_step <step> — the sessions list is cached for 10 s, so up to 30 s
    local want="$1" s=""
    for _ in $(seq 1 30); do s=$(step_now); [[ "$s" == "$want" ]] && break; sleep 1; done
    echo "$s"
}

cleanup() {
    bash "$REPO/setup/scripts/afos.sh" stop >/dev/null 2>&1 || true
    [[ -f "$FS.e2e-orig" ]] && mv -f "$FS.e2e-orig" "$FS"
    rm -rf "$STUB_DIR"
}
trap cleanup EXIT

echo "=== AFOS alpha 0.1: install and first run (CFG-1327 S2) ==="
command -v tmux >/dev/null 2>&1 || dnf install -y -q tmux >/dev/null 2>&1 || true
command -v tmux >/dev/null 2>&1 && ok "tmux present" || bad "tmux missing and not installable"

# --- the install (S1) ---
assert "the installer's default is no (Q-1327-9)" "absent" "$([[ -f "$HOME/.config/afos/installed" ]] && echo present || echo absent)"
bash "$REPO/setup/scripts/afos.sh" install >/dev/null
assert "afos install writes the marker" "present" "$([[ -f "$HOME/.config/afos/installed" ]] && echo present || echo absent)"
assert "afos install puts the command on ~/.local/bin" "$REPO/setup/scripts/afos.sh" "$(readlink -f "$HOME/.local/bin/afos")"
assert "no owner overlay in the install" "absent" "$([[ -d "$REPO/prototypes/aos-shell/owner" ]] && echo present || echo absent)"

# --- the stub Coordinator: fleet-session.sh lists it once started, and records the start ---
cp -p "$FS" "$FS.e2e-orig"
cat > "$FS" <<EOF
#!/usr/bin/env bash
case "\$1" in
  list) cat "$STUB_DIR/list.txt" 2>/dev/null; exit 0 ;;
  start) echo "\$2: idle, pid 4242, context 3 %" >> "$STUB_DIR/list.txt"; echo "\$*" >> "$STUB_DIR/calls.txt" ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$FS"

had_pending=$([[ -f "$REPO/.setup-pending" ]] && echo yes || echo no)
started=$("$HOME/.local/bin/afos" start 2>&1) || true
up=no
for _ in $(seq 1 20); do curl -s -o /dev/null --max-time 2 "$BASE/" && { up=yes; break; }; sleep 1; done
assert "afos start serves on 127.0.0.1:$PORT" "yes" "$up"
if [[ "$up" != yes ]]; then
    echo "--- afos start ---"; echo "$started" | tail -20
    echo "--- the server's log ---"; tail -40 /tmp/aos-shell.log 2>/dev/null || true
    echo -e "\nE2E AFOS: $PASS passed, $((FAIL + 1)) failed$ERRORS"; exit 1
fi
assert "afos status says it runs" "0" "$("$HOME/.local/bin/afos" status >/dev/null 2>&1; echo $?)"

# --- the first run: the chat only, the art, the Coordinator first ---
state=$(get /api/state)
assert "a fresh AFOS is in its first run" "True coordinator" "$(echo "$state" | j 'd["first_run"], d["firstrun"]["step"]' | tr -d "(),'")"
assert "the team is the five roles" "Coder,Companion,Coordinator,Designer,Legal advisor" \
    "$(echo "$state" | j '",".join(sorted(t["name"] for t in d["items"]["team"]))')"
fr=$(get /api/firstrun)
assert "the DON'T PANIC art" "True" "$(echo "$fr" | j '"Starting Agent Fleet." in d["art"] and "██████╗" in d["art"]')"
assert "the Coordinator is the config project" "$COORD" "$(echo "$fr" | j 'd["coordinator"]')"
page=$(get /)
assert "the page carries the first run" "yes" "$([[ "$page" == *'/firstrun.js'* && "$page" == *'/firstrun-ui.js'* ]] && echo yes || echo no)"

# --- Start the Coordinator: fleet-session.sh start <config project>; a fresh template has no registry.md until af runs, so
#     the first run writes afleet's minimal one (the config project only) first ---
had_registry=$([[ -f "$REPO/registry.md" ]] && echo yes || echo no)
assert "Start the Coordinator answers ok" "True" "$(post /api/firstrun '{"op": "start"}' | j 'd.get("ok")')"
assert "fleet-session.sh start <config project>" "yes" "$(grep -q "^start $COORD " "$STUB_DIR/calls.txt" 2>/dev/null && echo yes || echo no)"
if [[ "$had_registry" == no ]]; then
    assert "the minimal registry names the config project" "1" "$(grep -c "^| $COORD | P1 | — | \`~/$COORD\` |" "$REPO/registry.md" 2>/dev/null || echo 0)"
fi
if [[ "$had_pending" == yes ]]; then
    assert "the technical part runs in the Coordinator's chat while .setup-pending is there" "technical" "$(wait_step technical)"
    rm -f "$REPO/.setup-pending"   # what the Coordinator's first-run refinement does at its end
fi
assert "what may I read follows" "read" "$(wait_step read)"

# --- what may I read: only what exists ---
fr=$(get /api/firstrun)
assert "every source offered exists on this machine" "True" \
    "$(echo "$fr" | j 'all(s["exists"] and (s["id"] == "probes" or __import__("os").path.isfile(s["path"])) for s in d["sources"])')"
assert "no source outside this fleet or home" "True" \
    "$(echo "$fr" | j 'all(s["id"] == "probes" or s["path"].startswith(__import__("os").path.expanduser("~")) for s in d["sources"])')"
first_src=$(echo "$fr" | j '(d["sources"] or [{"id": ""}])[0]["id"]')
if [[ -n "$first_src" ]]; then
    post /api/permission "{\"source\": \"$first_src\", \"state\": \"granted\"}" >/dev/null
    assert "Allow on $first_src" "granted" "$(get /api/firstrun | j '[s["state"] for s in d["sources"]][0]')"
fi
assert "Next: the desk" "desk" "$(post /api/firstrun '{"op": "read"}' | j 'd["step"]')"

# --- the desk proposal and the end of the first run ---
assert "the desk proposal: five widgets, all ticked" "projects,next,people,topics,entertainment True" \
    "$(get /api/firstrun | j '",".join(w["key"] for w in d["desk"]) + " " + str(all(w["on"] for w in d["desk"]))')"
assert "Start: the full desk" "None" "$(post /api/firstrun '{"op": "desk", "hide": ["entertainment"]}' | j 'd["step"]')"
state=$(get /api/state)
assert "the first run is over" "False False" "$(echo "$state" | j 'd["first_run"], d["firstrun"]["active"]' | tr -d "(),'")"
assert "the unticked widget is hidden, the chat is not" "True False" \
    "$(echo "$state" | j 'd["areas"]["entertainment"]["hidden"], d["areas"]["chat"]["hidden"]' | tr -d "(),'")"
assert "the marker state/onboarded" "present" \
    "$([[ -f "$REPO/prototypes/aos-shell/state/onboarded" ]] && echo present || echo absent)"

# --- Run onboarding again ---
assert "restart: the first run again (the Coordinator runs, the setup is done)" "read" "$(post /api/firstrun '{"op": "restart"}' | j 'd["step"]')"

# --- stop ---
"$HOME/.local/bin/afos" stop >/dev/null 2>&1 || true
gone=no
for _ in $(seq 1 10); do curl -s -o /dev/null --max-time 2 "$BASE/" || { gone=yes; break; }; sleep 1; done
assert "afos stop stops it" "yes" "$gone"

echo ""
echo "E2E AFOS: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then
    echo -e "$ERRORS"
    exit 1
fi
