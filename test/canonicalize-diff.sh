#!/usr/bin/env bash
# canonicalize-diff.sh — filtered .tscn/.tres diff for P2-06 gate.
#
# Godot 4.6 canonicalizes every save — regenerates uid="uid://..."
# stamps, randomizes the trailing `_XXXXX` suffix on sub_resource /
# ext_resource ids, and may shuffle float formatting. Zero-diff is
# NOT the default. To measure whether a save produced a real change
# we must filter the known noise first.
#
# Filters applied:
#   - `uid="uid://..."` attributes dropped entirely (incl. leading space)
#   - id random suffix stripped: `id="1_abc"` → `id="1"`,
#     `id="CapsuleShape3D_xyz"` → `id="CapsuleShape3D"`
#   - Reference suffix stripped: `SubResource("X_abc")` → `SubResource("X")`,
#     `ExtResource("X_abc")` → `ExtResource("X")`
#   - Trailing whitespace normalized
#
# NOT filtered (these are REAL structural diffs):
#   - Node order / hierarchy
#   - Property values (e.g. `height = 1.8` vs `height = 2.0`)
#   - Ordinal changes (e.g. `id="1"` → `id="2"`)
#   - Added/removed nodes, resources
#
# Usage:
#   canonicalize-diff.sh FILE_A FILE_B
# Exits 0 with `CANONICAL_DIFF_LINES=0` if no filtered diff.
# Exits 1 with unified diff + line count otherwise.

set -u

if [ $# -ne 2 ]; then
  echo "usage: canonicalize-diff.sh FILE_A FILE_B" >&2
  exit 2
fi

A=$1
B=$2

if [ ! -f "$A" ]; then
  echo "ERROR: file not found: $A" >&2
  exit 2
fi
if [ ! -f "$B" ]; then
  echo "ERROR: file not found: $B" >&2
  exit 2
fi

filter() {
  # Emit normalized view of $1 to stdout. sed -E for extended regex.
  # Order: strip uid (simplest), then id suffixes, then reference
  # suffixes, then trailing whitespace.
  sed -E \
    -e 's/[[:space:]]*uid="uid:\/\/[^"]*"//g' \
    -e 's/id="([^"_]+)_[A-Za-z0-9]+"/id="\1"/g' \
    -e 's/SubResource\("([^"_]+)_[A-Za-z0-9]+"\)/SubResource("\1")/g' \
    -e 's/ExtResource\("([^"_]+)_[A-Za-z0-9]+"\)/ExtResource("\1")/g' \
    -e 's/[[:space:]]+$//' \
    "$1"
}

DIFF=$(diff -u <(filter "$A") <(filter "$B") || true)

if [ -z "$DIFF" ]; then
  echo "CANONICAL_DIFF_LINES=0"
  exit 0
fi

# Count meaningful diff lines: +/- content lines only, not the
# `---`/`+++` file headers or `@@` hunk markers.
LINES=$(printf '%s\n' "$DIFF" | awk '
  /^(\+\+\+|---) / { next }
  /^@@/ { next }
  /^[+-]/ { n++ }
  END { print n+0 }')

printf '%s\n' "$DIFF"
echo ""
echo "CANONICAL_DIFF_LINES=$LINES"
[ "$LINES" -eq 0 ] && exit 0 || exit 1
