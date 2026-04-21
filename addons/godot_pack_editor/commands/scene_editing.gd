@tool
extends RefCounted
# commands/scene_editing.gd — Phase 2 mutating scene commands.
#
# open_scene, close_scene, save_scene, save_scene_as, create_node,
# delete_node, reparent, rename_node, set_property, set_owner,
# attach_script, detach_script, add_to_group, remove_from_group,
# invoke_method (allowlisted).
#
# Flesh-out: Phase 2 work items P2-07 through P2-18.
#
# KEY CORRECTIONS (v2.2 post-web-Q/A):
#   - create_node MUST set owner = EditorInterface.get_edited_scene_root()
#     or node silently fails to serialize (§4.2)
#   - _instantiate_class gates on ClassDB.class_exists, NOT
#     ClassDB.can_instantiate (Godot issue #77402 false positives)
#   - save_scene_as returns void in 4.6; verify via FileAccess.file_exists
#     + scene_file_path match post-call
#   - invoke_method allowlist: property_set_replication_mode +
#     property_set_spawn (NOT deprecated property_set_sync/watch)
#   - reparent: reassign owner post cross-scene move
#   - After save: EditorInterface.get_resource_filesystem().update_file(path)
#     + is_scanning() poll capped at 2s (NOT filesystem_changed signal)

# TODO P2-07: open_scene, close_scene
# TODO P2-08: save_scene, save_scene_as (with post-verify)
# TODO P2-09: post-save filesystem barrier (update_file + is_scanning)
# TODO P2-10: create_node (MANDATORY set_owner)
# TODO P2-11: delete_node (guard root)
# TODO P2-12: reparent (owner reassign on cross-scene)
# TODO P2-13: rename_node (reject . : @ / " %)
# TODO P2-14: set_property (Variant deserialization + enum int/string)
# TODO P2-15: set_owner (recovery)
# TODO P2-16: attach_script, detach_script
# TODO P2-17: add_to_group, remove_from_group
# TODO P2-18: invoke_method (4-method SceneReplicationConfig allowlist)
