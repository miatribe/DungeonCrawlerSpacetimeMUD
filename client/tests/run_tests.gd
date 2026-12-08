extends SceneTree
## Headless checks for the DCMM loader and local movement rules.
## Run from client/:  godot --headless --script res://tests/run_tests.gd

const MAPS: Array[String] = [
	"res://maps/tutorial.json",
	"res://tests/maps/doors-levers-levels.json",
	"res://tests/maps/keep-of-echoes.json",
	"res://tests/maps/trap-gauntlet.json",
]
## The tutorial, solved: F/B/L/R move, < > turn, U use (see PlayerInput.scripted).
const TUTORIAL_SOLUTION := "<FU>FRFFFUFFFF" + "R>U" + "<BBLL<U" + ">FFRFF<FF>FF"

var _failures := 0
var _checks := 0


func _init() -> void:
	for path in MAPS:
		test_map_rules(path)
		test_events_smoke(path)
	test_rejects_bad_input()
	test_timing()
	test_door_toggle()
	test_conditions()
	test_once_and_delays()
	test_tutorial_playthrough()
	test_chat_escape()
	test_portals()
	test_no_thin_walls()
	print("%d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 or _checks < 10 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		printerr("FAIL: ", msg)


func test_map_rules(path: String) -> void:
	var m := DcmmMap.load_file(path)
	check(m != null, "%s loads" % path)
	if m == null:
		return
	check(m.has_cell(m.start_cell), "%s start cell is open" % path)
	# Every horizontal side without an edge is a wall, in both directions.
	for pos: Vector3i in m.cells:
		for f in DcmmMap.FACINGS:
			var e: Variant = m.edge_on(pos, f)
			var expect: bool = e != null and m.is_passable(e) and m.has_cell(pos + DcmmMap.DELTA[f])
			check(m.can_move(pos, f) == expect, "%s can_move %s %s" % [path, pos, f])
			if e == null:
				check(not m.can_move(pos, f), "%s no edge is a wall at %s %s" % [path, pos, f])
	# Edges are symmetric: passable from one side iff from the other.
	for e in m.edges:
		var back: String = DcmmMap.OPPOSITE[e.dir]
		check(m.edge_on(e._from, e.dir) == e and m.edge_on(e._to, back) == e, "%s edge %s registered at both ends" % [path, e._key])
		if m.has_cell(e._from) and m.has_cell(e._to) and e.dir != "up":
			check(m.can_move(e._from, e.dir) == m.can_move(e._to, back), "%s edge %s symmetric" % [path, e._key])
	print("ok  %s: %d cells, %d edges, %d props" % [m.name, m.cells.size(), m.edges.size(), m.props.size()])


func test_rejects_bad_input() -> void:
	check(DcmmMap.parse("[]") is String, "rejects non-object")
	check(DcmmMap.parse('{"format":"dcmm-map","schemaVersion":2}') is String, "rejects schema 2")
	check(DcmmMap.parse('{"format":"other","schemaVersion":1}') is String, "rejects wrong format")


## Finds a cell in `m` with an open neighbor, for movement tests.
func _open_pair(m: DcmmMap) -> Array:
	for pos: Vector3i in m.cells:
		for f in DcmmMap.FACINGS:
			if m.can_move(pos, f) and not m.falls_from(pos + DcmmMap.DELTA[f]):
				return [pos, f]
	return []


func test_timing() -> void:
	var m := DcmmMap.load_file("res://tests/maps/doors-levers-levels.json")
	var w := LocalWorld.new(m)
	w.spawn(1000)
	var pair := _open_pair(m)
	w.player.cell = pair[0]
	var dir: String = pair[1]
	check(w.request_move(dir, 1000), "first move accepted")
	check(w.player.next_action_at == 1000 + MoveRules.STEP_MS, "step sets next_action_at")
	check(not w.request_move(DcmmMap.OPPOSITE[dir], 1100), "move mid-step rejected")
	var early := 1000 + MoveRules.STEP_MS - MoveRules.QUEUE_WINDOW_MS
	check(w.request_move(DcmmMap.OPPOSITE[dir], early), "move in queue window accepted")
	check(w.player.next_action_at == 1000 + 2 * MoveRules.STEP_MS, "queued move gains no time")
	check(w.player.cell == pair[0], "walked back to start")


func test_door_toggle() -> void:
	var m := DcmmMap.load_file("res://tests/maps/doors-levers-levels.json")
	var door: Variant = null
	for e in m.edges:
		if m.edge_kind(e) == "door" and not m.is_passable(e) and not e.has("onUse") \
				and not m.state_def(e).get("transitions", []).is_empty() \
				and m.has_cell(e._from) and m.has_cell(e._to):
			door = e
			break
	check(door != null, "found a usable closed door")
	if door == null:
		return
	var w := LocalWorld.new(m)
	w.spawn(0)
	w.player.cell = door._from
	w.player.facing = DcmmMap.facing_index(door.dir)
	for p in m.props_in(door._from):
		check(false, "door test cell has a prop, pick another")
	check(not m.can_move(door._from, door.dir), "closed door blocks")
	check(w.request_use(0), "use opens door")
	check(m.can_move(door._from, door.dir), "open door passes")
	check(w.request_move(door.dir, 10000), "walk through door")
	check(w.player.cell == door._to, "arrived past door")


## A world + interpreter whose delayed events wait in `queue` until flushed.
class Harness:
	var map: DcmmMap
	var world: LocalWorld
	var events: DcmmEvents
	var messages: Array[String] = []
	var customs: Array[String] = []
	var queue: Array = []  # [fn, ms]

	func _init(path: String) -> void:
		map = DcmmMap.load_file(path)
		world = LocalWorld.new(map)
		events = DcmmEvents.new(world)
		events.schedule = func(fn: Callable, ms: int) -> void: queue.append([fn, ms])
		events.message.connect(func(t: String, kind: String) -> void: messages.append("%s:%s" % [kind, t]))
		world.info.connect(func(t: String) -> void: messages.append("info:" + t))
		events.custom_action.connect(func(id: String, _p: Dictionary) -> void: customs.append(id))
		world.spawn(0)
		events.begin()

	func flush() -> void:
		var guard := 0
		while not queue.is_empty() and guard < 1000:
			var item: Array = queue.pop_front()
			item[0].call()
			guard += 1

	func has_message(fragment: String) -> bool:
		for m in messages:
			if m.contains(fragment):
				return true
		return false


func test_events_smoke(path: String) -> void:
	var h := Harness.new(path)
	check(DcmmEvents.unsupported_actions(h.map).is_empty(), "%s: all actions supported (%s)" % [path, DcmmEvents.unsupported_actions(h.map)])
	for id: String in h.map.events:
		h.events.run(id)
	h.flush()
	var warns := h.messages.filter(func(m: String) -> bool: return m.begins_with("warn:"))
	check(warns.is_empty(), "%s: events run without warnings %s" % [path, warns])


func test_conditions() -> void:
	var h := Harness.new("res://maps/tutorial.json")
	var e := h.events
	e.flags["n"] = 3
	e.flags["s"] = "abc"
	e.flags["b"] = true
	check(e.check({"type": "flag", "name": "n", "op": ">", "value": 2.0}), "int flag > float literal")
	check(e.check({"type": "flag", "name": "n", "op": "==", "value": 3.0}), "int flag == whole float")
	check(not e.check({"type": "flag", "name": "s", "op": ">", "value": 1.0}), "string > number is false, no error")
	check(e.check({"type": "flag", "name": "b", "op": "==", "value": true}), "bool flag ==")
	check(not e.check({"type": "flag", "name": "b", "op": "==", "value": 1.0}), "bool != number")
	check(e.check({"type": "playerAt", "pos": {"x": 1, "y": 1, "z": 0}, "facing": "east"}), "playerAt start")
	check(e.check({"type": "any", "conditions": [{"type": "playerFacing", "facing": "west"}, {"type": "playerFacing", "facing": "east"}]}), "any")
	check(e.check({"type": "not", "conditions": [{"type": "playerFacing", "facing": "west"}]}), "not = none hold")
	check(e.check({"type": "state", "target": {"kind": "edge", "id": "gate"}, "equals": "closed"}), "edge state by id")
	check(e.check({"type": "state", "target": {"kind": "edgeAt", "cell": {"x": 8, "y": 1, "z": 0}, "dir": "west"}, "equals": "closed"}), "edgeAt from the far side")
	e.run({"actions": [{"type": "addFlag", "name": "gate_openings", "amount": 2.0}]})
	check(e.flags.gate_openings is int and e.flags.gate_openings == 2, "addFlag keeps ints int")


func test_once_and_delays() -> void:
	var h := Harness.new("res://maps/tutorial.json")
	var e := h.events
	h.map.events["loop"] = {"actions": [{"type": "addFlag", "name": "loops", "amount": 1}, {"type": "runEvent", "event": "loop"}]}
	e.run("loop")
	check(int(e.flags.loops) == DcmmEvents.MAX_DEPTH + 1, "runEvent recursion stops at max depth (%s)" % e.flags.loops)
	h.map.events["once"] = {"once": true, "actions": [{"type": "addFlag", "name": "once_n", "amount": 1}]}
	e.run("once")
	e.run("once")
	check(int(e.flags.once_n) == 1, "once event runs once")
	var inline := {"once": true, "actions": [{"type": "addFlag", "name": "inl", "amount": 1}]}
	e.run(inline, "cell:a")
	e.run(inline, "cell:a")
	e.run(inline, "cell:b")
	check(int(e.flags.inl) == 2, "inline once is per source key")
	h.map.events["gated"] = {"conditions": [{"type": "flag", "name": "inl", "op": ">", "value": 5}], "actions": []}
	e.run("gated")
	check(not e.check({"type": "eventFired", "event": "gated"}), "failed conditions don't count as fired")
	h.map.events["later"] = {"actions": [{"type": "setFlag", "name": "later", "value": true}]}
	e.run({"actions": [{"type": "runEvent", "event": "later", "delayMs": 500}]})
	check(not e.flags.has("later") and h.queue.size() == 1, "delayed runEvent waits")
	h.flush()
	check(e.flags.get("later") == true, "delayed runEvent runs when scheduled")
	e.run({"actions": [{"type": "teleport", "to": {"x": 6, "y": 1, "z": 0}, "facing": "south"}]})
	check(h.world.player.cell == Vector3i(6, 1, 0) and h.world.player.facing_name() == "south", "teleport moves and faces")


func test_tutorial_playthrough() -> void:
	var h := Harness.new("res://maps/tutorial.json")
	check(h.has_message("Welcome, delver"), "onLoad message shown")
	var now := 0
	for c in TUTORIAL_SOLUTION:
		now += 1000
		check(PlayerInput.scripted(h.world, c, now), "tutorial input '%s' accepted at %s" % [c, h.world.player.cell])
		h.flush()
	check(h.has_message("Every delver starts"), "sign read")
	check(h.has_message("The door is closed"), "bumped closed door")
	check(h.has_message("door creaks open"), "door opened")
	check(h.has_message("won't budge"), "gate bump hint")
	check(h.has_message("A lever clicks"), "first lever alone does nothing")
	check(h.has_message("gate rattles open"), "both levers open gate")
	check(h.has_message("climb up the ladder"), "climbed ladder")
	check(h.world.player.cell == Vector3i(11, 0, 1), "reached the exit (at %s)" % h.world.player.cell)
	check(h.customs == ["completeTutorial"], "completeTutorial fired once (%s)" % [h.customs])
	# Pulling a lever back closes the gate again, and the bump hint changes.
	var h2 := Harness.new("res://maps/tutorial.json")
	h2.map.set_prop_state(h2.map.prop_by_id("lever_a"), "on")
	h2.events.run("pullLeverB")
	check(h2.map.can_move(Vector3i(7, 1, 0), "east"), "gate open with both levers")
	h2.events.run("pullLeverB")
	check(not h2.map.can_move(Vector3i(7, 1, 0), "east"), "gate closes when a lever goes back")
	h2.events.run("bumpGate")
	check(h2.has_message("closed again"), "flag-gated bump message")


func test_chat_escape() -> void:
	var label := RichTextLabel.new()
	label.bbcode_enabled = true
	var evil := "[font_size=200]big[/font_size] [b]Admin[/b]: [url=x]y[/url]"
	label.text = GameUi.bbcode_escape(evil)
	check(label.get_parsed_text() == evil, "chat text shows as typed, no tags: %s" % label.get_parsed_text())
	check(GameUi.bbcode_escape("a ] b") == "a ] b", "lone ] is left alone")
	label.free()


func test_portals() -> void:
	var hub := DcmmMap.load_file("res://maps/hub.json")
	var crypt := DcmmMap.load_file("res://maps/crypt.json")
	check(DcmmLevelBuilder.portal_destination(hub, Vector3i(6, 0, 0)) == "crypt", "hub road end is a portal to the crypt")
	check(DcmmLevelBuilder.portal_destination(crypt, Vector3i(0, 1, 0)) == "hub", "crypt exit is a portal to the hub")
	var count := 0
	for m: DcmmMap in [hub, crypt]:
		for pos: Vector3i in m.cells:
			if DcmmLevelBuilder.portal_destination(m, pos) != "":
				count += 1
	check(count == 2, "exactly the two exits are portals (got %d)" % count)
	var tut := DcmmMap.load_file("res://maps/tutorial.json")
	var tut_portals: Array[Vector3i] = []
	for pos: Vector3i in tut.cells:
		if DcmmLevelBuilder.portal_destination(tut, pos) == "hub":
			tut_portals.append(pos)
	check(tut_portals == [Vector3i(11, 0, 1)], "the tutorial's finish cell is a portal to the hub (%s)" % [tut_portals])


## Shipped maps keep rooms apart with solid ground: two cells that touch (side by side or
## stacked) must be joined by a connection, or the renderer draws a paper-thin wall or floor.
func test_no_thin_walls() -> void:
	for file in DirAccess.get_files_at("res://maps"):
		if not file.ends_with(".json"):
			continue
		var m := DcmmMap.load_file("res://maps/" + file)
		var thin: Array[String] = []
		for pos: Vector3i in m.cells:
			for d: String in ["east", "south", "up"]:
				if m.has_cell(pos + DcmmMap.DELTA[d]) and m.edge_on(pos, d) == null:
					thin.append("%s %s" % [pos, d])
		check(thin.is_empty(), "%s has no thin walls (%s)" % [file, ", ".join(thin)])
