# Phase 5 design — batching, search, signals, cache lifecycle

Extends the v2.4 design spec with Tier 1+2+3 features from
`docs/future-work.md`. Targets the horde-shooter's real workflows:
level scaffolding (many nodes), "apply to all enemies" batch edits,
signal-driven event buses, and long-session resource editing.

**Decision summary:**

| Tier | Feature | Ship in Phase 5? | Rationale |
|---|---|---|---|
| 1.1 | `batch` command | **YES** | Unblocks 100+ cmd scripts (3 cmd/s → ~50 cmd/s est.) |
| 1.2 | `find_nodes` + `find_resources` | **YES** | Unlocks "apply-to-all-X" workflows |
| 1.3 | Signal introspection | **YES** | Event bus pattern core to horde-shooter |
| 1.4 | LRU + `close_resource` + `flush_resource_cache` | **YES** | Long-session safety |
| 2.2 | `copy_node` | **YES** | Cuts 70% of template-node churn |
| 2.3 | `list_global_classes` filter | **YES** | 30min effort, sharpens instantiate decisions |
| 2.4 | `unsupported.jsonl` rotation | **YES** | Long-session disk safety |
| 3.3 | SceneReplicationConfig sub-resource invocation | **YES** | Horde-shooter MP needs this |
| 2.1 | `diff_scene` preview | **DEFER** | Complex; requires GDScript diff impl; low-ROI v1 |
| 3.2 | Dictionary typed-key/value hints | **DEFER** | Needs runtime-typed-dict research |
| 3.1 | Undo/redo | **SKIP** | Git covers it; 4-6h refactor cost too high |
| 3.4 | Async commands | **SKIP** | Premature; no current command >500ms |

Phase 5 scope: 8 features. Estimate 12-15 hours.

---

## §1. Global design principles for Phase 5

Before diving per-feature, three invariants apply to all new commands:

### §1.1 Additive to the v2.4 envelope
Response shape stays `{ok, result?, error?, duration_ms, seq, ts}`. New
commands add to the `result` fields; none mutate the envelope shape.
Callers can upgrade incrementally.

### §1.2 Dirty-flag honored via `_dispatch_mutation`
Any new mutator returns `{ok, result, dirty: true}`. Dispatcher strips
`dirty` before user sees it; `session_dirty` flips correctly. Readers
return without `dirty`. Batch aggregates implicitly via per-sub-cmd
routing.

### §1.3 Stay allowlist-only — no generic `eval`
New commands that take class/method/path names validate against known
sets (ClassDB, get_property_list, allowlist). No free-text code
execution paths.

---

## §2. `batch` — the single biggest leverage win

### Problem
Stress test: 100 mutations in 53s wall-clock. Wrapper overhead
(fork + flock + 50ms plugin poll) dominates; plugin dispatch is sub-ms.
Horde-shooter workflows: "scaffold a level with 20 enemies × 5 properties
each" = 120+ mutations = 40s. Unacceptable friction.

### API
```json
{"cmd": "batch", "args": {
  "commands": [
    {"cmd": "create_node", "args": {...}},
    {"cmd": "set_property", "args": {...}},
    ...
  ],
  "stop_on_error": true
}}
```

**Fields:**
- `commands` (required, Array): sub-commands, each a full `{cmd, args}`.
- `stop_on_error` (default `true`): break at first failure vs continue.

**Response (success):**
```json
{"ok": true, "result": {
  "total": 100,
  "succeeded": 100,
  "failed": 0,
  "results": [{"ok": true, "result": {...}}, ...],
  "duration_ms": 847
}}
```

**Response (stop_on_error=true, sub-command fails at index N):**
```json
{"ok": false, "error": {
  "type": "BATCH_STOPPED",
  "message": "sub-command 3 failed: NODE_NOT_FOUND",
  "detail": {
    "failed_index": 3,
    "inner_error": {"type": "NODE_NOT_FOUND", ...},
    "partial_results": [{...0..2 results...}]
  }
}}
```

