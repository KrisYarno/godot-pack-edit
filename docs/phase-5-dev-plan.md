# godot-pack-edit — Phase 5 dev plan

**Source:** `docs/phase-5-design.md` (v1, post-codex review, commit e39ff4b).
**Scope:** 8 features from Tier 1/2/3 of `docs/future-work.md` — batch,
find_nodes/find_resources, signal introspection, LRU+close+flush,
copy_node, list_global_classes `extends` filter, unsupported.jsonl
rotation, invoke_method sub_resource_property extension.
**Estimation basis:** Solo part-time, realistic. See §0 for delta vs
design doc.
**Date:** 2026-04-21 (v1, pre-review).
**Reviewer gate:** Opus sub-agent + /codex adversarial review before
P5-01 starts.

---

## 0. Estimation notes

Design doc §11 estimate: 12-16h on feature work. Plan adds:

- Pre-feature refactor (`_dispatch_command` extraction) to make `batch`
  buildable without duplicating the match block: +45min.
- Fixture prep for signals test target (signal_receiver.gd + updated
  with_signals.tscn): already counted in §11 +30m.
- Dispatch table + mutator routing wiring (`_dispatch_mutation` for
  `connect_signal`, `copy_node`, `disconnect_signal`): +30min bulk.
- Phase-5 retro gate + regression run (phase-1/2/3/4 all green after
  new code lands): +1.5h.
- Iterate-to-green buffer for first-pass bugs: +2-3h.

**Revised Phase 5 total: ~18-22h = 4-5 focused days at this cadence.**

Optimistic path (no surprises): 15h = 3.5 days.
Pessimistic (signal fixture quirks + find_resources scanner slow on
large fixture + LRU ordering edge case): 24h = 6 days.

**Time unit convention:** "day" = 4h focused work.

---

## 1. Work items

### 1.1 Pre-feature refactor + fixture prep

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-00 | Extract `_dispatch_command(cmd, args) -> Dictionary` from `plugin.gd` match block | — | 45min | Match-arm bodies (including `_dispatch_mutation` wrapping) moved into helper; `process_command` calls helper; all Phase 1-4 tests still green. No behavior change. Pre-req for batch sub-dispatch. |
| P5-01 | `test-fixture/scripts/signal_receiver.gd` + update `with_signals.tscn` | — | 30min | Script has `_on_ready()` + `_on_health_changed(new_health:int, old_health:int)` + `_on_emitter_fired()`; scene's Listener node has script attached; Emitter node has a user signal `fired` declared (via custom script `test-fixture/scripts/signal_emitter.gd`); fixture reloads cleanly in editor; committed presaved |

### 1.2 Feature: `batch` (§2 of design)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-02 | `batch` dispatcher + `_batch_stopped` helper + deadline propagation | P5-00 | 1.5h | `commands` Array required (non-empty, ≤1000); nested batch rejected INVALID_VALUE; stop_on_error default true; sub-results include `index` + `cmd` fields; outer `_deadline_ms` divided equally across sub-cmds and injected into each `args`; `BATCH_STOPPED` error with `failed_index` + `inner_error` + `partial_results` on mid-batch failure |
| P5-03 | phase-5-batch.sh | P5-02 | 45min | 9 cases from design §2 test plan: happy path, empty/non-array/oversized input, mid-failure stop, continue-on-error, nested batch reject, save+reopen persists, throughput ≥10× baseline (100 create_node in a single batch) |

### 1.3 Feature: `find_nodes` + `find_resources` (§3)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-04 | `find_nodes` in `inspection.gd` (group, class, class_inherits, script_path, name_pattern, under_path) | — | 1.25h | At-least-one-filter required else INVALID_VALUE; `under_path` scopes walk; `class` is exact `get_class()` equality; `class_inherits` walks ClassDB + `Script.get_base_script()` chain + `ProjectSettings.get_global_class_list()` for user-class targets; returns `matches` (Array[String] node paths) + `count` |
| P5-05 | `find_resources` in `inspection.gd` (class, script_path, path_prefix) | — | 1h | Reuses `_walk_dir`; for class filter, loads each `.tres` via `ResourceLoader` and checks `get_class()` + `get_script().resource_path`; path_prefix bounds walk (default `res://`); honors `_deadline_ms` cooperative check |
| P5-06 | phase-5-find.sh | P5-04, P5-05, P5-01 | 45min | 9 cases from design §3 test plan: group filter, exact-class, inherits, name glob, no-filter-rejected, under_path, resource class filter (engine+user), deadline timeout |

