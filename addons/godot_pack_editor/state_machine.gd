@tool
extends RefCounted
# state_machine.gd — editor lifecycle state tracker (design §3.1).
#
# 4 states, monotonic:
#   1. plugin_loaded   — `_enter_tree` fired; this class exists
#   2. project_loaded  — ProjectSettings populated (application/config/name present)
#   3. scene_loaded    — get_edited_scene_root() != null OR (no main scene
#                         configured AND filesystem not scanning)
#   4. editor_idle     — scene_loaded reached AND is_scanning() stable false
#                         across ~300ms
#
# Writes `ready` marker file at state 4 (wrapper polls this to know
# when all commands are safe). Ready.state file is written by the
# plugin via the on_transition callback so there's a single file-write
# owner.

enum State {
	UNKNOWN = 0,
	PLUGIN_LOADED = 1,
	PROJECT_LOADED = 2,
	SCENE_LOADED = 3,
	EDITOR_IDLE = 4,
}

const POLL_INTERVAL_SEC := 0.1
const IDLE_STABLE_POLLS := 3  # ~300ms of "not scanning" before declaring editor_idle

var channel_dir: String = ""
var on_transition: Callable
var poll_timer: Timer = null
var _state: int = State.PLUGIN_LOADED
var _idle_stable_count: int = 0


func _init(dir: String, transition_cb: Callable) -> void:
	channel_dir = dir
	on_transition = transition_cb


func start(host: Node) -> void:
	if poll_timer != null:
		return
	poll_timer = Timer.new()
	poll_timer.wait_time = POLL_INTERVAL_SEC
	poll_timer.one_shot = false
	poll_timer.autostart = true
	poll_timer.timeout.connect(_check_state)
	host.add_child(poll_timer)


func stop() -> void:
	if poll_timer != null and is_instance_valid(poll_timer):
		poll_timer.stop()
		poll_timer.queue_free()
	poll_timer = null


func get_state() -> int:
	return _state


func get_state_name() -> String:
	return state_name(_state)


static func state_name(s: int) -> String:
	match s:
		State.PLUGIN_LOADED: return "plugin_loaded"
		State.PROJECT_LOADED: return "project_loaded"
		State.SCENE_LOADED: return "scene_loaded"
		State.EDITOR_IDLE: return "editor_idle"
		_: return "unknown"


# ─── Poll ─────────────────────────────────────────────────────────────

func _check_state() -> void:
	if _state >= State.EDITOR_IDLE:
		# Terminal state reached; stop polling
		if poll_timer != null and is_instance_valid(poll_timer):
			poll_timer.stop()
		return

	# Transitions run in sequence so a fast-startup project can cascade
	# through multiple states in a single poll.
	if _state == State.PLUGIN_LOADED and _check_project_loaded():
		_transition(State.PROJECT_LOADED)
	if _state == State.PROJECT_LOADED and _check_scene_loaded():
		_transition(State.SCENE_LOADED)
	if _state == State.SCENE_LOADED and _check_editor_idle():
		_transition(State.EDITOR_IDLE)
		_write_ready_marker()


func _check_project_loaded() -> bool:
	# ProjectSettings is populated as soon as the editor parses
	# project.godot (which must happen before our plugin loads, since
	# the [editor_plugins] section is how the editor found us).
	return ProjectSettings.has_setting("application/config/name")


func _check_scene_loaded() -> bool:
	# Path A: a scene is actively edited
	if EditorInterface.get_edited_scene_root() != null:
		return true
	# Path B: no main scene configured AND filesystem not scanning —
	# treat as "nothing more to load, we're past this state"
	var main_scene = ProjectSettings.get_setting("application/run/main_scene", "")
	if main_scene == "":
		var fs = EditorInterface.get_resource_filesystem()
		if fs != null and not fs.is_scanning():
			return true
	return false


func _check_editor_idle() -> bool:
	var fs = EditorInterface.get_resource_filesystem()
	if fs == null:
		return false
	if fs.is_scanning():
		_idle_stable_count = 0
		return false
	_idle_stable_count += 1
	return _idle_stable_count >= IDLE_STABLE_POLLS


# ─── Transitions ──────────────────────────────────────────────────────

func _transition(new_state: int) -> void:
	if new_state <= _state:
		return
	var old_name = state_name(_state)
	var new_name = state_name(new_state)
	_state = new_state
	print("[godot-pack-edit/state] %s → %s" % [old_name, new_name])
	if on_transition.is_valid():
		on_transition.call(new_state)


# ─── Ready marker ─────────────────────────────────────────────────────

func _write_ready_marker() -> void:
	if channel_dir == "":
		return
	var path = channel_dir + "/ready"
	var f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("[godot-pack-edit/state] ready marker open failed: err=%d" %
			FileAccess.get_open_error())
		return
	var data = {
		"ready_state": "editor_idle",
		"ts": Time.get_datetime_string_from_system(true),
		"pid": OS.get_process_id(),
		"godot_version": Engine.get_version_info().get("string", "unknown"),
	}
	f.store_string(JSON.stringify(data))
	f.close()
	print("[godot-pack-edit/state] ready marker written: %s" % path)
