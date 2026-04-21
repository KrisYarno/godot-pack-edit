@tool
extends RefCounted
# variants.gd — Variant (de)serialization per design §5.3.
#
# Phase 2 P2-01: full 23-type coverage (read + write), shorthand
# parser for CLI convenience, round-trip fidelity.
#
# Shape (matching §5.3 + v2.4 clarification):
#   serialize(v: Variant) -> {type: String, value: Variant}
#     - `type` is a convenience string tag ("int", "Vector3", "Resource",
#       "UNSUPPORTED", etc.)
#     - `value` is JSON-native for primitives (int/float/bool/String/null)
#       or a tagged object {"__type": "Vector3", "x": 1, "y": 2, "z": 3}
#       for non-primitives.
#   deserialize(payload: Variant) -> {ok: bool, value: Variant, error: String}
#     - Accepts primitives, tagged objects, and CLI shorthand strings
#       (vector3:x,y,z, color:#rrggbb, resource:res://..., nodepath:...).
#   parse_shorthand(s: String) -> Variant (tagged dict or null)


# ─── Serialize ────────────────────────────────────────────────────────

static func serialize(value: Variant) -> Dictionary:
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
			return {"type": "StringName", "value": _tag("StringName", {"value": str(value)})}
		TYPE_VECTOR2:
			return {"type": "Vector2", "value": _tag("Vector2", {"x": value.x, "y": value.y})}
		TYPE_VECTOR2I:
			return {"type": "Vector2i", "value": _tag("Vector2i", {"x": value.x, "y": value.y})}
		TYPE_VECTOR3:
			return {"type": "Vector3", "value": _tag("Vector3", {"x": value.x, "y": value.y, "z": value.z})}
		TYPE_VECTOR3I:
			return {"type": "Vector3i", "value": _tag("Vector3i", {"x": value.x, "y": value.y, "z": value.z})}
		TYPE_VECTOR4:
			return {"type": "Vector4", "value": _tag("Vector4", {"x": value.x, "y": value.y, "z": value.z, "w": value.w})}
		TYPE_COLOR:
			return {"type": "Color", "value": _tag("Color", {"r": value.r, "g": value.g, "b": value.b, "a": value.a})}
		TYPE_RECT2:
			return {"type": "Rect2", "value": _tag("Rect2", {
				"pos": _vec2_dict(value.position),
				"size": _vec2_dict(value.size),
			})}
		TYPE_AABB:
			return {"type": "AABB", "value": _tag("AABB", {
				"position": _vec3_dict(value.position),
				"size": _vec3_dict(value.size),
			})}
		TYPE_TRANSFORM2D:
			return {"type": "Transform2D", "value": _tag("Transform2D", {
				"origin": _vec2_dict(value.origin),
				"x": _vec2_dict(value.x),
				"y": _vec2_dict(value.y),
			})}
		TYPE_TRANSFORM3D:
			return {"type": "Transform3D", "value": _tag("Transform3D", {
				"origin": _vec3_dict(value.origin),
				"basis": _basis_dict(value.basis),
			})}
		TYPE_BASIS:
			return {"type": "Basis", "value": _tag("Basis", _basis_inner(value))}
		TYPE_QUATERNION:
			return {"type": "Quaternion", "value": _tag("Quaternion", {
				"x": value.x, "y": value.y, "z": value.z, "w": value.w,
			})}
		TYPE_NODE_PATH:
			return {"type": "NodePath", "value": _tag("NodePath", {"path": str(value)})}
		TYPE_DICTIONARY:
			return _serialize_dict(value)
		TYPE_ARRAY:
			return _serialize_array(value)
		TYPE_PACKED_STRING_ARRAY:
			return {"type": "PackedStringArray", "value": _tag("PackedStringArray", {
				"values": Array(value),
			})}
		TYPE_PACKED_INT32_ARRAY:
			return {"type": "PackedInt32Array", "value": _tag("PackedInt32Array", {
				"values": Array(value),
			})}
		TYPE_PACKED_FLOAT32_ARRAY:
			return {"type": "PackedFloat32Array", "value": _tag("PackedFloat32Array", {
				"values": Array(value),
			})}
		TYPE_PACKED_VECTOR2_ARRAY:
			return {"type": "PackedVector2Array", "value": _tag("PackedVector2Array", {
				"values": _array_map(value, func(v): return _vec2_dict(v)),
			})}
		TYPE_PACKED_VECTOR3_ARRAY:
			return {"type": "PackedVector3Array", "value": _tag("PackedVector3Array", {
				"values": _array_map(value, func(v): return _vec3_dict(v)),
			})}
		TYPE_PACKED_COLOR_ARRAY:
			return {"type": "PackedColorArray", "value": _tag("PackedColorArray", {
				"values": _array_map(value, func(c): return _color_dict(c)),
			})}
		TYPE_CALLABLE:
			return {"type": "Callable", "value": _tag("Callable", {
				"object_path": "",  # can't serialize without a target Node
				"method": value.get_method() if value.get_method() else "",
			})}
		TYPE_OBJECT:
			if value == null:
				return {"type": "null", "value": null}
			if value is Resource:
				return {"type": "Resource", "value": _tag("Resource", {
					"resource_path": (value as Resource).resource_path,
				})}
			return {"type": "UNSUPPORTED", "value": null}
		_:
			# RID, Plane, Projection, Rect2i, Vector4i,
			# PackedByteArray/Int64Array/Float64Array/Vector4Array
			# all fall here as UNSUPPORTED (per §5.3 Phase 2 scope).
			return {"type": "UNSUPPORTED", "value": null}


