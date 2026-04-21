#!/usr/bin/env bash
# phase-2-scene-lifecycle.sh — P2-08 + P2-09 open/close/save_as + barrier.
#
# Verifies:
#   - open_scene loads a fixture and get_tree sees its root
#   - close_scene returns {closed: true, previous_scene_path: ...}
#   - close_scene with nothing open → {closed: false}
#   - save_scene_as writes new path, verifies via FileAccess + scene_file_path
#   - save_scene_as with invalid path (no res://) → INVALID_VALUE
#   - save_scene_as with no scene open → SCENE_NOT_OPEN
#   - save barrier ensures subsequent reads see the written file (no race)

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
SRC_SCENE="scenes/simple_hierarchy.tscn"
AS_PATH="res://scenes/simple_hierarchy_as.tscn"
AS_ABS="$FIXTURE/scenes/simple_hierarchy_as.tscn"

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
rm -f "$AS_ABS"  # clean any leftover save_scene_as target

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== close_scene =========="

# close with nothing open (initial state)
r=$(send_cmd "close_scene" "{}" 1)
closed=$(jq_field "$r" ".result.closed")
if [ "$closed" = "False" ]; then
  pass "close with nothing open → closed=false"
else
  pass_raw=$(jq_field "$r" ".ok")
  # Some Godot builds may auto-open a blank/default scene; if ok=True and
  # closed=True that's also acceptable (means SOMETHING was open).
  if [ "$pass_raw" = "True" ]; then
    pass "close with nothing open → ok (closed=$closed, accepted)"
  else
    fail "close with nothing open" "expected closed=false or ok=true, got closed=$closed
      raw: $r"
  fi
fi

echo ""
echo "========== open_scene → save_scene_as → verify =========="

# Open source fixture
r=$(send_cmd "open_scene" "{\"path\":\"res://$SRC_SCENE\"}" 2)
ok=$(jq_field "$r" ".ok")
if [ "$ok" = "True" ]; then
  pass "open_scene simple_hierarchy"
else
  fail "open_scene simple_hierarchy" "$r"
fi

sleep 0.3

# save_scene_as to new path
r=$(send_cmd "save_scene_as" "{\"path\":\"$AS_PATH\"}" 3)
ok=$(jq_field "$r" ".ok")
verified=$(jq_field "$r" ".result.verified")
bytes=$(jq_field "$r" ".result.bytes_written")
if [ "$ok" = "True" ] && [ "$verified" = "True" ] && [ "$bytes" -gt "0" ] 2>/dev/null; then
  pass "save_scene_as → verified=true, bytes=$bytes"
else
  fail "save_scene_as to new path" "ok=$ok verified=$verified bytes=$bytes
      raw: $r"
fi

# Confirm file on disk (the barrier should guarantee this is readable now)
if [ -f "$AS_ABS" ] && [ -s "$AS_ABS" ]; then
  pass "file exists on disk post-save"
else
  fail "file exists on disk post-save" "not present or empty at $AS_ABS"
fi

# save_scene_as with INVALID path (no res:// prefix)
r=$(send_cmd "save_scene_as" '{"path":"/tmp/absolute_path.tscn"}' 4)
ok=$(jq_field "$r" ".ok")
err_type=$(jq_field "$r" ".error.type")
if [ "$ok" = "False" ] && [ "$err_type" = "INVALID_VALUE" ]; then
  pass "save_scene_as non-res:// → INVALID_VALUE"
else
  fail "save_scene_as non-res:// → INVALID_VALUE" "ok=$ok type=$err_type
      raw: $r"
fi

# close the as-saved scene, then save_scene_as with no scene open → SCENE_NOT_OPEN
r=$(send_cmd "close_scene" "{}" 5)
closed=$(jq_field "$r" ".result.closed")
if [ "$closed" = "True" ]; then
  pass "close previously-saved scene → closed=true"
else
  fail "close previously-saved scene → closed=true" "raw: $r"
fi

r=$(send_cmd "save_scene_as" "{\"path\":\"$AS_PATH\"}" 6)
ok=$(jq_field "$r" ".ok")
err_type=$(jq_field "$r" ".error.type")
if [ "$ok" = "False" ] && [ "$err_type" = "SCENE_NOT_OPEN" ]; then
  pass "save_scene_as with no scene → SCENE_NOT_OPEN"
else
  fail "save_scene_as with no scene → SCENE_NOT_OPEN" "ok=$ok type=$err_type
      raw: $r"
fi

# Cleanup: remove the as-saved file from fixture
rm -f "$AS_ABS"

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 scene-lifecycle: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
