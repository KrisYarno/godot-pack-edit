#!/usr/bin/env bash
# phase-2-canonicalize.sh — tests for canonicalize-diff.sh (P2-05).
#
# Uses synthetic .tscn pairs so we don't depend on Godot to
# regenerate noise. Verifies that meaningless diffs (uid, id
# suffix, reference suffix, trailing whitespace) collapse to
# 0 lines, and that REAL diffs (value change, added node,
# ordinal change) survive.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$REPO_ROOT/test/canonicalize-diff.sh"
TMPDIR=$(mktemp -d)
trap "rm -rf '$TMPDIR'" EXIT

PASS=0
FAIL=0
FAILED_NAMES=()

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1 — $2"; FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); }

# Write pair A/B with given content, run canonicalize-diff, verify
# expected line count.
run_case() {
  local label=$1
  local expected_lines=$2
  local content_a=$3
  local content_b=$4

  local a="$TMPDIR/a.tscn"
  local b="$TMPDIR/b.tscn"
  printf '%s' "$content_a" > "$a"
  printf '%s' "$content_b" > "$b"

  local out lines exit_code
  out=$(bash "$SCRIPT" "$a" "$b" 2>&1) || true
  exit_code=$?
  lines=$(printf '%s\n' "$out" | grep -E '^CANONICAL_DIFF_LINES=' | sed 's/CANONICAL_DIFF_LINES=//')

  if [ "$lines" = "$expected_lines" ]; then
    pass "$label (lines=$lines)"
  else
    fail "$label" "expected lines=$expected_lines, got lines=$lines
      output: $out"
  fi
}

echo "========== noise-only diffs should canonicalize to 0 =========="

# 1. Identical
run_case "identical files" 0 \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]
' \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]
'

# 2. uid differs
run_case "only uid differs" 0 \
  '[gd_scene format=3 uid="uid://abc123"]

[node name="Root" type="Node3D"]
' \
  '[gd_scene format=3 uid="uid://xyz789"]

[node name="Root" type="Node3D"]
'

# 3. ext_resource id random suffix differs
run_case "ext_resource id suffix differs" 0 \
  '[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://a.gd" id="1_abc"]

[node name="Root" type="Node3D"]
script = ExtResource("1_abc")
' \
  '[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://a.gd" id="1_xyz"]

[node name="Root" type="Node3D"]
script = ExtResource("1_xyz")
'

# 4. sub_resource id random suffix differs
run_case "sub_resource id suffix differs" 0 \
  '[gd_scene load_steps=2 format=3]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_aaa"]
height = 1.8

[node name="Root" type="CollisionShape3D"]
shape = SubResource("CapsuleShape3D_aaa")
' \
  '[gd_scene load_steps=2 format=3]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_bbb"]
height = 1.8

[node name="Root" type="CollisionShape3D"]
shape = SubResource("CapsuleShape3D_bbb")
'

# 5. Trailing whitespace differs
run_case "trailing whitespace differs" 0 \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]
' \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]
'

# 6. Combined noise (uid + suffix + whitespace all changed simultaneously)
run_case "combined noise (uid+suffix+ws)" 0 \
  '[gd_scene load_steps=2 format=3 uid="uid://aaa"]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_aaa"]
height = 1.8

[node name="Root" type="CollisionShape3D"]
shape = SubResource("CapsuleShape3D_aaa")
' \
  '[gd_scene load_steps=2 format=3 uid="uid://bbb"]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_bbb"]
height = 1.8

[node name="Root" type="CollisionShape3D"]
shape = SubResource("CapsuleShape3D_bbb")
'

echo ""
echo "========== real diffs should survive =========="

# 7. Value change (height 1.8 → 2.0) survives. Unified diff emits 1
# removed line + 1 added line = 2.
run_case "value change (height 1.8→2.0)" 2 \
  '[gd_scene load_steps=2 format=3]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_aaa"]
height = 1.8

[node name="Root" type="Node3D"]
' \
  '[gd_scene load_steps=2 format=3]

[sub_resource type="CapsuleShape3D" id="CapsuleShape3D_aaa"]
height = 2.0

[node name="Root" type="Node3D"]
'

# 8. Added node survives
run_case "added node" 2 \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]
' \
  '[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Child" type="Node3D" parent="."]
'

# 9. Ordinal id change (id="1" vs id="2") — preserved since the
# number is the meaningful part, not the random suffix.
run_case "ordinal id change (1→2)" 4 \
  '[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://a.gd" id="1_abc"]

[node name="Root" type="Node3D"]
script = ExtResource("1_abc")
' \
  '[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://a.gd" id="2_abc"]

[node name="Root" type="Node3D"]
script = ExtResource("2_abc")
'

echo ""
echo "========== usage / error paths =========="

# 10. Missing arg
out=$(bash "$SCRIPT" 2>&1 || true)
if echo "$out" | grep -q "usage:"; then
  pass "missing args → usage"
else
  fail "missing args → usage" "got: $out"
fi

# 11. Nonexistent file
out=$(bash "$SCRIPT" "$TMPDIR/does-not-exist" "$TMPDIR/a.tscn" 2>&1 || true)
if echo "$out" | grep -qE "file not found"; then
  pass "missing file A → error"
else
  fail "missing file A → error" "got: $out"
fi

echo ""
echo "================================================================"
echo "Phase 2 canonicalize: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
