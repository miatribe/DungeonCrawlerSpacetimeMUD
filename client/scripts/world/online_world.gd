class_name OnlineWorld
extends GameWorld
## A shared map on the server. Requests become reducer calls; the player's row comes back
## and becomes view motion. Server times aren't used as clock times: each accepted action's
## duration (next_action_at - move_started_at) is chained after the previous local segment,
## so no clock sync is needed. One request is in flight at a time.
##
## Also mirrors the map's shared state (EdgeState, PropState, SurfaceState rows) into the
## DcmmMap, and reports other players and enemies on this map as entities for ActorsLayer.

## Another player or an enemy appeared or changed. key: "p:<identity hex>" or "e:<id>".
## info: {kind, name, cell, facing, hp, max_hp, type_id, duration, moved, motion}
signal entity_changed(key: String, info: Dictionary)
signal entity_removed(key: String)
## A CombatEvent row on this map.
signal combat(row: DungeonCombatEvent)
## Own stats changed (hp, xp, level...).
signal stats_changed(row: DungeonPlayer)
## The server moved the player to another map (portal or death). The owner swaps worlds.
signal map_left(row: DungeonPlayer)

const MOTIONS: Array[String] = ["spawn", "step", "turn", "bump", "fall", "climb", "teleport",
	"attack", "hurt", "death", "use", "mapchange"]
const IN_FLIGHT_TIMEOUT_MS := 1500

var map_id := 0
var last_row: DungeonPlayer

var _in_flight_since := -1
var _pending_text := ""        ## explanation shown when the pending action is confirmed
var _pending_prop: Variant = null  ## prop the pending use will trigger, pulsed on confirm
var _bump_dir := ""
var _bump_from := Vector3i.ZERO
var _listeners: Array = []     ## [table, kind, callable] to remove on close
var _closed := false


func _init(m: DcmmMap, id: int) -> void:
	map = m
	map_id = id


## Hooks the tables. Call after Net.subscribe_map(map_id) is applied.
func start(row: DungeonPlayer) -> void:
	var d := Net.db()
	_listen(d.player, "insert", func(r: DungeonPlayer) -> void: _on_player(r))
	_listen(d.player, "update", func(_o: DungeonPlayer, r: DungeonPlayer) -> void: _on_player(r))
	_listen(d.player, "delete", func(r: DungeonPlayer) -> void: _on_player_gone(r))
	_listen(d.enemy, "insert", func(r: DungeonEnemy) -> void: _on_enemy(r, null))
	_listen(d.enemy, "update", func(o: DungeonEnemy, r: DungeonEnemy) -> void: _on_enemy(r, o))
	_listen(d.enemy, "delete", func(r: DungeonEnemy) -> void: _on_enemy_gone(r))
	_listen(d.edge_state, "insert", func(r: DungeonEdgeState) -> void: _on_edge(r))
	_listen(d.edge_state, "update", func(_o: DungeonEdgeState, r: DungeonEdgeState) -> void: _on_edge(r))
	_listen(d.prop_state, "insert", func(r: DungeonPropState) -> void: _on_prop(r))
	_listen(d.prop_state, "update", func(_o: DungeonPropState, r: DungeonPropState) -> void: _on_prop(r))
	_listen(d.surface_state, "insert", func(r: DungeonSurfaceState) -> void: _on_surface(r))
	_listen(d.surface_state, "update", func(_o: DungeonSurfaceState, r: DungeonSurfaceState) -> void: _on_surface(r))
	_listen(d.combat_event, "insert", func(r: DungeonCombatEvent) -> void:
		if r.map_id == map_id:
			combat.emit(r))
	for r: DungeonEdgeState in d.edge_state.iter():
		_on_edge(r)
	for r: DungeonPropState in d.prop_state.iter():
		_on_prop(r)
	for r: DungeonSurfaceState in d.surface_state.iter():
		_on_surface(r)
	_spawn_from(row)
	for r: DungeonPlayer in d.player.iter():
		_on_player(r)
	for r: DungeonEnemy in d.enemy.iter():
		_on_enemy(r, null)


func close() -> void:
	_closed = true
	for l: Array in _listeners:
		var table: _ModuleTable = l[0]
		match l[1]:
			"insert": table.remove_on_insert(l[2])
			"update": table.remove_on_update(l[2])
			"delete": table.remove_on_delete(l[2])
	_listeners.clear()


