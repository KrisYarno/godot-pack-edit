# godot-pack-edit — dev plan (Phase 1-3)

**Source:** `docs/godot-pack-edit-design.md` v2.
**Scope:** Detailed work items with effort estimates for MVP (Phase 1-3).
**Estimation basis:** Solo part-time, realistic (not optimistic). See §0
for why estimates differ from design doc §11.
**Date:** 2026-04-20 (draft v2, post-/codex adversarial review).

---

## 0. Estimation notes

Design doc §11 estimates: Phase 1 ~half-day, Phase 2 ~full-day, Phase 3
~half-day; total ~3 days. Plan v1 revised to ~6-7d. Post-/codex, v2
revises to ~8-10d saner baseline with 10-12d pessimistic branch.

Sources of delta vs design doc:

- Design doc assumed happy-path coding with no iteration.
- Actual Godot editor-plugin dev has irreducible debug cycles on first
  touch (hot-reload flakes per §6.12, API discovery, error-path
  verification).
- Canonicalization measurement (P2-canon-early) cost is data-dependent;
  could trigger Q-A scope-reduction mid-phase.
- Phase 2 iterate-to-green is the largest wildcard (3-4h alone). First
  time wiring a full EditorPlugin with file channel, state machine, and
  15 command handlers — error surfaces you don't hit until stress-test.
- **v2:** envelope validation, API guards, timeout impl, save-race
  barrier, and cross-platform tests were missing from v1. Adding them
  bumps Phase 1 by ~8h and Phase 2 by ~3h. See §5 for reconciliation.

Honest estimates make phase retros actionable. Optimistic estimates
force false "over budget" signals and mask real progress.

**Time unit convention:** "day" = 4h focused work (part-time scope).

---

## 1. Phase 1 — Read-only inspection

**Goal:** Editor boots, plugin loads, channel works, 11 read-only
commands return expected JSON, infrastructure is stress-tested for
malformed input + timeouts + concurrent wrappers.

**Completion gate:** `test/phase-1-inspection.sh` passes all cases
covering: happy path (11), envelope validation (5), timeouts (2),
cross-platform (4), slug resolution (3), stale-PID recovery (1).

