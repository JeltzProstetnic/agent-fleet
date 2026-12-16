#!/usr/bin/env bash
# test-settings-vendor-lockout.sh — the fleet keeps vendor cloud features off: auto memory, Artifact
# publishing, claude.ai connectors and cloud routines (RemoteTrigger). The template settings carry the
# switches; json-merge.py must carry them into every machine's live settings (deny = union,
# disableClaudeAiConnectors = base wins). Tests the merged artifact json-merge.py writes, not only the template.
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MERGE="$REPO/setup/scripts/json-merge.py"
BASE="$REPO/setup/config/settings.json"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
# lockout <settings.json> → "AUTO_MEMORY ARTIFACT CONNECTORS DENY" as measured
lockout() {
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1])); env = d.get("env", {}); deny = d.get("permissions", {}).get("deny", [])
want = ["RemoteTrigger", "Artifact", "ArtifactComments", "ArtifactData"]
print(env.get("CLAUDE_CODE_DISABLE_AUTO_MEMORY", "-"), env.get("CLAUDE_CODE_DISABLE_ARTIFACT", "-"),
      d.get("disableClaudeAiConnectors", "-"), "+".join(w for w in want if w in deny) or "-")' "$1"
}
WANT="1 1 True RemoteTrigger+Artifact+ArtifactComments+ArtifactData"

echo "test-settings-vendor-lockout.sh"

got=$(lockout "$BASE")
[[ "$got" == "$WANT" ]] && ok "template carries every lockout switch (got: $got)" || bad "template carries every lockout switch (want: $WANT, got: $got)"

echo '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"SECRET":"x"}}' > "$TMP/live-none.json"
python3 "$MERGE" "$BASE" "$TMP/live-none.json" /nonexistent > "$TMP/out1.json"
got=$(lockout "$TMP/out1.json")
[[ "$got" == "$WANT" ]] && ok "merge into a live settings without them adds them all (got: $got)" || bad "merge into a bare live settings adds them all (want: $WANT, got: $got)"

echo '{"disableClaudeAiConnectors":false,"permissions":{"deny":["Bash(rm -rf /:*)"]},"env":{"CLAUDE_CODE_DISABLE_ARTIFACT":"0"}}' > "$TMP/live-drift.json"
python3 "$MERGE" "$BASE" "$TMP/live-drift.json" /nonexistent > "$TMP/out2.json"
got=$(python3 -c "import json;print(json.load(open('$TMP/out2.json')).get('disableClaudeAiConnectors'))")
[[ "$got" == "True" ]] && ok "base wins over a live disableClaudeAiConnectors=false (got: $got)" || bad "base wins over a live disableClaudeAiConnectors=false (got: $got)"
got=$(python3 -c "import json;d=json.load(open('$TMP/out2.json'))['permissions']['deny'];print(all(x in d for x in ['Bash(rm -rf /:*)','RemoteTrigger','Artifact']))")
[[ "$got" == "True" ]] && ok "deny is the union: the live deny entry and the template's lockout entries both survive (got: $got)" || bad "deny is the union of live and template (got: $got)"

sec=$(python3 -c "import json;print(json.load(open('$TMP/out1.json'))['env'].get('SECRET'))")
[[ "$sec" == "x" ]] && ok "live env secrets survive (got: $sec)" || bad "live env secrets survive (got: $sec)"

echo "  Passed:  $PASS"
echo "  Failed:  $FAIL"
[[ $FAIL -eq 0 ]]