### 1.4 Feature: Signal introspection (§4)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-07 | `list_signals` in `inspection.gd` | — | 45min | Returns `signals[]` with name, args[{name,type}], connections[{target_path, method, persist}]; iterates `get_signal_list()` + `get_signal_connection_list(name)`; non-Node targets filtered (cross-scene / autoload connections skipped from scene-local output); type names via `Variants.type_to_name` |
| P5-08 | `connect_signal` + `disconnect_signal` in `mutation.gd` | P5-07 | 1h | Source + target resolved via `_resolve_node` (scene-local only; autoload NODE_NOT_FOUND); SIGNAL_NOT_FOUND if signal absent on source; METHOD_NOT_FOUND with Levenshtein suggestions if method absent on target (uses `m.get("name", "")`); connect hardcodes `Object.CONNECT_PERSIST`; idempotent: `was_already_connected` / `was_connected` flag; returns `dirty: true` on real state change, `dirty: false` on no-op idempotent path |
| P5-09 | phase-5-signals.sh + new error types (SIGNAL_NOT_FOUND, METHOD_NOT_FOUND) wired | P5-08, P5-01 | 1h | 10 cases from design §4 test plan: list_signals happy, connect happy, save+grep `[connection signal="..."`, reopen preserves persist=true, duplicate connect idempotent, disconnect, disconnect-non-connection idempotent, METHOD_NOT_FOUND with suggestions, SIGNAL_NOT_FOUND, autoload-target → NODE_NOT_FOUND |

### 1.5 Feature: LRU cache + lifecycle (§5)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-10 | Refactor `resource.gd` `_loaded` to LRU with `_cache_touch` + `MAX_CACHE_SIZE=100` | — | 45min | Static `_loaded_order: Array` tracks MRU order; `_cache_touch` promotes; `_get_or_load` promotes on hit; eviction pops oldest when cap exceeded; all Phase 3 tests still green (no behavior change for size ≤100) |
| P5-11 | `close_resource` + `flush_resource_cache` commands | P5-10 | 20min | `close_resource` removes single path (was_cached flag); `flush_resource_cache` clears map + order, returns `count` of evicted |
| P5-12 | `_debug_resource_cache_state` probe + dispatch table entries | P5-11 | 15min | Returns `{size, max, paths_mru}` for test assertions |
| P5-13 | phase-5-cache-lifecycle.sh | P5-12 | 45min | 8 cases from design §5: open 5/close 1/flush, open 150 → LRU evict to 100, MRU promotion correctness, evicted-path reload succeeds |

### 1.6 Feature: `copy_node` (§6)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-14 | `copy_node` in `mutation.gd` with cycle check + recursive owner reset | — | 1h | Rejects source==scene_root (INVALID_OPERATION); rejects source-is-ancestor-of-parent (INVALID_PARENT); uses `Node.duplicate(flags)` with DUPLICATE_SIGNALS \| GROUPS \| SCRIPTS gated by args; `_recursive_set_owner(clone, scene_root)`; `new_name` reserved-char check reuses existing rename validator; returns `created_path`, `owner_path`, `source_path`, `child_count`; wraps via `_dispatch_mutation` |
| P5-15 | phase-5-copy-node.sh | P5-14 | 30min | 7 cases from design §6: auto-rename, all descendants own_by scene_root, script copy, groups copy, invalid name, save+reopen persist, cycle-reject |

### 1.7 Feature: `list_global_classes` `extends` filter (§7)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-16 | Extend `list_global_classes` with `extends` filter | — | 30min | `args.extends` optional String; for each user class in `ProjectSettings.get_global_class_list()`, walks `base` chain (which can be engine class name OR user class_name); engine targets use `ClassDB.is_parent_class`; empty/absent arg keeps current behavior; no API-shape change for existing callers |
| P5-17 | Test in phase-5-misc.sh (covers §7+§8+§9) | P5-16 | 20min | `extends=Resource` → WeaponData + EnemyData; `extends=Node3D` → empty; `extends=""` or absent → all |

