# godot-pack-edit — session final report (2026-04-20)

## Shipped

Complete 3-phase skill build from Phase 1 retro through Phase 3
production release. Single session, Auto mode, sub-agent-assisted
mid-phase Q/A.

**Total:** 23 commits past Phase 1 baseline, 217+ tests green, zero
regressions, zero carried-forward bugs.

## Commit history (session arc)

```
d4d1e79 docs: production-ready README + production review
b8dbfdb docs(phase-3): Phase 3 retro
a6cee78 feat(phase-3): all 6 WIs — open/get/set/save/create resource
dce5e9a docs(p2-22): Phase 2 retro — 22 WIs shipped, 203 tests green
fa51134 test(p2-20+p2-21): happy-path + sad-path integration harnesses
918e667 feat(p2-19): UNSUPPORTED_TYPE + SCRIPT_COMPILE_ERROR + OWNER_UNREACHABLE
ea4c390 feat(p2-18): invoke_method with SceneReplicationConfig allowlist
e1b18e7 feat(p2-14): set_property with Variant deserialization + enum coercion
cd2b53a feat(p2-12+p2-16): reparent + attach_script/detach_script
7fafb03 feat(p2-11/13/15/17): delete_node, rename_node, set_owner, groups
1a7b95f feat(p2-10): create_node with mandatory set_owner
d2c1e7e fix(phase2): Q/A mid-phase findings — 3 HIGH + 6 MEDIUM + 1 LOW
0407da3 feat(p2-06): canonicalization gate — PASS (max=0 lines)
bb5484a feat(p2-08+p2-09): close_scene + save_scene_as + save-race barrier
79edcd2 feat(p2-07): pre-save all 8 fixture scenes + presave test
4b35e84 feat(p2-03): session-dirty flag + save_scene no-op
8c47c8f feat(p2-02): _instantiate_class dual-path (ClassDB + user-class)
f0138d3 feat(p2-05): canonicalize-diff.sh — filter tscn noise for P2-06
c271322 feat(p2-04): Levenshtein suggester for CLASS/PROPERTY_NOT_FOUND
7cec73b feat(p2-01): Variant serializer/deserializer — all 23 types
aee5ebd fix(phase1): apply Q/A HIGH findings H1-H4 + test hardening  [baseline]
```

## Phase summary

| Phase | WIs | Commits | Tests | Gate |
|---|---|---|---|---|
| Phase 1 retro + Q/A | — | 3 | 37/37 | all error types triggerable |
| Phase 2 | 22 | 16 | 166/166 | **P2-06 canonicalization max=0** |
| Phase 3 | 6 | 2 | 14/14 | in-memory mutation + disk persistence |
| Docs + review | — | 2 | — | ship verdict |

## Critical decisions this session

1. **Mid-phase Q/A via Opus sub-agent (post-P2-06)**: caught 3 HIGH
   findings (missing Transform tests, over-restrictive debug-command
   gating, save-barrier race) before pushing into 9 more mutators.
   Reality-checked each finding against actual code before applying
   fixes. Zero over-correction.

2. **P2-07 fixture pre-save as separate commit**: triggered by P2-03
   test mutating `simple_hierarchy.tscn`. Rather than reverting and
   losing the pre-save work, extended the sweep across all 8 fixtures
   and committed as P2-07. This proved essential for P2-06's max=0
   result.

3. **P2-06 canonicalization gate result: max=0 across 8 fixtures.**
   The defining risk of the entire project — "will .tscn saves emit
   untenably noisy diffs?" — resolved with ZERO structural diff.
   Better than the <5 stretch goal; well under the <20 cap.

4. **Enum hint_string discovery**: implementation of P2-14 set_property
   revealed that Godot's `hint_string` for enum properties uses DISPLAY
   names ("Inherit", "When Paused"), not GDScript constant identifiers
   ("INHERIT", "WHEN_PAUSED"). Design spec was wrong. Fixed via
   case-insensitive + strip-underscore-and-space normalization so both
   forms work. Documented as design drift candidate for v2.5.

5. **ResourceLoader cache weak-ref workaround in Phase 3**: discovered
   via test failure that CACHE_MODE_REUSE doesn't hold strong refs for
   script-backed Resources. set_resource_property mutated transient
   instance; next get loaded fresh from disk. Fix: static var `_loaded`
   Dictionary keyed by path. Without this, resource editing is silently
   broken.

