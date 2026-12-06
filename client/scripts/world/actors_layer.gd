class_name ActorsLayer
extends Node3D
## Draws other players and enemies on the current map. Each row change with new timing is a
## motion segment that lasts the row's duration and starts after the previous one ends (the
## same chaining as FirstPersonView, so no clock sync). Placeholder bodies until there are
## models: a colored box per type with a name and HP label. Actors sharing a cell spread out.

const BODY := {
	"player": {"color": Color(0.35, 0.6, 0.95), "size": Vector3(0.32, 0.62, 0.22)},
	"rat": {"color": Color(0.55, 0.45, 0.38), "size": Vector3(0.3, 0.16, 0.42)},
	"bat": {"color": Color(0.3, 0.22, 0.35), "size": Vector3(0.42, 0.12, 0.2), "hover": 0.45},
	"skeleton": {"color": Color(0.88, 0.86, 0.78), "size": Vector3(0.3, 0.7, 0.2)},
	"goblin": {"color": Color(0.35, 0.6, 0.25), "size": Vector3(0.3, 0.5, 0.24)},
	"ghoul": {"color": Color(0.45, 0.55, 0.5), "size": Vector3(0.4, 0.75, 0.3)},
}
const SPREAD := 0.22

var builder: DcmmLevelBuilder
var _actors: Dictionary = {}   # key -> Actor


class Actor:
	var key := ""
	var root: Node3D
	var body: MeshInstance3D
	var label: Label3D
	var material: StandardMaterial3D
	var info: Dictionary = {}
	var cell := Vector3i.ZERO
	var segments: Array = []     # {from, to, from_yaw, to_yaw, start, end, lunge}
	var pos := Vector3.ZERO
	var yaw := 0.0
	var flash_until := 0
	var hover := 0.0
	var height := 0.0


func clear() -> void:
	for key: String in _actors.keys():
		remove(key)


func has_actor(key: String) -> bool:
	return _actors.has(key)


func actor_cell(key: String) -> Variant:
	var a: Actor = _actors.get(key)
	return a.cell if a != null else null


func update_actor(key: String, info: Dictionary) -> void:
	var a: Actor = _actors.get(key)
	var cell: Vector3i = info.cell
	var target := _cell_pos(cell)
	var target_yaw := FirstPersonView.yaw_for(int(info.facing))
	if a == null:
		a = _make(key, info)
		a.cell = cell
		a.pos = target
		a.yaw = target_yaw
		a.info = info
		_actors[key] = a
		_refresh_label(a)
		return
	var new_motion: bool = info.stamp != a.info.get("stamp")
	var old_hp := int(a.info.get("hp", 0))
	a.info = info
	_refresh_label(a)
	if int(info.hp) < old_hp:
		flash(key)
	if not new_motion and cell == a.cell:
		return
	var now := Time.get_ticks_msec()
	var last_pos := a.pos
	var last_yaw := a.yaw
	var last_end := now
	if not a.segments.is_empty():
		last_pos = a.segments[-1].to
		last_yaw = a.segments[-1].to_yaw
		last_end = a.segments[-1].end
	var start := maxi(now, last_end)
	if start - now > 600:
		# Far behind (a burst of updates): drop the queue and catch up.
		a.segments.clear()
		start = now
		last_pos = a.pos
		last_yaw = a.yaw
	target_yaw = last_yaw + wrapf(target_yaw - last_yaw, -PI, PI)
	var duration := clampi(int(info.duration), 0, 3000)
	if info.motion in ["teleport", "spawn", "mapchange", "death"]:
		duration = 0
	var lunge := Vector3.ZERO
	if info.motion == "attack":
		lunge = Basis(Vector3.UP, target_yaw) * Vector3.FORWARD * 0.25
	a.segments.append({"from": last_pos, "to": target, "from_yaw": last_yaw, "to_yaw": target_yaw,
		"start": start, "end": start + duration, "lunge": lunge})
	a.cell = cell


func remove(key: String) -> void:
	var a: Actor = _actors.get(key)
	if a == null:
		return
	a.root.queue_free()
	_actors.erase(key)


func flash(key: String) -> void:
	var a: Actor = _actors.get(key)
	if a != null:
		a.flash_until = Time.get_ticks_msec() + 220


