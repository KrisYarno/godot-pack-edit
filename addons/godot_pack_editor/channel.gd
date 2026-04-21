@tool
extends RefCounted
# channel.gd — file-based command channel (plugin side).
#
# Polls command.json at 50ms intervals. When a command arrives:
#   1. read + delete command.json (claim-via-delete avoids NTFS rename-
#      onto-existing quirks per web-Q/A #8 and issue #114267)
#   2. atomically write command.processing (pre-delete + rename pattern)
#   3. dispatch to registered handler
#   4. atomically write result.json with matching seq
#   5. delete command.processing
#
# Envelope validation is minimal here (structural sanity only); full
# validation is P1-04. This file handles ONLY the transport layer.
#
# Does NOT own a Node — relies on a host Node (the plugin) to parent
# the poll timer.

const POLL_INTERVAL_SEC := 0.05
# P1-09: soft command timeout. Cooperative — handlers that iterate
# large datasets inspect args["_deadline_ms"] and abort with TIMEOUT.
# Sub-timeout-aware handlers complete synchronously; the timeout is
# a warning-log only for them. Hard interruption needs Phase 2+
# coroutine infrastructure (P2-09 save barrier exercises this path).
const COMMAND_TIMEOUT_MS := 10000

var channel_dir: String = ""
var dispatcher: Callable
var poll_timer: Timer = null
var _host: Node = null


func _init(dir: String, disp: Callable) -> void:
	channel_dir = dir
	dispatcher = disp


func start(host: Node) -> void:
	if poll_timer != null:
		return  # already running
	_host = host
	poll_timer = Timer.new()
	poll_timer.wait_time = POLL_INTERVAL_SEC
	poll_timer.one_shot = false
	poll_timer.autostart = true
	poll_timer.timeout.connect(_poll)
	host.add_child(poll_timer)


func stop() -> void:
	if poll_timer != null and is_instance_valid(poll_timer):
		poll_timer.stop()
		poll_timer.queue_free()
	poll_timer = null
	_host = null


# ─── Poll ─────────────────────────────────────────────────────────────

func _poll() -> void:
	if channel_dir == "":
		return
	# H2: detect orphaned command.processing from a prior crashed
	# dispatch. If one exists AND there's no command.json pending,
	# the previous dispatch died mid-command — clean up so the
	# next command doesn't look stuck "in-flight" to external observers.
	var processing_path = channel_dir + "/command.processing"
	var cmd_path = channel_dir + "/command.json"
	if not FileAccess.file_exists(cmd_path):
		if FileAccess.file_exists(processing_path):
			push_warning("[godot-pack-edit/channel] orphaned command.processing detected (previous dispatch crashed); cleaning up")
			DirAccess.remove_absolute(processing_path)
		return
	# P1-04 partial-write guard: if the wrapper's atomic rename is in
	# progress (or the wrapper mistakenly writes non-atomically), the
	# file may exist with size 0. Skip this poll and retry; the file
	# will be complete on a subsequent tick.
	var size = _file_size(cmd_path)
	if size <= 0:
		return
	_handle_command(cmd_path)


func _file_size(path: String) -> int:
	var f = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var size = f.get_length()
	f.close()
	return size


