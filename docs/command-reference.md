# godot-pack-edit — command reference

**Covers:** Phase 1 (read-only inspection) + Phase 2 (scene editing) + Phase 3 (resource editing) + Phase 5 (batch, search, signals, LRU, copy, extends filter, rotation, sub-resource invoke).

**Envelope:** every command returns `{ok: bool, result?: Object, error?: {type, message, detail}, seq, ts, duration_ms, cmd}`. Errors set `ok=false` and omit `result`.

**Path convention:** `/root/<SceneRootName>[/Child/...]` for nodes; `res://...` for resources/scripts; `user://...` for user data; forbidden `..` segments.

**Deadline convention:** `args._deadline_ms` is an absolute wall-clock timestamp (from `Time.get_ticks_msec()`). Handlers that iterate large datasets honor it cooperatively.

---

## Lifecycle (always-allowed — no gate check)

| Command | Args | Returns | Notes |
|---|---|---|---|
| `ping` | — | `{pong, ts, pid}` | Liveness probe. |
| `status` | — | `{slug, ready_state, session_dirty, scanning, project_open, scene_open}` | Single snapshot of editor state. |
| `check_editor_ready` | — | Same as status, or `EDITOR_NOT_READY` | Readiness gate probe. |
| `quit` | — | `{quitting: true}` | Triggers `call_deferred("quit")`; editor exits on next frame. |

Five debug probes are also always-allowed: `_debug_variant_rt`, `_debug_suggest`, `_debug_suggest_class`, `_debug_instantiate`, `_debug_mark_dirty`.

---

## Inspection (read-only, no mutation)

| Command | Args | Returns |
|---|---|---|
| `get_tree` | — | `{scene_file, is_dirty, ready_state, root: {path, name, class, script, groups, owner_path, children[]}}` |
| `get_node_info` | `{node_path}` | `{path, class, script, groups, owner_path, property_names[], method_names[]}` |
| `get_property` | `{node_path, property_name}` | `{path, property, type, value}` (Variant-serialized) |
| `get_properties` | `{node_path, property_names[]}` | `{path, properties: {name: {type, value}}}` (batch read) |
| `list_scenes` | — | `{scenes[]}` — walks `res://` for `.tscn` |
| `list_resources` | — | `{resources[]}` — walks `res://` for `.tres` |
| `list_global_classes` | `{extends?}` | `{classes[{class, base, language, path, icon}]}` — **`extends` filter (P5-16)** walks user class base chain transitively; engine-class targets use `ClassDB.is_parent_class` |

### Phase 5 search (P5-04 + P5-05)

| Command | Args | Returns |
|---|---|---|
| `find_nodes` | `{in_group?, class?, class_inherits?, script_path?, name_pattern?, under_path?}` — ≥1 required | `{matches[paths], count}` sorted lexicographically |
| `find_resources` | `{class?, script_path?, path_prefix?}` — ≥1 filter required | `{matches[paths], count, scanned, warning?}` — scans `.tres` only |

`class_inherits` walks engine ClassDB + `Script.get_base_script()` chain + `ProjectSettings.get_global_class_list()` for user-class targets. `under_path` scopes walk to a subtree. `name_pattern` is a `String.match` glob. When `find_resources.scanned > 100`, response carries a `warning` field suggesting `path_prefix` scope.

### Phase 5 signal introspection (P5-07)

| Command | Args | Returns |
|---|---|---|
| `list_signals` | `{node_path}` | `{path, signals[{name, args[{name, type}], connections[{target_path, method, persist}]}]}` — sorted by name; scene-local connections only |

Non-Node targets and connections outside the scene root are filtered out (editor-time scene-local scope).

---

## Scene lifecycle + editing

| Command | Args | Returns / Notes |
|---|---|---|
| `open_scene` | `{path: "res://..."}` | `{path, scene_root, class}` — replaces current edited scene |
| `close_scene` | — | `{closed: true}` |
| `save_scene` | — | `{saved: bool}` — no-op when `!session_dirty`; post-save filesystem barrier |
| `save_scene_as` | `{path: "res://..."}` | `{saved: true, verified: true, path}` — disallows `..` segments |

### Mutators (flip session_dirty)

All mutators wrap via `_dispatch_mutation` — their success returns `dirty:true` internally (stripped from user-facing response).

