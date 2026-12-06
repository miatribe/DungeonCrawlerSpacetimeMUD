class_name DcmmMap
extends RefCounted
## A DCMM runtime map ("dcmm-map", schema v1) plus its live edge and prop state.
##
## Pure data and rules, no nodes: the level builder, the player controller and
## (later) the tutorial event interpreter all read from this. Grid coordinates
## follow DCMM: x east, y south, z up. See docs/dcmm-export-format.md.

signal edge_state_changed(edge: Dictionary)
signal prop_state_changed(prop: Dictionary)
signal surface_changed(pos: Vector3i, side: String)

const SUPPORTED_SCHEMA := 1
const FACINGS: Array[String] = ["north", "east", "south", "west"]
const DELTA := {
	"north": Vector3i(0, -1, 0),
	"south": Vector3i(0, 1, 0),
	"east": Vector3i(1, 0, 0),
	"west": Vector3i(-1, 0, 0),
	"up": Vector3i(0, 0, 1),
	"down": Vector3i(0, 0, -1),
}
const OPPOSITE := {
	"north": "south", "south": "north",
	"east": "west", "west": "east",
	"up": "down", "down": "up",
}

var raw: Dictionary
var id: String
var name: String
var cell_size := 1.0
var level_height := 1.0
var start_cell := Vector3i.ZERO
var start_facing := "north"

var cells: Dictionary = {}          # Vector3i -> cell dict
var edges: Array = []               # edge dicts; "state" is the live state
var props: Array = []               # prop dicts; "state" is the live state
var materials: Dictionary = {}
var connection_types: Dictionary = {}
var prop_types: Dictionary = {}
var events: Dictionary = {}
var flags: Dictionary = {}

var _edge_by_side: Dictionary = {}  # "x,y,z:dir" -> edge, registered from both ends
var _edge_by_id: Dictionary = {}
var _prop_by_id: Dictionary = {}
var _props_by_cell: Dictionary = {} # Vector3i -> Array of props


