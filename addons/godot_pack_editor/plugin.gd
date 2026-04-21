@tool
extends EditorPlugin
# plugin.gd — EditorPlugin entry point for godot-pack-edit.
#
# Lifecycle hook correction (P1-02 test finding, supersedes the
# web-Q/A v2.2 advice that put bootstrap in `_enable_plugin`):
#
#   - `_enter_tree` — fires on every editor startup when plugin is
#     pre-enabled. THIS IS THE PRIMARY BOOTSTRAP HOOK.
#   - `_exit_tree` — fires on editor shutdown AND on plugin toggle-off.
#     Primary teardown.
#   - `_enable_plugin` — fires ONLY on user toggle-on via Project
#     Settings UI. Does NOT fire on cold editor start. Used here as a
#     diagnostic log + to handle the toggle-on edge case.
#   - `_disable_plugin` — fires on user toggle-off. Redundant cleanup
#     alongside `_exit_tree` so toggle-off is safe even if `_exit_tree`
#     misfires (Godot issues #55391, #111379).
#
# Cold-startup with pre-enabled plugin: `_enter_tree` fires. Cleanup
# runs idempotently in both `_exit_tree` and `_disable_plugin`.

const HEARTBEAT_INTERVAL_SEC := 1.0
const CHANNEL_DIR_ENV := "GODOT_PACK_EDIT_CHANNEL_DIR"
const GODOT_PACK_HOME_ENV := "GODOT_PACK_HOME"
const GODOT_PACK_SLUG_ENV := "GODOT_PACK_SLUG"
const DEFAULT_PACK_HOME := "~/.godot-pack"
# Godot version the plugin is tested against (P1-06 API guard)
const EXPECTED_GODOT_MAJOR := 4
const EXPECTED_GODOT_MINOR := 6

var channel_dir: String = ""
var heartbeat_timer: Timer = null
var _last_ready_state: String = "unknown"
var _bootstrapped: bool = false
var channel: RefCounted = null  # channel.gd instance (P1-03)
var state_machine: RefCounted = null  # state_machine.gd instance (P1-05)

# P2-03: session-dirty flag. Set by every mutator (_mark_dirty);
# cleared on save_scene. save_scene no-ops when false so we don't
# canonicalize scenes that weren't touched this session (§6.2).
var session_dirty: bool = false


# ─── Lifecycle hooks ──────────────────────────────────────────────────

func _enter_tree() -> void:
	# PRIMARY bootstrap. Fires on editor startup when plugin is
	# pre-enabled, and on toggle-on (after _enable_plugin).
	_bootstrap()


func _exit_tree() -> void:
	# PRIMARY teardown. Fires on editor shutdown AND on toggle-off.
	_teardown()


func _enable_plugin() -> void:
	# Diagnostic hook. Fires only on user toggle-on via Project
	# Settings UI. _enter_tree will handle the actual bootstrap
	# immediately after.
	print("[godot-pack-edit] _enable_plugin (user toggle)")


func _disable_plugin() -> void:
	# Belt-and-suspenders teardown for toggle-off edge case. Per
	# issues #55391/#111379, `_exit_tree` may not always fire
	# symmetrically; running teardown here ensures cleanup happens
	# even if the engine-level tree removal misfires.
	print("[godot-pack-edit] _disable_plugin (user toggle)")
	_teardown()


# ─── Bootstrap / teardown (idempotent) ────────────────────────────────

func _bootstrap() -> void:
	if _bootstrapped:
		return
	_bootstrapped = true
	print("[godot-pack-edit] bootstrap: resolving channel dir")
	_check_godot_version()
	channel_dir = _resolve_channel_dir()
	_ensure_dir(channel_dir)
	print("[godot-pack-edit] channel_dir: %s" % channel_dir)
	_cleanup_stale_channel_files()
	_start_heartbeat()
	_write_ready_state("plugin_loaded")
	_start_channel()
	_start_state_machine()
	print("[godot-pack-edit] bootstrap complete")


# ─── API guards (P1-06) ───────────────────────────────────────────────

func _check_godot_version() -> void:
	# Logs API_DRIFT warning if Godot version doesn't match what the
	# plugin was tested against. Does NOT refuse to load — the user
	# may knowingly run a later patch; we just flag the divergence.
	var info = Engine.get_version_info()
	var major = info.get("major", 0)
	var minor = info.get("minor", 0)
	var status = info.get("status", "?")
	if major != EXPECTED_GODOT_MAJOR or minor != EXPECTED_GODOT_MINOR:
		push_warning("[godot-pack-edit/api] API_DRIFT: plugin tested against Godot %d.%d, running %d.%d.%s — proceed with caution" % [
			EXPECTED_GODOT_MAJOR, EXPECTED_GODOT_MINOR,
			major, minor, info.get("patch", 0)])
	else:
		print("[godot-pack-edit/api] Godot %d.%d.%d-%s confirmed" % [
			major, minor, info.get("patch", 0), status])


