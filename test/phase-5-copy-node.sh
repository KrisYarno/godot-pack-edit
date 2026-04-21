#!/usr/bin/env bash
# phase-5-copy-node.sh — P5-15 copy_node test matrix.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"

[ -z "${GODOT_PACK_GODOT_BIN:-}" ] && { echo "ERROR: GODOT_PACK_GODOT_BIN not set"; exit 2; }
export GODOT_PACK_SLUG=test-fixture

PASS=0; FAIL=0; FAILED_NAMES=()
pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1 — $2"; FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); }

send_cmd() {
  local cmd=$1 args_json=${2:-"{}"} seq=$3
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args_json" > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 200); do [ -f "$CHANNEL_DIR/result.json" ] && break; sleep 0.05; done
  [ ! -f "$CHANNEL_DIR/result.json" ] && { echo "NORESULT"; return; }
  local r; r=$(cat "$CHANNEL_DIR/result.json"); rm -f "$CHANNEL_DIR/result.json"; printf '%s' "$r"
}

jq_field() {
  printf '%s' "$1" | python -c "import sys,json
try:
    d = json.load(sys.stdin)
    for k in '$2'.split('.'):
        if k.isdigit(): d = d[int(k)]
        else: d = d.get(k)
        if d is None: break
    print('' if d is None else d)
except Exception:
    print('')"
}

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

SEQ=1
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

echo "========== copy happy path (auto-rename + groups) =========="
# Enemy1 is in groups [enemies, spawned]. Copy under Root → should
# auto-rename (Enemy12 or similar) and preserve groups.
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/Enemy1","parent_path":"/root/Root"}' $SEQ); SEQ=$((SEQ + 1))
created=$(jq_field "$r" "result.created_path")
owner=$(jq_field "$r" "result.owner_path")
if [ -n "$created" ] && [[ "$created" != "/root/Root/Enemy1" ]] && [ "$owner" = "/root/Root" ]; then
  pass "copy auto-rename: $created, owner=$owner"
else
  fail "copy happy" "created=$created owner=$owner — $r"
fi

# Clone should be in same groups as source
r=$(send_cmd "get_node_info" "{\"node_path\":\"$created\"}" $SEQ); SEQ=$((SEQ + 1))
groups=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
print(','.join(d.get('result',{}).get('groups',[])))")
if [[ "$groups" == *"enemies"* ]] && [[ "$groups" == *"spawned"* ]]; then
  pass "clone preserves groups: $groups"
else
  fail "clone groups" "groups=$groups — $r"
fi

echo "========== duplicate_scripts=false strips clone's script =========="
# Source: create a temp node under Root with a script attached, then copy
# with duplicate_scripts=false. Clone should not have the script.
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"ScriptedSrc"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "attach_script" '{"path":"/root/Root/ScriptedSrc","script_path":"res://scripts/test_target.gd"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/ScriptedSrc","parent_path":"/root/Root","new_name":"StrippedClone","duplicate_scripts":false}' $SEQ); SEQ=$((SEQ + 1))
strip_created=$(jq_field "$r" "result.created_path")
if [ -n "$strip_created" ]; then
  r=$(send_cmd "get_node_info" "{\"node_path\":\"$strip_created\"}" $SEQ); SEQ=$((SEQ + 1))
  script_path=$(jq_field "$r" "result.script")
  [ -z "$script_path" ] || [ "$script_path" = "None" ] && pass "duplicate_scripts=false: clone has no script" || fail "duplicate_scripts=false" "clone still has script=$script_path"
else
  fail "duplicate_scripts=false setup" "create_path empty — $r"
fi

echo "========== descendant_count result field =========="
# Source Enemy1 is a leaf Node3D (no children). descendant_count=0.
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/Enemy1","parent_path":"/root/Root","new_name":"LeafCopy"}' $SEQ); SEQ=$((SEQ + 1))
dcount=$(jq_field "$r" "result.descendant_count")
[ "$dcount" = "0" ] && pass "descendant_count=0 for leaf clone" || fail "descendant_count" "got $dcount — $r"

echo "========== INVALID_OPERATION for source==scene_root =========="
r=$(send_cmd "copy_node" '{"source_path":"/root/Root","parent_path":"/root/Root"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_OPERATION" ] && pass "source=scene_root → INVALID_OPERATION" || fail "source=root" "$r"

echo "========== INVALID_NODE_NAME =========="
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/Enemy1","parent_path":"/root/Root","new_name":"Bad/Name"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_NODE_NAME" ] && pass "new_name with slash → INVALID_NODE_NAME" || fail "new_name reserved" "$r"

echo "========== INVALID_PARENT cycle reject =========="
# Copy Pickup1 under Root/Pickup1 itself (not a real cycle test since
# Pickup1 has no children; but we can test with Enemy1 under Enemy1)
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/Enemy1","parent_path":"/root/Root/Enemy1"}' $SEQ); SEQ=$((SEQ + 1))
etype=$(jq_field "$r" "error.type")
[ "$etype" = "INVALID_PARENT" ] && pass "cycle (source==parent) → INVALID_PARENT" || fail "cycle" "etype=$etype — $r"

echo "========== save + reopen persists clone =========="
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/with_groups_saved.tscn"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups_saved.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "get_node_info" "{\"node_path\":\"$created\"}" $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "ok")" = "True" ] && pass "clone persists to disk (reopen finds $created)" || fail "reopen persist" "$r"

"$WRAPPER" quit >/dev/null 2>&1 || true
rm -f "$FIXTURE/scenes/with_groups_saved.tscn"

echo ""
echo "================================================================"
echo "Phase 5 copy-node: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