### 1.1 Work items

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P1-01 | Repo skeleton (§9 layout) + setup script | — | 30min | `~/.claude/skills/godot-pack-edit/` mirrors layout; setup runs green |
| P1-02 | Plugin scaffold: plugin.cfg + plugin.gd with `_enter_tree` primary bootstrap + `_exit_tree` primary teardown + heartbeat. `_disable_plugin` runs idempotent teardown as belt-and-suspenders for toggle-off. v2.3 empirical correction from prior v2.2 placement in `_enable_plugin`. | P1-01 | 45min | Editor starts, plugin logs `bootstrap: resolving channel dir` + `bootstrap complete`, heartbeat file refreshes every 1s with pid/ts/ready_state, `ready.state` = `plugin_loaded`; channel dir = `~/.godot-pack/projects/{slug}/godot-edit-channel/` |
| P1-03 | File channel (channel.gd): atomic rename, seq counter, 50ms poll, NTFS pre-delete | P1-02 | 1.5h | Seed `command.json` from wrapper, plugin reads + writes `result.json` with matching seq; round-trip < 200ms |
| P1-04 | **NEW: Envelope validator (wrapper + plugin side)** | P1-03 | 1h | Malformed JSON → `INVALID_ENVELOPE`; missing `seq/cmd`/unknown `cmd` → `INVALID_ENVELOPE`/`UNKNOWN_COMMAND`; seq-mismatch ignored on wrapper; partial-write recovery (truncated command.json discarded, plugin waits for full file) |
| P1-05 | State machine (state_machine.gd): 4-state tracker, writes `ready` + `ready.state` at state 4 | P1-02 | 1h | State transitions logged; `ready` written only at `editor_idle` |
| P1-06 | **NEW: API guards (version check + method probes)** | P1-02 | 45min | Plugin `_enter_tree` checks `Engine.get_version_info().minor == 6`; wraps each editor API call with `ClassDB.class_has_method()`/`has_method()` probe; logs `API_DRIFT` warning to editor.log on miss |
| P1-07 | CLI wrapper: `bin/godot-pack-edit` with launch / quit / ping | P1-03, P1-05 | 2h | Ports godot-pack-slug + `posix_to_windows`; launch waits for `ready` with --ready-timeout; handles missing `GODOT_PACK_GODOT_BIN` with clear error; sets up env var resolution cascade (see §4.6) |
| P1-08 | **NEW: Launch-timeout kill + cleanup** | P1-07 | 45min | On ready-timeout: SIGTERM editor, wait 5s, SIGKILL; remove pid file; rotate editor.log → editor.log.1; return error with log path. Verified via unit test with `--ready-timeout 5` against a deliberately-slow plugin |
| P1-09 | **NEW: Plugin-side per-command timeout + yield** | P1-03 | 1h | Each command runs inside a bounded loop; `await get_tree().process_frame` between iterations in `get_tree`/filesystem walks; **double-await after any scene-tree mutation op** (Godot issue #86286: single await insufficient post-mutation); default 10s command timeout → `TIMEOUT` error written to result.json; editor doesn't freeze |
| P1-10 | **NEW: Dual-spawn recovery (stale-PID)** | P1-07 | 45min | Launch detects stale pid file (process exists with wrong name OR doesn't exist); reclaims or errors cleanly. Secondary lock via process-by-PID check even when state dir is gone (per §6.5) |
| P1-11 | **NEW: Wrapper-side structured trace log** | P1-07 | 30min | Every wrapper→plugin round-trip logs `{ts, seq, cmd, duration_ms, outcome}` to `~/.godot-pack/projects/{slug}/godot-edit-channel/wrapper-trace.jsonl`. Tail-friendly; separates wrapper bug from plugin bug |
| P1-12 | Test fixture project: 8 scenes + 5 resources + 3 scripts (§8.1) | — | 1h | Committed at `test-fixture/`; `godot --editor --path` opens cleanly |
| P1-13 | install-plugin.sh idempotent plugin enable in project.godot | P1-02 | 30min | Re-run leaves `[editor_plugins]` line once; disabled plugin gets re-enabled |
| P1-14 | Lifecycle commands impl: ping, status, check_editor_ready, quit | P1-03, P1-05, P1-07 | 45min | All return JSON per §4.1; check_editor_ready surfaces `ready_state` |
| P1-15 | get_tree + scene tree JSON serializer (includes `owner_path` per §5.2) | P1-14 | 1h | Output matches `test/expected/simple_hierarchy.json` |
| P1-16 | get_node_info | P1-14 | 30min | Returns path, class, script, groups, owner_path, property_names, method_names |
| P1-17 | get_property + get_properties (batch): primitive Variant serializers for 6 types | P1-14 | 1h | int, float, Vector3, String, NodePath, Resource round-trip correctly |
| P1-18 | list_scenes + list_resources: filesystem walk | P1-14 | 30min | Returns abs paths; 8 scenes + 5 resources from fixture |
| P1-19 | list_global_classes | P1-14 | 15min | Returns WeaponData, EnemyData, test_target |
| P1-20 | Error result wiring: all Phase 1 error types from §5.1 | P1-14 | 45min | EDITOR_NOT_READY, EDITOR_SCANNING, SCENE_NOT_OPEN, PROJECT_NOT_OPEN, PLUGIN_NOT_ENABLED, TIMEOUT, INTERNAL, INVALID_ENVELOPE, UNKNOWN_COMMAND each triggerable; all populate `error.type`/`message`/`detail` |
| P1-21 | **NEW: Cross-platform wrapper tests** | P1-07, P1-12 | 1h | Tests: msys `/c/...` paths normalize to Windows; paths with spaces in project dir survive launch; missing `GODOT_PACK_GODOT_BIN` → clear error; `GODOT_PACK_EDIT_CHANNEL_DIR` override works; project path with `C:\` prefix vs `C:/` both work |
| P1-22 | **NEW: Slug resolver tests** | P1-07 | 30min | Slug is deterministic per project path; collision resistance across sibling projects (fixture + dummy); matches design doc expected slug format |
| P1-23 | phase-1-inspection.sh: complete test matrix | P1-15 through P1-22 | 1.5h | Happy path (11); envelope validation (5: malformed JSON, missing seq, missing cmd, unknown cmd, seq mismatch); timeout behavior (2: launch kill + command yield); cross-platform (4 from P1-21); slug (3 from P1-22); stale-PID recovery (1) |
| P1-24 | Stored expected JSON snapshots in test/expected/ | P1-15 | 30min | Snapshots checked in; diffs on regression highlighted |
| P1-25 | Run suite, iterate to green | P1-23, P1-24 | 2-2.5h | All test cases green; cold-launch timing validated |

### 1.2 Suggested sequence

1. **Parallel:** P1-01, P1-12 (skeleton + fixture, independent)
2. **Serial:** P1-02 (plugin scaffold; blocks many downstream)
3. **Parallel after P1-02:** P1-05 (state machine), P1-06 (API guards), P1-13 (install script)
4. **Serial:** P1-03 (channel; depends on P1-02)
5. **Serial:** P1-04 (envelope validator; depends on P1-03)
6. **Serial:** P1-07 (wrapper; depends on P1-03 + P1-05)
7. **Parallel after P1-07:** P1-08 (launch-timeout), P1-09 (command-timeout), P1-10 (stale-PID), P1-11 (trace log)
8. **Serial:** P1-14 (lifecycle commands; first E2E handshake)
9. **Parallel after P1-14:** P1-15, P1-16, P1-17, P1-18, P1-19, P1-20 (command impls + errors)
10. **Parallel:** P1-21, P1-22 (cross-platform + slug tests)
11. **Serial:** P1-23 → P1-24 → P1-25 (test matrix, snapshots, iterate)

**Dependency fix from v1:** P1-13 (install-plugin.sh, formerly P1-07)
no longer listed "parallel with P1-02" — it's serial after P1-02 and
parallel with P1-05/P1-06 (same level, all three depend on P1-02).

### 1.3 Phase 1 total: ~17-19h = 2-2.5 days

### 1.4 Phase 1 retro gate (hardened)

After P1-25 green, PROVE each (not just "did architecture hold?"):

**Command contract compliance (ties to §5.1):**
- [ ] Every declared Phase 1 error type fires in a dedicated test case.
- [ ] Envelope validator rejects malformed JSON, missing fields,
      unknown cmd, seq mismatch with the right error type.
- [ ] Unknown cmd doesn't crash the plugin; subsequent cmds still work.

**Timeout cleanup (ties to §6.11 + §7 #15):**
- [ ] Launch timeout at 5s kills the editor process within 10s.
- [ ] pid file removed after kill.
- [ ] editor.log rotated to editor.log.1.
- [ ] Per-command timeout fires on a deliberately-slow command; editor
      doesn't freeze; next cmd works.

**Liveness (ties to §6.6):**
- [ ] After killing editor via OS, wrapper detects stale heartbeat
      within 5s; `status` command reports `running: false`.
- [ ] Rapid sequence of 50 ping commands back-to-back: all succeed,
      no channel desync.

**Cross-platform (ties to §3.4 + §7 #17):**
- [ ] Project at `C:/path with spaces/game/` launches + saves + quits
      cleanly.
- [ ] msys `/c/users/...` path normalized to `C:/users/...` before
      channel write; plugin opens the right project.
- [ ] `unset GODOT_PACK_GODOT_BIN && godot-pack-edit launch` exits with
      clear error, no editor process spawned.

**Timing (ties to §3.1):**
- [ ] Cold launch < 60s.
- [ ] Warm launch < 20s.

**Decision:** Green-light Phase 2, fix design + re-retro, or retire.
Any checkbox not provably green = architecture suspect.

---

## 2. Phase 2 — Scene editing

**Goal:** 15 mutating commands wire up; auto-save proves out with
proper post-save barrier; canonicalization hard gate measured EARLY
(not at end); 23-type Variant round-trip verified.

**Completion gate:** `test/phase-2-scene-editing.sh` happy path +
`test/phase-2-sad-path.sh` (expanded to 15 error cases) both pass.
Canonicalization gate passed mid-phase (P2-06).

### 2.1 Work items

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P2-01 | Variant serializer/deserializer for 23 types (§5.3) | Phase 1 | 3h | Round-trip test per type; shorthand `vector3:x,y,z` + `color:#rrggbb` accepted; typed `Array[WeaponData]` round-trips; nested Dictionary round-trips |
| P2-02 | `_instantiate_class` dual-path helper (ClassDB + get_global_class_list) | P2-01 | 1h | Engine class (Node3D) + user class (WeaponData) both instantiate; CLASS_NOT_FOUND for unknown; **gate on `ClassDB.class_exists`, NOT `ClassDB.can_instantiate`** — Godot issue #77402: `can_instantiate` returns true for some user classes that `instantiate()` then returns null for |
| P2-03 | Session-dirty flag + auto-save infra (§6.2) | P2-01 | 45min | Post-mutate hook saves scene; save_scene no-op when flag false |
| P2-04 | Levenshtein suggester (suggester.gd), ≤3 distance, top-5 | — | 45min | `Nod3D` → `[Node3D, Node2D]`; no false-positive matches at dist 4+ |
| P2-05 | canonicalize-diff.sh: strips UID + float-format noise | — | 1h | Output < 20 lines on round-trip save of fixture scenes; integration with P2-06 |
| **P2-06** | **EARLY canonicalization measurement + Q-A gate decision** | **P2-05, P2-08** | **2h** | **FAIL-FAST: after `open_scene` + `save_scene_as` work, measure untouched round-trip diff on all fixture scenes. Median + p95 reported. If >50 lines, STOP Phase 2 build, trigger Q-A (b)/(c) decision before spending on 14 more commands.** |
| P2-07 | New fixture scenes: with_replication, with_typed_array_export, with_groups | — | 1.25h | Per §8.1 expansion; all load cleanly in fixture; **all fixture scenes pre-saved once in 4.6** to stabilize `unique_id` (Godot issue #115971: 4.6-stable non-determinism on first 4.6 save of pre-4.6 files; would make P2-06 measurement look huge for an unrelated reason) |
| P2-08 | open_scene + close_scene + save_scene (session-dirty aware) + save_scene_as (post-verify via `file_exists` + `scene_file_path`) | P2-03 | 1.25h | Scene becomes active; close returns to blank; save_scene_as returns `verified: true`; SAVE_FAILED on verification miss |
| P2-09 | **NEW: Post-save filesystem barrier (§7 #14, v2.2 revised)** | P2-08 | 1h | After every save, plugin calls `EditorInterface.get_resource_filesystem().update_file(path)` immediately, then polls `is_scanning()` capped at **2s** (NOT 15s — reduced because `filesystem_changed` signal doesn't fire for editor-initiated saves per godot-proposals #2131; original 15s wait would timeout on every auto-save). Back-to-back `create_node`+`create_node` test passes 50 consecutive runs without flakes. EDITOR_SCANNING error NEVER appears after a successful save. |
| P2-10 | create_node with MANDATORY `set_owner(scene_root)` | P2-02 | 1h | `owner_path` non-null in result; `get_node_info` confirms; reopen preserves node |
| P2-11 | delete_node (guards root delete) | P2-10 | 30min | Non-root delete works; root delete → INVALID_OPERATION |
| P2-12 | reparent with owner reassignment on cross-scene | P2-10 | 1h | Same-scene: `owner_reassigned: false`; cross-scene: `owner_reassigned: true` and reopen persists |
| P2-13 | rename_node with reserved-char rejection (`. : @ / " %`) | P2-10 | 30min | Valid rename works; reserved char → INVALID_NODE_NAME |
| P2-14 | set_property (full Variant deserialization + enum int/string accept per §6.8) | P2-01, P2-04 | 2.5h | All 23 types round-trip; `process_mode INHERIT` + `process_mode 0` both work; enum resolution against `get_property_list()` + `ClassDB.class_get_enum_constants()` |
| P2-15 | set_owner (recovery command) | P2-10 | 15min | Reassigns owner; reopen confirms persistence |
| P2-16 | attach_script + detach_script (owner preserved) | P2-10 | 45min | Post-attach `owner_preserved: true`; reopen confirms script reference |
| P2-17 | add_to_group + remove_from_group | P2-10 | 30min | `get_node_info` reflects group set; save + reopen preserves |
| P2-18 | invoke_method with SceneReplicationConfig allowlist (**4 methods — v2.2 post-web-Q/A**: removed deprecated `property_set_sync`/`property_set_watch`; added `property_set_spawn`; `property_set_replication_mode` enum covers old sync/watch semantics) | P2-01 | 1h | Allowlist methods succeed; non-allowlist → OPERATION_BLOCKED logged to unsupported.jsonl; deprecated method call (e.g. `property_set_sync`) also blocked |
| P2-19 | All new error types: CLASS_NOT_FOUND, NODE_NOT_FOUND, PROPERTY_NOT_FOUND, INVALID_VALUE, INVALID_PARENT, INVALID_NODE_NAME, OWNER_UNREACHABLE, SCRIPT_LOAD_FAILED, SCRIPT_COMPILE_ERROR, SAVE_FAILED, OPERATION_BLOCKED, UNSUPPORTED_TYPE | P2-04 | 45min | Each triggerable in sad-path test; CLASS/PROPERTY include `suggestions` |
| P2-20 | phase-2-scene-editing.sh happy path (8 tests from §8.2) | P2-08 through P2-19 | 1.5h | Single launch/quit; all 8 scenarios green; final `get_node_info` confirms owner set |
| P2-21 | phase-2-sad-path.sh (15 error cases, EXPANDED from 10 in v1) | P2-19 | 1.5h | Covers ALL declared Phase 2 error types including PROPERTY_NOT_FOUND, OWNER_UNREACHABLE, SCRIPT_LOAD_FAILED, SCRIPT_COMPILE_ERROR, UNSUPPORTED_TYPE (omitted in v1) |
| P2-22 | Run suite, iterate to green | P2-20, P2-21 | 3-4h | All tests green; final canonicalization spot-check (P2-06 was mid-phase; confirm still in cap) |

### 2.2 Suggested sequence

1. **Parallel:** P2-01, P2-04, P2-05, P2-07 (pure infra + fixture, no editor)
2. **Parallel:** P2-02, P2-03 (depend on P2-01)
3. **Serial:** P2-08 (open/save basics)
4. **Serial:** P2-09 (save barrier; must precede all mutators)
5. **Serial:** **P2-06 (EARLY CANONICALIZATION GATE — Q-A decision)**
6. **Serial:** P2-10 (create_node + owner; foundational, unblocks 11-17)
7. **Parallel after P2-10:** P2-11, P2-12, P2-13, P2-15, P2-16, P2-17, P2-18, P2-14 (last: the big one)
8. **Interleaved with cmds:** P2-19 (error types)
9. **Serial:** P2-20 → P2-21 → P2-22

**Critical change from v1:** P2-06 (canonicalization measurement) now
runs AFTER P2-08/P2-09 and BEFORE P2-10. If canonicalization fails,
Phase 2 stops before any mutating commands are built. This prevents
burning days on commands that can't ship anyway.

### 2.3 Phase 2 total: ~22-25h = 3-3.5 days

### 2.4 Phase 2 retro gate (hardened)

After P2-22 green, PROVE each:

**Canonicalization (ties to §10 Q-A):**
- [ ] P2-06 gate passed (mid-phase). Median + p95 filtered diffs for
      round-trip save on each fixture scene documented in phase-notes.
      Final spot-check after P2-22 confirms no regression.

**Save-race barrier (ties to §7 #14 + P2-09):**
- [ ] 50 consecutive back-to-back mutate+save cycles with no flakes.
- [ ] EDITOR_SCANNING never appears after a successful save.
- [ ] `open_scene immediately after save_scene` shows latest data (not
      cached stale view).

**Mutator persistence (ties to §4.2 v1 bug):**
- [ ] Reopen-after-save persists across ALL mutators: create_node,
      delete_node, reparent, rename_node, set_property, set_owner,
      attach_script, detach_script, add_to_group, remove_from_group,
      invoke_method. (Not just the first 3-4.)
- [ ] **Depth-2+ creation persists (v2.2, Godot issue #90823):**
      create_node grandchild (`/root/A/B/C`), save, reopen, verify
      `C` serialized correctly. Bug #90823 shows non-root-child
      creation can fail-to-serialize regardless of owner in some
      scenarios; explicit test case.

**Blocked-method tracking (ties to §6.3):**
- [ ] Non-allowlist invoke_method call lands in `unsupported.jsonl`
      with cmd + context.

**Variant round-trip:**
- [ ] All 23 types set + get return identical value. Typed
      `Array[WeaponData]` specifically tested — this was known edge.

**Owner bug hunting:**
- [ ] Count of `set_owner` recovery invocations during phase: 0 if
      `create_node`/`reparent` logic is right. >0 = there's a bug to
      root-cause before Phase 3.

**Decision:** Phase 3 green-light, Phase 3 with scope constraints (if
Q-A (a) triggered by canonicalization), or pivot.

---

## 3. Phase 3 — Resource editing

**Goal:** 6 resource commands wire up; CACHE_MODE_REPLACE path works
for stale-cache scenarios; workflow #2 (batch-edit N .tres files)
end-to-end; nested resource references preserved.

**Completion gate:** `test/phase-3-resource-editing.sh` passes 6 test
cases.

### 3.1 Work items

| ID | Title | Blocked by | Est | Acceptance |
|---|---|---|---|---|
| P3-01 | CACHE_MODE_REPLACE handling + stale_cache_detected + class_changed diagnostic (§6.9 w/ type-conditional caveat per v2.2) | Phase 2 | 1h | `ResourceLoader.has_cached` checked pre-load; `stale_cache_detected` flag surfaced; when cached Resource class differs from on-disk class, return `class_changed: true` with the fresh resource (per ResourceLoader.xml 4.6 type-conditional identity rule); issue #92778 stress test scheduled in P3-10 |
| P3-02 | open_resource | P3-01 | 45min | Returns class_name, properties, stale_cache_detected |
| P3-03 | list_properties | P3-02 | 30min | Returns property list with type + current value |
| P3-04 | set_resource_property (reuses Phase 2 Variant path) | P2-01, P3-02 | 45min | All 23 types work; INVALID_VALUE on mismatch |
| P3-05 | save_resource (ResourceSaver.save + post-verify + filesystem barrier) | P3-04, P2-09 | 45min | Changes grep-visible in .tres; bytes_written reported; save barrier identical pattern to P2-09 |
| P3-06 | create_resource (shares `_instantiate_class` with Phase 2) | P2-02, P3-04 | 30min | WeaponData instantiable; reopen validates class identity |
| P3-07 | reload_resource_from_disk | P3-02 | 30min | Explicit cache bypass; subsequent open_resource shows refreshed data |
| P3-08 | RESOURCE_NOT_FOUND error wiring | P3-02 | 15min | Triggered on bad path; suggestions omitted per §6.14 |
| P3-09 | phase-3-resource-editing.sh (6 tests from §8.2) | P3-02 through P3-08 | 1h | Single launch/quit; batch-edit + external-modify + nested-ref scenarios |
| P3-10 | Run suite, iterate to green | P3-09 | 1-2h | All 6 cases green |

### 3.2 Suggested sequence

1. **Serial:** P3-01 → P3-02 (infra + first command)
2. **Parallel:** P3-03, P3-04, P3-07, P3-08 (independent of P3-05/06)
3. **Serial after P3-04:** P3-05, P3-06 (both depend on P3-04)
4. **Serial:** P3-09 → P3-10

**Dependency fix from v1:** P3-05 and P3-06 are NOT parallel with
P3-04 — both depend on it (P3-05 saves what P3-04 modified; P3-06
calls set-property logic from P3-04). Sequence reflects blocked-by
table now.

### 3.3 Phase 3 total: ~6-7h = ~1-1.5 days

### 3.4 Phase 3 retro gate (hardened)

After P3-10 green, PROVE each:

**CACHE_MODE_REPLACE (ties to §6.9 + §7 #13):**
- [ ] External edit (sed on .tres while plugin alive), call
      `open_resource`: returns `stale_cache_detected: true` AND value
      reflects external edit.
- [ ] Scene that references the edited resource, re-opened, shows
      refreshed value (not stale cache).

**Diff quality (ties to §4.3):**
- [ ] .tres file diff after set-property is <= 2 lines (just the
      property change, nothing else).

**Nested references (ties to §8.1):**
- [ ] `with_resource_nest.tres` (3-level nested refs: pickup → weapon
      → enemy) edited at deepest level; reopen shows change; outer
      resources preserved intact.

**Workflow #2 end-to-end:**
- [ ] Batch-edit 5 .tres files in a single launch/quit in <1 min
      wall-clock.

**Horde shooter trial (Syncthing disconnected):**
- [ ] Scaffold a Brute enemy end-to-end (workflow #1 + #2 combined).
- [ ] No GodotSteam plugin interference observed (Q-B data point).
- [ ] Subjective: does skill feel ready to extend (Phase 4 signals,
      batch atomicity), or does it need architecture cleanup first?

**Decision:** Ship internal alpha → iterate via horde-shooter real
use, iterate + re-gate, or retire.

---

## 4. Cross-phase concerns

### 4.1 Test gate enforcement

Phase N+1 does not start until Phase N's test suite is green and the
retro gate's hard criteria are all checked. No mixed-phase development.
Forces genuine retro, surfaces issues early, keeps design doc honest.

### 4.2 Design doc drift policy

If Phase 1-3 build hits a case the design doc doesn't cover:
1. Stop coding.
2. Amend design doc inline (new section or bullet).
3. Resume.

Design doc is canonical spec. Plan doc describes path to build it. If
the two diverge, fix the spec, not the plan.

### 4.3 High-risk work items (REALIGNED post-/codex)

v1 flagged 5 items; /codex correctly noted the real landmines were
elsewhere. Revised list:

**Phase 1 landmines:**
- **P1-03** — file channel + atomic rename (Risk #17 NTFS quirk)
- **P1-04** — envelope validator (catches the first wrapper/plugin
  desync; ungated failure path is the worst kind)
- **P1-07** — CLI wrapper (env resolution, path normalization, PID
  handling; many subtle failure modes)
- **P1-08, P1-09** — launch + command timeouts (Risk #15; without
  these, hangs look like frozen editor)
- **P1-21** — cross-platform tests (bugs here mask until horde-shooter
  use)

**Phase 2 landmines:**
- **P2-01** — Variant 23-type round-trip (Risk #11)
- **P2-06** — canonicalization EARLY (Q-A gate; can kill Phase 2 if
  misbehaved)
- **P2-09** — save-race barrier (Risk #14; auto-save races without
  this)
- **P2-10** — create_node + owner (v1's critical bug; still high-risk
  because of cascading effect on all subsequent create scenarios)
- **P2-14** — set_property with full 23-type deserialization (complex
  edge matrix; enum int/string dual-accept has known footguns)

**Phase 3 landmines:**
- **P3-05** — save_resource barrier parity with P2-09

Allocate buffer time when these come up; do them early in their phase,
not last.

### 4.4 Commit cadence

Commit after each work item passes its acceptance check. Phase N retro
happens at a single commit. Easy to bisect when something breaks later.

Commit messages follow `test(phase-N-WI-NN): <title>` / `feat(phase-N-WI-NN):
<title>` pattern.

### 4.5 What NOT to do in build (expanded post-/codex)

- Do not parallelize across phases. Finishing Phase 1 fully before
  touching Phase 2 code beats half-done Phase 1 + half-done Phase 2.
- Do not hot-reload the plugin between edits (§6.12). Cold-restart
  editor each time.
- Do not widen `invoke_method` allowlist without updating design doc
  first.
- Do not fix canonicalization diffs by post-processing saved files.
  That hides upstream instability and destroys Phase 2 retro signal.
- **NEW: Do not cache `Node`, `Resource`, `EditorInterface`, or
  edited-scene-root references across commands.** Reacquire every time.
  Scene close/open invalidates assumptions fast; stale refs are how
  you get ghost bugs.
- **NEW (v2.3 corrected):** `_enter_tree` IS the primary bootstrap
  hook — it fires reliably on cold editor startup when plugin is
  pre-enabled, whereas `_enable_plugin` fires ONLY on user toggle-on.
  Do bootstrap in `_enter_tree`, but do NOT do work that requires the
  full editor state machine to be at `editor_idle` (§3.1). Scene-
  sensitive logic still needs to wait for state 4; just start timers +
  channel polling + state-machine wiring in `_enter_tree`.
- **NEW: Do not trust signal order on startup/shutdown.** Guard every
  callback against teardown and double-fire, especially around
  `_exit_tree`, timer cleanup, filesystem notifications. Hot-reload is
  banned in §6.12, but cold restart does not save you from shutdown
  races.
- **NEW: Do not skip `ClassDB.class_has_method()` probes on editor API
  calls.** 4.6 → 4.7 drift is cheap to detect, hard to debug after.

### 4.6 Env var resolution cascade (wrapper implementation note)

P1-07 (wrapper) resolves env vars in this order per variable:

1. CLI flag (e.g., `--project PATH`) — highest priority
2. Process env var (`GODOT_PACK_PROJECT`, etc.)
3. Reasonable default (CWD `project.godot`, resolved slug)
4. Clear error if still unresolvable

Tested in P1-21.

---

## 5. Total budget

| Phase | Est (days @ 4h) | Running total |
|---|---|---|
| Phase 1 | 2-2.5 | 2-2.5 |
| Phase 2 | 3-3.5 | 5-6 |
| Phase 3 | 1-1.5 | 6-7.5 |
| Horde shooter trial | 0.5 | 6.5-8 |
| Buffer (10-15%) | 0.5-1 | 7-9 |

**Saner baseline: ~8-9 days focused work.** Design doc §11 estimate:
~3 days. v1 plan: ~6-7d. v2 post-/codex: ~8-9d.

### 5.1 Pessimistic branch

Items that, if they surface, extend the budget materially:

| Trigger | Impact | Running total worst case |
|---|---|---|
| Phase 2 canonicalization fails P2-06 gate → Q-A (a) scope reduction + documentation | +1-2 days | 9-11 |
| Windows path / process management issues (NTFS rename flakes, pid recovery complexity, msys path edge cases) | +0.5-1 day | 9.5-12 |
| Godot 4.6 editor lifecycle flake (import storms, unexpected scan race, hot-reload discipline failure) | +0.5-1 day | 10-13 |

**Pessimistic ceiling: ~10-13 days.** If total lands above this, that's
a signal to re-retro the design, not push through.

The nominal plan is 8-9d. The pessimistic is 10-13d. Both are real —
budget for the pessimistic, measure against the nominal, retire if
above pessimistic.

---

## 6. Next actions (after plan lock)

1. Review this plan doc v2 (post-/codex). Any material objections?
2. Confirm Phase 1 scope lock → start P1-01.
3. Create `~/.claude/skills/godot-pack-edit/` repo skeleton.
4. Move `docs/godot-pack-edit-design.md` → `<repo>/docs/design.md`
   (with §8.2 test-matrix amendments applied).
5. Start P1-01 through P1-02 (serial infra).

---

## Changelog

**v2.2 — 2026-04-20 — post P1-02 empirical plugin lifecycle fix**

- P1-02 acceptance row corrected: `_enter_tree` is the primary
  bootstrap hook (fires on cold startup with pre-enabled plugin);
  `_enable_plugin` fires ONLY on user toggle-on. First test run under
  v2.1's placement of bootstrap in `_enable_plugin` showed NO channel
  dir creation. Fix verified: bootstrap via `_enter_tree` on Godot
  4.6.2-stable produces expected heartbeat + ready.state files.
- §4.5 "What NOT to do" entry about `_enter_tree` minimalism replaced
  with a nuanced version: do bootstrap in `_enter_tree` but don't
  assume editor state machine is at `editor_idle` yet.
- Budget unchanged.

**v2.1 — 2026-04-20 — post-web-Q/A sub-agent (Opus + WebSearch)**

Web-research factual validation (22 claims checked; 4 INVALID, 6
QUESTIONABLE, 8 CONFIRMED, 4 UNVERIFIABLE). Findings:
`docs/godot-pack-edit-web-qa.md`. Design.md v2.2 companion updated.

Plan corrections:

- **P1-02** bootstrap uses `_enable_plugin` primary (design §3.3
  correction, Godot issues #55391, #111379). Estimate 30min → 45min.
- **P1-09** yield pattern: double `await process_frame` after
  scene-tree mutation ops (Godot issue #86286).
- **P2-02** `_instantiate_class` explicitly gates on `ClassDB.class_exists`,
  NOT `can_instantiate` (Godot issue #77402: false positive for some
  user classes).
- **P2-07** fixture pre-save discipline: all new fixture scenes
  created/saved once in 4.6 to stabilize `unique_id` before P2-06
  measurement (Godot issue #115971 regression).
- **P2-09** save barrier pattern revised: `update_file(path)` +
  `is_scanning()` 2s cap (was 15s `filesystem_changed` wait —
  signal doesn't fire for editor-initiated saves per godot-proposals
  #2131, would timeout every auto-save).
- **P2-18** allowlist shrinks 5 → 4 methods: deprecated
  `property_set_sync`/`property_set_watch` removed (SceneReplicationConfig.xml
  4.6 deprecation tags); `property_set_spawn` added.
- **P2-22 retro gate** adds depth-2+ grandchild test case (Godot issue
  #90823: non-root-child serialize gap).
- **P3-01** adds `class_changed` field to result (CACHE_MODE_REPLACE
  type-conditional identity per ResourceLoader.xml 4.6); P3-10 includes
  stress-test for issue #92778.

**Budget delta:** P1-02 +15min, P2-07 +15min, P3-01 +15min. Phase 1
baseline 2-2.5d → 2-2.5d (absorbed). Phase 2 3-3.5d → 3-3.5d. Phase 3
1-1.5d → 1-1.5d. Total nominal 8-9d unchanged. Pessimistic branch
updated: Q-A (b) "pin Godot patch" flagged fragile due to #115971;
Q-A (a) scope reduction is the realistic fallback.

**v2 — 2026-04-20** — Post-/codex adversarial review (50K tokens, high
reasoning). 20 findings applied: 10 MUST-FIX, 6 SHOULD-FIX, 4 NICE.
Major changes:

- 8 new Phase 1 work items: P1-04 envelope validator, P1-06 API
  guards, P1-08 launch timeout kill, P1-09 command timeout + yield,
  P1-10 stale-PID recovery, P1-11 wrapper trace log, P1-21
  cross-platform tests, P1-22 slug resolver tests.
- 1 new Phase 2 work item: P2-09 save-race barrier.
- Canonicalization gate (P2-06) moved from end-of-phase to early in
  Phase 2, after `save_scene` works, before mutators built. Fail-fast.
- Phase 2 sad-path test suite expanded 10 → 15 cases (PROPERTY_NOT_FOUND,
  OWNER_UNREACHABLE, SCRIPT_LOAD_FAILED, SCRIPT_COMPILE_ERROR,
  UNSUPPORTED_TYPE added).
- Phase 1 error-matrix test cases expanded: PLUGIN_NOT_ENABLED,
  PROJECT_NOT_OPEN, TIMEOUT, INVALID_ENVELOPE, UNKNOWN_COMMAND added.
- Existing item estimates revised: P1-07 (wrapper) 1h→2h; P2-01
  (Variant) 2h→3h; P2-14 (set_property) 1.5h→2.5h; P2-06
  (canonicalization) 1h→2h.
- Retro gates §1.4/§2.4/§3.4 hardened with checkbox-style proof
  criteria (was "soft questions").
- High-risk list §4.3 realigned: startup + save-race landmines flagged;
  less-risky items demoted.
- §4.5 expanded with 4 new editor-automation traps (no stale refs,
  minimal `_enter_tree`, signal-order caution, API probe discipline).
- Pessimistic budget branch made explicit in §5.1.
- Dependency/sequence contradictions fixed: P1-13 (formerly P1-07)
  serial after P1-02, not parallel with it; P3-05/P3-06 serial after
  P3-04, not parallel with it.
- Env var resolution cascade documented in §4.6.

**Budget delta:** Phase 1 1.5d → 2-2.5d. Phase 2 2.5-3d → 3-3.5d.
Phase 3 1d → 1-1.5d. Total 6-7d → 8-9d nominal, 10-13d pessimistic.

**v1 — 2026-04-20 (superseded)** — Initial draft. 50 work items across
3 phases (17 + 23 + 10). Budget 6-7d. Pending /codex review.
