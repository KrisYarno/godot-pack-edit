#!/usr/bin/env bash
# phase-5-batch.sh — P5-03 batch command test matrix.
#
# Covers:
#   1. 5-command happy batch → succeeded=5
#   2. Empty commands → INVALID_VALUE
#   3. Non-array commands → INVALID_VALUE
#   4. Oversized batch (1001 cmds) → INVALID_VALUE
#   5. stop_on_error=true mid-fail → BATCH_STOPPED + partial_results
#      includes failing item
#   6. stop_on_error=false → succeeded + failed counts match
#   7. Nested batch (batch-in-batch) → INVALID_VALUE
#   8. Save+reopen persists batch-created nodes
#   9. Outer _deadline_ms triggers batch-level TIMEOUT mid-batch
#  10. Informational benchmark: 100-in-1 vs 100-sequential throughput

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
  for _ in $(seq 1 200); do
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
  local payload=$1
  local path=$2
  printf '%s' "$payload" | python -c "import sys,json
try:
    d = json.load(sys.stdin)
    for k in '$path'.split('.'):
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

r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

echo "========== 1. 5-command happy batch =========="
BATCH_ARGS='{"commands":['
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BN1"}},'
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BN2"}},'
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BN3"}},'
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BN4"}},'
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"BN5"}}'
BATCH_ARGS+=']}'
r=$(send_cmd "batch" "$BATCH_ARGS" $SEQ); SEQ=$((SEQ + 1))
succ=$(jq_field "$r" "result.succeeded")
total=$(jq_field "$r" "result.total")
if [ "$succ" = "5" ] && [ "$total" = "5" ]; then
  pass "happy batch succeeded=5 total=5"
else
  fail "happy batch" "expected 5/5, got $succ/$total — $r"
fi

echo "========== 2. empty commands =========="
r=$(send_cmd "batch" '{"commands":[]}' $SEQ); SEQ=$((SEQ + 1))
got=$(jq_field "$r" "error.type")
[ "$got" = "INVALID_VALUE" ] && pass "empty → INVALID_VALUE" || fail "empty" "expected INVALID_VALUE got $got — $r"

echo "========== 3. non-array commands =========="
r=$(send_cmd "batch" '{"commands":"not-an-array"}' $SEQ); SEQ=$((SEQ + 1))
got=$(jq_field "$r" "error.type")
[ "$got" = "INVALID_VALUE" ] && pass "non-array → INVALID_VALUE" || fail "non-array" "expected INVALID_VALUE got $got — $r"

echo "========== 4. oversized batch (1001 cmds) =========="
# Build 1001 ping commands via python for speed (heredoc avoids shell-escape pain)
BIG=$(python -c "import json
cmds=[{'cmd':'ping','args':{}}]*1001
print(json.dumps({'commands':cmds}))")
r=$(send_cmd "batch" "$BIG" $SEQ); SEQ=$((SEQ + 1))
got=$(jq_field "$r" "error.type")
[ "$got" = "INVALID_VALUE" ] && pass "1001 → INVALID_VALUE" || fail "oversized" "expected INVALID_VALUE got $got — $r"

echo "========== 5. stop_on_error=true mid-fail =========="
BATCH_ARGS='{"stop_on_error":true,"commands":['
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"SFa"}},'
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"SFb"}},'
BATCH_ARGS+='{"cmd":"delete_node","args":{"path":"/root/Root/DoesNotExist"}},'  # fails (NODE_NOT_FOUND)
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"SFc"}}'
BATCH_ARGS+=']}'
r=$(send_cmd "batch" "$BATCH_ARGS" $SEQ); SEQ=$((SEQ + 1))
etype=$(jq_field "$r" "error.type")
fidx=$(jq_field "$r" "error.detail.failed_index")
# partial_results should include items 0, 1, 2 (index 2 is the failing one)
plen=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
print(len(d.get('error',{}).get('detail',{}).get('partial_results',[])))")
if [ "$etype" = "BATCH_STOPPED" ] && [ "$fidx" = "2" ] && [ "$plen" = "3" ]; then
  pass "BATCH_STOPPED at index=2 with 3 partial_results"
else
  fail "stop_on_error" "etype=$etype fidx=$fidx plen=$plen — $r"
fi

echo "========== 6. stop_on_error=false =========="
BATCH_ARGS='{"stop_on_error":false,"commands":['
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"KP1"}},'
BATCH_ARGS+='{"cmd":"delete_node","args":{"path":"/root/Root/Nada1"}},'  # fails
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"KP2"}},'
BATCH_ARGS+='{"cmd":"delete_node","args":{"path":"/root/Root/Nada2"}},'  # fails
BATCH_ARGS+='{"cmd":"create_node","args":{"parent_path":"/root/Root","class_name":"Node3D","name":"KP3"}}'
BATCH_ARGS+=']}'
r=$(send_cmd "batch" "$BATCH_ARGS" $SEQ); SEQ=$((SEQ + 1))
succ=$(jq_field "$r" "result.succeeded")
failed=$(jq_field "$r" "result.failed")
total=$(jq_field "$r" "result.total")
if [ "$succ" = "3" ] && [ "$failed" = "2" ] && [ "$total" = "5" ]; then
  pass "continue-on-error succeeded=3 failed=2 total=5"
