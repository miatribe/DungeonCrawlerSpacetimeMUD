class_name DcmmEvents
extends RefCounted
## GDScript event interpreter for DCMM map logic (conditions + actions), used
## for the client-only tutorial. Semantics follow DCMM's reference runtime
## (src/core/logic/runtime.ts). The C# interpreter for shared maps must support
## the same action set; anything outside SUPPORTED_ACTIONS is logged and skipped.

signal message(text: String, kind: String)  ## kind: "message", "info" or "warn"
signal custom_action(id: String, params: Dictionary)

const MAX_DEPTH := 32
const SUPPORTED_ACTIONS: Array[String] = [
	"setFlag", "addFlag", "setPropState", "setConnectionState", "toggleConnectionState",
	"showMessage", "teleport", "runEvent", "setSurface", "custom",
]

var map: DcmmMap
var world: LocalWorld
var flags: Dictionary = {}
var fired: Dictionary = {}           ## event id / inline once-key -> true
## Callable(fn: Callable, ms: int) for runEvent delays. Tests pass their own.
var schedule: Callable
## Callable(id: String, params: Dictionary) -> bool for custom conditions (default true).
var custom_condition: Callable

var _depth := 0


func _init(w: LocalWorld) -> void:
	world = w
	map = w.map
	for flag_name: String in map.flags:
		flags[flag_name] = _normalize(map.flags[flag_name].get("initial"))
	world.cell_exited.connect(_on_cell_exited)
	world.cell_entered.connect(_on_cell_entered)
	world.trigger_fired.connect(_on_trigger)


## Lists actions in the map that this interpreter can't run (for import checks).
static func unsupported_actions(m: DcmmMap) -> Array[String]:
	var found: Array[String] = []
	var visit := func(action: Dictionary) -> void:
		var t: String = action.get("type", "")
		if not t in SUPPORTED_ACTIONS and not t in found:
			found.append(t)
	for ev: Dictionary in _all_events(m):
		for a: Dictionary in ev.get("actions", []) + ev.get("else", []):
			visit.call(a)
	return found


static func _all_events(m: DcmmMap) -> Array:
	var out: Array = m.events.values()
	var refs: Array = [m.raw.get("map", {}).get("onLoad")]
	for c: Dictionary in m.cells.values():
		refs.append(c.get("onEnter"))
		refs.append(c.get("onExit"))
	for e: Dictionary in m.edges:
		refs.append(e.get("onUse"))
		refs.append(e.get("onBump"))
	for p: Dictionary in m.props:
		refs.append(p.get("onUse"))
	for r: Variant in refs:
		if r is Dictionary:
			out.append(r)
	return out


## Runs map onLoad, then the start cell's onEnter. Call once after spawn.
func begin() -> void:
	var on_load: Variant = map.raw.get("map", {}).get("onLoad")
	if on_load != null:
		run(on_load, "map:onLoad")
	_on_cell_entered(world.player, world.player.cell)


# --- Triggers ----------------------------------------------------------------

func _on_cell_exited(_a: GridActor, cell: Vector3i) -> void:
	var c: Dictionary = map.cells.get(cell, {})
	if c.has("onExit"):
		run(c.onExit, "cell:%s:onExit" % _key(cell))


func _on_cell_entered(_a: GridActor, cell: Vector3i) -> void:
	var c: Dictionary = map.cells.get(cell, {})
	if c.has("onEnter"):
		run(c.onEnter, "cell:%s:onEnter" % _key(cell))


func _on_trigger(_a: GridActor, kind: String, target: Dictionary, trigger: String) -> void:
	var source: String = target.get("id", "") if kind == "prop" else target._key
	run(target[trigger], "%s:%s:%s" % [kind, source, trigger])


static func _key(p: Vector3i) -> String:
	return "%d,%d,%d" % [p.x, p.y, p.z]


# --- Events ------------------------------------------------------------------

## Runs an event id or inline event. `key` identifies an inline event for `once`.
func run(ref: Variant, key := "") -> void:
	var ev: Variant = map.events.get(ref) if ref is String else ref
	if not ev is Dictionary:
		_warn("Missing event \"%s\"" % ref)
		return
	var once_key: String = ref if ref is String else key
	var once: bool = ev.get("once", false)
	if once and once_key != "" and fired.has(once_key):
		return
	if _depth > MAX_DEPTH:
		_warn("Event chain too deep (runEvent loop?), stopped.")
		return
	_depth += 1
	var ok := true
	for c: Dictionary in ev.get("conditions", []):
		if not check(c):
			ok = false
			break
	if ok and once_key != "" and (once or ref is String):
		fired[once_key] = true
	for a: Dictionary in (ev.get("actions", []) if ok else ev.get("else", [])):
		_act(a)
	_depth -= 1


