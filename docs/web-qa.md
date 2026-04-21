# godot-pack-edit — web-research factual Q/A

**Source:** `docs/godot-pack-edit-design.md` v2.1 + `docs/godot-pack-edit-dev-plan.md` v2.
**Method:** validation against official Godot 4.6 XML class docs (authoritative), Godot GitHub issues, community reports.
**Scope:** factual claims only; not re-reviewing design decisions or sequencing.
**Date:** 2026-04-20.

Note: `docs.godotengine.org` rejected direct fetch (403). All doc claims verified via raw XML on `github.com/godotengine/godot/tree/4.6/doc/classes/`, which is what the docs site renders from — same source of truth.

---

## INVALID (claim doesn't hold up — must fix)

### 1. `property_set_sync` and `property_set_watch` are DEPRECATED in 4.6

- **Doc claim, §4.2 invoke_method allowlist:** Lists 5 SceneReplicationConfig methods including `property_set_sync(NodePath, bool)` and `property_set_watch(NodePath, bool)`.
- **Web evidence:** `modules/multiplayer/doc_classes/SceneReplicationConfig.xml` on branch 4.6. Both methods carry deprecation tags. Deprecated siblings: `property_get_sync`, `property_get_watch`. Live replacements: `property_set_replication_mode(NodePath, int)` (enum: 0=off, 1=always=sync-equivalent, 2=on_change=watch-equivalent) and `property_set_spawn(NodePath, bool)` for spawn-time replication.
- **Impact:** The allowlist lists two deprecated methods as first-class primitives. Workflow #1 ("SceneReplicationConfig for MultiplayerSynchronizer") should target `property_set_replication_mode` + `property_set_spawn` instead — those are the non-deprecated ones that cover the same semantics. Leaving the deprecated ones in the allowlist still "works," but means godot-pack-edit will emit calls Godot itself will stop supporting (likely removed 4.7+). P2-18 acceptance test will pass today and break later. Update §4.2 table and the allowlist before P2-18 is coded.

### 2. `CACHE_MODE_REPLACE` "preserves identity" claim is subtly wrong

- **Doc claim, §4.3 + §6.9:** "refreshes the in-memory instance's data from disk while preserving identity (existing scene refs don't break)."
- **Web evidence:** `doc/classes/ResourceLoader.xml` on 4.6: CACHE_MODE_REPLACE = "Like CACHE_MODE_REUSE, but … Those already in the cache, **as long as the loaded and cached types match**, have their data refreshed from storage into the already existing instances. **Otherwise, they are recreated as completely new objects.**" Also issue #92778 (open, reported 4.3.dev6, no fix in 4.6 per current GitHub status): "CACHE_MODE_REPLACE does not work" — users report it sometimes returns the original cached instance without the refresh.
- **Impact:** Identity preservation is **type-conditional**, not unconditional. If the on-disk .tres changes its script (different class_name; realistic during refactor), CACHE_MODE_REPLACE creates a new Resource — existing scene refs to the old one break. §6.9 should add: "Identity preserved only when on-disk class matches cached class; class-change is treated as fresh load." Also, add a P3-01 acceptance sub-check: class-swap external edit still returns something usable (not an error) and surface `stale_cache_detected` + a new field for class change. Issue #92778 is a separate live bug; consider P3-10 stress-running the CACHE_MODE_REPLACE code path against multiple rapid external edits to confirm the refresh actually fires in 4.6.

### 3. `filesystem_changed` signal is NOT a reliable post-save barrier

- **Doc claim, §7 #14 + P2-09:** "Plugin waits for `EditorFileSystem.filesystem_changed` signal OR polls `is_scanning()` up to 15s after save."
- **Web evidence:** Proposal #2131 (godot-proposals) — the explicit issue that motivated that proposal is that **`filesystem_changed` does NOT fire when the editor modifies a file itself**. It only fires on external (OS-level) filesystem changes. Issue #46893 + #54864 additionally report that `is_scanning()` returning false does **not** guarantee import is complete — it can transition false → true → false during an import storm. The 4.6 XML doc text ("Emitted if the filesystem changed") is too vague to contradict this.
- **Impact:** P2-09's current wait logic is partially load-bearing and partially superstition. For an **in-editor save** (which is what auto-save does), `filesystem_changed` may never fire → 15s timeout every time → every save waits the full poll ceiling → severe latency hit. Recommended fix: use `EditorInterface.get_resource_filesystem().update_file(path)` immediately after `save_scene`/`save_scene_as` to force a refresh, then poll `is_scanning()` with a **max 2s** cap, not 15s. Do NOT rely on `filesystem_changed` as the primary barrier. Also the retro gate ("EDITOR_SCANNING never appears after a successful save") may be vacuously met if the signal just never fires.

