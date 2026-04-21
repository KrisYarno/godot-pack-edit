#!/usr/bin/env bash
# phase-2-scene-editing.sh — P2-20 integrated happy-path.
# See dev-plan §P2-20 + design §8.2.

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

jq_ok() {
  printf '%s' "$1" | python -c "import sys,json
try:
    print('1' if json.load(sys.stdin).get('ok') else '0')
except Exception:
    print('0')"
}

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== 8-step happy-path flow =========="
SEQ=1

r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "1. open_scene simple_hierarchy" || fail "1. open_scene" "$r"
sleep 0.3

r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"SceneEditing"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "2. create_node SceneEditing" || fail "2. create_node" "$r"

r=$(send_cmd "rename_node" '{"path":"/root/Root/SceneEditing","name":"Edited"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "3. rename_node SceneEditing → Edited" || fail "3. rename_node" "$r"

r=$(send_cmd "set_property" '{"node_path":"/root/Root/Edited","property_name":"position","value":{"__type":"Vector3","x":10,"y":20,"z":30}}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "4. set_property position=(10,20,30)" || fail "4. set_property" "$r"

r=$(send_cmd "attach_script" '{"path":"/root/Root/Edited","script_path":"res://scripts/test_target.gd"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "5. attach_script test_target.gd" || fail "5. attach_script" "$r"

r=$(send_cmd "add_to_group" '{"path":"/root/Root/Edited","group":"scene_editing_test"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_ok "$r")" = "1" ] && pass "6. add_to_group scene_editing_test" || fail "6. add_to_group" "$r"

r=$(send_cmd "save_scene" "{}" $SEQ); SEQ=$((SEQ + 1))
saved=$(printf '%s' "$r" | python -c 'import sys,json; print(json.load(sys.stdin).get("result",{}).get("saved",False))')
[ "$saved" = "True" ] && pass "7. save_scene → saved=true" || fail "7. save_scene" "saved=$saved raw: $r"

r=$(send_cmd "close_scene" "{}" $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

r=$(send_cmd "get_node_info" '{"node_path":"/root/Root/Edited"}' $SEQ); SEQ=$((SEQ + 1))
ok_round=$(jq_ok "$r")
if [ "$ok_round" = "1" ] && \
   printf '%s' "$r" | grep -q '"script":"res://scripts/test_target.gd"' && \
   printf '%s' "$r" | grep -q 'scene_editing_test' ; then
  pass "8. reopen: Edited persists with script + group"
else
  fail "8. reopen: Edited persists" "ok=$ok_round raw: $r"
fi

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 scene-editing: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