## Loads and validates a map file. Returns null and pushes an error on failure.
static func load_file(path: String) -> DcmmMap:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		push_error("DcmmMap: cannot read %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return null
	var result: Variant = parse(text)
	if result is String:
		push_error("DcmmMap: %s: %s" % [path, result])
		return null
	return result


## Returns a DcmmMap, or an error message String.
static func parse(text: String) -> Variant:
	var data: Variant = JSON.parse_string(text)
	if not data is Dictionary:
		return "not a JSON object"
	if data.get("format") != "dcmm-map":
		return "format is not dcmm-map"
	if int(data.get("schemaVersion", -1)) != SUPPORTED_SCHEMA:
		return "unsupported schemaVersion %s" % data.get("schemaVersion")
	var m := DcmmMap.new()
	var err := m._init_from(data)
	return m if err.is_empty() else err


static func pos_of(d: Variant) -> Vector3i:
	return Vector3i(int(d.x), int(d.y), int(d.z))


static func side_key(pos: Vector3i, dir: String) -> String:
	return "%d,%d,%d:%s" % [pos.x, pos.y, pos.z, dir]


static func facing_index(facing: String) -> int:
	return FACINGS.find(facing)


func _init_from(data: Dictionary) -> String:
	raw = data
	var m: Dictionary = data.get("map", {})
	id = m.get("id", "")
	name = m.get("name", id)
	cell_size = float(m.get("cellSize", 1.0))
	level_height = float(m.get("levelHeight", 1.0))
	materials = data.get("materials", {})
	connection_types = data.get("connectionTypes", {})
	prop_types = data.get("propTypes", {})
	events = data.get("events", {})
	flags = data.get("flags", {})

	for c in data.get("cells", []):
		cells[pos_of(c.pos)] = c

	for e in data.get("edges", []):
		var t: String = e.get("type", "")
		if not connection_types.has(t):
			return "edge uses unknown connection type '%s'" % t
		if not connection_types[t].get("states", {}).has(e.get("state")):
			return "edge of type '%s' has unknown state '%s'" % [t, e.get("state")]
		var from := pos_of(e.from)
		var dir: String = e.dir
		if not dir in ["east", "south", "up"]:
			return "edge dir '%s' is not canonical" % dir
		e["_key"] = side_key(from, dir)
		e["_from"] = from
		e["_to"] = from + DELTA[dir]
		_edge_by_side[side_key(from, dir)] = e
		_edge_by_side[side_key(from + DELTA[dir], OPPOSITE[dir])] = e
		if e.has("id"):
			_edge_by_id[e.id] = e
		edges.append(e)

	for p in data.get("props", []):
		var cell := pos_of(p.cell)
		p["_cell"] = cell
		props.append(p)
		_prop_by_id[p.id] = p
		if not _props_by_cell.has(cell):
			_props_by_cell[cell] = []
		_props_by_cell[cell].append(p)

	var start: Dictionary = m.get("start", {})
	if start.is_empty():
		return "map has no start"
	start_cell = pos_of(start.cell)
	start_facing = start.get("facing", "north")
	if not cells.has(start_cell):
		return "start cell %s is not an open cell" % start_cell
	return ""


# --- Queries -----------------------------------------------------------------

func has_cell(pos: Vector3i) -> bool:
	return cells.has(pos)


## The edge on `dir` side of `pos`, or null (a wall or solid slab).
func edge_on(pos: Vector3i, dir: String) -> Variant:
	return _edge_by_side.get(side_key(pos, dir))


## The edge with canonical key "x,y,z:dir" (the server's EdgeState.key), or null.
func edge_by_key(key: String) -> Variant:
	return _edge_by_side.get(key)


func edge_by_id(edge_id: String) -> Variant:
	return _edge_by_id.get(edge_id)


func prop_by_id(prop_id: String) -> Variant:
	return _prop_by_id.get(prop_id)


func props_in(pos: Vector3i) -> Array:
	return _props_by_cell.get(pos, [])


func connection_type(edge: Dictionary) -> Dictionary:
	return connection_types.get(edge.type, {})


func edge_kind(edge: Dictionary) -> String:
	return connection_type(edge).get("kind", "custom")


func state_def(edge: Dictionary) -> Dictionary:
	return connection_type(edge).get("states", {}).get(edge.state, {})


func is_passable(edge: Dictionary) -> bool:
	return bool(state_def(edge).get("passable", false))


func blocks_sight(edge: Dictionary) -> bool:
	return bool(state_def(edge).get("blocksSight", true))


## The movement rule shared with the server: an edge in that direction whose
## current state is passable, with an open cell on the far side.
func can_move(pos: Vector3i, dir: String) -> bool:
	var e: Variant = edge_on(pos, dir)
	return e != null and is_passable(e) and has_cell(pos + DELTA[dir])


## True when standing in `pos` would make you fall: a passable vertical edge
## going down that isn't a ladder, with a cell below.
func falls_from(pos: Vector3i) -> bool:
	var e: Variant = edge_on(pos, "down")
	return e != null and is_passable(e) and edge_kind(e) != "ladder" and has_cell(pos + DELTA.down)


## The ladder edge from `pos` going `dir` ("up" or "down"), if it is passable.
func ladder_on(pos: Vector3i, dir: String) -> Variant:
	var e: Variant = edge_on(pos, dir)
	if e != null and edge_kind(e) == "ladder" and is_passable(e) and has_cell(pos + DELTA[dir]):
		return e
	return null


# --- Mutation ----------------------------------------------------------------

func set_edge_state(edge: Dictionary, state: String) -> void:
	if edge.state == state:
		return
	if not connection_type(edge).get("states", {}).has(state):
		push_warning("DcmmMap: edge %s has no state '%s'" % [edge._key, state])
		return
	edge.state = state
	edge_state_changed.emit(edge)


func set_surface(pos: Vector3i, side: String, material: String) -> void:
	var c: Variant = cells.get(pos)
	if c == null:
		push_warning("DcmmMap: setSurface on missing cell %s" % pos)
		return
	if not c.has("surfaces"):
		c["surfaces"] = {}
	c.surfaces[side] = material
	surface_changed.emit(pos, side)


func set_prop_state(prop: Dictionary, state: String) -> void:
	if prop.state == state:
		return
	prop.state = state
	prop_state_changed.emit(prop)
