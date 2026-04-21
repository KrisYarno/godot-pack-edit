#!/usr/bin/env bash
# phase-5-instance-scene.sh — P5.2-01 instance_scene command.
#
# Fills the gap create_node leaves: create_node only handles engine/
# user *classes*; consumers dropping an imported .fbx/.blend/.tscn
# under a parent need scene instancing. Discovered via smoke-test
# against a real horde-shooter project where scaffolding a weapon
# visual with an imported model was impossible through the prior API.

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
# Reset empty.tscn → instance target. with_subscene.tscn already has
# one instance baked in, so we'd confuse the baseline by using that.
r=$(send_cmd "open_scene" '{"path":"res://scenes/empty.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

echo "========== happy path: instance simple_hierarchy under root =========="
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
ok=$(jq_field "$r" "ok")
created=$(jq_field "$r" "result.created_path")
cls=$(jq_field "$r" "result.class")
sfp=$(jq_field "$r" "result.scene_file_path")
desc=$(jq_field "$r" "result.descendant_count")
# simple_hierarchy: Root → Player → [Collider, Mesh] — 3 descendants
if [ "$ok" = "True" ] && [ "$cls" = "Node3D" ] && [ "$sfp" = "res://scenes/simple_hierarchy.tscn" ] && [ "$desc" = "3" ]; then
  pass "happy path: created=$created class=$cls scene_file_path=$sfp desc=$desc"
else
  fail "happy path" "ok=$ok cls=$cls sfp=$sfp desc=$desc — $r"
fi

echo "========== override name =========="
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://scenes/simple_hierarchy.tscn","name":"MyInstance"}' $SEQ); SEQ=$((SEQ + 1))
name=$(jq_field "$r" "result.name")
created=$(jq_field "$r" "result.created_path")
if [ "$name" = "MyInstance" ] && [[ "$created" == *"/MyInstance" ]]; then
  pass "override name applied: name=$name path=$created"
else
  fail "override name" "name=$name created=$created — $r"
fi

echo "========== error paths =========="
# Missing parent_path
r=$(send_cmd "instance_scene" '{"packed_scene_path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "missing parent_path → INVALID_VALUE" || fail "missing parent_path" "$r"

# Missing packed_scene_path
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "missing packed_scene_path → INVALID_VALUE" || fail "missing packed_scene_path" "$r"

# Non-res:// path
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"/abs/path.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "non-res:// path → INVALID_VALUE" || fail "non-res:// path" "$r"

# Path with .. segment
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://foo/../bar.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass ".. segment → INVALID_VALUE" || fail ".. segment" "$r"

# Non-existent parent
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root/NoSuchNode","packed_scene_path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "NODE_NOT_FOUND" ] && pass "missing parent → NODE_NOT_FOUND" || fail "missing parent" "$r"

# Non-existent packed scene
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://scenes/no_such_scene.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "RESOURCE_NOT_FOUND" ] && pass "missing packed → RESOURCE_NOT_FOUND" || fail "missing packed" "$r"

# Not a PackedScene (feed a .tres)
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://resources/weapon_ak.tres"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "non-PackedScene → INVALID_VALUE" || fail "non-PackedScene" "$r"

# Reserved char in override name
r=$(send_cmd "instance_scene" '{"parent_path":"/root/Root","packed_scene_path":"res://scenes/simple_hierarchy.tscn","name":"Bad/Name"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_NODE_NAME" ] && pass "reserved char name → INVALID_NODE_NAME" || fail "reserved char name" "$r"

echo "========== save + reopen persists instance =========="
r=$(send_cmd "save_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
ok=$(jq_field "$r" "ok")
[ "$ok" = "True" ] || fail "save_scene" "$r"
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "open_scene" '{"path":"res://scenes/empty.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
r=$(send_cmd "get_tree" '{}' $SEQ); SEQ=$((SEQ + 1))
# After reopen, the scene should have at least one child named MyInstance
# (plus the original auto-named instance; both were saved).
persisted=$(printf '%s' "$r" | python -c "import sys,json; d=json.load(sys.stdin); kids=d.get('result',{}).get('root',{}).get('children',[]); print('yes' if any(c.get('name')=='MyInstance' for c in kids) else 'no')")
[ "$persisted" = "yes" ] && pass "reopen → MyInstance persists on disk" || fail "persistence" "kids=$(printf '%s' "$r" | python -c 'import sys,json; d=json.load(sys.stdin); print([c.get(\"name\") for c in d.get(\"result\",{}).get(\"root\",{}).get(\"children\",[])])')"

echo "========== quit =========="
r=$(send_cmd "quit" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
# Self-clean: revert fixture changes (save left MyInstance in empty.tscn)
cd "$REPO_ROOT"
git checkout -- test-fixture/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 5 instance-scene: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; exit 1; } || exit 0