| Command | Args | Notes |
|---|---|---|
| `create_node` | `{parent_path, class_name, name?}` | MANDATORY `set_owner(scene_root)` on the new node; returns `{path, class, owner_path}`. Engine/user classes only — for PackedScene instances use `instance_scene`. |
| `instance_scene` | `{parent_path, packed_scene_path, name?, editable_children=false}` | Loads the PackedScene at `packed_scene_path` (`.tscn`/`.fbx`/`.blend`/`.gltf`/etc.), instantiates, adds child under `parent_path`, sets owner=scene_root on the instance root only (sub-scene internal tree keeps its own ownership). Path-hygiene rejects `..` segments and non-`res://` paths. Returns `{created_path, owner_path, name, class, scene_file_path, descendant_count}`. Added P5.2 after create_node's class-only gap blocked a weapon-visual scaffolding use case in the horde-shooter smoke test. |
| `delete_node` | `{path}` | Rejects scene-root delete (INVALID_OPERATION) |
| `rename_node` | `{path, name}` | Reserved chars `. : @ / " %` → INVALID_NODE_NAME |
| `reparent` | `{path, new_parent_path}` | Cross-scene-boundary reparent reassigns owner (reports `owner_reassigned`) |
| `set_owner` | `{path, owner_path}` | Recovery command if owner goes stale |
| `attach_script` | `{path, script_path}` | Post-attach `owner_preserved:true` |
| `detach_script` | `{path}` | |
| `add_to_group` | `{path, group}` | Idempotent; `was_member:bool` |
| `remove_from_group` | `{path, group}` | Idempotent |
| `set_property` | `{node_path, property_name, value}` | Full 23-type Variant deserialize; enum `int` or `String` both accepted |
| `invoke_method` | `{node_path, method, args[], sub_resource_property?}` | Allowlist-gated (currently SceneReplicationConfig methods). **P5-20**: `sub_resource_property` re-targets to `node.<prop>` (must be a Resource); allowlist runs against the sub-resource class |

### Phase 5 new mutators (P5-08 + P5-14)

| Command | Args | Notes |
|---|---|---|
| `connect_signal` | `{source_path, signal_name, target_path, method_name}` | Scene-local only (autoload target → NODE_NOT_FOUND); hardcodes `Object.CONNECT_PERSIST` so connection serializes into `.tscn`; idempotent `was_already_connected:bool`; existence-only validation (no signature check) |
| `disconnect_signal` | same shape as connect | Idempotent `was_connected:bool` |
| `copy_node` | `{source_path, parent_path, new_name?, duplicate_signals=true, duplicate_groups=true, duplicate_scripts=true}` | Cycle check (source cannot be ancestor of parent); `_recursive_set_owner(clone, scene_root)` on all descendants; returns `{created_path, owner_path, source_path, descendant_count}` |

---

## Resource editing (Phase 3 + Phase 5 LRU)

| Command | Args | Notes |
|---|---|---|
| `open_resource` | `{path}` | CACHE_MODE_REPLACE; returns `stale_cache_detected`, `class_changed`, `cached_class_before_reload` |
| `get_resource_property` | `{path, property_name}` | Variant-serialized value |
| `set_resource_property` | `{path, property_name, value}` | Full 23-type deserialize; dirty in-memory (`save_resource` to persist) |
| `save_resource` | `{path}` | ResourceSaver + post-verify + FS barrier (mirrors P2-09 scene pattern) |
| `create_resource` | `{class_name, save_path, properties?}` | Instantiate → set props → save |

### Phase 5 LRU + lifecycle (P5-10 to P5-12)

| Command | Args | Notes |
|---|---|---|
| `close_resource` | `{path}` | `{closed, was_cached}` — removes single path from LRU |
| `flush_resource_cache` | — | `{flushed: true, count}` — clears map + order |
| `_debug_resource_cache_state` | — | `{size, max, paths_mru}` — MRU order, front=oldest |

`MAX_CACHE_SIZE=100`. Every `open_resource` / `_get_or_load` promotes on hit; eviction pops oldest (least-recently-touched).

---

## Batch (P5-02, keystone)

| Command | Args | Returns |
|---|---|---|
| `batch` | `{commands: [{cmd, args}, ...], stop_on_error=true, _deadline_ms?}` | Success: `{total, succeeded, failed, results[], duration_ms}`; failure (stop_on_error): `BATCH_STOPPED` with `{failed_index, inner_error, partial_results}` |

**Rules:**
- ≤1000 sub-commands (INVALID_VALUE on overflow).
- Nested `batch` rejected INVALID_VALUE.
- Sub-commands dispatch through `_route_command` (skip outer gate; gate was already checked for the outer batch).
- Outer `_deadline_ms` propagates unchanged into each sub-command's `args._deadline_ms`.
- Between sub-commands, batch checks `Time.get_ticks_msec() > outer_deadline` and returns a batch-level `TIMEOUT` on exceed.
- Each result in the returned `results[]` array is enriched with `index` (0-based) and `cmd` (echoed sub-cmd name).
- `partial_results` on BATCH_STOPPED INCLUDES the failing item (for structural parity).
- Measured throughput: **100 create_node in one batch ≈ 77× faster** than 100 sequential wrapper round-trips (observed 223 ms vs ~17 s).

---

## Error envelope — type catalog

