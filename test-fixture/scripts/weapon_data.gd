@tool
class_name WeaponData
extends Resource

@export var damage: int = 10
@export var fire_rate: float = 1.0
@export var weapon_name: String = "Unknown"
@export var muzzle_pos: Vector3 = Vector3.ZERO
@export var muzzle_flash_scene: PackedScene
@export var reference: Resource  # generic, for chaining in nested-resource fixture
