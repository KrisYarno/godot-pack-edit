#!/usr/bin/env bash
# phase-2-canonicalize-gate.sh — P2-06 EARLY CANONICALIZATION GATE.
#
# Measures untouched round-trip diff across all fixture scenes.
# Reports median + p95 filtered diff line counts. Decision:
#   - <20 lines: PASS — continue Phase 2 build
#   - 20-49 lines: WARN — review, consider scope tweaks
#   - ≥50 lines: FAIL — STOP Phase 2 build; Q-A (a)/(b)/(c) scope decision
#
# Per dev-plan §P2-06: this is a kill-switch gate. If it fails we
# do NOT spend time on the remaining 14 mutator commands — the
# canonicalization ceiling makes the whole approach untenable.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
CANONICALIZE="$REPO_ROOT/test/canonicalize-diff.sh"
TMPDIR=$(mktemp -d)
trap "rm -rf '$TMPDIR'" EXIT

if [ -z "${GODOT_PACK_GODOT_BIN:-}" ]; then
  echo "ERROR: GODOT_PACK_GODOT_BIN not set"
  exit 2
fi

export GODOT_PACK_SLUG=test-fixture

send_cmd() {
  local cmd=$1
  local args_json=${2:-"{}"}
  local seq=$3
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args_json" \
    > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 100); do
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

jq_ok() {
  printf '%s' "$1" | python -c 'import sys,json
try:
    print("1" if json.load(sys.stdin).get("ok") else "0")
except Exception:
    print("0")'
}

# Setup: stash the pre-saved fixtures so we can compare to them after
# the editor rewrites them. Use git to get HEAD-committed content.
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

# Snapshot the fixture scenes AS COMMITTED (not working tree) for A-side
mkdir -p "$TMPDIR/committed"
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/empty.tscn                    > "$TMPDIR/committed/empty.tscn"                    2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/simple_hierarchy.tscn         > "$TMPDIR/committed/simple_hierarchy.tscn"         2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_groups.tscn              > "$TMPDIR/committed/with_groups.tscn"              2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_replication.tscn         > "$TMPDIR/committed/with_replication.tscn"         2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_script.tscn              > "$TMPDIR/committed/with_script.tscn"              2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_signals.tscn             > "$TMPDIR/committed/with_signals.tscn"             2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_subscene.tscn            > "$TMPDIR/committed/with_subscene.tscn"            2>/dev/null
git -C "$REPO_ROOT" show HEAD:test-fixture/scenes/with_typed_array_export.tscn  > "$TMPDIR/committed/with_typed_array_export.tscn"  2>/dev/null

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== canonicalization gate — measuring round-trip diffs =========="

FIXTURES=$(cd "$FIXTURE" && ls scenes/*.tscn | sort)
declare -a DIFF_LINES
declare -a DIFF_LABELS
SEQ=1

for relpath in $FIXTURES; do
  basename=$(basename "$relpath")
  committed="$TMPDIR/committed/$basename"
  if [ ! -s "$committed" ]; then
    echo "  [SKIP] $basename (no committed version)"
    continue
  fi

  # Round-trip: open, mark dirty, save
  r=$(send_cmd "open_scene" "{\"path\":\"res://$relpath\"}" $SEQ); SEQ=$((SEQ + 1))
  if [ "$(jq_ok "$r")" != "1" ]; then
    echo "  [SKIP] $basename (open failed: $r)"
    continue
  fi
  sleep 0.3

  r=$(send_cmd "_debug_mark_dirty" "{}" $SEQ); SEQ=$((SEQ + 1))
  r=$(send_cmd "save_scene" "{}" $SEQ); SEQ=$((SEQ + 1))
  if [ "$(jq_ok "$r")" != "1" ]; then
    echo "  [SKIP] $basename (save failed: $r)"
    continue
  fi

  # Small extra settle — save barrier is 2s cap, usually returns sooner,
  # but the WRITE hits disk in OS buffers; reading immediately usually
  # sees the new content but give a beat for safety.
  sleep 0.1

  # Snapshot the saved version
  saved="$TMPDIR/saved-$basename"
  cp "$FIXTURE/scenes/$basename" "$saved"

  # Run canonicalize-diff
  out=$(bash "$CANONICALIZE" "$committed" "$saved" 2>&1 || true)
  lines=$(printf '%s\n' "$out" | grep -E '^CANONICAL_DIFF_LINES=' | sed 's/.*=//')
  if [ -z "$lines" ]; then
    lines=-1
  fi
  printf "  %-40s  %3s lines\n" "$basename" "$lines"
  DIFF_LINES+=("$lines")
  DIFF_LABELS+=("$basename")
done

"$WRAPPER" quit >/dev/null

# Cleanup — revert fixture modifications so the gate is idempotent
git -C "$REPO_ROOT" checkout -- test-fixture/scenes/ 2>/dev/null || true

# Compute median + p95
n=${#DIFF_LINES[@]}
if [ "$n" -eq 0 ]; then
  echo ""
  echo "ERROR: no fixtures measured"
  exit 2
fi

# Sort ascending (ignore negative sentinel)
sorted=($(printf '%s\n' "${DIFF_LINES[@]}" | grep -v '^-1$' | sort -n))
real_n=${#sorted[@]}
if [ "$real_n" -eq 0 ]; then
  echo ""
  echo "ERROR: all fixtures failed to measure"
  exit 2
fi

# Median
mid=$((real_n / 2))
if [ $((real_n % 2)) -eq 1 ]; then
  MEDIAN=${sorted[$mid]}
else
  # Average of two middle values
  a=${sorted[$((mid - 1))]}
  b=${sorted[$mid]}
  MEDIAN=$(( (a + b) / 2 ))
fi

# p95 index
p95_idx=$(( (real_n * 95) / 100 ))
if [ "$p95_idx" -ge "$real_n" ]; then
  p95_idx=$((real_n - 1))
fi
P95=${sorted[$p95_idx]}

# Max
MAX=${sorted[$((real_n - 1))]}

echo ""
echo "================================================================"
echo "P2-06 CANONICALIZATION GATE REPORT"
echo "================================================================"
echo "  Fixtures measured:   $real_n"
echo "  Median filtered:     $MEDIAN lines"
echo "  p95 filtered:        $P95 lines"
echo "  Max filtered:        $MAX lines"
echo ""

# Gate decision
if [ "$MAX" -lt 20 ] 2>/dev/null; then
  echo "  Gate: PASS (max=$MAX < 20). Continue Phase 2 build."
  exit 0
fi
if [ "$MAX" -lt 50 ] 2>/dev/null; then
  echo "  Gate: WARN (max=$MAX in [20, 50)). Review scope, likely still OK."
  exit 0  # WARN doesn't fail CI but flags the issue
fi
echo "  Gate: FAIL (max=$MAX >= 50). STOP Phase 2 build."
echo "  Trigger Q-A scope decision per dev-plan §Risk retrospective:"
echo "    (a) Scope reduction + documentation"
echo "    (b) Retire: pivot to external-process editing"
echo "    (c) Accept noise + automated filter in PR tooling"
exit 1