### 4. Hot-reload flakes: real AND the workaround is `_enable_plugin`/`_disable_plugin`, not cold restart

- **Doc claim, §6.12:** "Godot 4.x editor-plugin hot-reload is flaky: `_exit_tree` doesn't always fire, autoload state leaks."
- **Web evidence:** Issue #111379 confirms hot-reload breakage with `_exit_tree` not firing cleanly in 4.6. Issue #55391 + community consensus: the correct pattern for autoload-owning plugins is `_enable_plugin`/`_disable_plugin` overrides (user-initiated toggle), NOT `_enter_tree`/`_exit_tree` (engine-initiated). §3.3 shows the plugin doing `_enter_tree`/`_exit_tree` setup.
- **Impact:** The claim about hot-reload brokenness is correct, but the plugin structure uses the less-reliable pair. Two consequences:
  - If a user ever disables the plugin via Project Settings (vs cold-restart of the editor), `_exit_tree` won't run channel cleanup, leaving stale `ready`/`heartbeat` files.
  - §4.5 ("Do not do real work in `_enter_tree()` beyond timers/state bootstrap") is good advice but incomplete — channel dir creation, timer start, and state-machine wiring should all move to `_enable_plugin` to survive the edge case. `_enter_tree` should only restart timers after an editor reopens. Low-probability bug for the target use case (cold-start only), but documenting the gap in §6.12 is cheap insurance.

---

## QUESTIONABLE (partial / edge cases exist / needs caveat)

### 5. `Node.owner` "mandatory for serialization" — true but incomplete

- **Doc claim, §4.2:** `create_node` MUST set owner or silent data loss; also §7 risk framing.
- **Web evidence:** `doc/classes/Node.xml` + `doc/classes/PackedScene.xml` on 4.6 confirm "owned sub-nodes only" rule. BUT issue #90823 (open, reported 4.2, no fix visible) reveals an additional trap: **nodes added at runtime to a non-root node do not serialize regardless of owner**, in some scenarios (the reporter specifically notes "the exact way the owner is set does not matter"). This is runtime-side, but a variant of the bug can surface in the editor when adding children to child nodes (not scene root) via PackedScene.pack().
- **Impact:** Low to medium. The main mitigation (always set owner to scene_root) matches what #90823's workarounds recommend. But P2-22's retro gate ("reopen-after-save persists for ALL mutators") should specifically test **creating grandchildren** (depth-2+ from root), not just depth-1, to catch the issue-#90823 shape. Add a sub-case to P2-20 test #1.

### 6. `ClassDB.instantiate()` behavior for user classes: practical warning missing

- **Doc claim, §4.2:** "Engine path uses `ClassDB`. Script-class path uses `ProjectSettings.get_global_class_list()` + `load(path).new()`. v1 of this doc incorrectly conflated these via `ClassDB.instantiate` — that returns null for user script classes."
- **Web evidence:** `doc/classes/ClassDB.xml` confirms instantiate() only covers engine-registered classes. Issue #71744 confirms custom classes are not in ClassDB. **Trap:** Issue #77402 documents that `ClassDB.can_instantiate()` returns **true** for some user classes despite `instantiate()` returning null, so `can_instantiate` is not a safe pre-check. The dual-path helper as written uses `ClassDB.class_exists` as the gate — that's safer than `can_instantiate`, but the doc should call out "don't use `can_instantiate`" explicitly so a later refactor doesn't switch to it.
- **Impact:** Low, but P2-02 acceptance should verify explicitly: user class name passes `class_exists` = false → falls through to global class list path. Otherwise an innocent refactor to `can_instantiate` on a future developer's watch breaks the create-node flow for WeaponData-style classes.

### 7. 4.6 canonicalization: LIVE regression right now

