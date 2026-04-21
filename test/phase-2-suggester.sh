#!/usr/bin/env bash
# phase-2-suggester.sh — P2-04 Levenshtein suggester tests.
#
# Exercises Suggester.suggest() via `_debug_suggest` dispatch and
# Suggester.suggest_class() via `_debug_suggest_class`. Verifies:
#   - "Nod3D" against {Node3D, Node2D, Node} ranks Node3D first
#   - No false-positive matches at distance > max_distance (3)
#   - Case-insensitive match ("NOD3D" → Node3D still ranks)
#   - Tie-break order is alphabetical (distance asc, word asc)
#   - suggest_class finds engine classes via ClassDB
#   - Empty input returns empty array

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

# Send cmd with args payload, extract result.suggestions as canonical
# JSON array (sorted-keys-ignored; order is meaningful for suggester).
send_suggest() {
  local cmd=$1
  local args_json=$2
  local seq=$3
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args_json" > "$CHANNEL_DIR/command.json.tmp"
  mv "$CHANNEL_DIR/command.json.tmp" "$CHANNEL_DIR/command.json"
  for _ in $(seq 1 40); do
    [ -f "$CHANNEL_DIR/result.json" ] && break
    sleep 0.05
  done
  if [ ! -f "$CHANNEL_DIR/result.json" ]; then
    echo "NORESULT"
    return
  fi
  local result
  result=$(cat "$CHANNEL_DIR/result.json")
  rm -f "$CHANNEL_DIR/result.json"
  printf '%s' "$result" | python -c 'import sys,json
d=json.load(sys.stdin)
if not d.get("ok"):
    print("ERR:" + json.dumps(d.get("error",{})))
else:
    print(json.dumps(d.get("result",{}).get("suggestions", [])))' 2>/dev/null || echo "PARSEERR"
}

# Assert suggestions equal expected (JSON array, order-sensitive)
assert_suggest() {
  local label=$1
  local cmd=$2
  local args_json=$3
  local expected=$4
  local seq=$5
  local got
  got=$(send_suggest "$cmd" "$args_json" "$seq")
  if [ "$got" = "$expected" ]; then
    pass "$label"
  else
    fail "$label" "
      expected: $expected
      got:      $got"
  fi
}

# Assert a suggestion list contains `word` at position `index`
assert_suggest_first() {
  local label=$1
  local cmd=$2
  local args_json=$3
  local first_word=$4
  local seq=$5
  local got
  got=$(send_suggest "$cmd" "$args_json" "$seq")
  local actual_first
  actual_first=$(printf '%s' "$got" | python -c 'import sys,json
try:
    a=json.load(sys.stdin)
    print(a[0] if a else "")
except Exception:
    print("")' 2>/dev/null)
  if [ "$actual_first" = "$first_word" ]; then
    pass "$label"
  else
    fail "$label" "
      expected first: $first_word
      got:            $got"
  fi
}

# Setup
rm -rf "$FIXTURE/addons/godot_pack_editor" "$FIXTURE/.godot"
cp -r "$ADDONS_SRC" "$FIXTURE/addons/godot_pack_editor"
rm -rf "$CHANNEL_DIR"

cd "$FIXTURE"
"$WRAPPER" launch --ready-timeout 30 >/dev/null

echo "========== Generic suggest() =========="

# Plan's acceptance: "Nod3D" ranks Node3D first.
# Distances (case-insensitive): Node3D=1 (insert 'e'); Node=2 (replace '3'→'e',
# delete 'D'); Node2D=2 (insert 'e', swap '3'→'2'); MeshInstance3D>3 (excluded).
# Tie-break at distance 2 is alphabetical: Node < Node2D.
assert_suggest "Nod3D → Node3D first (among typo candidates)" \
  "_debug_suggest" \
  '{"input":"Nod3D","candidates":["Node3D","Node2D","Node","MeshInstance3D"]}' \
  '["Node3D", "Node", "Node2D"]' \
  1

# Filter out distance > max_distance (3). "Nod3D" vs "MeshInstance3D"
# is distance 10+, must be excluded.
assert_suggest "MeshInstance3D is dropped (dist > 3)" \
  "_debug_suggest" \
  '{"input":"Nod3D","candidates":["MeshInstance3D","NinePatchRect"]}' \
  '[]' \
  2

# Case-insensitive matching: uppercase input should still rank Node3D.
assert_suggest_first "NOD3D is case-insensitive" \
  "_debug_suggest" \
  '{"input":"NOD3D","candidates":["Node3D","Node2D","Area2D"]}' \
  'Node3D' \
  3

# Alphabetical tie-break: bat (dist 1), car (dist 1), dog (dist 3, all chars
# differ) all within default cap of 3. Dist-1 tier sorts alpha: bat < car.
assert_suggest "tie-break alphabetical + dist-3 tail" \
  "_debug_suggest" \
  '{"input":"cat","candidates":["car","bat","dog"]}' \
  '["bat", "car", "dog"]' \
  4

# Empty input → empty result (doesn't suggest the whole world).
assert_suggest "empty input → empty" \
  "_debug_suggest" \
  '{"input":"","candidates":["Node3D","Node2D"]}' \
  '[]' \
  5

# Empty candidates → empty result.
assert_suggest "empty candidates → empty" \
  "_debug_suggest" \
  '{"input":"Nod3D","candidates":[]}' \
  '[]' \
  6

# top_n caps output even when many candidates match.
# All "ab" + 1 char are distance 1 from "ab": ab{c,d,e,f,g}.
# With top_n=3, expect first 3 alphabetically.
assert_suggest "top_n caps results" \
  "_debug_suggest" \
  '{"input":"ab","candidates":["abc","abd","abe","abf","abg"],"top_n":3}' \
  '["abc", "abd", "abe"]' \
  7

# max_distance override: distance 2 match dropped when cap=1.
assert_suggest "max_distance override (cap=1 drops dist-2)" \
  "_debug_suggest" \
  '{"input":"abc","candidates":["abc","abcd","abcde"],"max_distance":1}' \
  '["abc", "abcd"]' \
  8

echo ""
echo "========== suggest_class (ClassDB integration) =========="

# Nod3D → Node3D at head of list. Don't compare the whole list since
# ClassDB may have multiple distance-≤3 neighbors we don't want to
# hard-code against (brittle).
assert_suggest_first "Nod3D → Node3D (from ClassDB)" \
  "_debug_suggest_class" \
  '{"query":"Nod3D"}' \
  'Node3D' \
  10

# CharacterBody typo → CharacterBody3D or CharacterBody2D first.
# Just verify *something* close ranks first (don't pin exact string).
got_char=$(send_suggest "_debug_suggest_class" '{"query":"CharacterBody"}' 11)
first_char=$(printf '%s' "$got_char" | python -c 'import sys,json
try:
    a=json.load(sys.stdin); print(a[0] if a else "")
except Exception:
    print("")')
if [[ "$first_char" == CharacterBody* ]]; then
  pass "CharacterBody → CharacterBody*D first"
else
  fail "CharacterBody → CharacterBody*D first" "got: $got_char"
fi

# Nonsense query → empty (no class within distance 3).
assert_suggest "qwertyzxcvbn → empty" \
  "_debug_suggest_class" \
  '{"query":"qwertyzxcvbn"}' \
  '[]' \
  12

"$WRAPPER" quit >/dev/null

echo ""
echo "================================================================"
echo "Phase 2 suggester: PASS=$PASS FAIL=$FAIL"
if [ $FAIL -gt 0 ]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do
    echo "  - $n"
  done
fi
[ $FAIL -eq 0 ] && exit 0 || exit 1
