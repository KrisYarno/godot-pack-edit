@tool
extends Node3D
# signal_emitter.gd — signal source for Phase 5 connect_signal tests.
# Declares a user signal `fired` + relies on Node3D's inherited signals
# (ready, tree_entered, tree_exiting, etc.) as additional test targets.

signal fired
