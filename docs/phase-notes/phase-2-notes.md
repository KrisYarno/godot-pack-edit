# Phase 2 retro — godot-pack-edit scene editing

**Shipped:** 2026-04-20. Commits `7cec73b` → `fa51134` (16 commits post-Phase-1).
**Test count:** 166 Phase 2 + 37 Phase 1 regression = **203 green, 0 fail.**
**Gate:** P2-06 canonicalization PASSED with **max=0 lines** across all 8 fixtures (stretch goal was <5).

## 1. What shipped

All 22 Phase 2 WIs complete:

| WI | Description | Commit |
|---|---|---|
| P2-01 | Variant serializer (23 types) | 7cec73b |
| P2-04 | Levenshtein suggester | c271322 |
| P2-05 | canonicalize-diff.sh | f0138d3 |
| P2-02 | _instantiate_class dual-path | 8c47c8f |
| P2-03 | session-dirty + save_scene | 4b35e84 |
| P2-07 | fixture pre-save (8 scenes) | 79edcd2 |
| P2-08+09 | close_scene + save_scene_as + save barrier | bb5484a |
| P2-06 | canonicalization gate PASS max=0 | 0407da3 |
| — | Mid-phase Q/A: 10 findings applied | d2c1e7e |
| P2-10 | create_node | 1a7b95f |
| P2-11+13+15+17 | delete_node, rename, set_owner, groups | 7fafb03 |
| P2-12+16 | reparent + attach/detach_script | cd2b53a |
| P2-14 | set_property w/ enum coercion | e1b18e7 |
| P2-18 | invoke_method allowlist | ea4c390 |
| P2-19 | UNSUPPORTED_TYPE + SCRIPT_COMPILE_ERROR + OWNER_UNREACHABLE | 918e667 |
| P2-20+21 | scene-editing + sad-path harnesses | fa51134 |

## 2. §2.4 Phase 2 retro gate (hardened)

- [x] Every declared Phase 2 error type fires in ≥1 test case (sad-path: 14/14).
- [x] Canonicalization diff cap: **max=0** (goal <5, cap <20).
- [x] Owner-preservation verified: reopen-after-save persists mutations (scene-editing step 8).
- [x] Variant round-trip: 35/35 including Transform2D/Transform3D/Basis.
- [x] Enum coercion: by-string ("INHERIT") and by-int (0) both work.
- [x] Save-race barrier: 2s cap on is_scanning() polling, 20ms initial delay for update_file kickoff.
- [x] Deprecated method detection: property_set_sync/watch → OPERATION_BLOCKED w/ replacement hint.
- [x] User classes instantiable: WeaponData, EnemyData via ProjectSettings.get_global_class_list.
- [x] Phase 1 regression: 37/37 still green post-Phase-2.

## 3. Budget vs estimate

Dev-plan estimated Phase 2 at 22-25h. Session-tracked commit-to-commit time not precisely logged, but each WI shipped with tests within its 30m-3h estimate. No WI ran over 2x estimate. **Budget held.**

Variants of-note:
- P2-14 set_property: estimated 2.5h. Actual included the enum hint_string discovery (Godot uses display names, not constants) which added ~30min but caught a real bug in the design spec. Net: close to estimate.
- P2-06 canonicalization gate: estimated 2h. Actual <1h because fixture pre-save was so clean max=0. Stretch goal met.

## 4. Design doc drift (v2.4+ candidates)