### 1.8 Feature: unsupported.jsonl rotation (§8)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-18 | Rotation in `_log_unsupported` using `DirAccess.open("user://")` | — | 30min | Checks `FileAccess.get_length()` before append; if > 1_000_000 bytes, `DirAccess` removes existing `.1` then renames main → `.1`; swallows permission/lock errors (append still attempted) |
| P5-19 | Rotation synthetic test in phase-5-misc.sh | P5-18 | 15min | Pre-seed 1.1MB log, call blocked invoke_method, assert `.1` exists + main file <1MB |

### 1.9 Feature: `invoke_method` sub_resource_property (§9)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-20 | Extend `invoke_method` with `sub_resource_property` arg | — | 45min | When `sub_resource_property` present: resolves `node.get(sub_prop)`; PROPERTY_NOT_FOUND if missing on node; INVALID_VALUE if resolved value null or not-Resource; allowlist + deprecated-method checks run against `target.get_class()` (sub-resource class); target of the actual method call = the sub-resource |
| P5-21 | phase-5-invoke-subresource.sh (or rolled into phase-5-misc.sh) | P5-20 | 30min | `with_replication.tscn` → call `add_property` on Sync.replication_config via sub_resource_property with NodePath arg; save; reopen; grep .tscn shows new property entry in SceneReplicationConfig |

### 1.10 Integration + retro

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-22 | Dispatch table entries + `_dispatch_mutation` routing for new mutators | P5-02, P5-08, P5-14 | 30min | `batch`, `find_nodes`, `find_resources`, `list_signals`, `connect_signal`, `disconnect_signal`, `copy_node`, `close_resource`, `flush_resource_cache`, `_debug_resource_cache_state` all registered in `plugin.gd match` block; mutators (`connect_signal`, `disconnect_signal`, `copy_node`) route through `_dispatch_mutation` |
| P5-23 | Error-type wiring verification (BATCH_STOPPED, SIGNAL_NOT_FOUND, METHOD_NOT_FOUND added to sad-path suite) | P5-02, P5-08 | 30min | `test/phase-2-sad-path.sh` extended to trigger each new error type at least once; all still pass |
| P5-24 | Regression: run phase-1/2/3/4 suites | P5-22 | 30min | All prior tests still green (no regressions from _dispatch_command refactor or LRU changes) |
| P5-25 | Iterate to green across phase-5-batch.sh, phase-5-find.sh, phase-5-signals.sh, phase-5-cache-lifecycle.sh, phase-5-copy-node.sh, phase-5-misc.sh | P5-03, P5-06, P5-09, P5-13, P5-15, P5-17, P5-19, P5-21 | 2-3h | All Phase 5 test suites green |
| P5-26 | Phase 5 retro gate (see §3) | P5-25 | 1h | Each gate criterion proven by a dedicated test case or log artifact |

---

## 2. Suggested sequence