func api_probe_class_method(klass: String, method: String) -> bool:
	# Check that an engine class + method pair exists before calling it.
	# Use this for ClassDB-registered classes (Node, Resource, etc).
	# Returns true if probe succeeded; callers should short-circuit to
	# INTERNAL error with API_DRIFT context on false.
	if not ClassDB.class_exists(klass):
		push_warning("[godot-pack-edit/api] API_DRIFT: class not found: %s" % klass)
		return false
	if not ClassDB.class_has_method(klass, method):
		push_warning("[godot-pack-edit/api] API_DRIFT: %s.%s() not present in this Godot build" % [
			klass, method])
		return false
	return true


func api_probe_object_method(obj: Object, method: String) -> bool:
	# Instance-method probe for dynamically-acquired objects (e.g.,
	# EditorInterface.get_resource_filesystem() returning an
	# EditorFileSystem singleton whose API may shift).
	if obj == null:
		push_warning("[godot-pack-edit/api] API_DRIFT: null object passed to method probe (method=%s)" % method)
		return false
	if not obj.has_method(method):
		var cls = "?"
		if obj.has_method("get_class"):
			cls = obj.get_class()
		push_warning("[godot-pack-edit/api] API_DRIFT: %s.%s() not present" % [cls, method])
		return false
	return true


func _teardown() -> void:
	if not _bootstrapped:
		return
	_bootstrapped = false
	print("[godot-pack-edit] teardown")
	_stop_state_machine()
	_stop_channel()
	_stop_heartbeat()
	_mark_ready_stale()
	_write_ready_state("disabled")
	channel_dir = ""


# ─── Channel (P1-03) ──────────────────────────────────────────────────

func _start_channel() -> void:
	if channel != null:
		return
	var ChannelClass = load("res://addons/godot_pack_editor/channel.gd")
	if ChannelClass == null:
		push_warning("[godot-pack-edit] failed to load channel.gd")
		return
	channel = ChannelClass.new(channel_dir, Callable(self, "_dispatch_command"))
	channel.start(self)
	print("[godot-pack-edit] channel polling started (50ms)")


func _stop_channel() -> void:
	if channel == null:
		return
	channel.stop()
	channel = null


# ─── State machine (P1-05) ────────────────────────────────────────────

func _start_state_machine() -> void:
	if state_machine != null:
		return
	var StateMachineClass = load("res://addons/godot_pack_editor/state_machine.gd")
	if StateMachineClass == null:
		push_warning("[godot-pack-edit] failed to load state_machine.gd")
		return
	state_machine = StateMachineClass.new(channel_dir, Callable(self, "_on_state_transition"))
	state_machine.start(self)


func _stop_state_machine() -> void:
	if state_machine == null:
		return
	state_machine.stop()
	state_machine = null


func _on_state_transition(new_state: int) -> void:
	# Map enum → string (keep string names aligned with design §3.1)
	var names = {1: "plugin_loaded", 2: "project_loaded", 3: "scene_loaded", 4: "editor_idle"}
	var state_name_str = names.get(new_state, "unknown")
	_write_ready_state(state_name_str)


const InspectionCommands = preload("res://addons/godot_pack_editor/commands/inspection.gd")
const MutationCommands = preload("res://addons/godot_pack_editor/commands/mutation.gd")
const ResourceCommands = preload("res://addons/godot_pack_editor/commands/resource.gd")
const Variants = preload("res://addons/godot_pack_editor/variants.gd")
const Suggester = preload("res://addons/godot_pack_editor/suggester.gd")
const Instantiate = preload("res://addons/godot_pack_editor/instantiate.gd")

# Commands that are safe to run at any lifecycle state. Everything
# else is gated on editor_idle + non-scanning (P1-20).
#
# `_debug_*` commands exercise pure GDScript paths (Variant helpers,
# Suggester, Instantiate) that have no dependency on editor_idle or
# EditorFileSystem.is_scanning(). Gating them on those states
# produces intermittent EDITOR_SCANNING failures during multi-scene
# test sweeps where scan activity overlaps (Q/A finding H2 mid-phase).
const ALWAYS_ALLOWED := [
	"ping", "status", "check_editor_ready", "quit",
	"_debug_variant_rt", "_debug_suggest", "_debug_suggest_class",
	"_debug_instantiate", "_debug_mark_dirty",
]

# P5-02: maximum sub-commands per batch. Prevents oversized result.json
# payloads and bounds timeout risk. 1000 is comfortably above
# real-world workflows (scaffold level: 20 enemies × 5 properties = 100).
const MAX_BATCH_SIZE := 1000

