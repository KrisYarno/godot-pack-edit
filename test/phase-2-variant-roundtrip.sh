#!/usr/bin/env bash
# phase-2-variant-roundtrip.sh — verify P2-01 serialize/deserialize
# round-trip for all 23 Variant types per design §5.3.
#
# Sends a tagged payload → plugin deserializes to GDScript Variant →
# plugin re-serializes → we compare. Equality of input and re-serialized
# output implies round-trip fidelity.
#
# Also tests CLI shorthand (vector3:x,y,z, color:#..., etc.) which
# accept a string, parse to tagged, then round-trip as tagged.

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

# Send _debug_variant_rt with payload, return serialized_value
rt() {
  local label=$1
  local payload=$2
  local seq=$3
  printf '{"seq":%d,"cmd":"_debug_variant_rt","args":{"payload":%s}}' "$seq" "$payload" > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 40); do
    [ -f "$CHANNEL_DIR/result.json" ] && break
    sleep 0.05
  done
  if [ ! -f "$CHANNEL_DIR/result.json" ]; then
    fail "$label" "no result.json"
    return
  fi
  local result
  result=$(cat "$CHANNEL_DIR/result.json")
  rm -f "$CHANNEL_DIR/result.json"

  # Extract serialized_value and typeof_deserialized
  local ok serialized
  ok=$(printf '%s' "$result" | python -c 'import sys,json; d=json.load(sys.stdin); print("1" if d.get("ok") else "0")' 2>/dev/null || echo 0)
  serialized=$(printf '%s' "$result" | python -c 'import sys,json; d=json.load(sys.stdin); v=d.get("result",{}).get("serialized_value"); print(json.dumps(v, sort_keys=True) if v is not None else "null")' 2>/dev/null)

  if [ "$ok" != "1" ]; then
    fail "$label" "dispatcher returned ok=false: $result"
    return
  fi

  # Canonicalize input payload for comparison
  local expected
  expected=$(printf '%s' "$payload" | python -c 'import sys,json; print(json.dumps(json.load(sys.stdin), sort_keys=True))' 2>/dev/null)

  if [ "$serialized" = "$expected" ]; then
    pass "$label"
  else
    fail "$label" "
      expected: $expected
      got:      $serialized"
  fi
}

# Send a payload, assert dispatcher returned ok=true with a given
# expected typeof_deserialized int (for shorthand/coercion tests).
rt_type() {
  local label=$1
  local payload=$2
  local expected_typeof=$3
  local seq=$4
  printf '{"seq":%d,"cmd":"_debug_variant_rt","args":{"payload":%s}}' "$seq" "$payload" > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 40); do
    [ -f "$CHANNEL_DIR/result.json" ] && break
    sleep 0.05
  done
  if [ ! -f "$CHANNEL_DIR/result.json" ]; then
    fail "$label" "no result.json"
    return
  fi
  local result typeof_de
  result=$(cat "$CHANNEL_DIR/result.json")
  rm -f "$CHANNEL_DIR/result.json"
  typeof_de=$(printf '%s' "$result" | python -c 'import sys,json; d=json.load(sys.stdin); print(int(d.get("result",{}).get("typeof_deserialized", -1)))' 2>/dev/null || echo -1)
  if [ "$typeof_de" = "$expected_typeof" ]; then
    pass "$label (typeof=$expected_typeof)"
  else
    fail "$label" "expected typeof=$expected_typeof, got $typeof_de. result=$result"
  fi
}

# Setup
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== Primitives =========="
# NOTE: JSON integer literals coerce to float in Godot 4.6's JSON.parse_string
# (per design §5.1 v2.4 clarification). So payload `42` → typeof=TYPE_FLOAT (3).
# True int round-trip is only reachable via GDScript (not JSON); covered by
# serialize()'s TYPE_INT branch via unit check when call sites pass actual ints.
rt_type "int (coerces to float per v2.4 §5.1)" '42' 3 1
rt "float"     '3.14'                             2
rt "bool true" 'true'                             3
rt "bool false" 'false'                           4
rt "String"    '"hello world"'                    5

echo ""
echo "========== Tagged vectors =========="
rt "Vector2"   '{"__type":"Vector2","x":1.0,"y":2.0}'                    10
rt "Vector2i"  '{"__type":"Vector2i","x":1,"y":2}'                       11
rt "Vector3"   '{"__type":"Vector3","x":1.0,"y":2.0,"z":3.0}'            12
rt "Vector3i"  '{"__type":"Vector3i","x":1,"y":2,"z":3}'                 13
rt "Vector4"   '{"__type":"Vector4","x":1.0,"y":2.0,"z":3.0,"w":4.0}'    14
rt "Color"     '{"__type":"Color","r":1.0,"g":0.0,"b":0.5,"a":1.0}'      15
rt "Quaternion" '{"__type":"Quaternion","x":0.0,"y":0.0,"z":0.0,"w":1.0}' 16