func check(c: Dictionary) -> bool:
	match c.get("type", ""):
		"state":
			return _target_state(c.target) == c.equals
		"flag":
			return _compare(flags.get(c.name), c.get("op", "=="), _normalize(c.get("value")))
		"playerAt":
			var p := world.player
			return p.cell == DcmmMap.pos_of(c.pos) and (not c.has("facing") or c.facing == p.facing_name())
		"playerFacing":
			return world.player.facing_name() == c.facing
		"eventFired":
			return fired.has(c.event)
		"any":
			for s: Dictionary in c.conditions:
				if check(s):
					return true
			return false
		"not":
			for s: Dictionary in c.conditions:
				if check(s):
					return false
			return true
		"custom":
			if custom_condition.is_valid():
				return custom_condition.call(c.custom, c.get("params", {}))
			return true
	_warn("Unknown condition type \"%s\"" % c.get("type"))
	return false


func _compare(v: Variant, op: String, value: Variant) -> bool:
	var numeric := (v is int or v is float) and (value is int or value is float)
	match op:
		"==": return typeof(v) == typeof(value) and v == value
		"!=": return not (typeof(v) == typeof(value) and v == value)
		">": return numeric and v > value
		"<": return numeric and v < value
		">=": return numeric and v >= value
		"<=": return numeric and v <= value
	return false


## JSON numbers arrive as floats; whole ones become ints so int flags stay ints.
static func _normalize(v: Variant) -> Variant:
	if v is float and is_equal_approx(v, roundf(v)) and absf(v) < 9.0e15:
		return int(v)
	return v


func _target_edge(t: Dictionary) -> Variant:
	match t.get("kind", ""):
		"edge": return map.edge_by_id(t.id)
		"edgeAt": return map.edge_on(DcmmMap.pos_of(t.cell), t.dir)
	return null


func _target_state(t: Dictionary) -> Variant:
	if t.get("kind") == "prop":
		var p: Variant = map.prop_by_id(t.id)
		return p.state if p != null else null
	var e: Variant = _target_edge(t)
	return e.state if e != null else null


func _act(a: Dictionary) -> void:
	match a.get("type", ""):
		"setConnectionState":
			var e: Variant = _target_edge(a.target)
			if e != null:
				map.set_edge_state(e, a.state)
			else:
				_warn("setConnectionState: target not found")
		"toggleConnectionState":
			var e: Variant = _target_edge(a.target)
			if e == null:
				_warn("toggleConnectionState: target not found")
				return
			var states: Array = a.states
			map.set_edge_state(e, states[1] if e.state == states[0] else states[0])
		"setPropState":
			var p: Variant = map.prop_by_id(a.target.get("id", "")) if a.target.get("kind") == "prop" else null
			if p != null:
				map.set_prop_state(p, a.state)
			else:
				_warn("setPropState: target not found")
		"setFlag":
			flags[a.name] = _normalize(a.value)
		"addFlag":
			var cur: Variant = flags.get(a.name, 0)
			flags[a.name] = _normalize((cur if cur is int or cur is float else 0) + _normalize(a.amount))
		"teleport":
			var to := DcmmMap.pos_of(a.to)
			if not map.has_cell(to):
				_warn("teleport: no cell there")
				return
			world.teleport(to, a.get("facing", ""))
		"showMessage":
			message.emit(a.text, "message")
		"runEvent":
			var delay := int(a.get("delayMs", 0))
			if delay > 0:
				var event_id: String = a.event
				var later := func() -> void: run(event_id)
				if schedule.is_valid():
					schedule.call(later, delay)
				else:
					_warn("runEvent: no scheduler for delayed events")
			else:
				run(a.event)
		"setSurface":
			map.set_surface(DcmmMap.pos_of(a.cell), a.side, a.material)
		"custom":
			custom_action.emit(a.custom, a.get("params", {}))
		_:
			_warn("Unsupported action \"%s\"" % a.get("type"))


func _warn(text: String) -> void:
	push_warning("DcmmEvents: " + text)
	message.emit(text, "warn")
