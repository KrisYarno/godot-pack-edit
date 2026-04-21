---
name: godot-edit
description: Drive the Godot 4.6.x editor to inspect and edit scenes/resources programmatically. Use when user asks to scaffold a new scene, batch-edit properties across .tres resources, inspect a scene's node tree structure, or verify scene-code consistency. Requires godot-pack-edit EditorPlugin installed in the target Godot project and GODOT_PACK_GODOT_BIN environment variable set. User MUST have their own Godot editor closed before invoking.
---

# godot-edit

Editor-time sibling of `/godot-run` (runtime driving). Drives Godot
4.6.x editor as a subprocess via an EditorPlugin + file-based command
channel.

**Status: Phase 1 MVP (in development).** Not all commands are yet
implemented. See repo's `docs/dev-plan.md` for the build schedule.

## Prerequisites

1. `godot-pack-edit` installed at `~/.claude/skills/godot-pack-edit/`.
2. `setup` has been run (registers this skill).
3. `GODOT_PACK_GODOT_BIN` environment variable points to a
   Godot 4.6.x console executable.
4. Target Godot project has the EditorPlugin installed. Run:
   ```bash
   bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh /path/to/project/
   ```
5. **Closed-editor constraint:** the user's own Godot editor must be
   closed during invocation. Third-party editor plugins that hook
   `resource_saved`/`scene_saved` (Dialogic, GUT, custom importers)
   should also be disabled during sessions.

## Phase 1 commands (read-only inspection)

```bash
# Lifecycle
godot-pack-edit launch [--project PATH] [--ready-timeout N]
godot-pack-edit status
godot-pack-edit quit

# Diagnostics
godot-pack-edit ping
godot-pack-edit check-editor-ready

# Read operations
godot-pack-edit get-tree [--scene PATH]
godot-pack-edit get-node-info NODE_PATH
godot-pack-edit get-property NODE_PATH PROPERTY
godot-pack-edit get-properties NODE_PATH PROP1 [PROP2 ...]
godot-pack-edit list-scenes
godot-pack-edit list-resources
godot-pack-edit list-global-classes
```

## Phase 2 commands (scene editing — coming)

`open_scene`, `save_scene`, `save_scene_as`, `create_node`,
`delete_node`, `reparent`, `rename_node`, `set_property`, `set_owner`,
`attach_script`, `detach_script`, `add_to_group`, `remove_from_group`,
`invoke_method` (allowlisted).

## Phase 3 commands (resource editing — coming)

`open_resource`, `list_properties`, `set_resource_property`,
`save_resource`, `create_resource`, `reload_resource_from_disk`.

## When to use

- "What's the structure of the player scene?"
- "Set `muzzle_flash_scene` on every weapon `.tres` that has it unset"
- "Scaffold a new enemy scene with HealthComponent + TargetingComponent"
- "Verify the scene tree matches what `player.gd` expects"

## When NOT to use

- The user's Godot editor is currently open (ask them to close first)
- You need UI driving (menu navigation, clicking buttons) — not
  supported; see design §2 non-goals
- Visual shader or AnimationTree state-graph editing — not supported
- Script editing — just use the `Edit` tool on the `.gd` file

## Where things live

| Path | Purpose |
|---|---|
| `~/.claude/skills/godot-pack-edit/` | This skill's source |
| `~/.godot-pack/projects/{slug}/godot-edit-channel/` | Runtime command channel per project |
| `<project>/addons/godot_pack_editor/` | The EditorPlugin installed into target projects |
