# godot-pack-edit — design doc

**Status:** v2 — post Q/A revision. Ready for dev planning.
**Scope:** Phase 1-3 MVP; Phase 4-6 mentioned for context, NOT in scope.
**Author:** Kris + Claude Opus 4.7.
**Related:** `godot-pack` (sibling repo, runtime-driving; this doc
describes editor-driving).

Revised 2026-04-17 from v1 following Opus 4.7 adversarial Q/A review
and open-question advisory. Changelog at end of doc.

---

## 1. Purpose

`godot-pack-edit` is a Claude Code skill that lets Claude drive the
Godot 4.6.x **editor** as a child process, programmatically creating
scenes, editing nodes/resources, and saving results to disk. It is
the editor-time sibling of `godot-pack`'s `/godot-run`, which drives
the runtime.

The product of using this skill is **modified project files** (.tscn,
.tres, .gd) on disk, committed back to version control by the user.

### Intended workflows

Eight workflows targeted. Ranked by expected value for a game project:

1. **Scene scaffolding.** "Create a new enemy 'Brute' — Node3D root,
   CharacterBody3D, CollisionShape3D (capsule), MeshInstance3D,
   HealthComponent child, TargetingComponent child,
   MultiplayerSynchronizer with replication config. Save to
   `res://enemies/brute.tscn`."
2. **Inspector batch editing across Resources.** "For every weapon
   `.tres`, set `muzzle_flash_scene` if unset."
3. **Signal wiring.** "Connect `HealthComponent.died` on every enemy
   scene to `SpawnManager._on_enemy_died`." (Phase 4.)
4. **Test-scene generation.** Build a 4-player spawn test scene with
   known-good state for wave-manager testing.
5. **Scene-code consistency review.** Extend code review to open the
   referenced `.tscn` and verify the tree matches what the `.gd`
   expects.
6. **Refactoring aid.** Rename a property across scenes + verify save.
7. **`/godot-qa` expansion** — sweep scene-tree previews for every
   scene without running each in play mode.
8. **Autogeneration of boilerplate.** New player / enemy / weapon
   from a template, parameterized, saved.

Phase 1-3 MVP directly enables workflows 1, 2, 4, 5, 6, 8.
Workflows 3 and 7 arrive in Phase 4-5 after evaluation.

Workflow 1 specifically requires setting `SceneReplicationConfig`
properties via method calls (not plain property writes); a narrow
`invoke_method` allowlist in Phase 2 covers this. Details in §4.2.

### Why a separate repo (not extended godot-pack)

- godot-pack is stable and recently went through review-skill
  retirement. Additive development on top of that surface is a
  distraction from its stability.
- Editor driving is architecturally distinct from runtime driving.
  Different lifecycle, different Godot API surface, different failure
  modes.
- Fork lets this project experiment without risking godot-pack's
  shipped 4-skill surface. If editor driving doesn't land, retire
  `godot-pack-edit` cleanly without touching godot-pack.
- Mental model stays clean: "godot-pack drives the game,
  godot-pack-edit drives the editor."

Install path: `~/.claude/skills/godot-pack-edit/`, peer to
`~/.claude/skills/godot-pack/`.

---

## 2. Non-goals

Resist scope creep. These are explicitly OUT:

- **UI driving.** Clicking editor buttons, navigating File/Project
  menus, opening modal dialogs. Not in `EditorInterface`.
- **Third-party editor plugin panels.** Dialogic, Phantom Camera,
  etc. — their UIs are their own.
- **Custom inspector widgets.**
- **Live in-session editing alongside a human user.** Per the user's
  explicit constraint: Godot editor is **closed** during Claude work
  sessions. godot-pack-edit launches its own editor instance, drives
  it, quits.
- **Visual shader / AnimationTree state-machine graph editing.**
  Underlying resources are editable via `set_resource_property`, but
  the visual editors are not automatable.
- **Script editing in the built-in script editor.** `.gd` files are
  text; Claude edits them via the `Edit` tool.
- **Breakpoint setting / debugger interaction.**
- **Godot engine source modification.**
- **Rubric-driven review.** Capability skill, not a
  behavior-modification skill.

---

## 3. Architecture

### 3.1 Editor lifecycle model

Godot 4's binary can run in three modes:

1. `godot` alone → opens project manager (irrelevant here)
2. `godot --editor --path "<project>"` → opens the editor on a project
3. `godot --path <project>` → runs the project (play mode) —
   what `/godot-run` uses today

`godot-pack-edit` uses mode 2. The editor runs as a child process
with our EditorPlugin pre-registered in `project.godot`.

```
┌──────────────────────────┐   command.json   ┌──────────────────────┐
│ godot-pack-edit (bash)   │ ────────────────▶│ EditorPlugin         │
│ CLI wrapper              │ ◀────────────────│ (inside Godot editor)│
└──────────────────────────┘    result.json   └──────────────────────┘
           │                                              │
           │ pid file, seq counter, state json            │
           ▼                                              │
   ~/.godot-pack/projects/{slug}/godot-edit-channel/ ◀────┘
```

**Closed-editor constraint.** The user commits to keeping their own
Godot editor closed during Claude work sessions. Eliminates
concurrent-edit conflicts, disruption of live editor state, and
save-race conditions.

### Editor ready state machine

Editor readiness has four states. "Ready" in the handshake means
state 4. Previous design ambiguously emitted ready at state 1, which
would have caused mid-startup command failures:

| State | Marker | What works | Typical wall-clock (warm / cold) |
|---|---|---|---|
| 1. plugin_loaded | plugin `_enter_tree` fires | nothing yet | 0.5-2s / 5-10s |
| 2. project_loaded | `ProjectSettings` populated | filesystem reads | +0.1-0.5s / +2-5s |
| 3. scene_loaded | `EditorInterface.get_edited_scene_root()` returns non-null OR editor is fully idle with no main scene | scene ops | +0.5-2s / +10-90s (import storm) |
| 4. editor_idle | `EditorFileSystem.is_scanning()` == false AND state 3 reached | all commands | immediate after 3 / up to 120s on first project open |

Plugin writes a ready marker file at state 4, not earlier. Wrapper
polls for the marker with tiered timeout:

- **Warm-restart default:** 20s (same project opened recently)
- **Cold-start default:** 60s (first open, or cleaned `.godot/`
  import cache)
- **Override:** `--ready-timeout N` on the `launch` command. Allow
  up to 600s for huge projects.

Plugin also writes a `ready.state` file reflecting current state
(plugin_loaded / project_loaded / scene_loaded / editor_idle) for
diagnostic `status` output. See §6.11 for timeout behavior on
failure.

### 3.2 File channel protocol

Mirrors `godot_pack_channel.gd`'s pattern. Atomic writes, sequence
matching, result polling.

**Channel directory:** `~/.godot-pack/projects/{slug}/godot-edit-channel/`

