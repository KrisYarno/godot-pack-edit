# godot-pack-edit

Claude Code skill that drives the Godot 4.6.x **editor** as a
subprocess to programmatically create scenes, edit nodes/resources,
and save results to disk.

Sibling of `godot-pack` (which drives the Godot **runtime**). Both
skills can be installed simultaneously; they share the
`~/.godot-pack/` state dir root but use distinct subdirectories.

## Status

**Phase 1 MVP (scaffolding).** Read-only inspection commands arrive
first (`get_tree`, `get_property`, etc). Scene editing lands in Phase
2; resource editing in Phase 3.

- Design spec: `docs/design.md`
- Dev plan: `docs/dev-plan.md`
- Web Q/A findings: `docs/web-qa.md`

## Install

```bash
# 1. Clone to ~/.claude/skills/godot-pack-edit/
# 2. Register the /godot-edit skill
./setup

# 3. Set Godot binary path (in your shell profile, e.g. ~/.bashrc)
export GODOT_PACK_GODOT_BIN="/c/path/to/Godot_v4.6.2-stable_win64_console.exe"

# 4. In each target Godot project: install the EditorPlugin
bash godot-edit/install-plugin.sh /path/to/your-game-project/
```

## Usage

See the `/godot-edit` slash command and `docs/command-reference.md`.

```bash
# From any directory
godot-pack-edit launch --project /path/to/game-project
godot-pack-edit get-tree
godot-pack-edit get-property /root/Main/Player position
godot-pack-edit quit
```

## Requirements

- Godot 4.6.x (tested against 4.6.2-stable)
- Bash (Git Bash on Windows, native on macOS/Linux)
- Claude Code

## Design ground rules

- **Closed editor during work sessions.** The user keeps their own
  Godot editor closed while Claude drives it; godot-pack-edit launches
  its own editor instance, drives it, quits. Eliminates concurrent-edit
  conflicts + save races.
- **Auto-save after every mutation.** No "remember to save" discipline
  for forgetful LLMs.
- **Whitelist-only command API.** No generic `eval`; escape-hatch via
  `unsupported.jsonl` logging.

See `docs/design.md` §6 for full design decision list.

## License

MIT. See `LICENSE`.