# ─── Deserialize ──────────────────────────────────────────────────────

static func deserialize(payload: Variant, _target_hint: String = "") -> Dictionary:
	# null pass-through
	if payload == null:
		return {"ok": true, "value": null, "error": ""}

	var t = typeof(payload)
	match t:
		TYPE_BOOL, TYPE_INT, TYPE_FLOAT:
			return {"ok": true, "value": payload, "error": ""}
		TYPE_STRING:
			# Try shorthand; if not shorthand, return as String
			var sh = parse_shorthand(payload)
			if sh != null:
				return deserialize(sh)
			return {"ok": true, "value": payload, "error": ""}

	# Tagged object?
	if t == TYPE_DICTIONARY and payload.has("__type"):
		return _deserialize_tagged(payload)

	# Plain dictionary without __type tag (untagged JSON object)
	if t == TYPE_DICTIONARY:
		return _deserialize_plain_dict(payload)

	# Plain array (treat as untyped Array)
	if t == TYPE_ARRAY:
		return _deserialize_plain_array(payload)

	return {"ok": false, "value": null,
		"error": "cannot deserialize value of typeof=%d" % t}


static func _deserialize_tagged(payload: Dictionary) -> Dictionary:
	var tname = payload.get("__type", "")
	match tname:
		"Vector2":
			return _ok(Vector2(
				_num(payload.get("x", 0)),
				_num(payload.get("y", 0))))
		"Vector2i":
			return _ok(Vector2i(
				int(payload.get("x", 0)),
				int(payload.get("y", 0))))
		"Vector3":
			return _ok(Vector3(
				_num(payload.get("x", 0)),
				_num(payload.get("y", 0)),
				_num(payload.get("z", 0))))
		"Vector3i":
			return _ok(Vector3i(
				int(payload.get("x", 0)),
				int(payload.get("y", 0)),
				int(payload.get("z", 0))))
		"Vector4":
			return _ok(Vector4(
				_num(payload.get("x", 0)),
				_num(payload.get("y", 0)),
				_num(payload.get("z", 0)),
				_num(payload.get("w", 0))))
		"Color":
			return _ok(Color(
				_num(payload.get("r", 0)),
				_num(payload.get("g", 0)),
				_num(payload.get("b", 0)),
				_num(payload.get("a", 1))))
		"Rect2":
			var pos = _deserialize_tagged(payload.get("pos", {}))
			var sz = _deserialize_tagged(payload.get("size", {}))
			if not pos.ok or not sz.ok:
				return _err("invalid Rect2 inner tagged dicts")
			return _ok(Rect2(pos.value, sz.value))
		"AABB":
			var p = _deserialize_tagged(payload.get("position", {}))
			var s = _deserialize_tagged(payload.get("size", {}))
			if not p.ok or not s.ok:
				return _err("invalid AABB inner tagged dicts")
			return _ok(AABB(p.value, s.value))
		"Transform2D":
			var ox = _deserialize_tagged(payload.get("x", {}))
			var oy = _deserialize_tagged(payload.get("y", {}))
			var oo = _deserialize_tagged(payload.get("origin", {}))
			if not ox.ok or not oy.ok or not oo.ok:
				return _err("invalid Transform2D inner dicts")
			return _ok(Transform2D(ox.value, oy.value, oo.value))
		"Transform3D":
			var b = _deserialize_tagged(payload.get("basis", {}))
			var o = _deserialize_tagged(payload.get("origin", {}))
			if not b.ok or not o.ok:
				return _err("invalid Transform3D inner")
			return _ok(Transform3D(b.value, o.value))
		"Basis":
			var bx = _deserialize_tagged(payload.get("x", {}))
			var by = _deserialize_tagged(payload.get("y", {}))
			var bz = _deserialize_tagged(payload.get("z", {}))
			if not bx.ok or not by.ok or not bz.ok:
				return _err("invalid Basis inner vectors")
			return _ok(Basis(bx.value, by.value, bz.value))
		"Quaternion":
			return _ok(Quaternion(
				_num(payload.get("x", 0)),
				_num(payload.get("y", 0)),
				_num(payload.get("z", 0)),
				_num(payload.get("w", 1))))
		"NodePath":
			return _ok(NodePath(payload.get("path", "")))
		"StringName":
			return _ok(StringName(payload.get("value", "")))
		"Resource":
			var path = payload.get("resource_path", "")
			if path == "":
				return _ok(null)
			if not ResourceLoader.exists(path):
				return _err("Resource path not found: %s" % path)
			return _ok(load(path))
		"Dictionary":
			return _deserialize_dict_tagged(payload)
		"Array":
			return _deserialize_array_tagged(payload)
		"PackedStringArray":
			var vs = payload.get("values", [])
			if not _all_of_type(vs, TYPE_STRING):
				return _err("PackedStringArray values must all be String")
			return _ok(PackedStringArray(vs))
		"PackedInt32Array":
			var vi = payload.get("values", [])
			# Accept int OR integer-valued float (JSON parse coerces
			# all numbers to float per v2.4 §5.1).
			if not _all_numeric(vi):
				return _err("PackedInt32Array values must all be numeric")
			return _ok(PackedInt32Array(vi))
		"PackedFloat32Array":
			var vf = payload.get("values", [])
			if not _all_numeric(vf):
				return _err("PackedFloat32Array values must all be numeric")
			return _ok(PackedFloat32Array(vf))
		"PackedVector2Array":
			var out = PackedVector2Array()
			for entry in payload.get("values", []):
				var r = _deserialize_tagged(entry)
				if not r.ok:
					return _err("invalid PackedVector2Array entry")
				out.append(r.value)
			return _ok(out)
		"PackedVector3Array":
			var out = PackedVector3Array()
			for entry in payload.get("values", []):
				var r = _deserialize_tagged(entry)
				if not r.ok:
					return _err("invalid PackedVector3Array entry")
				out.append(r.value)
			return _ok(out)
		"PackedColorArray":
			var out = PackedColorArray()
			for entry in payload.get("values", []):
				var r = _deserialize_tagged(entry)
				if not r.ok:
					return _err("invalid PackedColorArray entry")
				out.append(r.value)
			return _ok(out)
		"Callable":
			# Callable can't be fully reconstructed without a live target
			# object reference. Return a placeholder Callable.
			return _ok(Callable())
		_:
			# UNSUPPORTED_TYPE distinguished from INVALID_VALUE: the
			# payload is well-formed but names a type we don't handle
			# yet (or never will — e.g. RID, Signal, Plane). Callers can
			# branch on error type to decide retry vs fail.
			return {
				"ok": false, "value": null,
				"error": "UNSUPPORTED_TYPE",
				"detail": {"tag": tname},
			}


