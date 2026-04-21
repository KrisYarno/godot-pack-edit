@tool
extends RefCounted
# commands/resource_editing.gd — Phase 3 resource commands.
#
# open_resource, list_properties, set_resource_property, save_resource,
# create_resource, reload_resource_from_disk.
#
# Flesh-out: Phase 3 work items P3-01 through P3-08.
#
# KEY CORRECTIONS (v2.2 post-web-Q/A):
#   - open_resource uses CACHE_MODE_REPLACE but identity preservation
#     is TYPE-CONDITIONAL (ResourceLoader.xml 4.6); surface
#     class_changed: true when cached class differs from on-disk class
#   - Issue #92778: CACHE_MODE_REPLACE may not refresh reliably;
#     stress-test in P3-10

# TODO P3-01: CACHE_MODE_REPLACE + stale_cache_detected + class_changed
# TODO P3-02: open_resource
# TODO P3-03: list_properties
# TODO P3-04: set_resource_property (reuses variants.gd)
# TODO P3-05: save_resource (post-save filesystem barrier)
# TODO P3-06: create_resource (shares _instantiate_class)
# TODO P3-07: reload_resource_from_disk (explicit cache bypass)
