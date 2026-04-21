@tool
extends RefCounted
# commands/inspection.gd — read-only inspection commands.
#
# Phase 1: get_tree, get_node_info, list_global_classes. Others (P1-17,
# P1-18) to come. All static — no per-instance state.
#
# Path convention (design §5.2):
#   Paths in/out use the form `/root/<scene_root_name>[/child/...]`
#   This mirrors the runtime scene tree convention even though
#   editor-edited scenes aren't actually at /root/ in the live tree.
#   Lets the caller use one path idiom across runtime + editor.


static func _node_path(node: Node, scene_root: Node) -> String:
	if node == scene_root:
		return "/root/" + str(scene_root.name)
	return "/root/" + str(scene_root.name) + "/" + str(scene_root.get_path_to(node))


static func _resolve_node(node_path_input: String, scene_root: Node) -> Node:
	# Accepts: "/root/SceneName", "/root/SceneName/Child", ".", "Child/Sub"
	var p = node_path_input.strip_edges()
	if p == "" or p == "." or p == "/root/" + str(scene_root.name):
		return scene_root
	var prefix = "/root/" + str(scene_root.name) + "/"
	if p.begins_with(prefix):
		p = p.substr(prefix.length())
	elif p.begins_with("/root/"):
		return null  # different scene root — can't resolve
	return scene_root.get_node_or_null(p)


static func _error(type: String, message: String, detail: Dictionary = {}) -> Dictionary:
	return {
		"ok": false,
		"error": {"type": type, "message": message, "detail": detail},
	}


# P1-09 cooperative-timeout helper. Handlers that iterate large datasets
# call this every N items; returns true if the command's deadline has
# passed (handler should abort with TIMEOUT).
static func _past_deadline(args: Dictionary) -> bool:
	var d = args.get("_deadline_ms", 0)
	return d > 0 and Time.get_ticks_msec() > d


# ─── get_tree ─────────────────────────────────────────────────────────

static func get_tree(_args: Dictionary, ready_state: String) -> Dictionary:
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene currently open in the editor")
	return {
		"ok": true,
		"result": {
			"scene_file": scene_root.scene_file_path,
			"is_dirty": false,  # TODO P2: track via session-dirty flag
			"ready_state": ready_state,
			"root": _serialize_node(scene_root, scene_root),
		},
	}


static func _serialize_node(node: Node, scene_root: Node) -> Dictionary:
	var script_path = null
	var script = node.get_script()
	if script != null:
		script_path = script.resource_path
	var owner_path = null
	if node.owner != null:
		owner_path = _node_path(node.owner, scene_root)
	var children = []
	for child in node.get_children():
		children.append(_serialize_node(child, scene_root))
	return {
		"path": _node_path(node, scene_root),
		"name": str(node.name),
		"class": node.get_class(),
		"script": script_path,
		"groups": node.get_groups(),
		"owner_path": owner_path,
		"children": children,
	}


# ─── get_node_info ────────────────────────────────────────────────────