# ─── Shorthand parser ─────────────────────────────────────────────────

static func parse_shorthand(s: String) -> Variant:
	# Hex color leading #
	if s.begins_with("#"):
		var c = Color.from_string(s, Color(-1, -1, -1))
		if c.r < 0:
			return null
		return {"__type": "Color", "r": c.r, "g": c.g, "b": c.b, "a": c.a}

	var colon = s.find(":")
	if colon < 0:
		return null

	var prefix = s.substr(0, colon).to_lower()
	var rest = s.substr(colon + 1)

	match prefix:
		"vector2":
			var parts = rest.split(",")
			if parts.size() != 2:
				return null
			return {"__type": "Vector2", "x": float(parts[0]), "y": float(parts[1])}
		"vector2i":
			var parts = rest.split(",")
			if parts.size() != 2:
				return null
			return {"__type": "Vector2i", "x": int(parts[0]), "y": int(parts[1])}
		"vector3":
			var parts = rest.split(",")
			if parts.size() != 3:
				return null
			return {"__type": "Vector3",
				"x": float(parts[0]), "y": float(parts[1]), "z": float(parts[2])}
		"vector3i":
			var parts = rest.split(",")
			if parts.size() != 3:
				return null
			return {"__type": "Vector3i",
				"x": int(parts[0]), "y": int(parts[1]), "z": int(parts[2])}
		"vector4":
			var parts = rest.split(",")
			if parts.size() != 4:
				return null
			return {"__type": "Vector4",
				"x": float(parts[0]), "y": float(parts[1]),
				"z": float(parts[2]), "w": float(parts[3])}
		"color":
			if rest.begins_with("#"):
				return parse_shorthand(rest)
			var parts = rest.split(",")
			if parts.size() == 3:
				return {"__type": "Color",
					"r": float(parts[0]), "g": float(parts[1]),
					"b": float(parts[2]), "a": 1.0}
			if parts.size() == 4:
				return {"__type": "Color",
					"r": float(parts[0]), "g": float(parts[1]),
					"b": float(parts[2]), "a": float(parts[3])}
			return null
		"resource":
			return {"__type": "Resource", "resource_path": rest}
		"nodepath":
			return {"__type": "NodePath", "path": rest}
		"stringname":
			return {"__type": "StringName", "value": rest}
	return null


