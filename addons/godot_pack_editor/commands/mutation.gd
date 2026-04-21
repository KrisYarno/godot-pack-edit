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
const Variants = preload("res://addons/godot_pack_editor/variants.gd")
const Suggester = preload("res://addons/godot_pack_editor/suggester.gd")
const InspectionCommands = preload("res://addons/godot_pack_editor/commands/inspection.gd")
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


# ─── instance_scene (P5.2-01) ──────────────────────────────────────────
#
# Loads a PackedScene from a res:// path, instantiates it, and adds
# the instance as a child of parent_path. Fills the gap create_node
# leaves: create_node only handles engine/user *classes*; content
# workflows (dropping an imported .fbx/.blend/.gltf/.tscn under a
# parent) need scene instancing. Discovered via smoke-test on the
# horde-shooter project — scaffolding a weapon visual with a new
# imported model was previously impossible through the command API.
#
# Args:
#   parent_path (String, required)       — target scene path
#   packed_scene_path (String, required) — res:// path to PackedScene
#   name (String, optional)              — override instance root name
#   editable_children (bool, optional)   — mark sub-scene editable in
#                                          the outer scene (default false)
#
# Returns (on ok): {created_path, owner_path, name, class,
#                   scene_file_path, descendant_count}
#
# Errors:
#   INVALID_VALUE        — missing args / non-res path / `..` segments
#                          / loaded resource is not a PackedScene
#   SCENE_NOT_OPEN       — no edited scene
#   NODE_NOT_FOUND       — parent_path doesn't resolve
#   RESOURCE_NOT_FOUND   — packed_scene_path does not exist
#   RESOURCE_LOAD_FAILED — load() returned null
#   INSTANTIATE_FAILED   — instantiate() returned null / non-Node
#   INVALID_NODE_NAME    — override name has reserved chars
static func instance_scene(args: Dictionary) -> Dictionary:
	var parent_path = str(args.get("parent_path", ""))
	var packed_path = str(args.get("packed_scene_path", ""))
	var override_name = str(args.get("name", ""))
	var editable_children = bool(args.get("editable_children", false))

	if parent_path == "":
		return _err("INVALID_VALUE", "parent_path (String) required")
	if packed_path == "":
		return _err("INVALID_VALUE", "packed_scene_path (String) required")

	# Path hygiene — mirrors find_resources / open_resource defense.
	if not packed_path.begins_with("res://"):
		return _err("INVALID_VALUE", "packed_scene_path must start with res://",
			{"packed_scene_path": packed_path})
	for seg in packed_path.substr(6).split("/"):
		if seg == "..":
			return _err("INVALID_VALUE",
				"packed_scene_path cannot contain .. segments",
				{"packed_scene_path": packed_path})

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var parent = _resolve_node(parent_path, scene_root)
	if parent == null:
		return _err("NODE_NOT_FOUND", "parent not found: %s" % parent_path,
			{"parent_path": parent_path})

	if override_name != "" and _has_reserved_chars(override_name):
		return _err("INVALID_NODE_NAME",
			"name contains reserved char (one of %s)" % ", ".join(RESERVED_NAME_CHARS),
			{"name": override_name})

	if not ResourceLoader.exists(packed_path):
		return _err("RESOURCE_NOT_FOUND", "packed scene not found: %s" % packed_path,
			{"packed_scene_path": packed_path})

	var loaded = load(packed_path)
	if loaded == null:
		return _err("RESOURCE_LOAD_FAILED",
			"load() returned null for: %s" % packed_path,
			{"packed_scene_path": packed_path})

	if not (loaded is PackedScene):
		return _err("INVALID_VALUE",
			"resource at %s is not a PackedScene (got %s)" % [
				packed_path, loaded.get_class()],
			{"packed_scene_path": packed_path,
				"got_class": loaded.get_class()})

	var instance = (loaded as PackedScene).instantiate()
	if instance == null:
		return _err("INSTANTIATE_FAILED",
			"PackedScene.instantiate() returned null for: %s" % packed_path,
			{"packed_scene_path": packed_path})
	if not (instance is Node):
		if instance is Object and not (instance is RefCounted):
			instance.free()
		return _err("INVALID_VALUE",
			"instantiated resource is not a Node (got %s)" % instance.get_class(),
			{"packed_scene_path": packed_path,
				"instantiated_class": instance.get_class()})

	var new_node = instance as Node
	if override_name != "":
		new_node.name = override_name

	parent.add_child(new_node)
	# Owner is scene_root for the instance root only. Descendants stay
	# owned by the sub-scene (scene_file_path != "") — setting owner on
	# them would corrupt the sub-scene boundary (same pattern as
	# copy_node's _recursive_set_owner stop-at-boundary rule).
	new_node.owner = scene_root

	if editable_children:
		parent.set_editable_instance(new_node, true)

	return {
		"ok": true,
		"result": {
			"created_path": _node_path(new_node, scene_root),
			"owner_path": _node_path(new_node.owner, scene_root),
			"name": str(new_node.name),
			"class": new_node.get_class(),
			"scene_file_path": new_node.scene_file_path,
			"descendant_count": _count_descendants(new_node),
		},
		"dirty": true,
	}


