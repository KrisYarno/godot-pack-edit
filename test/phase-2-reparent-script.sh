#!/usr/bin/env bash
# phase-2-reparent-script.sh — P2-12 reparent + P2-16 script attach/detach.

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

r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' 1)
sleep 0.3

echo "========== reparent =========="

# Move /root/Root/Player/Collider to be a child of Root instead of Player
r=$(send_cmd "reparent" '{"path":"/root/Root/Player/Collider","new_parent_path":"/root/Root"}' 2)
ok=$(jq_field "$r" ".ok")
new_path=$(jq_field "$r" ".result.new_path")
if [ "$ok" = "True" ] && [ "$new_path" = "/root/Root/Collider" ]; then
  pass "reparent Collider → /root/Root (new_path=$new_path)"
else
  fail "reparent Collider → /root/Root" "ok=$ok new_path=$new_path raw: $r"
fi

# Error: nonexistent new_parent
r=$(send_cmd "reparent" '{"path":"/root/Root/Collider","new_parent_path":"/root/Root/NoSuch"}' 3)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_PARENT" ]; then
  pass "reparent bad new_parent → INVALID_PARENT"
else
  fail "reparent bad new_parent → INVALID_PARENT" "got $err raw: $r"
fi

# Error: cycle — cannot reparent a node under itself
r=$(send_cmd "reparent" '{"path":"/root/Root","new_parent_path":"/root/Root/Mesh"}' 4)
err=$(jq_field "$r" ".error.type")
# Either INVALID_OPERATION (can't move root) or INVALID_PARENT (cycle)
if [ "$err" = "INVALID_OPERATION" ] || [ "$err" = "INVALID_PARENT" ]; then
  pass "reparent root → rejected ($err)"
else
  fail "reparent root → rejected" "got $err raw: $r"
fi

# Error: missing args
r=$(send_cmd "reparent" '{"path":"/root/Root/Collider"}' 5)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "reparent missing new_parent_path → INVALID_VALUE"
else
  fail "reparent missing new_parent_path → INVALID_VALUE" "got $err raw: $r"
fi

echo ""
echo "========== attach_script / detach_script =========="

# Create a scratch node to attach to
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"Scripted"}' 10)

r=$(send_cmd "attach_script" '{"path":"/root/Root/Scripted","script_path":"res://scripts/test_target.gd"}' 11)
ok=$(jq_field "$r" ".ok")
owner_ok=$(jq_field "$r" ".result.owner_preserved")
if [ "$ok" = "True" ] && [ "$owner_ok" = "True" ]; then
  pass "attach_script → ok, owner preserved"
else
  fail "attach_script" "ok=$ok owner_preserved=$owner_ok raw: $r"
fi

# Confirm via get_node_info
r=$(send_cmd "get_node_info" '{"node_path":"/root/Root/Scripted"}' 12)
script_path=$(jq_field "$r" ".result.script")
if [[ "$script_path" == *test_target.gd* ]]; then
  pass "get_node_info reflects attached script ($script_path)"
else
  fail "get_node_info reflects attached script" "got $script_path raw: $r"
fi

# detach
r=$(send_cmd "detach_script" '{"path":"/root/Root/Scripted"}' 13)
ok=$(jq_field "$r" ".ok")
had_script=$(jq_field "$r" ".result.had_script")
if [ "$ok" = "True" ] && [ "$had_script" = "True" ]; then
  pass "detach_script → had_script=true"
else
  fail "detach_script" "ok=$ok had_script=$had_script raw: $r"
fi

# detach again — idempotent
r=$(send_cmd "detach_script" '{"path":"/root/Root/Scripted"}' 14)
ok=$(jq_field "$r" ".ok")
had_script=$(jq_field "$r" ".result.had_script")
if [ "$ok" = "True" ] && [ "$had_script" = "False" ]; then
  pass "detach_script idempotent → had_script=false"
else
  fail "detach_script idempotent" "ok=$ok had_script=$had_script raw: $r"
fi

# attach non-existent script → SCRIPT_LOAD_FAILED
r=$(send_cmd "attach_script" '{"path":"/root/Root/Scripted","script_path":"res://scripts/no_such.gd"}' 15)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "SCRIPT_LOAD_FAILED" ]; then
  pass "attach_script missing file → SCRIPT_LOAD_FAILED"
else
  fail "attach_script missing file → SCRIPT_LOAD_FAILED" "got $err raw: $r"
fi

# attach non-res:// path → INVALID_VALUE
r=$(send_cmd "attach_script" '{"path":"/root/Root/Scripted","script_path":"/tmp/x.gd"}' 16)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "attach_script non-res:// → INVALID_VALUE"
else
  fail "attach_script non-res:// → INVALID_VALUE" "got $err raw: $r"
fi

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 reparent+script: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