# Dispatch-model note (superseded from earlier design draft):
#
# Phase 2-3 ship with a SYNCHRONOUS dispatcher. `_dispatch_command`
# returns Dictionary directly; `channel.gd` writes `result.json`
# inline. No mutator awaits `process_frame`. Passed 217+ tests
# including 100-mutation stress, zero propagation bugs observed.
#
# Filesystem propagation for SAVES is covered by `_save_barrier`
# (update_file + 2s is_scanning poll). Scene-tree internal
# consistency for MUTATIONS relies on Godot 4.6's synchronous Node
# methods (add_child/reparent/set_script) which return only after the
# mutation is applied.
#
# Known theoretical edge case (Godot issue #86286): some complex
# multi-frame internal settles (e.g. deeply nested
# MultiplayerSynchronizer reconfig) could in theory need an extra
# frame. If that bites in horde-shooter, the fix is to make
# dispatcher async (Signal-returning) + add `await process_frame`
# at the boundary, NOT inside mutators. Tracked as stress-test
# follow-up per `docs/future-work.md`.


func _dispatch_command(cmd: String, args: Dictionary) -> Dictionary:
	# Dispatcher entry point. channel.gd binds this by name via
	# Callable(self, "_dispatch_command") — do NOT rename.
	#
	# Responsibilities (post P5-00 refactor):
	#   1. Apply state gates (EDITOR_NOT_READY, PROJECT_NOT_OPEN,
	#      EDITOR_SCANNING) for non-diagnostic commands.
	#   2. Route to `_route_command` for the command match block.
	#
	# `batch` sub-dispatch calls `_route_command` directly, bypassing
	# the gate (outer batch command already passed it once).

	if not ALWAYS_ALLOWED.has(cmd):
		# Require full startup
		if state_machine == null:
			return _gate_error("EDITOR_NOT_READY", "state machine not yet initialized", "unknown")
		var state_num = state_machine.get_state()
		if state_num < 4:  # < EDITOR_IDLE
			return _gate_error("EDITOR_NOT_READY",
				"editor still booting (state: %s)" % state_machine.get_state_name(),
				state_machine.get_state_name())
		# Require ProjectSettings populated (defensive — should always be
		# true after editor_idle, but catch a regression cleanly)
		if not ProjectSettings.has_setting("application/config/name"):
			return _gate_error("PROJECT_NOT_OPEN", "ProjectSettings not populated",
				state_machine.get_state_name())
		# Reject mid-scan (Risk #14 / §6.9 guardrail — scanning means
		# filesystem state is in flux)
		var fs = EditorInterface.get_resource_filesystem()
		if fs != null and fs.is_scanning():
			return _gate_error("EDITOR_SCANNING",
				"EditorFileSystem is scanning; retry shortly",
				state_machine.get_state_name())

	return _route_command(cmd, args)


func _route_command(cmd: String, args: Dictionary) -> Dictionary:
	# Post-gate command router. Extracted from _dispatch_command in
	# P5-00 so `batch` can re-enter the dispatcher for sub-commands
	# without re-running the outer gate.
	match cmd:
		"batch":
			return _cmd_batch(args)
		"ping":
			return {
				"ok": true,
				"result": {
					"pong": true,
					"ts": Time.get_datetime_string_from_system(true),
					"pid": OS.get_process_id(),
				},
			}
		"status":
			return _cmd_status(args)
		"check_editor_ready":
			return _cmd_check_editor_ready(args)
		"quit":
			return _cmd_quit(args)
		"get_tree":
			var state_name = "unknown"
			if state_machine != null:
				state_name = state_machine.get_state_name()
			return InspectionCommands.get_tree(args, state_name, session_dirty)
		"get_node_info":
			return InspectionCommands.get_node_info(args)
		"get_property":
			return InspectionCommands.get_property(args)
		"get_properties":
			return InspectionCommands.get_properties(args)
		"list_scenes":
			return InspectionCommands.list_scenes(args)
		"list_resources":
			return InspectionCommands.list_resources(args)
		"list_global_classes":
			return InspectionCommands.list_global_classes(args)
		"find_nodes":
			return InspectionCommands.find_nodes(args)
		"find_resources":
			return InspectionCommands.find_resources(args)
		"list_signals":
			return InspectionCommands.list_signals(args)
		"open_scene":
			return _cmd_open_scene_minimal(args)
		"_debug_variant_rt":
			return _cmd_debug_variant_rt(args)
		"_debug_suggest":
			return _cmd_debug_suggest(args)
		"_debug_suggest_class":
			return _cmd_debug_suggest_class(args)
		"_debug_instantiate":
			return _cmd_debug_instantiate(args)
		"_debug_mark_dirty":
			return _cmd_debug_mark_dirty(args)
		"save_scene":
			return _cmd_save_scene(args)
		"save_scene_as":
			return _cmd_save_scene_as(args)
		"close_scene":
			return _cmd_close_scene(args)
		"create_node":
			return _dispatch_mutation(MutationCommands.create_node(args))
		"delete_node":
			return _dispatch_mutation(MutationCommands.delete_node(args))
		"rename_node":
			return _dispatch_mutation(MutationCommands.rename_node(args))
		"set_owner":
			return _dispatch_mutation(MutationCommands.set_owner(args))
		"add_to_group":
			return _dispatch_mutation(MutationCommands.add_to_group(args))
		"remove_from_group":
			return _dispatch_mutation(MutationCommands.remove_from_group(args))
		"reparent":
			return _dispatch_mutation(MutationCommands.reparent_node(args))
		"attach_script":
			return _dispatch_mutation(MutationCommands.attach_script(args))
		"detach_script":
			return _dispatch_mutation(MutationCommands.detach_script(args))
		"set_property":
			return _dispatch_mutation(MutationCommands.set_property(args))
		"invoke_method":
			return _dispatch_mutation(MutationCommands.invoke_method(args))
		"connect_signal":
			return _dispatch_mutation(MutationCommands.connect_signal(args))
		"disconnect_signal":
			return _dispatch_mutation(MutationCommands.disconnect_signal(args))
		"copy_node":
			return _dispatch_mutation(MutationCommands.copy_node(args))
		"close_resource":
			return ResourceCommands.close_resource(args)
		"flush_resource_cache":
			return ResourceCommands.flush_resource_cache(args)
		"_debug_resource_cache_state":
			return ResourceCommands.debug_cache_state(args)
		"open_resource":
			return ResourceCommands.open_resource(args)
		"get_resource_property":
			return ResourceCommands.get_resource_property(args)
		"set_resource_property":
			return ResourceCommands.set_resource_property(args)
		"save_resource":
			return ResourceCommands.save_resource(args)
		"create_resource":
			return ResourceCommands.create_resource(args)
		_:
			return {
				"ok": false,
				"error": {
					"type": "UNKNOWN_COMMAND",
					"message": "Command '%s' not yet implemented (scheduled for later P1/P2/P3 work item)" % cmd,
					"detail": {"command": cmd},
				},
			}


