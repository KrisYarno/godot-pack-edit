# godot-pack-edit — Phase 5 dev plan

**Source:** `docs/phase-5-design.md` (v1, post-codex review, commit e39ff4b).
**Scope:** 8 features from Tier 1/2/3 of `docs/future-work.md` — batch,
find_nodes/find_resources, signal introspection, LRU+close+flush,
copy_node, list_global_classes `extends` filter, unsupported.jsonl
rotation, invoke_method sub_resource_property extension.
**Estimation basis:** Solo part-time, realistic. See §0 for delta vs
design doc.
**Date:** 2026-04-21 (v2, post-Opus + /codex review).
**Reviewer gate:** Opus sub-agent review + /codex review PASSED.
Applied findings listed in §8. Verdict: SHIP WITH MINOR PATCHES.

---

## 0. Estimation notes

Design doc §11 estimate: 12-16h on feature work. Plan adds:

- Pre-feature refactor (`_dispatch_command` extraction) to make `batch`
  buildable without duplicating the match block: +45min.
- Fixture prep for signals test target (signal_receiver.gd + emitter +
  with_signals.tscn update): +30min (already counted in design §11).
- Dispatch table + mutator routing wiring for all new commands: +30min.
- Phase 5 retro gate + regression run (phase-1/2/3/4 all green after
  new code lands): +1.5h.
- Iterate-to-green buffer: +3-4h (revised up from 2-3h after review).
- Canonicalization measurement for new mutators (P5-27): +1h.
- Doc sync (P5-28): +1h.

**Revised Phase 5 total: ~21-26h = 5-6.5 focused days.**

Optimistic path (no surprises): 18h = 4.5 days.
Pessimistic (signal fixture quirks + find_resources walking cost +
LRU ordering edge cases + canonicalization noise from new mutators):
28h = 7 days.

**Time unit convention:** "day" = 4h focused work.

---

## 1. Work items

### 1.1 Pre-feature refactor + fixture prep

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-00 | Extract `_route_command(cmd, args) -> Dictionary` helper from `plugin.gd` match block | — | 1h | **Preserve `_dispatch_command` NAME** (channel.gd:164 binds `Callable(self, "_dispatch_command")` — rename breaks the binding). The gate check (EDITOR_NOT_READY, PROJECT_NOT_OPEN, EDITOR_SCANNING lines 254-274) stays in `_dispatch_command`; the match block extracts into new `_route_command`. `_dispatch_command` becomes: `gate → _route_command`. Sub-command dispatch from batch calls `_route_command` directly (no re-gating per sub). Acceptance: full phase-1/2/3/4 regression green + one targeted unit test that EDITOR_NOT_READY still fires at the outer `_dispatch_command` entry point |
| P5-01 | `test-fixture/scripts/signal_receiver.gd` + `signal_emitter.gd` + update `with_signals.tscn` | — | 45min | **Post-condition tree:** `/root/Root (Node3D) > Emitter (Node3D with signal_emitter.gd attached, declares user signal `fired`) + Listener (Node with signal_receiver.gd attached with methods `_on_ready()`, `_on_health_changed(new_health: int, old_health: int)`, `_on_emitter_fired()`)`. No pre-existing connections. `grep [connection with_signals.tscn` returns empty pre-tests. Fixture reloads cleanly in editor. Pre-existing phase-1/2 tests still pass (fixture may have downstream users) |

### 1.2 Feature: `batch` (§2 of design)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-02 | `batch` dispatcher + `_batch_stopped` helper + absolute-deadline propagation | P5-00 | 2h | `commands` Array required (non-empty, ≤1000); nested batch rejected INVALID_VALUE; stop_on_error default true; sub-results include `index` (0-based) + `cmd` (echoed) fields; **deadline semantics: outer args `_deadline_ms` is an ABSOLUTE wall-clock timestamp (same convention as P1-09 `_past_deadline`). Batch injects the SAME absolute deadline unchanged into each sub-command's `args._deadline_ms` (no equal-split).** Between sub-commands, batch checks `Time.get_ticks_msec() > outer_deadline` and returns a batch-level TIMEOUT if exceeded (not BATCH_STOPPED — a distinct error). `BATCH_STOPPED` error for sub-command failure includes `failed_index` + `inner_error` + `partial_results` (partial_results includes the failing item for structural parity) |
| P5-03 | phase-5-batch.sh | P5-02 | 1h | 10 cases: (1) 5-command happy batch, (2) empty → INVALID_VALUE, (3) non-array → INVALID_VALUE, (4) 1001 elements → INVALID_VALUE, (5) stop_on_error=true mid-fail → partial_results contains pre-fail + failing item, failed_index correct, (6) stop_on_error=false → succeeded + failed counts match sub-results, (7) nested batch → INVALID_VALUE, (8) 20 create_node + save_scene → reopen persists 20, (9) **deadline test: outer `_deadline_ms` set 500ms in future, batch of 100 slow mutators hits batch-level TIMEOUT with partial_results mid-batch**, (10) **informational benchmark (not gate): 100 create_node in single batch wall-clock vs 100 sequential — log ratio, no pass/fail** |

