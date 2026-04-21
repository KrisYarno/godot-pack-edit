#!/usr/bin/env bash
# phase-2-fixture-presave.sh — P2-07 fixture pre-save sweep.
#
# Pre-saves every fixture .tscn once so Godot 4.6's first-save
# non-determinism (issue #115971 — adds uid/unique_id stamps) is
# already baked into the committed fixture state. After this runs
# once (and results are committed), subsequent saves of the same
# fixture produce deterministic output that P2-06 can measure.
#
# Also verifies every fixture LOADS cleanly (open_scene returns ok),
# which is the other half of P2-07's acceptance gate.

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

# Enumerate fixtures. Sort so run order is stable across systems.
FIXTURES=$(cd "$FIXTURE" && ls scenes/*.tscn | sort)

echo "========== pre-save sweep =========="
SEQ=1
for relpath in $FIXTURES; do
  label="$relpath"

  r=$(send_cmd "open_scene" "{\"path\":\"res://$relpath\"}" $SEQ)
  SEQ=$((SEQ + 1))
  ok=$(jq_field "$r" ".ok")
  if [ "$ok" != "True" ]; then
    fail "open_scene $label" "$r"
    continue
  fi
  # Give editor a beat to mount the scene root before save
  sleep 0.5

  r=$(send_cmd "_debug_mark_dirty" "{}" $SEQ)
  SEQ=$((SEQ + 1))
  ok=$(jq_field "$r" ".ok")
  if [ "$ok" != "True" ]; then
    fail "mark_dirty $label" "$r"
    continue
  fi

  r=$(send_cmd "save_scene" "{}" $SEQ)
  SEQ=$((SEQ + 1))
  ok=$(jq_field "$r" ".ok")
  saved=$(jq_field "$r" ".result.saved")
  if [ "$ok" = "True" ] && [ "$saved" = "True" ]; then
    pass "pre-saved $label"
  else
    fail "save_scene $label" "ok=$ok saved=$saved
      raw: $r"
  fi
done

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 fixture pre-save: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
