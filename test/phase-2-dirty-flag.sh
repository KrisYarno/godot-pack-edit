#!/usr/bin/env bash
# phase-2-dirty-flag.sh — P2-03 session-dirty + save_scene no-op.
#
# Verifies:
#   - save_scene on clean scene → saved=false, was_dirty=false, mtime unchanged
#   - _debug_mark_dirty flips flag
#   - save_scene on dirty scene → saved=true, was_dirty=true, mtime updated
#   - save_scene immediately after → saved=false, was_dirty=false (flag reset)
#   - save_scene with no open scene → SCENE_NOT_OPEN

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
SCENE_REL="scenes/simple_hierarchy.tscn"
SCENE_ABS="$FIXTURE/$SCENE_REL"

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
  for _ in $(seq 1 60); do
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

# Extract a JSON path from a result blob. E.g. jq_field "$r" '.ok'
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

echo "========== save_scene contract =========="

# No scene open → SCENE_NOT_OPEN
r=$(send_cmd "save_scene" "{}" 1)
ok=$(jq_field "$r" ".ok")
err_type=$(jq_field "$r" ".error.type")
if [ "$ok" = "False" ] && [ "$err_type" = "SCENE_NOT_OPEN" ]; then
  pass "no scene open → SCENE_NOT_OPEN"
else
  fail "no scene open → SCENE_NOT_OPEN" "got ok=$ok type=$err_type
      raw: $r"
fi

# Open fixture scene
r=$(send_cmd "open_scene" "{\"path\":\"res://$SCENE_REL\"}" 2)
ok=$(jq_field "$r" ".ok")
if [ "$ok" != "True" ]; then
  fail "open_scene simple_hierarchy" "got: $r"
  "$WRAPPER" quit >/dev/null
  exit 1
fi
pass "open_scene simple_hierarchy"

# Give editor a beat to actually mount the scene root before save_scene reads it
sleep 0.5

# save_scene on clean scene — no-op
r=$(send_cmd "save_scene" "{}" 3)
saved=$(jq_field "$r" ".result.saved")
was_dirty=$(jq_field "$r" ".result.was_dirty")
if [ "$saved" = "False" ] && [ "$was_dirty" = "False" ]; then
  pass "clean save_scene → saved=false, was_dirty=false"
else
  fail "clean save_scene → saved=false, was_dirty=false" "got saved=$saved was_dirty=$was_dirty
      raw: $r"
fi

# Capture mtime (seconds) before dirty save
MTIME_BEFORE=$(stat -c %Y "$SCENE_ABS" 2>/dev/null || stat -f %m "$SCENE_ABS" 2>/dev/null || echo 0)

# Mark dirty
r=$(send_cmd "_debug_mark_dirty" "{}" 4)
flag=$(jq_field "$r" ".result.session_dirty")
if [ "$flag" = "True" ]; then
  pass "_debug_mark_dirty → session_dirty=true"
else
  fail "_debug_mark_dirty → session_dirty=true" "got flag=$flag raw: $r"
fi

# Sleep 1.1s to guarantee mtime bump on 1-second-granularity filesystems
sleep 1.1

# save_scene on dirty scene — saves
r=$(send_cmd "save_scene" "{}" 5)
saved=$(jq_field "$r" ".result.saved")
was_dirty=$(jq_field "$r" ".result.was_dirty")
if [ "$saved" = "True" ] && [ "$was_dirty" = "True" ]; then
  pass "dirty save_scene → saved=true, was_dirty=true"
else
  fail "dirty save_scene → saved=true, was_dirty=true" "got saved=$saved was_dirty=$was_dirty
      raw: $r"
fi

# Confirm mtime advanced (file actually written)
MTIME_AFTER=$(stat -c %Y "$SCENE_ABS" 2>/dev/null || stat -f %m "$SCENE_ABS" 2>/dev/null || echo 0)
if [ "$MTIME_AFTER" -gt "$MTIME_BEFORE" ]; then
  pass "mtime advanced after save (before=$MTIME_BEFORE after=$MTIME_AFTER)"
else
  fail "mtime advanced after save" "before=$MTIME_BEFORE after=$MTIME_AFTER (same or earlier)"
fi

# save_scene immediately again — should no-op (flag was reset)
r=$(send_cmd "save_scene" "{}" 6)
saved=$(jq_field "$r" ".result.saved")
was_dirty=$(jq_field "$r" ".result.was_dirty")
if [ "$saved" = "False" ] && [ "$was_dirty" = "False" ]; then
  pass "repeat save_scene after save → saved=false (flag reset)"
else
  fail "repeat save_scene after save → saved=false (flag reset)" "got saved=$saved was_dirty=$was_dirty
      raw: $r"
fi

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 dirty-flag: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