### 1.3 Feature: `find_nodes` + `find_resources` (§3)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-04 | `find_nodes` in `inspection.gd` | — | 1.25h | Args: `in_group`, `class`, `class_inherits`, `script_path`, `name_pattern`, `under_path`. At-least-one-filter required else INVALID_VALUE. `under_path` scopes walk; missing under_path target → NODE_NOT_FOUND. Path strings normalized before match (collapse duplicate `/`, strip trailing `/`). `class` is exact `get_class()` equality. `class_inherits` walks ClassDB + `Script.get_base_script()` chain + `ProjectSettings.get_global_class_list()` for user-class targets. Returns `{matches: [paths...], count: N}`. Matches sorted lexicographically by path for determinism |
| P5-05 | `find_resources` in `inspection.gd` | — | 1.25h | Args: `class`, `script_path`, `path_prefix` (default `res://`). **Scans `.tres` only (Phase 5); `.res` and `.gd` are out of scope, document in plan.** Uses `_walk_dir` with `_deadline_ms` cooperative check. Class filter loads each `.tres` via `ResourceLoader.CACHE_MODE_REUSE`; checks `get_class()` for engine target, `get_script().resource_path` for user target. Matches sorted lexicographically. Returns `{matches: [paths...], count: N, scanned: M}`. When `scanned > 100`, response `result.warning` = `"scanned N .tres files; consider path_prefix to scope"` |
| P5-06 | phase-5-find.sh | P5-04, P5-05, P5-01 | 1h | 10 cases: in_group, class exact, class_inherits (engine), class_inherits (**user class extending another user class** — e.g., test_target extends WeaponData case if fixture supports, else documented), name_pattern glob, under_path scope, no-filter-rejected, find_resources class=Resource (engine base), find_resources class=WeaponData (user via script_path), deadline TIMEOUT on tight budget |

### 1.4 Feature: Signal introspection (§4)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-07 | `list_signals` in `inspection.gd` | — | 45min | Returns EXACT schema: `{path: String, signals: [{name: String, args: [{name: String, type: String}], connections: [{target_path: String, method: String, persist: bool}]}]}`. Iterates `get_signal_list()` + `get_signal_connection_list(name)`. Non-Node targets filtered. Cross-scene/autoload connection targets filtered (scene-local output only). Type names via existing `Variants.type_to_name`. Signals sorted by name for determinism |
| P5-08 | `connect_signal` + `disconnect_signal` in `mutation.gd` | P5-07 | 1.5h | **Existence-only validation** — signal existence (via `has_signal`) + method existence (via `has_method` on target) are checked; signal/method signature compatibility is NOT validated (documented behavior: signature mismatches surface at emit-time, not connection-time). Source + target resolved via `_resolve_node` (scene-local only; autoload targets → NODE_NOT_FOUND; defense assertion `scene_root.is_ancestor_of(target)` added). SIGNAL_NOT_FOUND if signal absent on source. METHOD_NOT_FOUND with Levenshtein suggestions from `target.get_method_list()` extracted via `m.get("name", "")`. Connect hardcodes `Object.CONNECT_PERSIST` (no caller opt-out). **Response contracts:** connect returns `{connected: true, was_already_connected: bool}`; disconnect returns `{disconnected: true, was_connected: bool}`. Connect idempotent: repeat returns was_already_connected=true, dirty=false. Disconnect idempotent: no-op returns was_connected=false, dirty=false. Real state change returns dirty=true |
| P5-09 | phase-5-signals.sh + new error types (SIGNAL_NOT_FOUND, METHOD_NOT_FOUND) wired into dispatcher | P5-08, P5-01 | 1.25h | 12 cases: list_signals schema exact-shape assertion (all fields present), connect happy, **save+grep `[connection signal="..." from="..." to="..." method="..."]` (CRITICAL — this is the CONNECT_PERSIST proof)**, reopen preserves persist=true, reopen shows target_path correctly, duplicate connect idempotent, disconnect existing, disconnect-nothing idempotent, autoload-target → NODE_NOT_FOUND, METHOD_NOT_FOUND with suggestions, SIGNAL_NOT_FOUND, **defense assertion test: synthetic crafted target_path that string-matches but isn't under scene_root → NODE_NOT_FOUND** |

