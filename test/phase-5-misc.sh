#!/usr/bin/env bash
# phase-5-misc.sh — P5-17 list_global_classes extends filter, P5-19
# rotation, P5-21 sub_resource_property extension.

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

# Pre-seed 1.1MB unsupported log to trigger rotation. user:// maps
# to Godot's app data folder; for test-fixture it's $HOME/AppData/Roaming/godot/app_userdata/test-fixture/
# but we don't need to locate it — we trigger rotation via sequential
# calls that add log entries and size grows naturally… but that's slow.
# Instead, pre-create the file to force rotation on first blocked call.
USER_DIR="$HOME/AppData/Roaming/Godot/app_userdata/godot-pack-edit test-fixture"
LOG_FILE="$USER_DIR/godot-pack-unsupported.jsonl"
# Convert msys /c/... path to Windows C:\... for Python
USER_DIR_WIN=$(cygpath -w "$USER_DIR" 2>/dev/null || echo "$USER_DIR")
# Create a >1MB file (python handles dir creation + cleanup)
python -c "
import os, pathlib
p = pathlib.Path(r'''$USER_DIR_WIN''')
p.mkdir(parents=True, exist_ok=True)
log = p / 'godot-pack-unsupported.jsonl'
rot = p / 'godot-pack-unsupported.jsonl.1'
if rot.exists(): rot.unlink()
with open(log, 'w') as f:
    for i in range(15000):
        f.write('{\"ts\":\"2026-04-21T17:00:00\",\"class\":\"Filler\",\"method\":\"pad\",\"reason\":\"seed\"}\n')
print('seeded size:', os.path.getsize(log))
"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

SEQ=1

