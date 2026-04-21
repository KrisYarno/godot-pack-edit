@tool
extends RefCounted
# suggester.gd — Levenshtein-based "did you mean?" suggestions.
#
# Design §6.14 + §6.10: used by CLASS_NOT_FOUND (unknown class_name)
# and PROPERTY_NOT_FOUND (unknown property name) to offer typo-style
# corrections. Distance <= 3, top 5, case-insensitive match with
# original-case output.
#
# Why Levenshtein, not alphabetical: typo "Nod3D" with alphabetical
# neighbors returns NinePatchRect / Node / Node2D / Node3D / NodePath
# (4 of 5 are red herrings). Levenshtein ranks Node3D at top.
# Token cost: 10 alphabetical ≈ 100 tokens; top-5 Levenshtein <= 3
# ≈ 30 tokens.

const DEFAULT_MAX_DISTANCE = 3
const DEFAULT_TOP_N = 5


# ─── Generic API (used by tests and error-path callers) ──────────────

# Return up to `top_n` candidates within `max_distance` edits of
# `input`, sorted by (distance asc, alphabetical asc). Empty array if
# no candidate is close enough.
static func suggest(
	input: String,
	candidates: Array,
	max_distance: int = DEFAULT_MAX_DISTANCE,
	top_n: int = DEFAULT_TOP_N
) -> Array:
	if input == "" or candidates.is_empty():
		return []
	var lower_input = input.to_lower()
	var scored: Array = []
	for c in candidates:
		if typeof(c) != TYPE_STRING:
			continue
		# Prune by length: if length difference already exceeds
		# max_distance, true edit distance can't fit under the cap.
		var len_diff = absi(c.length() - input.length())
		if len_diff > max_distance:
			continue
		var d = _levenshtein(lower_input, c.to_lower())
		if d <= max_distance:
			scored.append({"word": c, "distance": d})
	scored.sort_custom(func(a, b):
		if a.distance != b.distance:
			return a.distance < b.distance
		return a.word < b.word)
	var out: Array = []
	var limit = min(top_n, scored.size())
	for i in range(limit):
		out.append(scored[i].word)
	return out


# ─── Caller-specific helpers (CLASS_NOT_FOUND, PROPERTY_NOT_FOUND) ──

# Suggest class names for a malformed class_name reference.
# Searches engine classes (ClassDB.get_class_list) + user global
# classes (ProjectSettings.get_global_class_list; field is "class"
# NOT "name" per Godot 4.6 ProjectSettings schema).
static func suggest_class(query: String) -> Array:
	var candidates: Array = []
	for c in ClassDB.get_class_list():
		candidates.append(c)
	for cls in ProjectSettings.get_global_class_list():
		var n = cls.get("class", "")
		if n != "":
			candidates.append(n)
	return suggest(query, candidates)


# Suggest property names for a PROPERTY_NOT_FOUND on `target`.
# Uses `target.get_property_list()` for the candidate set; skips
# category markers and internal names (those starting with `_`).
static func suggest_property(target: Object, query: String) -> Array:
	if target == null:
		return []
	var candidates: Array = []
	# Filter out inspector organization markers — they have name fields
	# like "Transform" that look like real properties to Levenshtein
	# but are not settable on the object (Q/A finding M8).
	var _noise_usage = PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
	for p in target.get_property_list():
		if p.get("usage", 0) & _noise_usage:
			continue
		var n = p.get("name", "")
		if n == "" or n.begins_with("_"):
			continue
		candidates.append(n)
	return suggest(query, candidates)


# ─── Levenshtein (Wagner-Fischer, rolling-row) ───────────────────────

static func _levenshtein(a: String, b: String) -> int:
	var m = a.length()
	var n = b.length()
	if m == 0:
		return n
	if n == 0:
		return m
	# Rolling-row DP: keep previous + current row only. O(m*n) time,
	# O(n) space.
	var prev: Array = []
	prev.resize(n + 1)
	for j in range(n + 1):
		prev[j] = j
	var curr: Array = []
	curr.resize(n + 1)
	for i in range(1, m + 1):
		curr[0] = i
		for j in range(1, n + 1):
			var cost = 0 if a.unicode_at(i - 1) == b.unicode_at(j - 1) else 1
			curr[j] = min(
				prev[j] + 1,           # deletion
				curr[j - 1] + 1,       # insertion
				prev[j - 1] + cost)    # substitution
		var tmp = prev
		prev = curr
		curr = tmp
	return prev[n]