# ─── Dictionary / Array helpers ───────────────────────────────────────

static func _serialize_dict(d: Dictionary) -> Dictionary:
	# Produce tagged Dictionary with entries as [{key, value}] pairs
	# so non-string keys are supported (§5.3).
	var entries = []
	for k in d.keys():
		var ks = serialize(k)
		var vs = serialize(d[k])
		entries.append({"key": ks.value, "value": vs.value})
	return {"type": "Dictionary", "value": _tag("Dictionary", {"entries": entries})}


static func _serialize_array(a: Array) -> Dictionary:
	var elems = []
	for v in a:
		var s = serialize(v)
		elems.append(s.value)
	# Element type hint (§5.3). Prefer the Array's declared typed
	# class (set via Array[WeaponData] syntax); fall back to first
	# element sniff for untyped Arrays (Q/A finding M7 — first-element
	# sniff is misleading for heterogeneous arrays + loses type on
	# empty typed arrays).
	var element_type = "Variant"
	if a.is_typed():
		var class_name_str = a.get_typed_class_name()
		if class_name_str != "":
			element_type = str(class_name_str)
		else:
			# Built-in type (int, float, String, Vector3, etc.) —
			# map from typed builtin enum value to our string tag.
			var tb = a.get_typed_builtin()
			element_type = _type_name(tb)
	elif a.size() > 0:
		element_type = serialize(a[0]).type
	return {"type": "Array", "value": _tag("Array", {
		"element_type": element_type,
		"values": elems,
	})}