### 1.5 Feature: LRU cache + lifecycle (§5)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-10 | Refactor `resource.gd` `_loaded` to LRU with `_cache_touch` + `MAX_CACHE_SIZE=100` | — | 45min | Static `_loaded_order: Array` tracks MRU order (front=oldest, back=newest). `_cache_touch` promotes on touch; `_get_or_load` promotes on cache hit. Eviction pops FRONT (least-recently-touched). All Phase 3 tests green (no behavior change for size ≤100) |
| P5-11 | `close_resource` + `flush_resource_cache` commands | P5-10 | 30min | `close_resource(path)` removes single path; returns `{closed: true, was_cached: bool}`. `flush_resource_cache()` clears map + order; returns `{flushed: true, count: N}` where N = evicted count |
| P5-12 | `_debug_resource_cache_state` probe + dispatch table entries | P5-11 | 15min | Returns `{size, max, paths_mru}` for test assertions. MRU order preserved — front-of-array is oldest |
| P5-13 | phase-5-cache-lifecycle.sh | P5-12 | 45min | 9 cases: open 5 / close 1 (was_cached=true) / close unknown (was_cached=false) / flush returns count, **open 150 synthetic → LRU eviction to exactly 100 (first-opened path NOT in cache)**, **LRU promotion: open A→B→C, touch A via get_resource_property, open D (cap hypothetically 3) → B evicted (least-recently-touched), NOT A**, eviction reload transparent (no error on evicted path re-access), flush → size 0 then re-open rebuilds |

### 1.6 Feature: `copy_node` (§6)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-14 | `copy_node` in `mutation.gd` with cycle check + recursive owner reset | — | 1.25h | **All §6 locked cases:** rejects `source==scene_root` → INVALID_OPERATION; rejects source-is-ancestor-of-parent → INVALID_PARENT; `new_name` with reserved chars (`. : @ / " %`) → INVALID_NODE_NAME. Godot auto-renames on collision (e.g., Enemy → Enemy2) when `new_name` not provided. Default `duplicate_signals`, `duplicate_groups`, `duplicate_scripts` all TRUE (flags OR-ed; any false omits that bit). Uses `Node.duplicate(flags)` + `_recursive_set_owner(clone, scene_root)`. Returns `{created_path, owner_path, source_path, descendant_count}` (renamed from `child_count` for clarity; recursive count). Wraps via `_dispatch_mutation` |
| P5-15 | phase-5-copy-node.sh | P5-14 | 45min | 9 cases: auto-rename on collision (source=Player, no new_name → Player2), all descendants `owner == scene_root` verified via get_node_info, `duplicate_scripts=true` preserves script, `duplicate_groups=true` preserves group set, `duplicate_signals=false` omits signal copy (grep .tscn for no [connection]), `new_name="Bad/Name"` → INVALID_NODE_NAME, source=scene_root → INVALID_OPERATION, source-ancestor-of-parent cycle → INVALID_PARENT, save + reopen → clone + descendants persist |

### 1.7 Feature: `list_global_classes` `extends` filter (§7)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-16 | Extend `list_global_classes` with `extends` filter | — | 30min | `args.extends` optional String. For each user class in `ProjectSettings.get_global_class_list()`, walks `base` chain (base can be engine class OR user class_name). Engine-class target (e.g., `extends=Node`) uses `ClassDB.is_parent_class`. **User-class target walked transitively: if B extends A and A is a global class, `extends=A` matches B** (global-class-to-global-class inheritance). Empty/absent arg keeps current behavior |
| P5-17 | Test in phase-5-misc.sh (covers §7+§8+§9) | P5-16 | 30min | `extends=Resource` → WeaponData + EnemyData. `extends=Node3D` → empty. `extends=""` or absent → all. **NEW: temporarily add a test_helper.gd extends WeaponData to fixture, verify `extends=WeaponData` returns test_helper (proving global-to-global transitive match), revert fixture before exit** |

### 1.8 Feature: unsupported.jsonl rotation (§8)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-18 | Rotation in `_log_unsupported` using `DirAccess.open("user://")` | — | 45min | Before append, checks `FileAccess.get_length()`. If > 1_000_000 bytes: `DirAccess.open("user://")` → **remove existing `.1` if present** → rename main → `.1` → **recreate empty main log** → append current entry. Swallows permission/lock errors silently (append attempted against main regardless). **Second rotation test: force two rotations in same session, verify `.1` contents reflect the most recent pre-rotation batch** |
| P5-19 | Rotation synthetic test in phase-5-misc.sh | P5-18 | 30min | (1) Pre-seed 1.1MB log, call blocked invoke_method, assert `.1` exists + main file <1MB. (2) **Rotate twice: seed 1.1MB, trigger blocked call (rotation 1), append until >1MB again, trigger blocked call (rotation 2) — assert `.1` has latest pre-rotation content, main has only the final append** |