### Implementation
```gdscript
func _cmd_batch(args: Dictionary) -> Dictionary:
    var cmds = args.get("commands", [])
    if typeof(cmds) != TYPE_ARRAY:
        return _err("INVALID_VALUE", "commands (Array) required")
    if cmds.size() == 0:
        return _err("INVALID_VALUE", "commands array cannot be empty")
    if cmds.size() > MAX_BATCH_SIZE:  # 1000
        return _err("INVALID_VALUE", "batch size exceeds %d" % MAX_BATCH_SIZE)
    var stop_on_error = bool(args.get("stop_on_error", true))
    var start = Time.get_ticks_msec()
    var results: Array = []
    var succeeded = 0
    var failed = 0
    for i in range(cmds.size()):
        var sub = cmds[i]
        if typeof(sub) != TYPE_DICTIONARY:
            # Malformed: record error, decide continue/stop
            results.append(_err("INVALID_VALUE", "sub-command must be object"))
            failed += 1
            if stop_on_error:
                return _batch_stopped(i, results[i], results)
            continue
        var sub_cmd = str(sub.get("cmd", ""))
        # Reject nested batch — simplifies error aggregation
        if sub_cmd == "batch":
            if stop_on_error:
                return _batch_stopped(i,
                    _err("INVALID_VALUE", "nested batch not allowed"),
                    results)
            results.append(_err("INVALID_VALUE", "nested batch not allowed"))
            failed += 1
            continue
        var sub_args = sub.get("args", {})
        var r = _dispatch_command(sub_cmd, sub_args)
        results.append(r)
        if r.get("ok", false):
            succeeded += 1
        else:
            failed += 1
            if stop_on_error:
                return _batch_stopped(i, r, results)
    return {"ok": true, "result": {
        "total": cmds.size(),
        "succeeded": succeeded,
        "failed": failed,
        "results": results,
        "duration_ms": Time.get_ticks_msec() - start,
    }}
```

### Edge cases + risks (codex-reviewed)
- **Nested batch rejected** (INVALID_VALUE). Prevents recursion surprises.
- **`launch` in batch**: NOT reachable. `launch` is a wrapper-side CLI
  verb, not a plugin dispatch case. Sub-commands only reach plugin
  dispatcher; `launch` attempt → UNKNOWN_COMMAND.
- **`quit` in middle of batch**: plugin's `_cmd_quit` uses
  `call_deferred("quit")`, so the dispatcher RETURNS before quitting.
  The batch loop sees ok=true and CONTINUES processing subsequent
  commands. The editor then quits on the next frame, causing later
  sub-commands to complete OR be interrupted depending on timing.
  Document: "quit inside a batch is a footgun — place quit as a
  SEPARATE command after the batch, not inside."
- **`save_scene_as` inside batch**: bypasses `_dispatch_mutation`, so
  dirty-flag semantics don't apply. save_scene_as always saves
  regardless. Fine; documented.
- **Mutation + read in same batch**: sync dispatcher means reads after
  mutations see the mutation. No await needed (validated by stress
  test).
- **1000-cmd cap**: safety + response-size control. 5000+ would bloat
  result.json. Users chunk larger jobs into multiple batches.
- **Per-sub-command result enrichment**: each result in the
  `results[]` array includes `index` (0-based position in input) and
  `cmd` (echo the sub-command name) for robust caller parsing.
  Without these, partial_results vs position ambiguity breaks on
  errors.
- **Deadline propagation**: outer batch command's `_deadline_ms` (if
  provided) is divided equally and injected into each sub-command's
  args before dispatch. Prevents runaway batches from exceeding the
  channel's 10s soft timeout.
- **Dirty flag**: each mutator in batch flips session_dirty via
  `_dispatch_mutation` routing. Readers, save_scene, save_scene_as do
  not route through _dispatch_mutation — they manage their own state.
- **`_batch_stopped` helper**:
  ```gdscript
  func _batch_stopped(failed_index: int, inner_error: Dictionary,
      partial: Array) -> Dictionary:
      return {"ok": false, "error": {
          "type": "BATCH_STOPPED",
          "message": "sub-command %d failed: %s" % [
              failed_index, inner_error.get("error", {}).get("type", "?")],
          "detail": {
              "failed_index": failed_index,
              "inner_error": inner_error.get("error", {}),
              "partial_results": partial,
          },
      }}
  ```
  `partial_results` INCLUDES the failing sub-command's result (so
  callers see the exact error structure). `results` for success case
  includes ALL items in order.