func _listen(table: _ModuleTable, kind: String, fn: Callable) -> void:
	match kind:
		"insert": table.on_insert(fn)
		"update": table.on_update(fn)
		"delete": table.on_delete(fn)
	_listeners.append([table, kind, fn])


# --- Requests -------------------------------------------------------------------------

func can_act(now_ms: int) -> bool:
	if _in_flight_since >= 0:
		if now_ms - _in_flight_since < IN_FLIGHT_TIMEOUT_MS:
			return false
		_in_flight_since = -1
	return last_row != null and last_row.hp > 0 and MoveRules.can_act(now_ms, player.next_action_at)


func request_move(dir: String, now_ms: int, allow_bump := true) -> bool:
	if not can_act(now_ms):
		return false
	var e: Variant = map.edge_on(player.cell, dir)
	var blocked: bool = e == null or not map.is_passable(e)
	var ladder: bool = e == null and ((dir == player.facing_name() and map.ladder_on(player.cell, "up") != null)
		or (dir == DcmmMap.OPPOSITE[player.facing_name()] and map.ladder_on(player.cell, "down") != null))
	if blocked and not ladder and not allow_bump:
		return false  # held keys don't bump-spam walls
	_bump_dir = dir
	_bump_from = player.cell
	_pending_text = ""
	return _send("request_move", [DcmmMap.facing_index(dir)], now_ms)


func request_turn(delta: int, now_ms: int) -> bool:
	if not can_act(now_ms):
		return false
	_pending_text = ""
	return _send("turn", [delta], now_ms)


func request_use(now_ms: int) -> bool:
	if not can_act(now_ms):
		return false
	_pending_text = _explain_use()
	_pending_prop = prop_for_use(player.cell, player.facing_name())
	return _send("use", [], now_ms)


func request_attack(now_ms: int) -> bool:
	if not can_act(now_ms):
		return false
	_pending_text = ""
	return _send("attack", [], now_ms)


func _send(reducer: String, args: Array, now_ms: int) -> bool:
	var rc := Net.send(reducer, args)
	if rc.error != OK:
		return false
	_in_flight_since = now_ms
	rc.on_error.connect(func(_err: String) -> void: _in_flight_since = -1)
	return true


## What a use will do, worked out locally the way the server will (it doesn't explain doors).
func _explain_use() -> String:
	var facing := player.facing_name()
	for side: String in [facing, ""]:
		for p in map.props_in(player.cell):
			if p.has("onUse") and p.get("side", "") == side:
				return ""  # map logic speaks for itself
	var e: Variant = map.edge_on(player.cell, facing)
	if e != null:
		if e.has("onUse"):
			return ""
		var kind := map.edge_kind(e)
		if kind != "opening":
			var transitions: Array = map.state_def(e).get("transitions", [])
			if transitions.is_empty():
				return "It's locked tight." if e.state == "locked" else "There's no handle. Something else must move it."
			if kind == "door":
				var opens: bool = map.connection_type(e).get("states", {}).get(transitions[0], {}).get("passable", false)
				return "The door creaks open." if opens else "You pull the door shut."
			return ""
		if map.is_passable(e):
			var beyond: Vector3i = player.cell + DcmmMap.DELTA[facing]
			for p in map.props_in(beyond):
				if p.has("onUse") and p.get("side", "") in [DcmmMap.OPPOSITE[facing], ""]:
					return ""
	if map.ladder_on(player.cell, "up") != null:
		return "You climb up the ladder."
	if map.ladder_on(player.cell, "down") != null:
		return "You climb down the ladder."
	return "Nothing to use here."


func _bump_text() -> String:
	var e: Variant = map.edge_on(_bump_from, _bump_dir)
	if e == null:
		return "A solid wall."
	if e.has("onBump"):
		return ""  # the server ran the map's onBump
	if not map.is_passable(e):
		match map.edge_kind(e):
			"door": return "The door is locked." if e.state == "locked" else "The door is closed."
			"wall": return "A solid wall."
		return "The way is blocked."
	if not map.has_cell(_bump_from + DcmmMap.DELTA[_bump_dir]):
		return "Nothing but void beyond."
	return "Something is in the way."


# --- Own row ----------------------------------------------------------------------------