- **Doc claim, §7 #2 + §4.2 gate:** Phase 2 hard gate ≤20 filtered diff lines. Q-A options (a/b/c) if exceeded.
- **Web evidence:** Issue #115971 (open, **reported February 6 2026, no fix visible as of now**, no PR linked): "Scenes created in 4.5.1-stable do not export deterministically in 4.6-stable unless you re-save them." Root cause: non-deterministic `unique_id` generation added in PR #106837. Issue #112332 tracks duplicate unique_id bugs. Longstanding issues #5889 and #18283 document persistent sub_resource reordering in TSCN/TRES on save.
- **Impact:** The HIGH risk severity in §7 #2 is correctly calibrated — this is not speculation, it's an open 4.6 bug. Two practical notes:
  - Any fixture .tscn the team creates in pre-4.6 will be non-deterministic on first 4.6 save (re-save "cures" it). P2-07's three new fixtures should be **created and saved once in 4.6** before P2-06 measurement, or the first diff will look huge purely because of this regression and not because of godot-pack-edit's behavior. Add a P2-07 acceptance note: "all fixture scenes pre-saved in 4.6 to stabilize unique_id."
  - The Q-A (b) option ("pin Godot to a patch version with better format stability") is fragile given this regression was just **introduced** in 4.6-stable. Pinning back to 4.5.1 avoids the bug but loses 4.6 features the horde shooter targets. Q-A (a) scope reduction is the more likely exit — document that up front.

### 8. NTFS rename-onto-existing — confirmed for directories, documented-but-behaving for files

- **Doc claim, §3.2 + §7 #17:** "Godot's `DirAccess.rename` fails on Windows NTFS if the target exists."
- **Web evidence:** Issue #114267 (open, 4.5.1, Dec 2025): confirms `DirAccess.Rename` fails when overwriting an **existing directory** on Windows, because `dir_access_windows.cpp` only checks `file_exists` not `dir_exists` before the rename syscall. Files *are* overwritten correctly per implementation. Docs (`DirAccess.xml`) claim "will be overwritten" generically — documentation-implementation mismatch for the directory case.
- **Impact:** The pre-delete pattern is correct **defensively** and costs nothing extra. But the exact failure mode is slightly different from what the design doc implies: files actually do overwrite OK on NTFS via Godot's implementation; directories don't. Since the channel files (`command.json`, `result.json`, `command.processing`) are all files, the real-world bite is smaller than §7 implies — the pre-delete is insurance against future directory-rename use cases, not a 4.6 bug. Low-priority doc cleanup: clarify in §3.2 that pre-delete is cheap belt-and-suspenders, not fixing an active file-level bug.

### 9. `await get_tree().process_frame` inside command handlers — works, but editor context has caveats

- **Doc claim, P1-09:** "Each command runs inside a bounded loop; `await get_tree().process_frame` between iterations."
- **Web evidence:** Forum + issue #109505 confirm the pattern works in-editor for EditorPlugin scripts. Issue #86286 notes that some scene-tree operations need **two** process_frame awaits to settle. Issue #92855 cautions against mixing thread signal emits with awaited process_frame — not relevant here since the plugin runs main-thread-only.
- **Impact:** Pattern holds. Single `await` may be insufficient after specific ops (scene change, filesystem scan trigger). Plan to extend P1-09's yield to **two** `await get_tree().process_frame` after any op that triggers a scene-tree mutation. Not a blocker; a polish note.

### 10. Git Bash POSIX → Windows path translation: assumption is correct but MSYS_NO_PATHCONV can interfere

- **Doc claim, §3.2 + §7 #17 implicit:** "Wrapper normalizes to Windows-native `C:/Users/...` before writing channel files, same as `godot-pack-run` does."
- **Web evidence:** MSYS2 auto-translates `/c/...` → `C:\...` when invoking native Windows binaries (confirmed via pascallandau.com reference). But this auto-translation only fires when a native exe is launched — it does NOT affect path strings written into files like `command.json`, which is exactly the channel use case. Godot reads the JSON on its own; it never went through MSYS's arg translation. So wrapper-side explicit `posix_to_windows()` IS required, matching godot-pack-run.
- **Impact:** Claim stands. Caveat for P1-21 test: if the test runner ever invokes the wrapper with `MSYS_NO_PATHCONV=1` in the env, auto-translation is disabled on exe-arg translation too, which can mask/unmask bugs. Unit test should assert behavior with and without that env var. Low-priority.

---

## CONFIRMED (claim holds; citation included)

### 11. `EditorInterface.save_scene_as()` returns void in 4.6

- **Doc claim, §4.2:** "the method returns void in 4.6" + explicit verification logic via `file_exists` + `scene_file_path`.
- **Web evidence:** `doc/classes/EditorInterface.xml` on branch 4.6: `<return type="void" />`. Also confirms `save_scene` returns `int` (Error enum), which the doc does not claim but is worth knowing for completeness.
- Status: correct.

### 12. Reserved Node.name chars: `. : @ / " %` exactly right

