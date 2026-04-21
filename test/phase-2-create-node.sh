#!/usr/bin/env bash
# phase-2-create-node.sh — P2-10 create_node tests.
#
# Verifies:
#   - create_node with minimal args (parent + class) → node created
#   - Explicit name honored
#   - owner_path == scene root (MANDATORY per design §5.2)
#   - get_tree reflects new node under parent
#   - save_scene after create → saved=true (dirty flag set)
#   - reopen scene → node persists (owner is correct)
#   - Error paths: missing args, bad parent, bad class, non-Node class,
#     reserved name chars

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
SCENE_REL="scenes/simple_hierarchy.tscn"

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

# Setup
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

# Open fixture with known structure: /root/Root, /root/Root/Player, ...
r=$(send_cmd "open_scene" "{\"path\":\"res://$SCENE_REL\"}" 1)
if [ "$(jq_field "$r" ".ok")" != "True" ]; then
  echo "FATAL: open_scene failed"
  "$WRAPPER" quit >/dev/null
  git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true
  exit 1
fi
sleep 0.3

echo "========== happy path =========="

# Minimal create: parent="/root/Root", class_name="Node3D", no name
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D"}' 2)
ok=$(jq_field "$r" ".ok")
created=$(jq_field "$r" ".result.created_path")
owner=$(jq_field "$r" ".result.owner_path")
cls=$(jq_field "$r" ".result.class")
if [ "$ok" = "True" ] && [[ "$created" == /root/Root/* ]] && [ "$owner" = "/root/Root" ] && [ "$cls" = "Node3D" ]; then
  pass "minimal create_node (path=$created, class=$cls, owner=$owner)"
else
  fail "minimal create_node" "ok=$ok created=$created owner=$owner class=$cls
      raw: $r"
fi

# Create with explicit name
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"MeshInstance3D","name":"MyMesh"}' 3)
ok=$(jq_field "$r" ".ok")
created=$(jq_field "$r" ".result.created_path")
name=$(jq_field "$r" ".result.name")
if [ "$ok" = "True" ] && [ "$created" = "/root/Root/MyMesh" ] && [ "$name" = "MyMesh" ]; then
  pass "named create_node (path=$created)"
else
  fail "named create_node" "ok=$ok created=$created name=$name
      raw: $r"
fi

# Save scene — should report saved=true (mutators flipped dirty)
r=$(send_cmd "save_scene" "{}" 4)
saved=$(jq_field "$r" ".result.saved")
was_dirty=$(jq_field "$r" ".result.was_dirty")
if [ "$saved" = "True" ] && [ "$was_dirty" = "True" ]; then
  pass "save_scene post-mutation → saved=true, was_dirty=true"
else
  fail "save_scene post-mutation" "saved=$saved was_dirty=$was_dirty
      raw: $r"
fi

# Reopen and verify node persists (owner was set correctly)
r=$(send_cmd "close_scene" "{}" 5)
r=$(send_cmd "open_scene" "{\"path\":\"res://$SCENE_REL\"}" 6)
sleep 0.3
r=$(send_cmd "get_tree" "{}" 7)
# Just verify MyMesh appears somewhere in the tree
if printf '%s' "$r" | grep -q '"name":"MyMesh"'; then
  pass "reopen: MyMesh persists (owner correctly set at creation)"
else
  fail "reopen: MyMesh persists" "get_tree did not contain MyMesh
      raw: $r"
fi

echo ""
echo "========== error paths =========="

# Missing parent_path
r=$(send_cmd "create_node" '{"class_name":"Node3D"}' 10)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "missing parent_path → INVALID_VALUE"
else
  fail "missing parent_path → INVALID_VALUE" "got $err — raw: $r"
fi

# Missing class_name
r=$(send_cmd "create_node" '{"parent_path":"/root/Root"}' 11)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "missing class_name → INVALID_VALUE"
else
  fail "missing class_name → INVALID_VALUE" "got $err — raw: $r"
fi

# Bad parent
r=$(send_cmd "create_node" '{"parent_path":"/root/NoSuchNode","class_name":"Node3D"}' 12)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "NODE_NOT_FOUND" ]; then
  pass "bad parent → NODE_NOT_FOUND"
else
  fail "bad parent → NODE_NOT_FOUND" "got $err — raw: $r"
fi

# Bad class (typo)
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Nod3D"}' 13)
err=$(jq_field "$r" ".error.type")
suggestions=$(jq_field "$r" ".error.detail.suggestions")
if [ "$err" = "CLASS_NOT_FOUND" ] && [[ "$suggestions" == *Node3D* ]]; then
  pass "typo class → CLASS_NOT_FOUND with Node3D suggestion"
else
  fail "typo class → CLASS_NOT_FOUND with Node3D suggestion" "type=$err sugg=$suggestions
      raw: $r"
fi

# Non-Node class (WeaponData extends Resource)
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"WeaponData"}' 14)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "Resource class (non-Node) → INVALID_VALUE"
else
  fail "Resource class (non-Node) → INVALID_VALUE" "got $err — raw: $r"
fi

# Reserved name char
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"Bad/Name"}' 15)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_NODE_NAME" ]; then
  pass "reserved name char → INVALID_NODE_NAME"
else
  fail "reserved name char → INVALID_NODE_NAME" "got $err — raw: $r"
fi

"$WRAPPER" quit >/dev/null

# Revert fixture changes (the successful create_node + save persisted)
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 create-node: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
