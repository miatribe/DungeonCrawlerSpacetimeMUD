class_name LocalWorld
extends RefCounted
## Client-only stand-in for the server: runs the same checks the reducers will
## (RequestMove, Turn, Use) against a DcmmMap and reports results as state
## changes, the way row updates will arrive from SpacetimeDB. Used for the
## solo tutorial; shared maps will use the server instead.
##
## Movement and use follow DCMM's reference runtime (src/core/logic/runtime.ts).
## Map logic is run by DcmmEvents, which listens to the trigger signals here.

## The actor changed. `motion` is "spawn", "step", "fall", "climb", "turn", "bump" or "teleport".
signal actor_changed(actor: GridActor, motion: String)
signal cell_exited(actor: GridActor, cell: Vector3i)
signal cell_entered(actor: GridActor, cell: Vector3i)
## A trigger with logic attached fired: kind is "edge" or "prop", trigger is "onUse" or "onBump".
signal trigger_fired(actor: GridActor, kind: String, target: Dictionary, trigger: String)
## Feedback text for the player ("The door is closed.").
signal info(text: String)

var map: DcmmMap
var player := GridActor.new()


func _init(m: DcmmMap) -> void:
	map = m


## Places the player on the start cell. Doesn't run onEnter: DcmmEvents.begin() does.
func spawn(now_ms: int) -> void:
	player.cell = map.start_cell
	player.facing = maxi(0, DcmmMap.facing_index(map.start_facing))
	player.move_started_at = now_ms
	player.next_action_at = now_ms
	actor_changed.emit(player, "spawn")


## `dir` is an absolute horizontal direction. Returns true if the action was accepted.
func request_move(dir: String, now_ms: int, allow_bump := true) -> bool:
	var a := player
	if not MoveRules.can_act(now_ms, a.next_action_at):
		return false
	var e: Variant = map.edge_on(a.cell, dir)
	if e == null:
		# Ladders: walking forward into the wall climbs up, backing into it climbs down.
		if dir == a.facing_name() and _climb(a, "up", now_ms):
			return true
		if dir == DcmmMap.OPPOSITE[a.facing_name()] and _climb(a, "down", now_ms):
			return true
		return _bump(a, null, "A solid wall.", now_ms, allow_bump)
	if not map.is_passable(e):
		var text := "The way is blocked."
		match map.edge_kind(e):
			"door": text = "The door is locked." if e.state == "locked" else "The door is closed."
			"wall": text = "A solid wall."
		return _bump(a, e, text, now_ms, allow_bump)
	var to: Vector3i = a.cell + DcmmMap.DELTA[dir]
	if not map.has_cell(to):
		return _bump(a, null, "Nothing but void beyond.", now_ms, allow_bump)
	_relocate(a, to, now_ms, MoveRules.STEP_MS, "step")
	_apply_falls(a, now_ms)
	return true


## Turn by `delta` quarter turns (+1 right, -1 left).
func request_turn(delta: int, now_ms: int) -> bool:
	var a := player
	if not MoveRules.can_act(now_ms, a.next_action_at):
		return false
	a.facing = posmod(a.facing + delta, 4)
	a.move_started_at = maxi(now_ms, a.next_action_at)
	a.next_action_at = MoveRules.next_action_after(now_ms, a.next_action_at, MoveRules.TURN_MS)
	actor_changed.emit(a, "turn")
	return true


## Use whatever the player faces. Returns true if the action was accepted
## (it uses up the action slot even when there's nothing to use).
func request_use(now_ms: int) -> bool:
	var a := player
	if not MoveRules.can_act(now_ms, a.next_action_at):
		return false
	var before := a.next_action_at
	_use(a, now_ms)
	if a.next_action_at == before:  # a climb already set its own timing
		a.next_action_at = MoveRules.next_action_after(now_ms, a.next_action_at, MoveRules.USE_MS)
	return true


