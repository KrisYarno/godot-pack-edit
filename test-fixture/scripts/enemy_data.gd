@tool
class_name EnemyData
extends Resource

@export var health: int = 100
@export var speed: float = 5.0
@export var enemy_name: String = "Enemy"
@export var loot: Resource  # generic Resource ref (can be WeaponData or nested Enemy)