- **Doc claim, §4.2 + error type INVALID_NODE_NAME:** "Godot reserves chars `. : @ / " %`."
- **Web evidence:** `doc/classes/Node.xml` on 4.6: "When a node's name is changed, these characters are replaced with underscores: `.`, `:`, `@`, `/`, `"`, `%`. In particular, the `@` character is reserved for auto-generated names."
- Status: correct, verbatim match. P2-13 can rely on this exact set.

### 13. `get_global_class_list()` returns dict-array with `class`/`base`/`language`/`path`/`icon`

- **Doc claim, §4.1/§4.2:** `list_global_classes` uses `ProjectSettings.get_global_class_list()` → returns `[{name, base, language, path, icon}]`.
- **Web evidence:** `doc/classes/ProjectSettings.xml` on 4.6: fields are `class` (NOT `name`), `base`, `language`, `path`, `icon`.
- Status: **minor field-name error** — doc says `name` but actual field is `class`. Not design-breaking; P1-19 acceptance ("Returns WeaponData, EnemyData, test_target") is still meetable, but the serializer needs to emit `"name": cls["class"]` or change the output field name. Cheap doc fix.

### 14. `Node.reparent()` owner rules

- **Doc claim, §4.2:** "`Node.reparent()` in 4.6 preserves owner only if the new location is still in the owner's subtree."
- **Web evidence:** `doc/classes/Node.xml` on 4.6: "The node's [member owner] is preserved if its owner is still reachable from the new location (i.e., the node is still a descendant of the new parent after the operation)."
- Status: exact match. Plugin's cross-scene reparent owner-reassign logic (§4.2) is correct.

### 15. `--headless` on Windows cannot render via `get_viewport().get_texture()`

- **CLAUDE.md context claim:** "`--headless` + `get_viewport().get_texture()` returns null on Windows."
- **Web evidence:** Godot forum "Godot 4's `--headless` is not the same as Godot 3's `--no-window`" — 4.x `--headless` disables the rendering backend entirely, not just the window. So texture grabs return null/blank; confirmed across 4.x, no 4.6 change.
- Status: confirmed. Not a plan claim directly, but reaffirms the "Option A autoload-writes-PNG" Phase 5 approach.

### 16. `filesystem_changed` exists; `is_scanning()` exists (as API)