**Day 1 (~4h):**
1. P5-00 `_dispatch_command` refactor (serial; nothing else starts until this is green)
2. P5-01 signal fixture + signal_receiver.gd + signal_emitter.gd (parallel with P5-00 is fine; different files)
3. P5-02 batch impl + helper
4. P5-03 phase-5-batch.sh (bring batch green before moving on — it's the keystone)

**Day 2 (~4h):**
5. Parallel: P5-04 find_nodes, P5-07 list_signals, P5-10 LRU refactor (all independent modules)
6. Serial: P5-05 find_resources (reuses the deadline infra you may touch in P5-04 review)
7. Serial after P5-07: P5-08 connect/disconnect (shares target/source resolution helpers)

**Day 3 (~4h):**
8. Parallel: P5-11 close/flush, P5-14 copy_node, P5-16 extends filter, P5-18 rotation, P5-20 sub_resource_property
9. Serial: P5-12 cache probe (depends on P5-11 shape)
10. P5-22 dispatch table wiring (pulls everything together)

**Day 4 (~4h):**
11. P5-06 phase-5-find.sh
12. P5-09 phase-5-signals.sh
13. P5-13 phase-5-cache-lifecycle.sh
14. P5-15 phase-5-copy-node.sh
15. P5-17 + P5-19 + P5-21 rolled into phase-5-misc.sh

**Day 5 (~2-4h):**
16. P5-23 sad-path extension
17. P5-24 regression
18. P5-25 iterate to green
19. P5-26 retro gate

**Critical dependency chains:**
- `P5-00 → P5-02 → P5-03`: batch cannot ship without the dispatcher refactor.
- `P5-01 → P5-09`: signal tests cannot pass until receiver script + emitter fixture exist.
- `P5-07 → P5-08`: list_signals proves Godot's signal-introspection API shape first, then connect/disconnect reuses resolvers.
- `P5-10 → P5-11 → P5-12`: cache infra before close/flush before debug probe.

---

## 3. Phase 5 retro gate

After P5-25 green, PROVE each (not "did it seem to work"):

**Batch semantics (ties to design §2):**
- [ ] 100 create_node in a single batch is ≥10× faster than 100 sequential
      create_node calls through the wrapper (throughput test in P5-03).
- [ ] stop_on_error=true aborts at first failure; `partial_results` contains
      exactly the pre-failure items plus the failing item.
- [ ] stop_on_error=false reports `succeeded` + `failed` counts matching
      the sub-results array.
- [ ] Outer `_deadline_ms` of 1s split across 100 sub-commands causes a
      mid-batch TIMEOUT (not all 100 running past deadline).
- [ ] Nested batch → INVALID_VALUE (no recursion).
- [ ] Mutation + read in same batch: read sees mutation (sync semantics).
- [ ] session_dirty flips to true after batch containing mutators.

**Search semantics (ties to design §3):**
- [ ] `find_nodes class=Node3D` returns ONLY exact-class matches (no subclasses).
- [ ] `find_nodes class_inherits=Node3D` includes CharacterBody3D/MeshInstance3D.
- [ ] `find_nodes class_inherits=WeaponData` finds user-class scripted nodes
      (if fixture adds one; otherwise test returns empty + documents).
- [ ] `find_nodes` with no filter → INVALID_VALUE.
- [ ] `under_path=/root/Root/Player` walks only Player subtree (verified
      by injecting a decoy node outside and confirming it's not in matches).
- [ ] `find_resources class=WeaponData` matches via script_path
      (engine base is "Resource").
- [ ] `_deadline_ms=50` on large walk → TIMEOUT error type.

**Signal persistence (ties to design §4):**
- [ ] `connect_signal` → save_scene → grep .tscn shows
      `[connection signal="..." from="..." to="..." method="..."]` line.
- [ ] Reopen → `list_signals` shows connection with `persist=true`.
- [ ] Duplicate connect → `was_already_connected=true`, dirty=false.
- [ ] Disconnect existing → `was_connected=true`, dirty=true.
- [ ] Disconnect nothing → `was_connected=false`, dirty=false (idempotent).
- [ ] `target_path=/root/SomeAutoload` → NODE_NOT_FOUND (scene-local scope).
- [ ] METHOD_NOT_FOUND includes Levenshtein suggestions from target methods.

**Cache lifecycle (ties to design §5):**
- [ ] Open 150 resources → `_debug_resource_cache_state.size == 100`.
- [ ] First-opened path is the evicted one (FIFO among untouched).
- [ ] MRU promotion works: open A→B→C, touch A (get_resource_property), close B;
      cache order is `[C, A]`, not `[A, C]`.
- [ ] After eviction, accessing evicted path reloads from disk (no error,
      transparent to caller).
- [ ] flush_resource_cache → size=0; subsequent open rebuilds cache.

**copy_node (ties to design §6):**
- [ ] Clone's ALL descendants have `owner == scene_root` (not template's
      owner, not null).
- [ ] Script copy preserved on clone when `duplicate_scripts=true`.
- [ ] Groups preserved on clone when `duplicate_groups=true`.
- [ ] Cycle rejection: copy Root under Root/Player → INVALID_PARENT.
- [ ] Save + reopen → clone + children persist.

**Misc (ties to design §7/§8/§9):**
- [ ] `list_global_classes extends=Resource` returns only user-class
      descendants of Resource.
- [ ] unsupported.jsonl rotation: at >1MB, `.1` file exists, main <1MB.
- [ ] invoke_method on SceneReplicationConfig via sub_resource_property
      persists to .tscn.

**Regression (ties to §4.1 cross-phase):**
- [ ] phase-1-inspection.sh green.
- [ ] phase-2-scene-editing.sh + phase-2-sad-path.sh (+ new error types) green.
- [ ] phase-3-resource-editing.sh green.
- [ ] phase-4-stress.sh 7/7 green.

**Decision:** Ship phase 5, fix regressions + re-gate, or narrow scope.
Any unchecked box = regression hiding somewhere.

---

## 4. Cross-phase concerns

### 4.1 Invariants held

- v2.4 response envelope shape unchanged (`{ok, result?, error?, duration_ms, seq, ts}`).
- Canonicalization gate from P2-06 still holds (new mutators emit
  minimal .tscn diffs per P2-06 measurement methodology).
- `_dispatch_mutation` flips session_dirty for all new mutators.
- Allowlist-only policy for class/method names.
- No hot-reload; cold-restart editor between code changes.

### 4.2 New failure modes to watch

- **batch runaway**: outer `_deadline_ms` propagation is the safety belt.
  If a sub-command doesn't honor `_deadline_ms`, batch hangs. Verify
  each long-running sub-command (find_nodes, find_resources,
  list_resources) already has cooperative-timeout per P1-09.
- **LRU eviction during command**: if command A loads a resource that
  triggers eviction of resource B currently being mutated by a
  concurrent command... dispatcher is synchronous; can't happen. But
  defense: the dispatcher's atomicity is what makes this safe. Don't
  introduce threads.
- **Signal target resolution drift**: `_resolve_node` always uses
  `EditorInterface.get_edited_scene_root()`. If an autoload's path
  happens to start with the edited scene's root name, it would resolve
  under the scene. Can't happen in practice (`/root/Autoload` never
  matches `/root/ActualSceneRoot/...`), but assert `target is Node and
  target.is_inside_tree() and scene_root.is_ancestor_of(target)` as
  defense.