### 1.9 Feature: `invoke_method` sub_resource_property (§9)

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-20 | Extend `invoke_method` with `sub_resource_property` arg | — | 1h | When `sub_resource_property` is a non-empty String in args: **use `InspectionCommands._node_has_property(node, sub_prop)` (preload InspectionCommands at top of mutation.gd; helper already exists at inspection.gd:157)** — if false → PROPERTY_NOT_FOUND. Then resolve `node.get(sub_prop)`; if `null` or `not (value is Resource)` → INVALID_VALUE. Target = sub-resource; `target_class = target.get_class()`. **Allowlist check (`INVOKE_METHOD_ALLOWLIST.get(target_class, [])` at mutation.gd:603) runs against sub-resource class, reusing the existing Dictionary map unchanged** (no new data structure) |
| P5-21 | phase-5-invoke-subresource.sh | P5-20 | 45min | 5 cases: (1) happy path — `add_property` on Sync.replication_config with NodePath arg, save + reopen + grep .tscn shows new entry; (2) `sub_resource_property="nosuch"` → PROPERTY_NOT_FOUND; (3) `sub_resource_property` resolves to null scalar → INVALID_VALUE; (4) `sub_resource_property` resolves to a non-Resource value → INVALID_VALUE; (5) **allowlist check against SUB-RESOURCE class (SceneReplicationConfig), not node class — call a method that's allowed on Node but not on SceneReplicationConfig → OPERATION_BLOCKED** |

### 1.10 Integration + retro

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P5-22 | Dispatch table entries + `_dispatch_mutation` routing for ALL new commands | P5-02, P5-04, P5-05, P5-07, P5-08, P5-10, P5-11, P5-14, P5-16, P5-20 | 30min | All new commands registered in `plugin.gd`/`_route_command` match block: `batch`, `find_nodes`, `find_resources`, `list_signals`, `connect_signal`, `disconnect_signal`, `copy_node`, `close_resource`, `flush_resource_cache`, `_debug_resource_cache_state`. Mutators (`connect_signal`, `disconnect_signal`, `copy_node`) route through `_dispatch_mutation`. All non-mutator reads bypass `_dispatch_mutation`. Sad-path: call each new command name before P5-22 lands → UNKNOWN_COMMAND (proof of the gate before wiring) |
| P5-23 | Error-type wiring verification — extend `test/phase-2-sad-path.sh` with BATCH_STOPPED, SIGNAL_NOT_FOUND, METHOD_NOT_FOUND | P5-02, P5-08 | 30min | Existing sad-path green; new error types each triggerable in ≥1 dedicated case in the same file; exit 0 |
| P5-24 | Regression: run phase-1-inspection.sh + phase-2-scene-editing.sh + phase-2-sad-path.sh + phase-3-resource-editing.sh + phase-4-stress.sh | P5-22 | 30min | All prior suites green. Zero regressions |
| P5-25 | Iterate to green across phase-5-batch.sh, phase-5-find.sh, phase-5-signals.sh, phase-5-cache-lifecycle.sh, phase-5-copy-node.sh, phase-5-misc.sh (extends + rotation + invoke_subresource combined) | P5-03, P5-06, P5-09, P5-13, P5-15, P5-17, P5-19, P5-21 | 3-4h | All Phase 5 test suites green |
| P5-26 | Phase 5 retro gate (§3) | P5-25 | 1h | Each gate criterion proven by a dedicated test case or log artifact |
| P5-27 | Canonicalization measurement for new mutators (P2-06 method applied to Phase 5) | P5-08, P5-14, P5-20 | 1h | For each new mutator (connect_signal, copy_node, invoke_method-via-sub-resource): mutate once via plugin; save. Second pass: mutate same state via editor UI by hand (or simulate); save to scratch path. Run `canonicalize-diff.sh` on both .tscn outputs. Line-count delta ≤3 per mutation. If any mutator exceeds cap, flag in phase-notes and fail retro gate |
| P5-28 | Doc sync — regenerate `docs/command-reference.md`; append Phase 5 delta to `docs/production-review.md`; mark Tier 1.1/1.2/1.3/1.4/2.2/2.3/2.4/3.3 as SHIPPED in `docs/future-work.md`; update README with new command list + deadline-semantics note | P5-26 | 1h | All four docs updated; diff-reviewable; committed in a single `docs(phase-5): …` commit |

---

## 2. Suggested sequence

**Day 1 (~4h):**
1. P5-00 `_route_command` extraction + targeted gate test (serial; keystone refactor)
2. P5-01 signal fixture (parallel with P5-00 — different files)
3. P5-02 batch impl + `_batch_stopped` + absolute deadline
4. P5-03 phase-5-batch.sh (bring batch green)

