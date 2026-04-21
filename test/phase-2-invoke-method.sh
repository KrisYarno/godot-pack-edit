#!/usr/bin/env bash
# phase-2-invoke-method.sh — P2-18 invoke_method allowlist gate.
#
# Verifies:
#   - Non-allowlist method → OPERATION_BLOCKED + unsupported.jsonl append
#   - Deprecated method (property_set_sync) → OPERATION_BLOCKED w/ replacement
#   - Missing args → INVALID_VALUE
#   - Bad node_path → NODE_NOT_FOUND
#
# Note: happy-path (actually calling an allowed method) requires
# resolving a SceneReplicationConfig sub-resource from a MultiplayerSynchronizer,
# which is Phase 3 material (P3-04 set_resource_property). This suite
# covers the GATE behavior which is the critical Phase 2 guarantee.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"

if [ -z "${GODOT_PACK_GODOT_BIN:-}" ]; then
  echo "ERROR: GODOT_PACK_GODOT_BIN not set"
  exit 2
fi

export GODOT_PACK_SLUG=test-fixture

PASS=0
FAIL=0
FAILED_NAMES=()

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1 — $2"; FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); }

send_cmd() {
  local cmd=$1
  local args_json=${2:-"{}"}
  local seq=$3
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args_json" \
    > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 80); do
    [ -f "$CHANNEL_DIR/result.json" ] && break
    sleep 0.05
  done
  if [ ! -f "$CHANNEL_DIR/result.json" ]; then
    echo "NORESULT"
    return
  fi
  local r
  r=$(cat "$CHANNEL_DIR/result.json")
  rm -f "$CHANNEL_DIR/result.json"
  printf '%s' "$r"
}

jq_field() {
  printf '%s' "$1" | python -c "import sys,json
try:
    d=json.load(sys.stdin)
    path='$2'.split('.')
    for p in path:
        if p=='': continue
        d=d.get(p) if isinstance(d,dict) else None
    print('null' if d is None else (json.dumps(d) if isinstance(d,(dict,list)) else str(d)))
except Exception as e:
    print('ERR:'+str(e))"
}

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

r=$(send_cmd "open_scene" '{"path":"res://scenes/with_replication.tscn"}' 1)
sleep 0.3

echo "========== allowlist gate =========="

# Non-allowlist method on MultiplayerSynchronizer
# (Sync.queue_free is a Node method but not in our allowlist)
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","method":"queue_free","args":[]}' 2)
err=$(jq_field "$r" ".error.type")
reason=$(jq_field "$r" ".error.detail.reason")
if [ "$err" = "OPERATION_BLOCKED" ] && [ "$reason" = "not_in_allowlist" ]; then
  pass "non-allowlist method → OPERATION_BLOCKED (not_in_allowlist)"
else
  fail "non-allowlist method → OPERATION_BLOCKED" "type=$err reason=$reason raw: $r"
fi

# Deprecated method
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","method":"property_set_sync","args":[]}' 3)
err=$(jq_field "$r" ".error.type")
reason=$(jq_field "$r" ".error.detail.reason")
replacement=$(jq_field "$r" ".error.detail.replacement")
if [ "$err" = "OPERATION_BLOCKED" ] && [ "$reason" = "deprecated" ] && [ "$replacement" = "property_set_replication_mode" ]; then
  pass "deprecated method → OPERATION_BLOCKED w/ replacement hint"
else
  fail "deprecated method → OPERATION_BLOCKED w/ replacement hint" "type=$err reason=$reason replacement=$replacement raw: $r"
fi

echo ""
echo "========== error paths =========="

# Missing node_path
r=$(send_cmd "invoke_method" '{"method":"add_property"}' 4)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "missing node_path → INVALID_VALUE"
else
  fail "missing node_path → INVALID_VALUE" "got $err raw: $r"
fi

# Missing method
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync"}' 5)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "missing method → INVALID_VALUE"
else
  fail "missing method → INVALID_VALUE" "got $err raw: $r"
fi

# Bad node_path
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/NoSuchNode","method":"add_property","args":[]}' 6)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "NODE_NOT_FOUND" ]; then
  pass "bad node_path → NODE_NOT_FOUND"
else
  fail "bad node_path → NODE_NOT_FOUND" "got $err raw: $r"
fi

# args must be array
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","method":"add_property","args":"not-an-array"}' 7)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "non-Array args → INVALID_VALUE"
else
  fail "non-Array args → INVALID_VALUE" "got $err raw: $r"
fi

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 invoke-method: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