- **copy_node memory spike**: duplicating a 1000-node subtree allocates
  a lot. Use bounded test (fixture has ~5-10 node subtrees max).
  Horde-shooter real scenes may have 100+; document the bound, don't
  try to fix speculatively.

### 4.3 High-risk work items (rank-order)

1. **P5-00** — `_dispatch_command` refactor. Any mis-extraction silently
   breaks phase 1-4 regression. Run FULL regression immediately.
2. **P5-02** — batch dispatcher. Subtle bugs in deadline propagation or
   partial_results ordering ship corrupt user workflows.
3. **P5-08** — connect_signal. Missing `Object.CONNECT_PERSIST` → looks
   fine, vanishes on save. Test MUST include save+reopen+grep.
4. **P5-10** — LRU refactor. `_loaded_order` drift against `_loaded` map
   corrupts cache state for the rest of the session.
5. **P5-14** — copy_node. Recursive owner reset is non-obvious; missing
   it silently breaks scene serialization for deep subtrees.

### 4.4 Commit cadence

Commit after each WI passes its acceptance check. Use pattern:
- `refactor(phase-5-WI-00): extract _dispatch_command`
- `feat(phase-5-WI-02): batch command`
- `test(phase-5-WI-03): phase-5-batch.sh`
- `feat(phase-5-WI-08): signal connect+disconnect`

Phase 5 retro at a single commit (P5-26). Post-retro, update
`docs/production-review.md` with Phase 5 delta and regenerate
`docs/command-reference.md`.

### 4.5 What NOT to do in Phase 5

- Do not widen `invoke_method` allowlist beyond SceneReplicationConfig
  methods already covered + new sub-resource method variants (explicit
  decision in design §10 Q8).