# Minimal open_scene helper (Phase 1 testing convenience). Full
# version with save + verification lands in P2-07. Plugin-side we just
# call EditorInterface.open_scene_from_path; errors surface via
# SCENE_NOT_FOUND on missing file.
func _gate_error(error_type: String, message: String, state_name: String) -> Dictionary:
	return {
		"ok": false,
		"error": {
			"type": error_type,
			"message": message,
			"detail": {"state": state_name},
		},
	}


func _cmd_debug_variant_rt(args: Dictionary) -> Dictionary:
	# P2-01 round-trip tester. Takes args.payload, deserializes via
	# variants.gd, re-serializes, returns both for comparison. Debug-
	# prefixed so it's clear this is Phase 2 test infrastructure.
	var payload = args.get("payload", null)
	var de = Variants.deserialize(payload)
	if not de.ok:
		return {"ok": false, "error": {
			"type": "INVALID_VALUE",
			"message": "deserialize failed: %s" % de.error,
			"detail": {"payload": payload},
		}}
	var se = Variants.serialize(de.value)
	return {"ok": true, "result": {
		"typeof_deserialized": typeof(de.value),
		"serialized_type": se.type,
		"serialized_value": se.value,
	}}


func _cmd_debug_suggest(args: Dictionary) -> Dictionary:
	# P2-04 generic suggester probe. Used by phase-2-suggester.sh
	# to exercise Suggester.suggest() against synthetic candidate
	# lists (no editor state dependency).
	var input = str(args.get("input", ""))
	var candidates = args.get("candidates", [])
	if typeof(candidates) != TYPE_ARRAY:
		return {"ok": false, "error": {"type": "INVALID_VALUE",
			"message": "candidates (Array) required",
			"detail": {"candidates": candidates}}}
	var max_distance = int(args.get("max_distance", Suggester.DEFAULT_MAX_DISTANCE))
	var top_n = int(args.get("top_n", Suggester.DEFAULT_TOP_N))
	return {"ok": true, "result": {
		"suggestions": Suggester.suggest(input, candidates, max_distance, top_n),
	}}


func _cmd_debug_suggest_class(args: Dictionary) -> Dictionary:
	# P2-04 class-name suggester probe. Exercises suggest_class()
	# which queries ClassDB + ProjectSettings.get_global_class_list.
	# Used to confirm "Nod3D" → Node3D, etc.
	var query = str(args.get("query", ""))
	return {"ok": true, "result": {
		"suggestions": Suggester.suggest_class(query),
	}}


func _cmd_debug_instantiate(args: Dictionary) -> Dictionary:
	# P2-02 instantiate probe. Returns typeof + class of the
	# resulting object; does NOT keep the instance alive (create_node
	# P2-10 will use the helper for real). For Object returns,
	# reports result.value.get_class().
	var class_name_str = str(args.get("class_name", ""))
	var r = Instantiate.instantiate_class(class_name_str)
	if not r.ok:
		var detail = r.get("detail", {}).duplicate()
		detail["suggestions"] = r.get("suggestions", [])
		return {"ok": false, "error": {
			"type": r.error,
			"message": "instantiate failed: %s" % class_name_str,
			"detail": detail,
		}}
	var inst = r.value
	var out = {
		"typeof": typeof(inst),
		"class": inst.get_class() if inst != null else "",
	}
	# If Resource-ish, also report script-driven user class name.
	if inst is Resource:
		var script = (inst as Resource).get_script()
		if script != null:
			out["script_path"] = script.resource_path
	# Release native allocations immediately — debug probe, we don't
	# want Nodes lingering in the scene tree or engine singletons
	# (MainLoop, Thread, etc. — rare but ClassDB can hand them out)
	# leaking after the probe returns. RefCounted/Resource are
	# auto-managed by the GDScript runtime once `inst` goes out of
	# scope, so they need no action.
	if inst is Node:
		inst.queue_free()
	elif inst is Object and not (inst is RefCounted):
		inst.free()
	return {"ok": true, "result": out}