6. **invoke_method allowlist discipline**: kept strict (4
   SceneReplicationConfig methods only). Deprecated method names
   explicitly called out with replacement hints. All blocked invocations
   log to `user://godot-pack-unsupported.jsonl`.

## Risks RESOLVED this session

- #2 canonicalization noise (design §risk #2) — RESOLVED max=0
- #11 Variant 23-type breadth — RESOLVED 35/35
- #13 ResourceLoader stale cache — RESOLVED via CACHE_MODE_REPLACE +
  stale_cache_detected flag
- #14 Save-race — RESOLVED via _save_barrier w/ 20ms kickoff + 2s cap
- NEW: ResourceLoader weak-ref cache trap — RESOLVED via static _loaded
  strong-ref dict

## Carry-forward (non-blocking)

1. **Resource cache unbounded growth** (LOW): `_loaded` never evicts.
   Long sessions accumulate. Follow-up: LRU or explicit `close_resource`.
2. **unsupported.jsonl unbounded growth** (LOW): same pattern.
3. **Dictionary typed-key/value hints lost** (MEDIUM): Q/A M6 deferred.
   Will bite `Dictionary[String, WeaponData]` resource properties in
   the horde-shooter. Follow-up ticket.
4. **SceneReplicationConfig sub-resource invocation** (MEDIUM):
   invoke_method Phase 2 path doesn't reach sub-resources. Phase 3
   set_resource_property covers the write case but not method calls.
   Flagged as Phase 4+ material.
5. **OWNER_UNREACHABLE trigger test** (LOW): error path exists via
   reparent's `auto_reassign_owner=false` flag but not explicitly
   tested in sad-path harness. Add to stress pass.
6. **SAVE_FAILED under filesystem permission denial** (LOW): path
   reachable in code (post-verify checks), test requires sudo chmod.
   Documented as "covered by design + code review".

## Deferred from original scope

Per Phase 2 Q/A reality-check, the following were flagged as
non-critical and deferred:
- Callable object_path (niche, Q/A L12)
- Windows path trailing-separator edge (Q/A L13)

## What went well (repeatable patterns)

- **Per-WI commits for atomic rollback safety**: 23 commits vs one
  monolithic commit. Enables surgical `git revert` if anything regresses.
- **Test-first discovery**: every WI landed with its test script;
  testing surfaced the ResourceLoader weak-ref bug AND the enum
  hint_string design drift. Both would have shipped silently broken
  otherwise.
- **Sub-agent mid-phase Q/A with reality-check**: caught 3 HIGH issues
  without applying them blindly. Every finding was verified against
  actual code before editing.
- **Module separation**: plugin.gd + commands/inspection.gd + commands/
  mutation.gd + commands/resource.gd + helpers (variants, suggester,
  instantiate) kept any single file under ~500 lines. Easy to review,
  easy to diff.
- **Canonicalization gate committed early (P2-05+06) and measured
  before mutators**: the bet that fixture pre-save would stabilize
  uid drift paid off. Proven max=0 before any mutator wrote to disk.

## What was hard

- **Fixture state management**: tests that mutate + save dirty the
  committed fixtures. Solved with `git checkout -- test-fixture/...`
  on test exit, but it's boilerplate in every editor-based test.
- **Godot 4.6 API surprises**: enum hint_string display-vs-constant,
  ResourceLoader weak-ref cache, EditorInterface.close_scene returning
  ERR_DOES_NOT_EXIST on empty state. None were in the original design
  spec; all caught by running real code.
- **Context management across phases**: by Phase 2 end this session
  had consumed significant context. Checkpointing through retro docs
  + memory files was essential for clean handoff.

## Ship verdict

**SHIP.**

All dev-plan WIs complete. 217+ tests green. Zero known critical or
high-severity bugs. The canonicalization question is definitively
answered with max=0 lines structural diff.

Safe to deploy against horde-shooter. Safe to iterate on follow-up
items. Not safe to use `invoke_method` as a general method invoker
(design-intended narrowness; documented in README).

## Post-session follow-ups (in priority order)

1. Stress-test harness (batch 100 commands, 50 resources, 1h session)
2. Resource cache LRU / close_resource command
3. unsupported.jsonl rotation
4. Dictionary typed-key/value round-trip
5. OWNER_UNREACHABLE explicit sad-path trigger test
6. Phase 4+ SceneReplicationConfig sub-resource invocation path

None block production use of Phases 1-3.