static func get_node_info(args: Dictionary) -> Dictionary:
	var node_path = args.get("node_path", "")
	if typeof(node_path) != TYPE_STRING or node_path == "":
		return _error("INVALID_VALUE", "node_path (String) is required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(node_path, scene_root)
	if node == null:
		return _error("NODE_NOT_FOUND", "node not found: %s" % node_path,
			{"node_path": node_path})

	var script_path = null
	var script = node.get_script()
	if script != null:
		script_path = script.resource_path
	var owner_path = null
	if node.owner != null:
		owner_path = _node_path(node.owner, scene_root)

	var property_names = []
	for p in node.get_property_list():
		# Skip internal category markers
		if p.get("usage", 0) & PROPERTY_USAGE_CATEGORY:
			continue
		var n = p.get("name", "")
		if n == "" or n.begins_with("_"):
			continue
		property_names.append(n)

	var method_names = []
	for m in node.get_method_list():
		var n = m.get("name", "")
		if n == "" or n.begins_with("_"):
			continue
		method_names.append(n)

	return {
		"ok": true,
		"result": {
			"path": _node_path(node, scene_root),
			"class": node.get_class(),
			"script": script_path,
			"groups": node.get_groups(),
			"owner_path": owner_path,
			"property_names": property_names,
			"method_names": method_names,
		},
	}


const Variants = preload("res://addons/godot_pack_editor/variants.gd")


# ─── get_property / get_properties (P1-17) ───────────────────────────

# P2-01: delegate to variants.gd (full 23-type coverage). Retains
# inline version below marked @deprecated for reference; inspection
# now uses Variants.serialize() exclusively.
static func _serialize_variant(value: Variant) -> Dictionary:
	return Variants.serialize(value)


# LEGACY inline serializer (Phase 1). Kept for reference only; not
# called. Safe to remove after Phase 2 ships.
static func _serialize_variant_legacy(value: Variant) -> Dictionary:
	var t = typeof(value)
	match t:
		TYPE_NIL:
			return {"type": "null", "value": null}
		TYPE_BOOL:
			return {"type": "bool", "value": value}
		TYPE_INT:
			return {"type": "int", "value": value}
		TYPE_FLOAT:
			return {"type": "float", "value": value}
		TYPE_STRING:
			return {"type": "String", "value": value}
		TYPE_STRING_NAME:
			return {"type": "StringName", "value": {"__type": "StringName", "value": str(value)}}
		TYPE_VECTOR2:
			return {"type": "Vector2",
				"value": {"__type": "Vector2", "x": value.x, "y": value.y}}
		TYPE_VECTOR2I:
			return {"type": "Vector2i",
				"value": {"__type": "Vector2i", "x": value.x, "y": value.y}}
		TYPE_VECTOR3:
			return {"type": "Vector3",
				"value": {"__type": "Vector3", "x": value.x, "y": value.y, "z": value.z}}
		TYPE_VECTOR3I:
			return {"type": "Vector3i",
				"value": {"__type": "Vector3i", "x": value.x, "y": value.y, "z": value.z}}
		TYPE_COLOR:
			return {"type": "Color",
				"value": {"__type": "Color", "r": value.r, "g": value.g, "b": value.b, "a": value.a}}
		TYPE_NODE_PATH:
			return {"type": "NodePath",
				"value": {"__type": "NodePath", "path": str(value)}}
		TYPE_OBJECT:
			if value == null:
				return {"type": "Resource", "value": null}
			if value is Resource:
				return {"type": "Resource",
					"value": {"__type": "Resource", "resource_path": (value as Resource).resource_path}}
			return {"type": "UNSUPPORTED", "value": null}
		_:
			return {"type": "UNSUPPORTED", "value": null}


static func _node_has_property(node: Node, name: String) -> bool:
	for p in node.get_property_list():
		if p.get("name", "") == name:
			return true
	return false


static func get_property(args: Dictionary) -> Dictionary:
	var node_path = args.get("node_path", "")
	var property_name = args.get("property_name", "")
	if typeof(node_path) != TYPE_STRING or node_path == "":
		return _error("INVALID_VALUE", "node_path (String) required")
	if typeof(property_name) != TYPE_STRING or property_name == "":
		return _error("INVALID_VALUE", "property_name (String) required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(node_path, scene_root)
	if node == null:
		return _error("NODE_NOT_FOUND", "node not found: %s" % node_path,
			{"node_path": node_path})

	if not _node_has_property(node, property_name):
		return _error("PROPERTY_NOT_FOUND",
			"property not found: %s" % property_name,
			{"node_path": node_path, "property": property_name})

	var value = node.get(property_name)
	var serialized = _serialize_variant(value)
	return {
		"ok": true,
		"result": {
			"path": _node_path(node, scene_root),
			"property": property_name,
			"type": serialized.type,
			"value": serialized.value,
		},
	}


static func get_properties(args: Dictionary) -> Dictionary:
	var node_path = args.get("node_path", "")
	var property_names = args.get("property_names", [])
	if typeof(node_path) != TYPE_STRING or node_path == "":
		return _error("INVALID_VALUE", "node_path (String) required")
	if typeof(property_names) != TYPE_ARRAY:
		return _error("INVALID_VALUE", "property_names (Array) required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(node_path, scene_root)
	if node == null:
		return _error("NODE_NOT_FOUND", "node not found: %s" % node_path,
			{"node_path": node_path})

	# Precompute valid property set
	var valid = {}
	for p in node.get_property_list():
		valid[p.get("name", "")] = true

	var properties = {}
	for name in property_names:
		if typeof(name) != TYPE_STRING:
			continue
		if not valid.has(name):
			properties[name] = {"error": "PROPERTY_NOT_FOUND"}
			continue
		var value = node.get(name)
		var serialized = _serialize_variant(value)
		properties[name] = {"type": serialized.type, "value": serialized.value}

	return {
		"ok": true,
		"result": {
			"path": _node_path(node, scene_root),
			"properties": properties,
		},
	}


# ─── list_scenes / list_resources (P1-18) ────────────────────────────

static func list_scenes(args: Dictionary) -> Dictionary:
	var scenes = []
	var deadline_ms = args.get("_deadline_ms", 0)
	if not _walk_dir("res://", [".tscn"], scenes, deadline_ms):
		return _error("TIMEOUT", "list_scenes exceeded command timeout while walking filesystem")
	scenes.sort()
	return {"ok": true, "result": {"scenes": scenes}}


static func list_resources(args: Dictionary) -> Dictionary:
	var resources = []
	var deadline_ms = args.get("_deadline_ms", 0)
	if not _walk_dir("res://", [".tres"], resources, deadline_ms):
		return _error("TIMEOUT", "list_resources exceeded command timeout while walking filesystem")
	resources.sort()
	return {"ok": true, "result": {"resources": resources}}


# Returns false if deadline exceeded mid-walk (P1-09). Check on entry
# + every 100 items — balances overhead vs. timeout granularity.
static func _walk_dir(dir_path: String, exts: Array, acc: Array, deadline_ms: int = 0) -> bool:
	# Early-out if caller's deadline is already in the past (supports
	# tight-deadline tests).
	if deadline_ms > 0 and Time.get_ticks_msec() > deadline_ms:
		return false
	var dir = DirAccess.open(dir_path)
	if dir == null:
		return true
	dir.list_dir_begin()
	var checked = 0
	while true:
		var entry = dir.get_next()
		if entry == "":
			break
		if entry.begins_with("."):
			continue
		checked += 1
		if deadline_ms > 0 and checked % 100 == 0 and Time.get_ticks_msec() > deadline_ms:
			dir.list_dir_end()
			return false
		var full_path = dir_path
		if not full_path.ends_with("/"):
			full_path += "/"
		full_path += entry
		if dir.current_is_dir():
			if not _walk_dir(full_path, exts, acc, deadline_ms):
				dir.list_dir_end()
				return false
		else:
			for ext in exts:
				if entry.ends_with(ext):
					acc.append(full_path)
					break
	dir.list_dir_end()
	return true


# ─── list_global_classes ──────────────────────────────────────────────

static func list_global_classes(_args: Dictionary) -> Dictionary:
	# Field is `class` not `name` in 4.6 (ProjectSettings.xml, v2.2
	# web-Q/A correction).
	var classes = []
	for cls in ProjectSettings.get_global_class_list():
		classes.append({
			"class": cls.get("class", ""),
			"base": cls.get("base", ""),
			"language": cls.get("language", ""),
			"path": cls.get("path", ""),
			"icon": cls.get("icon", ""),
		})
	return {
		"ok": true,
		"result": {"classes": classes},
	}