| Type | Phase | Typical cause |
|---|---|---|
| `EDITOR_NOT_READY` | P1 | Non-diagnostic command before editor_idle |
| `PROJECT_NOT_OPEN` | P1 | ProjectSettings unpopulated (regression guard) |
| `EDITOR_SCANNING` | P1 | EditorFileSystem scanning; retry shortly |
| `SCENE_NOT_OPEN` | P1 | Scene-scoped command with no edited scene |
| `TIMEOUT` | P1 | `_deadline_ms` exceeded (walk commands, **batch overall cap**) |
| `INVALID_ENVELOPE` | P1 | Malformed JSON, missing seq/cmd |
| `UNKNOWN_COMMAND` | P1 | Unrecognized cmd name |
| `INVALID_VALUE` | P2 | Arg wrong type, path traversal (`..`), batch size > 1000, nested batch |
| `INVALID_OPERATION` | P2 | E.g. delete scene root |
| `INVALID_PARENT` | P2 | Parent missing / cycle (copy_node into descendant) |
| `INVALID_NODE_NAME` | P2 | Reserved chars in node name |
| `NODE_NOT_FOUND` | P2 | Path doesn't resolve under scene root |
| `PROPERTY_NOT_FOUND` | P2 | With Levenshtein `suggestions[]` |
| `OWNER_UNREACHABLE` | P2 | Owner reassignment requested to detached subtree |
| `SCRIPT_LOAD_FAILED` | P2 | Missing script file |
| `SCRIPT_COMPILE_ERROR` | P2 | Broken script |
| `SAVE_FAILED` | P2 | ResourceSaver returned err or post-verify failed |
| `OPERATION_BLOCKED` | P2 | Method not in `invoke_method` allowlist (also **sub_resource_property** allowlist against sub-class) |
| `UNSUPPORTED_TYPE` | P2 | Variant payload with unknown `__type` tag |
| `RESOURCE_NOT_FOUND` | P3 | `res://` path missing |
| `RESOURCE_LOAD_FAILED` | P3 | CACHE_MODE_REPLACE returned null |
| `CLASS_NOT_FOUND` | P2 | With Levenshtein `suggestions[]` |
| `CLASS_CHANGED` | P3 | On-disk class differs from cached class (ResourceLoader type-conditional identity) |
| `BATCH_STOPPED` | **P5** | Sub-command failed, stop_on_error=true; detail has `failed_index`, `inner_error`, `partial_results` |
| `SIGNAL_NOT_FOUND` | **P5** | `connect_signal`/`disconnect_signal` source has no such signal |
| `METHOD_NOT_FOUND` | **P5** | Target node has no such method; suggestions from `target.get_method_list()` |
| `INTERNAL` | any | Engine returned non-OK and cause isn't modeled above |

---

## Test coverage

| Suite | Count | Focus |
|---|---|---|
| `phase-1-inspection.sh` | 37 | Bootstrap, envelope validation, inspection, launch-timeout, stale-PID, cross-platform |
| `phase-2-scene-editing.sh` | 8 | 8-step happy path (create → rename → set_property → attach_script → group → save → reopen) |
| `phase-2-sad-path.sh` | **19** | All declared error types including **P5 BATCH_STOPPED, SIGNAL_NOT_FOUND, METHOD_NOT_FOUND** |
| `phase-2-canonicalize-gate.sh` | 8 | Filtered diff of round-tripped fixtures (P2-06 kill-switch) |
| `phase-3-resource-editing.sh` | 14 | Open / get / set / save / create_resource |
| `phase-4-stress.sh` | 7 | 100-mutation stress + canonical-diff post-stress |
| `phase-5-batch.sh` | 10 | Happy, bad-args, nested-reject, BATCH_STOPPED, continue-on-error, deadline, **77× throughput benchmark** |
| `phase-5-find.sh` | 9 | find_nodes filters, find_resources filters |
| `phase-5-signals.sh` | 10 | list_signals schema, connect/disconnect, CONNECT_PERSIST .tscn grep, idempotency, METHOD_NOT_FOUND suggestions |
| `phase-5-cache-lifecycle.sh` | 8 | LRU eviction order, MRU promotion, close, flush, reload |
| `phase-5-copy-node.sh` | 6 | Auto-rename, groups, cycle-reject, reopen-persist |
| `phase-5-misc.sh` | 7 | `extends` filter, rotation (>1MB → .1), sub_resource_property (+ negative cases) |
| `phase-5-canonicalize.sh` | 3 | P5-27 kill-switch: connect_signal, copy_node, sub_resource-invoke each ≤ threshold filtered-diff lines |
| `phase-5-instance-scene.sh` | 11 | **P5.2-01** instance_scene happy path + override name + 7 error paths + save/reopen persist |

**Total: 157 tests across 14 suites.** Every suite green on Windows 11 + Godot 4.6.2.stable.
