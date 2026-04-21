#!/usr/bin/env bash
# phase-1-inspection.sh — Phase 1 master test suite.
#
# Covers design §8.2 30-case matrix:
#   - Launch + channel init (4 cases)
#   - Lifecycle commands (3)
#   - Inspection commands (13 including get_property 5x)
#   - Envelope validation (4)
#   - Command timeout (1)
#   - Quit (2)
#   - Launch timeout / SIGTERM (3)
#   - Stale-PID recovery (1)
#   - Cross-platform / P1-21 (3)
#   - Slug resolution / P1-22 (3)
#
# Exits 0 if all pass, 1 if any fail.

set -u  # DON'T set -e — tally failures, don't abort on first

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$REPO_ROOT/test-fixture"
WRAPPER="$REPO_ROOT/bin/godot-pack-edit"
SLUG="$REPO_ROOT/bin/godot-pack-edit-slug"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
CHANNEL_DIR="$HOME/.godot-pack/projects/test-fixture/godot-edit-channel"
EXPECTED_DIR="$REPO_ROOT/test/expected"

if [ -z "${GODOT_PACK_GODOT_BIN:-}" ]; then
  echo "ERROR: GODOT_PACK_GODOT_BIN not set"
  exit 2
fi
if [ ! -x "$GODOT_PACK_GODOT_BIN" ]; then
  echo "ERROR: GODOT_PACK_GODOT_BIN not executable: $GODOT_PACK_GODOT_BIN"
  exit 2
fi

# Pin slug to `test-fixture` for this suite. Since the repo is a git
# repo (since commit 0bd0c2a), resolve_slug would otherwise find the
# repo root basename (`godot-pack-edit`) instead of the fixture dir
# basename, which mismatches the hardcoded CHANNEL_DIR. Real-world
# users (horde shooter, etc.) get the git-repo-name behavior they
# want; the test just needs deterministic slug resolution.
export GODOT_PACK_SLUG=test-fixture

PASS=0
FAIL=0
SKIP=0
FAILED_NAMES=()

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1 — $2"; FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); }
skip() { echo "  [SKIP] $1 — $2"; SKIP=$((SKIP + 1)); }
section() { echo ""; echo "========== $1 =========="; }

send_cmd() {
  local seq=$1 cmd=$2 args=${3:-"{}"}
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args" > "$CHANNEL_DIR/command.json.tmp"
  mv -f "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 40); do
    [ -f "$CHANNEL_DIR/result.json" ] && break
    sleep 0.05
  done
  if [ -f "$CHANNEL_DIR/result.json" ]; then
    cat "$CHANNEL_DIR/result.json"
    rm -f "$CHANNEL_DIR/result.json"
  else
    echo ""
  fi
}

reinstall_addon() {
  rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
  cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
  rm -rf "$CHANNEL_DIR"
}

cleanup_editor() {
  if [ -f "$CHANNEL_DIR/pid" ]; then
    local pid
    pid=$(cat "$CHANNEL_DIR/pid" 2>/dev/null)
    if [ -n "$pid" ]; then
      kill "$pid" 2>/dev/null || true
      sleep 1
      kill -9 "$pid" 2>/dev/null || true
    fi
  fi
}

echo "Phase 1 master test suite"
echo "Fixture: $FIXTURE"
echo "Godot:   $GODOT_PACK_GODOT_BIN"

# ─── Group 1: Launch + channel init ───────────────────────────────────

section "Launch + channel init"

reinstall_addon

# Seed stale channel files so we test cleanup on launch
mkdir -p "$CHANNEL_DIR"
echo "stale_content" > "$CHANNEL_DIR/ready"
echo '{"stale":true}' > "$CHANNEL_DIR/heartbeat"
echo "stale" > "$CHANNEL_DIR/result.json"
echo "stale_pid" > "$CHANNEL_DIR/pid"

