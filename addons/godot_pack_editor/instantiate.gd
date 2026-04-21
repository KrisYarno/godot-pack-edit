@tool
extends RefCounted
# instantiate.gd — dual-path class instantiator (P2-02).
#
# Resolves a class_name string to a live instance. Two paths:
#   1. Engine class via ClassDB.instantiate (Node3D, CapsuleShape3D, etc.)
#   2. User class via ProjectSettings.get_global_class_list + load + new()
#      (WeaponData, EnemyData, etc.)
#
# Used by create_node (Phase 2) and create_resource (Phase 3).
#
# Gating decision (dev-plan §P2-02 + Godot issue #77402):
#   Gate on `ClassDB.class_exists`, NOT `ClassDB.can_instantiate`.
#   `can_instantiate` returns true for some user classes that
#   `instantiate()` then returns null for. We gate existence and then
#   defensively check the result for null.
#
# Return shape:
#   {ok: bool, value: Object, error: String, suggestions: Array}
# On CLASS_NOT_FOUND, `error` = "CLASS_NOT_FOUND" and `suggestions`
# is the Levenshtein top-5. Caller composes the user-facing error
# envelope (error.type/message/detail).

const Suggester = preload("res://addons/godot_pack_editor/suggester.gd")


# Try to instantiate `class_name_str`. Engine first, user second.
static func instantiate_class(class_name_str: String) -> Dictionary:
	if class_name_str == "":
		return {
			"ok": false, "value": null,
			"error": "INVALID_VALUE",
			"suggestions": [],
			"detail": {"reason": "class_name is empty"},
		}

	# ── Engine path ──────────────────────────────────────────────
	if ClassDB.class_exists(class_name_str):
		var inst = ClassDB.instantiate(class_name_str)
		if inst == null:
			return {
				"ok": false, "value": null,
				"error": "INSTANTIATE_FAILED",
				"suggestions": [],
				"detail": {
					"reason": "class_exists but instantiate() returned null",
					"class_name": class_name_str,
				},
			}
		return {"ok": true, "value": inst, "error": "", "suggestions": []}

	# ── User path ────────────────────────────────────────────────
	for cls in ProjectSettings.get_global_class_list():
		if cls.get("class", "") == class_name_str:
			var script_path = cls.get("path", "")
			if script_path == "":
				return {
					"ok": false, "value": null,
					"error": "SCRIPT_LOAD_FAILED",
					"suggestions": [],
					"detail": {
						"reason": "user class has no script path",
						"class_name": class_name_str,
					},
				}
			if not ResourceLoader.exists(script_path):
				return {
					"ok": false, "value": null,
					"error": "SCRIPT_LOAD_FAILED",
					"suggestions": [],
					"detail": {
						"reason": "script file missing",
						"path": script_path,
					},
				}
			var script = load(script_path)
			if script == null or not (script is Script):
				return {
					"ok": false, "value": null,
					"error": "SCRIPT_LOAD_FAILED",
					"suggestions": [],
					"detail": {
						"reason": "load() returned null or non-Script",
						"path": script_path,
					},
				}
			var inst = (script as Script).new()
			if inst == null:
				return {
					"ok": false, "value": null,
					"error": "INSTANTIATE_FAILED",
					"suggestions": [],
					"detail": {
						"reason": "user class .new() returned null",
						"class_name": class_name_str,
						"path": script_path,
					},
				}
			return {"ok": true, "value": inst, "error": "", "suggestions": []}

	# ── Not found — emit CLASS_NOT_FOUND with suggestions ──────────
	return {
		"ok": false, "value": null,
		"error": "CLASS_NOT_FOUND",
		"suggestions": Suggester.suggest_class(class_name_str),
		"detail": {"class_name": class_name_str},
	}
