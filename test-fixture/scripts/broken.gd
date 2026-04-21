@tool
extends NonexistentBaseClassThatDefinitelyDoesNotExist

# Deliberate: `extends` references a class that doesn't exist. Script
# may or may not load() successfully depending on Godot's parser
# strictness — either way, attach_script should REJECT it (either
# SCRIPT_LOAD_FAILED if load returns null, or SCRIPT_COMPILE_ERROR
# if load succeeds but get_instance_base_type() is empty).
# Used by P2-21 sad-path test.

var will_never_be_reached = 42