Chosen because it sits inside the existing `~/.godot-pack/` home
(same family as godot-pack's runtime state) with a distinct
subdirectory (`godot-edit-channel/` vs `godot-run-channel/`).

**Files in channel:**

| File | Owner | Purpose |
|---|---|---|
| `ready` | plugin | written on reaching state 4; signals editor is up |
| `ready.state` | plugin | current lifecycle state for diagnostics |
| `heartbeat` | plugin | refreshed every 1s with pid + ts |
| `command.json` | wrapper | most recent command (transient) |
| `command.processing` | plugin | in-flight command |
| `result.json` | plugin | most recent result (overwritten each command) |
| `editor.log` | stdout/stderr | full editor subprocess log |
| `command.json.lock` | wrapper | `flock` target for wrapper-side single-instance |
| `unsupported.jsonl` | plugin | log of blocked commands (see §6.3) |
| `screenshots/` | plugin | PNG captures from Phase 5 (not MVP) |

**Poll rate:** 50ms, matching the runtime plugin
(`POLL_INTERVAL_SEC := 0.05`).

**Write pattern (atomic, with Windows NTFS quirk):**

Godot's `DirAccess.rename` fails on Windows NTFS if the target
exists. Pattern:

```
wrapper side:
  1. wrapper acquires flock on command.json.lock (single-instance)
  2. wrapper writes command.json.tmp
  3. wrapper deletes any stale command.json (from crashed prior session)
  4. wrapper rename command.json.tmp → command.json
  5. wrapper polls result.json, matches seq

plugin side:
  1. plugin polls; sees command.json exists
  2. plugin reads + deletes command.json (claim via delete, not rename,
     to avoid NTFS rename-onto-existing error)
  3. plugin writes command.processing.tmp with the claimed content
  4. plugin rename command.processing.tmp → command.processing
  5. plugin executes command
  6. plugin writes result.json.tmp
  7. plugin deletes any stale result.json (pre-delete)
  8. plugin rename result.json.tmp → result.json
  9. plugin deletes command.processing
```

Pattern follows `godot_pack_channel.gd:74-80`. Each write site
pre-deletes the target to avoid NTFS rename-onto-existing failure.

**Wrapper concurrency.** `flock` on `command.json.lock` blocks a
second wrapper process from sending commands while a first is in
flight. Prevents command-ordering races if Claude accidentally fires
two CLIs in parallel.

**Path normalization.** `FileAccess.open` on Windows Godot fails on
POSIX paths like `/c/Users/...`. Wrapper normalizes to Windows-native
`C:/Users/...` before writing channel files, same as
`godot-pack-run` does (`posix_to_windows()` in
`godot-pack/godot-run/bin/godot-pack-run`).

**Seq number matching.** Wrapper increments a monotonic counter per
command. Plugin echoes the seq in the result.

**Channel cleanup on launch.** Any stale `ready`, `heartbeat`,
`command.json`, `command.processing`, `result.json` from a prior
crashed session is cleaned at launch start. `editor.log` is rotated
to `editor.log.1` instead of deleted. Policy detail in §6.13.

### 3.3 Plugin structure

Target-project install path: `<project>/addons/godot_pack_editor/`.

```
addons/godot_pack_editor/
├── plugin.cfg              ← EditorPlugin manifest
├── plugin.gd               ← EditorPlugin class (entry point)
├── channel.gd              ← file-channel polling logic
├── state_machine.gd        ← editor lifecycle state tracking (§3.1)
├── variants.gd             ← Variant serialization helpers (§5.3)
├── suggester.gd            ← Levenshtein-based error suggestions (§6)
└── commands/
    ├── lifecycle.gd        ← launch / quit / ping / status / check_editor_ready
    ├── inspection.gd       ← get_tree / get_property / get_properties /
    │                         get_node_info / list_scenes / list_resources /
    │                         list_global_classes
    ├── scene_editing.gd    ← open_scene / save_scene / create_node / reparent /
    │                         rename_node / delete_node / set_property /
    │                         attach_script / detach_script / set_owner /
    │                         add_to_group / remove_from_group / invoke_method
    └── resource_editing.gd ← open_resource / list_properties /
                              create_resource / set_resource_property /
                              save_resource / reload_resource_from_disk
```

**plugin.cfg** registers the plugin with Godot's editor. Install
script (§8) idempotently enables it in `project.godot`'s
`[editor_plugins]` section so users don't need to click in Project
Settings.

**plugin.gd** (EditorPlugin class):

- `_enter_tree()` — **PRIMARY bootstrap (v2.3 empirical correction).**
  Resolve channel dir from env or default, mkdir, clean stale channel
  files, start heartbeat timer, instantiate state machine, begin channel
  polling. Fires on every editor startup when plugin is pre-enabled AND
  on user toggle-on (after `_enable_plugin`). This is the hook that
  reliably fires in both scenarios; v2.2's placement in `_enable_plugin`
  was partially misapplied advice — that hook fires ONLY on user
  toggle, not on cold startup with a pre-enabled plugin.
- `_exit_tree()` — primary teardown: stop timers, mark ready file
  stale, cleanup state. Fires on editor shutdown AND on user
  toggle-off.
- `_enable_plugin()` — secondary: fires only on user toggle-on via
  Project Settings UI. Diagnostic logging. `_enter_tree` fires right
  after and handles the actual bootstrap.
- `_disable_plugin()` — belt-and-suspenders teardown: also runs the
  teardown (idempotent). Covers the edge case where `_exit_tree` may
  not fire symmetrically on toggle-off (Godot issues #55391, #111379).
- Bootstrap and teardown are **idempotent** via a `_bootstrapped` flag
  so both hook pairs can call them safely.
- Defensive: every command wrapped in try-equivalent guards
  (no try/catch in GDScript; use preconditions + early returns
  with error results)

### 3.4 CLI wrapper

Bash script at `bin/godot-pack-edit`, modeled on `godot-pack-run`.

**Commands:**

```bash
godot-pack-edit launch [--project PATH] [--off-screen] [--resolution WxH]
                       [--ready-timeout N]
                            # spawn editor, wait for ready marker (state 4)
                            # default --ready-timeout: 60s (cold) / 20s (warm)
                            # --ready-timeout 600 escape hatch for huge projects
godot-pack-edit status      # slug, pid, project, channel, ready_state, heartbeat
godot-pack-edit quit        # graceful shutdown

# Phase 1 commands (§4.1)
godot-pack-edit ping
godot-pack-edit check-editor-ready
godot-pack-edit get-tree [--scene PATH]
godot-pack-edit get-node-info NODE_PATH
godot-pack-edit get-property NODE_PATH PROPERTY
godot-pack-edit get-properties NODE_PATH PROP1 [PROP2 ...]
godot-pack-edit list-scenes
godot-pack-edit list-resources
godot-pack-edit list-global-classes

# Phase 2 commands (§4.2)
godot-pack-edit open-scene PATH
godot-pack-edit save-scene
godot-pack-edit save-scene-as PATH
# ... (see §4.2)

# Phase 3 commands (§4.3)
# ... (see §4.3)
```

**Single-session semantics.** Commands other than `launch`/`quit`
target the currently-running session. If no session is active, the
command returns `EDITOR_NOT_READY`.

**Environment variables:**

| Variable | Default | Effect |
|---|---|---|
| `GODOT_PACK_GODOT_BIN` | required | Path to Godot executable (same var as godot-pack) |
| `GODOT_PACK_PROJECT` | CWD `project.godot` | Default project |
| `GODOT_PACK_EDIT_CHANNEL_DIR` | `~/.godot-pack/projects/{slug}/godot-edit-channel/` | Override channel dir |
| `GODOT_PACK_HOME` | `~/.godot-pack` | Override state dir root |
| `GODOT_PACK_SLUG` | resolved from git | Override slug |
| `GODOT_PACK_EDIT_READY_TIMEOUT` | 60 | Default ready timeout in seconds |

### 3.5 Interop with godot-pack

Both skills can be installed simultaneously. They don't share code
but share the `~/.godot-pack/` state dir namespace (separate
subdirs).

**Shared conventions (by copying, not coupling):**

- Slug resolution: vendored `godot-pack-slug` copy.
- Timeline log: same format.
- Godot binary env var: reuse `GODOT_PACK_GODOT_BIN`.
- POSIX-to-Windows path normalization: vendored.

**What's NOT shared:**

- Plugin code (runtime vs editor are separate)
- Channel dirs (separate subdirs)
- Pid/seq/state files (separate filenames)
- Skill registration (godot-pack-edit has its own `/godot-edit` skill)

---

## 4. Command taxonomy (Phase 1-3)

### 4.1 Phase 1 — Read-only inspection (MVP gate)

Proves the architecture: editor boots, plugin loads, channel works,
state is readable. If Phase 1 doesn't work cleanly, STOP.

| Command | Args | Returns |
|---|---|---|
| `launch` | `--project`, `--off-screen`, `--resolution`, `--ready-timeout` | `{channel_dir, godot_version, pid, ts, ready_state}` |
| `quit` | none | `{ok, pid}` |
| `ping` | none | `{pong: true, ts}` |
| `status` | none | `{slug, pid, project, channel_dir, heartbeat_age_s, running, ready_state}` |
| `check_editor_ready` | none | `{project_open, scene_open, scanning, plugin_enabled, ready_state}` |
| `get_tree` | optional `--scene PATH` | JSON scene tree (see §5.2) |
| `get_node_info` | `node_path` | `{path, class, script, groups, owner_path, property_names, method_names}` |
| `get_property` | `node_path`, `property_name` | `{path, property, type, value}` |
| `get_properties` | `node_path`, `property_names[]` | `{path, properties: {name: {type, value}}}` — batch fetch |
| `list_scenes` | none | `{scenes: [abs_paths]}` |
| `list_resources` | none | `{resources: [abs_paths]}` |
| `list_global_classes` | none | `{classes: [{class, base, language, path, icon}]}` — from `ProjectSettings.get_global_class_list()` (field name is `class` in 4.6, NOT `name`; confirmed via ProjectSettings.xml) |

**Why `list_global_classes` is in Phase 1.** Phase 2's `create_node`
and Phase 3's `create_resource` need to distinguish engine classes
(created via `ClassDB.instantiate`) from user script classes
(created via `load(path).new()`). Claude needs the script-class map
before it can correctly instantiate custom classes. See §4.2 for the
instantiation logic.

**Why `get_node_info` + `get_properties` in Phase 1.** Originally
§6.7 deferred batch reads. But "read one node's property set at
once" is risk-free and avoids O(N) round-trips when Claude plans a
Phase 2 edit. Added to Phase 1 before Phase 2 depends on it.

**Phase 1 completion criteria:**

- Cold-start launch against an 8-scene fixture: ready within 60s
- Warm-start launch (project opened just before): ready within 20s
- `get_tree` of a known scene returns JSON matching expected
  structure (stored snapshot in `test/expected/simple_hierarchy_tree.json`)
- `get_property` returns expected values for 6 types: int, float,
  Vector3, String, NodePath, Resource
- `get_properties` batch returns a dict with all requested props in
  one round-trip
- `get_node_info` returns owner_path (critical for Phase 2
  set_owner verification)
- `list_scenes` returns exactly 8 scenes
- `list_resources` returns expected .tres files
- `list_global_classes` returns the WeaponData + test_target classes
  from fixture
- Stale-channel-files cleanup on launch verified (seed stale files
  manually, launch, confirm they're gone or rotated)
- Quit exits cleanly, process PID terminates, channel cleaned up

### 4.2 Phase 2 — Scene editing (value-proof phase)

Where the actual product value lives.

| Command | Args | Returns |
|---|---|---|
| `open_scene` | `path` | `{opened, scene_path}` |
| `close_scene` | (closes current tab) | `{closed}` |
| `save_scene` | none | `{saved, path, bytes_written, was_dirty}` — no-op if session-dirty flag is false (§6.2) |
| `save_scene_as` | `path` | `{saved, path, verified}` — plugin verifies via `FileAccess.file_exists` + `scene_file_path` match (save_scene_as is void in 4.6) |
| `create_node` | `parent_path`, `class_name`, `name` | `{created_path, owner_path}` — mandatory `set_owner(scene_root)` |
| `delete_node` | `path` | `{deleted_path}` |
| `reparent` | `path`, `new_parent_path`, optional `index` | `{old_path, new_path, owner_reassigned}` — reassigns owner after cross-scene reparent |
| `rename_node` | `path`, `new_name` | `{old_path, new_path}` — rejects names with `. : @ / " %` |
| `set_property` | `node_path`, `property`, `value` (JSON) | `{path, property, old_value, new_value}` |
| `set_owner` | `node_path`, `owner_node_path` | `{path, old_owner, new_owner}` — recovery for set_owner mishaps |
| `attach_script` | `node_path`, `script_path` | `{attached, script_path, owner_preserved}` |
| `detach_script` | `node_path` | `{detached, former_script_path}` |
| `add_to_group` | `node_path`, `group_name` | `{path, groups}` |
| `remove_from_group` | `node_path`, `group_name` | `{path, groups}` |
| `invoke_method` | `target_path`, `method`, `args[]` — ALLOWLISTED methods only | `{target, method, result}` |

**`create_node` details.** ALWAYS sets owner:

```gdscript
func create_node(parent_path: String, class_name: String, name: String):
    var parent = get_node_at(parent_path)
    var new_node = _instantiate_class(class_name)   # see below
    new_node.name = name
    parent.add_child(new_node)
    # MANDATORY: without owner, node does not serialize to .tscn
    new_node.owner = EditorInterface.get_edited_scene_root()
    return {"created_path": new_node.get_path(), "owner_path": new_node.owner.get_path()}
```

Failure to set owner → the node appears in the live tree but does
NOT save to disk. Silent data loss. This was the #1 bug in v1 of
this design.

**Class instantiation logic** (used by `create_node` AND `create_resource`):

```gdscript
func _instantiate_class(class_name: String):
    # Path 1: engine classes via ClassDB
    if ClassDB.class_exists(class_name) and ClassDB.can_instantiate(class_name):
        return ClassDB.instantiate(class_name)

    # Path 2: user script classes via global class list
    for cls in ProjectSettings.get_global_class_list():
        if cls["class"] == class_name:
            var script = load(cls["path"])
            if script:
                return script.new()
            return null  # SCRIPT_LOAD_FAILED

    return null  # CLASS_NOT_FOUND
```

Engine path uses `ClassDB`. Script-class path uses
`ProjectSettings.get_global_class_list()` + `load(path).new()`. v1
of this doc incorrectly conflated these via `ClassDB.instantiate` —
that returns null for user script classes.

**`save_scene_as` verification.** `EditorInterface.save_scene_as()`
returns void in Godot 4.6 (confirmed EditorInterface.xml:469-476),
so the plugin can't detect save failure from a return code. Plugin
verifies success after the call:

```gdscript
EditorInterface.save_scene_as(path, false)
var ok = FileAccess.file_exists(path) and \
         EditorInterface.get_edited_scene_root().scene_file_path == path
```

If verification fails, plugin returns `SAVE_FAILED` with the path
and diagnostic.

**`reparent` owner handling.** `Node.reparent()` in 4.6 preserves
owner only if the new location is still in the owner's subtree
(Node.xml:851-853). Cross-scene reparent nulls owner → node won't
save. Plugin logic:

```gdscript
node.reparent(new_parent)
if node.owner == null or not _is_in_scene(node.owner, edited_scene_root):
    node.owner = edited_scene_root
return {"old_path": ..., "new_path": ..., "owner_reassigned": true}
```

**`attach_script` owner.** `Object.set_script()` doesn't touch
`Node.owner`, but if owner was lost via a prior op, script won't
persist. Plugin re-verifies owner after attach.

**`invoke_method` allowlist (Phase 2).** Narrow set to unblock
workflow #1 (SceneReplicationConfig for MultiplayerSynchronizer):

| Class | Method | Args |
|---|---|---|
| `SceneReplicationConfig` | `add_property` | NodePath |
| `SceneReplicationConfig` | `remove_property` | NodePath |
| `SceneReplicationConfig` | `property_set_replication_mode` | NodePath, int |
| `SceneReplicationConfig` | `property_set_spawn` | NodePath, bool |

**v2.2 correction (post-web-Q/A):** Removed `property_set_sync` and
`property_set_watch` — both tagged DEPRECATED in 4.6's
SceneReplicationConfig.xml. Replacements are
`property_set_replication_mode` (enum: 0=off, 1=always, 2=on_change —
covers old sync/watch semantics) and `property_set_spawn` for
spawn-time replication. Phase 4 expands the allowlist.
Non-allowlisted method call → `OPERATION_BLOCKED` error, logged to
`unsupported.jsonl`.

**Auto-save behavior.** Per §6.2, every mutating command
automatically saves the current scene to disk before returning.
`save_scene` is a no-op unless the session has unsaved changes (edge
case: external disk modifications the plugin didn't drive). Cost:
~50-500ms per command depending on scene size. Acceptable for MVP.

**`class_name` handling.** See instantiation logic above. Phase 2
supports:

- Built-in Godot classes (Node3D, CharacterBody3D, MeshInstance3D,
  etc.)
- User script classes registered via `class_name Foo` in GDScript,
  discovered via `ProjectSettings.get_global_class_list()`.

Unknown class_name → `CLASS_NOT_FOUND` with Levenshtein-suggested
alternatives (§6.10).

**Phase 2 completion criteria:**

- Open blank scene, create 3-node hierarchy, set position on root,
  save. Reopen, verify structure + position persisted. Critically:
  `get_node_info` after create returns a non-null `owner_path` — this
  prevents the silent-non-save bug
- Reparent a node, save, reopen, verify new parent + children
  preserved. Verify owner reassignment when cross-scene reparent
  happens
- Attach a script with `@export` vars, set one via set_property,
  save, reopen, verify exported value
- Delete a node, save, reopen, verify absence
- `add_to_group` + verify via `get_node_info`
- `invoke_method SceneReplicationConfig add_property` from a scaffold
  test (workflow #1 path)
- **Canonicalization diff measurement:** open each fixture .tscn,
  save immediately without edits. Filtered diff (stripping UID
  stamps + float-format noise via `test/canonicalize-diff.sh`) must
  be < 20 lines. Structural-only, no content changes. Hard gate.
- `save_scene_as` to new path, reopen, verify saved at new path (not
  the original)
- Phase 2 sad-path suite (§8.2): 10 error cases all return the
  expected error type

**Canonicalization expectation — recalibrated.** Godot 4.6
canonicalizes every save (sub-resource re-ordering, UID stamps,
float formatting). Zero-diff is NOT the default. We expect
structural-only diff. <20 line hard cap; <5 line goal. If cap is
exceeded, upstream (Godot itself) is the problem, not plugin
design — the skill becomes trust-compromised for commit-worthy
branches.

### 4.3 Phase 3 — Resource editing

| Command | Args | Returns |
|---|---|---|
| `open_resource` | `path` | `{opened, class_name, property_list, stale_cache_detected}` — uses `CACHE_MODE_REPLACE` |
| `list_properties` | `resource_path` | `{properties: [{name, type, value}]}` |
| `set_resource_property` | `resource_path`, `property`, `value` | `{resource_path, property, old_value, new_value}` |
| `save_resource` | `resource_path` | `{saved, path, bytes_written}` |
| `create_resource` | `class_name`, optional `save_path` | `{created, path}` — uses same `_instantiate_class` path as `create_node` |
| `reload_resource_from_disk` | `resource_path` | `{reloaded}` — explicit cache-bypass for external-edit scenarios |

**Cache mode.** Per advisor Q2: `open_resource` always loads with
`ResourceLoader.CACHE_MODE_REPLACE` (ResourceLoader.xml:174-175).
This refreshes the in-memory instance's data from disk while
preserving identity (existing scene refs don't break). Plugin
additionally reports `stale_cache_detected` when
`ResourceLoader.has_cached(path)` was true at load time — diagnostic
signal that external edits happened.

**`create_resource` class handling.** Uses same `_instantiate_class`
dispatch as `create_node` (§4.2). For user script classes like
`WeaponData`, goes through `ProjectSettings.get_global_class_list()`.

**Phase 3 completion criteria:**

- Open a .tres, set a property, save. Grep file, verify change.
- Set a resource property, save, open a scene that references it,
  verify new value (exercises CACHE_MODE_REPLACE)
- Batch-edit 5 .tres files in a single session (one launch, N
  commands), verify all 5 changed
- Create new .tres of user script class (`WeaponData`), save,
  reopen in new session, verify class identity via plugin reopen
  (not grep — 4.6 .tres references scripts via UID, not class_name
  text)
- `reload_resource_from_disk` after simulated external edit — verify
  in-memory view reflects disk
- .tres diff after edit: structural minimal, just the property line
  changed

### 4.4 Phase 4-6 (OUT OF SCOPE; noted for context)

**Phase 4 — Connections + batch atomicity.** `connect_signal`,
`disconnect_signal`, `batch <file>` with all-or-nothing rollback.
Expand `invoke_method` allowlist.

**Phase 5 — Scene preview + editor screenshot.** `preview_scene`
via `EditorInterface.make_scene_preview_texture`; optional
`screenshot_editor` via OS-level window capture.

**Phase 6 — Advanced.** `editor_settings`, `run_scene`, `reimport`.

---

## 5. Data formats

### 5.1 Command envelope

Every command wrapper → plugin:

```json
{
  "seq": 42,
  "cmd": "create_node",
  "args": {
    "parent_path": "/root/Main",
    "class_name": "Node3D",
    "name": "Enemy_01"
  },
  "ts": "2026-04-17T12:34:56Z"
}
```

Every result plugin → wrapper:

```json
{
  "seq": 42,
  "cmd": "create_node",
  "ok": true,
  "result": {
    "created_path": "/root/Main/Enemy_01",
    "owner_path": "/root/Main"
  },
  "duration_ms": 12,
  "ts": "2026-04-17T12:34:56.123Z"
}
```

On failure:

```json
{
  "seq": 42,
  "cmd": "create_node",
  "ok": false,
  "error": {
    "type": "CLASS_NOT_FOUND",
    "message": "class_name 'Nod3D' not found. Did you mean 'Node3D'?",
    "detail": {"requested": "Nod3D", "suggestions": ["Node3D", "Node2D"]}
  },
  "duration_ms": 3,
  "ts": "..."
}
```

**Read-side result shape (v2.4 clarification):**

`get_property` returns `{path, property, type, value}` where:
- `type` is a convenience string tag at the top level (e.g., `"int"`,
  `"Vector3"`, `"Resource"`, `"null"`, `"UNSUPPORTED"`).
- `value` is the §5.3-formatted data: JSON-native for primitives
  (int/float/bool/String), or a tagged object (`{"__type": "...", ...}`)
  for non-primitive Variants. The outer `type` is redundant with
  `value.__type` for tagged objects — the redundancy is deliberate
  so callers can dispatch on `type` without parsing `value`.

`get_properties` batch returns `{path, properties: {name: {type, value}}}`
using the same per-entry shape.

`set_property` (Phase 2) takes `{node_path, property, value}` — no
outer `type` required; plugin infers from the declared property type.
Round-trip: `result.value` from `get_property` can be passed directly
as `args.value` to `set_property`.

**Reserved args + JSON nuances (v2.4):**

- `_timeout_ms` (optional int in args): caller-supplied tighter
  deadline for this command. Clamped to hard ceiling of 10000ms.
  Handlers that iterate large datasets check `args["_deadline_ms"]`
  (channel-injected absolute timestamp) and abort with `TIMEOUT` on
  expiry.
- Numbers in result.json are **floats** (GDScript 4.6
  `JSON.parse` coerces all JSON numbers to float). `{"seq":42}`
  round-trips as `"seq":42.0`. Consumers parsing result envelopes
  MUST use `int(float(x))` or equivalent; raw string equality on
  `"seq"` values will not match across wrapper/plugin. The current
  wrapper's `send_command` handles this transparently.
- Any other underscore-prefixed keys in args are reserved for
  future channel-level uses (e.g., `_trace_id`); handlers should
  ignore them.

**Error types** (Phase 1-3 MVP):

Phase 1:
- `EDITOR_NOT_READY` — command sent before state 4 reached
- `EDITOR_SCANNING` — EditorFileSystem.is_scanning() == true
- `SCENE_NOT_OPEN` — operation needs scene but none loaded
- `PROJECT_NOT_OPEN` — no project loaded
- `PLUGIN_NOT_ENABLED` — plugin not in project.godot [editor_plugins]
- `TIMEOUT` — command exceeded plugin-side timeout
- `INTERNAL` — unexpected plugin error with stack trace

Phase 2:
- `CLASS_NOT_FOUND` — class_name unknown (with `suggestions`)
- `NODE_NOT_FOUND` — node_path doesn't resolve
- `PROPERTY_NOT_FOUND` — property doesn't exist on target (with
  `suggestions`)
- `INVALID_VALUE` — Variant deserialization failed
- `INVALID_PARENT` — CollisionShape2D under Node3D, cross-scene
  reparent, etc.
- `INVALID_NODE_NAME` — Godot reserves chars `. : @ / " %`
  (Node.xml:1053); auto-mangling is disabled, error instead
- `OWNER_UNREACHABLE` — post-reparent owner fix failed
- `SCRIPT_LOAD_FAILED` — `load(script_path)` returned null
- `SCRIPT_COMPILE_ERROR` — GDScript syntax error
- `SAVE_FAILED` — save returned error or post-save verification
  failed
- `OPERATION_BLOCKED` — non-allowlisted method in invoke_method
- `UNSUPPORTED_TYPE` — Variant type not in MVP serialization list

Phase 3:
- `RESOURCE_NOT_FOUND` — path doesn't exist or isn't a Resource
- `RESOURCE_CACHE_STALE` — informational, not an error (returned as
  `stale_cache_detected: true` in success result)

### 5.2 Scene tree JSON schema

Returned by `get_tree`:

```json
{
  "scene_file": "res://scenes/game.tscn",
  "is_dirty": false,
  "ready_state": "editor_idle",
  "root": {
    "path": "/root/Main",
    "name": "Main",
    "class": "Node3D",
    "script": null,
    "groups": [],
    "owner_path": null,
    "children": [
      {
        "path": "/root/Main/Player",
        "name": "Player",
        "class": "CharacterBody3D",
        "script": "res://scripts/player.gd",
        "groups": ["players"],
        "owner_path": "/root/Main",
        "children": []
      }
    ]
  }
}
```

**Changes from v1:** `owner_path` now included on every node (null
for root). Critical for Phase 2 set_owner verification. `ready_state`
surfaced on the response for diagnostic purposes. Still no inline
properties — fetched via `get_property` / `get_properties`.

### 5.3 Variant serialization

MVP-supported types (v2, expanded from 13 to 23):

**Primitives (JSON-native):**

- `int`, `float` → JSON number
- `bool` → JSON bool
- `String` → JSON string
- `null` → JSON null (explicit unset on Resource properties; missing
  key in partial update = no change)

**Tagged objects (non-primitive Variants):**

```json
{"__type": "Vector2", "x": 1.0, "y": 2.0}
{"__type": "Vector2i", "x": 1, "y": 2}
{"__type": "Vector3", "x": 1.0, "y": 2.0, "z": 3.0}
{"__type": "Vector3i", "x": 1, "y": 2, "z": 3}
{"__type": "Vector4", "x": 1.0, "y": 2.0, "z": 3.0, "w": 4.0}
{"__type": "Color", "r": 1.0, "g": 0.0, "b": 0.5, "a": 1.0}
{"__type": "Rect2", "pos": {...}, "size": {...}}
{"__type": "AABB", "position": {...}, "size": {...}}
{"__type": "Transform2D", "origin": {...}, "x": {...}, "y": {...}}
{"__type": "Transform3D", "origin": {...}, "basis": {...}}
{"__type": "Basis", "x": {...}, "y": {...}, "z": {...}}
{"__type": "Quaternion", "x": 0, "y": 0, "z": 0, "w": 1}
{"__type": "NodePath", "path": "res://foo"}
{"__type": "StringName", "value": "foo"}
{"__type": "Resource", "resource_path": "res://data/weapon_ak.tres"}
{"__type": "Dictionary", "entries": [{"key": <any>, "value": <any>}]}
{"__type": "Array", "element_type": "Resource", "values": [...]}
{"__type": "PackedStringArray", "values": ["a", "b"]}
{"__type": "PackedInt32Array", "values": [1, 2, 3]}
{"__type": "PackedFloat32Array", "values": [1.0, 2.0]}
{"__type": "PackedVector2Array", "values": [{...}, {...}]}
{"__type": "PackedVector3Array", "values": [{...}, {...}]}
{"__type": "PackedColorArray", "values": [{...}, {...}]}
{"__type": "Callable", "object_path": "/root/...", "method": "name"}
```

**Shorthand array form** (wrapper-side convenience, normalized to
tagged form before sending):

- `[1, 2]` for Vector2/Vector2i (inferred from target property type)
- `[1, 2, 3]` for Vector3/Vector3i
- `[r, g, b]` or `[r, g, b, a]` for Color
- `"#ff0088"` or `"#ff0088ff"` for Color hex

CLI additionally accepts short-form: `vector3:0,1,0`, `color:#ff0088`,
`resource:res://foo.tres`, `nodepath:Body/Shape`.

**Null semantics:**

- JSON `null` in `set_property value` field on a Resource property
  = explicit unset (clear the slot).
- Missing `value` key in a command = reject as `INVALID_VALUE` (no
  "no-op set").
- For Resource property currently null, `get_property` returns
  `{"type": "Resource", "value": null}`.

**Deferred to Phase 4+:**

- Vector4i, Rect2i, Plane, Projection, Signal
- PackedByteArray, PackedInt64Array, PackedFloat64Array,
  PackedVector4Array

**Refused with `UNSUPPORTED_TYPE`:**

- RID (runtime-only handle; never persisted)
- Object references other than Resource (not meaningfully
  serializable)

**Deserialization on set_property:** plugin looks up the target
property's declared type via `node.get_property_list()`, deserializes
JSON accordingly. Shorthand arrays resolve against the target type.
Type mismatch → `INVALID_VALUE`.

**Error suggestion fields.** `CLASS_NOT_FOUND` and `PROPERTY_NOT_FOUND`
carry `suggestions: [...]` via Levenshtein distance ≤ 3, top 5
results. Other error types omit suggestions (§6.14).

---

## 6. Design decisions

### 6.1 Closed-editor constraint

**Decision:** The editor is a driven subprocess. User keeps their
own editor closed during Claude work sessions.

**Additional sub-decision:** User also disables editor plugins that
hook `resource_saved` or `scene_saved` during godot-pack-edit
sessions. Known examples: Dialogic (save hooks), GUT (rebuild on
save), custom import plugins. Third-party plugin hooks on our saves
could corrupt state or error unpredictably — the plugin doesn't
block them, but users are advised to disable.

**Why:** Eliminates concurrent-edit conflicts + editor-state
disruption + save races. Closed-editor is a hard prereq.

**Cost:** User cognitive load ("remember to close editor + disable
plugins"). Documented prominently in README.

### 6.2 Auto-save after every mutating command

**Decision (revised from v1):** The plugin auto-saves the current
scene to disk after every mutating command completes successfully.
`save_scene` becomes a no-op when the session-dirty flag is false.
`save_scene_as` always saves to the new path regardless of dirty.

**Why:** v1's "explicit save" was wrong for a forgetful LLM. A 5-
command scaffold + omitted `save_scene` = lost work. Observed in
godot-pack-edit's prior v1.2 rubric validation: Claude missed
follow-through steps frequently. Auto-save removes the footgun.

**Session-dirty flag:** plugin tracks whether any mutating command
ran in this session. If false, `save_scene` is a no-op (returns
`{saved: false, was_dirty: false}`). If true, saves. This prevents
unnecessary canonicalization of untouched scenes.

**Cost:**

- Per-command latency adds ~50-500ms for the save. 10-command
  session = 5s overhead. Acceptable for MVP; revisit in Phase 4.
- Every mutation causes canonicalization. If a user expects to undo
  via git, they'll see per-command save diffs rather than one
  session-end diff. Acceptable tradeoff for correctness.

**Atomicity:** single-command atomicity preserved — if a command
fails, scene is not saved (pre-command state on disk). Phase 4
batch-commands can do cross-command atomicity via an explicit
transaction wrapper.

### 6.3 Whitelist-only command API with escape-hatch logging

**Decision (revised):** Plugin exposes only the commands in §4. No
generic `eval`, no raw file I/O. When a workflow is blocked by the
whitelist, the plugin logs to `unsupported.jsonl` in the channel
dir with command + context, so the user can triage monthly and
expand the whitelist intentionally.

**Why:** Maintains bounded-damage-surface safety while surfacing
real user needs that justify whitelist expansion.

**Cost:** None — log line is a few bytes per blocked call.

### 6.4 Editor binary reuse

Reuse `GODOT_PACK_GODOT_BIN`. Same binary runs editor mode and
runtime mode. (Unchanged from v1.)

### 6.5 State dir reuse (`~/.godot-pack/`)

godot-pack-edit writes to `~/.godot-pack/projects/{slug}/godot-edit-channel/`.
Shares parent dir with godot-pack. (Unchanged from v1; noted cost:
`rm -rf ~/.godot-pack/` during active session leaves editor alive
but PID file gone → next launch dual-spawns. Wrapper checks
existing-process-by-PID as secondary lock.)

### 6.6 Heartbeat for liveness

Plugin refreshes `heartbeat` every 1s with pid + ts + ready_state.
Stale heartbeat (>5s) = plugin frozen or crashed. (Unchanged.)

### 6.7 Scene tree without inline properties

`get_tree` returns structure only. Properties fetched via
`get_property` / `get_properties` (batch, Phase 1). Batch primitive
addresses the N×M round-trip concern v1 raised.

### 6.8 Enum property handling

**Decision:** `set_property` accepts both int and string name for
enum properties. Validated via `PROPERTY_HINT_ENUM` from
`get_property_list()` and `ClassDB.class_get_enum_constants()` for
custom enums. `get_property` always returns int (stable round-trip).

**Why:** `process_mode INHERIT` is more readable than
`process_mode 0`; both are useful. Strings get validated before
conversion. int→int always valid. Round-trip via get/set of int
values is lossless.

**Cost:** Plugin must distinguish int-backed enum properties from
String/StringName properties that happen to use `PROPERTY_HINT_ENUM`
(Godot uses the hint for both). Resolver checks declared type.

### 6.9 Resource cache mode

**Decision:** `open_resource` always uses
`ResourceLoader.CACHE_MODE_REPLACE`. Reports `stale_cache_detected`
when `ResourceLoader.has_cached(path)` was true at load time.

**Why:** External edits (git rebase, stash pop, parallel session)
can leave the in-memory cache stale. `CACHE_MODE_REPLACE` refreshes
without breaking existing refs (in the common case). `stale_cache_detected`
is informational — not an error, but surfaces to the user when the
plugin noticed its in-memory view was lagging.

**Caveat (v2.2, post-web-Q/A):** Identity preservation is
**type-conditional**. ResourceLoader.xml 4.6: CACHE_MODE_REPLACE
"… as long as the loaded and cached types match, have their data
refreshed from storage into the already existing instances.
Otherwise, they are recreated as completely new objects." If an
external edit swaps the script class on a .tres (realistic during
refactor), the returned Resource is fresh — existing scene refs to
the old instance break. Plugin surfaces a `class_changed: true`
flag in the open_resource result when type-change detected, so
callers can reconcile explicitly. Also: issue #92778 reports that
CACHE_MODE_REPLACE sometimes returns the cached instance without
refreshing; P3-10 must stress-test rapid external edits.

**Cost:** One extra disk read per `open_resource` (trivial). Does
NOT cover "scene has stale sub-resource view" — that needs
`EditorFileSystem.scan()`, too expensive per-command.

### 6.10 .gitignore policy

**Decision:** Plugin does NOT check `.gitignore` before writing
files.

**Why:** `.gitignore` is a VCS signal, not write-protection.
Legitimate gitignored files (generated output, dev overrides) should
be writable. Policy belongs to Claude Code's permission system
(`settings.local.json` deny rules), not this plugin.

**Cost:** Plugin doesn't protect from accidental writes to
gitignored paths — `git status` / `git restore` do.

### 6.11 Launch timeout behavior

**Decision:** On ready-state timeout, SIGTERM the editor process,
wait 5s, SIGKILL if still alive, clean pid file. Return error with
`editor.log` path for debug. `--ready-timeout N` flag escapes the
default (60s cold / 20s warm).

**Why:** Zombie editor holds `.godot/editor_cache/` lock and
blocks next launch. Matches `godot-pack-run`'s kill-on-timeout
behavior. Explicit error > silent hang.

**Cost:** Can't attach debugger to hung editor. Workaround:
`--ready-timeout 600`.

### 6.12 Plugin development cold-restart policy

**Decision:** During plugin development, always cold-restart the
editor between plugin code changes. Do NOT rely on Godot's
hot-reload.

**Why:** Godot 4.x editor-plugin hot-reload is flaky: `_exit_tree`
doesn't always fire, autoload state leaks, signals orphan. Cold
restart is 3-8s; flaky hot-reload debug is 30+ min.

**Related (v2.2):** Plugin bootstrap uses `_enable_plugin` (not
`_enter_tree`) per §3.3, which mitigates symmetric-teardown gaps
even when `_exit_tree` misfires. Cold-restart remains the discipline;
`_enable_plugin` is the defensive fallback if a user toggles the
plugin via Project Settings.

**Cost:** Slower dev iteration. Documented in `docs/phase-notes/`
and README. No enforcement inside the plugin itself.

### 6.13 Channel cleanup on launch

**Decision (v2.4 updated):** `launch` cleans stale channel files
before writing `ready`. Ownership of each file is split between
wrapper and plugin to avoid the race discovered during Phase 1 build
(see changelog v2.4, drift #1).

**Wrapper owns** (pre-launch, before spawning Godot):
- `editor.log` — wrapper redirects Godot's stdout/stderr here via
  shell `>`; rotates previous session's log to `editor.log.1` before
  starting a new session. Plugin MUST NOT touch editor.log.
- `pid` — wrapper writes its own background PID, clears on quit.

**Plugin owns** (on bootstrap, after `_enter_tree` fires):
- `ready`, `ready.state` — from prior session (stale detection)
- `heartbeat` — prior (stale detection)
- `command.json`, `command.processing` — prior (stale mid-flight)
- `result.json` — prior (stale result)

**Why split?** The wrapper's `> "$editor.log"` shell redirection
holds an open file handle on Windows NTFS while the plugin's
`DirAccess.rename` tries to move it. That race failed silently
during Phase 1 build — plugin thought rotation succeeded, wrapper's
fresh log ended up in the rotated name, diagnostic info was lost.
Clean ownership split avoids the contention entirely.

**Cost:** Two separate code paths for cleanup (one in each binary).
Documented here and in wrapper's `cmd_launch` + plugin's
`_cleanup_stale_channel_files`.

### 6.14 Error suggestions algorithm

**Decision:** Suggestions computed via Levenshtein distance ≤ 3,
top 5 results. Only for `CLASS_NOT_FOUND` and `PROPERTY_NOT_FOUND`.

**Why:** Alphabetical neighbors are noise (typo `Nod3D` gets
`NinePatchRect`, `Node`, `Node2D`, `Node3D`, `NodePath` — 4 red
herrings). Levenshtein ranks `Node3D` at top. Context cost: 10
alphabetical ≈ 100 tokens; top-5 Levenshtein ≤ 3 ≈ 30 tokens.

**Sources:**
- `CLASS_NOT_FOUND`: `ClassDB.get_class_list()` +
  `ProjectSettings.get_global_class_list()`
- `PROPERTY_NOT_FOUND`: target's `get_property_list()`

Other errors (`NODE_NOT_FOUND`, `RESOURCE_NOT_FOUND`, `INVALID_*`,
etc.): no suggestions. Path-based errors rarely benefit from
distance-match; structural errors aren't typo-style.

---

## 7. Risks + mitigations (v2)

| # | Risk | Severity | Mitigation |
|---|---|---|---|
| 1 | ~~Concurrent editing conflicts~~ | **ELIMINATED** | Closed-editor constraint |
| 2 | `.tscn` canonicalization → noisy git diffs | **HIGH** (upgraded from MEDIUM) | Phase 2 measurement hard gate: <20 line filtered diff. If cap exceeded, consider scope reduction or retire. |
| 3 | ~~Disrupting user editor state~~ | **ELIMINATED** | No user session |
| 4 | Editor API drift across Godot 4.x minor versions | MEDIUM | Pin to 4.6.x; plugin checks `Engine.get_version_info()` AND uses `ClassDB.class_has_method()` probe for each method before calling |
| 5 | Command API scope creep | MEDIUM | Whitelist-only; `unsupported.jsonl` log for triage |
| 6 | GodotSteam editor compatibility | LOW | Smoke-test Phase 1 test #0 on horde-shooter with GodotSteam enabled |
| 7 | Plugin crash blocks editor startup | LOW | Defensive `_enter_tree`; `PLUGIN_NOT_ENABLED` error path for partial failures |
| 8 | Editor launch cost (3-8s warm, up to 120s cold) | LOW-MEDIUM | `--ready-timeout` flag; warm-cache reuse; document expected cold-start cost |
| 9 | Channel-dir collision with runtime plugin | LOW | Distinct default path |
| 10 | Per-project install friction | LOW | `install-plugin.sh` idempotently writes `[editor_plugins]` enable line |
| 11 | Variant serialization round-trip errors | MEDIUM | Type-tagged JSON; round-trip test in Phase 2 for each supported Variant type; `UNSUPPORTED_TYPE` error for unsupported |
| 12 | Unsaved changes lost on crash | **LOW** (reduced from MEDIUM) | Auto-save after every mutate (§6.2) |
| 13 | **NEW: Stale `ResourceLoader` cache after external edits** | MEDIUM | `CACHE_MODE_REPLACE` in `open_resource`; `reload_resource_from_disk` command for explicit refresh |
| 14 | **NEW: Filesystem scan race post-save** | HIGH | Plugin calls `EditorInterface.get_resource_filesystem().update_file(path)` immediately after save, then polls `is_scanning()` capped at 2s. Does NOT wait for `filesystem_changed` signal — per proposal #2131, that signal only fires for external filesystem changes, not editor-initiated saves, so a 15s wait would timeout on every auto-save. |
| 15 | **NEW: Long-running commands freeze editor main thread** | MEDIUM | Plugin-side per-command timeout (default 10s) → `TIMEOUT` error; `await get_tree().process_frame` between iterations in `get_tree` |
| 16 | **NEW: Two concurrent wrapper invocations race** | MEDIUM | Wrapper-side `flock` on `command.json.lock` |
| 17 | **NEW: Windows NTFS rename-onto-existing** | LOW-MEDIUM | Per issue #114267, `DirAccess.rename` fails on Windows when overwriting a **directory**; file overwrite works (`dir_access_windows.cpp` only pre-checks `file_exists`). Channel uses only files, so the real-world bite is small. Pre-delete pattern is belt-and-suspenders insurance against future directory-rename use cases, not fixing an active file-level bug. |
| 18 | **NEW: EditorInterface precondition violations** | MEDIUM | Each command declares required state; plugin returns `SCENE_NOT_OPEN` / `PROJECT_NOT_OPEN` / `EDITOR_SCANNING` when preconditions unmet |

---

## 8. Test strategy

### 8.1 Test fixture project

Minimal standalone Godot project for plugin development. Location:
`godot-pack-edit/test-fixture/`.

**Scenes (8, up from 5):**

- `empty.tscn` — Node3D root only
- `simple_hierarchy.tscn` — Node3D → CharacterBody3D → CollisionShape3D + MeshInstance3D
- `with_script.tscn` — Node with attached script + @export vars
- `with_signals.tscn` — Node with emitted signal, another connected
- `with_subscene.tscn` — Uses `simple_hierarchy.tscn` as PackedScene
- **NEW `with_replication.tscn`** — Node3D + MultiplayerSynchronizer
  + SceneReplicationConfig with 2 synced properties (tests
  `invoke_method` path)
- **NEW `with_typed_array_export.tscn`** — script has `@export var
  weapons: Array[WeaponData]` (tests typed Array serialization)
- **NEW `with_groups.tscn`** — 3 nodes in different groups (tests
  add_to_group / remove_from_group)

**Resources (5, up from 3-4):**

- `weapon_ak.tres`, `weapon_shotgun.tres` — `WeaponData`-class
- `enemy_grunt.tres` — different class
- `pickup_health.tres` — references another resource
- **NEW `with_resource_nest.tres`** — 3-level nested resource refs
  (pickup → weapon → enemy)

**Scripts:**

- `weapon_data.gd` — `class_name WeaponData extends Resource` with
  int/float/String/Vector3/Resource `@export` vars
- `enemy_data.gd` — `class_name EnemyData extends Resource`
- `test_target.gd` — @export vars of every MVP-supported Variant type

**Total:** ~15 files, <800 lines GDScript, minimal assets.

**Version control:** committed to repo. Tests run against
`cp -r`'d copies in tmpdir; committed fixture stays pristine.

### 8.2 Per-phase test criteria

**Phase 1 tests (`test/phase-1-inspection.sh`) — expanded v2:**

```bash
# Happy path
# 0. Smoke: GodotSteam editor binary boots (skip if horde-shooter not present)
# 1. Warm-launch ready: < 20s
# 2. Cold-launch ready (after rm .godot/): < 60s
# 3. Channel cleanup: seed stale ready + command.processing → launch → verify cleaned
# 4. Ping, status, check_editor_ready: expected JSON
# 5. get_tree of simple_hierarchy.tscn: matches test/expected/simple_hierarchy.json
# 6. get_property for 6 Variant types: matches fixture
# 7. get_properties batch: returns all requested
# 8. get_node_info: owner_path populated for child nodes
# 9. list_scenes: exactly 8 paths
# 10. list_resources: exactly 5 paths (added v2 — was missing)
# 11. list_global_classes: WeaponData + EnemyData + test_target present
# 12. Quit: process exits in 5s; pid file + channel cleaned

# Envelope validation (added v2)
# 13. Malformed JSON in command.json → INVALID_ENVELOPE result
# 14. Missing 'seq' field → INVALID_ENVELOPE
# 15. Missing 'cmd' field → INVALID_ENVELOPE
# 16. Unknown cmd 'nonexistent_command' → UNKNOWN_COMMAND
# 17. Partial-write (truncated command.json) → plugin waits, no crash

# Error-type coverage (added v2)
# 18. Disable plugin in project.godot then launch → PLUGIN_NOT_ENABLED
# 19. Launch without --project and no project.godot in CWD → PROJECT_NOT_OPEN
# 20. Command with deliberately-slow plugin handler → TIMEOUT fires; editor not frozen

# Timeout behavior (added v2)
# 21. Launch with --ready-timeout 5 against slow editor → kill + pid cleanup + editor.log rotate
# 22. get_tree on very large scene with per-command timeout 2s → TIMEOUT, editor responsive to next cmd

# Cross-platform (added v2)
# 23. Project at "C:/path with spaces/game/" launches + quits cleanly
# 24. msys /c/users/... path normalized before channel write
# 25. unset GODOT_PACK_GODOT_BIN && launch → clear error, no editor spawned
# 26. GODOT_PACK_EDIT_CHANNEL_DIR override writes to custom dir

# Slug resolution (added v2)
# 27. Slug is deterministic for same project path across launches
# 28. Two sibling projects get distinct slugs (no collision)
# 29. Slug format matches godot-pack convention

# Stale-PID recovery (added v2)
# 30. Kill editor externally, relaunch → stale pid reclaimed, state dir restored
```

**Phase 2 tests (`test/phase-2-scene-editing.sh`) happy path:**

```bash
# Single launch/quit bracketing all tests in this phase

# 1. Create hierarchy from scratch
$ open-scene res://scenes/empty.tscn
$ create-node /root/Node3D CharacterBody3D Player
  assert result.owner_path != null  # critical: owner set
$ create-node /root/Node3D/Player CollisionShape3D Collider
$ set-property /root/Node3D position vector3:0,1,0  # shorthand
# auto-save fired after create + set

# 2. Reopen, verify structure persisted
$ open-scene res://test-out/scaffolded.tscn
$ get-node-info /root/Node3D/Player
  assert owner_path == "/root/Node3D"

# 3. Reparent (same-scene)
$ reparent /root/Node3D/Player/Collider /root/Node3D
  assert owner_reassigned == false  # same-scene preserves owner
# reopen, verify

# 4. Attach script with @export
$ open-scene res://scenes/empty.tscn
$ create-node /root/Node3D Node3D Thing
$ attach-script /root/Node3D/Thing res://scripts/test_target.gd
$ set-property /root/Node3D/Thing export_value 42
$ save-scene-as res://test-out/scripted.tscn
  assert verified == true  # verified via file_exists + scene_file_path

# 5. Delete
$ delete-node /root/Node3D/Thing
# reopen, verify absence

# 6. add_to_group
$ create-node /root/Node3D Node3D Enemy
$ add-to-group /root/Node3D/Enemy enemies
$ get-node-info /root/Node3D/Enemy
  assert "enemies" in groups

# 7. invoke_method on SceneReplicationConfig (workflow #1 path)
$ open-scene res://scenes/with_replication.tscn
$ invoke-method <config_resource> add_property nodepath:Player/position
  # expect allowlist pass

# 8. Canonicalization diff gate
$ for scene in scenes/*.tscn; do
    open-scene $scene
    save-scene  # session-dirty false → no-op; but force via set+unset test
    diff filtered
  done
  assert each filtered diff < 20 lines
```

**Phase 2 sad-path (`test/phase-2-sad-path.sh`) — expanded to 15 v2:**

```bash
# v1 cases (10)
# 1. Invalid class_name → CLASS_NOT_FOUND with suggestions
# 2. Duplicate sibling name → INVALID_NODE_NAME or auto-disambig (document)
# 3. Reparent to child (cycle) → INVALID_PARENT
# 4. Delete root node → INVALID_OPERATION
# 5. attach_script to non-Node target → type mismatch
# 6. set_property on read-only property → INVALID_OPERATION
# 7. set_property with wrong Variant type → INVALID_VALUE
# 8. invoke_method on non-allowlisted method → OPERATION_BLOCKED
# 9. Node name with reserved chars ('@', '/') → INVALID_NODE_NAME
# 10. save_scene_as to read-only path → SAVE_FAILED

# Added v2 — previously-declared error types without a test case
# 11. get_property with unknown property name → PROPERTY_NOT_FOUND with suggestions
# 12. Cross-scene reparent where owner cannot be reassigned → OWNER_UNREACHABLE
# 13. attach_script with non-existent .gd path → SCRIPT_LOAD_FAILED
# 14. attach_script with syntax error in .gd file → SCRIPT_COMPILE_ERROR
# 15. set_property with unsupported Variant (RID / Object) → UNSUPPORTED_TYPE
```

**Phase 3 tests (`test/phase-3-resource-editing.sh`):**

```bash
# Single launch/quit bracketing

# 1. Open, read properties
$ list-properties res://resources/weapon_ak.tres
  assert damage, fire_rate present

# 2. Set + save
$ set-resource-property res://resources/weapon_ak.tres damage 99.9
$ save-resource res://resources/weapon_ak.tres
$ grep damage res://resources/weapon_ak.tres
  assert "damage = 99.9"

# 3. CACHE_MODE_REPLACE exercise
# externally modify pickup_health.tres via direct write (sed or Write)
$ open-resource res://resources/pickup_health.tres
  assert stale_cache_detected == true
# open a scene that references pickup_health, verify new value visible

# 4. Batch-edit (single session, multiple commands)
$ for w in weapon_ak weapon_shotgun; do
    set-resource-property res://resources/$w.tres muzzle_flash resource:res://effects/flash.tscn
    save-resource res://resources/$w.tres
  done
  assert both files updated

# 5. Create new resource from user class
$ create-resource WeaponData res://test-out/weapon_new.tres
$ save-resource res://test-out/weapon_new.tres
# reopen in new session, verify via open_resource class_name == "WeaponData"
# NOT grep — 4.6 references scripts via UID, class_name text absent

# 6. reload_resource_from_disk after external edit
# externally modify, call reload, verify
```

### 8.3 Rollout: fixture first, horde shooter second

**Phase 1-3 dev against `test-fixture/`.** Fully controlled.

**After Phase 3 passes all fixture tests**, graduate to horde shooter
(Syncthing disconnected per user confirmation).

---

## 9. Repo layout

```
~/.claude/skills/godot-pack-edit/
├── README.md
├── LICENSE
├── setup
├── .gitignore
├── bin/
│   ├── godot-pack-edit          ← CLI wrapper
│   ├── godot-pack-edit-slug     ← vendored slug resolver
│   └── godot-pack-edit-log      ← vendored telemetry (optional)
├── godot-edit/                  ← registered as /godot-edit
│   ├── SKILL.md
│   └── install-plugin.sh        ← idempotent install + enable in project.godot
├── addons/
│   └── godot_pack_editor/
│       ├── plugin.cfg
│       ├── plugin.gd
│       ├── channel.gd
│       ├── state_machine.gd
│       ├── variants.gd
│       ├── suggester.gd
│       └── commands/
│           ├── lifecycle.gd
│           ├── inspection.gd
│           ├── scene_editing.gd
│           └── resource_editing.gd
├── test-fixture/                ← Godot project for dev
│   ├── project.godot
│   ├── scenes/*.tscn            (8 scenes per §8.1)
│   ├── resources/*.tres         (5 resources)
│   ├── scripts/*.gd
│   └── addons/godot_pack_editor ← symlink to parent
├── test/
│   ├── phase-1-inspection.sh
│   ├── phase-2-scene-editing.sh
│   ├── phase-2-sad-path.sh
│   ├── phase-3-resource-editing.sh
│   ├── canonicalize-diff.sh     ← filtered diff for Phase 2 gate
│   └── expected/                ← JSON / tree snapshots
└── docs/
    ├── design.md                ← this file
    ├── command-reference.md
    └── phase-notes/
        ├── phase-1-notes.md
        ├── phase-2-notes.md
        └── phase-3-notes.md
```

---

## 10. Genuinely open questions (v2)

Reduced from 10 in v1 to 3 after Q/A + advisory pass. Q1-Q10 from
v1 folded into §6 (see §6.8-§6.14 for resolved advisor questions;
§4.2-§4.3 for resolved correctness bugs).

### Q-A. Canonicalization measurement outcome

Phase 2 gates on filtered diff < 20 lines. If measurement shows
Godot 4.6.x produces larger diffs reliably (>50 lines on untouched
save), the skill is not trustworthy for commit-worthy branches.
Decision point is Phase 2 midway (P2-06). Mitigation options:

- (a) scope reduction — document skill is for scratch scenes only
- (b) investigate pinning Godot to a specific patch version with
  better format stability
- (c) retire the skill

**v2.2 update (post-web-Q/A):** Option (b) is **fragile** given
Godot issue #115971 — 4.6-stable has a non-deterministic `unique_id`
generation regression (introduced via PR #106837). 4.6.0 → 4.6.x
patch versions may all carry it; 4.5.x avoids the bug but loses 4.6
features the horde shooter targets. Q-A (a) scope reduction is
therefore the most realistic exit if the gate fails. Also note: any
fixture .tscn created in pre-4.6 Godot must be re-saved once in 4.6
before P2-06 measurement (the regression makes such files diff
hugely on first 4.6 save independent of anything godot-pack-edit
does).

Defer to Phase 2 empirical data.

### Q-B. Third-party editor plugin save hooks

Specifically: does the horde shooter's GodotSteam plugin (or other
installed editor plugins) interfere with programmatic saves via
`resource_saved` signal hooks? Document stance is "user disables
conflicting plugins" (§6.1), but it's untested whether any installed
plugin actually causes observable breakage. Revisit if Phase 3
horde-shooter trial surfaces data corruption.

### Q-C. LLM typo distribution for suggestions

`CLASS_NOT_FOUND` / `PROPERTY_NOT_FOUND` use Levenshtein ≤ 3, top
5. Algorithm is grounded in reasoning, not empirical LLM-typo
data. After sufficient real usage, analyze `unsupported.jsonl` +
error logs to see whether Levenshtein misranks common typos. Adjust
if needed.

---

## 11. Next steps

1. **Dev planning.** Break Phase 1 into work items with effort
   estimates. Similar for Phase 2, 3.
2. **Repo skeleton.** Create `~/.claude/skills/godot-pack-edit/`
   with the layout from §9. Move this doc to `docs/design.md`.
3. **Phase 1 build.** ~half-day. Target: passing
   phase-1-inspection.sh.
4. **Phase 1 retro.** Did architecture hold? Any surprises? Adjust
   design doc.
5. **Phase 2 build.** ~full day due to Variant coverage + owner
   handling + canonicalization gate.
6. **Phase 2 retro.** Canonicalization measurement. Decide on
   Q-A outcome.
7. **Phase 3 build.** ~half day. Smaller surface.
8. **Phase 3 retro.** End-to-end evaluation.
9. **Horde shooter trial.** Real workflow: scaffold a new enemy,
   batch-edit weapons. Subjective value assessment. Revisit Q-B.
10. **Ship / iterate / retire decision.**

Budget total: ~3 days of focused work (up from v1's 2-3 day
estimate due to expanded Phase 2 surface).

---

## Changelog

**v2.4 — 2026-04-20 — post Phase 1 retro**

Five drift amendments from Phase 1 empirical learnings (full
context: `docs/phase-notes/phase-1-notes.md §4`).

1. **§6.13 channel cleanup:** `editor.log` ownership split between
   wrapper (owns it — pre-rotates on launch) and plugin (doesn't
   touch). Fixes silent race discovered during Phase 1 build where
   plugin's `DirAccess.rename` raced with wrapper's open file handle
   on Windows NTFS.
2. **§5.1 command envelope:** added "Reserved args + JSON nuances"
   subsection documenting `_timeout_ms` reserved arg (caller-supplied
   tighter deadline) and GDScript `JSON.parse`'s float-coercion of
   all JSON numbers. Consumers of result.json MUST parse numerically
   (`int(float(x))`) — string-compare of `seq` won't match.
3. **§4.1 Phase 1 commands:** `open_scene` MVP shipped in Phase 1 as
   a testability helper (get_tree otherwise has no way to load a
   scene). MVP = single `EditorInterface.open_scene_from_path` call
   + `SCENE_NOT_FOUND` on missing path. Full version with save +
   post-verify remains P2-07 (supersedes).
4. **§3.3 plugin.gd structure:** no change from v2.3 — lifecycle
   hook correction confirmed by 36-case test suite. Documented for
   completeness.
5. **Phase 1 test evidence:** `test/phase-1-inspection.sh` — all 36
   cases pass on Godot 4.6.2-stable Windows. Cold-launch → editor_idle
   measured at 7s against 8-scene fixture (well inside 60s budget).
   Wrapper round-trip median ~350-470ms (bash subprocess overhead
   dominant; plugin-side handler time 1-5ms per §5.1 duration_ms).

Open items from retro (§9 of phase-1-notes.md):
- dev-plan.md changelog append noting Phase 1 completion + actuals
- Phase 2 go/no-go decision (queued for user after Q/A agent pass)

**v2.3 — 2026-04-20 — post P1-02 empirical plugin lifecycle fix**

- §3.3 plugin.gd hook correction. v2.2 placed bootstrap in
  `_enable_plugin` based on sub-agent advice; empirical P1-02 test
  confirmed that `_enable_plugin` fires ONLY on user toggle-on, NOT on
  cold editor startup with a pre-enabled plugin. On the latter scenario,
  `_enter_tree` is the hook that fires. Bootstrap moved back to
  `_enter_tree` (primary) with idempotent guard; `_enable_plugin` kept
  as diagnostic-logging secondary hook for the toggle-on case.
  `_disable_plugin` continues as belt-and-suspenders teardown for
  toggle-off. Web-Q/A finding INVALID #4 was correct in spirit about
  the toggle-off edge case; misapplied to cold startup.
- Test evidence: `[godot-pack-edit] bootstrap: resolving channel dir
  / channel_dir: C:/Users/krisy/.godot-pack/projects/test-fixture/
  godot-edit-channel / bootstrap complete` on Godot 4.6.2-stable
  launch; heartbeat + ready.state files created as expected.

**v2.2 — 2026-04-20 — post-web-Q/A sub-agent (Opus + WebSearch)**

Independent factual check against Godot 4.6 XML class docs + GitHub
issues. 22 claims checked; 4 INVALID, 6 QUESTIONABLE, 8 CONFIRMED, 4
UNVERIFIABLE. Full findings: `docs/godot-pack-edit-web-qa.md`.

Corrections applied to design:

- **§3.3 plugin.gd structure:** Primary bootstrap moved from
  `_enter_tree` to `_enable_plugin` / `_disable_plugin` pair (Godot
  issues #55391, #111379 — autoload-owning plugins need user/config-
  scoped lifecycle hooks, not engine-scoped tree hooks).
- **§4.2 invoke_method allowlist:** Removed deprecated methods
  `property_set_sync` + `property_set_watch` (SceneReplicationConfig.xml
  4.6 deprecation tags). Replaced with `property_set_spawn`. Allowlist
  shrinks from 5 to 4 methods; `property_set_replication_mode` (enum)
  covers the old sync/watch semantics.
- **§4.1 list_global_classes schema:** Field name is `class` not `name`
  in `ProjectSettings.get_global_class_list()` (ProjectSettings.xml
  4.6); schema corrected.
- **§6.9 CACHE_MODE_REPLACE:** Added type-conditional caveat — identity
  preservation holds only when loaded and cached types match
  (ResourceLoader.xml 4.6). Plugin surfaces `class_changed: true` when
  type change detected. Issue #92778 stress-test noted in P3-10.
- **§6.12 plugin dev:** Cross-reference `_enable_plugin` migration in
  §3.3.
- **§7 #14 filesystem scan race:** Mitigation revised — `filesystem_changed`
  signal doesn't fire for editor-initiated saves (godot-proposals
  #2131), so relying on it would timeout every auto-save. New pattern:
  `EditorInterface.get_resource_filesystem().update_file(path)`
  immediately post-save + `is_scanning()` poll capped at 2s (was 15s).
- **§7 #17 NTFS rename:** Reframed — Godot issue #114267 shows file
  overwrite actually works; only directory overwrite fails. Pre-delete
  pattern demoted from active-bug mitigation to defensive insurance.
  Severity lowered MEDIUM → LOW-MEDIUM.
- **§10 Q-A:** Pin-Godot-patch-version option flagged fragile given
  4.6.0 unique_id regression (issue #115971, PR #106837). Scope
  reduction is the realistic exit. Pre-save fixtures note added.

**v2.1 — 2026-04-20 — post-/codex adversarial review (design amendments)**

- §8.2 Phase 1 tests expanded from 11 to 30 cases: added `list_resources`
  (previously missing), envelope validation (5 cases), error-type
  coverage (PLUGIN_NOT_ENABLED, PROJECT_NOT_OPEN, TIMEOUT), launch +
  command timeout behavior, cross-platform tests (msys paths, spaces,
  env vars), slug resolution, stale-PID recovery.
- §8.2 Phase 2 sad-path expanded from 10 to 15 cases: added
  PROPERTY_NOT_FOUND, OWNER_UNREACHABLE, SCRIPT_LOAD_FAILED,
  SCRIPT_COMPILE_ERROR, UNSUPPORTED_TYPE — all previously declared as
  error types without test coverage.
- §4.1 Phase 1 completion criteria: fixed "5-scene fixture" / "exactly
  5 scenes" to 8 (stale from v1 when §8.1 was still 5 scenes).

Adversarial review source: /codex at high reasoning (2026-04-20, 50K
tokens). Full review applied to `docs/godot-pack-edit-dev-plan.md` v2.

**v2 — 2026-04-17 — post Q/A + advisory**

Correctness fixes (must-change, blocked dev planning in v1):

- §4.2 `create_node`: mandatory `set_owner(scene_root)`. Nodes
  without owner silently do not save (Node.xml:1057).
- §4.2/§4.3 class_name handling: split engine classes (ClassDB) from
  user script classes (`ProjectSettings.get_global_class_list()` +
  `load().new()`). v1 incorrectly used ClassDB for both.
- §4.2 `save_scene_as`: verification via `file_exists` +
  `scene_file_path` (the method returns void in 4.6).
- §4.2 `reparent`: explicit owner reassignment post-cross-scene.
- §4.1 added `list_global_classes` — required for script-class
  instantiation.
- §7 risk table upgraded `.tscn` canonicalization MEDIUM → HIGH
  with Phase 2 hard gate.
- §3.1 editor-ready state machine (4 states). Cold-start default
  60s; `--ready-timeout` flag.

Quality-of-life additions (should-change):

- §5.3 Variant types expanded 13 → 23 including Vector2i/3i, AABB,
  Dictionary, Array[T], PackedVector2/3Array, PackedFloat32Array,
  PackedColorArray, Callable.
- §4.1 added `get_node_info` + `get_properties` batch primitives.
- §6.2 policy flip: auto-save after every mutating command (was
  "explicit save"). Addresses forgetful-LLM risk.
- §5.1 expanded error taxonomy: EDITOR_SCANNING, PLUGIN_NOT_ENABLED,
  INVALID_PARENT, INVALID_NODE_NAME, OWNER_UNREACHABLE,
  SCRIPT_LOAD_FAILED, SCRIPT_COMPILE_ERROR, SCENE_NOT_OPEN,
  PROJECT_NOT_OPEN, OPERATION_BLOCKED, UNSUPPORTED_TYPE.
- §4.3 `open_resource` uses `CACHE_MODE_REPLACE`.
- §8.1 fixture expanded: `with_replication.tscn`,
  `with_typed_array_export.tscn`, `with_groups.tscn`,
  `with_resource_nest.tres`.
- §5.3 CLI Variant shorthand: `vector3:0,1,0`, `color:#ff0088`,
  `resource:res://foo.tres`, `nodepath:...`.
- §8.2 Phase 2 sad-path suite added.
- `install-plugin.sh` idempotently enables plugin in
  `project.godot` (§9 + §3.3).

Risk additions (#13-#18):

- Stale ResourceLoader cache, filesystem scan race, long-running
  main-thread freeze, wrapper concurrency, NTFS rename quirk,
  EditorInterface preconditions.

Design decisions added (from advisor Q2-Q10):

- §6.8 Enum handling: int + string accepted.
- §6.9 Resource cache mode: CACHE_MODE_REPLACE.
- §6.10 .gitignore policy: not respected (out of scope).
- §6.11 Launch timeout: kill + log + `--ready-timeout`.
- §6.12 Plugin dev reload: cold-restart only.
- §6.13 Channel cleanup on launch: clean stale, preserve editor.log.
- §6.14 Error suggestions: Levenshtein ≤3, top 5, only for
  `CLASS_NOT_FOUND` + `PROPERTY_NOT_FOUND`.

Open-questions cleanup:

- §10 reduced from 10 → 3. 7 resolved; 3 genuinely require Phase 2/3
  empirical data.

**v1 — 2026-04-17 (superseded)**

Initial design. 10 open questions at §10, 12 risks in §7 (v1
numbering). Superseded by this revision after Opus 4.7 adversarial
Q/A + open-question advisory pass.
