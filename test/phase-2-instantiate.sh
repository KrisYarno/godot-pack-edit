#!/usr/bin/env bash
# phase-2-instantiate.sh — P2-02 _instantiate_class dual-path tests.
#
# Verifies:
#   - Engine class (Node3D) instantiates
#   - Resource subclass (CapsuleShape3D) instantiates
#   - User class (WeaponData) instantiates via script load
#   - Empty string → INVALID_VALUE
#   - Nonsense → CLASS_NOT_FOUND with suggestions
#   - Typo ("Nod3D") → CLASS_NOT_FOUND, suggestions include Node3D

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

# Send command with class_name, capture raw result.json content
send_instantiate() {
  local class_name=$1
  local seq=$2
  printf '{"seq":%d,"cmd":"_debug_instantiate","args":{"class_name":"%s"}}' \
    "$seq" "$class_name" > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 40); do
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

# Assert ok=true and result.class matches expected
assert_ok_class() {
  local label=$1
  local class_name=$2
  local expected_class=$3
  local seq=$4
  local r
  r=$(send_instantiate "$class_name" "$seq")
  local ok cls
  ok=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print("1" if d.get("ok") else "0")
except Exception:
    print("ERR")')
  cls=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("result",{}).get("class",""))
except Exception:
    print("")')
  if [ "$ok" = "1" ] && [ "$cls" = "$expected_class" ]; then
    pass "$label (class=$cls)"
  else
    fail "$label" "expected ok=1 class=$expected_class, got ok=$ok class=$cls
      raw: $r"
  fi
}

# Assert ok=false with specific error type
assert_err() {
  local label=$1
  local class_name=$2
  local expected_err=$3
  local seq=$4
  local r
  r=$(send_instantiate "$class_name" "$seq")
  local ok err
  ok=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print("1" if d.get("ok") else "0")
except Exception:
    print("ERR")')
  err=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("error",{}).get("type",""))
except Exception:
    print("")')
  if [ "$ok" = "0" ] && [ "$err" = "$expected_err" ]; then
    pass "$label (type=$err)"
  else
    fail "$label" "expected ok=0 type=$expected_err, got ok=$ok type=$err
      raw: $r"
  fi
}

# Setup
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== Engine classes (ClassDB path) =========="
assert_ok_class "Node3D instantiates" "Node3D" "Node3D" 1
assert_ok_class "Node2D instantiates" "Node2D" "Node2D" 2
assert_ok_class "CapsuleShape3D instantiates (Resource subclass)" "CapsuleShape3D" "CapsuleShape3D" 3
assert_ok_class "MeshInstance3D instantiates" "MeshInstance3D" "MeshInstance3D" 4

echo ""
echo "========== User classes (global_class_list path) =========="

# WeaponData extends Resource → get_class() returns "Resource" but
# script_path field should point at weapon_data.gd.
r=$(send_instantiate "WeaponData" 10)
script_path=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("result",{}).get("script_path",""))
except Exception:
    print("")')
if [[ "$script_path" == *weapon_data.gd* ]]; then
  pass "WeaponData instantiates via user-class path (script=$script_path)"
else
  fail "WeaponData instantiates via user-class path" "got script_path=$script_path
      raw: $r"
fi

assert_ok_class "EnemyData instantiates (user class)" "EnemyData" "Resource" 11

echo ""
echo "========== Error paths =========="
assert_err "empty string → INVALID_VALUE" "" "INVALID_VALUE" 20
assert_err "nonsense → CLASS_NOT_FOUND" "QwertyZxcvbn" "CLASS_NOT_FOUND" 21

# Typo — verify suggestions includes Node3D
r=$(send_instantiate "Nod3D" 22)
err_type=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("error",{}).get("type",""))
except Exception:
    print("")')
suggestions=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); s=d.get("error",{}).get("detail",{}).get("suggestions",[])
    print(",".join(s) if isinstance(s,list) else "")
except Exception:
    print("")')
if [ "$err_type" = "CLASS_NOT_FOUND" ] && [[ "$suggestions" == *Node3D* ]]; then
  pass "Nod3D → CLASS_NOT_FOUND with Node3D in suggestions ($suggestions)"
else
  fail "Nod3D → CLASS_NOT_FOUND with Node3D in suggestions" "got type=$err_type suggestions=$suggestions
      raw: $r"
fi

# Case sensitivity: ClassDB is case-sensitive but our dispatch falls
# through to suggest_class which is case-insensitive. So "node3d"
# (lowercase) should fail CLASS_NOT_FOUND but suggest "Node3D".
r=$(send_instantiate "node3d" 23)
err_type=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("error",{}).get("type",""))
except Exception:
    print("")')
suggestions=$(printf '%s' "$r" | python -c 'import sys,json
try:
    d=json.load(sys.stdin); s=d.get("error",{}).get("detail",{}).get("suggestions",[])
    print(",".join(s) if isinstance(s,list) else "")
except Exception:
    print("")')
if [ "$err_type" = "CLASS_NOT_FOUND" ] && [[ "$suggestions" == *Node3D* ]]; then
  pass "lowercase node3d → CLASS_NOT_FOUND, case-insensitive suggestions ($suggestions)"
else
  fail "lowercase node3d → CLASS_NOT_FOUND, case-insensitive suggestions" "got type=$err_type suggestions=$suggestions
      raw: $r"
fi

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 instantiate: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