func _mark_dirty() -> void:
	# P2-03: called by every mutator. When set, save_scene will
	# actually write; when clear, save_scene no-ops. Flipped back
	# to false inside _cmd_save_scene after a successful save.
	session_dirty = true


# P5-02: batch command. Executes an array of sub-commands through the
# post-gate router (_route_command) without re-running the outer gate
# per sub-command. Absolute-deadline semantics: outer args._deadline_ms
# (already injected by channel.gd) is passed UNCHANGED to each
# sub-command. Between sub-commands we also check the deadline ourselves
# so sub-commands that don't honor _deadline_ms (most mutators) are
# still bounded at batch granularity.
func _cmd_batch(args: Dictionary) -> Dictionary:
	var cmds = args.get("commands", null)
	if typeof(cmds) != TYPE_ARRAY:
		return {"ok": false, "error": {
			"type": "INVALID_VALUE",
			"message": "commands (Array) required",
			"detail": {"got_type": typeof(cmds)},
		}}
	if cmds.size() == 0:
		return {"ok": false, "error": {
			"type": "INVALID_VALUE",
			"message": "commands array cannot be empty",
			"detail": {},
		}}
	if cmds.size() > MAX_BATCH_SIZE:
		return {"ok": false, "error": {
			"type": "INVALID_VALUE",
			"message": "batch size %d exceeds MAX_BATCH_SIZE=%d" % [cmds.size(), MAX_BATCH_SIZE],
			"detail": {"size": cmds.size(), "max": MAX_BATCH_SIZE},
		}}
	var stop_on_error = bool(args.get("stop_on_error", true))
	# Outer absolute deadline — treat 0 as "no deadline".
	var outer_deadline = int(args.get("_deadline_ms", 0))
	var start_ms = Time.get_ticks_msec()
	var results: Array = []
	var succeeded = 0
	var failed = 0

	for i in range(cmds.size()):
		# Pre-subcommand deadline check — catches runaways of
		# sub-commands that don't honor _deadline_ms themselves.
		if outer_deadline > 0 and Time.get_ticks_msec() > outer_deadline:
			return {"ok": false, "error": {
				"type": "TIMEOUT",
				"message": "batch exceeded _deadline_ms at sub-command %d" % i,
				"detail": {
					"stopped_index": i,
					"completed": i,
					"partial_results": results,
					"deadline_ms": outer_deadline,
				},
			}}

		var sub = cmds[i]
		var sub_cmd = ""
		var sub_args: Dictionary = {}
		var parse_error: Dictionary = {}
		var raw_sub_hint := ""

		if typeof(sub) != TYPE_DICTIONARY:
			# Capture a short preview of the non-dict value for debugging.
			raw_sub_hint = str(sub).substr(0, 80)
			parse_error = {"ok": false, "error": {
				"type": "INVALID_VALUE",
				"message": "sub-command at index %d must be an object" % i,
				"detail": {"got_type": typeof(sub), "raw": raw_sub_hint},
			}}
		else:
			sub_cmd = str(sub.get("cmd", ""))
			# Reject nested batch FIRST — even if args shape is wrong,
			# the primary violation is nested-batch. Caller fixing args
			# and retrying would just hit the same rejection.
			if sub_cmd == "batch":
				parse_error = {"ok": false, "error": {
					"type": "INVALID_VALUE",
					"message": "nested batch not allowed at index %d" % i,
					"detail": {},
				}}
			else:
				var sa = sub.get("args", {})
				if typeof(sa) != TYPE_DICTIONARY:
					parse_error = {"ok": false, "error": {
						"type": "INVALID_VALUE",
						"message": "sub-command %d args must be object" % i,
						"detail": {"got_type": typeof(sa)},
					}}
				else:
					sub_args = sa.duplicate(true)

		var r: Dictionary
		if not parse_error.is_empty():
			r = parse_error
		else:
			# Propagate outer absolute deadline to sub-command so
			# cooperative-timeout handlers (find_nodes, walk-based
			# commands) can honor it.
			if outer_deadline > 0 and not sub_args.has("_deadline_ms"):
				sub_args["_deadline_ms"] = outer_deadline
			r = _route_command(sub_cmd, sub_args)

		# Enrich sub-result with index + cmd for robust caller parsing.
		# For non-dict sub-commands, cmd is "" but the raw preview is in
		# error.detail.raw so callers can still disambiguate.
		var enriched: Dictionary = r.duplicate(true)
		enriched["index"] = i
		enriched["cmd"] = sub_cmd
		results.append(enriched)

		if r.get("ok", false):
			succeeded += 1
			# Mutator side-effect: if the sub-command returned
			# dirty=true, flip session_dirty here (sub-commands bypass
			# _dispatch_mutation when called via _route_command directly
			# — _route_command's _dispatch_mutation wrapper already ran
			# for each mutator, so dirty is already handled. Nothing
			# extra to do here.)
		else:
			failed += 1
			if stop_on_error:
				return _batch_stopped(i, r, results)

	return {"ok": true, "result": {
		"total": cmds.size(),
		"succeeded": succeeded,
		"failed": failed,
		"results": results,
		"duration_ms": Time.get_ticks_msec() - start_ms,
	}}


