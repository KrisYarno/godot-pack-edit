# Future work — meaningful improvements

Post-ship analysis. Grounded in the stress-test findings + the
horde-shooter use case (the eventual consumer). Prioritized by
real utility, not feature-completeness theatre.

---

## Phase 5 shipped (2026-04-21)

All Tier 1 + 2 items and Tier 3.3 **SHIPPED** in Phase 5. See
`docs/phase-5-design.md` + `docs/phase-5-dev-plan.md` + the
`feat(phase-5-*)` commits on master for details.

| Item | Status | Shipped at |
|---|---|---|
| 1.1 batch | **SHIPPED** | commit 202e1d6 (P5-02) |
| 1.2 find_nodes + find_resources | **SHIPPED** | commit 58bb9ea (P5-04, P5-05) |
| 1.3 signal introspection | **SHIPPED** | commit 58bb9ea (P5-07, P5-08) |
| 1.4 LRU + close + flush | **SHIPPED** | commit 58bb9ea (P5-10, P5-11, P5-12) |
| 2.2 copy_node | **SHIPPED** | commit 58bb9ea (P5-14) |
| 2.3 list_global_classes extends filter | **SHIPPED** | commit 58bb9ea (P5-16) |
| 2.4 unsupported.jsonl rotation | **SHIPPED** | commit 58bb9ea (P5-18) |
| 3.3 SceneReplicationConfig sub-resource invocation | **SHIPPED** | commit 58bb9ea (P5-20) |

**Still deferred (Phase 6 candidates):** 2.1 diff_scene, 3.1 undo/redo,
3.2 Dictionary typed round-trip, 3.4 async commands.

---

## Tier 1 — High leverage (recommend doing)

