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

static func get_tree(_args: Dictionary, ready_state: String, session_dirty: bool = false) -> Dictionary:
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene currently open in the editor")
	return {
		"ok": true,
		"result": {
			"scene_file": scene_root.scene_file_path,
			"is_dirty": session_dirty,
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
	# Filter category + group/subgroup markers (inspector organization
	# only, not real properties) per Q/A finding M8.
	var _noise_usage = PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
	for p in node.get_property_list():
		if p.get("usage", 0) & _noise_usage:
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


# ─── list_global_classes (P5-16: extends filter) ──────────────────────

static func list_global_classes(args: Dictionary) -> Dictionary:
	# Field is `class` not `name` in 4.6 (ProjectSettings.xml, v2.2
	# web-Q/A correction). P5-16: `extends` filter walks each user
	# class's base chain to find transitive inheritance (user-to-user
	# or user-to-engine).
	var extends_filter = str(args.get("extends", ""))
	var raw = ProjectSettings.get_global_class_list()
	var classes = []
	for cls in raw:
		if extends_filter != "":
			if not _class_inherits(cls, extends_filter, raw):
				continue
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


# Walk a global-class base chain. `base` can be a user class name
# OR an engine class name. Stops at engine roots; uses
# ClassDB.is_parent_class for engine comparisons.
static func _class_inherits(cls: Dictionary, target: String, all_classes: Array) -> bool:
	var base = str(cls.get("base", ""))
	if base == target:
		return true
	# Walk user-class base chain first.
	var visited = {}
	var current = base
	while current != "" and not visited.has(current):
		visited[current] = true
		# Check if current matches target directly
		if current == target:
			return true
		# Is current a user global class? Walk its base.
		var found_user = false
		for uc in all_classes:
			if str(uc.get("class", "")) == current:
				current = str(uc.get("base", ""))
				found_user = true
				break
		if not found_user:
			# current is an engine class — check ClassDB against target.
			if ClassDB.class_exists(current) and ClassDB.is_parent_class(current, target):
				return true
			break
	return false


# ─── find_nodes (P5-04) ──────────────────────────────────────────────

static func find_nodes(args: Dictionary) -> Dictionary:
	var in_group = str(args.get("in_group", ""))
	var class_ = str(args.get("class", ""))
	var class_inherits = str(args.get("class_inherits", ""))
	var script_path = _normalize_res_path(str(args.get("script_path", "")))
	var name_pattern = str(args.get("name_pattern", ""))
	var under_path = str(args.get("under_path", ""))

	var any_filter = in_group != "" or class_ != "" or class_inherits != "" \
			or script_path != "" or name_pattern != ""
	if not any_filter:
		return _error("INVALID_VALUE",
			"at least one filter required (in_group, class, class_inherits, script_path, name_pattern)",
			{})

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene open")

	var start = scene_root
	if under_path != "":
		start = _resolve_node(under_path, scene_root)
		if start == null:
			return _error("NODE_NOT_FOUND", "under_path not found: %s" % under_path,
				{"under_path": under_path})

	var matches: Array = []
	_walk_collect(start, scene_root, in_group, class_, class_inherits,
			script_path, name_pattern, matches)
	matches.sort()  # deterministic order
	return {"ok": true, "result": {"matches": matches, "count": matches.size()}}


static func _walk_collect(node: Node, root: Node, in_group: String,
		cls: String, inh: String, spath: String, npat: String,
		acc: Array) -> void:
	if _node_matches(node, in_group, cls, inh, spath, npat):
		acc.append(_node_path(node, root))
	for child in node.get_children():
		_walk_collect(child, root, in_group, cls, inh, spath, npat, acc)


static func _node_matches(node: Node, in_group: String, cls: String,
		inh: String, spath: String, npat: String) -> bool:
	if in_group != "" and not node.is_in_group(in_group):
		return false
	if cls != "" and node.get_class() != cls:
		return false
	if inh != "" and not _node_inherits_from(node, inh):
		return false
	if spath != "":
		var s = node.get_script()
		if s == null or s.resource_path != spath:
			return false
	if npat != "" and not str(node.name).match(npat):
		return false
	return true


static func _node_inherits_from(node: Node, target_class: String) -> bool:
	# Engine class check first — cheapest.
	if ClassDB.is_parent_class(node.get_class(), target_class):
		return true
	# User class check — walk node's script's base_script chain.
	var s = node.get_script()
	while s != null:
		if _script_matches_class_name(s, target_class):
			return true
		s = s.get_base_script()
	return false


static func _script_matches_class_name(script: Script, class_name_str: String) -> bool:
	if script == null:
		return false
	var sp = script.resource_path
	for cls in ProjectSettings.get_global_class_list():
		if str(cls.get("class", "")) == class_name_str:
			return sp == str(cls.get("path", ""))
	return false


static func _normalize_res_path(p: String) -> String:
	if p == "":
		return ""
	# Collapse duplicate slashes (res://a//b → res://a/b). Be careful
	# to preserve the `res://` scheme double-slash.
	if p.begins_with("res://"):
		var rest = p.substr(6)
		while rest.find("//") >= 0:
			rest = rest.replace("//", "/")
		p = "res://" + rest
	# Strip trailing slash unless path is exactly res://
	if p.length() > 6 and p.ends_with("/"):
		p = p.substr(0, p.length() - 1)
	return p


# ─── find_resources (P5-05) ──────────────────────────────────────────

static func find_resources(args: Dictionary) -> Dictionary:
	var class_filter = str(args.get("class", ""))
	var script_path = _normalize_res_path(str(args.get("script_path", "")))
	var path_prefix = _normalize_res_path(str(args.get("path_prefix", "res://")))
	if path_prefix == "":
		path_prefix = "res://"

	# Path traversal defense — mirrors save_scene_as / attach_script / open_resource.
	# Reject `..` segments in user-supplied path_prefix.
	if path_prefix.begins_with("res://"):
		for seg in path_prefix.substr(6).split("/"):
			if seg == "..":
				return _error("INVALID_VALUE",
					"path_prefix cannot contain .. segments",
					{"path_prefix": path_prefix})
	elif path_prefix != "res://":
		return _error("INVALID_VALUE",
			"path_prefix must start with res://",
			{"path_prefix": path_prefix})

	var any_filter = class_filter != "" or script_path != ""
	if not any_filter:
		return _error("INVALID_VALUE",
			"at least one filter required (class or script_path)", {})

	var deadline_ms = int(args.get("_deadline_ms", 0))
	var paths: Array = []
	if not _walk_dir(path_prefix, [".tres"], paths, deadline_ms):
		return _error("TIMEOUT",
			"find_resources exceeded deadline walking %s" % path_prefix,
			{"path_prefix": path_prefix})
	paths.sort()

	# Resolve user-class target → script path once (if provided).
	var user_class_script_path = ""
	if class_filter != "" and not ClassDB.class_exists(class_filter):
		for cls in ProjectSettings.get_global_class_list():
			if str(cls.get("class", "")) == class_filter:
				user_class_script_path = str(cls.get("path", ""))
				break

	var matches: Array = []
	var scanned = 0
	for p in paths:
		scanned += 1
		if deadline_ms > 0 and scanned % 50 == 0 and Time.get_ticks_msec() > deadline_ms:
			return _error("TIMEOUT",
				"find_resources exceeded deadline mid-class-check",
				{"scanned": scanned})
		var r = ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_REUSE)
		if r == null:
			continue
		var include = true
		if class_filter != "":
			include = false
			# Engine target (e.g. Resource, Texture2D)
			if ClassDB.class_exists(class_filter) and r.get_class() == class_filter:
				include = true
			# Godot's is_class walks up the class hierarchy; cheaper
			# than string-level matching when the class is an engine one.
			elif ClassDB.class_exists(class_filter) and r.is_class(class_filter):
				include = true
			# User class target: compare script paths
			elif user_class_script_path != "":
				var s = r.get_script()
				if s != null and s.resource_path == user_class_script_path:
					include = true
		if include and script_path != "":
			var s = r.get_script()
			if s == null or s.resource_path != script_path:
				include = false
		if include:
			matches.append(p)

	var result = {"matches": matches, "count": matches.size(), "scanned": scanned}
	if scanned > 100:
		result["warning"] = "scanned %d .tres files; consider path_prefix to scope" % scanned
	return {"ok": true, "result": result}


# ─── list_signals (P5-07) ────────────────────────────────────────────

static func list_signals(args: Dictionary) -> Dictionary:
	var node_path = str(args.get("node_path", ""))
	if node_path == "":
		return _error("INVALID_VALUE", "node_path (String) required", {})

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _error("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(node_path, scene_root)
	if node == null:
		return _error("NODE_NOT_FOUND", "node not found: %s" % node_path,
			{"node_path": node_path})

	var signals: Array = []
	var sig_list = node.get_signal_list()
	# Sort signals by name for deterministic output.
	sig_list.sort_custom(func(a, b): return str(a.get("name", "")) < str(b.get("name", "")))
	for sig in sig_list:
		var sname = str(sig.get("name", ""))
		if sname == "":
			continue
		var out_args: Array = []
		for arg in sig.get("args", []):
			out_args.append({
				"name": str(arg.get("name", "")),
				"type": Variants._type_name(int(arg.get("type", 0))),
			})
		var connections: Array = []
		var external_count = 0
		for conn in node.get_signal_connection_list(sname):
			var callable = conn.get("callable")
			if callable == null:
				external_count += 1
				continue
			var target = callable.get_object()
			if target == null or not (target is Node):
				external_count += 1
				continue
			# Scene-local output only: target must be in the scene tree
			# under scene_root. Cross-scene / autoload connections
			# counted as `external_connection_count` but not emitted —
			# they aren't serialized into the .tscn and can't be
			# represented as node_path strings in the edited scene.
			if not scene_root.is_ancestor_of(target) and target != scene_root:
				external_count += 1
				continue
			var flags = int(conn.get("flags", 0))
			connections.append({
				"target_path": _node_path(target, scene_root),
				"method": str(callable.get_method()),
				"persist": bool(flags & Object.CONNECT_PERSIST),
			})
		signals.append({
			"name": sname,
			"args": out_args,
			"connections": connections,
			"external_connection_count": external_count,
		})
	return {"ok": true, "result": {
		"path": _node_path(node, scene_root),
		"signals": signals,
	}}