- Do not implement batch rollback. Deferred per design §10 Q1.
- Do not add implicit cache invalidation via `resources_reimported`
  signal. Deferred per design §10 Q5.
- Do not widen `connect_signal` to cross-scene / autoload targets.
  Scene-local by design per §4 scope note.
- Do not cache `scene_root`, `EditorFileSystem`, or cached node refs
  across commands (cross-phase invariant from dev-plan §4.5).
- Do not run phase-5-* tests before phase-1/2/3 regression passes.
  P5-24 is gate, not optional.
- Do not defer P5-00 refactor "until later." `batch` is the keystone of
  Phase 5 value; it blocks on P5-00 cleanly. Build the foundation first.

---

## 5. Effort summary

| Block | Time |
|---|---|
| Pre-feature refactor + fixture | 1h 15min |
| batch | 2h 15min |
| find_nodes + find_resources | 3h |
| signals (list + connect + disconnect + fixture lean on P5-01) | 2h 45min |
| LRU + close + flush + probe | 2h 5min |
| copy_node | 1h 30min |
| extends filter + rotation + sub_resource_property | 2h 40min |
| Dispatch wiring + error types + regression | 1h 30min |
| Iterate to green + retro | 3-4h |
| **Total** | **~18-22h = 4-5 focused days** |

Optimistic: 15h. Pessimistic: 24h.

---

## 6. Open questions for reviewers

Questions I want Opus sub-agent + codex to specifically challenge:

1. **P5-00 scope:** does extracting `_dispatch_command` risk breaking
   the gating check path (EDITOR_NOT_READY, EDITOR_SCANNING, PROJECT_NOT_OPEN)?
   Current match is under the gate check. Extract helper must preserve
   gate semantics. Plan: gate runs in `process_command`, dispatcher is
   post-gate. Double-check this partition.

2. **Batch deadline division:** current design divides `_deadline_ms`
   equally across N sub-commands. But first 10 might be fast create_node
   and last 90 might be expensive find_nodes walks. Equal-split under-
   budgets the slow tail. Reviewer opinion: accept this vs. pass full
   deadline to each and rely on wall-clock cap at batch level?

3. **Signal fixture script parity:** should `signal_receiver.gd` and
   `signal_emitter.gd` be separate scripts? Or one script reused on both
   nodes? Design §4 fixture note implies two files, but one script with
   both emit + handle might reduce fixture sprawl.

4. **copy_node deep-tree cost:** should we put a hard cap on subtree
   size (e.g., `max_descendants=500` guard that returns INVALID_OPERATION
   if exceeded)? Horde-shooter scenes with 1000+ nodes are plausible.

5. **LRU cap:** 100 is arbitrary. Should `MAX_CACHE_SIZE` be configurable
   via a `set_cache_size` command? Or is static 100 fine for v1?

6. **Regression strategy for P5-00:** plan says "run full regression
   after refactor." What's the right test-coverage bar for declaring the
   extraction safe — all phase-1/2/3/4 scripts green? Plus a targeted
   unit test for the extraction itself?

7. **find_resources walking cost:** loading every .tres in a large
   project to check `get_class()` is O(N). For horde-shooter 200+
   resources, this is seconds. Should v1 warn loudly in response
   metadata? Or just document?

8. **invoke_method sub_resource_property allowlist delta:** current
   allowlist is 4 methods on SceneReplicationConfig. When called via
   sub_resource_property, the allowlist check is `target_class ==
   "SceneReplicationConfig"`. Should we formalize an allowlist map
   keyed by class-name → method-set? Or inline-expand the current
   hardcoded check?

---

## 7. Ship criteria

Phase 5 ships when:
1. All WIs P5-00 through P5-26 acceptance-checked.
2. Phase-5 retro gate §3: all boxes checked.
3. `docs/production-review.md` updated with Phase 5 feature surface.
4. `docs/command-reference.md` regenerated.
5. README updated with new command list + batch throughput note.
6. Post-phase stress test: extend `phase-4-stress.sh` with a
   `batch`-based variant that runs 500 mutations through a single
   batch and measures wall-clock.

Nothing else. No feature creep mid-phase.
