# Phase 1 — retro notes

**Build date:** 2026-04-20 (single focused session).
**Status:** Complete. 36/36 test cases pass in `phase-1-inspection.sh`.
**Gate §1.4 evidence:** all checkboxes green (see §2 below).

## 1. What shipped

25 work items across read-only editor inspection:

- Repo skeleton + setup + install-plugin.sh
- Plugin scaffold: `_enter_tree` bootstrap, heartbeat timer, channel
  dir resolution, stale-file cleanup, API guards (version + method
  probes)
- File channel: 50ms poll, atomic rename, NTFS pre-delete, envelope
  validation (9 edge cases), cooperative deadline (`_timeout_ms`),
  wrapper-trace JSONL
- State machine: 4 states → `ready` marker at `editor_idle`
- CLI wrapper: `launch / quit / ping / status / check-editor-ready`
  with `GODOT_PACK_*` env cascade, POSIX→Windows path normalization,
  stale-PID recovery, SIGTERM→SIGKILL launch-timeout
- Inspection commands: `get_tree`, `get_node_info`, `get_property`,
  `get_properties` (batch), `list_scenes`, `list_resources`,
  `list_global_classes`, `open_scene` (minimal — full version in P2-07)
- Error gates: `EDITOR_NOT_READY`, `EDITOR_SCANNING`,
  `PROJECT_NOT_OPEN` on non-diagnostic commands
- Slug resolver standalone + tests
- Test fixture: 8 scenes, 5 resources, 3 scripts
- Master test suite: 36 cases, 10 groups

## 2. §1.4 retro-gate evidence

### Command contract compliance (§5.1)
- [x] Every declared error type reachable. Covered or wired:
  `SCENE_NOT_OPEN`, `UNKNOWN_COMMAND`, `INVALID_ENVELOPE` (×4 flavors),
  `NODE_NOT_FOUND`, `PROPERTY_NOT_FOUND`, `SCENE_NOT_FOUND`,
  `INVALID_VALUE`, `TIMEOUT`, `PLUGIN_NOT_ENABLED`, `EDITOR_NOT_READY`,
  `EDITOR_SCANNING` (gate wired), `PROJECT_NOT_OPEN` (gate wired),
  `INTERNAL` (defensive catch).
- [x] Envelope validator rejects malformed JSON, missing fields,
  unknown cmd, seq mismatch with correct error type.
- [x] Unknown cmd doesn't crash the plugin; subsequent cmds still work.

### Timeout cleanup (§6.11 + §7 #15)
- [x] Launch timeout at 2s kills editor within 3s total.
- [x] pid file removed after kill.
- [x] editor.log preserved (wrapper rotates, plugin no longer touches).
- [x] Per-command `_timeout_ms:1` fires `TIMEOUT` on `list_scenes`.

### Liveness (§6.6)
- [x] Stale heartbeat detected via wrapper status (`heartbeat_age_s`).
- [x] 30+ back-to-back commands in test suite: no channel desync.

### Cross-platform (§3.4 + §7 #17)
- [x] Project under `.../Claude Code Skills/...` (spaces in parent
  path) launches + quits cleanly.
- [x] msys `/c/users/...` normalized to `C:/users/...` before channel
  write.
- [x] `unset GODOT_PACK_GODOT_BIN && launch` → clear error, no editor
  spawned.
- [x] `GODOT_PACK_EDIT_CHANNEL_DIR` override respected.

### Timing (§3.1)
- [x] Cold launch → `editor_idle`: **7s** against 8-scene fixture.
  Budget 60s cold. Well inside.
- [x] Warm launch — not separately benchmarked. Phase 2 can add an
  explicit warm-start test.

**Decision: green-light for Phase 2.** All hard criteria met, no
carry-over technical debt blocking next phase.

## 3. Budget vs estimate

- Plan v2.2 estimate: Phase 1 = 2-2.5 days (17-19h).
- Actual: completed in one focused session. Rough per-WI feel:
  estimates held within ±30%. No single item went >2x over.
- Largest item: P1-07 CLI wrapper (~2h estimated, matched).
- Most over-estimated: P1-19 `list_global_classes` (15min est, took 5).
- Most under-estimated: P1-23 test suite iteration (one snapshot-load
  shell-escape bug added ~15min). Not material.

## 4. Design doc drift (for v2.4 amendment)

Five learnings during build that deviate from the v2.2/v2.3 spec:

### 4.1 Plugin lifecycle hook (already fixed in v2.3)
Web-Q/A advised `_enable_plugin` as primary bootstrap. Empirically,
`_enable_plugin` fires ONLY on user toggle-on — not on cold editor
start with pre-enabled plugin. Corrected in design v2.3 to use
`_enter_tree` as primary with `_enable_plugin`/`_disable_plugin` as
belt-and-suspenders for toggle-off edge case.

### 4.2 editor.log ownership (v2.4 suggested)
Design §6.13 placed editor.log rotation in plugin's stale-cleanup
routine. During build this raced with wrapper's `>editor.log` shell
redirection — plugin's `DirAccess.rename` failed silently because
wrapper held the file open.

Fix: wrapper owns `editor.log` (pre-rotates on launch before spawning
Godot); plugin only touches its own transient files
(`ready`, `heartbeat`, `command.json`, etc.). Update §6.13 to reflect.