# BATCH_STOPPED error helper (distinct from TIMEOUT). `partial_results`
# INCLUDES the failing item so callers see the exact inner error
# structure by index.
func _batch_stopped(failed_index: int, inner_result: Dictionary,
		partial: Array) -> Dictionary:
	var inner_err = inner_result.get("error", {})
	var inner_type = str(inner_err.get("type", "UNKNOWN"))
	return {"ok": false, "error": {
		"type": "BATCH_STOPPED",
		"message": "sub-command %d failed: %s" % [failed_index, inner_type],
		"detail": {
			"failed_index": failed_index,
			"inner_error": inner_err,
			"partial_results": partial,
		},
	}}


# P2-10 dispatch glue for commands/mutation.gd. Mutators return the
# standard ok envelope PLUS a `dirty: true` key when they actually
# mutated the scene. This helper flips session_dirty on success and
# strips the `dirty` key before returning (keeps the user-facing
# contract clean — callers don't need to know about session state).
func _dispatch_mutation(result: Dictionary) -> Dictionary:
	if result.get("ok", false) and result.get("dirty", false):
		_mark_dirty()
	result.erase("dirty")
	return result


func _cmd_debug_mark_dirty(_args: Dictionary) -> Dictionary:
	# Test hook — set dirty flag without a real mutator. P2-10+
	# tests rely on real mutators instead; this exists for P2-03
	# infra verification only.
	_mark_dirty()
	return {"ok": true, "result": {"session_dirty": session_dirty}}


func _cmd_save_scene(_args: Dictionary) -> Dictionary:
	# P2-03 dirty-flag contract + P2-09 save barrier + bytes_written.
	# No-op when flag is clear. On save, calls barrier so the file
	# is visible to subsequent reads.
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return {"ok": false, "error": {"type": "SCENE_NOT_OPEN",
			"message": "no scene open to save", "detail": {}}}
	var path = scene_root.scene_file_path
	if not session_dirty:
		return {"ok": true, "result": {
			"saved": false,
			"was_dirty": false,
			"path": path,
			"bytes_written": 0,
		}}
	EditorInterface.save_scene()
	session_dirty = false
	_save_barrier(path)
	return {"ok": true, "result": {
		"saved": true,
		"was_dirty": true,
		"path": path,
		"bytes_written": _file_size(path),
	}}


func _cmd_save_scene_as(args: Dictionary) -> Dictionary:
	# P2-08 save_scene_as. EditorInterface.save_scene_as is void-
	# returning on 4.6 so we verify success by post-condition:
	#   1. file must exist at target path
	#   2. edited scene's scene_file_path must match target path
	# (design §5 v2.2 + EditorInterface.xml:469-476)
	var path = str(args.get("path", ""))
	if path == "":
		return {"ok": false, "error": {"type": "INVALID_VALUE",
			"message": "path (String) required", "detail": {}}}
	if not path.begins_with("res://"):
		return {"ok": false, "error": {"type": "INVALID_VALUE",
			"message": "path must start with res://",
			"detail": {"path": path}}}
	# Reject .. segments to prevent escape from project root
	# (Q/A M1: Godot's ResourceSaver follows relative paths on Windows).
	for seg in path.substr(6).split("/"):
		if seg == "..":
			return {"ok": false, "error": {"type": "INVALID_VALUE",
				"message": "path cannot contain .. segments",
				"detail": {"path": path}}}
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return {"ok": false, "error": {"type": "SCENE_NOT_OPEN",
			"message": "no scene open to save", "detail": {}}}
	EditorInterface.save_scene_as(path, false)  # with_preview=false
	# Post-verification per design §5 v2.2
	var file_ok = FileAccess.file_exists(path)
	var path_match = EditorInterface.get_edited_scene_root().scene_file_path == path
	if not (file_ok and path_match):
		return {"ok": false, "error": {"type": "SAVE_FAILED",
			"message": "save_scene_as post-verify failed",
			"detail": {
				"path": path,
				"file_exists": file_ok,
				"path_match": path_match,
				"actual_scene_file_path": EditorInterface.get_edited_scene_root().scene_file_path,
			}}}
	session_dirty = false
	_save_barrier(path)
	return {"ok": true, "result": {
		"saved": true,
		"verified": true,
		"path": path,
		"bytes_written": _file_size(path),
	}}