**Day 2 (~4h):**
5. Parallel: P5-04 find_nodes, P5-07 list_signals, P5-10 LRU refactor (all independent modules)
6. Serial: P5-05 find_resources (reuses `_walk_dir`, deadline pattern)
7. Serial after P5-07: P5-08 connect/disconnect

**Day 3 (~4h):**
8. Parallel: P5-11 close/flush, P5-14 copy_node, P5-16 extends, P5-18 rotation, P5-20 sub_resource_property
9. Serial: P5-12 cache probe
10. P5-22 dispatch table wiring (pulls everything together; depends on all feature WIs)

**Day 4 (~4h):**
11. P5-06 phase-5-find.sh
12. P5-09 phase-5-signals.sh
13. P5-13 phase-5-cache-lifecycle.sh
14. P5-15 phase-5-copy-node.sh
15. P5-17 + P5-19 + P5-21 in phase-5-misc.sh

**Day 5-6 (~4-5h):**
16. P5-23 sad-path extension
17. P5-24 regression
18. P5-25 iterate to green
19. P5-27 canonicalization measurement
20. P5-26 retro gate
21. P5-28 doc sync

**Critical dependency chains:**
- `P5-00 → P5-02 → P5-03`: batch blocks on dispatcher refactor.
- `P5-01 → P5-09 (not P5-08)`: connect_signal code can be built without
  fixture, but tests need it. P5-08 is independent of P5-01.
- `P5-07 → P5-08`: list_signals proves Godot signal introspection shape
  first; connect/disconnect reuses resolvers.
- `P5-10 → P5-11 → P5-12`: cache infra before close/flush before debug.
- `P5-22 → P5-24`: regression depends on everything being wired.
- `P5-08, P5-14, P5-20 → P5-27`: canonicalization measurement needs all
  new mutators functional.

---

## 3. Phase 5 retro gate

After P5-25 green, PROVE each:

**Batch semantics (ties to design §2):**
- [ ] stop_on_error=true aborts at first failure; `partial_results`
      contains pre-failure items plus the failing item.
- [ ] stop_on_error=false reports `succeeded` + `failed` counts matching
      sub-results array.
- [ ] **Outer `_deadline_ms` set 500ms in future with batch of 100 slow
      mutators triggers a batch-level TIMEOUT (distinct from
      BATCH_STOPPED) with `partial_results` showing the cut-off point.**
- [ ] Nested batch → INVALID_VALUE.
- [ ] Mutation + read in same batch: read sees mutation (sync dispatcher).
- [ ] `session_dirty` flips to true after batch containing mutators.
- [ ] Informational benchmark logged (100-in-1 vs 100-sequential
      throughput ratio). Not a gate — correctness matters more than
      speedup number.

**Search semantics (ties to design §3):**
- [ ] `find_nodes class=Node3D` returns ONLY exact-class matches.
- [ ] `find_nodes class_inherits=Node3D` includes CharacterBody3D/
      MeshInstance3D (engine-class transitive).
- [ ] **`find_nodes class_inherits=<user-class>` finds user-class
      scripted nodes OR returns documented empty with fixture
      justification.**
- [ ] `find_nodes` with no filter → INVALID_VALUE.
- [ ] `under_path=/root/Root/Player` walks only Player subtree (decoy
      node outside not matched).
- [ ] `find_resources class=WeaponData` matches via script_path
      (engine base is "Resource").
- [ ] `_deadline_ms=50` on large walk → TIMEOUT.
- [ ] **find_resources matches sorted lexicographically (deterministic
      across runs).**
- [ ] **find_resources warning field present when scanned > 100.**

**Signal persistence (ties to design §4):**
- [ ] list_signals returns exact schema with `args[{name,type}]` +
      `connections[{target_path, method, persist}]`.
- [ ] **`connect_signal` → save_scene → grep .tscn shows
      `[connection signal="..." from="..." to="..." method="..."]`
      (CONNECT_PERSIST proof — WITHOUT this the feature is broken).**
- [ ] Reopen → list_signals shows connection with `persist=true`.
- [ ] Duplicate connect → was_already_connected=true, dirty=false.
- [ ] Disconnect existing → was_connected=true, dirty=true.
- [ ] Disconnect nothing → was_connected=false, dirty=false.
- [ ] `target_path=/root/SomeAutoload` → NODE_NOT_FOUND.
- [ ] **Defense assertion: crafted target_path that string-matches
      scene_root name but isn't under scene_root → NODE_NOT_FOUND.**
- [ ] METHOD_NOT_FOUND includes Levenshtein suggestions from target.
- [ ] Documented: existence-only validation (signature mismatches
      surface at emit-time, not connect-time).

