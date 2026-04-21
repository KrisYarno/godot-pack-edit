#!/usr/bin/env bash
# install-plugin.sh — idempotent install + enable of godot_pack_editor
# EditorPlugin in a target Godot project.
#
# Usage:
#   bash install-plugin.sh /path/to/target-godot-project/
#
# Actions (idempotent — safe to re-run after git pull):
#   1. Copy addons/godot_pack_editor/ → <project>/addons/godot_pack_editor/
#   2. Append plugin.cfg path to [editor_plugins] enabled= in project.godot
#      (creates section + line if absent; no-op if already present)
#
# Requirements:
#   - python (for project.godot parsing — python3 broken on Windows per
#     CLAUDE.md, falls back to `py -3`)

set -euo pipefail

log() { printf '[godot-pack-edit/install] %s\n' "$*"; }
die() { printf '[godot-pack-edit/install] ERROR: %s\n' "$*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ADDONS_SRC="$REPO_ROOT/addons/godot_pack_editor"
PLUGIN_PATH="res://addons/godot_pack_editor/plugin.cfg"

# Resolve python binary (python3 → python → py -3 per CLAUDE.md cascade)
if command -v python >/dev/null 2>&1; then
  PY=python
elif command -v python3 >/dev/null 2>&1; then
  PY=python3
elif command -v py >/dev/null 2>&1; then
  PY="py -3"
else
  die "python not found (tried python, python3, py)"
fi

if [ $# -lt 1 ]; then
  die "usage: $0 <godot-project-dir>"
fi

TARGET="$1"
TARGET="${TARGET%/}"  # strip trailing slash

if [ ! -d "$TARGET" ]; then
  die "target dir not found: $TARGET"
fi

if [ ! -f "$TARGET/project.godot" ]; then
  die "$TARGET/project.godot not found — is this a Godot project?"
fi

if [ ! -d "$ADDONS_SRC" ]; then
  die "addons source not found at expected path: $ADDONS_SRC"
fi

# ─── Install addon (copy) ─────────────────────────────────────────────

DEST_ADDONS="$TARGET/addons/godot_pack_editor"
mkdir -p "$TARGET/addons"

# Remove existing to avoid stale files when plugin ships fewer files
# than a prior version.
if [ -e "$DEST_ADDONS" ]; then
  rm -rf "$DEST_ADDONS"
fi
cp -r "$ADDONS_SRC" "$DEST_ADDONS"
log "addon copied → $DEST_ADDONS"

# ─── Enable plugin in project.godot (idempotent) ──────────────────────

PROJECT_GODOT="$TARGET/project.godot"

$PY - "$PROJECT_GODOT" "$PLUGIN_PATH" <<'PYEOF'
import sys, re

path, plugin = sys.argv[1], sys.argv[2]

with open(path, 'r', encoding='utf-8') as f:
    text = f.read()
original = text

def find_section(text, name):
    # Return (start, end) indices of the section body (between [name]
    # and the next [section] or EOF). Returns (None, None) if absent.
    pat = re.compile(r'^\[' + re.escape(name) + r'\]\s*$', re.MULTILINE)
    m = pat.search(text)
    if not m:
        return (None, None)
    start = m.end()
    next_m = re.search(r'^\[', text[start:], re.MULTILINE)
    end = start + next_m.start() if next_m else len(text)
    return (start, end)

start, end = find_section(text, 'editor_plugins')
if start is None:
    # Append new section
    if not text.endswith('\n'):
        text += '\n'
    text += f'\n[editor_plugins]\n\nenabled=PackedStringArray("{plugin}")\n'
else:
    body = text[start:end]
    line_match = re.search(r'^(enabled=PackedStringArray\()([^)]*)(\))', body, re.MULTILINE)
    if line_match:
        current = line_match.group(2)
        # Parse existing items (comma-separated quoted strings)
        items = [s.strip().strip('"') for s in current.split(',') if s.strip()]
        if plugin in items:
            print("plugin already enabled (no change)")
            sys.exit(0)
        items.append(plugin)
        new_line = line_match.group(1) + ','.join(f'"{i}"' for i in items) + line_match.group(3)
        new_body = body[:line_match.start()] + new_line + body[line_match.end():]
        text = text[:start] + new_body + text[end:]
    else:
        # Section exists but no enabled= line — insert one
        insert = f'\nenabled=PackedStringArray("{plugin}")\n'
        text = text[:end] + insert + text[end:]

if text != original:
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    print(f"enabled: {plugin}")
else:
    print("no change needed")
PYEOF

log "install complete. Restart Godot editor to load the plugin."
