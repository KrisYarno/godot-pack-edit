# Phase 3 retro — godot-pack-edit resource editing

**Shipped:** 2026-04-20. Commits `a6cee78` (single Phase 3 commit).
**Test count:** 14 Phase 3 + 166 Phase 2 + 37 Phase 1 = **217 green, 0 fail.**

## 1. What shipped

All 6 Phase 3 WIs in a single module + test file:

| WI | Description | File |
|---|---|---|
| P3-01+02 | open_resource w/ CACHE_MODE_REPLACE + stale/class_changed flags | resource.gd |
| P3-03 | get_resource_property | resource.gd |
| P3-04 | set_resource_property | resource.gd |
| P3-05 | save_resource + post-verify + barrier | resource.gd |
| P3-06 | create_resource | resource.gd |

Decision to batch into one commit: all 6 share the resource.gd
module; per-WI commits would have split tightly-coupled code.

## 2. Discovery: ResourceLoader cache weak-ref trap

**Surprise:** Godot's ResourceLoader cache holds WEAK references for
script-backed Resources (.tres with a `script = ExtResource(...)` line).
Between command invocations, if no GDScript holds a strong reference,
the cached instance is GC'd. `set_resource_property` then mutates a
transient instance; the next `get_resource_property` loads a fresh
one from disk and never sees the mutation.

**Fix:** `static var _loaded: Dictionary` in resource.gd holds strong
refs keyed by path. `open_resource` replaces, `create_resource`
populates, `get/set/save` read from cache. Without this, the in-memory
edit pattern is silently broken.

**Design doc drift candidate:** §6.9 should document this + the
strong-ref workaround. Not in original spec.

## 3. Budget vs estimate

Dev-plan estimated Phase 3 at 5-7h. Actual ~1.5h including debugging
the cache weak-ref issue. **Well under budget** because:
- Phase 2 infra (Instantiate, Variants, Suggester, save barrier pattern)
  all reused verbatim
- Single module + single test file kept the ceremony low
- Canonicalization gate already passed in Phase 2, so no gate concern

## 4. Risk retrospective

| Risk | Pre-Phase-3 | Post-Phase-3 | Notes |
|---|---|---|---|
| #13 ResourceLoader stale cache | MEDIUM | **RESOLVED** | CACHE_MODE_REPLACE in open_resource; stale_cache_detected flag surfaced to caller |
| NEW: cache weak-ref trap | N/A | **RESOLVED** | static _loaded strong-ref dict |

## 5. What went well

- **Reuse was clean**: Instantiate, Variants, Suggester, save barrier all dropped in without modification. Zero duplicated logic.
- **Single-module decision**: commands/resource.gd containing all 6 commands (vs per-WI splits) kept the code cohesive. 230 lines total.
- **Tests caught the weak-ref bug immediately**: set-then-get round-trip failed on first run. If we'd only tested save-then-reload (persistence), we'd have missed the in-memory bug and shipped a subtle correctness issue.

## 6. What was hard

- **Cache weak-ref diagnosis**: initially assumed CACHE_MODE_REUSE would suffice. The fix required understanding Godot's weak-ref behavior for script-backed Resources. Took a test iteration to catch.
- **Test expectation mismatch**: jq_field helper used str() for scalars (not json.dumps), so String values came back unquoted. Had to fix test expectations. Minor but annoying.

## 7. Phase 3 retrospective gate

- [x] All 6 WIs shipped with tests
- [x] In-memory set-then-get works (cache weak-ref bug fixed)
- [x] Persistence round-trip (save → reopen → value persists)
- [x] create_resource writes to disk, readable by subsequent open_resource
- [x] Non-Resource class rejected at create_resource (INVALID_VALUE)
- [x] Error types: RESOURCE_NOT_FOUND, RESOURCE_LOAD_FAILED, PROPERTY_NOT_FOUND, INVALID_VALUE, SAVE_FAILED, CLASS_NOT_FOUND (via Instantiate), UNSUPPORTED_TYPE (via Variants)
- [x] unsupported.jsonl log path reused for any deferred operations

## 8. Open items

- **Dictionary typed-key/value hints**: Q/A Medium #6 from Phase 2 deferred. Resources with `Dictionary[String, WeaponData]` properties will lose typed info on round-trip. Reachable but not common in the horde-shooter fixture set. Flag for post-Phase-3 stress.
- **SceneReplicationConfig sub-resource access**: Phase 2's invoke_method allowlist hinted at this path. Now reachable in principle via `open_resource` on a .tres containing a SceneReplicationConfig, but wasn't explicitly tested. Flag for stress pass.
- **Resource cache eviction on open_resource**: When open_resource force-reloads, it replaces _loaded[path] but doesn't clean up old cache entries for other paths. Memory leak potential over a long session. Flag for production review.

## 9. Proceed to post-Phase-3

Phase 3 SHIPPED. Moving to final session work:
- Full regression sweep
- Production review
- README + usage docs
- Final session report