### Test plan (phase-5-batch.sh)
1. 5-command happy batch → total=5, succeeded=5
2. Empty commands → INVALID_VALUE
3. Non-array commands → INVALID_VALUE
4. 1001-element batch → INVALID_VALUE
5. stop_on_error=true with failure at index 2 → ok=false, failed_index=2, partial_results has 2 items
6. stop_on_error=false with 2 failures in 5 → ok=true, succeeded=3, failed=2
7. Nested batch (batch-in-batch) → INVALID_VALUE
8. Post-batch save: 20 create_node + save_scene → reopen shows all 20
9. Throughput: 100 create_node in single batch vs 100 sequential — batch should be >10× faster

### Effort: 2h

---

## §3. `find_nodes` + `find_resources` — tree + filesystem search

### Problem
"Get all enemies" currently requires walking the tree manually.
Common horde-shooter need: filter by group, by class, by script.

### `find_nodes` API
```json
{"cmd": "find_nodes", "args": {
  "in_group": "enemies",             // optional
  "class": "CharacterBody3D",        // optional — exact get_class() match
  "class_inherits": "Enemy",         // optional — IS-A (engine OR user class)
  "script_path": "res://scripts/enemy.gd",  // optional — exact
  "name_pattern": "*_spawner"        // optional — glob via String.match
}}
```

At least one filter required — returning all nodes by default is a DoS
foot-gun and unhelpful anyway.

**Response:**
```json
{"ok": true, "result": {
  "matches": ["/root/Root/Enemy1", "/root/Root/Enemy2"],
  "count": 2
}}
```

### Implementation
```gdscript
static func find_nodes(args: Dictionary) -> Dictionary:
    var in_group = str(args.get("in_group", ""))
    var class_ = str(args.get("class", ""))
    var class_inherits = str(args.get("class_inherits", ""))
    var script_path = str(args.get("script_path", ""))
    var name_pattern = str(args.get("name_pattern", ""))
    var any_filter = in_group != "" or class_ != "" or class_inherits != "" \
                  or script_path != "" or name_pattern != ""
    if not any_filter:
        return _err("INVALID_VALUE",
            "at least one filter required (returning all nodes disallowed)")
    var scene_root = EditorInterface.get_edited_scene_root()
    if scene_root == null:
        return _err("SCENE_NOT_OPEN", "no scene open")
    var matches: Array = []
    _walk_collect(scene_root, scene_root, in_group, class_, class_inherits,
        script_path, name_pattern, matches)
    return {"ok": true, "result": {"matches": matches, "count": matches.size()}}

static func _walk_collect(node, root, in_group, cls, inh, spath, npat, acc):
    if _node_matches(node, in_group, cls, inh, spath, npat):
        acc.append(_node_path(node, root))
    for child in node.get_children():
        _walk_collect(child, root, in_group, cls, inh, spath, npat, acc)

static func _node_matches(node, in_group, cls, inh, spath, npat) -> bool:
    if in_group != "" and not node.is_in_group(in_group):
        return false
    if cls != "" and node.get_class() != cls:
        return false
    if inh != "" and not _inherits_from(node, inh):
        return false
    if spath != "":
        var s = node.get_script()
        if s == null or s.resource_path != spath:
            return false
    if npat != "" and not str(node.name).match(npat):
        return false
    return true

static func _inherits_from(node, target_class: String) -> bool:
    # Engine: ClassDB.is_parent_class
    if ClassDB.is_parent_class(node.get_class(), target_class):
        return true
    # User class: walk script chain
    var s = node.get_script()
    while s != null:
        if _script_matches_class_name(s, target_class):
            return true
        s = s.get_base_script()
    return false

# Helper: resolve user class_name → script resource path and compare
static func _script_matches_class_name(script: Script, class_name_str: String) -> bool:
    for cls in ProjectSettings.get_global_class_list():
        if cls.get("class", "") == class_name_str:
            return script.resource_path == cls.get("path", "")
    return false
```

### `find_resources` API
Walks filesystem via `list_resources` pattern; applies class/script filter.

```json
{"cmd": "find_resources", "args": {
  "class": "Resource",                // optional
  "script_path": "res://...",         // optional
  "path_prefix": "res://resources/"   // optional — bounds the walk
}}
```