## A rising damage number over an actor (or at a cell if the actor is gone).
func float_text(key: String, text: String, color: Color) -> void:
	var a: Actor = _actors.get(key)
	if a == null:
		return
	var l := Label3D.new()
	l.text = text
	l.modulate = color
	l.outline_size = 8
	l.font_size = 48
	l.pixel_size = 0.004
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	add_child(l)
	l.global_position = a.root.global_position + Vector3(0, 0.75, 0)
	var t := create_tween()
	t.tween_property(l, "position:y", l.position.y + 0.4, 0.9)
	t.parallel().tween_property(l, "modulate:a", 0.0, 0.9)
	t.tween_callback(l.queue_free)


func _make(key: String, info: Dictionary) -> Actor:
	var a := Actor.new()
	a.key = key
	var spec: Dictionary = BODY.get(info.type_id, BODY.player if info.kind == "player" else BODY.rat)
	a.root = Node3D.new()
	a.root.name = key.replace(":", "_")
	add_child(a.root)
	a.material = StandardMaterial3D.new()
	a.material.albedo_color = spec.color
	var mesh := BoxMesh.new()
	mesh.size = spec.size
	a.body = MeshInstance3D.new()
	a.body.mesh = mesh
	a.body.material_override = a.material
	a.hover = float(spec.get("hover", 0.0))
	a.height = (spec.size as Vector3).y
	a.body.position = Vector3(0, spec.size.y / 2.0 + a.hover, 0)
	a.root.add_child(a.body)
	# A nose so facing reads.
	var nose := MeshInstance3D.new()
	var nm := BoxMesh.new()
	nm.size = Vector3(0.08, 0.08, 0.1)
	nose.mesh = nm
	nose.material_override = a.material
	nose.position = Vector3(0, spec.size.y * 0.75 + a.hover, -spec.size.z / 2.0 - 0.05)
	a.root.add_child(nose)
	a.label = Label3D.new()
	a.label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	a.label.pixel_size = 0.0012
	a.label.font_size = 36
	a.label.fixed_size = false
	a.label.outline_size = 8
	a.label.position = Vector3(0, spec.size.y + a.hover + 0.14, 0)
	a.root.add_child(a.label)
	return a


func _refresh_label(a: Actor) -> void:
	var i := a.info
	var lvl := " (%d)" % int(i.level) if int(i.get("level", 0)) > 0 else ""
	a.label.text = "%s%s\n%d/%d" % [i.name, lvl, int(i.hp), int(i.max_hp)]
	var frac := clampf(float(i.hp) / maxf(1.0, float(i.max_hp)), 0.0, 1.0)
	a.label.modulate = Color(0.6, 0.85, 1.0) if i.kind == "player" else Color(1.0, lerpf(0.3, 1.0, frac), lerpf(0.3, 0.8, frac))


func _cell_pos(cell: Vector3i) -> Vector3:
	return builder.cell_floor_center(cell)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	# Spread actors that end up on the same cell.
	var by_cell := {}
	for a: Actor in _actors.values():
		if not by_cell.has(a.cell):
			by_cell[a.cell] = []
		by_cell[a.cell].append(a)
	for a: Actor in _actors.values():
		var p := a.pos
		var y := a.yaw
		var extra := Vector3.ZERO
		while not a.segments.is_empty():
			var s: Dictionary = a.segments[0]
			if now >= s.end:
				a.pos = s.to
				a.yaw = s.to_yaw
				a.segments.pop_front()
				p = a.pos
				y = a.yaw
				continue
			var t := 0.0 if now <= s.start else float(now - s.start) / float(maxi(1, s.end - s.start))
			var eased := smoothstep(0.0, 1.0, t)
			p = (s.from as Vector3).lerp(s.to, eased)
			y = lerpf(s.from_yaw, s.to_yaw, eased)
			extra = (s.lunge as Vector3) * sin(t * PI)
			break
		var group: Array = by_cell[a.cell]
		var offset := Vector3.ZERO
		if group.size() > 1:
			var i := group.find(a)
			var ang := TAU * float(i) / float(group.size())
			offset = Vector3(cos(ang), 0, sin(ang)) * SPREAD
		a.root.position = p + offset + extra
		a.root.rotation = Vector3(0, y, 0)
		if a.hover > 0.0:
			a.body.position.y = a.height / 2.0 + a.hover + sin(now / 180.0) * 0.04
		var flashing := now < a.flash_until
		a.material.emission_enabled = flashing
		if flashing:
			a.material.emission = Color(1, 0.15, 0.1)
			a.material.emission_energy_multiplier = 1.5
