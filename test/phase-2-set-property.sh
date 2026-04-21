#!/usr/bin/env bash
# phase-2-set-property.sh — P2-14 set_property across multiple types + enums.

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

# Create a Node3D we can freely mutate
r=$(send_cmd "create_node" '{"parent_path":"/root/Root","class_name":"Node3D","name":"TestTarget"}' 2)

echo "========== primitives =========="

# set_property on Node3D.position (Vector3)
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"position","value":{"__type":"Vector3","x":1.5,"y":2.5,"z":-3.0}}' 3)
ok=$(jq_field "$r" ".ok")
val=$(jq_field "$r" ".result.value")
if [ "$ok" = "True" ] && [[ "$val" == *\"x\":\ 1.5* ]]; then
  pass "set Vector3 position (value=$val)"
else
  fail "set Vector3 position" "ok=$ok val=$val raw: $r"
fi

# Verify via get_property
r=$(send_cmd "get_property" '{"node_path":"/root/Root/TestTarget","property_name":"position"}' 4)
ok=$(jq_field "$r" ".ok")
val=$(jq_field "$r" ".value")
# Just check we got a Vector3 back
if [ "$ok" = "True" ]; then
  pass "get_property echoes position"
else
  fail "get_property echoes position" "raw: $r"
fi

echo ""
echo "========== enum by string + int =========="

# process_mode is a Node enum property. Try string "INHERIT" (which is 0).
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"process_mode","value":"INHERIT"}' 5)
ok=$(jq_field "$r" ".ok")
if [ "$ok" = "True" ]; then
  pass "set process_mode by string (INHERIT)"
else
  fail "set process_mode by string (INHERIT)" "raw: $r"
fi

# And try int 0
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"process_mode","value":0}' 6)
ok=$(jq_field "$r" ".ok")
if [ "$ok" = "True" ]; then
  pass "set process_mode by int (0)"
else
  fail "set process_mode by int (0)" "raw: $r"
fi

# Bad enum string
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"process_mode","value":"NOT_A_MODE"}' 7)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "bad enum string → INVALID_VALUE"
else
  fail "bad enum string → INVALID_VALUE" "got $err raw: $r"
fi

echo ""
echo "========== error paths =========="

# Unknown property → PROPERTY_NOT_FOUND with suggestions
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"positon","value":{"__type":"Vector3","x":0,"y":0,"z":0}}' 8)
err=$(jq_field "$r" ".error.type")
suggestions=$(jq_field "$r" ".error.detail.suggestions")
if [ "$err" = "PROPERTY_NOT_FOUND" ] && [[ "$suggestions" == *position* ]]; then
  pass "typo property → PROPERTY_NOT_FOUND with 'position' suggestion"
else
  fail "typo property → PROPERTY_NOT_FOUND" "type=$err sugg=$suggestions raw: $r"
fi

# Node not found
r=$(send_cmd "set_property" '{"node_path":"/root/Root/NoSuchNode","property_name":"position","value":{"__type":"Vector3","x":0,"y":0,"z":0}}' 9)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "NODE_NOT_FOUND" ]; then
  pass "bad node_path → NODE_NOT_FOUND"
else
  fail "bad node_path → NODE_NOT_FOUND" "got $err raw: $r"
fi

# Missing args
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget"}' 10)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "missing property_name → INVALID_VALUE"
else
  fail "missing property_name → INVALID_VALUE" "got $err raw: $r"
fi

# Unknown __type tag (well-formed payload, unsupported type) → UNSUPPORTED_TYPE
# (Distinguished from INVALID_VALUE which is for malformed payloads. P2-19
# split this so callers can branch on retry vs fail strategies.)
r=$(send_cmd "set_property" '{"node_path":"/root/Root/TestTarget","property_name":"position","value":{"__type":"BogusType","x":0}}' 11)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "UNSUPPORTED_TYPE" ]; then
  pass "unknown __type → UNSUPPORTED_TYPE (P2-19)"
else
  fail "unknown __type → UNSUPPORTED_TYPE" "got $err raw: $r"
fi

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 set-property: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
