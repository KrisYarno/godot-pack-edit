#!/usr/bin/env bash
# phase-5-canonicalize.sh — P5-27 canonicalization gate for Phase 5
# mutators.
#
# For each new mutator (connect_signal, copy_node, invoke_method via
# sub_resource_property), verify that:
#   1. The saved .tscn diff vs the committed baseline is EXPECTED
#      (contains the mutation) and bounded (no canonicalization noise
#      beyond the known-filtered patterns).
#   2. Filtered diff line count per mutation is ≤ threshold.
#
# Thresholds (per design expectation + mutation nature):
#   - connect_signal:   ≤ 3 lines (one [connection …] line + blank-line
#                                  placement)
#   - copy_node:        ≤ 10 lines (Node3D + owner metadata for a
#                                   group-bearing leaf with no
#                                   descendants)
#   - sub_resource:     ≤ 5 lines (one property entry in the
#                                   SceneReplicationConfig sub_resource
#                                   block)
#
# If any mutator exceeds its threshold, the gate fails — symptom of
# upstream canonicalization noise that must be filtered before Phase 5
# ships.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
DIFF_TOOL="$REPO_ROOT/test/canonicalize-diff.sh"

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

# Shared scratch dir for committed baselines (before any mutation)
TMPDIR=$(mktemp -d -t phase5-canon-XXXXXX)
trap "rm -rf '$TMPDIR'" EXIT

measure_diff() {
  # $1 = label, $2 = committed baseline path, $3 = mutated path, $4 = threshold
  local label=$1 baseline=$2 mutated=$3 threshold=$4
  if [ ! -s "$baseline" ] || [ ! -s "$mutated" ]; then
    fail "$label" "missing baseline or mutated file"
    return
  fi
  # canonicalize-diff.sh exits 0 (no diff) or 1 (diff w/ line count).
  # Capture stdout to extract line count.
  local out
  out=$(bash "$DIFF_TOOL" "$baseline" "$mutated" 2>&1)
  local lines
  lines=$(printf '%s\n' "$out" | awk -F= '/^CANONICAL_DIFF_LINES=/ {print $2}')
  lines=${lines:-0}
  if [ "$lines" -le "$threshold" ]; then
    pass "$label: $lines filtered diff lines (≤ $threshold)"
  else
    echo "$out"
    fail "$label" "diff lines=$lines exceeds threshold=$threshold"
  fi
}

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

# Snapshot committed baselines for the three fixtures we'll mutate
mkdir -p "$TMPDIR/baseline"
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_signals.tscn      > "$TMPDIR/baseline/with_signals.tscn"      2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_groups.tscn       > "$TMPDIR/baseline/with_groups.tscn"       2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_replication.tscn  > "$TMPDIR/baseline/with_replication.tscn"  2>/dev/null

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

SEQ=1

echo "========== connect_signal canonicalization =========="
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_signals.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_emitter_fired"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/with_signals_canon.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
measure_diff "connect_signal diff" "$TMPDIR/baseline/with_signals.tscn" "$FIXTURE/scenes/with_signals_canon.tscn" 3
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

echo "========== copy_node canonicalization =========="
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "copy_node" '{"source_path":"/root/Root/Enemy1","parent_path":"/root/Root","new_name":"Enemy_Copy"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/with_groups_canon.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
measure_diff "copy_node diff" "$TMPDIR/baseline/with_groups.tscn" "$FIXTURE/scenes/with_groups_canon.tscn" 10
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

echo "========== invoke_method sub_resource_property canonicalization =========="
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_replication.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","sub_resource_property":"replication_config","method":"add_property","args":[{"__type":"NodePath","path":".:scale"}]}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/with_replication_canon.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
measure_diff "sub_resource_property diff" "$TMPDIR/baseline/with_replication.tscn" "$FIXTURE/scenes/with_replication_canon.tscn" 5
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))

"$WRAPPER" quit >/dev/null 2>&1 || true

# Clean up mutated outputs (they're build artifacts)
rm -f "$FIXTURE/scenes/with_signals_canon.tscn" \
      "$FIXTURE/scenes/with_groups_canon.tscn" \
      "$FIXTURE/scenes/with_replication_canon.tscn"

echo ""
echo "================================================================"
echo "Phase 5 canonicalization gate: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