## Moves the player without running onEnter (DCMM's teleport). Lands after the current motion.
func teleport(to: Vector3i, facing := "") -> void:
	var a := player
	a.cell = to
	if facing != "":
		a.facing = maxi(0, DcmmMap.facing_index(facing))
	a.move_started_at = a.next_action_at
	actor_changed.emit(a, "teleport")


func _use(a: GridActor, now_ms: int) -> void:
	var facing := a.facing_name()
	# 1. A usable prop on the faced wall of this cell, then a usable floor prop here.
	var prop: Variant = _usable_prop(a.cell, facing)
	if prop == null:
		prop = _usable_prop(a.cell, "")
	if prop != null:
		trigger_fired.emit(a, "prop", prop, "onUse")
		return
	var e: Variant = map.edge_on(a.cell, facing)
	if e != null:
		# 2. The faced edge's onUse.
		if e.has("onUse"):
			trigger_fired.emit(a, "edge", e, "onUse")
			return
		# 3. A non-opening edge switches to its first transition, or says why it can't.
		var kind := map.edge_kind(e)
		if kind != "opening":
			var transitions: Array = map.state_def(e).get("transitions", [])
			if transitions.is_empty():
				info.emit("It's locked tight." if e.state == "locked" else "There's no handle. Something else must move it.")
				return
			map.set_edge_state(e, transitions[0])
			if kind == "door":
				info.emit("The door creaks open." if map.is_passable(e) else "You pull the door shut.")
			return
		# 4. Through an opening: a usable prop beyond, on the floor or facing us.
		if map.is_passable(e):
			var beyond: Vector3i = a.cell + DcmmMap.DELTA[facing]
			var across: Variant = _usable_prop(beyond, DcmmMap.OPPOSITE[facing])
			if across == null:
				across = _usable_prop(beyond, "")
			if across != null:
				trigger_fired.emit(a, "prop", across, "onUse")
				return
	# 5. A ladder here: climb, up first.
	if _climb(a, "up", now_ms) or _climb(a, "down", now_ms):
		return
	info.emit("Nothing to use here.")


func _usable_prop(cell: Vector3i, side: String) -> Variant:
	for p in map.props_in(cell):
		if p.has("onUse") and p.get("side", "") == side:
			return p
	return null


func _climb(a: GridActor, dir: String, now_ms: int) -> bool:
	if map.ladder_on(a.cell, dir) == null:
		return false
	_relocate(a, a.cell + DcmmMap.DELTA[dir], now_ms, MoveRules.CLIMB_MS, "climb")
	info.emit("You climb up the ladder." if dir == "up" else "You climb down the ladder.")
	return true


func _bump(a: GridActor, e: Variant, text: String, now_ms: int, allow_bump: bool) -> bool:
	if not allow_bump:
		return false
	a.move_started_at = maxi(now_ms, a.next_action_at)
	a.next_action_at = MoveRules.next_action_after(now_ms, a.next_action_at, MoveRules.BUMP_MS)
	actor_changed.emit(a, "bump")
	if e != null and e.has("onBump"):
		trigger_fired.emit(a, "edge", e, "onBump")
	else:
		info.emit(text)
	return true


func _relocate(a: GridActor, to: Vector3i, now_ms: int, duration_ms: int, motion: String) -> void:
	cell_exited.emit(a, a.cell)
	a.cell = to
	a.move_started_at = maxi(now_ms, a.next_action_at)
	a.next_action_at = MoveRules.next_action_after(now_ms, a.next_action_at, duration_ms)
	actor_changed.emit(a, motion)
	cell_entered.emit(a, to)


func _apply_falls(a: GridActor, now_ms: int) -> void:
	var fell := 0
	while map.falls_from(a.cell) and fell < 64:
		_relocate(a, a.cell + DcmmMap.DELTA.down, now_ms, MoveRules.FALL_MS, "fall")
		fell += 1
	if fell > 0:
		info.emit("You fall through the floor!" if fell == 1 else "You fall %d levels!" % fell)
