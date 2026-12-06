class_name Progression
extends RefCounted
## Mirrors server/Rules/Progression.cs for the HUD only (the server is the authority).

const XP_BASE := 100.0
const XP_GROWTH := 1.10
const MAX_LEVEL := 50


## XP needed to go from `level` to the next: round(base * growth^(level-1)).
static func xp_to_next(level: int) -> int:
	return roundi(XP_BASE * pow(XP_GROWTH, level - 1))


## Total XP needed to reach `level` from level 1.
static func xp_for_level(level: int) -> int:
	var total := 0
	for l in range(1, level):
		total += xp_to_next(l)
	return total


## [xp into the current level, xp the level needs]; the need is 0 at the cap.
static func level_progress(level: int, total_xp: int) -> Vector2i:
	if level >= MAX_LEVEL:
		return Vector2i(0, 0)
	return Vector2i(total_xp - xp_for_level(level), xp_to_next(level))