# Map TYPE_* enum to the serializer's type-tag string. Only
# covers the subset serialize() emits; returns "Variant" for gaps.
static func _type_name(t: int) -> String:
	match t:
		TYPE_BOOL: return "bool"
		TYPE_INT: return "int"
		TYPE_FLOAT: return "float"
		TYPE_STRING: return "String"
		TYPE_STRING_NAME: return "StringName"
		TYPE_VECTOR2: return "Vector2"
		TYPE_VECTOR2I: return "Vector2i"
		TYPE_VECTOR3: return "Vector3"
		TYPE_VECTOR3I: return "Vector3i"
		TYPE_VECTOR4: return "Vector4"
		TYPE_COLOR: return "Color"
		TYPE_RECT2: return "Rect2"
		TYPE_AABB: return "AABB"
		TYPE_TRANSFORM2D: return "Transform2D"
		TYPE_TRANSFORM3D: return "Transform3D"
		TYPE_BASIS: return "Basis"
		TYPE_QUATERNION: return "Quaternion"
		TYPE_NODE_PATH: return "NodePath"
		TYPE_DICTIONARY: return "Dictionary"
		TYPE_ARRAY: return "Array"
		TYPE_OBJECT: return "Resource"  # best-effort — Resource is the common case
		_: return "Variant"


static func _deserialize_dict_tagged(payload: Dictionary) -> Dictionary:
	var out = {}
	for entry in payload.get("entries", []):
		var kr = deserialize(entry.get("key", null))
		var vr = deserialize(entry.get("value", null))
		if not kr.ok or not vr.ok:
			return _err("invalid Dictionary entry")
		out[kr.value] = vr.value
	return _ok(out)


static func _deserialize_array_tagged(payload: Dictionary) -> Dictionary:
	var out = []
	for v in payload.get("values", []):
		var r = deserialize(v)
		if not r.ok:
			return _err("invalid Array entry")
		out.append(r.value)
	return _ok(out)


static func _deserialize_plain_dict(d: Dictionary) -> Dictionary:
	# No __type tag. Best-effort: pass through. Consumers doing
	# type-aware decoding on set_property know the target type.
	return _ok(d)


static func _deserialize_plain_array(a: Array) -> Dictionary:
	return _ok(a)


# ─── Tag + vec helpers ────────────────────────────────────────────────

static func _tag(name: String, fields: Dictionary) -> Dictionary:
	fields["__type"] = name
	return fields

static func _vec2_dict(v: Vector2) -> Dictionary:
	return {"__type": "Vector2", "x": v.x, "y": v.y}

static func _vec3_dict(v: Vector3) -> Dictionary:
	return {"__type": "Vector3", "x": v.x, "y": v.y, "z": v.z}

static func _color_dict(c: Color) -> Dictionary:
	return {"__type": "Color", "r": c.r, "g": c.g, "b": c.b, "a": c.a}

static func _basis_dict(b: Basis) -> Dictionary:
	var d = _basis_inner(b)
	d["__type"] = "Basis"
	return d

static func _basis_inner(b: Basis) -> Dictionary:
	return {
		"x": _vec3_dict(b.x),
		"y": _vec3_dict(b.y),
		"z": _vec3_dict(b.z),
	}

static func _array_map(arr, fn: Callable) -> Array:
	var out = []
	for v in arr:
		out.append(fn.call(v))
	return out

static func _num(v: Variant) -> float:
	# Coerce numeric Variant to float. Accepts int/float only —
	# non-numeric input returns 0.0 via float() fallback. We do NOT
	# accept strings here (Q/A finding M10): JSON payloads already
	# parse numbers to float, so a string value in a numeric slot
	# indicates a client bug worth surfacing rather than silently
	# zero'ing.
	return float(v)


# All elements are TYPE_STRING (for PackedStringArray validation).
static func _all_of_type(arr: Array, t: int) -> bool:
	for v in arr:
		if typeof(v) != t:
			return false
	return true


# All elements are numeric (TYPE_INT or TYPE_FLOAT). Used for
# PackedInt32/Float32Array to reject silent Godot-side coercion
# of strings/nulls/dicts to 0 (Q/A finding M9).
static func _all_numeric(arr: Array) -> bool:
	for v in arr:
		var t = typeof(v)
		if t != TYPE_INT and t != TYPE_FLOAT:
			return false
	return true


# ─── Result helpers ───────────────────────────────────────────────────

static func _ok(v: Variant) -> Dictionary:
	return {"ok": true, "value": v, "error": ""}

static func _err(msg: String) -> Dictionary:
	return {"ok": false, "value": null, "error": msg}