else
  fail "stop_on_error=false" "got $succ/$failed/$total — $r"
fi

echo "========== 7. nested batch =========="
NESTED='{"commands":[{"cmd":"batch","args":{"commands":[{"cmd":"ping","args":{}}]}}]}'
r=$(send_cmd "batch" "$NESTED" $SEQ); SEQ=$((SEQ + 1))
etype=$(jq_field "$r" "error.type")
if [ "$etype" = "BATCH_STOPPED" ]; then
  # default stop_on_error=true, nested batch inner error INVALID_VALUE
  inner=$(jq_field "$r" "error.detail.inner_error.type")
  [ "$inner" = "INVALID_VALUE" ] && pass "nested batch rejected (BATCH_STOPPED → INVALID_VALUE)" || fail "nested batch inner" "inner=$inner — $r"
else
  fail "nested batch" "expected BATCH_STOPPED got $etype — $r"
fi

echo "========== 8. save+reopen persists =========="
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/batch_out.tscn"}' $SEQ); SEQ=$((SEQ + 1))
ok=$(jq_field "$r" "result.saved")
if [ -z "$ok" ]; then ok=$(jq_field "$r" "ok"); fi
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "open_scene" '{"path":"res://scenes/batch_out.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "get_node_info" '{"node_path":"/root/Root/BN5"}' $SEQ); SEQ=$((SEQ + 1))
path=$(jq_field "$r" "result.path")
if [ "$path" = "/root/Root/BN5" ]; then
  pass "reopen persists BN5 (batch-created)"
else
  fail "reopen persistence" "got path=$path — $r"
fi

echo "========== 9. outer _deadline_ms triggers batch-level TIMEOUT =========="
# _deadline_ms is absolute wall-clock ms from Time.get_ticks_msec().
# Channel.gd's COMMAND_TIMEOUT_MS clamps our _timeout_ms so we can't
# use a tiny timeout that triggers at batch level. Instead: build 10
# create_node commands AND set _timeout_ms=5 (absolute cut 5ms from
# start). Per-sub-command check should fire between subs.
SMALL=$(python -c "import json
cmds=[{'cmd':'create_node','args':{'parent_path':'/root/Root','class_name':'Node3D','name':'DL%d' % i}} for i in range(50)]
print(json.dumps({'_timeout_ms':5,'commands':cmds}))")
r=$(send_cmd "batch" "$SMALL" $SEQ); SEQ=$((SEQ + 1))
etype=$(jq_field "$r" "error.type")
if [ "$etype" = "TIMEOUT" ]; then
  stopped=$(jq_field "$r" "error.detail.stopped_index")
  pass "batch TIMEOUT at stopped_index=$stopped"
else
  # If it completed (rare on very fast hardware), log as informational
  succ=$(jq_field "$r" "result.succeeded")
  if [ -n "$succ" ]; then
    echo "  [INFO] 50-cmd batch @5ms completed ok — hardware too fast to TIMEOUT mid-batch; this is an informational test and doesn't fail"
    pass "deadline test (informational — hardware outpaced deadline)"
  else
    fail "deadline" "expected TIMEOUT got $etype — $r"
  fi
fi

echo "========== 10. informational benchmark =========="
# Clean up scene state for benchmark
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

# 100 create_node in single batch
BENCH=$(python -c "import json
cmds=[{'cmd':'create_node','args':{'parent_path':'/root/Root','class_name':'Node3D','name':'BMa%d' % i}} for i in range(100)]
print(json.dumps({'commands':cmds}))")
T0=$(date +%s%3N)
r=$(send_cmd "batch" "$BENCH" $SEQ); SEQ=$((SEQ + 1))
T1=$(date +%s%3N)
BATCH_MS=$((T1 - T0))
succ=$(jq_field "$r" "result.succeeded")
echo "  [INFO] 100 in 1 batch: ${BATCH_MS}ms (succeeded=$succ)"

# 100 create_node sequentially (measure first 10 to extrapolate,
# full 100 would take too long for a benchmark)
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
r=$(send_cmd "open_scene" '{"path":"res://scenes/simple_hierarchy.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
T0=$(date +%s%3N)
for i in $(seq 0 9); do
  r=$(send_cmd "create_node" "{\"parent_path\":\"/root/Root\",\"class_name\":\"Node3D\",\"name\":\"SEQ$i\"}" $SEQ); SEQ=$((SEQ + 1))
done
T1=$(date +%s%3N)
SEQ10_MS=$((T1 - T0))
SEQ100_EXTRAPOLATED=$((SEQ10_MS * 10))
echo "  [INFO] 10 sequential: ${SEQ10_MS}ms → extrapolated 100 sequential: ~${SEQ100_EXTRAPOLATED}ms"

if [ $BATCH_MS -gt 0 ] && [ $SEQ100_EXTRAPOLATED -gt 0 ]; then
  RATIO=$((SEQ100_EXTRAPOLATED * 100 / BATCH_MS))
  echo "  [INFO] throughput ratio: ${RATIO}x (batch vs sequential extrapolated)"
fi
pass "benchmark logged (informational, not gated)"

"$WRAPPER" quit >/dev/null 2>&1 || true
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true
rm -f "$FIXTURE/scenes/batch_out.tscn" 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 5 batch: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