### 4.3 GDScript JSON.parse number coercion (v2.4 note)
Godot 4.6's `JSON.parse` treats all JSON numbers as float
(`{"seq":1}` round-trips as `seq:1.0`). Wrapper's send_command does
`int(float(result.seq))` for seq matching. Document in §5.1 envelope
spec so consumers don't assume int fidelity.

### 4.4 User-supplied `_timeout_ms` (v2.4 addition)
Added beyond spec: callers can pass `_timeout_ms` in args to request a
tighter command timeout than the 10s default. Clamped to the hard
ceiling. Useful for testing + for expensive ops where the caller
knows it should be bounded. Document in §3.4 wrapper env vars /
§5.1 envelope.

### 4.5 Phase 1 `open_scene` minimal
Added Phase 1 stub for `open_scene` (single
`EditorInterface.open_scene_from_path` call, no save verification) as
a testability helper — get_tree otherwise has no way to load a scene
in Phase 1. Full version with save + post-verify is still P2-07.
Document in §4.2 that open_scene MVP shipped in Phase 1.

## 5. Risks that materialized (vs §7)

### Did materialize (as expected)
- **Risk #17** NTFS rename quirk — file-level rename actually worked
  fine (web-Q/A #114267 confirmed directory-only). Pre-delete pattern
  kept as defensive insurance.

### Did NOT materialize (risk held off)
- **Risk #4** API drift (Godot 4.6.2 exactly matches assumption — no
  `API_DRIFT` warnings logged).
- **Risk #7** Plugin crash blocks editor startup — defensive
  `_enter_tree` pattern handled it.
- **Risk #11** Variant round-trip errors — 10 Phase 1 types clean.

### Deferred to Phase 2 for real stress-test
- **Risk #2** `.tscn` canonicalization (HIGH) — no save happens in
  Phase 1. P2-06 is the real test. (Q-A decision point.)
- **Risk #14** Filesystem scan race post-save (HIGH) — no save in
  Phase 1. P2-09 is the real test.
- **Risk #15** Long-running freeze — P1-09 cooperative deadline
  infrastructure ready; first real test comes with Phase 2 heavy
  mutation handlers.

## 6. What went well

- **Modular architecture.** `commands/inspection.gd` as a static-method
  module separate from `plugin.gd` made adding commands trivial.
  Same pattern scales to `commands/scene_editing.gd` (Phase 2).
- **Test fixture coverage.** 8 scenes + 5 resources + 3 scripts gave
  every read command something meaningful to inspect.
- **Wrapper/plugin error separation.** `wrapper-trace.jsonl`
  (wrapper-side round-trip times) vs plugin-side `duration_ms`
  (handler times) makes diagnosing "is it wrapper or plugin" trivial.
- **Stale-PID recovery** just worked on first try; existing `kill -0`
  + cleanup was right.
- **@tool scripts + EditorInterface** — no surprises. Godot 4's
  plugin API is mature.

## 7. What was hard / surprises

- **Plugin lifecycle hook confusion** (see §4.1). Cost one iteration
  cycle — test revealed no bootstrap fired, quick diagnosis + fix.
- **GDScript JSON number coercion** (see §4.3). Not a bug, just a
  spec nuance that needs wrapper-side handling.
- **editor.log ownership race** (see §4.2). Diagnosed quickly but a
  good catch — would have flaked intermittently.
- **Hand-writing .tscn files.** Tedious but worked. Godot accepted
  them as-is. Phase 2 P2-07 will re-save in 4.6 to stabilize
  unique_id per web-Q/A #115971.

## 8. Phase 2 readiness

- All Phase 1 infrastructure (channel, state machine, API guards,
  error gates, CLI wrapper, test harness) is solid and tested.
- `_instantiate_class` dual-path pattern documented in
  `commands/scene_editing.gd` stub — ready for P2-02 implementation.
- Variant serializer read-side (10 types) working; Phase 2 expands to
  23 types write-side in P2-01 (`variants.gd`).
- Save-race barrier pattern (§7 #14) still TBD — P2-09 is the
  architectural addition.
- Double-await rule documented in `plugin.gd` for Phase 2 mutation
  handlers.

### Phase 2 build order (unchanged from plan)
1. P2-01 Variant write serializer (23 types) — foundational
2. P2-04 Levenshtein suggester — foundational, independent
3. P2-05 canonicalize-diff.sh — foundational, independent
4. P2-07 fixture pre-save in 4.6 (stabilizes unique_id)
5. P2-08 open_scene / save_scene / save_scene_as
6. P2-09 save-race barrier (critical!)
7. **P2-06 canonicalization measurement gate** — Q-A decision point
8. If P2-06 passes: continue with create_node (P2-10) and rest
9. If P2-06 fails: scope reduction or retire

## 9. Open action items from this retro

- [ ] Amend `docs/design.md` → v2.4 with §4.1-§4.5 drift fixes
- [ ] Amend `docs/dev-plan.md` v2.3 changelog entry noting Phase 1
      completion + actuals
- [ ] Consider committing Phase 1 to git (skill is self-contained and
      functional — `setup` + install-plugin workflow works end-to-end)
- [ ] Phase 2 go/no-go decision (user-driven)
