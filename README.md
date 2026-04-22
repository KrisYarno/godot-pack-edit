# godot-pack-edit

Claude Code skill that drives the Godot 4.6.x **editor** as a
subprocess to programmatically inspect scenes, create and edit nodes
and properties, manage groups and scripts, and read/write resources
— all from a plain-text command channel.

Sibling of `godot-pack` (which drives the Godot **runtime**). Both
skills can be installed simultaneously; they share the `~/.godot-pack/`
state dir root but use distinct subdirectories.

## Claude, start here

If you're a Claude session arriving at a project that has this skill
available, read **[`docs/claude-guide.md`](docs/claude-guide.md)** first.
It's written for AI consumers: bootstrapping checklist, the command
channel protocol (the wrapper CLI only does `launch/quit/ping/status`;
everything else flows through a JSON file channel), variant payload
cheatsheet, worked recipes from smoke tests, error taxonomy, known
gotchas, and a self-check routine.

For exact arg specs per command: [`docs/command-reference.md`](docs/command-reference.md).

## Status

**Phases 1 through 5.2 complete.** 157/157 tests green on Windows 11 + Godot 4.6.2-stable.

- **Phase 1** — read-only inspection (`get_tree`, `get_node_info`,
  `get_property`, `list_scenes`, `list_resources`, `list_global_classes`).
- **Phase 2** — scene editing. 22 WIs; canonicalization gate passed
  with max=0 lines filtered diff on all 8 fixtures.
- **Phase 3** — resource editing. 6 WIs; full .tres round-trip proven.
- **Phase 4** — stress harness. 7/7 PASS including 100-mutation stress.
- **Phase 5** — batch, search, signals, LRU, copy_node, sub-resource
  invoke, + more. 28 WIs. Opus + codex reviewed before implementation.
  Shipped 10 new commands. **`batch` throughput: ~77× faster** than
  sequential wrapper round-trips (observed 100 create_node in 223ms
  vs ~17s sequential).
- **Phase 5.1** — post-ship QA triage. 3 parallel Opus sub-agents
  (QA, completeness, dead-code) surfaced 35 findings; reality-checked
  and fixed 9 real bugs + added 9 test cases.
- **Phase 5.2** — smoke-test triage after driving a real horde-shooter
  project. 4 bugs fixed: slug resolution divergence between wrapper
  and plugin, `flock` unavailable on Git Bash Windows (mkdir-lock
  fallback), new `instance_scene` command for PackedScene instancing
  (previously no path from imported `.fbx` → scene child), pre-kill
  diagnostic on ready-timeout. +11 regression tests.

See `docs/phase-notes/` for retros on each phase. Full Phase 5 design
doc: `docs/phase-5-design.md`. Dev plan: `docs/phase-5-dev-plan.md`.
Command reference: `docs/command-reference.md`.

## Install — 30 seconds

