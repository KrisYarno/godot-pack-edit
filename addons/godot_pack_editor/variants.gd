@tool
extends RefCounted
# variants.gd — Variant (de)serialization for 23 types per §5.3.
#
# JSON-native primitives + tagged objects for non-primitive Variants.
# Shorthand array forms ([1,2] → Vector2) resolved against target
# property type. Enum handling: int + string both accepted (§6.8).
#
# Flesh-out: P2-01. Unsupported types return UNSUPPORTED_TYPE.

# TODO P2-01: func serialize(value: Variant) -> Variant (JSON-shape)
# TODO P2-01: func deserialize(target_type: int, raw: Variant) -> Variant
# TODO P2-01: 23 types: Vector2/2i/3/3i/4, Color, Rect2, AABB,
#             Transform2D/3D, Basis, Quaternion, NodePath, StringName,
#             Resource, Dictionary, Array[T], PackedStringArray,
#             PackedInt32Array, PackedFloat32Array, PackedVector2Array,
#             PackedVector3Array, PackedColorArray, Callable