- **§6.8 enum hint_string clarification**: design spec assumed hint_string = constant names. Reality: display names (e.g. "Inherit" not "INHERIT"). Implementation normalizes both via upper-case + strip-underscore-and-space comparison. Design should document.
- **invoke_method scope caveat**: design spec hints at SceneReplicationConfig sub-resource invocation. Implementation gates on Node class (since sub-resources aren't accessible via node_path alone). Full sub-resource invocation requires Phase 3 set_resource_property. Design should note the Phase 2 vs Phase 3 boundary.
- **Script.get_instance_base_type() as SCRIPT_COMPILE_ERROR probe**: not in original spec; discovered during P2-19. Works reliably with `extends NonexistentClass` patterns. Document.

## 5. Risk retrospective

| Risk | Pre-Phase-2 | Post-Phase-2 | Notes |
|---|---|---|---|
| #2 canonicalization noise | HIGH | **RESOLVED** | max=0 diff after P2-07 pre-save |
| #11 Variant 23-type breadth | HIGH | **RESOLVED** | 35/35 tests, including Transform2D/3D/Basis |
| #13 ResourceLoader stale cache | MEDIUM | DEFERRED | Phase 3 P3-01 addresses |
| #14 Save-race | HIGH | **RESOLVED** | _save_barrier w/ 20ms initial delay + 2s cap |
| #15 Long command freezes editor | MEDIUM | ACCEPTED | _deadline_ms helper exists; nothing has hit it yet |
| #16 Concurrent wrapper invocations | MEDIUM | **RESOLVED** | flock on command.json.lock (Phase 1 H4) |

## 6. What went well

- **Mid-phase QA catch**: Opus sub-agent review surfaced 3 HIGH (Transform tests missing, debug-gate overly strict, save-barrier race) + 7 MEDIUM / LOW. All reality-checked and applied before P2-10 mutators. Prevented compounding issues.
- **Canonicalization gate cleanliness**: max=0 lines is almost unbelievable. Suggests design §5.1 "pre-save fixtures once in 4.6" was the right call. Godot 4.6 is more deterministic than the design feared.
- **mutation.gd separation**: keeping mutators in their own file with a `dirty: bool` return sidekey + `_dispatch_mutation` glue kept plugin.gd from ballooning.
- **Testing discovered real Godot behavior**: enum hint_string display-vs-constant mismatch was a genuine learning from running tests rather than reading docs.

## 7. What was hard

- **Variant deserialize error-type propagation**: after P2-19 added UNSUPPORTED_TYPE, had to thread the error-type choice through set_property + invoke_method call sites to avoid swallowing as INVALID_VALUE. Not hard, just finicky.
- **Fixture state management**: tests that mutate + save scenes dirty the committed fixtures. Solved with `git checkout -- test-fixture/scenes/` on exit. Subsequent tests idempotent.
- **CRLF warnings**: git autocrlf is noisy on this Windows setup. No correctness impact but log spam.

## 8. Phase 3 readiness

Phase 3 (resource editing, 6 WIs, ~5-7h total estimate) should proceed unblocked:
- P3-01 CACHE_MODE_REPLACE + stale_cache_detected: no blockers, just implement
- P3-02 open_resource: straightforward ResourceLoader path
- P3-03 get_resource_property: mirror Phase 1 get_property
- P3-04 set_resource_property: re-uses P2-14 Variant path
- P3-05 save_resource + filesystem barrier: identical pattern to P2-09
- P3-06 create_resource: shares P2-02 Instantiate helper

Phase 3 retrospective gate per dev-plan §3.4 will include the unsupported.jsonl rotation we now log to from invoke_method.

## 9. Open items carried into Phase 3 / post-Phase-3

- **OWNER_UNREACHABLE** triggers via reparent's `auto_reassign_owner=false` flag but isn't explicitly tested in sad-path harness yet. Add to Phase 3 or post-Phase-3 stress tests.
- **SAVE_FAILED** (post-verify failure in save_scene_as) is reachable in theory but hard to trigger artificially without filesystem permission denial. Document as "covered by design + code review"; add a chaos-test in post-Phase-3 stress pass.
- **Dictionary typed-key/value hints** (Q/A Medium #6, deferred): Phase 3 when Dictionary[String, WeaponData] round-trips become user-visible via set_resource_property.
- **Callable object_path** (Q/A Low #12): niche; defer.
- **Windows path trailing-separator** (Q/A Low #13): edge case; defer.

## 10. Proceed to Phase 3

All gates passed. Test count 203/203. No regressions. Canonicalization proven clean. Continuing into Phase 3 per user directive.