echo ""
echo "========== Tagged bundles =========="
rt "Rect2"     '{"__type":"Rect2","pos":{"__type":"Vector2","x":0.0,"y":0.0},"size":{"__type":"Vector2","x":10.0,"y":10.0}}'   20
rt "AABB"      '{"__type":"AABB","position":{"__type":"Vector3","x":0.0,"y":0.0,"z":0.0},"size":{"__type":"Vector3","x":1.0,"y":1.0,"z":1.0}}'   21
rt "NodePath"  '{"__type":"NodePath","path":"Player/Collider"}'         22
rt "StringName" '{"__type":"StringName","value":"hello"}'               23

echo ""
echo "========== Tagged matrices / transforms =========="
# Transform2D: serializer emits {origin, x, y} where x/y are Vector2 basis
# columns. Plan §5.3 requires this round-trips.
rt "Transform2D" '{"__type":"Transform2D","origin":{"__type":"Vector2","x":5.0,"y":6.0},"x":{"__type":"Vector2","x":1.0,"y":0.0},"y":{"__type":"Vector2","x":0.0,"y":1.0}}'   24
# Basis: identity matrix — x,y,z are the 3 basis vectors
rt "Basis" '{"__type":"Basis","x":{"__type":"Vector3","x":1.0,"y":0.0,"z":0.0},"y":{"__type":"Vector3","x":0.0,"y":1.0,"z":0.0},"z":{"__type":"Vector3","x":0.0,"y":0.0,"z":1.0}}'   25
# Transform3D: serializer emits {origin, basis} where basis is a Basis dict
rt "Transform3D" '{"__type":"Transform3D","origin":{"__type":"Vector3","x":7.0,"y":8.0,"z":9.0},"basis":{"__type":"Basis","x":{"__type":"Vector3","x":1.0,"y":0.0,"z":0.0},"y":{"__type":"Vector3","x":0.0,"y":1.0,"z":0.0},"z":{"__type":"Vector3","x":0.0,"y":0.0,"z":1.0}}}'   26

echo ""
echo "========== Packed arrays =========="
rt "PackedStringArray"  '{"__type":"PackedStringArray","values":["a","b","c"]}'        30
rt "PackedInt32Array"   '{"__type":"PackedInt32Array","values":[1,2,3]}'               31
rt "PackedFloat32Array" '{"__type":"PackedFloat32Array","values":[1.0,2.0]}'           32
rt "PackedVector2Array" '{"__type":"PackedVector2Array","values":[{"__type":"Vector2","x":1.0,"y":2.0}]}'   33
rt "PackedVector3Array" '{"__type":"PackedVector3Array","values":[{"__type":"Vector3","x":1.0,"y":2.0,"z":3.0}]}'   34
rt "PackedColorArray"   '{"__type":"PackedColorArray","values":[{"__type":"Color","r":1.0,"g":0.0,"b":0.0,"a":1.0}]}'   35

echo ""
echo "========== Shorthand parsing (check typeof) =========="
# TYPE_VECTOR3=9, TYPE_COLOR=20, TYPE_NODE_PATH=22, TYPE_VECTOR2=5
rt_type "shorthand vector3:1,2,3" '"vector3:1,2,3"' 9 40
rt_type "shorthand vector2:1,2" '"vector2:1,2"' 5 41
rt_type "shorthand color:#ff0088" '"color:#ff0088"' 20 42
rt_type "shorthand nodepath:Body/Shape" '"nodepath:Body/Shape"' 22 43
rt_type "hex color #ff0088" '"#ff0088"' 20 44

echo ""
echo "========== Resource (loads from disk) =========="
rt_type "Resource (weapon_ak.tres)" '{"__type":"Resource","resource_path":"res://resources/weapon_ak.tres"}' 24 50

echo ""
echo "========== Nested Dictionary =========="
rt_type "Dictionary (empty)" '{"__type":"Dictionary","entries":[]}' 27 60
rt_type "Dictionary (one entry)" '{"__type":"Dictionary","entries":[{"key":"foo","value":42}]}' 27 61

echo ""
echo "========== Array =========="
rt_type "Array (empty)" '{"__type":"Array","element_type":"Variant","values":[]}' 28 70
rt_type "Array (ints)" '{"__type":"Array","element_type":"int","values":[1,2,3]}' 28 71

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 variant round-trip: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
