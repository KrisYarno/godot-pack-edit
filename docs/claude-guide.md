# godot-pack-edit — guide for Claude sessions

**Audience:** future Claude sessions arriving at a Godot 4.6.x project with this skill available. Human docs are elsewhere (`README.md`, `docs/design.md`, per-phase retros in `docs/phase-notes/`). This doc is optimized for AI consumption: conventions, recipes, and the specific gotchas that already tripped earlier sessions.

**Skill name:** `/godot-edit` (slash-invocable in Claude Code). **Source:** `~/.claude/skills/godot-pack-edit/`.

---

## 1. What this skill does, in 30 seconds

The skill launches a headed Godot editor as a child process and drives it via a file-based command channel connected to an `EditorPlugin`. You can inspect scene trees, edit nodes and properties, create/modify `.tres` resources, instance PackedScenes (incl. imported `.fbx`/`.blend`/`.gltf`), wire signals, and batch hundreds of mutations in one round trip.

It does **not** drive a running game (that's `/godot-run`), take screenshots (`/godot-qa`), or run unit tests (`/godot-test`). Those are sibling skills.

## 2. Architecture at a glance

```
┌──────────────────┐      JSON envelopes         ┌──────────────────┐
│  Bash / Claude   │  ───────────────────────▶   │ Godot Editor     │
│  (this session)  │  ~/.godot-pack/projects/    │  + EditorPlugin  │
│                  │   {slug}/godot-edit-        │                  │
│                  │   channel/command.json      │                  │
│                  │                             │                  │
│                  │  ◀───────────────────────   │                  │
│                  │         result.json         │                  │
└──────────────────┘                             └──────────────────┘
        │                                                 │
        └──────── bin/godot-pack-edit (wrapper) ──────────┘
                  handles: launch / quit / ping /
                  status / check-editor-ready
```

- Channel dir: `~/.godot-pack/projects/{slug}/godot-edit-channel/`
- Slug = project directory basename (e.g. `synced-game-project`). Confirm with `bash ~/.claude/skills/godot-pack-edit/bin/godot-pack-edit-slug <project>`.
- Every mutation is ACKed synchronously; the plugin polls `command.json` every 50ms and writes `result.json` when done.
- Health files in the channel dir: `pid`, `heartbeat` (updated every ~2s), `ready.state`, `editor.log`.

## 3. Bootstrapping checklist (run these before anything else)

Before touching the editor:

1. **Verify `GODOT_PACK_GODOT_BIN`** is set and points at a real Godot 4.6.x binary. If the project uses GodotSteam (common for multiplayer Steam games), this must be a Steam-enabled Godot build. Stock Godot will fail to parse GodotSteam autoloads and the editor won't reach ready.
2. **Verify plugin installed in target project:** `ls <project>/addons/godot_pack_editor/plugin.cfg`. If missing, install:
   ```bash
   bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh <project>
   ```
3. **Confirm user's own Godot editor is closed.** Ask them explicitly. Two editors on the same project will race on save and corrupt `.tscn`/`.tres`. This is not recoverable without `git reset`.
4. **After any update to this skill, re-install** the plugin in every target project. The `addons/godot_pack_editor/` copy inside each project can drift. Symptom: `UNKNOWN_COMMAND` errors for commands you know exist.

## 4. The command channel — critical distinction

The wrapper (`bin/godot-pack-edit`) only implements **five** CLI subcommands:

```
godot-pack-edit launch [--project PATH] [--ready-timeout N]
godot-pack-edit quit
godot-pack-edit ping
godot-pack-edit status
godot-pack-edit check-editor-ready
```

**Every other command — `open_scene`, `create_node`, `set_property`, `batch`, all 40+ of them — goes directly through the file channel, not the CLI.** The README's CLI-style examples (`godot-pack-edit get-tree`, `godot-pack-edit set-property`) are aspirational, not implemented. Don't try them; use the channel.

### Sending a command — the pattern

Drop a helper script at the start of the session, then reuse it. Below is the exact pattern from the phase-5 test suites and the smoke tests:

```bash
# One-time setup
CHDIR=$HOME/.godot-pack/projects/{SLUG}/godot-edit-channel
# (substitute {SLUG} with the project dir basename — for a project at
# /path/to/my-game/ the slug is `my-game`)

send_cmd() {
  local seq=$1 cmd=$2 args=${3:-'{}'}
  rm -f "$CHDIR/result.json"
  printf '{"seq":%d,"cmd":"%s","args":%s}' "$seq" "$cmd" "$args" \
    > "$CHDIR/command.json.tmp"
  mv "$CHDIR/command.json.tmp" "$CHDIR/command.json"
  for _ in $(seq 1 600); do
    [ -f "$CHDIR/result.json" ] && break
    sleep 0.1
  done
  [ ! -f "$CHDIR/result.json" ] && { echo "ERROR: no result after 60s"; return 2; }
  cat "$CHDIR/result.json"; echo
  rm -f "$CHDIR/result.json"
}

# Usage
send_cmd 1 open_scene '{"path":"res://scenes/weapons/pistol.tscn"}'
send_cmd 2 instance_scene '{"parent_path":"/root/Pistol/WeaponModel","packed_scene_path":"res://assets/weapons/FPS Pack/FPS Pack/FBX/Pistol.fbx","name":"PistolModel"}'
send_cmd 3 save_scene '{}'
```

### Envelope shape

**Request:** `{"seq": N, "cmd": "<name>", "args": {...}}` — `seq` is any unique int per request (used for correlation).

**Response:** `{"ok": bool, "result"?: ..., "error"?: {"type", "message", "detail"}, "cmd": ..., "seq": N, "ts": ..., "duration_ms": ...}`

`ok: true` → `result` present; `ok: false` → `error` present. Check `error.type` against the taxonomy in section 8.

## 5. Canonical recipes (from actual smoke-test runs)

### 5.1 Replace a mesh in an existing weapon scene

Real case: the horde-shooter `pistol.tscn` was using a rifle model as placeholder. Swap it to `Pistol.fbx`.

```
send_cmd 1 open_scene    '{"path":"res://scenes/weapons/pistol.tscn"}'
send_cmd 2 instance_scene '{"parent_path":"/root/Pistol/WeaponModel","packed_scene_path":"res://assets/weapons/FPS Pack/FPS Pack/FBX/Pistol.fbx","name":"PistolModel"}'
send_cmd 3 delete_node   '{"path":"/root/Pistol/WeaponModel/OldRifleModel"}'
send_cmd 4 save_scene    '{}'
```

**Order matters.** `instance_scene` first, then `delete_node`. Reverse order means a failed `instance_scene` leaves the scene with nothing (and if the caller then saves, disk is broken). The mutation commands are not transactional — each commits to in-memory state as it runs.

### 5.2 Build a new weapon scene from scratch via template cloning

Real case: creating a `revolver.tscn` by copying `pistol.tscn` as template, renaming, swapping the mesh.

```
send_cmd 1  open_scene     '{"path":"res://scenes/weapons/pistol.tscn"}'
send_cmd 2  save_scene_as  '{"path":"res://scenes/weapons/revolver.tscn"}'
send_cmd 3  rename_node    '{"path":"/root/Pistol","name":"Revolver"}'
send_cmd 4  delete_node    '{"path":"/root/Revolver/WeaponModel/PistolModel"}'
send_cmd 5  instance_scene '{"parent_path":"/root/Revolver/WeaponModel","packed_scene_path":"res://assets/weapons/FPS Pack/FPS Pack/FBX/Revolver.fbx","name":"RevolverModel"}'
send_cmd 6  save_scene     '{}'
```

Note `save_scene_as` copies the scene to the new path and switches the editor's edited-scene context to the new file. Subsequent `save_scene` writes to the new path.

### 5.3 Create a new `.tres` resource with many fields via `batch`

Real case: populating a 17-field `WeaponData` resource. Sequential round-trips = ~17 × ~80ms = 1.3s. Batch = ~60ms. Prefer batch for >5 property writes.

```
send_cmd 1 create_resource '{"save_path":"res://resources/items/weapon_revolver.tres","class_name":"WeaponData"}'

# Then batch all the properties + save:
BATCH='{"commands":[
  {"cmd":"open_resource","args":{"path":"res://resources/items/weapon_revolver.tres"}},
  {"cmd":"set_resource_property","args":{"path":"res://resources/items/weapon_revolver.tres","property_name":"item_id","value":{"__type":"StringName","value":"weapon_revolver"}}},
  {"cmd":"set_resource_property","args":{"path":"res://resources/items/weapon_revolver.tres","property_name":"display_name","value":"Revolver"}},
  {"cmd":"set_resource_property","args":{"path":"res://resources/items/weapon_revolver.tres","property_name":"base_damage","value":18.0}},
  {"cmd":"set_resource_property","args":{"path":"res://resources/items/weapon_revolver.tres","property_name":"tracer_color","value":{"__type":"Color","r":1.0,"g":0.85,"b":0.2,"a":1.0}}},
  {"cmd":"save_resource","args":{"path":"res://resources/items/weapon_revolver.tres"}}
]}'
send_cmd 2 batch "$BATCH"
```

Each sub-command in a batch uses the same argument shape as its standalone form. Batch returns `{total, succeeded, failed, results[]}`. On failure (default `stop_on_error=true`), you get `BATCH_STOPPED` with `{failed_index, inner_error, partial_results}`.

### 5.4 Bulk-edit every resource of a class

Real case: apply the same field change to every `WeaponData` `.tres` in the project.

```
# 1. Discover
send_cmd 1 find_resources '{"class":"WeaponData"}'
# → result.matches is a list of "res://..." strings (NOT dicts)

# 2. Batch: for each path, open + set + save
# Build the JSON programmatically from the match list, then:
send_cmd 2 batch "$BATCH"
```

`find_resources.warning` appears when `scanned > 100` — it suggests narrowing via `path_prefix`. `find_resources` scans `.tres` only; to discover `.tscn` files, use `find_nodes` (per-scene, must open first) or `list_scenes`.

### 5.5 Wire a persistent signal connection

Real case: connect `WeaponController.weapon_equipped` → `HealthComponent._on_equip` on a player scene, verify it persists across reopens.

```
send_cmd 1 open_scene       '{"path":"res://scenes/player/player.tscn"}'
send_cmd 2 connect_signal   '{"source_path":"/root/Player/WeaponController","signal_name":"weapon_equipped","target_path":"/root/Player/HealthComponent","method_name":"_on_equip"}'
send_cmd 3 save_scene       '{}'
# Verify:
send_cmd 4 close_scene      '{}'
send_cmd 5 open_scene       '{"path":"res://scenes/player/player.tscn"}'
send_cmd 6 list_signals     '{"node_path":"/root/Player/WeaponController"}'
# → look for the signal entry; connections[] should include {target_path, method, persist: true}
```

`connect_signal` hardcodes `Object.CONNECT_PERSIST` so the connection serializes into the `.tscn` under `[connection ...]`. Scene-local only — autoload targets return `NODE_NOT_FOUND`. Validation is existence-only (no signature check), so arity-mismatched connections succeed at edit-time but fail at runtime; pick real method signatures.

### 5.6 Find all nodes of a class across an open scene

```
send_cmd 1 open_scene '{"path":"res://scenes/level_01.tscn"}'
send_cmd 2 find_nodes '{"class_inherits":"CharacterBody3D"}'
# class_inherits walks engine + script base chains transitively
```

Filters (≥1 required): `in_group`, `class` (exact match), `class_inherits` (transitive), `script_path`, `name_pattern` (glob), `under_path` (subtree scope).

## 6. Variant payload cheatsheet

For `set_property` / `set_resource_property` / `invoke_method` args. Plain JSON primitives pass through as their natural Godot type. Godot-specific types use the `__type` tag discriminator.

```json
// Primitives — no wrapping
"a string"                                          // → String
42                                                  // → int
3.14                                                // → float
true                                                // → bool
[1, 2, 3]                                           // → Array
{"key": "value"}                                    // → Dictionary (if no __type)

// Tagged variants
{"__type": "StringName", "value": "weapon_rifle"}
{"__type": "Vector2", "x": 1.0, "y": 2.0}
{"__type": "Vector2i", "x": 1, "y": 2}
{"__type": "Vector3", "x": 1.0, "y": 2.0, "z": 3.0}
{"__type": "Vector3i", "x": 1, "y": 2, "z": 3}
{"__type": "Vector4", "x": 1, "y": 2, "z": 3, "w": 4}
{"__type": "Color", "r": 0.2, "g": 0.5, "b": 1.0, "a": 1.0}
{"__type": "Quaternion", "x": 0, "y": 0, "z": 0, "w": 1}
{"__type": "NodePath", "path": ".:scale"}
{"__type": "Resource", "resource_path": "res://path/to.tres"}
{"__type": "PackedStringArray", "values": ["a","b","c"]}
{"__type": "PackedInt32Array", "values": [1,2,3]}
{"__type": "PackedFloat32Array", "values": [1.0,2.0]}
```

**Composite types — inner values MUST carry their own `__type` tag.** The
deserializer calls itself recursively on each inner field, so a bare
`{"x":1,"y":2}` under `origin` is rejected with `INVALID_VALUE:
deserialize failed: invalid Transform3D inner`. This asymmetry bit a
prior session; the exact shape per composite type:

```json
// Rect2, AABB — inner position/size must be tagged Vector2/Vector3
{"__type": "Rect2",
 "position": {"__type":"Vector2","x":0,"y":0},
 "size":     {"__type":"Vector2","x":10,"y":10}}
{"__type": "AABB",
 "position": {"__type":"Vector3","x":0,"y":0,"z":0},
 "size":     {"__type":"Vector3","x":10,"y":10,"z":10}}

// Basis — three tagged Vector3 columns
{"__type": "Basis",
 "x": {"__type":"Vector3","x":1,"y":0,"z":0},
 "y": {"__type":"Vector3","x":0,"y":1,"z":0},
 "z": {"__type":"Vector3","x":0,"y":0,"z":1}}

// Transform2D — origin + two axis Vector2s, all tagged
{"__type": "Transform2D",
 "origin": {"__type":"Vector2","x":0,"y":0},
 "x":      {"__type":"Vector2","x":1,"y":0},
 "y":      {"__type":"Vector2","x":0,"y":1}}

// Transform3D — tagged Vector3 origin + tagged Basis
{"__type": "Transform3D",
 "origin": {"__type":"Vector3","x":0,"y":0,"z":0},
 "basis":  {"__type":"Basis",
   "x": {"__type":"Vector3","x":1,"y":0,"z":0},
   "y": {"__type":"Vector3","x":0,"y":1,"z":0},
   "z": {"__type":"Vector3","x":0,"y":0,"z":1}}}

// Packed*Array of composite elements — each value element is tagged
{"__type": "PackedVector2Array", "values": [
   {"__type":"Vector2","x":0,"y":0},
   {"__type":"Vector2","x":1,"y":1}]}
{"__type": "PackedVector3Array", "values": [
   {"__type":"Vector3","x":0,"y":0,"z":0}, ...]}
{"__type": "PackedColorArray", "values": [
   {"__type":"Color","r":0,"g":0,"b":0,"a":1}, ...]}
```

**Enums** (e.g. WeaponData.FireMode, category, damage_type) can be passed as either the integer value (`{"value": 1}`) or the string name (`{"value": "RANGED"}`). The dispatcher handles both.

**Resources passed to a node property** — use the tagged `Resource` form with `resource_path`. The editor will re-serialize inline `SubResource` references to `ExtResource` on save if the target has a `resource_path` set. (This is how you swap an inline sub-resource for a reference to an external `.tres`.)

## 7. Argument name conventions

All mutation commands use **`property_name`** (not `property`) and **`node_path`** for node arg. Resource commands use **`path`** for the resource path. Concrete args per command are in `docs/command-reference.md` — trust that file, not your memory. If you see `INVALID_VALUE` with a message like `"path + property_name (Strings) required"`, you probably used the wrong key name.

Some commonly-missed arg names:

| Command | Arg it wants | Common wrong guess |
|---|---|---|
| `set_property` | `property_name` | `property` |
| `get_property` | `property_name` | `property` |
| `set_resource_property` | `property_name` | `property` |
| `get_resource_property` | `property_name` | `property` |
| `create_resource` | `save_path`, `class_name` | `path`, `class` |
| `find_resources` | `class`, `script_path`, `path_prefix` | `class_name` |
| `list_global_classes` | `extends` | `extends_class` |

## 8. Error taxonomy — common types and how to recover

| `error.type` | What it means | What to do |
|---|---|---|
| `EDITOR_NOT_READY` | Non-diagnostic command before plugin reached `editor_idle`. | Send `check_editor_ready`; retry after ready. |
| `EDITOR_SCANNING` | `EditorFileSystem` is scanning imports; state is transient. | Wait 1–5s and retry. First-time runs can scan for minutes. |
| `SCENE_NOT_OPEN` | Scene-scoped command (`get_tree`, `set_property`, `save_scene`, etc.) with no edited scene. | Call `open_scene` first. |
| `NODE_NOT_FOUND` | Path doesn't resolve under scene root. Response includes `suggestions[]` via Levenshtein ≤3. | Check suggestions; typo in path is ~90% of cases. |
| `PROPERTY_NOT_FOUND` | Property name wrong. Response includes `suggestions[]` from `get_property_list()`. | Check suggestions. |
| `CLASS_NOT_FOUND` | `class_name` unknown to ClassDB + global classes. Response includes suggestions. | Check suggestions. |
| `INVALID_VALUE` | Missing arg, wrong type, path traversal (`..`), malformed payload. `detail.suggestions` or `detail.got_type` may clarify. | Re-read `command-reference.md` for the exact arg shape. |
| `INVALID_NODE_NAME` | Reserved chars (`. : @ / " %`) in node name. | Strip reserved chars. |
| `INVALID_OPERATION` | E.g. trying to `delete_node` the scene root. | Adjust the approach; semantic error, not a retry. |
| `INVALID_PARENT` | `copy_node` with parent inside the source's own subtree (cycle). | Choose a different parent. |
| `OPERATION_BLOCKED` | `invoke_method` with a method not in the allowlist (SceneReplicationConfig only as of P5-20). | Use `set_resource_property` on the sub-resource instead. Do not try to bypass. |
| `RESOURCE_NOT_FOUND` | `res://` path missing. | Verify the file exists; check typos. |
| `RESOURCE_LOAD_FAILED` | Loader returned null (malformed `.tres` or `.scn`). | Open the file and verify its header; may need manual fix. |
| `SAVE_FAILED` | Post-save verify barrier failed (`ResourceSaver` error or re-read mismatch). | Check disk space, file permissions; rare. |
| `SCRIPT_COMPILE_ERROR` | `attach_script` on a script with parse errors. | Fix the `.gd` file first. |
| `BATCH_STOPPED` | Sub-command failed with `stop_on_error=true`. `detail` has `failed_index`, `inner_error`, `partial_results`. | Inspect `inner_error.type`; recover same as that error. Prior sub-commands already committed. |
| `TIMEOUT` | `_deadline_ms` exceeded on a long-running walk or batch. | Split the batch; use `path_prefix` to narrow find scope. |
| `UNKNOWN_COMMAND` | Command name not in the dispatcher. | On existing commands, almost always means the plugin in the target project is stale — re-run `install-plugin.sh`. |
| `UNSUPPORTED_TYPE` | Variant payload with a `__type` tag the deserializer doesn't recognize. | Check the tag against section 6. |
| `SIGNAL_NOT_FOUND` | `connect_signal` source has no such signal. | `list_signals` on the source first. |
| `METHOD_NOT_FOUND` | `connect_signal`/`disconnect_signal` target has no such method. Suggestions included. | Check suggestions; method name typo. |
| `EDITOR_LOST` | Heartbeat stopped >30s; editor died. | Run `quit` to clean up, then `launch` again; check `editor.log`. |

## 9. Known gotchas — read this before launching

### 9.1 Slug resolution must agree between wrapper and plugin

Fixed in Phase 5.2 commit `8e1a2e5`. Both now use **project directory basename** (e.g. `synced-game-project`). If you see the wrapper time out at `--ready-timeout` but `editor.log` shows the plugin reached ready, something is actively overriding the slug. Check `echo $GODOT_PACK_SLUG` and unset if needed.

### 9.2 `flock` is missing on Git Bash for Windows

Fixed in Phase 5.2 — wrapper detects `flock` availability and falls back to atomic mkdir-lock. If you see `could not acquire command.json.lock.d within 30s`, something is holding the mkdir-lock: check `$CHDIR/command.json.lock.d/` and rm it if stale (>60s).

### 9.3 First-run editor launch against a fresh project can take 10+ minutes

Godot imports every asset on first scan. FBX + Blend + large texture packs are slow. Use `--ready-timeout 600` on first launch. Subsequent launches on the same project are seconds because imports are cached.

### 9.4 User's editor MUST be closed before you launch

Not a "should". Two editors on one project produce corrupted saves. Ask the user explicitly; do not assume.

### 9.5 After skill updates, plugin in target projects is stale

When you pull new godot-pack-edit commits, the `addons/godot_pack_editor/` copy inside each target project keeps the old code. `install-plugin.sh` overwrites it. Symptoms: new commands return `UNKNOWN_COMMAND`; bug fixes don't take effect. Re-run `install-plugin.sh` after every skill update for every project you're driving.

### 9.6 Batch commits sub-operations in order even on failure

Default `stop_on_error=true` halts the batch but does **not** roll back earlier sub-commands. Their in-memory state is committed. If you then `save_scene`, the partial state hits disk. Don't treat batch as transactional.

### 9.7 `delete_node` + failed `instance_scene` is a classic trap

See recipe 5.1. If you delete the old mesh and the instance fails (path typo, unimported asset, etc.), save leaves the scene with a missing mesh. Prefer: instance first, verify success, then delete the old node.

### 9.8 `find_resources.matches` is a list of strings

Not a list of dicts. `matches: ["res://...", "res://..."]`. Plan any downstream processing accordingly.

### 9.9 Paths with spaces work fine in JSON

E.g. `res://assets/weapons/FPS Pack/FPS Pack/FBX/Pistol.fbx`. JSON string quoting handles spaces natively. You do not need to URL-encode or escape.

### 9.10 `save_scene` is no-op if scene isn't dirty

Returns `{saved: false, was_dirty: false, bytes_written: 0}`. Not an error. If a save doesn't persist, check whether your mutations actually flipped dirty (some fail silently in engine edge cases — verify with a fresh `get_tree` after save).

### 9.11 GodotSteam projects need a Steam Godot build

If the project uses the GodotSteam module, pointing `GODOT_PACK_GODOT_BIN` at stock Godot will fail. The editor will start but never reach ready because the runtime autoloads (`addons/godot_pack/`) fail to parse against stock Godot. Use the Steam-enabled build (`godotsteam.*.editor.*.exe`).

### 9.12 Inline `SubResource` ↔ `ExtResource` conversion is automatic

When you `set_property` on a node and pass a `{"__type":"Resource","resource_path":"res://..."}`, the editor serializes as `ExtResource(...)` on save. Orphan `[sub_resource]` blocks are pruned by Godot automatically. This is how you swap an inline sub-resource for a reference to an external `.tres` — just set the property and save.

### 9.13 Composite variant payloads need nested `__type` tags

The serialize/deserialize contract is asymmetric: serialize output strips
inner `__type` tags for brevity (so `Transform3D.origin` reads as
`{"x":0,"y":0,"z":0}`), but **deserialize requires the tags** — the
recursive `_deserialize_tagged` call on each inner field won't accept an
untagged dict. A bare `{"x":1,"y":2}` under `origin` produces
`INVALID_VALUE: deserialize failed: invalid Transform3D inner`.

Affects every composite type that contains typed inner fields:
`Transform3D`, `Transform2D`, `Basis`, `Rect2`, `AABB`, and the
`PackedVector2Array` / `PackedVector3Array` / `PackedColorArray`
elements. See §6 for the exact shapes. **When in doubt, round-trip:**
call `get_property`, pretty-print the result, re-tag inner fields with
their `__type`, and send that back. The inner types are always the ones
you'd guess (`Vector2`/`Vector3`/`Basis`/`Color`).

## 10. Where this fits in the Godot sprint loop

```
/office-hours (brainstorm)
  → /plan-ceo-review (scope)
    → /plan-godot-review (architecture — physics, authority, signals)
      → implementation:
          /godot-edit     ← THIS SKILL
              (scaffolding, bulk edits, scene wiring)
          /godot-run      (drive running game, sweep screenshots)
          /godot-qa       (visual + behavioral QA via vision)
          /godot-test     (GUT headless unit tests)
        + /review, /qa, /ship, /retro  (gstack)
```

The Godot-specific skills split by lifecycle: **edit-time** (this one) vs **runtime** (`/godot-run`, `/godot-qa`) vs **test-time** (`/godot-test`). They cannot run concurrently against the same project — the editor driver needs the editor open; the runtime driver needs the runtime.

## 11. Pointer map — where to find what

| For... | Read |
|---|---|
| Exact args per command | `docs/command-reference.md` |
| Why a design choice was made | `docs/design.md` |
| Phase-by-phase build history + bugs found | `docs/phase-notes/phase-N-*.md` |
| Future work / backlog | `docs/future-work.md` |
| Production readiness audit | `docs/production-review.md` |
| Test fixtures (scenes + resources used by regression) | `test-fixture/` |
| Regression suites (also worked examples of command sequences) | `test/phase-*.sh` |
| Plugin source (GDScript) | `addons/godot_pack_editor/` |
| Wrapper source (bash) | `bin/godot-pack-edit`, `bin/godot-pack-edit-slug` |
| Variant serialization rules | `addons/godot_pack_editor/variants.gd` |
| Install for a new project | `godot-edit/install-plugin.sh <project>` |

## 12. Self-check routine — use when a session starts

Before claiming the skill is healthy:

```bash
# 1. Verify binary
ls "$GODOT_PACK_GODOT_BIN" && echo binary-ok

# 2. Verify plugin installed in target
ls <project>/addons/godot_pack_editor/plugin.cfg && echo plugin-installed

# 3. Launch + ping + quit (full round trip)
cd <project>
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit launch --ready-timeout 120
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit ping
# expect: {"ok":true,"result":{"pong":true,...}}
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit quit
```

If any of those fail, work through sections 3 (bootstrap) and 9 (gotchas). Do not proceed to mutations until the round trip is clean.

## 13. Final reminders

- **Ask before launching.** Confirm the user's editor is closed.
- **Save deliberately.** The skill auto-dirties on mutation but doesn't auto-save. Always call `save_scene` / `save_resource` when you intend persistence.
- **Read error `detail`.** The plugin is generous with context — suggestions, got_type, failed_index, etc. Nearly every failure is diagnosable without re-reading docs.
- **Prefer `batch` for >5 consecutive mutations** on the same target. Round-trip overhead dominates single-op wall-clock.
- **Verify on disk** after important saves. Read the file with the `Read` tool and eyeball. Godot's save is reliable, but nothing replaces the receipt.