echo "========== rotation (triggered on first blocked invoke_method) =========="
# Verify the pre-seeded file is present
echo "  [DEBUG] pre-test: LOG exists? $([ -f "$LOG_FILE" ] && echo yes || echo no); .1 exists? $([ -f "$USER_DIR/godot-pack-unsupported.jsonl.1" ] && echo yes || echo no)"
echo "  [DEBUG] pre-test size: $(stat -c%s "$LOG_FILE" 2>/dev/null || stat -f%z "$LOG_FILE" 2>/dev/null)"
# Open a scene + trigger blocked invoke → will hit _log_unsupported, which
# pre-checks size > 1MB → rotates main → .1 → recreates main with fresh entry.
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_groups.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Enemy1","method":"queue_free","args":[]}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
if [ -f "$USER_DIR/godot-pack-unsupported.jsonl.1" ]; then
  main_size=$(stat -c%s "$LOG_FILE" 2>/dev/null || stat -f%z "$LOG_FILE" 2>/dev/null || echo "?")
  rotated_size=$(stat -c%s "$USER_DIR/godot-pack-unsupported.jsonl.1" 2>/dev/null || stat -f%z "$USER_DIR/godot-pack-unsupported.jsonl.1" 2>/dev/null || echo "?")
  pass "rotation: .1 exists ($rotated_size bytes), main reset ($main_size bytes)"
  FIRST_ROTATED_HASH=$(python -c "import hashlib, sys
with open(r'''$USER_DIR_WIN\\godot-pack-unsupported.jsonl.1''','rb') as f:
    print(hashlib.sha256(f.read()).hexdigest()[:16])" 2>/dev/null || echo "?")
else
  fail "rotation" ".1 file not found at $USER_DIR/godot-pack-unsupported.jsonl.1"
  FIRST_ROTATED_HASH="?"
fi

echo "========== double rotation (.1 replaced with new content) =========="
# Re-seed main log to >1MB with DIFFERENT content. Trigger another
# blocked invoke_method → rotation 2 should overwrite .1 with this new
# content (not leave the original first-rotation .1 intact).
python -c "
import pathlib
p = pathlib.Path(r'''$USER_DIR_WIN''')
log = p / 'godot-pack-unsupported.jsonl'
with open(log, 'w') as f:
    for i in range(15000):
        f.write('{\"ts\":\"ROUND2\",\"class\":\"Filler2\",\"method\":\"pad2\",\"reason\":\"seed2\"}\n')
"
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Enemy2","method":"queue_free","args":[]}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
if [ -f "$USER_DIR/godot-pack-unsupported.jsonl.1" ]; then
  SECOND_ROTATED_HASH=$(python -c "import hashlib
with open(r'''$USER_DIR_WIN\\godot-pack-unsupported.jsonl.1''','rb') as f:
    print(hashlib.sha256(f.read()).hexdigest()[:16])" 2>/dev/null || echo "?")
  if [ "$SECOND_ROTATED_HASH" != "$FIRST_ROTATED_HASH" ] && [ "$SECOND_ROTATED_HASH" != "?" ]; then
    pass "double rotation: .1 replaced (first=$FIRST_ROTATED_HASH second=$SECOND_ROTATED_HASH)"
  else
    fail "double rotation" "first=$FIRST_ROTATED_HASH second=$SECOND_ROTATED_HASH (expected different)"
  fi
else
  fail "double rotation" ".1 file missing after second rotation"
fi
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

echo "========== list_global_classes extends=Resource =========="
r=$(send_cmd "list_global_classes" '{"extends":"Resource"}' $SEQ); SEQ=$((SEQ + 1))
# Expect WeaponData + EnemyData (+ maybe others from signal_receiver/emitter which extend Node/Node3D)
count=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
classes=d.get('result',{}).get('classes',[])
names=[c.get('class','') for c in classes]
print(len(names))
print('|'.join(sorted(names)))")
n=$(echo "$count" | head -1)
names=$(echo "$count" | tail -1)
if [ -n "$n" ] && [ "$n" -ge 2 ]; then
  # Must include at least WeaponData and EnemyData
  if [[ "$names" == *"WeaponData"* ]] && [[ "$names" == *"EnemyData"* ]]; then
    pass "extends=Resource returns $n classes including WeaponData + EnemyData"
  else
    fail "extends=Resource missing WeaponData/EnemyData" "names=$names"
  fi
else
  fail "extends=Resource" "n=$n — $r"
fi

echo "========== list_global_classes extends=Node3D =========="
r=$(send_cmd "list_global_classes" '{"extends":"Node3D"}' $SEQ); SEQ=$((SEQ + 1))
# test_target + signal_emitter extend Node3D
n=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
print(len(d.get('result',{}).get('classes',[])))")
if [ -n "$n" ] && [ "$n" -ge 1 ]; then
  pass "extends=Node3D returns $n classes"
else
  fail "extends=Node3D" "n=$n — $r"
fi

echo "========== list_global_classes no filter (regression) =========="
r=$(send_cmd "list_global_classes" '{}' $SEQ); SEQ=$((SEQ + 1))
n=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
print(len(d.get('result',{}).get('classes',[])))")
if [ -n "$n" ] && [ "$n" -ge 3 ]; then
  pass "no filter returns $n classes (backward compat)"
else
  fail "no filter regression" "n=$n — $r"
fi

echo "========== invoke_method sub_resource_property — happy path =========="
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_replication.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","sub_resource_property":"replication_config","method":"add_property","args":[{"__type":"NodePath","path":".:scale"}]}' $SEQ); SEQ=$((SEQ + 1))
ok=$(jq_field "$r" "ok")
ret_class=$(jq_field "$r" "result.class")
[ "$ok" = "True" ] && [ "$ret_class" = "SceneReplicationConfig" ] && pass "add_property on sub-resource → ok, class=SceneReplicationConfig" || fail "sub_resource add_property" "$r"

echo "========== invoke_method sub_resource_property — error paths =========="
# PROPERTY_NOT_FOUND
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","sub_resource_property":"no_such_property","method":"add_property","args":[]}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "PROPERTY_NOT_FOUND" ] && pass "sub_resource_property=missing → PROPERTY_NOT_FOUND" || fail "sub PROPERTY_NOT_FOUND" "$r"

# OPERATION_BLOCKED against sub-resource class (SceneReplicationConfig)
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","sub_resource_property":"replication_config","method":"queue_free","args":[]}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "OPERATION_BLOCKED" ] && pass "queue_free on SceneReplicationConfig → OPERATION_BLOCKED (allowlist vs sub-class)" || fail "sub allowlist" "$r"

# INVALID_VALUE — sub_resource_property resolves to a non-Resource value.
# `name` is a StringName (not a Resource); confirms the `is Resource`
# gate at mutation.gd fires.
r=$(send_cmd "invoke_method" '{"node_path":"/root/Root/Sync","sub_resource_property":"name","method":"add_property","args":[]}' $SEQ); SEQ=$((SEQ + 1))
etype=$(jq_field "$r" "error.type")
[ "$etype" = "INVALID_VALUE" ] && pass "sub_resource_property=non-Resource (name) → INVALID_VALUE" || fail "sub non-Resource" "etype=$etype — $r"

echo "========== list_global_classes extends (global-to-global transitive) =========="
# StrongWeapon extends WeaponData extends Resource. extends=WeaponData
# must return StrongWeapon (proves user-class → user-class base-chain walk).
r=$(send_cmd "list_global_classes" '{"extends":"WeaponData"}' $SEQ); SEQ=$((SEQ + 1))
found=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
names=[c.get('class','') for c in d.get('result',{}).get('classes',[])]
print('yes' if 'StrongWeapon' in names else 'no:' + ','.join(names))")
[ "$found" = "yes" ] && pass "extends=WeaponData returns StrongWeapon (global-to-global walk)" || fail "global-to-global extends" "$found — $r"

r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.2

# (rotation test moved to top, before any other blocked invoke_method calls)

"$WRAPPER" quit >/dev/null 2>&1 || true

# Cleanup log artifacts
rm -f "$LOG_FILE" "$USER_DIR/godot-pack-unsupported.jsonl.1" 2>/dev/null || true

echo ""
echo "================================================================"
echo "Phase 5 misc: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
