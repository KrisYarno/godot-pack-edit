#!/usr/bin/env bash
# phase-5-cache-lifecycle.sh — P5-13 LRU + close + flush tests.

set -u

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"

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

jq_field() {
  printf '%s' "$1" | python -c "import sys,json
try:
    d = json.load(sys.stdin)
    for k in '$2'.split('.'):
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

echo "========== open 3 resources → cache populated =========="
r=$(send_cmd "open_resource" '{"path":"res://resources/weapon_ak.tres"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "open_resource" '{"path":"res://resources/weapon_shotgun.tres"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "open_resource" '{"path":"res://resources/enemy_grunt.tres"}' $SEQ); SEQ=$((SEQ + 1))

r=$(send_cmd "_debug_resource_cache_state" '{}' $SEQ); SEQ=$((SEQ + 1))
size=$(jq_field "$r" "result.size")
[ "$size" = "3" ] && pass "cache size=3 after 3 opens" || fail "cache size after 3 opens" "size=$size — $r"

echo "========== close_resource =========="
r=$(send_cmd "close_resource" '{"path":"res://resources/weapon_shotgun.tres"}' $SEQ); SEQ=$((SEQ + 1))
was=$(jq_field "$r" "result.was_cached")
[ "$was" = "True" ] && pass "close_resource was_cached=True" || fail "close was_cached" "$r"

r=$(send_cmd "_debug_resource_cache_state" '{}' $SEQ); SEQ=$((SEQ + 1))
size=$(jq_field "$r" "result.size")
[ "$size" = "2" ] && pass "cache size=2 after close" || fail "cache size after close" "size=$size — $r"

echo "========== close unknown =========="
r=$(send_cmd "close_resource" '{"path":"res://nosuch.tres"}' $SEQ); SEQ=$((SEQ + 1))
was=$(jq_field "$r" "result.was_cached")
[ "$was" = "False" ] && pass "close unknown → was_cached=False" || fail "close unknown" "$r"

echo "========== LRU MRU promotion =========="
# State: cache has [weapon_ak, weapon_pickup_a] (weapon_shotgun was closed)
# Touch weapon_ak via get_resource_property → promotes to MRU end
r=$(send_cmd "get_resource_property" '{"path":"res://resources/weapon_ak.tres","property_name":"damage"}' $SEQ); SEQ=$((SEQ + 1))
r=$(send_cmd "_debug_resource_cache_state" '{}' $SEQ); SEQ=$((SEQ + 1))
# paths_mru[1] (back) should be weapon_ak
mru_last=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
mru=d.get('result',{}).get('paths_mru',[])
print(mru[-1] if mru else '')")
if [[ "$mru_last" == *"weapon_ak.tres" ]]; then
  pass "MRU promotion: weapon_ak at back after access"
else
  fail "MRU promotion" "mru_last=$mru_last — $r"
fi

echo "========== flush_resource_cache =========="
r=$(send_cmd "flush_resource_cache" '{}' $SEQ); SEQ=$((SEQ + 1))
count=$(jq_field "$r" "result.count")
if [ -n "$count" ] && [ "$count" -ge 2 ]; then
  pass "flush returned count=$count"
else
  fail "flush count" "count=$count — $r"
fi

r=$(send_cmd "_debug_resource_cache_state" '{}' $SEQ); SEQ=$((SEQ + 1))
size=$(jq_field "$r" "result.size")
[ "$size" = "0" ] && pass "cache size=0 after flush" || fail "cache size after flush" "size=$size — $r"

echo "========== reload after flush =========="
r=$(send_cmd "get_resource_property" '{"path":"res://resources/weapon_ak.tres","property_name":"damage"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "ok")" = "True" ] && pass "get_resource_property works after flush (reloaded)" || fail "reload after flush" "$r"

"$WRAPPER" quit >/dev/null 2>&1 || true

echo ""
echo "================================================================"
echo "Phase 5 cache-lifecycle: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
