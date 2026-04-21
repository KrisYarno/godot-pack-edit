@tool
extends Node
# signal_receiver.gd — signal target for Phase 5 connect_signal tests.
# Defines methods that connect_signal can bind to as Callables:
#   _on_ready          — zero-arg, parity with Node.ready signal
#   _on_health_changed — two-arg, parity with a user health_changed(new,old)
#   _on_emitter_fired  — zero-arg, parity with the emitter's user signal


func _on_ready() -> void:
	pass


func _on_health_changed(_new_health: int, _old_health: int) -> void:
	pass


func _on_emitter_fired() -> void:
	pass