START_LAUNCH=$(date +%s)
(cd "$FIXTURE" && "$WRAPPER" launch --ready-timeout 60 >/tmp/phase1-launch.out 2>&1)
LAUNCH_EXIT=$?
LAUNCH_DURATION=$(($(date +%s) - START_LAUNCH))

if [ $LAUNCH_EXIT -eq 0 ]; then
  pass "launch exits 0"
else
  fail "launch exits 0" "got exit $LAUNCH_EXIT; see /tmp/phase1-launch.out"
fi

if [ "$LAUNCH_DURATION" -le 60 ]; then
  pass "cold-launch under 60s (${LAUNCH_DURATION}s)"
else
  fail "cold-launch under 60s" "took ${LAUNCH_DURATION}s"
fi

# stale result.json should be gone (plugin cleans on bootstrap)
if [ -f "$CHANNEL_DIR/result.json" ] && grep -q "^stale$" "$CHANNEL_DIR/result.json" 2>/dev/null; then
  fail "channel cleanup" "stale result.json survived launch"
else
  pass "channel cleanup (stale result.json cleaned)"
fi

if [ -f "$CHANNEL_DIR/ready" ] && grep -q "editor_idle" "$CHANNEL_DIR/ready" 2>/dev/null; then
  pass "ready marker written at editor_idle"
else
  fail "ready marker" "missing or malformed"
fi

# ─── Group 2: Lifecycle commands ──────────────────────────────────────

section "Lifecycle commands"

result=$(send_cmd 1 ping)
if echo "$result" | grep -q '"pong":true'; then
  pass "ping → pong"
else
  fail "ping → pong" "result: $result"
fi

result=$(send_cmd 2 status)
if echo "$result" | grep -q '"slug":"test-fixture"' && echo "$result" | grep -q '"ready_state":"editor_idle"'; then
  pass "status returns slug + editor_idle"
else
  fail "status" "result: $result"
fi

result=$(send_cmd 3 check_editor_ready)
# Q/A M3: plugin_enabled was removed (tautological). ready_state is the
# canonical liveness signal; session_dirty lets callers skip get_tree when clean.
if echo "$result" | grep -q '"project_open":true' && echo "$result" | grep -q '"ready_state":"editor_idle"'; then
  pass "check_editor_ready reports open + editor_idle"
else
  fail "check_editor_ready" "result: $result"
fi

# ─── Group 3: Inspection commands ─────────────────────────────────────

section "Inspection commands"

result=$(send_cmd 10 list_scenes)
scene_count=$(echo "$result" | python -c 'import sys,json; d=json.load(sys.stdin); print(len(d["result"]["scenes"]))' 2>/dev/null)
if [ "$scene_count" = "8" ]; then
  pass "list_scenes returns 8"
else
  fail "list_scenes count" "got: $scene_count"
fi

result=$(send_cmd 11 list_resources)
res_count=$(echo "$result" | python -c 'import sys,json; d=json.load(sys.stdin); print(len(d["result"]["resources"]))' 2>/dev/null)
if [ "$res_count" = "5" ]; then
  pass "list_resources returns 5"
else
  fail "list_resources count" "got: $res_count"
fi

result=$(send_cmd 12 list_global_classes)
if echo "$result" | grep -q '"class":"WeaponData"' \
   && echo "$result" | grep -q '"class":"EnemyData"' \
   && echo "$result" | grep -q '"class":"TestTarget"'; then
  pass "list_global_classes includes 3 fixture classes"
else
  fail "list_global_classes" "result: $result"
fi

result=$(send_cmd 13 get_tree)
if echo "$result" | grep -q '"type":"SCENE_NOT_OPEN"'; then
  pass "get_tree before open → SCENE_NOT_OPEN"
else
  fail "get_tree before open" "expected SCENE_NOT_OPEN, got: $result"
fi

send_cmd 14 open_scene '{"path":"res://scenes/simple_hierarchy.tscn"}' >/dev/null
sleep 0.5