- **Doc claim, P2-09:** methods + signal exist.
- **Web evidence:** `doc/classes/EditorFileSystem.xml` on 4.6 lists both. Semantics is where the issue lies (see INVALID #3), not existence.
- Status: API exists. Usage pattern needs revision (see #3).

### 17. `ClassDB.class_has_method()` exists and is suitable for API drift probes

- **Doc claim, §4.5:** "Do not skip `ClassDB.class_has_method()` probes on editor API calls."
- **Web evidence:** `doc/classes/ClassDB.xml` on 4.6: `class_has_method(class: StringName, method: StringName, no_inheritance: bool = false) -> bool`.
- Status: confirmed; signature matches.

### 18. FileAccess atomic-write-and-swap is a real Godot pattern

- **Doc claim, §3.2:** atomic rename pattern for channel writes.
- **Web evidence:** `OS.set_use_file_access_save_and_swap()` + PR #98361 "Sync filesystem before rename during atomic write" confirms Godot's own save system uses a temp-write-then-rename pattern with fsync. So Godot's internal saves are atomic. The wrapper + plugin's channel writes use the same pattern explicitly. Consistent.
- Status: confirmed. Plan's channel protocol mirrors engine convention.

---

## UNVERIFIABLE (no authoritative source found in search)

### 19. Editor lifecycle state-machine timings (§3.1 table)

"Warm-restart 20s / cold-start 60s / up to 120s on import storm" — couldn't find community benchmarks specific to 4.6 editor on Windows. The numbers look reasonable based on 4.x forum posts, but exact calibration will have to come from P1-25's real measurements on the fixture. Proceed with the defaults; widen `--ready-timeout 600` if first measurement exceeds.

### 20. `EditorFileSystem.filesystem_changed` firing after in-editor save via EditorInterface.save_scene()

Tangentially related to INVALID #3 but distinct: proposal #2131 is explicit that the signal misses **scene modifications**, but it's unclear whether a call that goes through `EditorInterface.save_scene()` (which is higher-level than manual FileAccess writes) emits the signal. Untestable without a running 4.6 + harness. Build a one-off probe in P1-02's plugin scaffold to empirically verify before committing to the P2-09 barrier pattern.

### 21. `.godot/editor_cache/` lock contention after ungraceful exit

§6.11 claims "zombie editor holds `.godot/editor_cache/` lock and blocks next launch." Plausible from community reports about editor cache corruption, but no specific 4.6 reproduction found. Proceed with the SIGKILL + cleanup pattern — at worst it's slight over-engineering.

### 22. project.godot `[editor_plugins]` line re-read on restart vs cached

P1-13 + §3.3 assume editing `project.godot` and restarting picks up the change. Community consensus (search result for "plugin is broken on install… requires restart Godot") suggests editor restart is the reliable path; hot-toggling via set_plugin_enabled is flaky per issue #1659. The plan is correct to restart between runs; no caching issue found.

---

## Priority summary for the build

**Must fix in design before coding P2:**
1. Swap `property_set_sync`/`property_set_watch` in allowlist → use `property_set_replication_mode` + `property_set_spawn` (INVALID #1).
2. Revise P2-09 save barrier: don't rely on `filesystem_changed` firing; short-circuit with `EditorFileSystem.update_file(path)` + 2s `is_scanning()` cap (INVALID #3).
3. Qualify §6.9 CACHE_MODE_REPLACE identity: type-conditional, not unconditional (INVALID #2).
4. Move channel-dir bootstrap to `_enable_plugin` override; minimize `_enter_tree` to timer restarts (INVALID #4).

**Should fix in doc before coding:**
5. `get_global_class_list` field name is `class`, not `name` (CONFIRMED #13).
6. Note that P2-07's fixtures must be created/saved once in 4.6 to stabilize `unique_id` before P2-06 measurement (QUESTIONABLE #7).
7. Add depth-2+ child test to P2-20 retro (QUESTIONABLE #5).
8. Flag `ClassDB.can_instantiate` as untrustworthy for user classes; lock in `class_exists` gate (QUESTIONABLE #6).

**Nice to have:**
9. Extend P1-09 yield to two `process_frame` awaits after scene mutation ops (QUESTIONABLE #9).
10. Document that Q-A (b) option (pin patch) is fragile given 4.6 unique_id regression; Q-A (a) is the realistic exit (QUESTIONABLE #7).

Total checks: 22. INVALID 4, QUESTIONABLE 6, CONFIRMED 8, UNVERIFIABLE 4.

## Sources

- [EditorInterface.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/EditorInterface.xml)
- [Node.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/Node.xml)
- [PackedScene.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/PackedScene.xml)
- [ResourceLoader.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/ResourceLoader.xml)
- [ClassDB.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/ClassDB.xml)
- [ProjectSettings.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/ProjectSettings.xml)
- [EditorPlugin.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/EditorPlugin.xml)
- [EditorFileSystem.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/doc/classes/EditorFileSystem.xml)
- [SceneReplicationConfig.xml on 4.6 branch](https://raw.githubusercontent.com/godotengine/godot/4.6/modules/multiplayer/doc_classes/SceneReplicationConfig.xml)
- [Issue #115971 — 4.6 tscn non-determinism](https://github.com/godotengine/godot/issues/115971)
- [Issue #112332 — duplicate unique_id](https://github.com/godotengine/godot/issues/112332)
- [Issue #92778 — CACHE_MODE_REPLACE does not work](https://github.com/godotengine/godot/issues/92778)
- [Issue #90823 — PackedScene non-root child save gap](https://github.com/godotengine/godot/issues/90823)
- [Issue #114267 — DirAccess.rename Windows directory overwrite](https://github.com/godotengine/godot/issues/114267)
- [Issue #111379 — plugin disable/re-enable crash](https://github.com/godotengine/godot/issues/111379)
- [Issue #55391 — autoload singleton plugin lifecycle pitfalls](https://github.com/godotengine/godot/issues/55391)
- [Issue #77402 — can_instantiate false positive for user classes](https://github.com/godotengine/godot/issues/77402)
- [Issue #71744 — ClassDB does not include custom classes](https://github.com/godotengine/godot/issues/71744)
- [Proposal #2131 — filesystem_changed signal gap](https://github.com/godotengine/godot-proposals/issues/2131)
- [Issue #115698 — mark_scene_as_unsaved reload saved scene](https://github.com/godotengine/godot/issues/115698)
- [Issue #46893 — EditorFileSystem scan reentrancy crash](https://github.com/godotengine/godot/issues/46893)
- [Issue #86286 — change_scene_to needs two process_frame awaits](https://github.com/godotengine/godot/issues/86286)
- [PR #98361 — sync filesystem before rename atomic write](https://github.com/godotengine/godot/pull/98361)
- [Forum — 4's --headless vs 3's --no-window](https://forum.godotengine.org/t/godot-4s-headless-is-not-the-same-as-godot-3s-no-window-it-cant-render-in-the-backend/1394)
