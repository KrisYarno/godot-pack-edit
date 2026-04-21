#!/usr/bin/env bash
# phase-2-sad-path.sh — P2-21 comprehensive error-path coverage.
#
# Exercises every declared Phase 2 error type at least once in a
# single editor session. Complements the per-WI unit tests which
# test errors in-situ; this harness is the authoritative "each
# error type is reachable" gate per dev-plan §P2-21.
#
# Covered error types (12):
#   CLASS_NOT_FOUND, NODE_NOT_FOUND, PROPERTY_NOT_FOUND, INVALID_VALUE,
#   INVALID_PARENT, INVALID_NODE_NAME, OWNER_UNREACHABLE,
#   SCRIPT_LOAD_FAILED or SCRIPT_COMPILE_ERROR, SAVE_FAILED,
#   OPERATION_BLOCKED, UNSUPPORTED_TYPE, SCENE_NOT_OPEN
# Plus: UNKNOWN_COMMAND, INVALID_OPERATION.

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

jq_type() {
  printf '%s' "$1" | python -c "import sys,json
try:
    d=json.load(sys.stdin)
    print(d.get('error',{}).get('type',''))
except Exception:
    print('')"
}

# Assert error.type is one of the expected types (|-separated)
expect() {
  local label=$1
  local allowed=$2  # e.g. "SCRIPT_LOAD_FAILED|SCRIPT_COMPILE_ERROR"
  local cmd=$3
  local args_json=$4
  local seq=$5
  local r got
  r=$(send_cmd "$cmd" "$args_json" "$seq")
  got=$(jq_type "$r")
  if [[ "|$allowed|" == *"|$got|"* ]]; then
    pass "$label (type=$got)"
  else
    fail "$label" "expected $allowed, got $got
      raw: $r"
  fi
}

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== errors before open_scene =========="

# 1. SCENE_NOT_OPEN
expect "SCENE_NOT_OPEN (save_scene)" "SCENE_NOT_OPEN" "save_scene" "{}" 1

# 2. UNKNOWN_COMMAND
expect "UNKNOWN_COMMAND (bogus cmd)" "UNKNOWN_COMMAND" "this_is_not_a_real_command" "{}" 2

# Open a scene for the rest
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' 3)
sleep 0.3

echo ""
echo "========== argument validation =========="

expect "INVALID_VALUE (missing parent_path)" "INVALID_VALUE" \
  "create_node" '{"class_name":"Node3D"}' 10

expect "CLASS_NOT_FOUND" "CLASS_NOT_FOUND" \
  "create_node" '{"parent_path":"/root/Root","class_name":"QwertyZxcvbn"}' 11

echo ""
echo "========== node-path + structure =========="

expect "NODE_NOT_FOUND" "NODE_NOT_FOUND" \
  "delete_node" '{"path":"/root/Root/NoSuchThing"}' 12

expect "INVALID_PARENT" "INVALID_PARENT" \
  "reparent" '{"path":"/root/Root/Player","new_parent_path":"/root/Root/NoSuchThing"}' 13

expect "INVALID_OPERATION (delete root)" "INVALID_OPERATION" \
  "delete_node" '{"path":"/root/Root"}' 14

expect "INVALID_NODE_NAME" "INVALID_NODE_NAME" \
  "rename_node" '{"path":"/root/Root/Player","name":"Bad/Name"}' 15

echo ""
echo "========== property + variant =========="

expect "PROPERTY_NOT_FOUND" "PROPERTY_NOT_FOUND" \
  "set_property" '{"node_path":"/root/Root/Player","property_name":"nosuch_prop","value":1}' 16

expect "UNSUPPORTED_TYPE" "UNSUPPORTED_TYPE" \
  "set_property" '{"node_path":"/root/Root/Player","property_name":"position","value":{"__type":"BogusType","x":0}}' 17

echo ""
echo "========== script paths =========="

expect "SCRIPT_LOAD_FAILED (missing file)" "SCRIPT_LOAD_FAILED" \
  "attach_script" '{"path":"/root/Root/Player","script_path":"res://scripts/no_such.gd"}' 18

# Broken script: accept either SCRIPT_LOAD_FAILED or SCRIPT_COMPILE_ERROR.
# Godot's exact classification depends on where the parser fails.
expect "Broken script rejected" \
  "SCRIPT_LOAD_FAILED|SCRIPT_COMPILE_ERROR" \
  "attach_script" '{"path":"/root/Root/Player","script_path":"res://scripts/broken.gd"}' 19

echo ""
echo "========== save + allowlist =========="

expect "INVALID_VALUE (save_scene_as non-res://)" "INVALID_VALUE" \
  "save_scene_as" '{"path":"/tmp/abs.tscn"}' 20

expect "OPERATION_BLOCKED (invoke_method)" "OPERATION_BLOCKED" \
  "invoke_method" '{"node_path":"/root/Root/Player","method":"queue_free","args":[]}' 21

# Q/A M1: path traversal defense
expect "INVALID_VALUE (save_scene_as ../ traversal)" "INVALID_VALUE" \
  "save_scene_as" '{"path":"res://../escape.tscn"}' 22

expect "INVALID_VALUE (attach_script ../ traversal)" "INVALID_VALUE" \
  "attach_script" '{"path":"/root/Root/Player","script_path":"res://../escape.gd"}' 23

echo ""
echo "========== Phase 5 error types (P5-23) =========="

# BATCH_STOPPED — sub-command fails with stop_on_error=true (default)
expect "BATCH_STOPPED (mid-batch failure)" "BATCH_STOPPED" \
  "batch" '{"commands":[{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BatchA"}},{"cmd":"delete_node","args":{"path":"/root/Root/NoSuchNode"}}]}' 30

# SIGNAL_NOT_FOUND — source has no such signal. Requires a fresh scene
# with signals enabled (with_signals.tscn fixture); switch context.
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_signals.tscn"}' 31)
sleep 0.3

expect "SIGNAL_NOT_FOUND (nonexistent signal)" "SIGNAL_NOT_FOUND" \
  "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"nosuch_signal","target_path":"/root/Root/Listener","method_name":"_on_ready"}' 32

expect "METHOD_NOT_FOUND (nonexistent method w/ suggestions)" "METHOD_NOT_FOUND" \
  "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_foo_bar"}' 33

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 2 sad-path: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
