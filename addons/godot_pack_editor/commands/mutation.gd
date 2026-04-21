@tool
extends RefCounted
# commands/mutation.gd — scene-tree mutators (Phase 2 P2-10 onward).
#
# All mutators follow this contract:
#   - Return {ok, result, dirty: bool} on success. Dispatcher in
#     plugin.gd flips `session_dirty` when `dirty` is true.
#   - Return {ok: false, error: {type, message, detail}} on failure;
#     `dirty` not required on error.
#   - Path convention: `/root/SceneName/Child/...` (design §5.2).
#
# Dependencies:
#   - Instantiate (P2-02): class_name → live Node
#   - Suggester (P2-04): CLASS_NOT_FOUND / PROPERTY_NOT_FOUND hints
#   - Shared with inspection.gd: _resolve_node / _node_path helpers

const Instantiate = preload("res://addons/godot_pack_editor/instantiate.gd")
const RESERVED_NAME_CHARS = [".", ":", "@", "/", "\"", "%"]


# Static clones of inspection.gd's path helpers. Kept here so plugin.gd
# can call one file for mutators (it already preloads InspectionCommands
# for reads). If a third consumer needs them, extract to paths.gd.
static func _node_path(node: Node, scene_root: Node) -> String:
	if node == scene_root:
		return "/root/" + str(scene_root.name)
	return "/root/" + str(scene_root.name) + "/" + str(scene_root.get_path_to(node))


static func _resolve_node(path_input: String, scene_root: Node) -> Node:
	var p = path_input.strip_edges()
	if p == "" or p == "." or p == "/root/" + str(scene_root.name):
		return scene_root
	var prefix = "/root/" + str(scene_root.name) + "/"
	if p.begins_with(prefix):
		p = p.substr(prefix.length())
	elif p.begins_with("/root/"):
		return null
	return scene_root.get_node_or_null(p)


static func _has_reserved_chars(name: String) -> bool:
	for c in RESERVED_NAME_CHARS:
		if c in name:
			return true
	return false


static func _err(type: String, message: String, detail: Dictionary = {}) -> Dictionary:
	return {
		"ok": false,
		"error": {"type": type, "message": message, "detail": detail},
	}


# ─── P2-10: create_node ────────────────────────────────────────────────

# Creates a new Node as child of parent_path with class_name, MANDATORY
# owner = scene_root (without owner, the node does not serialize to
# .tscn — see design §5.2). Returns {created_path, owner_path, name}.
#
# Error types emitted:
#   INVALID_VALUE      — missing required args or non-Node class_name
#   SCENE_NOT_OPEN     — no edited scene
#   NODE_NOT_FOUND     — parent_path doesn't resolve
#   CLASS_NOT_FOUND    — class_name unknown (with suggestions)
#   INSTANTIATE_FAILED — ClassDB/script said OK but returned null
#   SCRIPT_LOAD_FAILED — user class script missing/broken
#   INVALID_NODE_NAME  — name contains reserved chars
static func create_node(args: Dictionary) -> Dictionary:
	var parent_path = str(args.get("parent_path", ""))
	var class_name_str = str(args.get("class_name", ""))
	var node_name = str(args.get("name", ""))

	if parent_path == "":
		return _err("INVALID_VALUE", "parent_path (String) required")
	if class_name_str == "":
		return _err("INVALID_VALUE", "class_name (String) required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var parent = _resolve_node(parent_path, scene_root)
	if parent == null:
		return _err("NODE_NOT_FOUND", "parent not found: %s" % parent_path,
			{"parent_path": parent_path})

	# Validate name up front (before we waste an instantiate) if provided.
	if node_name != "" and _has_reserved_chars(node_name):
		return _err("INVALID_NODE_NAME",
			"name contains reserved char (one of %s)" % ", ".join(RESERVED_NAME_CHARS),
			{"name": node_name})

	var r = Instantiate.instantiate_class(class_name_str)
	if not r.ok:
		var detail = r.get("detail", {}).duplicate()
		detail["suggestions"] = r.get("suggestions", [])
		return _err(r.error, "instantiate failed: %s" % class_name_str, detail)

	var inst = r.value
	if not (inst is Node):
		# Non-Node instantiated (e.g. a Resource class). Free if freeable,
		# error out. Resource subclasses are RefCounted and auto-freed
		# when `inst` goes out of scope; other engine Objects need free().
		if inst is Object and not (inst is RefCounted):
			inst.free()
		return _err("INVALID_VALUE",
			"class_name '%s' is not a Node subclass" % class_name_str,
			{"class_name": class_name_str, "instantiated_class": inst.get_class() if inst != null else ""})

	var new_node = inst as Node
	if node_name != "":
		new_node.name = node_name
	# If no name specified, Godot auto-names it (ClassName, ClassName2, etc.)
	# via add_child's default collision handling.

	parent.add_child(new_node)
	# MANDATORY — without owner, node does NOT serialize to .tscn.
	# Every mutator that creates a Node must set this before returning.
	new_node.owner = scene_root

	return {
		"ok": true,
		"result": {
			"created_path": _node_path(new_node, scene_root),
			"owner_path": _node_path(new_node.owner, scene_root),
			"name": str(new_node.name),
			"class": new_node.get_class(),
		},
		"dirty": true,
	}
