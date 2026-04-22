# godot-pack-edit — install guide

Full reference for installing + configuring the skill. For the 30-second
paste-to-Claude install, see the main [`README.md`](../README.md).

If you're a Claude session trying to install this skill on behalf of a
user, read this file end-to-end before running commands. The paste-to-
Claude blurb in the README expects you to follow up with the steps in
§§3–4 below once `./setup` finishes.

---

## 1. Requirements

| Tool | Why | Where to get it |
|---|---|---|
| **Claude Code** | Host for the `/godot-edit` skill and AI driver | [docs.anthropic.com/en/docs/claude-code](https://docs.anthropic.com/en/docs/claude-code) |
| **Godot 4.6.x editor** | The engine this skill drives. Use the **`_console.exe`** variant on Windows so stdout/stderr are visible to the wrapper. | [godotengine.org/download](https://godotengine.org/download) |
| **GodotSteam editor build** *(only if your project uses the GodotSteam module)* | Stock Godot can't parse GodotSteam autoloads and the plugin will never reach ready. Download the editor build matching your Godot 4.6.x version. | [codeberg.org/godotsteam/godotsteam](https://codeberg.org/godotsteam/godotsteam) → Releases |
| **Git** | For `git clone` of the skill repo | [git-scm.com](https://git-scm.com/) |
| **Bash 4+** | Wrapper + install script are POSIX shell. On Windows, use **Git Bash** (bundled with Git for Windows). WSL also works. CMD / PowerShell are NOT supported by the wrapper directly. | Comes with Git on Windows; native on macOS/Linux |
| **Python 3** | Required by `install-plugin.sh` to parse `project.godot`. The scripts auto-detect `python3` → `python` → `py -3` in that order. | [python.org/downloads](https://www.python.org/downloads/) — on Windows, the Microsoft Store App Execution Alias for `python3` can be flaky; the cascade handles that. |

You do **not** need:
- Node.js, Bun, or any JS toolchain — the skill is pure Bash + GDScript + Python.
- Any Godot editor plugins other than this one (it installs itself into each target project).

---

## 2. Step-by-step install

### 2.1 Clone the skill repo

```bash
git clone https://github.com/krisyarno/godot-pack-edit.git ~/.claude/skills/godot-pack-edit
```

The path matters: Claude Code auto-discovers skills under `~/.claude/skills/`. If you clone elsewhere, you'll have to symlink or re-run the setup with `CLAUDE_SKILLS=...` overridden, which is unsupported.

### 2.2 Run `./setup`

```bash
cd ~/.claude/skills/godot-pack-edit
./setup
```

What it does:
- Verifies `git`, `bash`, and Python 3 are available (warns but does not abort on missing Python — the warning will recur when you try to install the plugin).
- Makes `bin/` scripts and `godot-edit/install-plugin.sh` executable.
- Copies `godot-edit/SKILL.md` → `~/.claude/skills/godot-edit/SKILL.md` so Claude Code registers the `/godot-edit` slash command.
- Prints a reminder about `GODOT_PACK_GODOT_BIN` if it's not already set.

Safe to re-run after every `git pull` — it's idempotent.

### 2.3 Point `GODOT_PACK_GODOT_BIN` at your Godot binary

Add to your shell profile so it persists across sessions.

**Bash (Linux / macOS / Git Bash on Windows):**
```bash
# ~/.bashrc (or ~/.zshrc on macOS)
export GODOT_PACK_GODOT_BIN="/c/path/to/Godot_v4.6.2-stable_win64_console.exe"
```

**For GodotSteam projects:**
```bash
export GODOT_PACK_GODOT_BIN="/c/path/to/godotsteam.462.editor.win64.console.exe"
```

Reload your shell (`source ~/.bashrc`) or open a new terminal so the variable is picked up.

**Why the `_console.exe` variant on Windows:** the standard `.exe` detaches its stdout and the wrapper can't capture startup messages or errors. The `_console.exe` variant keeps stdout attached. If the editor fails to launch, `~/.godot-pack/projects/{slug}/godot-edit-channel/editor.log` will be empty unless you use the console build.

**Paths on Windows Git Bash:** forward slashes and `/c/...` drive notation both work. The wrapper auto-converts to `C:/...` for the Godot launcher.

### 2.4 Install the EditorPlugin into each target Godot project

For every Godot project you want this skill to drive:

```bash
bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh /path/to/your-game-project/
```

What it does:
- Copies `addons/godot_pack_editor/` into `<project>/addons/`.
- Adds the plugin to `<project>/project.godot`'s `[editor_plugins] enabled=` list (idempotent).

**Re-run after every skill update.** The addon is a file copy, not a symlink — pulling new commits to the skill repo doesn't propagate into target projects until you re-run install-plugin.sh. Symptom of a stale install: `UNKNOWN_COMMAND` errors for commands you know exist.

---

## 3. Verify

```bash
cd /path/to/your-game-project

# Launch (first time on a new project can take several minutes for asset import)
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit launch --ready-timeout 600

# Liveness probe
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit ping
# Expect: {"ok":true,"result":{"pong":true,"ts":"...","pid":...},"seq":...,"ts":"..."}

# Clean shutdown
~/.claude/skills/godot-pack-edit/bin/godot-pack-edit quit
```

If all three return `{"ok":true,...}`, the install is healthy.

**Your Godot editor must be closed before `launch`.** Two editors on one project race on save and corrupt `.tscn`/`.tres` files. The wrapper launches its own editor process; you do not need to open Godot yourself.

---

## 4. Troubleshooting

### The editor launches but `launch` times out

1. **Check `editor.log`** at `~/.godot-pack/projects/{slug}/godot-edit-channel/editor.log`. The slug is your project directory basename (e.g. `my-game`).
2. **GodotSteam mismatch:** if the log shows errors parsing `addons/godot_pack/...` or calls to `Steam.X` failing, you're using stock Godot against a GodotSteam project. Swap `GODOT_PACK_GODOT_BIN` to the GodotSteam editor build.
3. **Huge import scan:** first-run asset import can take 10+ minutes on fresh projects with large texture/mesh packs. Retry with `--ready-timeout 1200`.
4. **Check heartbeat:** the file `~/.godot-pack/projects/{slug}/godot-edit-channel/heartbeat` should be updated every ~2s while the editor is alive. If it's fresh, the editor is working through imports; if it's stale (>30s old), the process hung.

### `./setup` complains about `python3 not detected`

Install Python 3 from [python.org/downloads](https://www.python.org/downloads/). On Windows, also run `python3 --version` once after install — if you see a "Python was not found; run without arguments to install from the Microsoft Store" message, disable the Store alias (Settings → Apps → Advanced app settings → App execution aliases → turn off `python3.exe` and `python.exe`), then restart your shell.

### `git clone` fails with `permission denied`

You probably need to use SSH or set up an HTTPS credential helper. If this is your first time cloning from GitHub from this machine, follow [GitHub's auth docs](https://docs.github.com/en/authentication).

### The wrapper says `could not acquire command.json.lock.d within 30s`

A previous wrapper crashed with the mkdir-lock still held. Remove it:
```bash
rm -rf ~/.godot-pack/projects/*/godot-edit-channel/command.json.lock.d
```

### `UNKNOWN_COMMAND` for commands you know should exist

The plugin copy inside your target project is stale (behind the skill repo). Re-run:
```bash
bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh /path/to/your-project/
```
Then `quit` + `launch` to reload the plugin.

### Wrapper times out even though `editor.log` shows the plugin reached ready

Slug mismatch between wrapper and plugin. Shouldn't happen on current versions — both use project-dir basename — but if you've overridden `GODOT_PACK_SLUG`, unset it:
```bash
unset GODOT_PACK_SLUG
```

---

## 5. Uninstall

```bash
# Skill itself
rm -rf ~/.claude/skills/godot-pack-edit
rm -rf ~/.claude/skills/godot-edit

# Per-project addon (each project)
rm -rf /path/to/your-project/addons/godot_pack_editor
# Then edit project.godot and remove the godot_pack_editor line from [editor_plugins] enabled=...

# Runtime state (safe to remove anytime — regenerated on next launch)
rm -rf ~/.godot-pack

# Env var — remove the export line from ~/.bashrc / ~/.zshrc
```

---

## 6. Updating

```bash
cd ~/.claude/skills/godot-pack-edit
git pull
./setup

# For each Godot project you drive:
bash ~/.claude/skills/godot-pack-edit/godot-edit/install-plugin.sh /path/to/your-project/
```

The plugin copy inside each target project is not automatically updated when you pull the skill — you must re-run `install-plugin.sh` per project.

---

## 7. Next steps

Once the install is verified, read:
- [`docs/claude-guide.md`](claude-guide.md) — how to actually use the skill from Claude sessions (command channel protocol, recipes, gotchas).
- [`docs/command-reference.md`](command-reference.md) — exact argument specs per command.