func _handle_command(cmd_path: String) -> void:
	# Step 1: read
	var f = FileAccess.open(cmd_path, FileAccess.READ)
	if f == null:
		push_warning("[godot-pack-edit/channel] command.json open failed: err=%d" %
			FileAccess.get_open_error())
		return
	var text = f.get_as_text()
	f.close()

	# Step 2: claim by deleting source (NTFS-safe)
	var del_err = DirAccess.remove_absolute(cmd_path)
	if del_err != OK:
		push_warning("[godot-pack-edit/channel] command.json delete failed: err=%d" % del_err)
		# Proceed anyway; wrapper should tolerate duplicate results by seq match.

	# Parse
	var json = JSON.new()
	var parse_err = json.parse(text)
	if parse_err != OK:
		_write_error({}, "INVALID_ENVELOPE",
			"JSON parse failed: %s (line %d)" % [json.get_error_message(), json.get_error_line()])
		return
	var envelope = json.data
	if typeof(envelope) != TYPE_DICTIONARY:
		_write_error({}, "INVALID_ENVELOPE", "envelope is not a JSON object")
		return

	# Envelope validation (P1-04):
	var seq = envelope.get("seq", null)
	if seq == null:
		_write_error(envelope, "INVALID_ENVELOPE", "missing required field: seq")
		return
	if typeof(seq) != TYPE_INT and typeof(seq) != TYPE_FLOAT:
		_write_error(envelope, "INVALID_ENVELOPE",
			"seq must be a number (got type %d)" % typeof(seq))
		return
	var cmd = envelope.get("cmd", null)
	if cmd == null or typeof(cmd) != TYPE_STRING or cmd == "":
		_write_error(envelope, "INVALID_ENVELOPE",
			"cmd must be a non-empty string")
		return
	var args = envelope.get("args", {})
	if typeof(args) != TYPE_DICTIONARY:
		_write_error(envelope, "INVALID_ENVELOPE",
			"args must be a JSON object")
		return

	# Step 3: write command.processing (marker that a command is in flight)
	_write_atomic("command.processing", JSON.stringify(envelope))

	# Step 4: dispatch with deadline injected into args. Handlers that
	# iterate large datasets read args["_deadline_ms"] for cooperative
	# timeout (P1-09). Callers may request a tighter timeout via
	# args["_timeout_ms"] (clamped to the hard ceiling).
	var start_ms = Time.get_ticks_msec()
	var timeout_ms = COMMAND_TIMEOUT_MS
	if args.has("_timeout_ms"):
		var user_timeout = args["_timeout_ms"]
		if typeof(user_timeout) in [TYPE_INT, TYPE_FLOAT]:
			var ut = int(user_timeout)
			if ut > 0 and ut < timeout_ms:
				timeout_ms = ut
	var args_with_deadline = args.duplicate(true)
	args_with_deadline["_deadline_ms"] = start_ms + timeout_ms
	var dispatch_result: Dictionary = {}
	if dispatcher.is_valid():
		var raw = dispatcher.call(cmd, args_with_deadline)
		if typeof(raw) == TYPE_DICTIONARY:
			dispatch_result = raw
		else:
			dispatch_result = {
				"ok": false,
				"error": {"type": "INTERNAL",
					"message": "dispatcher returned non-dict: %s" % str(raw)},
			}
	else:
		dispatch_result = {
			"ok": false,
			"error": {"type": "INTERNAL", "message": "no dispatcher registered"},
		}
	var duration = Time.get_ticks_msec() - start_ms
	if duration > COMMAND_TIMEOUT_MS:
		push_warning("[godot-pack-edit/channel] command '%s' exceeded soft timeout (%dms > %dms); consider adding deadline checks to the handler" % [
			cmd, duration, COMMAND_TIMEOUT_MS])

	# Step 5: compose result envelope
	var result_envelope = {
		"seq": seq,
		"cmd": cmd,
		"duration_ms": duration,
		"ts": Time.get_datetime_string_from_system(true),
	}
	if dispatch_result.get("ok", false):
		result_envelope["ok"] = true
		result_envelope["result"] = dispatch_result.get("result", {})
	else:
		result_envelope["ok"] = false
		var err = dispatch_result.get("error", {})
		if typeof(err) != TYPE_DICTIONARY:
			err = {"type": "INTERNAL", "message": str(err)}
		result_envelope["error"] = err

	# H2: delete command.processing BEFORE result write. If result
	# write then fails, orphan is still cleaned; next poll won't see
	# a stale in-flight marker. Previously: delete came after result
	# write, so a result-write failure would leave processing orphaned.
	_delete_file("command.processing")

	# Step 6: write result.json atomically
	_write_atomic("result.json", JSON.stringify(result_envelope))


# ─── Atomic file helpers ──────────────────────────────────────────────

func _write_atomic(final_name: String, payload: String) -> void:
	# Pattern: write .tmp, pre-delete final, rename .tmp → final.
	# Pre-delete mitigates NTFS rename-onto-existing (confirmed a
	# directory-level issue in Godot #114267, but we keep the pattern
	# for files as defensive insurance per design §3.2 / §7 #17 v2.2).
	var tmp_name = final_name + ".tmp"
	var tmp_path = channel_dir + "/" + tmp_name
	var final_path = channel_dir + "/" + final_name

	var f = FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		push_warning("[godot-pack-edit/channel] tmp write failed: %s (err=%d)" % [
			tmp_path, FileAccess.get_open_error()])
		return
	f.store_string(payload)
	f.close()

	if FileAccess.file_exists(final_path):
		DirAccess.remove_absolute(final_path)

	var da = DirAccess.open(channel_dir)
	if da == null:
		push_warning("[godot-pack-edit/channel] DirAccess.open failed for %s" % channel_dir)
		return
	var err = da.rename(tmp_name, final_name)
	if err != OK:
		push_warning("[godot-pack-edit/channel] rename %s → %s failed: err=%d" % [
			tmp_name, final_name, err])


func _delete_file(name: String) -> void:
	var path = channel_dir + "/" + name
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _write_error(envelope: Dictionary, error_type: String, message: String) -> void:
	var seq_val = envelope.get("seq", null)
	var cmd_val = envelope.get("cmd", "")
	var result_envelope = {
		"seq": seq_val if seq_val != null else -1,
		"cmd": cmd_val if typeof(cmd_val) == TYPE_STRING else "",
		"ok": false,
		"error": {"type": error_type, "message": message, "detail": {}},
		"duration_ms": 0,
		"ts": Time.get_datetime_string_from_system(true),
	}
	_write_atomic("result.json", JSON.stringify(result_envelope))
