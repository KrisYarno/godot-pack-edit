@tool
extends RefCounted
# commands/resource.gd — Phase 3 resource editing.
#
# Resources (.tres / .res) are Godot's standalone data files. Unlike
# scenes, they have no "currently edited" concept — each load returns
# the cached instance (CACHE_MODE_REUSE) so mutations via
# set_resource_property are visible to subsequent reads. Persistence
# is explicit via save_resource.
#
# Commands:
#   open_resource (P3-01+02): load w/ CACHE_MODE_REPLACE, report
#     stale_cache_detected + class_changed (issue #92778 corner case).
#   get_resource_property (P3-03): read property, serialize via variants.gd.
#   set_resource_property (P3-04): deserialize Variant, write property
#     (in-memory; save_resource persists).
#   save_resource (P3-05): ResourceSaver.save + post-verify + filesystem
#     barrier (mirrors P2-09 scene save barrier).
#   create_resource (P3-06): Instantiate.instantiate_class + save to path.

const Instantiate = preload("res://addons/godot_pack_editor/instantiate.gd")
const Variants = preload("res://addons/godot_pack_editor/variants.gd")
const Suggester = preload("res://addons/godot_pack_editor/suggester.gd")


static func _err(type: String, message: String, detail: Dictionary = {}) -> Dictionary:
	return {"ok": false, "error": {"type": type, "message": message, "detail": detail}}


# Strong-reference cache for loaded resources. Godot's ResourceLoader
# cache holds weak references for script-based Resources, so between
# command invocations the resource can be GC'd — then set_resource_property
# mutates one instance while the next get_resource_property loads a new one.
# Workaround: hold a strong ref here, keyed by path.
#
# P5-10: LRU semantics. `_loaded_order` is the MRU-ordered path list
# (front=oldest, back=newest). On access the path is promoted to the
# back. On overflow (size > MAX_CACHE_SIZE) the front is evicted.
static var _loaded: Dictionary = {}
static var _loaded_order: Array = []
const MAX_CACHE_SIZE := 100


# Insert-or-promote path. When cap exceeded, pop-front until within cap.
static func _cache_touch(path: String, res: Resource) -> void:
	if _loaded.has(path):
		_loaded_order.erase(path)
	_loaded[path] = res
	_loaded_order.append(path)
	while _loaded_order.size() > MAX_CACHE_SIZE:
		var oldest = _loaded_order.pop_front()
		_loaded.erase(oldest)


# Promote existing entry to MRU end (no insert, no eviction).
static func _cache_promote(path: String) -> void:
	if _loaded.has(path):
		_loaded_order.erase(path)
		_loaded_order.append(path)


# Get-or-load pattern used by get/set/save. open_resource replaces
# the cache entry (force-reload). create_resource populates after save.
static func _get_or_load(path: String) -> Resource:
	if _loaded.has(path):
		_cache_promote(path)
		return _loaded[path]
	var r = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
	if r != null:
		_cache_touch(path, r)
	return r


# ─── P5-11: close_resource + flush_resource_cache ───────────────────