func _cmd_close_scene(_args: Dictionary) -> Dictionary:
	# P2-08 close_scene. Godot 4.6 EditorInterface.close_scene()
	# returns OK on success or ERR_DOES_NOT_EXIST if nothing open.
	# We surface the previous path so callers can confirm which
	# scene was closed; `closed: false` when there was nothing to close.
	var scene_root = EditorInterface.get_edited_scene_root()
	var previous_path = ""
	if scene_root != null:
		previous_path = scene_root.scene_file_path
	var err = EditorInterface.close_scene()
	if err == ERR_DOES_NOT_EXIST:
		return {"ok": true, "result": {
			"closed": false,
			"previous_scene_path": "",
		}}
	if err != OK:
		return {"ok": false, "error": {"type": "INTERNAL",
			"message": "close_scene returned error code %d" % err,
			"detail": {"err_code": err}}}
	return {"ok": true, "result": {
		"closed": true,
		"previous_scene_path": previous_path,
	}}


# P2-09 save-race barrier. After save, tell the editor filesystem
# the file changed, then poll is_scanning() until scan completes or
# we hit the cap. Per Risk #14 / proposal #2131: `filesystem_changed`
# signal does NOT fire on editor-initiated saves, so polling is
# the only reliable barrier. Cap: 2 seconds (design §risk #14).
const _SAVE_BARRIER_TIMEOUT_MS := 2000
const _SAVE_BARRIER_POLL_MS := 20

func _save_barrier(path: String) -> void:
	var fs = EditorInterface.get_resource_filesystem()
	if fs == null:
		return
	fs.update_file(path)
	# Give update_file(path) a frame-tick's worth of time to kick off
	# a scan before we start polling. Without this, if update_file is
	# async (queues to the next frame), the loop polls is_scanning()
	# BEFORE scanning starts, sees false, and returns immediately —
	# next command's FileAccess read races the scan (Q/A finding H3
	# mid-phase). The cost is one 20ms delay on every save.
	OS.delay_msec(_SAVE_BARRIER_POLL_MS)
	var deadline = Time.get_ticks_msec() + _SAVE_BARRIER_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		if not fs.is_scanning():
			return
		OS.delay_msec(_SAVE_BARRIER_POLL_MS)
	push_warning("[godot-pack-edit] _save_barrier timed out after %dms for %s" % [
		_SAVE_BARRIER_TIMEOUT_MS, path])


func _file_size(path: String) -> int:
	var f = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var n = f.get_length()
	f.close()
	return n


func _cmd_open_scene_minimal(args: Dictionary) -> Dictionary:
	var path = args.get("path", "")
	if typeof(path) != TYPE_STRING or path == "":
		return {"ok": false, "error": {"type": "INVALID_VALUE",
			"message": "path (String) required", "detail": {}}}
	if not FileAccess.file_exists(path):
		return {"ok": false, "error": {"type": "SCENE_NOT_FOUND",
			"message": "scene file not found: %s" % path,
			"detail": {"path": path}}}
	EditorInterface.open_scene_from_path(path)
	# Defer a frame so EditorInterface.get_edited_scene_root() reflects
	# the new scene on the next command.
	return {"ok": true, "result": {"opened": path}}


# ─── Lifecycle command handlers (P1-14) ──────────────────────────────

func _cmd_status(_args: Dictionary) -> Dictionary:
	var version_info = Engine.get_version_info()
	var state_name = "unknown"
	if state_machine != null:
		state_name = state_machine.get_state_name()
	return {
		"ok": true,
		"result": {
			"slug": _resolve_slug(),
			"pid": OS.get_process_id(),
			"project": ProjectSettings.globalize_path("res://"),
			"project_name": ProjectSettings.get_setting("application/config/name", ""),
			"channel_dir": channel_dir,
			"ready_state": state_name,
			"godot_version": version_info.get("string", "unknown"),
		},
	}


func _cmd_check_editor_ready(_args: Dictionary) -> Dictionary:
	var fs = EditorInterface.get_resource_filesystem()
	var scene_root = EditorInterface.get_edited_scene_root()
	var state_name = "unknown"
	if state_machine != null:
		state_name = state_machine.get_state_name()
	var scanning = false
	if fs != null:
		scanning = fs.is_scanning()
	return {
		"ok": true,
		"result": {
			"project_open": ProjectSettings.has_setting("application/config/name"),
			"scene_open": scene_root != null,
			"scanning": scanning,
			"ready_state": state_name,
			"session_dirty": session_dirty,
		},
	}


func _cmd_quit(_args: Dictionary) -> Dictionary:
	# Schedule shutdown AFTER the result envelope is written (channel
	# writes result.json synchronously before this handler returns).
	# call_deferred defers to next frame, giving the wrapper time to
	# see result.json before the process dies.
	print("[godot-pack-edit] quit requested via channel")
	get_tree().call_deferred("quit")
	return {
		"ok": true,
		"result": {
			"quitting": true,
			"pid": OS.get_process_id(),
		},
	}


# ─── Channel dir resolution ───────────────────────────────────────────

