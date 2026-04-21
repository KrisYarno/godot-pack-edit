#!/usr/bin/env bash
# phase-5-signals.sh — P5-09 list_signals + connect/disconnect tests.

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
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_signals.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3

echo "========== list_signals =========="
# Emitter has user signal "fired" + inherited signals (ready, tree_entered, etc.)
r=$(send_cmd "list_signals" '{"node_path":"/root/Root/Emitter"}' $SEQ); SEQ=$((SEQ + 1))
ok=$(jq_field "$r" "ok")
sigs_count=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
sigs=d.get('result',{}).get('signals',[])
print(len(sigs))
names=[s.get('name','') for s in sigs]
print('fired' in names)")
if [ "$ok" = "True" ]; then
  has_fired=$(echo "$sigs_count" | tail -1)
  nsigs=$(echo "$sigs_count" | head -1)
  [ "$has_fired" = "True" ] && pass "list_signals on Emitter includes user signal 'fired' ($nsigs total)" || fail "list_signals fired" "$r"
else
  fail "list_signals" "$r"
fi

echo "========== list_signals exact schema =========="
# Assert the response shape matches design §4 exactly.
# Fields required: path, signals[{name, args[{name,type}],
# connections[], external_connection_count}].
schema_ok=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
res=d.get('result',{})
if 'path' not in res or 'signals' not in res:
    print('FAIL: missing top-level path or signals'); sys.exit(0)
for s in res['signals']:
    for key in ('name', 'args', 'connections', 'external_connection_count'):
        if key not in s:
            print('FAIL: signal missing field: ' + key); sys.exit(0)
    if not isinstance(s['args'], list):
        print('FAIL: signal.args must be list'); sys.exit(0)
    for a in s['args']:
        if 'name' not in a or 'type' not in a:
            print('FAIL: arg missing name/type'); sys.exit(0)
    if not isinstance(s['connections'], list):
        print('FAIL: signal.connections must be list'); sys.exit(0)
    if not isinstance(s['external_connection_count'], int):
        print('FAIL: external_connection_count must be int'); sys.exit(0)
print('OK')")
[ "$schema_ok" = "OK" ] && pass "list_signals schema matches design §4" || fail "schema" "$schema_ok"

echo "========== connect_signal =========="
# Connect Emitter.fired → Listener._on_emitter_fired
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_emitter_fired"}' $SEQ); SEQ=$((SEQ + 1))
was_already=$(jq_field "$r" "result.was_already_connected")
connected=$(jq_field "$r" "result.connected")
[ "$connected" = "True" ] && [ "$was_already" = "False" ] && pass "connect fresh → connected=True, was_already_connected=False" || fail "connect fresh" "$r"

# Duplicate connect → was_already_connected=True
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_emitter_fired"}' $SEQ); SEQ=$((SEQ + 1))
was_already=$(jq_field "$r" "result.was_already_connected")
[ "$was_already" = "True" ] && pass "duplicate connect → was_already_connected=True" || fail "duplicate connect" "$r"

echo "========== save + grep [connection signal= =========="
r=$(send_cmd "save_scene_as" '{"path":"res://scenes/with_signals_saved.tscn"}' $SEQ); SEQ=$((SEQ + 1))
if grep -q 'connection signal="fired"' "$FIXTURE/scenes/with_signals_saved.tscn" 2>/dev/null; then
  pass "save → [connection signal=\"fired\" present in .tscn (CONNECT_PERSIST proof)"
else
  fail "save persist grep" "no [connection signal= in saved scene"
fi

echo "========== reopen + list_signals shows persist=true =========="
r=$(send_cmd "close_scene" '{}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "open_scene" '{"path":"res://scenes/with_signals_saved.tscn"}' $SEQ); SEQ=$((SEQ + 1))
sleep 0.3
r=$(send_cmd "list_signals" '{"node_path":"/root/Root/Emitter"}' $SEQ); SEQ=$((SEQ + 1))
persist=$(printf '%s' "$r" | python -c "import sys,json
d=json.load(sys.stdin)
sigs=d.get('result',{}).get('signals',[])
for s in sigs:
    if s.get('name')=='fired':
        for c in s.get('connections',[]):
            if c.get('target_path','').endswith('Listener'):
                print(c.get('persist'))
                break")
[ "$persist" = "True" ] && pass "reopen shows persist=True on fired→Listener" || fail "reopen persist" "persist=$persist — $r"

echo "========== disconnect_signal =========="
r=$(send_cmd "disconnect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_emitter_fired"}' $SEQ); SEQ=$((SEQ + 1))
was=$(jq_field "$r" "result.was_connected")
[ "$was" = "True" ] && pass "disconnect existing → was_connected=True" || fail "disconnect existing" "$r"

# Disconnect again → was_connected=False
r=$(send_cmd "disconnect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"_on_emitter_fired"}' $SEQ); SEQ=$((SEQ + 1))
was=$(jq_field "$r" "result.was_connected")
[ "$was" = "False" ] && pass "disconnect non-connection idempotent → was_connected=False" || fail "disconnect idempotent" "$r"

echo "========== error paths =========="
# SIGNAL_NOT_FOUND
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"nope","target_path":"/root/Root/Listener","method_name":"_on_ready"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "SIGNAL_NOT_FOUND" ] && pass "SIGNAL_NOT_FOUND" || fail "SIGNAL_NOT_FOUND" "$r"

# METHOD_NOT_FOUND
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/Root/Listener","method_name":"nosuch_method"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "METHOD_NOT_FOUND" ] && pass "METHOD_NOT_FOUND with suggestions" || fail "METHOD_NOT_FOUND" "$r"

# Autoload target: /root/SomeAutoload (not in scene) → NODE_NOT_FOUND
r=$(send_cmd "connect_signal" '{"source_path":"/root/Root/Emitter","signal_name":"fired","target_path":"/root/SomeAutoload","method_name":"_on_ready"}' $SEQ); SEQ=$((SEQ + 1))
[ "$(jq_field "$r" "error.type")" = "NODE_NOT_FOUND" ] && pass "autoload target → NODE_NOT_FOUND (scene-local scope)" || fail "autoload" "$r"

"$WRAPPER" quit >/dev/null 2>&1 || true
rm -f "$FIXTURE/scenes/with_signals_saved.tscn"

echo ""
echo "================================================================"
echo "Phase 5 signals: PASS=$PASS FAIL=$FAIL"
[ $FAIL -gt 0 ] && { echo "Failed:"; for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done; }
[ $FAIL -eq 0 ] && exit 0 || exit 1
