#!/usr/bin/env bash
# phase-2-simple-mutators.sh — P2-11 / P2-13 / P2-15 / P2-17.
#
# Covers delete_node, rename_node, set_owner, add_to_group,
# remove_from_group. These are the small-body mutators that share the
# path-resolution + dirty-flag machinery with create_node.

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

# Setup
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

# Use simple_hierarchy as the delete/rename victim, with_groups for groups
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' 1)
if [ "$(jq_field "$r" ".ok")" != "True" ]; then
  echo "FATAL: open_scene failed"
  "$WRAPPER" quit >/dev/null
  exit 1
fi
sleep 0.3

echo "========== delete_node =========="

# delete /root/Root/Player (has children — whole subtree should go)
r=$(send_cmd "delete_node" '{"path":"/root/Root/Player"}' 2)
ok=$(jq_field "$r" ".ok")
parent=$(jq_field "$r" ".result.parent_path")
if [ "$ok" = "True" ] && [ "$parent" = "/root/Root" ]; then
  pass "delete_node /root/Root/Player → ok, parent=/root/Root"
else
  fail "delete_node /root/Root/Player" "ok=$ok parent=$parent raw: $r"
fi

# Confirm Player is gone via get_tree
r=$(send_cmd "get_tree" "{}" 3)
if printf '%s' "$r" | grep -q '"name":"Player"'; then
  fail "Player removed from tree" "still present: $r"
else
  pass "Player removed from tree"
fi

# Reject root delete
r=$(send_cmd "delete_node" '{"path":"/root/Root"}' 4)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_OPERATION" ]; then
  pass "delete_node root → INVALID_OPERATION"
else
  fail "delete_node root → INVALID_OPERATION" "got $err — raw: $r"
fi

# Bad path
r=$(send_cmd "delete_node" '{"path":"/root/Root/NoSuchThing"}' 5)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "NODE_NOT_FOUND" ]; then
  pass "delete_node bad path → NODE_NOT_FOUND"
else
  fail "delete_node bad path → NODE_NOT_FOUND" "got $err — raw: $r"
fi

echo ""
echo "========== rename_node =========="

# Create a node to rename (Player was deleted)
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"Scratch"}' 6)
if [ "$(jq_field "$r" ".ok")" != "True" ]; then
  fail "setup create Scratch" "$r"
fi

r=$(send_cmd "rename_node" '{"path":"/root/Root/Scratch","name":"Renamed"}' 7)
ok=$(jq_field "$r" ".ok")
new_path=$(jq_field "$r" ".result.new_path")
if [ "$ok" = "True" ] && [ "$new_path" = "/root/Root/Renamed" ]; then
  pass "rename_node → new_path=$new_path"
else
  fail "rename_node" "ok=$ok new_path=$new_path raw: $r"
fi

# Reserved char
r=$(send_cmd "rename_node" '{"path":"/root/Root/Renamed","name":"Bad/Name"}' 8)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_NODE_NAME" ]; then
  pass "rename_node reserved char → INVALID_NODE_NAME"
else
  fail "rename_node reserved char → INVALID_NODE_NAME" "got $err — raw: $r"
fi

# Missing args
r=$(send_cmd "rename_node" '{"path":"/root/Root/Renamed"}' 9)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "rename_node missing name → INVALID_VALUE"
else
  fail "rename_node missing name → INVALID_VALUE" "got $err — raw: $r"
fi

echo ""
echo "========== set_owner =========="

# The Renamed node already has owner = scene_root (set at creation).
# set_owner is an idempotent recovery command; just verify it doesn't
# error and reports the expected owner_path.
r=$(send_cmd "set_owner" '{"path":"/root/Root/Renamed"}' 10)
ok=$(jq_field "$r" ".ok")
owner=$(jq_field "$r" ".result.owner_path")
if [ "$ok" = "True" ] && [ "$owner" = "/root/Root" ]; then
  pass "set_owner → owner_path=$owner"
else
  fail "set_owner" "ok=$ok owner=$owner raw: $r"
fi

echo ""
echo "========== add_to_group / remove_from_group =========="

# Switch to with_groups fixture (has Enemy1 in enemies + spawned)
r=$(send_cmd "close_scene" "{}" 11)
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups.tscn"}' 12)
sleep 0.3

# Add a new group to Enemy1
r=$(send_cmd "add_to_group" '{"path":"/root/Root/Enemy1","group":"heroes"}' 13)
ok=$(jq_field "$r" ".ok")
groups=$(jq_field "$r" ".result.groups")
if [ "$ok" = "True" ] && [[ "$groups" == *heroes* ]]; then
  pass "add_to_group heroes → Enemy1 in heroes ($groups)"
else
  fail "add_to_group heroes" "ok=$ok groups=$groups raw: $r"
fi

# Remove heroes from Enemy1
r=$(send_cmd "remove_from_group" '{"path":"/root/Root/Enemy1","group":"heroes"}' 14)
ok=$(jq_field "$r" ".ok")
was_member=$(jq_field "$r" ".result.was_member")
groups=$(jq_field "$r" ".result.groups")
if [ "$ok" = "True" ] && [ "$was_member" = "True" ] && [[ "$groups" != *heroes* ]]; then
  pass "remove_from_group heroes → was_member=true, heroes gone"
else
  fail "remove_from_group heroes" "ok=$ok was_member=$was_member groups=$groups"
fi

# Idempotent — remove again
r=$(send_cmd "remove_from_group" '{"path":"/root/Root/Enemy1","group":"heroes"}' 15)
ok=$(jq_field "$r" ".ok")
was_member=$(jq_field "$r" ".result.was_member")
if [ "$ok" = "True" ] && [ "$was_member" = "False" ]; then
  pass "remove_from_group idempotent → was_member=false"
else
  fail "remove_from_group idempotent" "ok=$ok was_member=$was_member raw: $r"
fi

# Error: missing args
r=$(send_cmd "add_to_group" '{"path":"/root/Root/Enemy1"}' 16)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "add_to_group missing group → INVALID_VALUE"
else
  fail "add_to_group missing group → INVALID_VALUE" "got $err — raw: $r"
fi

"$WRAPPER" quit >/dev/null

# Revert fixture modifications (scene save happened between commands)
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 simple-mutators: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
