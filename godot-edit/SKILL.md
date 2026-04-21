---
name: godot-edit
description: Drive the Godot 4.6.x editor to inspect and edit scenes/resources programmatically. Use when user asks to scaffold a new scene, batch-edit properties across .tres resources, inspect a scene's node tree structure, or verify scene-code consistency. Requires godot-pack-edit EditorPlugin installed in the target Godot project and GODOT_PACK_GODOT_BIN environment variable set. User MUST have their own Godot editor closed before invoking.
---

# godot-edit

Scripted driver for the Godot 4.6.x editor. EditorPlugin + file-based command channel. Sibling of `/godot-run` (runtime) and `/godot-qa` (visual QA).

**Status: Production.** Phases 1–5.2 complete. 157 regression tests green. Smoke-tested against real Godot projects (horde-shooter weapon scaffolding). ~40 commands across lifecycle, inspection, scene editing, resource editing, and bulk `batch`.

## Claude, start here

Before running anything, read **`docs/claude-guide.md`** in this repo. It's written for future Claude sessions and covers: bootstrapping checklist, command-channel protocol (the wrapper CLI only implements `launch`/`quit`/`ping`/`status`/`check-editor-ready` — every other command goes through a JSON file channel), variant payload cheatsheet, worked recipes from the smoke tests, error taxonomy, and known gotchas that already tripped prior sessions.

For exact arg specs: **`docs/command-reference.md`**.
For design rationale: **`docs/design.md`**.

## Prerequisites (60-second version)

1. `GODOT_PACK_GODOT_BIN` env var points at a Godot 4.6.x editor binary (Steam/GodotSteam build if the project uses GodotSteam).
2. Target project has the EditorPlugin installed:
   ```bash
   bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh <project-dir>
   ```
3. User's own Godot editor is closed. **Always confirm before launching** — concurrent editors race on save and corrupt `.tscn`/`.tres` files.
4. After any update to this skill, re-run `install-plugin.sh` in each target project; the addon must match the wrapper.

## Command surface at a glance

**Lifecycle (via wrapper CLI):** `launch`, `quit`, `ping`, `status`, `check-editor-ready`.

**Inspection:** `get_tree`, `get_node_info`, `get_property`, `get_properties`, `list_scenes`, `list_resources`, `list_global_classes` (with `extends` filter), `find_nodes`, `find_resources`, `list_signals`.

**Scene editing:** `open_scene`, `close_scene`, `save_scene`, `save_scene_as`, `create_node` (engine/user classes), `instance_scene` (PackedScenes — `.tscn`/`.fbx`/`.blend`/`.gltf`), `delete_node`, `rename_node`, `reparent`, `set_owner`, `attach_script`, `detach_script`, `add_to_group`, `remove_from_group`, `set_property`, `invoke_method` (allowlist-gated), `connect_signal`, `disconnect_signal`, `copy_node`.

**Resource editing:** `open_resource`, `create_resource`, `get_resource_property`, `set_resource_property`, `save_resource`, `close_resource`, `flush_resource_cache`.

**Bulk:** `batch` — executes up to 1000 sub-commands in one round trip. Measured ~77× faster than sequential for create_node workloads.

## When to use

- Scaffolding content: new weapon/enemy/item scenes from imported assets
- Bulk property edits across many `.tres` of the same class
- Inspection: verify a scene tree matches what a script expects
- Signal wiring: connect/disconnect between nodes in a scene with `CONNECT_PERSIST`
- Duplication: template-clone an existing node with groups/scripts preserved

## When NOT to use

- User's Godot editor is open → ask them to close it first
- UI driving (menu navigation, dialog clicks) → not supported
- Visual shader graphs / AnimationTree state-graph editing → not supported
- `.gd` script editing → use the `Edit` tool on the file directly (script content is plain text, editor involvement just slows it down)

## Where things live

| Path | Purpose |
|---|---|
| `~/.claude/skills/godot-pack-edit/` | Skill source + wrapper + tests + docs |
| `~/.claude/skills/godot-pack-edit/docs/claude-guide.md` | **Primary AI-reader doc** — recipes, gotchas, protocol |
| `~/.claude/skills/godot-pack-edit/docs/command-reference.md` | Authoritative arg specs per command |
| `~/.godot-pack/projects/{slug}/godot-edit-channel/` | Runtime file channel (`command.json`, `result.json`, `heartbeat`, `pid`, `editor.log`) |
| `<project>/addons/godot_pack_editor/` | EditorPlugin installed into each target project |