func _resolve_channel_dir() -> String:
	# Priority (design §3.4):
	#   1. GODOT_PACK_EDIT_CHANNEL_DIR (explicit override)
	#   2. $GODOT_PACK_HOME/projects/{slug}/godot-edit-channel
	#   3. ~/.godot-pack/projects/{slug}/godot-edit-channel (default)
	var explicit = OS.get_environment(CHANNEL_DIR_ENV)
	if explicit != "":
		return _normalize_path(explicit)

	var home = OS.get_environment(GODOT_PACK_HOME_ENV)
	if home == "":
		home = _expand_home(DEFAULT_PACK_HOME)

	var slug = _resolve_slug()
	return _normalize_path("%s/projects/%s/godot-edit-channel" % [home, slug])


func _expand_home(path: String) -> String:
	if not path.begins_with("~"):
		return path
	var home_env = OS.get_environment("HOME")
	if home_env == "":
		home_env = OS.get_environment("USERPROFILE")
	if home_env == "":
		return path  # couldn't resolve; return as-is
	return home_env + path.substr(1)


func _resolve_slug() -> String:
	# Priority:
	#   1. GODOT_PACK_SLUG env var (explicit override)
	#   2. Project directory basename (best-effort; P1-22 ports full
	#      godot-pack-slug for cross-skill parity)
	var explicit = OS.get_environment(GODOT_PACK_SLUG_ENV)
	if explicit != "":
		return explicit

	var project_path = ProjectSettings.globalize_path("res://")
	var normalized = project_path.trim_suffix("/").trim_suffix("\\")
	return normalized.get_file()


func _normalize_path(path: String) -> String:
	return path.replace("\\", "/")


func _ensure_dir(path: String) -> void:
	var err = DirAccess.make_dir_recursive_absolute(path)
	if err != OK and err != ERR_ALREADY_EXISTS:
		push_warning("[godot-pack-edit] mkdir failed for %s: err=%d" % [path, err])


# ─── Heartbeat ────────────────────────────────────────────────────────

func _start_heartbeat() -> void:
	if heartbeat_timer != null and is_instance_valid(heartbeat_timer):
		return
	heartbeat_timer = Timer.new()
	heartbeat_timer.wait_time = HEARTBEAT_INTERVAL_SEC
	heartbeat_timer.one_shot = false
	heartbeat_timer.autostart = true
	heartbeat_timer.timeout.connect(_on_heartbeat)
	add_child(heartbeat_timer)
	_write_heartbeat()


func _stop_heartbeat() -> void:
	if heartbeat_timer == null:
		return
	if is_instance_valid(heartbeat_timer):
		heartbeat_timer.stop()
		heartbeat_timer.queue_free()
	heartbeat_timer = null


func _on_heartbeat() -> void:
	_write_heartbeat()


func _write_heartbeat() -> void:
	if channel_dir == "":
		return
	var path = channel_dir + "/heartbeat"
	var f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("[godot-pack-edit] heartbeat open failed: %s (err=%d)" % [
			path, FileAccess.get_open_error()])
		return
	var data = {
		"pid": OS.get_process_id(),
		"ts": Time.get_datetime_string_from_system(true),
		"ready_state": _last_ready_state,
	}
	f.store_string(JSON.stringify(data))
	f.close()


# ─── State markers ────────────────────────────────────────────────────

func _write_ready_state(state: String) -> void:
	_last_ready_state = state
	if channel_dir == "":
		return
	var path = channel_dir + "/ready.state"
	var f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("[godot-pack-edit] ready.state open failed: %s" % path)
		return
	f.store_string(state)
	f.close()


func _mark_ready_stale() -> void:
	if channel_dir == "":
		return
	var ready_path = channel_dir + "/ready"
	if FileAccess.file_exists(ready_path):
		var err = DirAccess.remove_absolute(ready_path)
		if err != OK:
			push_warning("[godot-pack-edit] ready marker remove failed: err=%d" % err)


# ─── Channel cleanup on launch ────────────────────────────────────────

func _cleanup_stale_channel_files() -> void:
	# Per design §6.13 (v2.4): clean stale transient channel files on
	# bootstrap so a wrapper doesn't send commands to a dead plugin
	# or read stale results.
	#
	# OWNERSHIP BOUNDARY (DO NOT VIOLATE — H3 Q/A assertion):
	#   - `editor.log` is wrapper-owned. Wrapper pre-rotates on launch
	#     BEFORE spawning Godot. Plugin rotating it would race with
	#     wrapper's open file handle on Windows (silent rename failure).
	#   - `pid` is wrapper-owned. Wrapper writes it after spawn; plugin
	#     MUST NOT touch. If `pid` ever appears in this cleanup list,
	#     stale-PID recovery (test group 8) and `_require_running`
	#     both break immediately.
	#
	# Files listed here are transient plugin-owned state from a
	# previous session that survived an ungraceful shutdown.
	if channel_dir == "":
		return

	for name in ["ready", "ready.state", "heartbeat",
				  "command.json", "command.processing", "result.json"]:
		var path = channel_dir + "/" + name
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