Class filter requires loading each resource to check class. Expensive
for large projects. `path_prefix` bounds the walk; default to `res://`.

At least one filter required (same DoS reasoning).

### Edge cases
- No matches: empty array, ok=true.
- Walk timeout: reuse `_deadline_ms` cooperative check from P1-09.
- Pattern malformed: `String.match` handles gracefully; invalid patterns return no matches.

### `under_path` scope limiter (codex recommendation)
Add `under_path` to find_nodes args. When provided, walk only the
subtree rooted at that path. Massively cheaper on large scenes.
Default: walk full scene. `under_path` must resolve; else
NODE_NOT_FOUND.

### `find_resources` class-filter caveat (codex)
For user classes (e.g. `class=WeaponData`), `Resource.get_class()`
returns the ENGINE base class ("Resource"), not the user class name.
Must compare `res.get_script().resource_path` against the user
class's script path (via `ProjectSettings.get_global_class_list`).
The implementation iterates filesystem resources, loads each, checks
both `get_class()` (for engine target) and `get_script().resource_path`
(for user target).

**Cost note**: loading every .tres to check class is expensive.
`path_prefix` should default to `res://` but callers scoping via
prefix cut the walk significantly. Large projects: expect seconds.

### Test plan (phase-5-find.sh)
1. `find_nodes in_group=enemies` on with_groups.tscn → [Enemy1, Enemy2]
2. `find_nodes class=Node3D` on simple_hierarchy.tscn → ONLY exact
   Node3D instances (not CharacterBody3D/MeshInstance3D subclasses).
   `class_inherits=Node3D` returns the subclass matches.