**Requirements:** [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Godot 4.6.x](https://godotengine.org/download) (use the `_console.exe` variant on Windows so stdout/stderr are visible), [Git](https://git-scm.com/), Bash (Git Bash on Windows, native on macOS/Linux), Python 3. If your Godot project uses the [GodotSteam](https://codeberg.org/godotsteam/godotsteam) module, download the GodotSteam-enabled Godot editor instead of stock Godot — stock Godot can't parse GodotSteam autoloads and will fail to reach ready.

### One-paste install (recommended)

Open Claude Code and paste this. Claude clones, registers the skill, and prints the next step.

> Install godot-pack-edit: run **`git clone https://github.com/krisyarno/godot-pack-edit.git ~/.claude/skills/godot-pack-edit && cd ~/.claude/skills/godot-pack-edit && ./setup`**. Then tell me to set `GODOT_PACK_GODOT_BIN` in my shell profile pointing at my Godot 4.6.x binary (console variant on Windows), and tell me to run `bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh <my-godot-project>` for each Godot project I want this skill to drive. After that, confirm the install by reading `~/.claude/skills/godot-pack-edit/docs/claude-guide.md` so you know how to use it.

### Manual install

```bash
# 1. Clone to ~/.claude/skills/godot-pack-edit/
git clone https://github.com/krisyarno/godot-pack-edit.git ~/.claude/skills/godot-pack-edit

# 2. Register the /godot-edit skill with Claude Code
cd ~/.claude/skills/godot-pack-edit
./setup

# 3. Point GODOT_PACK_GODOT_BIN at your Godot binary. Add to ~/.bashrc (or
#    ~/.zshrc on macOS):
export GODOT_PACK_GODOT_BIN="/c/path/to/Godot_v4.6.2-stable_win64_console.exe"
# For GodotSteam projects, use the GodotSteam editor build instead:
# export GODOT_PACK_GODOT_BIN="/c/path/to/godotsteam.462.editor.win64.console.exe"

# 4. In each target Godot project, install the EditorPlugin (one-time, per project).
#    Re-run after every skill update — the addon is copied into the project.
bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh /path/to/your-game-project/
```

### Verify

```bash
cd /path/to/your-game-project
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit launch --ready-timeout 120
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit ping
# expect: {"ok":true,"result":{"pong":true,...}}
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit quit
```

**First launch on a fresh project can take several minutes** while Godot imports assets. Subsequent launches are seconds. Use `--ready-timeout 600` if you hit a timeout the first time.

Full install reference incl. per-OS notes and troubleshooting: **[`docs/INSTALL.md`](docs/INSTALL.md)**.

## Usage

The wrapper CLI has five subcommands — lifecycle only:

```bash
godot-pack-edit launch [--project PATH] [--ready-timeout N]
godot-pack-edit ping                    # liveness probe
godot-pack-edit status                  # editor state snapshot
godot-pack-edit check-editor-ready      # readiness gate
godot-pack-edit quit
```

**Every editing command** (`open_scene`, `create_node`, `instance_scene`, `set_property`, `connect_signal`, `batch`, etc. — ~40 total) flows through a JSON file channel, not the CLI. Future Claude sessions driving this skill should read **[`docs/claude-guide.md`](docs/claude-guide.md)** first — it covers the channel protocol, variant payload shapes, canonical recipes, and known gotchas.

For exact argument specs: **[`docs/command-reference.md`](docs/command-reference.md)**.

**Deadline convention**: pass `_deadline_ms` (absolute wall-clock ms from `Time.get_ticks_msec()`) inside any command's `args` to bound execution. `batch` propagates this unchanged into each sub-command.

## Usage (from Claude Code)

The `/godot-edit` slash command drops you into a guided workflow:

```
/godot-edit scaffold a new level scene with a spawner + 3 enemies
```

Claude will:
1. Launch the editor at your current project
2. Issue the appropriate create_node / set_property / save_scene sequence
3. Quit cleanly
4. Report what shipped

See `docs/command-reference.md` for the full command surface.

## Commands (Phase 1-3)

**Lifecycle:** `launch`, `quit`, `ping`, `status`, `check_editor_ready`

**Inspection:** `get_tree`, `get_node_info`, `get_property`,
`get_properties`, `list_scenes`, `list_resources`, `list_global_classes`

**Scene:** `open_scene`, `close_scene`, `save_scene`, `save_scene_as`,
`create_node`, `delete_node`, `rename_node`, `reparent`, `set_owner`,
`set_property`, `attach_script`, `detach_script`, `add_to_group`,
`remove_from_group`, `invoke_method`

**Resource:** `open_resource`, `get_resource_property`,
`set_resource_property`, `save_resource`, `create_resource`

Every command returns a JSON envelope: `{ok, result?, error?, duration_ms, seq, ts}`.

## Design ground rules

- **Closed editor during work sessions.** The user keeps their own
  Godot editor closed while Claude drives it; godot-pack-edit launches
  its own editor instance, drives it, quits. Eliminates concurrent-edit
  conflicts + save races.
- **Auto-save after every mutation (opt-in).** Mutators flip a session-
  dirty flag; `save_scene` persists via a no-op-if-clean contract. No
  "remember to save" discipline for forgetful LLMs.
- **Allowlist-only command API.** No generic `eval`; arbitrary method
  invocation is rejected with `OPERATION_BLOCKED` and logged to
  `user://godot-pack-unsupported.jsonl` for escape-hatch analysis.
- **Canonicalization measured, not hoped.** Every scene mutation
  round-trips through a pre-save/save/diff gate (P2-06) that filters
  UID stamps and id-suffix randomness. Shipped with max=0 lines
  structural diff across 8 reference fixtures.
- **Variant 23-type round-trip.** All Godot types (primitives,
  vectors, Color, Rect2/AABB, Transform2D/3D, Basis, Quaternion,
  Packed arrays, Resource, NodePath, StringName, Dictionary, Array)
  serialize + deserialize with shape verification. CLI shorthand:
  `vector3:x,y,z`, `color:#rrggbb`, `resource:res://...`, etc.

See `docs/design.md` §6 for the full design decision list.

## Error types

Every failure path returns `error.type` from this set:

- `EDITOR_NOT_READY`, `EDITOR_SCANNING`, `PLUGIN_NOT_ENABLED`
- `SCENE_NOT_OPEN`, `SCENE_NOT_FOUND`
- `NODE_NOT_FOUND`, `PROPERTY_NOT_FOUND`, `CLASS_NOT_FOUND` — all
  carry `suggestions` (Levenshtein ≤3, top 5) for typo correction
- `INVALID_VALUE`, `INVALID_PARENT`, `INVALID_NODE_NAME`,
  `INVALID_OPERATION`
- `OWNER_UNREACHABLE`, `SCRIPT_LOAD_FAILED`, `SCRIPT_COMPILE_ERROR`
- `SAVE_FAILED`, `OPERATION_BLOCKED`, `UNSUPPORTED_TYPE`
- `RESOURCE_NOT_FOUND`, `RESOURCE_LOAD_FAILED`
- `TIMEOUT`, `INTERNAL`, `INVALID_ENVELOPE`, `UNKNOWN_COMMAND`

## Testing

```bash
# Full regression (includes all 3 phases)
bash test/phase-1-inspection.sh
bash test/phase-2-variant-roundtrip.sh
bash test/phase-2-scene-editing.sh
bash test/phase-2-sad-path.sh
bash test/phase-2-canonicalize-gate.sh  # the critical gate
bash test/phase-3-resource-editing.sh
```

Fixtures live in `test-fixture/`. Tests self-clean: they revert
fixture changes via `git checkout -- test-fixture/` on exit.

## Requirements

- Godot 4.6.x (tested against 4.6.2-stable)
- Bash (Git Bash on Windows, native on macOS/Linux)
- Python 3 (detected as `python3`, `python`, or `py -3`)
- Claude Code

## Windows-specific notes

- `python3` may be the Microsoft Store App Execution Alias (exits 49
  with a nag). The wrapper auto-detects `python` instead.
- Git autocrlf warnings are expected; no correctness impact.
- `/c/...` msys paths are normalized to `C:/...` for Godot.

## License

MIT. See `LICENSE`.
