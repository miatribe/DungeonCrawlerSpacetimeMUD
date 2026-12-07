class_name GameWorld
extends RefCounted
## What the view and input talk to: the player's GridActor plus action requests. LocalWorld
## runs the rules itself (the solo tutorial); OnlineWorld sends them to the server as reducer
## calls and updates the actor from the player's row.

## The actor changed. `motion` is "spawn", "step", "fall", "climb", "turn", "bump",
## "teleport", "attack", "hurt" or "death".
signal actor_changed(actor: GridActor, motion: String)
## Feedback text for the player ("The door is closed.").
signal info(text: String)
## The player used this prop (for a visual reaction; its effects arrive separately).
signal prop_used(prop: Dictionary)

var map: DcmmMap
var player := GridActor.new()


## Whether the player may act now (the action window is open and nothing is in flight).
func can_act(now_ms: int) -> bool:
	return MoveRules.can_act(now_ms, player.next_action_at)


## `dir` is an absolute horizontal direction. Returns true if the request was made.
func request_move(_dir: String, _now_ms: int, _allow_bump := true) -> bool:
	return false


## Turn by `delta` quarter turns (+1 right, -1 left).
func request_turn(_delta: int, _now_ms: int) -> bool:
	return false


func request_use(_now_ms: int) -> bool:
	return false


func request_attack(_now_ms: int) -> bool:
	return false


## The prop a use from `cell` facing `facing` would trigger, in DCMM's order: a usable prop
## on the faced wall here, a usable floor prop here, then (only if the faced edge has no
## onUse and is an open passage) one beyond it facing back or on the floor. Null if a door,
## the edge's own onUse or nothing at all would get the use instead.
func prop_for_use(cell: Vector3i, facing: String) -> Variant:
	var prop: Variant = _usable_prop(cell, facing)
	if prop == null:
		prop = _usable_prop(cell, "")
	if prop != null:
		return prop
	var e: Variant = map.edge_on(cell, facing)
	if e == null or e.has("onUse") or map.edge_kind(e) != "opening" or not map.is_passable(e):
		return null
	var beyond: Vector3i = cell + DcmmMap.DELTA[facing]
	var across: Variant = _usable_prop(beyond, DcmmMap.OPPOSITE[facing])
	return across if across != null else _usable_prop(beyond, "")


func _usable_prop(cell: Vector3i, side: String) -> Variant:
	for p in map.props_in(cell):
		if p.has("onUse") and p.get("side", "") == side:
			return p
	return null
