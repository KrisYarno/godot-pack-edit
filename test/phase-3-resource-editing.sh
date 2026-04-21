#!/usr/bin/env bash
# phase-3-resource-editing.sh — Phase 3 P3-01 through P3-06.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
RES_PATH="res://resources/weapon_ak.tres"
RES_ABS="$FIXTURE/resources/weapon_ak.tres"
CREATED_PATH="res://resources/_p3_created.tres"
CREATED_ABS="$FIXTURE/resources/_p3_created.tres"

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

rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"
rm -f "$CREATED_ABS" "${CREATED_ABS%.tres}.tres.uid"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== P3-01+02 open_resource =========="

r=$(send_cmd "open_resource" "{\"path\":\"$RES_PATH\"}" 1)
ok=$(jq_field "$r" ".ok")
cls=$(jq_field "$r" ".result.class")
script_path=$(jq_field "$r" ".result.script")
if [ "$ok" = "True" ] && [ "$cls" = "Resource" ] && [[ "$script_path" == *weapon_data.gd* ]]; then
  pass "open_resource weapon_ak → class=$cls, script=$script_path"
else
  fail "open_resource weapon_ak" "ok=$ok class=$cls script=$script_path raw: $r"
fi

echo ""
echo "========== P3-03 get_resource_property =========="

r=$(send_cmd "get_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"damage\"}" 2)
val=$(jq_field "$r" ".result.value")
if [ "$val" = "30" ]; then
  pass "get damage → 30"
else
  fail "get damage → 30" "got $val raw: $r"
fi

r=$(send_cmd "get_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"weapon_name\"}" 3)
val=$(jq_field "$r" ".result.value")
if [ "$val" = "AK-47" ]; then
  pass "get weapon_name → AK-47"
else
  fail "get weapon_name → AK-47" "got $val raw: $r"
fi

echo ""
echo "========== P3-04 set_resource_property =========="

r=$(send_cmd "set_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"damage\",\"value\":50}" 4)
ok=$(jq_field "$r" ".ok")
persisted=$(jq_field "$r" ".result.persisted")
if [ "$ok" = "True" ] && [ "$persisted" = "False" ]; then
  pass "set damage=50 (in-memory, persisted=false)"
else
  fail "set damage=50" "ok=$ok persisted=$persisted raw: $r"
fi

r=$(send_cmd "get_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"damage\"}" 5)
val=$(jq_field "$r" ".result.value")
if [ "$val" = "50" ]; then
  pass "get damage after set → 50 (in-memory visible)"
else
  fail "get damage after set → 50" "got $val raw: $r"
fi

echo ""
echo "========== P3-05 save_resource =========="

MTIME_BEFORE=$(stat -c %Y "$RES_ABS" 2>/dev/null || stat -f %m "$RES_ABS" 2>/dev/null || echo 0)
sleep 1.1

r=$(send_cmd "save_resource" "{\"path\":\"$RES_PATH\"}" 6)
ok=$(jq_field "$r" ".ok")
bytes=$(jq_field "$r" ".result.bytes_written")
if [ "$ok" = "True" ] && [ "$bytes" -gt "0" ] 2>/dev/null; then
  pass "save_resource → bytes_written=$bytes"
else
  fail "save_resource" "ok=$ok bytes=$bytes raw: $r"
fi

MTIME_AFTER=$(stat -c %Y "$RES_ABS" 2>/dev/null || stat -f %m "$RES_ABS" 2>/dev/null || echo 0)
if [ "$MTIME_AFTER" -gt "$MTIME_BEFORE" ]; then
  pass "mtime advanced after save"
else
  fail "mtime advanced after save" "before=$MTIME_BEFORE after=$MTIME_AFTER"
fi

r=$(send_cmd "open_resource" "{\"path\":\"$RES_PATH\"}" 7)
r=$(send_cmd "get_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"damage\"}" 8)
val=$(jq_field "$r" ".result.value")
if [ "$val" = "50" ]; then
  pass "reopen: damage=50 persists to disk"
else
  fail "reopen: damage=50 persists" "got $val raw: $r"
fi

echo ""
echo "========== P3-06 create_resource =========="

r=$(send_cmd "create_resource" "{\"class_name\":\"WeaponData\",\"save_path\":\"$CREATED_PATH\"}" 9)
ok=$(jq_field "$r" ".ok")
cls=$(jq_field "$r" ".result.class")
if [ "$ok" = "True" ] && [ "$cls" = "Resource" ]; then
  pass "create_resource WeaponData → Resource class"
else
  fail "create_resource WeaponData" "ok=$ok class=$cls raw: $r"
fi

if [ -f "$CREATED_ABS" ] && [ -s "$CREATED_ABS" ]; then
  pass "created resource file exists on disk"
else
  fail "created resource on disk" "missing or empty at $CREATED_ABS"
fi

echo ""
echo "========== error paths =========="

r=$(send_cmd "open_resource" '{"path":"res://resources/no_such.tres"}' 20)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "RESOURCE_NOT_FOUND" ]; then
  pass "open_resource missing → RESOURCE_NOT_FOUND"
else
  fail "open_resource missing → RESOURCE_NOT_FOUND" "got $err raw: $r"
fi

r=$(send_cmd "get_resource_property" "{\"path\":\"$RES_PATH\",\"property_name\":\"damag\"}" 21)
err=$(jq_field "$r" ".error.type")
suggestions=$(jq_field "$r" ".error.detail.suggestions")
if [ "$err" = "PROPERTY_NOT_FOUND" ] && [[ "$suggestions" == *damage* ]]; then
  pass "typo property → PROPERTY_NOT_FOUND with 'damage' suggestion"
else
  fail "typo property → PROPERTY_NOT_FOUND" "type=$err sugg=$suggestions raw: $r"
fi

r=$(send_cmd "create_resource" "{\"class_name\":\"Node3D\",\"save_path\":\"$CREATED_PATH\"}" 22)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "create_resource Node3D (non-Resource) → INVALID_VALUE"
else
  fail "create_resource Node3D" "got $err raw: $r"
fi

r=$(send_cmd "create_resource" '{"class_name":"WeaponData","save_path":"/tmp/a.tres"}' 23)
err=$(jq_field "$r" ".error.type")
if [ "$err" = "INVALID_VALUE" ]; then
  pass "create_resource non-res:// save_path → INVALID_VALUE"
else
  fail "create_resource non-res://" "got $err raw: $r"
fi

"$WRAPPER" quit >/dev/null
git -C "$REPO_ROOT" checkout -- test-fixture/resources/ 2>/dev/null || true
rm -f "$CREATED_ABS" "${CREATED_ABS%.tres}.tres.uid"

echo ""
echo "================================================================"
echo "Phase 3 resource-editing: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