3. `find_nodes class_inherits=Resource` → 0 (resources aren't in scene tree)
4. `find_nodes name_pattern=Enemy*` → glob works
5. `find_nodes` with no filter → INVALID_VALUE
6. `find_nodes under_path=/root/Root/Player` → only Player's subtree walked
7. `find_resources class=Resource` under res://resources → 5+ matches
8. `find_resources class=WeaponData` → uses script_path check; finds
   weapon_ak.tres + weapon_shotgun.tres (both scripted with WeaponData)
9. `find_resources` with `_deadline_ms=100` on large res:// → TIMEOUT

### Effort: 1.5-2h

---

## §4. Signal introspection — `list_signals`, `connect_signal`, `disconnect_signal`

### Problem
Signals are Godot's event-bus primitive. Horde-shooter pattern: autoload
+ signals (e.g., `GameEvents.enemy_killed`). Claude can't currently wire
up signals without hand-editing .tscn text.

### Scope: scene-local connections only
**Target nodes must live in the current edited scene's tree.** Godot's
serialized signal connections are scene-local by design; cross-scene
and autoload targets cannot be persisted in a `.tscn`. Event-bus
patterns (e.g., `GameEvents.enemy_killed`) use CODE-level signals at
runtime, not serialized connections — outside this skill's surface.

`target_path` must resolve via `_resolve_node` under the current
edited scene root. Targets under `/root/<AutoloadName>` → NODE_NOT_FOUND.

### Critical invariant: `Object.CONNECT_PERSIST`
For a connection to serialize into the `.tscn`, must pass
`Object.CONNECT_PERSIST` flag (value 2). Omitting this → connection
works at runtime but vanishes on save. All `connect_signal` calls
hardcode this flag — no caller opt-out.

### `list_signals` API
```json
{"cmd": "list_signals", "args": {"node_path": "/root/Root/Player"}}
```

**Response:**
```json
{"ok": true, "result": {
  "path": "/root/Root/Player",
  "signals": [
    {
      "name": "health_changed",
      "args": [
        {"name": "new_health", "type": "int"},
        {"name": "old_health", "type": "int"}
      ],
      "connections": [
        {
          "target_path": "/root/Root/UI",
          "method": "_on_player_health_changed",
          "persist": true
        }
      ]
    },
    {"name": "ready", "args": [], "connections": []},
    ...
  ]
}}
```

### `connect_signal` API
```json
{"cmd": "connect_signal", "args": {
  "source_path": "/root/Root/Player",
  "signal_name": "health_changed",
  "target_path": "/root/Root/UI",
  "method_name": "_on_player_health_changed"
}}
```

**Response (success):**
```json
{"ok": true, "result": {
  "connected": true,
  "was_already_connected": false
}}
```

### `disconnect_signal` API
```json
{"cmd": "disconnect_signal", "args": {
  "source_path": "...",
  "signal_name": "...",
  "target_path": "...",
  "method_name": "..."
}}
```

Idempotent: disconnecting a non-connection returns `ok=true,
was_connected=false`.

### Implementation
```gdscript
static func list_signals(args):
    var path = str(args.get("node_path", ""))
    # ... validate, resolve
    var signals = []
    for sig in node.get_signal_list():
        var name = sig.get("name", "")
        var out = {"name": name, "args": [], "connections": []}
        for arg in sig.get("args", []):
            out.args.append({
                "name": arg.get("name", ""),
                "type": _type_name(arg.get("type", 0)),
            })
        for conn in node.get_signal_connection_list(name):
            var callable = conn.get("callable")
            var target = callable.get_object() if callable != null else null
            if target != null and target is Node:
                out.connections.append({
                    "target_path": _node_path(target, scene_root),
                    "method": callable.get_method(),
                    "persist": bool(conn.get("flags", 0) & CONNECT_PERSIST),
                })
        signals.append(out)
    return {"ok": true, "result": {"path": path, "signals": signals}}

static func connect_signal(args):
    # ... resolve source + target
    # Validate signal exists on source
    if not source.has_signal(signal_name):
        return _err("SIGNAL_NOT_FOUND", ...)
    # Validate method exists on target
    if not target.has_method(method_name):
        # get_method_list() returns Array[Dictionary] with "name" keys;
        # extract properly (codex M1: m.name on Dictionary is wrong).
        var method_names: Array = []
        for m in target.get_method_list():
            method_names.append(m.get("name", ""))
        return _err("METHOD_NOT_FOUND", "method not found on target",
            {"target_path": target_path, "method": method_name,
                "suggestions": Suggester.suggest(method_name, method_names)})
    var callable = Callable(target, method_name)
    # Check already connected
    var already = source.is_connected(signal_name, callable)
    if already:
        return {"ok": true, "result": {
            "connected": true, "was_already_connected": true,
        }, "dirty": false}
    # NOTE: Object.CONNECT_PERSIST, not bare CONNECT_PERSIST
    var err = source.connect(signal_name, callable, Object.CONNECT_PERSIST)
    if err != OK:
        return _err("INTERNAL", "connect returned err=%d" % err, {...})
    return {"ok": true, "result": {
        "connected": true, "was_already_connected": false,
    }, "dirty": true}
```

### New error types
- `SIGNAL_NOT_FOUND` — signal name doesn't exist on source
- `METHOD_NOT_FOUND` — method name doesn't exist on target (with suggestions)

### Edge cases
- Source == target (self-connection): allowed.
- Signal with args mismatch: Godot enforces at call-time; connection itself succeeds with any method.
- Multiple connections between same source/signal and target/method: Godot rejects by default. We surface `was_already_connected=true`.

### Fixture prerequisite
**`test-fixture/scenes/with_signals.tscn` currently has no receiver
methods or connections** (codex verified). Phase 5 first adds:
- A new script `test-fixture/scripts/signal_receiver.gd` with at
  least two methods (`_on_ready`, `_on_health_changed(new, old)`).
- A pre-saved `.tscn` fixture with TWO nodes: one as connection
  source (Node3D with ready signal), one as target (Node with
  signal_receiver.gd attached).

Without this fixture step, the integration tests can't pass.

### Test plan (phase-5-signals.sh)
1. `list_signals` on Node3D → has "ready", "tree_entered", etc.
2. Create scene with two nodes (source = Node3D "A", target = Node "B"
   with signal_receiver.gd). `connect_signal` A.ready → B._on_ready → ok=true
3. Save scene, grep .tscn for `[connection signal="ready"`
4. Close + reopen, `list_signals` shows persisted connection w/ persist=true
5. Duplicate connect → was_already_connected=true, dirty=false
6. Disconnect existing → was_connected=true
7. Disconnect non-connection → was_connected=false (idempotent, dirty=false)
8. Connect to non-existent method → METHOD_NOT_FOUND with suggestions
   (from target.get_method_list() via m.get("name"))
9. Connect with non-existent signal → SIGNAL_NOT_FOUND
10. Connect to autoload target (e.g. /root/GameEvents) → NODE_NOT_FOUND
    (autoload not under edited_scene_root, by design)

### Effort: 2h + 30min fixture prep

---

## §5. LRU + `close_resource` + `flush_resource_cache`

### Problem
`_loaded: Dictionary` in resource.gd holds strong refs forever.
Long-session workflows (20+ resources opened) leak.

### Strategy
- Static LRU cache with MAX_CACHE_SIZE (default 100)
- Open or create pushes to MRU end; oldest evicted when cap exceeded
- Explicit `close_resource(path)` for early release
- Explicit `flush_resource_cache()` to wipe

### API
```json
{"cmd": "close_resource", "args": {"path": "res://..."}}
  → {"result": {"closed": true, "was_cached": true}}

{"cmd": "flush_resource_cache", "args": {}}
  → {"result": {"flushed": true, "count": 42}}

{"cmd": "_debug_resource_cache_state", "args": {}}  // debug probe for tests
  → {"result": {"size": 15, "max": 100, "paths_mru": [...]}}
```

### Implementation
```gdscript
static var _loaded: Dictionary = {}
static var _loaded_order: Array = []  # MRU order (front=oldest, back=newest)
const MAX_CACHE_SIZE := 100

static func _cache_touch(path: String, res: Resource) -> void:
    if _loaded.has(path):
        _loaded_order.erase(path)
    _loaded[path] = res
    _loaded_order.append(path)
    while _loaded_order.size() > MAX_CACHE_SIZE:
        var oldest = _loaded_order.pop_front()
        _loaded.erase(oldest)

static func _get_or_load(path: String) -> Resource:
    if _loaded.has(path):
        # Hit — promote to MRU
        _loaded_order.erase(path)
        _loaded_order.append(path)
        return _loaded[path]
    var r = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
    if r != null:
        _cache_touch(path, r)
    return r

static func close_resource(args):
    var path = str(args.get("path", ""))
    if path == "":
        return _err("INVALID_VALUE", "path required")
    var was = _loaded.has(path)
    _loaded.erase(path)
    _loaded_order.erase(path)
    return {"ok": true, "result": {"closed": true, "was_cached": was}}

static func flush_resource_cache(_args):
    var n = _loaded.size()
    _loaded.clear()
    _loaded_order.clear()
    return {"ok": true, "result": {"flushed": true, "count": n}}
```

### Test plan (phase-5-cache-lifecycle.sh)
1. Open 5 resources → cache size 5
2. Close one → cache size 4, was_cached=true
3. Close unknown → was_cached=false, still ok
4. Flush → count=4, then 0
5. Open 150 (synthetic) → cache size == 100 (LRU eviction)
6. Oldest path evicted is the first one opened
7. After eviction, `get_resource_property` on evicted path reloads from disk (no error)
8. MRU promotion: open A, B, C; access A; close B; cache has [C, A] (A promoted)

### Effort: 1-1.5h

---

## §6. `copy_node` — subtree clone

### Problem
Duplicate template enemy + tweak = N commands today. One copy_node.

### API
```json
{"cmd": "copy_node", "args": {
  "source_path": "/root/Root/TemplateEnemy",
  "parent_path": "/root/Root",
  "new_name": "Enemy_2",              // optional
  "duplicate_signals": true,          // default true
  "duplicate_groups": true,           // default true
  "duplicate_scripts": true           // default true
}}
```

### Implementation
```gdscript
static func copy_node(args):
    var source_path = str(args.get("source_path", ""))
    var parent_path = str(args.get("parent_path", ""))
    # ... validate, resolve
    if source == scene_root:
        return _err("INVALID_OPERATION", "cannot duplicate scene root")
    # Cycle check: source must not be ancestor of parent
    var walker = new_parent
    while walker != null:
        if walker == source:
            return _err("INVALID_PARENT", "cannot duplicate into own descendant")
        walker = walker.get_parent()
    # Flags
    var flags = 0
    if bool(args.get("duplicate_signals", true)):
        flags |= Node.DUPLICATE_SIGNALS
    if bool(args.get("duplicate_groups", true)):
        flags |= Node.DUPLICATE_GROUPS
    if bool(args.get("duplicate_scripts", true)):
        flags |= Node.DUPLICATE_SCRIPTS
    var clone = source.duplicate(flags)
    if new_name != "":
        if _has_reserved_chars(new_name):
            clone.queue_free()
            return _err("INVALID_NODE_NAME", ...)
        clone.name = new_name
    new_parent.add_child(clone)
    # MANDATORY: recursively reset owner on clone + all descendants
    _recursive_set_owner(clone, scene_root)
    return {"ok": true, "result": {
        "created_path": _node_path(clone, scene_root),
        "owner_path": _node_path(scene_root, scene_root),
        "source_path": source_path,
        "child_count": _count_descendants(clone),
    }, "dirty": true}

static func _recursive_set_owner(node: Node, owner: Node) -> void:
    node.owner = owner
    for child in node.get_children():
        _recursive_set_owner(child, owner)
```

### Edge cases
- source == scene_root → INVALID_OPERATION
- source is ancestor of parent → INVALID_PARENT
- new_name has reserved chars → INVALID_NODE_NAME
- Godot auto-renames on collision (Enemy → Enemy2) unless new_name overrides

### Test plan (phase-5-copy-node.sh)
1. Copy Player under Root → Player2 auto-named
2. Verify all descendants have owner == scene_root
3. Copy node with script → clone has same script
4. Copy node in 2 groups → clone in 2 groups
5. `new_name="Bad/Name"` → INVALID_NODE_NAME
6. Save + reopen → clone + children persist
7. Cycle rejection: copy Root under Root/Player → INVALID_PARENT

### Effort: 1-1.5h

---

## §7. `list_global_classes` — `extends` filter

### Problem
"Show me every WeaponData subclass" — walking all classes today.

### API
Extend existing:
```json
{"cmd": "list_global_classes", "args": {"extends": "Resource"}}
```

Filter applies to user classes only. Engine classes not in output.
(Engine class enumeration would be scope creep; users know the engine
tree.)

### Implementation
For each user class in `ProjectSettings.get_global_class_list()`, walk
the `base` chain (base is a class name). If any ancestor == extends
target → include.

For engine-class `extends` targets ("Resource", "Node"): check each
user class's base chain against `ClassDB.is_parent_class`.

### Test plan
- `extends=Resource` → WeaponData, EnemyData in fixture
- `extends=Node3D` → empty (no user subclasses in fixture)
- `extends=""` or absent → all classes (current behavior)

### Effort: 30min

---

## §8. `unsupported.jsonl` rotation

### Problem
Append-only log grows. 1MB cap with single-rotation.

### Implementation (codex: prefer `DirAccess.open("user://")` on Windows)
`rename_absolute("user://...")` is unreliable on Windows per codex;
resolve `user://` to a concrete path via `ProjectSettings.globalize_path`
and manipulate via `DirAccess.open("user://")`.

```gdscript
var log_path = "user://godot-pack-unsupported.jsonl"
var rotated_path = "user://godot-pack-unsupported.jsonl.1"
var fa = FileAccess.open(log_path, FileAccess.READ)
var size = fa.get_length() if fa != null else 0
if fa != null: fa.close()
if size > MAX_LOG_SIZE:  # 1_000_000 bytes
    var d = DirAccess.open("user://")
    if d != null:
        if d.file_exists("godot-pack-unsupported.jsonl.1"):
            d.remove("godot-pack-unsupported.jsonl.1")
        d.rename("godot-pack-unsupported.jsonl",
                 "godot-pack-unsupported.jsonl.1")
```

Swallow rotation failures (file lock, permission) — log the entry
anyway if possible.

### Test plan
- Synthetic: create a 1.1MB log file, call blocked invoke_method
  → .1 exists, main file smaller

### Effort: 30min

---

## §9. `invoke_method` extension — sub_resource_property

### Problem
invoke_method only works on Nodes. SceneReplicationConfig is a
Resource (sub-resource of MultiplayerSynchronizer.replication_config).
Can't call its methods.

### API extension
```json
{"cmd": "invoke_method", "args": {
  "node_path": "/root/Root/Sync",
  "sub_resource_property": "replication_config",  // NEW, optional
  "method": "add_property",
  "args": [{"__type": "NodePath", "path": "."}]
}}
```

When `sub_resource_property` provided, target = `node[property_name]`.
Must be a Resource (validated). Allowlist check runs against the
sub-resource's class (SceneReplicationConfig in this case).

### Implementation (delta from current)
```gdscript
# After resolving node:
var target = node
var target_class = node.get_class()
var sub_prop = str(args.get("sub_resource_property", ""))
if sub_prop != "":
    if not _node_has_property(node, sub_prop):
        return _err("PROPERTY_NOT_FOUND",
            "sub_resource_property not found: %s" % sub_prop, ...)
    var sub = node.get(sub_prop)
    if sub == null or not (sub is Resource):
        return _err("INVALID_VALUE",
            "%s is not a Resource sub-property" % sub_prop, ...)
    target = sub
    target_class = sub.get_class()
# Rest of dispatch uses target + target_class
# Deprecated-method check + allowlist check now run against target_class.
```

### Test plan (phase-5-invoke-subresource.sh)
- open with_replication.tscn
- `invoke_method` on Sync with sub_resource_property=replication_config,
  method=add_property, args=[NodePath(".:scale")] → ok=true
- Save + reopen → .tscn shows the new property entry in SceneReplicationConfig

### Effort: 1h

---

## §10. Open questions — RESOLVED after codex review

1. **Batch rollback**: **DEFER**. Requires every mutator to record
   inverse ops. Substantial refactor (4-6h). Users can checkpoint
   via `save_scene` before risky batches.

2. **Batch size cap 1000**: **KEEP**. 5000 bloats result.json;
   timeout risk grows. Users chunk larger jobs.

3. **`under_path` scope limiter**: **ADD NOW**. Saves significant
   walk time on large scenes. Spec'd in §3.

4. **Extra signal flags (ONE_SHOT, DEFERRED)**: **NO**. Editor-time
   connections are persistent by design. Hardcode `Object.CONNECT_PERSIST`.

5. **Implicit cache invalidation**: **NO for v5**. Explicit
   `open_resource` with CACHE_MODE_REPLACE covers the use case.
   `resources_reimported` signal hook adds complexity without
   clear user demand.

6. **copy_node auto-rename depth**: document only. Always return
   the actual `created_path` with Godot's disambiguated name.

7. **Error type naming**: **KEEP** `BATCH_STOPPED`,
   **KEEP** `SIGNAL_NOT_FOUND` separate from PROPERTY_NOT_FOUND.
   They serve different semantic spaces (signals vs properties are
   distinct in Godot's object model).

8. **Sub-resource invocation allowlist**: **STAY STRICT**. Only
   SceneReplicationConfig methods for v1. Node-level
   `add_visibility_filter` etc. is a Phase 6 decision; widening the
   allowlist deserves its own design cycle.

---

## §11. Summary — post codex review

Phase 5 ships 8 features on ~12-16 hours of effort (was 12-15, +30m
for signal fixture prep + +1h for `find_resources` script_path
handling). Canonicalization gate stays invariant. All features
additive to v2.4 envelope. No breaking API changes.

**Codex review verified:** Godot 4.6 APIs correct (`ClassDB`,
`Object.CONNECT_PERSIST`, `Script.get_base_script`, `Node.duplicate`,
`Resource.get()` returning live reference for sub-resource access).

**Codex corrections applied:**
- `_batch_stopped` helper fully defined (was handwaved)
- `partial_results` consistency fixed (always includes the failing item)
- `m.name` → `m.get("name", "")` in signal suggestion builder
- Autoload scope clarified: `connect_signal` is scene-local by design
- find_nodes test expectations fixed (exact-class semantics)
- find_resources gets user-class script_path handling
- log rotation uses `DirAccess.open("user://")` + relative rename
  instead of `rename_absolute`
- Batch sub-results include `index` + `cmd` per item
- Outer `_deadline_ms` propagates to sub-commands proportionally
- `with_signals.tscn` fixture needs receiver script before tests work

Deferred to Phase 6: diff_scene (GDScript diff impl complexity),
Dictionary typed round-trip (runtime typed-dict construction research),
undo/redo (4-6h refactor with git covering 90% of use cases), async
commands (premature).

Next: detailed dev plan (WIs + estimates + dependencies + tests),
reviewed by Opus sub-agent + codex before implementation starts.