# ─── P2-11: delete_node ────────────────────────────────────────────────

# Removes a node from the scene tree. Rejects root deletion (the scene
# root is not deletable via this command; to replace it, close_scene
# and re-create).
static func delete_node(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path,
			{"path": path})
	if node == scene_root:
		return _err("INVALID_OPERATION",
			"cannot delete the scene root via delete_node",
			{"path": path, "root_path": _node_path(scene_root, scene_root)})
	var parent = node.get_parent()
	parent.remove_child(node)
	node.queue_free()
	return {
		"ok": true,
		"result": {"deleted_path": path, "parent_path": _node_path(parent, scene_root)},
		"dirty": true,
	}


# ─── P2-13: rename_node ────────────────────────────────────────────────

# Changes node.name. Rejects reserved chars up front (same set as
# create_node). Returns {old_path, new_path, name}.
static func rename_node(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var new_name = str(args.get("name", ""))
	if path == "" or new_name == "":
		return _err("INVALID_VALUE", "path + name (Strings) required")
	if _has_reserved_chars(new_name):
		return _err("INVALID_NODE_NAME",
			"name contains reserved char (one of %s)" % ", ".join(RESERVED_NAME_CHARS),
			{"name": new_name})
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	var old_path = _node_path(node, scene_root)
	node.name = new_name
	return {
		"ok": true,
		"result": {
			"old_path": old_path,
			"new_path": _node_path(node, scene_root),
			"name": str(node.name),
		},
		"dirty": true,
	}


# ─── P2-15: set_owner (recovery command) ───────────────────────────────

# Reassigns owner. Used to recover from mutators (external to this
# plugin) that didn't call add_child + set_owner in the correct order.
# Target path's node gets its owner reset to scene_root.
static func set_owner(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	node.owner = scene_root
	return {
		"ok": true,
		"result": {
			"path": path,
			"owner_path": _node_path(scene_root, scene_root),
		},
		"dirty": true,
	}


# ─── P2-17: add_to_group / remove_from_group ───────────────────────────

static func add_to_group(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var group_name = str(args.get("group", ""))
	if path == "" or group_name == "":
		return _err("INVALID_VALUE", "path + group (Strings) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	# `persistent=true` so it serializes to .tscn; design §5.2 targets
	# editor-time groups, which ARE persistent. Runtime-only groups
	# (persistent=false) are out of scope for Phase 2.
	node.add_to_group(group_name, true)
	return {
		"ok": true,
		"result": {"path": path, "groups": node.get_groups()},
		"dirty": true,
	}


# ─── P2-12: reparent ───────────────────────────────────────────────────

# Moves `path` under `new_parent_path`. Delegates to Node.reparent()
# which handles child reordering. Owner handling: after reparent, if
# node's owner is no longer the scene root (happens on cross-scene
# reparent, e.g., a sub-instance moving into a different branch),
# reassign to scene_root so the node still serializes. Returns
# {new_path, owner_reassigned, new_parent_path}.
static func reparent_node(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var new_parent_path = str(args.get("new_parent_path", ""))
	if path == "" or new_parent_path == "":
		return _err("INVALID_VALUE", "path + new_parent_path (Strings) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	if node == scene_root:
		return _err("INVALID_OPERATION",
			"cannot reparent the scene root",
			{"path": path})
	var new_parent = _resolve_node(new_parent_path, scene_root)
	if new_parent == null:
		return _err("INVALID_PARENT",
			"new_parent not found: %s" % new_parent_path,
			{"new_parent_path": new_parent_path})
	# Reject cycles: can't reparent a node under itself or a descendant
	var walker = new_parent
	while walker != null:
		if walker == node:
			return _err("INVALID_PARENT",
				"cannot reparent under self or descendant",
				{"path": path, "new_parent_path": new_parent_path})
		walker = walker.get_parent()
	var auto_reassign_owner = bool(args.get("auto_reassign_owner", true))
	node.reparent(new_parent)
	# Owner check: Godot's reparent preserves owner. If the old owner is
	# no longer an ancestor of the reparented node, the node won't
	# serialize into this scene. Default: reset to scene_root. With
	# auto_reassign_owner=false, caller gets OWNER_UNREACHABLE so they
	# can decide what to do (e.g., restore the node to the old parent).
	var owner_reassigned = false
	if node.owner != scene_root:
		var anc = node.get_parent()
		var reachable = false
		while anc != null:
			if anc == node.owner:
				reachable = true
				break
			anc = anc.get_parent()
		if not reachable:
			if auto_reassign_owner:
				node.owner = scene_root
				owner_reassigned = true
			else:
				return _err("OWNER_UNREACHABLE",
					"reparent broke owner chain; node.owner is no longer an ancestor",
					{
						"path": _node_path(node, scene_root),
						"old_owner_path": _node_path(node.owner, scene_root) if node.owner != null else "",
						"hint": "pass auto_reassign_owner=true to auto-recover",
					})
	return {
		"ok": true,
		"result": {
			"new_path": _node_path(node, scene_root),
			"new_parent_path": _node_path(new_parent, scene_root),
			"owner_reassigned": owner_reassigned,
		},
		"dirty": true,
	}


# ─── P2-16: attach_script / detach_script ──────────────────────────────

# Loads a GDScript from res:// and sets it on the node. Returns
# {path, script_path, owner_preserved}. Owner is re-set to scene_root
# afterwards even if it was already correct (defensive; some set_script
# paths in Godot can reset owner to null).
static func attach_script(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var script_path = str(args.get("script_path", ""))
	if path == "" or script_path == "":
		return _err("INVALID_VALUE", "path + script_path (Strings) required")
	if not script_path.begins_with("res://"):
		return _err("INVALID_VALUE", "script_path must start with res://",
			{"script_path": script_path})
	# Reject .. segments (Q/A M1 path-traversal defense).
	for seg in script_path.substr(6).split("/"):
		if seg == "..":
			return _err("INVALID_VALUE",
				"script_path cannot contain .. segments",
				{"script_path": script_path})
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	if not ResourceLoader.exists(script_path):
		return _err("SCRIPT_LOAD_FAILED",
			"script file not found: %s" % script_path,
			{"script_path": script_path})
	var script = load(script_path)
	if script == null:
		return _err("SCRIPT_LOAD_FAILED",
			"load() returned null for: %s" % script_path,
			{"script_path": script_path})
	if not (script is Script):
		return _err("SCRIPT_LOAD_FAILED",
			"loaded resource is not a Script: %s" % script_path,
			{"script_path": script_path, "class": script.get_class()})
	# SCRIPT_COMPILE_ERROR: script loaded but has parse/compile issues.
	# Godot's Script.get_instance_base_type() returns "" when the script
	# couldn't compile (empty class hierarchy). Distinct from load failure —
	# the file exists, is a Script, but the engine can't use it.
	if (script as Script).get_instance_base_type() == "":
		return _err("SCRIPT_COMPILE_ERROR",
			"script compiled with errors: %s" % script_path,
			{"script_path": script_path})
	# Preserve owner across set_script. In 4.6 this is a no-op (set_script
	# doesn't touch owner), but the assertion is cheap and catches
	# regressions if the engine changes behavior.
	var owner_before = node.owner
	node.set_script(script)
	var owner_preserved = node.owner == owner_before
	if not owner_preserved:
		node.owner = scene_root
	return {
		"ok": true,
		"result": {
			"path": path,
			"script_path": script_path,
			"owner_preserved": owner_preserved,
		},
		"dirty": true,
	}


# ─── P2-14: set_property ───────────────────────────────────────────────

# Resolves target node, validates the property exists, deserializes
# the Variant payload via variants.gd, optionally coerces enum strings
# to their int value, then writes via node.set(). Returns
# {path, property_name, type, value}.
#
# Enum handling (design §6.8): a property with PROPERTY_HINT_ENUM
# accepts both int (0, 1, 2...) and string ("INHERIT", "PAUSABLE", ...).
# String lookup uses the `hint_string` which is a CSV like
# "INHERIT,PAUSABLE,WHEN_PAUSED:2,ALWAYS:3,DISABLED:4". Format per
# variant is "NAME" (implicit index) or "NAME:VALUE" (explicit).
static func set_property(args: Dictionary) -> Dictionary:
	var path = str(args.get("node_path", ""))
	var prop_name = str(args.get("property_name", ""))
	var value_payload = args.get("value", null)

	if path == "":
		return _err("INVALID_VALUE", "node_path (String) required")
	if prop_name == "":
		return _err("INVALID_VALUE", "property_name (String) required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})

	var prop_info = null
	for p in node.get_property_list():
		if p.get("name", "") == prop_name:
			prop_info = p
			break
	if prop_info == null:
		return _err("PROPERTY_NOT_FOUND", "property not found: %s" % prop_name,
			{
				"node_path": path,
				"property_name": prop_name,
				"suggestions": Suggester.suggest_property(node, prop_name),
			})

	var de = Variants.deserialize(value_payload)
	if not de.ok:
		# Propagate UNSUPPORTED_TYPE so callers can distinguish
		# "bad payload shape" (INVALID_VALUE) from "we don't handle
		# this type yet" (UNSUPPORTED_TYPE).
		var err_type = "INVALID_VALUE"
		if de.get("error", "") == "UNSUPPORTED_TYPE":
			err_type = "UNSUPPORTED_TYPE"
		return _err(err_type, "deserialize failed: %s" % de.error,
			{"property_name": prop_name, "value": value_payload,
				"inner_detail": de.get("detail", {})})
	var new_value = de.value

	# Enum coercion (§6.8)
	var hint = prop_info.get("hint", 0)
	if hint == PROPERTY_HINT_ENUM and typeof(new_value) == TYPE_STRING:
		var coerced = _resolve_enum_string(new_value, prop_info.get("hint_string", ""))
		if coerced == null:
			return _err("INVALID_VALUE",
				"enum value '%s' not in allowed set" % new_value,
				{
					"property_name": prop_name,
					"hint_string": prop_info.get("hint_string", ""),
					"value": new_value,
				})
		new_value = coerced

	node.set(prop_name, new_value)

	# Re-read and re-serialize to confirm the write stuck (Godot may
	# reject out-of-range values silently or coerce them).
	var stored = node.get(prop_name)
	var se = Variants.serialize(stored)

	return {
		"ok": true,
		"result": {
			"path": path,
			"property_name": prop_name,
			"type": se.type,
			"value": se.value,
		},
		"dirty": true,
	}


# Parse an enum hint_string and resolve `value_str` to its integer
# value. Returns int on success, null if not found.
#
# Godot emits hint_string as display names (e.g. "Inherit,Pausable,
# When Paused,Always,Disabled" for Node.process_mode) — NOT enum
# constant identifiers. But callers often use the GDScript constant
# form ("INHERIT", "WHEN_PAUSED"). We accept both by normalizing
# both sides: upper-cased, underscores and spaces stripped.
#   "Inherit"      → "INHERIT"
#   "INHERIT"      → "INHERIT"
#   "When Paused"  → "WHENPAUSED"
#   "WHEN_PAUSED"  → "WHENPAUSED"  (match!)
# Format per CSV entry: "NAME" (implicit index) or "NAME:VALUE".
static func _resolve_enum_string(value_str: String, hint_string: String):
	if hint_string == "":
		return null
	var normalized_input = value_str.to_upper().replace("_", "").replace(" ", "")
	var variants = hint_string.split(",")
	var implicit_idx = 0
	for v in variants:
		var parts = v.split(":")
		var name = parts[0].strip_edges()
		var normalized_variant = name.to_upper().replace("_", "").replace(" ", "")
		var assigned_val: int
		if parts.size() > 1:
			assigned_val = int(parts[1])
		else:
			assigned_val = implicit_idx
		if normalized_variant == normalized_input:
			return assigned_val
		implicit_idx += 1
	return null


static func detach_script(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	if path == "":
		return _err("INVALID_VALUE", "path (String) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	var had_script = node.get_script() != null
	node.set_script(null)
	return {
		"ok": true,
		"result": {"path": path, "had_script": had_script},
		"dirty": had_script,  # no-op if nothing was attached
	}


# ─── P2-18: invoke_method (SceneReplicationConfig allowlist) ──────────

# Allowlist of {ClassName: [method, ...]} pairs. Narrow on purpose —
# invoke_method is the biggest scope-creep risk (arbitrary method
# invocation on live nodes), so we gate strictly. Phase 2 targets only
# SceneReplicationConfig's 4 v2.2-corrected mutators:
#   - add_property(path: NodePath)
#   - remove_property(path: NodePath)
#   - property_set_spawn(path: NodePath, enabled: bool)
#   - property_set_replication_mode(path: NodePath, mode: int)
# (v1 had property_set_sync + property_set_watch but those were
# deprecated in 4.4 — replaced by property_set_replication_mode.)
#
# NOTE: in Phase 2, `node_path` must resolve to a Node whose method
# set includes one of these. Since SceneReplicationConfig is a
# sub-resource (not a Node), direct invocation via node_path only
# works for the MultiplayerSynchronizer pass-through methods — Phase
# 3's set_resource_property path covers the full resource-mutation
# use case.
const INVOKE_METHOD_ALLOWLIST := {
	"SceneReplicationConfig": [
		"add_property",
		"remove_property",
		"property_set_spawn",
		"property_set_replication_mode",
	],
}

# Deprecated methods (v2.2 correction) — explicitly called out so the
# user gets a clearer error than "not in allowlist". They replaced by
# property_set_replication_mode in 4.4+.
const INVOKE_METHOD_DEPRECATED := {
	"property_set_sync": "property_set_replication_mode",
	"property_set_watch": "property_set_replication_mode",
}


static func invoke_method(args: Dictionary) -> Dictionary:
	var node_path = str(args.get("node_path", ""))
	var method = str(args.get("method", ""))
	var method_args = args.get("args", [])
	if node_path == "" or method == "":
		return _err("INVALID_VALUE", "node_path + method (Strings) required")
	if typeof(method_args) != TYPE_ARRAY:
		return _err("INVALID_VALUE", "args must be an Array")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var node = _resolve_node(node_path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % node_path,
			{"node_path": node_path})

	# P5-20: sub_resource_property extension. When provided, target the
	# Resource at node.<sub_prop> instead of the node itself. Allowlist +
	# deprecated-method checks then run against the sub-resource's class.
	var target = node
	var target_class = node.get_class()
	var sub_prop = str(args.get("sub_resource_property", ""))
	if sub_prop != "":
		if not InspectionCommands._node_has_property(node, sub_prop):
			return _err("PROPERTY_NOT_FOUND",
				"sub_resource_property not found: %s" % sub_prop,
				{"node_path": node_path, "property": sub_prop})
		var sub = node.get(sub_prop)
		if sub == null or not (sub is Resource):
			return _err("INVALID_VALUE",
				"%s is not a Resource sub-property" % sub_prop,
				{"node_path": node_path, "property": sub_prop,
					"got_type": typeof(sub)})
		target = sub
		target_class = sub.get_class()

	# Deprecated method short-circuit
	if INVOKE_METHOD_DEPRECATED.has(method):
		_log_unsupported(target_class, method, "deprecated in 4.4+")
		return _err("OPERATION_BLOCKED",
			"method '%s' is deprecated; use '%s' instead" % [
				method, INVOKE_METHOD_DEPRECATED[method]],
			{
				"class": target_class,
				"method": method,
				"replacement": INVOKE_METHOD_DEPRECATED[method],
				"reason": "deprecated",
			})

	# Allowlist gate
	var allowed = INVOKE_METHOD_ALLOWLIST.get(target_class, [])
	if not (method in allowed):
		_log_unsupported(target_class, method, "not in allowlist")
		return _err("OPERATION_BLOCKED",
			"%s.%s not in invoke_method allowlist" % [target_class, method],
			{
				"class": target_class,
				"method": method,
				"allowlist": allowed,
				"reason": "not_in_allowlist",
			})

	# Deserialize args (propagate UNSUPPORTED_TYPE vs INVALID_VALUE)
	var call_args = []
	for raw_arg in method_args:
		var de = Variants.deserialize(raw_arg)
		if not de.ok:
			var err_type = "INVALID_VALUE"
			if de.get("error", "") == "UNSUPPORTED_TYPE":
				err_type = "UNSUPPORTED_TYPE"
			return _err(err_type,
				"arg deserialize failed: %s" % de.error,
				{"method": method, "arg": raw_arg,
					"inner_detail": de.get("detail", {})})
		call_args.append(de.value)

	# Invoke on sub-resource target when sub_resource_property was provided;
	# otherwise on the node itself.
	var ret = target.callv(method, call_args)
	var se = Variants.serialize(ret)
	var result_dict = {
		"class": target_class,
		"method": method,
		"return_type": se.type,
		"return_value": se.value,
	}
	# Persistence hint: if we mutated a saved sub-resource (has a
	# resource_path), save_scene alone won't persist the change — the
	# .tres reference in the scene doesn't inline the mutated state.
	# Surface this so callers know to also run save_resource.
	if sub_prop != "" and target is Resource:
		var rp = (target as Resource).resource_path
		if rp != "" and rp.begins_with("res://"):
			result_dict["requires_save_resource"] = rp
	return {
		"ok": true,
		"result": result_dict,
		"dirty": true,
	}


# Append a blocked invocation to user://godot-pack-unsupported.jsonl.
# P5-18: pre-check size and rotate main → .1 when >MAX_LOG_SIZE.
# Best-effort — swallow failures so invoke_method still returns its
# structured error even if the log write fails.
const MAX_LOG_SIZE := 1_000_000  # 1MB
static func _log_unsupported(class_name_str: String, method: String, reason: String) -> void:
	var log_path = "user://godot-pack-unsupported.jsonl"
	# Rotate if current log exceeds cap. Uses DirAccess.open("user://")
	# + relative rename (per design §8 / codex advice — rename_absolute
	# is unreliable on Windows for user:// paths in 4.6).
	if FileAccess.file_exists(log_path):
		var sz_fa = FileAccess.open(log_path, FileAccess.READ)
		var size = 0
		if sz_fa != null:
			size = sz_fa.get_length()
			sz_fa.close()
		if size > MAX_LOG_SIZE:
			var d = DirAccess.open("user://")
			if d != null:
				if d.file_exists("godot-pack-unsupported.jsonl.1"):
					d.remove("godot-pack-unsupported.jsonl.1")
				d.rename("godot-pack-unsupported.jsonl",
						"godot-pack-unsupported.jsonl.1")
			# Main is now gone; next FileAccess.open with WRITE recreates.
	var f: FileAccess
	if FileAccess.file_exists(log_path):
		f = FileAccess.open(log_path, FileAccess.READ_WRITE)
		if f != null:
			f.seek_end()
	else:
		f = FileAccess.open(log_path, FileAccess.WRITE)
	if f == null:
		return
	var entry = {
		"ts": Time.get_datetime_string_from_system(),
		"class": class_name_str,
		"method": method,
		"reason": reason,
	}
	f.store_line(JSON.stringify(entry))
	f.close()


# ─── P5-08: connect_signal + disconnect_signal ───────────────────────

# Scene-local only: source + target must resolve under edited_scene_root.
# Hardcodes Object.CONNECT_PERSIST so connections serialize to .tscn.
# METHOD_NOT_FOUND with suggestions from target.get_method_list().
static func connect_signal(args: Dictionary) -> Dictionary:
	var source_path = str(args.get("source_path", ""))
	var signal_name = str(args.get("signal_name", ""))
	var target_path = str(args.get("target_path", ""))
	var method_name = str(args.get("method_name", ""))
	if source_path == "" or signal_name == "" or target_path == "" or method_name == "":
		return _err("INVALID_VALUE",
			"source_path + signal_name + target_path + method_name required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var source = _resolve_node(source_path, scene_root)
	if source == null:
		return _err("NODE_NOT_FOUND", "source_path not found: %s" % source_path,
			{"source_path": source_path})

	var target = _resolve_node(target_path, scene_root)
	if target == null:
		return _err("NODE_NOT_FOUND", "target_path not found: %s" % target_path,
			{"target_path": target_path})

	# Defense: target must actually be under scene_root (or be scene_root).
	# Prevents pathological crafted paths that string-match but aren't
	# really in the edited scene.
	if target != scene_root and not scene_root.is_ancestor_of(target):
		return _err("NODE_NOT_FOUND",
			"target_path resolved but not under edited scene root",
			{"target_path": target_path})

	if not source.has_signal(signal_name):
		return _err("SIGNAL_NOT_FOUND", "signal not found: %s" % signal_name,
			{"source_path": source_path, "signal": signal_name})

	if not target.has_method(method_name):
		var method_names: Array = []
		for m in target.get_method_list():
			var mn = str(m.get("name", ""))
			if mn != "" and not mn.begins_with("_"):
				method_names.append(mn)
		return _err("METHOD_NOT_FOUND", "method not found on target: %s" % method_name,
			{"target_path": target_path, "method": method_name,
				"suggestions": Suggester.suggest(method_name, method_names)})

	var callable = Callable(target, method_name)
	if source.is_connected(signal_name, callable):
		return {
			"ok": true,
			"result": {"connected": true, "was_already_connected": true},
			"dirty": false,
		}
	# CONNECT_PERSIST ensures the connection serializes into .tscn.
	var err = source.connect(signal_name, callable, Object.CONNECT_PERSIST)
	if err != OK:
		return _err("INTERNAL", "connect returned err=%d" % err,
			{"source_path": source_path, "signal": signal_name,
				"target_path": target_path, "method": method_name})
	return {
		"ok": true,
		"result": {"connected": true, "was_already_connected": false},
		"dirty": true,
	}


static func disconnect_signal(args: Dictionary) -> Dictionary:
	var source_path = str(args.get("source_path", ""))
	var signal_name = str(args.get("signal_name", ""))
	var target_path = str(args.get("target_path", ""))
	var method_name = str(args.get("method_name", ""))
	if source_path == "" or signal_name == "" or target_path == "" or method_name == "":
		return _err("INVALID_VALUE",
			"source_path + signal_name + target_path + method_name required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var source = _resolve_node(source_path, scene_root)
	if source == null:
		return _err("NODE_NOT_FOUND", "source_path not found: %s" % source_path,
			{"source_path": source_path})

	var target = _resolve_node(target_path, scene_root)
	if target == null:
		return _err("NODE_NOT_FOUND", "target_path not found: %s" % target_path,
			{"target_path": target_path})

	if not source.has_signal(signal_name):
		return _err("SIGNAL_NOT_FOUND", "signal not found: %s" % signal_name,
			{"source_path": source_path, "signal": signal_name})

	var callable = Callable(target, method_name)
	if not source.is_connected(signal_name, callable):
		return {
			"ok": true,
			"result": {"disconnected": true, "was_connected": false},
			"dirty": false,
		}
	source.disconnect(signal_name, callable)
	return {
		"ok": true,
		"result": {"disconnected": true, "was_connected": true},
		"dirty": true,
	}


# ─── P5-14: copy_node — subtree clone ─────────────────────────────────

static func copy_node(args: Dictionary) -> Dictionary:
	var source_path = str(args.get("source_path", ""))
	var parent_path = str(args.get("parent_path", ""))
	var new_name = str(args.get("new_name", ""))
	if source_path == "" or parent_path == "":
		return _err("INVALID_VALUE", "source_path + parent_path (Strings) required")

	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")

	var source = _resolve_node(source_path, scene_root)
	if source == null:
		return _err("NODE_NOT_FOUND", "source_path not found: %s" % source_path,
			{"source_path": source_path})

	var new_parent = _resolve_node(parent_path, scene_root)
	if new_parent == null:
		return _err("INVALID_PARENT", "parent_path not found: %s" % parent_path,
			{"parent_path": parent_path})

	if source == scene_root:
		return _err("INVALID_OPERATION", "cannot duplicate scene root")

	# Cycle check: source must not be an ancestor of parent (including
	# source itself).
	var walker: Node = new_parent
	while walker != null:
		if walker == source:
			return _err("INVALID_PARENT",
				"cannot duplicate into own descendant (cycle rejected)",
				{"source_path": source_path, "parent_path": parent_path})
		walker = walker.get_parent()

	if new_name != "" and _has_reserved_chars(new_name):
		return _err("INVALID_NODE_NAME",
			"new_name contains reserved char(s): %s" % new_name,
			{"new_name": new_name})

	var flags := 0
	if bool(args.get("duplicate_signals", true)):
		flags |= Node.DUPLICATE_SIGNALS
	if bool(args.get("duplicate_groups", true)):
		flags |= Node.DUPLICATE_GROUPS
	if bool(args.get("duplicate_scripts", true)):
		flags |= Node.DUPLICATE_SCRIPTS
	# Preserve sub-scene instance linkage when source is an instanced
	# PackedScene (scene_file_path != ""). Without DUPLICATE_USE_INSTANTIATION
	# the clone would be a flat copy that loses its link to the source
	# scene, so .tscn changes to the source wouldn't propagate to copies.
	# Default true; caller can opt out via `preserve_instance: false`.
	if source.scene_file_path != "" and bool(args.get("preserve_instance", true)):
		flags |= Node.DUPLICATE_USE_INSTANTIATION

	var clone = source.duplicate(flags)
	if clone == null:
		return _err("INTERNAL", "Node.duplicate returned null",
			{"source_path": source_path})
	if new_name != "":
		clone.name = new_name
	new_parent.add_child(clone)
	# MANDATORY: owner must be scene_root on the clone root + all
	# non-sub-scene descendants so the scene serializes the subtree
	# (P2-10 invariant). For descendants that ARE instanced sub-scene
	# roots, they keep the OUTER scene_root as owner but we do NOT
	# descend into their internal children (those have implicit
	# sub-scene-internal ownership that mustn't be overwritten).
	_recursive_set_owner(clone, scene_root)

	return {
		"ok": true,
		"result": {
			"created_path": _node_path(clone, scene_root),
			"owner_path": _node_path(scene_root, scene_root),
			"source_path": source_path,
			"descendant_count": _count_descendants(clone),
		},
		"dirty": true,
	}


# Recursive owner-setting that stops at sub-scene instance boundaries.
# An instanced sub-scene's root gets scene_root as its owner (so it
# saves into the outer .tscn), but its internal children keep their
# sub-scene-internal ownership — overwriting them would corrupt the
# saved form (they'd serialize as first-class outer-scene nodes).
static func _recursive_set_owner(node: Node, owner: Node) -> void:
	if node != owner:
		node.owner = owner
	for child in node.get_children():
		if child.scene_file_path != "":
			# Sub-scene instance root: set owner, do NOT descend into
			# its internal children.
			if child != owner:
				child.owner = owner
			continue
		_recursive_set_owner(child, owner)


static func _count_descendants(node: Node) -> int:
	var total = 0
	for child in node.get_children():
		total += 1 + _count_descendants(child)
	return total


static func remove_from_group(args: Dictionary) -> Dictionary:
	var path = str(args.get("path", ""))
	var group_name = str(args.get("group", ""))
	if path == "" or group_name == "":
		return _err("INVALID_VALUE", "path + group (Strings) required")
	var scene_root = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return _err("SCENE_NOT_OPEN", "no scene open")
	var node = _resolve_node(path, scene_root)
	if node == null:
		return _err("NODE_NOT_FOUND", "node not found: %s" % path, {"path": path})
	if not node.is_in_group(group_name):
		# Idempotent: "already not in group" is OK, just report no-op.
		return {
			"ok": true,
			"result": {"path": path, "groups": node.get_groups(), "was_member": false},
			"dirty": false,
		}
	node.remove_from_group(group_name)
	return {
		"ok": true,
		"result": {"path": path, "groups": node.get_groups(), "was_member": true},
		"dirty": true,
	}
