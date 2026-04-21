@tool
class_name TestTarget
extends Node3D
# test_target.gd — covers MVP-supported Variant types per design §5.3.
# Used by with_script.tscn and with_typed_array_export.tscn.

@export var export_int: int = 42
@export var export_float: float = 3.14
@export var export_bool: bool = true
@export var export_string: String = "hello"
@export var export_vector2: Vector2 = Vector2(1, 2)
@export var export_vector2i: Vector2i = Vector2i(1, 2)
@export var export_vector3: Vector3 = Vector3(1, 2, 3)
@export var export_vector3i: Vector3i = Vector3i(1, 2, 3)
@export var export_color: Color = Color(1, 0, 0.5, 1)
@export var export_rect2: Rect2 = Rect2(0, 0, 10, 10)
@export var export_nodepath: NodePath = NodePath("")
@export var export_stringname: StringName = &"stringname_val"
@export var export_resource: Resource
@export var export_packed_strings: PackedStringArray = ["a", "b"]
@export var export_packed_int32s: PackedInt32Array = [1, 2, 3]
@export var export_packed_float32s: PackedFloat32Array = [1.0, 2.0]
@export var export_weapons: Array[WeaponData] = []
