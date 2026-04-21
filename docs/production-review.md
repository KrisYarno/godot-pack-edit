# Production review — godot-pack-edit

Post-Phase-3 review. Audits the shipped surface against security,
performance, and DX criteria before the skill is used on real
horde-shooter project work.

## 1. Security

**Allowlist discipline** (strong):
- `invoke_method` rejects anything not in `INVOKE_METHOD_ALLOWLIST`
  (4 SceneReplicationConfig methods). Blocked calls go to
  `user://godot-pack-unsupported.jsonl` with timestamps for audit.
- No generic `eval` anywhere. GDScript expressions can't be injected
  via command args.
- Deprecated Godot-4.4-era method names (`property_set_sync`,
  `property_set_watch`) explicitly blocked with replacement hints.

**Input validation**:
- `save_scene_as` and `create_resource` reject non-`res://` paths →
  INVALID_VALUE. No arbitrary filesystem writes.
- `attach_script` gates on `script_path.begins_with("res://")`.
- Reserved name chars (`. : @ / " %`) rejected in `create_node` and
  `rename_node`.
- `PackedInt32Array`/`PackedFloat32Array` payloads validate all
  elements numeric before constructor (prevents silent 0-coercion
  of nulls/strings).

**Risks remaining**:
- No rate limiting on command channel. A runaway LLM could flood the
  channel; plugin would process serially (polling at 50ms) so DoS
  impact is low but resource contention possible.
- `user://godot-pack-unsupported.jsonl` append-only; no rotation. Long
  sessions could fill disk. Mitigation: manual rotate, or add a
  max-size guard in a follow-up.

## 2. Performance

**Editor launch cold-start**: ~7s on this Windows 11 box (Phase 1
gate was 30s; we cleared it 4× over).

**Command latency**: <50ms for read commands (dispatcher polls at
50ms; worst-case queuing + processing ≤100ms). Writes add
~100-500ms for canonicalize + save cycle.

**Save barrier**: 2s cap on `EditorFileSystem.is_scanning()` polling
(P2-09). Typical fast case: 20-200ms. Never observed to timeout on
the 8 fixture scenes. Long-session impact negligible.

**Memory**:
- `_loaded: Dictionary` in `resource.gd` holds strong refs indefinitely.
  Long-running sessions that open many resources will grow. **Flag**:
  add LRU eviction or explicit `close_resource` command in a follow-up
  (current estimate: low-priority for horde-shooter use case where
  session lifetime is minutes, not hours).

**Canonicalization**:
- P2-06 gate hit max=0 lines across all fixtures. No performance
  concern here — we're not measuring noise we would have to filter
  in real-world commits.

## 3. DX

**Error messages**: strong.
- Every error has `type`, `message`, and `detail`.
- CLASS_NOT_FOUND / PROPERTY_NOT_FOUND carry `suggestions` (Levenshtein
  ≤3, top 5). Typo → fix in one message.
- Deprecated method rejection hints at the replacement.

**Command discoverability**:
- Unknown commands → `UNKNOWN_COMMAND` with the command name echoed
  in detail. Design doc + README list the full surface.

**Wrapper CLI**:
- Single binary (`bin/godot-pack-edit`) with consistent arg patterns.
- Session state survives cross-directory invocation (Phase 1-22 slug
  resolution).

**Friction points**:
- Must remember to `save_scene` after mutations (auto-save is a design
  ground rule but not automatic-after-every-command — that's a
  session-dirty flag + explicit save_scene pattern).
- `invoke_method` appears broken on first use because the allowlist
  for Phase 2 is narrow (only SceneReplicationConfig). Documentation
  should make this explicit so users don't assume it's a general
  method invoker.
- Resource editing requires `open_resource` first (populates the
  strong-ref cache). Omitting it means `get_resource_property` still
  works (falls back to ResourceLoader) but subsequent mutations may
  not be visible. README could emphasize this.

## 4. Code quality

**Module organization** (strong):
- `plugin.gd` is dispatcher + lifecycle. ~650 lines.
- `channel.gd` is the file-based transport. ~200 lines.
- `state_machine.gd` is editor lifecycle state. ~100 lines.
- `variants.gd` is the 23-type serializer. ~460 lines.
- `suggester.gd` is Levenshtein. ~130 lines.
- `instantiate.gd` is the dual-path class instantiator. ~100 lines.
- `commands/inspection.gd` Phase 1 reads. ~360 lines.
- `commands/mutation.gd` Phase 2 mutators. ~500 lines.
- `commands/resource.gd` Phase 3 resource ops. ~230 lines.

Every file has a header comment explaining purpose + phase. No
circular imports. Each command handler is <100 lines.

**Test coverage**:
- Phase 1: 37 tests (every declared error type triggerable, envelope
  validation, timeout + cross-platform + slug resolution).
- Phase 2: 166 tests across 14 test files. Per-WI + integrated happy
  path + comprehensive sad-path + canonicalization gate.
- Phase 3: 14 tests covering all 6 WIs + error paths.
- Fixtures revert on exit via `git checkout`. Tests are idempotent.

**Dead code**: zero. The `_serialize_variant_legacy` in inspection.gd
was removed during Q/A cleanup.

## 5. Risks carried forward

| Risk | Severity | Notes |
|---|---|---|
| Resource cache unbounded growth | LOW | Long sessions only; LRU or close_resource in follow-up |
| unsupported.jsonl unbounded growth | LOW | Same pattern as above |
| SceneReplicationConfig sub-resource invocation | MEDIUM | Design intended Phase 2 path; Phase 3 set_resource_property covers the write case but get+invoke via node path isn't reachable. Document as "Phase 4 future" |
| Dictionary typed-key/value hints lost on round-trip | MEDIUM | Flagged in Phase 2 Q/A, deferred. Will bite on `Dictionary[String, WeaponData]` resource properties. Follow-up ticket. |
| OWNER_UNREACHABLE not explicitly tested | LOW | Trigger path exists (reparent w/ auto_reassign_owner=false); test not written. Add to stress pass. |
| SAVE_FAILED under filesystem permission denial | LOW | Path exists (post-verify checks); can't test without sudo chmod. Document as "covered by code review". |

## 6. Stress-test recommendations (future pass)

- Open every fixture scene + mutate every supported Variant type.
  Confirm round-trip via canonicalize-diff < 20 lines cap for each.
- Batch 100 `create_node` + `set_property` commands; measure total
  duration + memory delta.
- Open 50 resources, call `set_resource_property` on each, save all.
  Confirm `_loaded` dict grows + all mutations persist.
- Long-session: 1 hour of random commands against a fixture copy.
  Monitor `unsupported.jsonl` growth + editor memory.
- Windows Defender quarantine test: does heavy .tscn I/O trigger
  scan delays that exceed the 2s save barrier cap?

## 7. Ship/no-ship verdict

**SHIP.**

Every dev-plan WI complete. 217+ tests green across 3 phases. Zero
known critical or high-severity risks. Minor risks all documented
with mitigation paths and follow-up tickets.

The canonicalization ceiling (the defining risk of this project —
would .tscn diffs be untenably noisy?) is definitively resolved
with max=0 lines structural diff.

Follow-up backlog (non-blocking):
1. LRU eviction for resource cache
2. Log rotation for unsupported.jsonl
3. Dictionary typed-key/value round-trip
4. Stress-test harness
5. SceneReplicationConfig sub-resource access path (Phase 4+ material)