static func close_resource(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	# Defense-in-depth: same res:// + `..` guards as open_resource. Prevents
	# ghost cache entries reachable via alternate spellings.
	if not path.begins_with("res://"):
		return _err("INVALID_VALUE", "path must start with res://",
			{"path": path})
	for seg in path.substr(6).split("/"):
		if seg == "..":
			return _err("INVALID_VALUE",
				"path cannot contain .. segments", {"path": path})
	var was = _loaded.has(path)
	_loaded.erase(path)
	_loaded_order.erase(path)
	return {"ok": true, "result": {"closed": true, "was_cached": was}}


static func flush_resource_cache(_args: Dictionary) -> Dictionary:
	var n = _loaded.size()
	_loaded.clear()
	_loaded_order.clear()
	return {"ok": true, "result": {"flushed": true, "count": n}}


# ─── P5-12: _debug_resource_cache_state ──────────────────────────────

static func debug_cache_state(_args: Dictionary) -> Dictionary:
	return {"ok": true, "result": {
		"size": _loaded.size(),
		"max": MAX_CACHE_SIZE,
		"paths_mru": _loaded_order.duplicate(),
	}}


# ─── P3-01 + P3-02: open_resource ──────────────────────────────────────

static func open_resource(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	if not path.begins_with("res://"):
		return _err("INVALID_VALUE", "path must start with res://",
			{"path": path})
	# Reject .. segments (Q/A M1 path-traversal defense).
	for seg in path.substr(6).split("/"):
		if seg == "..":
			return _err("INVALID_VALUE",
				"path cannot contain .. segments", {"path": path})
	if not ResourceLoader.exists(path):
		return _err("RESOURCE_NOT_FOUND", "resource file not found: %s" % path,
			{"path": path})

	# Capture cache state BEFORE force-reload so we can report whether
	# the user hit a stale-cache situation (design §6.9 + Risk #13).
	var stale = ResourceLoader.has_cached(path)
	var cached_class = ""
	if stale:
		var cached = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
		if cached != null:
			cached_class = cached.get_class()

	# CACHE_MODE_REPLACE: reload from disk, drop cached instance.
	# Per ResourceLoader 4.6 type-conditional identity rule, if the
	# on-disk class no longer matches the cached class, the cached
	# instance is invalidated and callers should re-inspect.
	var fresh = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if fresh == null:
		return _err("RESOURCE_LOAD_FAILED",
			"load returned null: %s" % path, {"path": path})
	# Populate strong-ref cache so subsequent get/set see the same instance.
	# Uses LRU touch so cap + eviction behave correctly (P5-10).
	_cache_touch(path, fresh)

	var fresh_class = fresh.get_class()
	var class_changed = stale and cached_class != "" and cached_class != fresh_class

	var script_path = ""
	var s = fresh.get_script()
	if s != null:
		script_path = s.resource_path

	return {
		"ok": true,
		"result": {
			"path": path,
			"class": fresh_class,
			"script": script_path,
			"stale_cache_detected": stale,
			"class_changed": class_changed,
			"cached_class_before_reload": cached_class,
		},
	}


# ─── P3-03: get_resource_property ──────────────────────────────────────

static func get_resource_property(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var prop_name = str(args.get("property_name", ""))
	if path == "" or prop_name == "":
		return _err("INVALID_VALUE", "path + property_name (Strings) required")
	if not ResourceLoader.exists(path):
		return _err("RESOURCE_NOT_FOUND", "resource not found: %s" % path,
			{"path": path})

	var res = _get_or_load(path)
	if res == null:
		return _err("RESOURCE_LOAD_FAILED", "load returned null", {"path": path})

	var found = false
	for p in res.get_property_list():
		if p.get("name", "") == prop_name:
			found = true
			break
	if not found:
		return _err("PROPERTY_NOT_FOUND",
			"property not found: %s" % prop_name,
			{
				"path": path,
				"property_name": prop_name,
				"suggestions": Suggester.suggest_property(res, prop_name),
			})

	var value = res.get(prop_name)
	var se = Variants.serialize(value)
	return {
		"ok": true,
		"result": {
			"path": path,
			"property_name": prop_name,
			"type": se.type,
			"value": se.value,
		},
	}


# ─── P3-04: set_resource_property ──────────────────────────────────────

static func set_resource_property(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var prop_name = str(args.get("property_name", ""))
	var value_payload = args.get("value", null)
	if path == "" or prop_name == "":
		return _err("INVALID_VALUE", "path + property_name (Strings) required")
	if not ResourceLoader.exists(path):
		return _err("RESOURCE_NOT_FOUND", "resource not found: %s" % path,
			{"path": path})

	var res = _get_or_load(path)
	if res == null:
		return _err("RESOURCE_LOAD_FAILED", "load returned null", {"path": path})

	var found = false
	for p in res.get_property_list():
		if p.get("name", "") == prop_name:
			found = true
			break
	if not found:
		return _err("PROPERTY_NOT_FOUND",
			"property not found: %s" % prop_name,
			{
				"path": path,
				"property_name": prop_name,
				"suggestions": Suggester.suggest_property(res, prop_name),
			})

	var de = Variants.deserialize(value_payload)
	if not de.ok:
		var err_type = "INVALID_VALUE"
		if de.get("error", "") == "UNSUPPORTED_TYPE":
			err_type = "UNSUPPORTED_TYPE"
		return _err(err_type, "deserialize failed: %s" % de.error,
			{"property_name": prop_name, "inner_detail": de.get("detail", {})})

	res.set(prop_name, de.value)
	# Re-read to confirm
	var stored = res.get(prop_name)
	var se = Variants.serialize(stored)
	return {
		"ok": true,
		"result": {
			"path": path,
			"property_name": prop_name,
			"type": se.type,
			"value": se.value,
			"persisted": false,  # call save_resource to persist to disk
		},
	}


# ─── P3-05: save_resource ──────────────────────────────────────────────

static func save_resource(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	if not ResourceLoader.exists(path):
		return _err("RESOURCE_NOT_FOUND", "resource not found: %s" % path,
			{"path": path})

	var res = _get_or_load(path)
	if res == null:
		return _err("RESOURCE_LOAD_FAILED", "load returned null", {"path": path})

	var err = ResourceSaver.save(res, path)
	if err != OK:
		return _err("SAVE_FAILED",
			"ResourceSaver.save returned err=%d" % err,
			{"path": path, "err_code": err})

	# Post-verify: file must exist
	if not FileAccess.file_exists(path):
		return _err("SAVE_FAILED",
			"post-save file_exists check failed: %s" % path,
			{"path": path})

	# Filesystem barrier (mirrors P2-09 scene save barrier)
	_save_barrier(path)

	var f = FileAccess.open(path, FileAccess.READ)
	var bytes_written = 0
	if f != null:
		bytes_written = f.get_length()
		f.close()

	return {
		"ok": true,
		"result": {
			"path": path,
			"saved": true,
			"bytes_written": bytes_written,
		},
	}


# ─── P3-06: create_resource ────────────────────────────────────────────

static func create_resource(args: Dictionary) -> Dictionary:
	var class_name_str = str(args.get("class_name", ""))
	var save_path = str(args.get("save_path", ""))
	if class_name_str == "" or save_path == "":
		return _err("INVALID_VALUE", "class_name + save_path (Strings) required")
	if not save_path.begins_with("res://"):
		return _err("INVALID_VALUE", "save_path must start with res://",
			{"save_path": save_path})
	# Reject .. segments (Q/A M1 path-traversal defense).
	for seg in save_path.substr(6).split("/"):
		if seg == "..":
			return _err("INVALID_VALUE",
				"save_path cannot contain .. segments",
				{"save_path": save_path})

	var r = Instantiate.instantiate_class(class_name_str)
	if not r.ok:
		var detail = r.get("detail", {}).duplicate()
		detail["suggestions"] = r.get("suggestions", [])
		return _err(r.error, "instantiate failed: %s" % class_name_str, detail)

	var inst = r.value
	if not (inst is Resource):
		# Free non-Resource Object so we don't leak. Node subclasses land
		# here — create_resource is for Resource subclasses only.
		if inst is Node:
			inst.queue_free()
		elif inst is Object and not (inst is RefCounted):
			inst.free()
		return _err("INVALID_VALUE",
			"class_name '%s' is not a Resource subclass" % class_name_str,
			{"class_name": class_name_str,
				"instantiated_class": inst.get_class() if inst != null else ""})

	var res = inst as Resource
	# Populate cache so subsequent get/set/save on this path see the
	# same instance. Uses LRU touch (P5-10).
	_cache_touch(save_path, res)
	var err = ResourceSaver.save(res, save_path)
	if err != OK:
		return _err("SAVE_FAILED",
			"ResourceSaver.save returned err=%d" % err,
			{"save_path": save_path, "err_code": err})
	if not FileAccess.file_exists(save_path):
		return _err("SAVE_FAILED",
			"post-save file_exists check failed",
			{"save_path": save_path})

	_save_barrier(save_path)

	return {
		"ok": true,
		"result": {
			"save_path": save_path,
			"class": res.get_class(),
			"script_path": res.get_script().resource_path if res.get_script() != null else "",
		},
	}


# Filesystem barrier: mirrors plugin.gd _save_barrier for resources.
# Cap 2s; poll 20ms; initial 20ms delay for update_file to start scan.
const _RES_BARRIER_TIMEOUT_MS := 2000
const _RES_BARRIER_POLL_MS := 20

static func _save_barrier(path: String) -> void:
	var fs = EditorInterface.get_resource_filesystem()
	if fs == null:
		return
	fs.update_file(path)
	OS.delay_msec(_RES_BARRIER_POLL_MS)
	var deadline = Time.get_ticks_msec() + _RES_BARRIER_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		if not fs.is_scanning():
			return
		OS.delay_msec(_RES_BARRIER_POLL_MS)
	push_warning("[godot-pack-edit] resource _save_barrier timed out after %dms for %s" % [
		_RES_BARRIER_TIMEOUT_MS, path])