### 1.1 Batch mutation command (`batch`) — SHIPPED (P5-02)
**Why:** stress test measured ~3 cmd/s wall-clock throughput. 100
mutations takes ~30s. Real horde-shooter scenarios ("scaffold a level
with 20 enemies, each with 5 property overrides") will be 100+
mutations. One-command batching would cut 95% of wrapper + channel
round-trip overhead.

**Shape:**
```json
{"cmd":"batch","args":{"commands":[
  {"cmd":"create_node","args":{...}},
  {"cmd":"set_property","args":{...}},
  ...
],"stop_on_error":true}}
```

Returns array of per-command results. Mutators aggregate into one
`session_dirty=true` flag, one save (if user calls save_scene after).

**Effort:** ~2h (dispatcher loop + per-command error aggregation).
**Impact:** massive speedup on batch-heavy Claude workflows.

### 1.2 `find_nodes` / `find_resources` (search) — SHIPPED (P5-04, P5-05)
**Why:** "apply speed=5 to every enemy" is a one-liner today only if
you know every enemy's path. Otherwise Claude walks the tree manually.
Adding a search command removes this friction.

**Shape:**
```json
{"cmd":"find_nodes","args":{
  "in_group":"enemies",          // optional
  "class":"CharacterBody3D",     // optional
  "script_path":"res://...",     // optional
  "name_pattern":"*_spawner"     // optional glob
}}
```

Returns array of matching paths.

**Effort:** ~1h.
**Impact:** makes scripted batch edits feasible without manual traversal.

### 1.3 Signal introspection (`list_signals`, `connect_signal`) — SHIPPED (P5-07, P5-08)
**Why:** Phase 1-3 don't touch signals at all. Horde-shooter's event
bus pattern (autoload + signal) is core architecture. Claude can't
currently wire up signals without editing .tscn text directly.

**Shape:**
```
list_signals {node_path}  → array of {name, args, connections[]}
connect_signal {from_path, signal_name, to_path, method_name}
disconnect_signal {...}
```

**Effort:** ~1.5h (EditorInterface + SceneTree APIs).
**Impact:** unlocks Claude scaffolding complete signal-driven scenes.

### 1.4 LRU eviction for `_loaded` resource cache — SHIPPED (P5-10, P5-11, P5-12)
**Why:** documented as carry-forward. Long sessions grow the dict
unbounded. Low-probability for sprint-loop usage (minutes), but
inevitable for any long-running Claude session editing a large
resource library.

**Shape:** add `_loaded_order: Array` (insertion order), evict oldest
when size > N (default 100). Also add `close_resource` command for
explicit release.

**Effort:** ~30min.
**Impact:** long-session safety; tiny effort.

## Tier 2 — Useful (do if time permits)

### 2.1 `diff_scene` / `diff_resource` (preview)
**Why:** Claude currently saves and hopes. A dry-run diff lets Claude
check "what would my set_property actually change on disk" before
committing. Boils down to: write to temp, canonicalize-diff, don't
persist.

**Shape:**
```
diff_scene {preview_only:true} → {lines_changed, diff_excerpt}
```

**Effort:** ~1.5h. Requires save-to-temp infrastructure.
**Impact:** reduces accidental commits of noisy/unwanted changes.

### 2.2 `copy_node` (subtree clone) — SHIPPED (P5-14)
**Why:** horde-shooter pattern: duplicate a template enemy node then
tweak properties. Currently: create_node N times + N set_property +
N add_to_group. One copy_node collapses that.

**Shape:**
```
copy_node {source_path, parent_path, name_suffix}
```

Duplicates the subtree; sets owner = scene_root recursively.

**Effort:** ~45min.
**Impact:** cuts 70% of node-creation commands for template-based flows.

### 2.3 `list_global_classes` filter by base class — SHIPPED (P5-16)
**Why:** currently returns all user + engine classes. "Show me every
class that extends Resource" or "every script that extends Enemy" is
common for Claude's "pick the right class_name" decision.

**Shape:**
```
list_global_classes {extends:"Resource"}
```

Filter via ClassDB.is_parent_class / global_class_list base field.

**Effort:** ~30min.
**Impact:** sharper instantiate-class decisions.

### 2.4 `unsupported_log_rotate` — SHIPPED (P5-18)
**Why:** documented carry-forward. `user://godot-pack-unsupported.jsonl`
grows unbounded. Fix: add a max-size guard (1MB default) that renames
to `.1` and starts fresh.

**Effort:** ~15min.
**Impact:** long-session disk safety.

## Tier 3 — Nice but defer

### 3.1 Undo/redo via `EditorInterface.get_editor_undo_redo()`
**Why:** mistakes happen. Currently the only undo is git. Wire up
EditorUndoRedoManager so `undo` and `redo` commands exist.

**Effort:** ~2h (the UndoRedoManager API is finicky, and mutators
would need to register their inverse ops — not always trivial,
e.g., for delete_node).
**Impact:** medium; git already covers 90% of this.
**Why defer:** complexity vs git. Revisit if users hit it.

### 3.2 Dictionary typed-key/value round-trip
**Why:** carry-forward Medium. Will bite `Dictionary[String, WeaponData]`
resource properties in horde-shooter. Round-trip loses type.

**Shape:** extend Dictionary tagged object with `key_type` and
`value_type`. Deserializer reconstructs typed Dictionary.

**Effort:** ~1h.
**Impact:** medium; only affects typed dicts specifically.
**Why defer:** works fine for untyped dicts. User can workaround with
individual properties for the foreseeable future.

### 3.3 SceneReplicationConfig sub-resource invocation — SHIPPED (P5-20)
**Why:** invoke_method's Phase 2 allowlist hints at this but Phase 2
can't resolve sub-resources from node_path. Users wanting to edit
replication_config programmatically currently use set_resource_property
(works) but can't call methods (blocked).

**Effort:** ~2h (needs sub-resource path resolver + another dispatch
case).
**Impact:** narrow; horde-shooter can use set_resource_property for
most of this.
**Why defer:** workaround exists.

### 3.4 Async commands (`await`-friendly)
**Why:** command dispatcher is synchronous. Long operations (e.g.,
full project re-scan) block all subsequent commands.

**Shape:** commands return `{ok:true, pending:true, task_id}`; new
`poll_task` command checks status.

**Effort:** ~3h (significant dispatcher refactor).
**Impact:** low for current command set; none exceed 500ms.
**Why defer:** premature. Revisit if long-running commands are added.

## Tier 4 — Testing infrastructure (recommend doing)

### 4.1 OWNER_UNREACHABLE explicit test
Add to `phase-2-sad-path.sh`: reparent a sub-instanced node under a
path where its owner isn't an ancestor, with `auto_reassign_owner=false`.

**Effort:** 15min.

### 4.2 SAVE_FAILED chaos test
Simulate filesystem permission denial (via temporarily chmod'd dir)
and confirm save_scene_as → SAVE_FAILED with correct detail.

**Effort:** 30min. Requires permission-manipulation in the test harness.

### 4.3 Long-session soak test
Run 1000 mixed commands over 20 minutes. Monitor:
- `_loaded` dict size
- `unsupported.jsonl` size
- editor memory (via OS commands)
- channel dir leftover files (orphaned .tmp / .processing)

**Effort:** 1h harness.

### 4.4 Concurrent-wrapper race test
Launch 2 wrappers against the same plugin simultaneously. Confirm
flock serializes correctly without dropped commands.

**Effort:** 45min.

## Recommended near-term ordering

If we decide to do any of this, the ordering by impact × effort:

1. **Batch command (1.1)** — biggest speedup, high leverage
2. **find_nodes (1.2)** — unlocks whole class of Claude workflows
3. **LRU cache (1.4)** — tiny effort, long-session safety
4. **Signal introspection (1.3)** — unlocks signal-driven scaffolding
5. **copy_node (2.2)** — cuts template-node churn
6. **Unsupported log rotate (2.4)** — 15min safety net
7. **Testing infrastructure (4.1–4.4)** — production hardening

Tier 3 can wait until there's real demand.

## What the stress test revealed about the shipped design

- **Canonicalization invariant is strong**: 0-line diff after 200
  mutations + 50 failures + resource mass-edit. The P2-06 gate was
  not an artifact of small test data; it holds under load.
- **Dispatcher is sane under error storm**: 50 deliberate failures
  didn't corrupt state. `_debug_mark_dirty` + `get_tree` afterwards
  returned correctly.
- **Wrapper round-trip is the bottleneck, not the plugin**: 3 cmd/s
  wall-clock implies ~300ms per command, dominated by wrapper fork
  + flock + 50ms plugin poll. Plugin dispatch itself is sub-ms. Batch
  command (1.1) is the right fix.
- **`_loaded` resource cache didn't crash or leak within test scale**
  (4 resources × 2 ops = 8 entries). Confirming unbounded growth is
  a theoretical concern, not observed. LRU (1.4) is defensive, not urgent.