**Cache lifecycle (ties to design §5):**
- [ ] Open 150 resources → `_debug_resource_cache_state.size == 100`.
- [ ] **LRU eviction (NOT FIFO): open A→B→C, touch A, open D (with
      cap=3) → B evicted, not A. `paths_mru` confirms A moved to MRU
      end after touch.**
- [ ] After eviction, accessing evicted path reloads from disk.
- [ ] flush_resource_cache → size=0; subsequent open rebuilds.

**copy_node (ties to design §6):**
- [ ] Clone's ALL descendants have `owner == scene_root`.
- [ ] Script copy preserved when `duplicate_scripts=true`.
- [ ] Groups preserved when `duplicate_groups=true`.
- [ ] `duplicate_signals=false` → no [connection] in .tscn for clone.
- [ ] Cycle rejection: copy Root under Root/Player → INVALID_PARENT.
- [ ] `source==scene_root` → INVALID_OPERATION.
- [ ] Auto-rename: no new_name, source=Player, parent contains Player
      → clone named Player2 (Godot's disambiguation).
- [ ] Save + reopen → clone + descendants persist.

**Misc (ties to design §7/§8/§9):**
- [ ] `list_global_classes extends=Resource` returns user Resource
      subclasses only.
- [ ] **`extends=<user_class_A>` finds user_class_B (global-to-global
      transitive inheritance).**
- [ ] unsupported.jsonl rotation at >1MB → `.1` file exists, main <1MB.
- [ ] **Second rotation: rotate twice, `.1` has most recent
      pre-rotation content, main reset.**
- [ ] invoke_method sub_resource_property happy path persists to .tscn.
- [ ] **sub_resource_property negative cases: PROPERTY_NOT_FOUND,
      INVALID_VALUE (null), INVALID_VALUE (non-Resource),
      OPERATION_BLOCKED (method allowed on node class but not on
      sub-resource class).**

**Canonicalization (ties to design §4 + P5-27):**
- [ ] **P5-27 measurement: line-count delta ≤3 per mutation for
      connect_signal, copy_node, invoke_method-via-sub-resource vs
      editor-UI-saved baseline.**

**Regression + docs (ties to §4.1 + P5-28):**
- [ ] phase-1-inspection.sh green.
- [ ] phase-2-scene-editing.sh + phase-2-sad-path.sh (with new error
      types) green.
- [ ] phase-3-resource-editing.sh green.
- [ ] phase-4-stress.sh 7/7 green.
- [ ] docs/command-reference.md regenerated.
- [ ] docs/future-work.md Tier entries marked SHIPPED.
- [ ] docs/production-review.md has Phase 5 delta.

**Decision:** Ship phase 5, fix regressions + re-gate, or narrow scope.
Any unchecked box = regression hiding somewhere.

---

## 4. Cross-phase concerns

### 4.1 Invariants held

- v2.4 response envelope unchanged.
- P2-06 canonicalization gate measurement pattern re-applied in P5-27
  for all new mutators.
- `_dispatch_mutation` flips session_dirty for all new mutators.
- Allowlist-only policy for class/method names (existing
  INVOKE_METHOD_ALLOWLIST dict reused, no new data structure).
- No hot-reload; cold-restart editor between code changes.
- **Deadline semantic: `_deadline_ms` is an absolute wall-clock
  timestamp throughout the system. Batch injects outer deadline
  unchanged into sub-commands. Sub-commands honor it via existing
  P1-09 cooperative check.**

### 4.2 New failure modes to watch

- **batch deadline escape**: outer `_deadline_ms` is absolute; batch
  checks `Time.get_ticks_msec() > outer_deadline` between sub-commands
  and ALSO injects it into each sub-command's args. Any sub-command
  without P1-09 cooperative timeout (invoke_method, most mutators) is
  still bounded by the inter-sub-command check. Verified in P5-03 case 9.
- **LRU eviction during command**: dispatcher is synchronous. Asserted
  invariant: `grep await plugin.gd` in dispatch path returns 0.
  P5-13 tests eviction order directly.
- **Signal target resolution drift**: defense assertion
  `scene_root.is_ancestor_of(target)` rejects pathological paths that
  string-match but aren't in the scene. P5-09 tests this directly.
- **copy_node memory spike**: no hard cap in v1; document the bound
  (~500 descendants is comfortable, 5000+ may exceed editor responsiveness).
  P5-15 stays under 20-descendant subtrees.
- **Canonicalization noise from new mutators**: P5-27 measures against
  P2-06 method; fails if >3 lines of diff noise per mutation.

### 4.3 High-risk work items (rank-order, post-review)

1. **P5-00** — `_route_command` extraction. Any mis-extraction silently
   breaks phase 1-4 regression. MUST preserve `_dispatch_command` name
   for channel.gd Callable binding.
2. **P5-02** — batch dispatcher. Absolute deadline semantics must match
   P1-09 convention exactly.
3. **P5-09 grep assertion** — THE proof that CONNECT_PERSIST is correct.
   Fail if grep misses `[connection signal=` literal.
4. **P5-10** — LRU refactor. `_loaded_order` drift vs `_loaded` map
   corrupts cache state.
5. **P5-14** — copy_node recursive owner reset. Missing it silently
   breaks scene serialization for deep subtrees.
6. **P5-27** — canonicalization measurement. Under-budgeted if new
   mutators emit noisy diffs; kill-switch invariant per user memory
   (P2-06 pattern).

### 4.4 Commit cadence

Commit after each WI passes acceptance check. Pattern:
- `refactor(phase-5-WI-00): extract _route_command`
- `feat(phase-5-WI-02): batch command`
- `test(phase-5-WI-03): phase-5-batch.sh`
- `docs(phase-5): post-ship doc sync` (single commit for P5-28)

Phase 5 retro at a single commit (P5-26). Post-retro, P5-28 updates
docs in a separate commit.

### 4.5 What NOT to do in Phase 5

- Do not widen `invoke_method` allowlist beyond SceneReplicationConfig
  methods already in dict; sub_resource_property extension REUSES
  existing dict lookup.
- Do not implement batch rollback. Deferred per design §10 Q1.
- Do not add implicit cache invalidation via `resources_reimported`.
- Do not widen `connect_signal` to cross-scene / autoload targets.
- Do not cache `scene_root`, `EditorFileSystem`, or node refs across
  commands.
- Do not run phase-5-* tests before phase-1/2/3/4 regression passes.
  P5-24 is a gate, not optional.
- Do not defer P5-00 refactor. `batch` blocks on it.
- Do not rename `_dispatch_command` — channel.gd binds it by name.
- Do not add method-signature validation to connect_signal in v1.
  Documented behavior: existence-only.

---

## 5. Effort summary

| Block | Time |
|---|---|
| Pre-feature refactor + fixture | 1h 45min |
| batch | 3h |
| find_nodes + find_resources | 3h 30min |
| signals (list + connect + disconnect + tests) | 3h 30min |
| LRU + close + flush + probe + tests | 2h 15min |
| copy_node + tests | 2h |
| extends + rotation + sub_resource + misc tests | 3h 30min |
| Dispatch wiring + sad-path + regression | 1h 30min |
| Canonicalization measurement (P5-27) | 1h |
| Iterate to green + retro | 4-5h |
| Doc sync (P5-28) | 1h |
| **Total** | **~21-26h = 5-6.5 focused days** |

Optimistic: 18h. Pessimistic: 28h.

---

## 6. Open questions — RESOLVED after Opus + codex review

All 8 open questions from v1 are now answered. Reviewer agreement noted.

1. **P5-00 scope**: **Keep `_dispatch_command` as outer function name**
   (channel.gd binds it via Callable). Extract the match block into new
   `_route_command(cmd, args)`. Gate checks stay in `_dispatch_command`
   and run BEFORE `_route_command` call. Batch sub-dispatch calls
   `_route_command` directly (no re-gate per sub). Targeted test:
   pre-gate error (EDITOR_NOT_READY) still fires at outer entry.

2. **Batch deadline**: **SAME absolute deadline propagated unchanged**
   (not equal-split). Matches existing P1-09 `_past_deadline`
   convention which treats `_deadline_ms` as absolute timestamp.
   Batch also checks `Time.get_ticks_msec() > outer_deadline` between
   sub-commands for sub-commands without cooperative timeout (most
   mutators). Both reviewers aligned.

3. **Signal fixture script parity**: **Two separate files**
   (signal_receiver.gd + signal_emitter.gd). Test intent stays
   explicit; method discovery is per-script. Both reviewers aligned.

4. **copy_node deep-tree cost**: **No hard cap in v1.** Document the
   bound in design. Retro gate tests small subtrees (≤20). If horde
   shooter hits pathological scenes, add cap in Phase 6. Both
   reviewers aligned.

5. **LRU MAX_CACHE_SIZE**: **Static 100 for v1.** Configurable
   `set_cache_size` adds API surface without demand. Both reviewers
   aligned.

6. **P5-00 regression strategy**: **Full phase-1/2/3/4 regression +
   one targeted unit test** for EDITOR_NOT_READY firing at outer
   `_dispatch_command` entry. Codex flagged: integration-only is
   insufficient for pre-route failures.

7. **find_resources walking cost**: **Warn in response metadata**
   when `scanned > 100` + add deterministic lexicographic sort.
   Documentation alone loses to silent drift. Codex F7 adjustment
   applied.

8. **Sub_resource allowlist**: **Reuse existing INVOKE_METHOD_ALLOWLIST
   dict** (mutation.gd:551). Already a class→method map. No refactor
   needed; sub_resource_property path just swaps target_class value
   before lookup. Opus F9 verified by reading existing code.

---

## 7. Ship criteria

Phase 5 ships when:
1. All WIs P5-00 through P5-28 acceptance-checked.
2. Phase-5 retro gate §3: all boxes checked.
3. Canonicalization gate P5-27 passed (≤3 line-diff delta per mutator).
4. `docs/production-review.md` updated with Phase 5 feature surface.
5. `docs/command-reference.md` regenerated.
6. README updated with new command list + batch deadline semantics note.
7. `docs/future-work.md` Tier entries marked SHIPPED.
8. Phase-4 stress extended with a batch-based variant (500 mutations
   in single batch, wall-clock logged; not a gate).

No feature creep mid-phase. Any scope addition → Phase 6 design cycle.

---

## 8. Review findings applied (v1 → v2)

**Opus sub-agent findings applied:**
- F1 (CRITICAL) Batch deadline absolute not equal-split → P5-02
  acceptance + §4.2 + §6 Q2 + retro gate case 9
- F2 (HIGH) invoke_method runaway → batch inter-sub-command deadline
  check in §4.2 + retro gate case 9
- F3 (HIGH) P5-22 missing deps → expanded blocked-by to all feature WIs
- F4 (HIGH) Canonicalization invariant unproven → new WI P5-27
- F5 (HIGH) was_connected vs was_already_connected → P5-08 explicit
  contracts (connect returns was_already_connected, disconnect returns
  was_connected)
- F6 (HIGH) P5-00 timing → keep `_dispatch_command` name, extract
  `_route_command`; gate stays in outer
- F7 (MEDIUM) Doc sync WI missing → new WI P5-28
- F8 (MEDIUM) P5-08 estimate → bumped 1h → 1.5h (rejected split to
  separate WIs; churn without material value)
- F9 (MEDIUM) Q8 allowlist already works → §6 Q8 answer + P5-20
  acceptance explicit reuse note
- F10 (MEDIUM) P5-01 fixture shape → explicit tree post-condition in
  acceptance
- F11 (MEDIUM) P5-20 _node_has_property cross-module → P5-20 acceptance
  explicit preload InspectionCommands
- F12 (MEDIUM) Retro gate holes → added signal-target-drift assertion,
  LRU promotion ordering, canonicalization measurement
- F13 (LOW) P5-09 grep is actual proof → moved to §4.3 position 3
- F14 (LOW nitpicks) descendant_count → applied

**/codex findings applied:**
- F1 (CRITICAL) Batch deadline absolute → aligned with Opus F1
- F2 (HIGH) Retro gate "FIFO" wording → changed to "LRU eviction of
  least recently touched" with explicit touch-then-overflow test
- F3 (HIGH) copy_node locked-spec cases → P5-14 acceptance + P5-15
  tests expanded to all §6 cases
- F4 (HIGH) Path canonicalization → accepted path-string normalization
  (collapse `//`, strip trailing `/`) in P5-04; rejected invoking
  P2-06 gate for runtime paths (P2-06 is about .tscn diff, not path
  parsing)
- F5 (HIGH) Rotation second-round → P5-18 + P5-19 explicit behavior
  (remove existing .1, rename, recreate main, swallow errors) + double
  rotation test
- F6 (HIGH) 10× speedup flaky → demoted to informational benchmark in
  P5-03 case 10 + retro gate
- F7 (MEDIUM) find_resources .tres vs .res + ordering → P5-05 scans
  .tres only (documented) + lexicographic sort + warning metadata
- F8 (MEDIUM) list_signals schema weak → P5-07 exact schema in
  acceptance + P5-09 shape assertion
- F9 (MEDIUM) signal signature validation → documented existence-only
  in P5-08 + retro gate note
- F10 (MEDIUM) invoke_method sub_resource negative cases → P5-21 5-case
  matrix including allowlist-vs-wrong-class
- F11 (MEDIUM) global-to-global inheritance → P5-17 new sub-case with
  fixture helper
- F12 (LOW) Estimate too aggressive → total bumped 18-22h → 21-26h;
  iterate-to-green buffer bumped 2-3h → 3-4h; two new WIs added
  (P5-27, P5-28)

**Rejected:**
- Opus F8 split disconnect to separate WI (churn without value; bump
  estimate instead).
- Codex F4 as originally framed — P2-06 is the .tscn-diff gate, not a
  path-parser gate. Accepted the underlying concern (path alternate
  spellings) via explicit normalization in P5-04.

**Verdict:** v2 addresses every CRITICAL and HIGH finding. Plan is
green for implementation after one final re-read.