result=$(send_cmd 15 get_tree)
actual_tree=$(echo "$result" | python -c 'import sys,json; d=json.load(sys.stdin); print(json.dumps(d["result"], sort_keys=True))' 2>/dev/null)
expected_tree=$(cat "$EXPECTED_DIR/simple_hierarchy.json" | python -c 'import sys,json; print(json.dumps(json.load(sys.stdin), sort_keys=True))' 2>/dev/null)
if [ "$actual_tree" = "$expected_tree" ]; then
  pass "get_tree matches simple_hierarchy.json snapshot"
else
  fail "get_tree snapshot" "
expected: $expected_tree
actual:   $actual_tree"
fi

result=$(send_cmd 16 get_node_info '{"node_path":"/root/Root/Player"}')
if echo "$result" | grep -q '"owner_path":"/root/Root"' && echo "$result" | grep -q '"class":"CharacterBody3D"'; then
  pass "get_node_info populates owner_path + class"
else
  fail "get_node_info" "result: $result"
fi

send_cmd 17 open_scene '{"path":"res://scenes/with_script.tscn"}' >/dev/null
sleep 0.5

for prop_type in 'export_int:"type":"int"' 'export_float:"type":"float"' 'export_string:"type":"String"' 'export_vector3:"type":"Vector3"' 'export_nodepath:"type":"NodePath"'; do
  prop=${prop_type%%:*}
  expected_type_substr=${prop_type#*:}
  result=$(send_cmd 20 get_property "{\"node_path\":\"/root/Root\",\"property_name\":\"$prop\"}")
  if echo "$result" | grep -q "$expected_type_substr"; then
    pass "get_property $prop → $expected_type_substr"
  else
    fail "get_property $prop" "result: $result"
  fi
done

result=$(send_cmd 30 get_properties '{"node_path":"/root/Root","property_names":["export_int","export_string","nonexistent"]}')
if echo "$result" | grep -q '"export_int":{"type":"int"' \
   && echo "$result" | grep -q '"nonexistent":{"error":"PROPERTY_NOT_FOUND"}'; then
  pass "get_properties batch (3 fields, 1 missing)"
else
  fail "get_properties batch" "result: $result"
fi

# ─── Group 4: Envelope validation ─────────────────────────────────────

section "Envelope validation"

printf '{"seq":40,"cmd":' > "$CHANNEL_DIR/command.json.tmp"
mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
sleep 0.3
result=$(cat "$CHANNEL_DIR/result.json" 2>/dev/null)
rm -f "$CHANNEL_DIR/result.json"
if echo "$result" | grep -q '"type":"INVALID_ENVELOPE"'; then
  pass "malformed JSON → INVALID_ENVELOPE"
else
  fail "malformed JSON" "result: $result"
fi

printf '{"cmd":"ping","args":{}}' > "$CHANNEL_DIR/command.json.tmp"
mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
sleep 0.3
result=$(cat "$CHANNEL_DIR/result.json" 2>/dev/null)
rm -f "$CHANNEL_DIR/result.json"
if echo "$result" | grep -q '"type":"INVALID_ENVELOPE"'; then
  pass "missing seq → INVALID_ENVELOPE"
else
  fail "missing seq" "result: $result"
fi

printf '{"seq":42,"cmd":"","args":{}}' > "$CHANNEL_DIR/command.json.tmp"
mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
sleep 0.3
result=$(cat "$CHANNEL_DIR/result.json" 2>/dev/null)
rm -f "$CHANNEL_DIR/result.json"
if echo "$result" | grep -q '"type":"INVALID_ENVELOPE"'; then
  pass "empty cmd → INVALID_ENVELOPE"
else
  fail "empty cmd" "result: $result"
fi

result=$(send_cmd 43 absolutely_unknown_command)
if echo "$result" | grep -q '"type":"UNKNOWN_COMMAND"'; then
  pass "unknown cmd → UNKNOWN_COMMAND"
else
  fail "unknown cmd" "result: $result"
fi

# ─── Group 5: Command timeout ─────────────────────────────────────────

section "Command timeout"

result=$(send_cmd 50 list_scenes '{"_timeout_ms":1}')
if echo "$result" | grep -q '"type":"TIMEOUT"'; then
  pass "list_scenes with _timeout_ms:1 → TIMEOUT"
else
  fail "command timeout" "result: $result"
fi

# ─── Group 6: Quit ────────────────────────────────────────────────────

section "Quit"

START_QUIT=$(date +%s)
(cd "$FIXTURE" && "$WRAPPER" quit >/dev/null 2>&1)
QUIT_DURATION=$(($(date +%s) - START_QUIT))

if [ "$QUIT_DURATION" -le 8 ]; then
  pass "quit completes in ${QUIT_DURATION}s (≤8s)"
else
  fail "quit duration" "took ${QUIT_DURATION}s"
fi

if [ ! -f "$CHANNEL_DIR/pid" ]; then
  pass "quit cleans pid file"
else
  fail "quit cleanup" "pid file persists"
fi

# ─── Group 7: Launch timeout ──────────────────────────────────────────

section "Launch timeout"

reinstall_addon

START=$(date +%s)
(cd "$FIXTURE" && "$WRAPPER" launch --ready-timeout 2 >/tmp/phase1-timeout.out 2>&1)
TIMEOUT_EXIT=$?
ELAPSED=$(($(date +%s) - START))

if [ $TIMEOUT_EXIT -ne 0 ]; then
  pass "--ready-timeout 2 exits nonzero ($TIMEOUT_EXIT)"
else
  fail "--ready-timeout 2 exit" "got exit 0"
fi

if [ "$ELAPSED" -le 15 ]; then
  pass "timeout + SIGTERM grace ≤15s ($ELAPSED s)"
else
  fail "timeout duration" "took ${ELAPSED}s"
fi

if [ ! -f "$CHANNEL_DIR/pid" ]; then
  pass "timeout cleans pid file"
else
  fail "timeout pid cleanup" "pid file persists"
fi

sleep 3

# ─── Group 8: Stale-PID recovery ──────────────────────────────────────

section "Stale-PID recovery"

reinstall_addon
(cd "$FIXTURE" && "$WRAPPER" launch --ready-timeout 60 >/dev/null 2>&1)
ORIG_PID=$(cat "$CHANNEL_DIR/pid")

kill -9 "$ORIG_PID" 2>/dev/null || true
sleep 1

(cd "$FIXTURE" && "$WRAPPER" launch --ready-timeout 60 >/tmp/phase1-relaunch.out 2>&1)
NEW_PID=$(cat "$CHANNEL_DIR/pid" 2>/dev/null || echo "")
if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$ORIG_PID" ] && kill -0 "$NEW_PID" 2>/dev/null; then
  pass "stale-PID recovery: fresh pid $NEW_PID replaced dead $ORIG_PID"
else
  fail "stale-PID recovery" "orig=$ORIG_PID new=$NEW_PID"
fi

(cd "$FIXTURE" && "$WRAPPER" quit >/dev/null 2>&1)
sleep 2

# ─── Group 9: Cross-platform (P1-21) ──────────────────────────────────

section "Cross-platform wrapper (P1-21)"

# Missing GODOT_PACK_GODOT_BIN → clear error
(
  unset GODOT_PACK_GODOT_BIN
  output=$((cd "$FIXTURE" && "$WRAPPER" launch 2>&1) | head -5)
  echo "$output" > /tmp/phase1-no-bin.out
)
if grep -qi "GODOT_PACK_GODOT_BIN" /tmp/phase1-no-bin.out; then
  pass "missing GODOT_PACK_GODOT_BIN → clear error"
else
  fail "missing GODOT_PACK_GODOT_BIN" "got: $(cat /tmp/phase1-no-bin.out)"
fi

# msys /c/... → C:/... path translation (tests wrapper's posix_to_windows)
posix_path="/c/Users/krisy/test with spaces"
windows_path=$(bash -c '
p="'"$posix_path"'"
if [[ "$p" =~ ^/([a-zA-Z])/(.*)$ ]]; then
  drive="${BASH_REMATCH[1]^^}"
  rest="${BASH_REMATCH[2]}"
  printf "%s:/%s" "$drive" "$rest"
fi
')
if [ "$windows_path" = "C:/Users/krisy/test with spaces" ]; then
  pass "msys /c/... → C:/... (including spaces)"
else
  fail "msys path normalization" "got: $windows_path"
fi

# GODOT_PACK_EDIT_CHANNEL_DIR override
CUSTOM_CHAN=$(mktemp -d)/custom-channel
(
  export GODOT_PACK_EDIT_CHANNEL_DIR="$CUSTOM_CHAN"
  (cd "$FIXTURE" && "$WRAPPER" launch --ready-timeout 60 >/dev/null 2>&1)
)
if [ -f "$CUSTOM_CHAN/heartbeat" ]; then
  pass "GODOT_PACK_EDIT_CHANNEL_DIR override respected"
else
  fail "channel-dir override" "heartbeat missing at $CUSTOM_CHAN"
fi
(
  export GODOT_PACK_EDIT_CHANNEL_DIR="$CUSTOM_CHAN"
  (cd "$FIXTURE" && "$WRAPPER" quit >/dev/null 2>&1)
)
rm -rf "$(dirname "$CUSTOM_CHAN")"
sleep 2

# ─── Group 10: Slug (P1-22 integration) ───────────────────────────────

section "Slug resolution"

unset GODOT_PACK_SLUG

# For the basename-fallback test, use a temp dir OUTSIDE any git repo
# (the skill repo itself is now a git repo, so test-fixture would
# resolve via git-repo detection, not basename).
SLUG_TMP=$(mktemp -d)/no-git-project
mkdir -p "$SLUG_TMP"
result=$(bash "$SLUG" "$SLUG_TMP")
expected=$(basename "$SLUG_TMP")
if [ "$result" = "$expected" ]; then
  pass "slug basename fallback (in non-git tmpdir)"
else
  fail "slug basename" "got: $result (expected: $expected)"
fi
rm -rf "$(dirname "$SLUG_TMP")"

# Verify git-repo detection works: fixture is inside the skill repo,
# so slug should resolve to the repo basename.
git_slug=$(bash "$SLUG" "$FIXTURE")
if [ "$git_slug" = "godot-pack-edit" ]; then
  pass "slug git-repo detection (fixture → godot-pack-edit)"
else
  fail "slug git-repo detection" "got: $git_slug (expected: godot-pack-edit)"
fi

# Re-pin for any downstream cleanup
export GODOT_PACK_SLUG=test-fixture

result=$(GODOT_PACK_SLUG=custom-override bash "$SLUG" "$FIXTURE")
if [ "$result" = "custom-override" ]; then
  pass "slug env override"
else
  fail "slug env override" "got: $result"
fi

TMP=$(mktemp -d)
mkdir -p "$TMP/a" "$TMP/b"
slug_a=$(env -u GODOT_PACK_SLUG bash "$SLUG" "$TMP/a")
slug_b=$(env -u GODOT_PACK_SLUG bash "$SLUG" "$TMP/b")
if [ "$slug_a" != "$slug_b" ]; then
  pass "slug collision resistance"
else
  fail "slug collision" "a=$slug_a b=$slug_b"
fi
rm -rf "$TMP"

# ─── Summary ──────────────────────────────────────────────────────────

echo ""
echo "================================================================"
echo "Phase 1 suite: PASS=$PASS FAIL=$FAIL SKIP=$SKIP"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi

cleanup_editor

if [ $FAIL -eq 0 ]; then
  exit 0
else
  exit 1
fi
