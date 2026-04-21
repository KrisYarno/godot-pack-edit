@tool
class_name StrongWeapon
extends WeaponData
# strong_weapon.gd — fixture for global-to-global transitive inheritance
# test (Phase 5 P5-17). list_global_classes({extends: "WeaponData"})
# must return StrongWeapon to prove user-class → user-class base-chain
# walking works.

@export var extra_damage: int = 25