func _spawn_from(row: DungeonPlayer) -> void:
	last_row = row
	player.cell = Vector3i(row.x, row.y, row.z)
	player.facing = row.facing
	var now := Time.get_ticks_msec()
	player.move_started_at = now
	player.next_action_at = now + maxi(0, row.next_action_at - row.move_started_at) \
		if row.last_motion == 9 else now
	actor_changed.emit(player, "spawn")
	stats_changed.emit(row)


## Called with every update of the player's own row (Net.own_player_changed).
func apply_own_row(row: DungeonPlayer) -> void:
	if _closed or row == null:
		return
	if row.map_id != map_id:
		_closed = true
		map_left.emit(row)
		return
	var prev := last_row
	last_row = row
	stats_changed.emit(row)
	var timing_changed := prev == null or row.move_started_at != prev.move_started_at \
		or row.next_action_at != prev.next_action_at
	var cell := Vector3i(row.x, row.y, row.z)
	if not timing_changed:
		if cell != player.cell or row.facing != player.facing:
			player.cell = cell
			player.facing = row.facing
			actor_changed.emit(player, "teleport")
		return
	_in_flight_since = -1
	var motion: String = MOTIONS[row.last_motion] if row.last_motion < MOTIONS.size() else "step"
	var now := Time.get_ticks_msec()
	var duration := maxi(0, row.next_action_at - row.move_started_at)
	var start := maxi(now, player.next_action_at)
	if start - now > 500:
		start = now  # don't let the view fall far behind the server
	player.cell = cell
	player.facing = row.facing
	player.move_started_at = start
	player.next_action_at = start + duration
	actor_changed.emit(player, motion)
	if motion == "bump":
		var text := _bump_text()
		if text != "":
			info.emit(text)
	elif motion in ["use", "climb"] and _pending_text != "":
		info.emit(_pending_text)
	if motion == "use" and _pending_prop != null:
		prop_used.emit(_pending_prop)
	_pending_text = ""
	_pending_prop = null


# --- Other players and enemies ----------------------------------------------------------

func _on_player(r: DungeonPlayer) -> void:
	if _closed or r.identity == Net.identity:
		return
	var key := "p:" + r.identity.hex_encode()
	if r.map_id != map_id or not r.online:
		entity_removed.emit(key)
		return
	entity_changed.emit(key, {
		"kind": "player", "name": r.name, "cell": Vector3i(r.x, r.y, r.z), "facing": r.facing,
		"hp": r.hp, "max_hp": r.max_hp, "type_id": "player", "level": r.level,
		"duration": maxi(0, r.next_action_at - r.move_started_at), "stamp": r.move_started_at,
		"motion": MOTIONS[r.last_motion] if r.last_motion < MOTIONS.size() else "step",
	})


func _on_player_gone(r: DungeonPlayer) -> void:
	if not _closed and r.identity != Net.identity:
		entity_removed.emit("p:" + r.identity.hex_encode())


func _on_enemy(r: DungeonEnemy, _old: DungeonEnemy) -> void:
	if _closed:
		return
	var key := "e:%d" % r.id
	if r.map_id != map_id:
		entity_removed.emit(key)
		return
	entity_changed.emit(key, {
		"kind": "enemy", "name": r.name, "cell": Vector3i(r.x, r.y, r.z), "facing": r.facing,
		"hp": r.hp, "max_hp": r.max_hp, "type_id": r.type_id, "level": 0,
		"duration": maxi(0, r.next_action_at - r.move_started_at), "stamp": r.move_started_at,
		"motion": MOTIONS[r.last_motion] if r.last_motion < MOTIONS.size() else "step",
	})


func _on_enemy_gone(r: DungeonEnemy) -> void:
	if not _closed:
		entity_removed.emit("e:%d" % r.id)


# --- Shared map state -------------------------------------------------------------------

func _on_edge(r: DungeonEdgeState) -> void:
	if _closed or r.map_id != map_id:
		return
	var e: Variant = map.edge_by_key(r.key)
	if e != null:
		map.set_edge_state(e, r.state)


func _on_prop(r: DungeonPropState) -> void:
	if _closed or r.map_id != map_id:
		return
	var p: Variant = map.prop_by_id(r.prop_id)
	if p != null:
		map.set_prop_state(p, r.state)


func _on_surface(r: DungeonSurfaceState) -> void:
	if _closed or r.map_id != map_id:
		return
	map.set_surface(Vector3i(r.x, r.y, r.z), r.side, r.material)
