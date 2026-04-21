#!/usr/bin/env bash
# phase-5-find.sh — P5-06 find_nodes + find_resources test matrix.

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

echo "========== find_nodes on with_groups.tscn =========="
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

# in_group=enemies → Enemy1 + Enemy2
r=$(send_cmd "find_nodes" '{"in_group":"enemies"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "2" ] && pass "in_group=enemies → 2 matches" || fail "in_group enemies" "count=$count — $r"

# class=Node3D exact (Root is Node3D, Enemy* are Node3D, Pickup1 is Node3D) → 4 matches
r=$(send_cmd "find_nodes" '{"class":"Node3D"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "4" ] && pass "class=Node3D exact → 4 matches" || fail "class=Node3D" "count=$count — $r"

# No filter → INVALID_VALUE
r=$(send_cmd "find_nodes" '{}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "no filter → INVALID_VALUE" || fail "no filter" "$r"

# under_path limits walk
r=$(send_cmd "find_nodes" '{"class":"Node3D","under_path":"/root/Root/Enemy1"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "1" ] && pass "under_path scopes walk → 1 (just Enemy1)" || fail "under_path" "count=$count — $r"

# under_path not found → NODE_NOT_FOUND
r=$(send_cmd "find_nodes" '{"class":"Node3D","under_path":"/root/Root/Nope"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "NODE_NOT_FOUND" ] && pass "under_path missing → NODE_NOT_FOUND" || fail "under_path missing" "$r"

# name_pattern glob
r=$(send_cmd "find_nodes" '{"name_pattern":"Enemy*"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "2" ] && pass "name_pattern=Enemy* → 2" || fail "name_pattern" "count=$count — $r"

echo "========== find_nodes class_inherits (engine transitive) =========="
# Switch to simple_hierarchy.tscn: Root(Node3D) + Player(CharacterBody3D) +
# Collider(CollisionShape3D) + Mesh(MeshInstance3D). All four inherit
# Node3D. `class=Node3D` (exact) matches only Root; `class_inherits=Node3D`
# matches all four.
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

# class=Node3D (exact) → 1 (just Root)
r=$(send_cmd "find_nodes" '{"class":"Node3D"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "1" ] && pass "class=Node3D (exact) → 1 (Root only)" || fail "class=Node3D exact" "count=$count — $r"

# class_inherits=Node3D → 4 (Root + CharacterBody3D + CollisionShape3D + MeshInstance3D)
r=$(send_cmd "find_nodes" '{"class_inherits":"Node3D"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "4" ] && pass "class_inherits=Node3D (transitive) → 4 matches" || fail "class_inherits=Node3D" "count=$count — $r"

# class_inherits=CollisionObject3D → 1 (CharacterBody3D inherits CollisionObject3D)
r=$(send_cmd "find_nodes" '{"class_inherits":"CollisionObject3D"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
[ "$count" = "1" ] && pass "class_inherits=CollisionObject3D → 1 (Player via CharacterBody3D)" || fail "class_inherits=CollisionObject3D" "count=$count — $r"

echo "========== find_resources =========="
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

# WeaponData user-class script_path match
r=$(send_cmd "find_resources" '{"class":"WeaponData","path_prefix":"res://resources/"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
ok=$(jq_field "$r" "ok")
if [ "$ok" = "True" ] && [ -n "$count" ] && [ "$count" -ge 1 ]; then
  pass "find_resources class=WeaponData → $count matches (via script_path)"
else
  fail "find_resources user-class" "count=$count — $r"
fi

# Engine class Resource → all .tres
r=$(send_cmd "find_resources" '{"class":"Resource"}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
if [ -n "$count" ] && [ "$count" -ge 3 ]; then
  pass "find_resources class=Resource → $count matches"
else
  fail "find_resources Resource" "count=$count — $r"
fi

# No filter
r=$(send_cmd "find_resources" '{}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "INVALID_VALUE" ] && pass "find_resources no filter → INVALID_VALUE" || fail "find_resources nofilter" "$r"

"$WRAPPER" quit >/dev/null 2>&1 || true

echo ""
echo "================================================================"
echo "Phase 5 find: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
