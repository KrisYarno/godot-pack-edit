@tool
extends RefCounted
# suggester.gd — Levenshtein-based error suggestions (§6.14).
#
# For CLASS_NOT_FOUND: searches ClassDB.get_class_list() +
# ProjectSettings.get_global_class_list() (field is "class" NOT "name"
# per v2.2 correction).
# For PROPERTY_NOT_FOUND: searches target's get_property_list().
# Distance ≤ 3, top 5 results.
#
# Flesh-out: P2-04.

# TODO P2-04: func levenshtein(a: String, b: String) -> int
# TODO P2-04: func suggest_class(query: String) -> Array[String]
# TODO P2-04: func suggest_property(target: Object, query: String) -> Array[String]
