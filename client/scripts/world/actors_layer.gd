class_name ActorsLayer
extends Node3D
## Draws other players and enemies on the current map. Each row change with new timing is a
## motion segment that lasts the row's duration and starts after the previous one ends (the
## same chaining as FirstPersonView, so no clock sync). Actors sharing a cell spread out.
##
## Enemies use the animated monster models (built by tools/monsters): LOOKS picks a model, a
## tint for its "Body" materials and a size per enemy type. The models play idle, move (while
## a step segment runs), attack, hit (on damage) and die (when the enemy row goes away).
## Players and types without a look are colored boxes with a nose.

const MODELS := {
	"slime": preload("res://assets/monsters/slime.glb"),
	"bat": preload("res://assets/monsters/bat.glb"),
	"goblin": preload("res://assets/monsters/goblin.glb"),
}
## Height of each model's head at scale 1, for the name label.
const MODEL_HEIGHT := {"slime": 0.3, "bat": 0.6, "goblin": 0.64}
## Enemy type -> model, tint and scale. A new enemy type is one line here.
const LOOKS := {
	"slime": {"model": "slime", "tint": Color(0.4, 0.85, 0.3), "scale": 1.0},
	"bat": {"model": "bat", "tint": Color(0.42, 0.33, 0.48), "scale": 1.0},
	"goblin": {"model": "goblin", "tint": Color(0.45, 0.68, 0.28), "scale": 1.0},
}
## Boxes for players and unknown types.
const BODY := {
	"player": {"color": Color(0.35, 0.6, 0.95), "size": Vector3(0.32, 0.62, 0.22)},
	"default": {"color": Color(0.6, 0.3, 0.6), "size": Vector3(0.3, 0.4, 0.3)},
}
const SPREAD := 0.22
const DEATH_LINGER := 1.5   ## seconds a body stays after its die animation

var builder: DcmmLevelBuilder
var _actors: Dictionary = {}   # key -> Actor
var _dying: Array[Node3D] = []


class Actor:
	var key := ""
	var root: Node3D
	var body: MeshInstance3D       # box actors only
	var anim: AnimationPlayer      # model actors only
	var playing := ""              # current model animation
	var tinted: Array[BaseMaterial3D] = []   # materials the hit flash lights up
	var flashing := false
	var label: Label3D
	var info: Dictionary = {}
	var cell := Vector3i.ZERO
	var segments: Array = []     # {from, to, from_yaw, to_yaw, start, end, lunge, anim, started}
	var pos := Vector3.ZERO
	var yaw := 0.0
	var flash_until := 0
	var hover := 0.0
	var height := 0.0


func clear() -> void:
	for a: Actor in _actors.values():
		a.root.queue_free()
	_actors.clear()
	for n: Node3D in _dying:
		if is_instance_valid(n):
			n.queue_free()
	_dying.clear()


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
	var seg_anim := ""
	if info.motion == "attack":
		seg_anim = "attack"
		if a.anim == null:
			lunge = Basis(Vector3.UP, target_yaw) * Vector3.FORWARD * 0.25
	elif duration > 0 and not last_pos.is_equal_approx(target):
		seg_anim = "move"
	a.segments.append({"from": last_pos, "to": target, "from_yaw": last_yaw, "to_yaw": target_yaw,
		"start": start, "end": start + duration, "lunge": lunge, "anim": seg_anim, "started": false})
	a.cell = cell


## An enemy with a model plays its death and lingers a moment; anything else goes at once.
func remove(key: String) -> void:
	var a: Actor = _actors.get(key)
	if a == null:
		return
	_actors.erase(key)
	if a.anim == null or not a.anim.has_animation("die"):
		a.root.queue_free()
		return
	a.label.visible = false
	a.anim.play("die", 0.08)
	_set_flash(a, false)
	_dying.append(a.root)
	# Bound to the body, so clear() freeing it first also stops this.
	var t := a.root.create_tween()
	t.tween_interval(a.anim.get_animation("die").length + DEATH_LINGER)
	t.tween_property(a.root, "position:y", a.root.position.y - 0.35, 0.8)
	t.tween_callback(func() -> void:
		_dying.erase(a.root)
		a.root.queue_free())


func flash(key: String) -> void:
	var a: Actor = _actors.get(key)
	if a == null:
		return
	a.flash_until = Time.get_ticks_msec() + 220
	if a.anim != null and a.playing != "attack":
		_play(a, "hit")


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
	l.global_position = a.root.global_position + Vector3(0, maxf(0.75, a.height + 0.25), 0)
	var t := create_tween()
	t.tween_property(l, "position:y", l.position.y + 0.4, 0.9)
	t.parallel().tween_property(l, "modulate:a", 0.0, 0.9)
	t.tween_callback(l.queue_free)


func _make(key: String, info: Dictionary) -> Actor:
	var a := Actor.new()
	a.key = key
	a.root = Node3D.new()
	a.root.name = key.replace(":", "_")
	add_child(a.root)
	if info.kind == "enemy" and LOOKS.has(info.type_id):
		_make_model(a, LOOKS[info.type_id])
	else:
		_make_box(a, BODY.player if info.kind == "player" else BODY.default)
	a.label = Label3D.new()
	a.label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	a.label.pixel_size = 0.0012
	a.label.font_size = 36
	a.label.fixed_size = false
	a.label.outline_size = 8
	a.label.position = Vector3(0, a.height + a.hover + 0.14, 0)
	a.root.add_child(a.label)
	return a


func _make_model(a: Actor, look: Dictionary) -> void:
	var model: Node3D = (MODELS[look.model] as PackedScene).instantiate()
	var s := float(look.scale)
	model.scale = Vector3.ONE * s
	a.root.add_child(model)
	a.height = float(MODEL_HEIGHT[look.model]) * s
	a.anim = model.get_node("AnimationPlayer")
	for n: String in ["idle", "move"]:
		a.anim.get_animation(n).loop_mode = Animation.LOOP_LINEAR
	var tint: Color = look.tint
	for node: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		for i in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(i) as BaseMaterial3D
			if m == null:
				continue
			var c: Color
			match m.resource_name:
				"Body":
					c = tint
				"BodyDark":
					c = tint.darkened(0.45)
				"BodyLight":
					c = tint.lightened(0.35)
				_:
					continue
			var dup := m.duplicate() as BaseMaterial3D
			dup.albedo_color = c
			mi.set_surface_override_material(i, dup)
			a.tinted.append(dup)
	_play(a, "idle")
	# Start idle at a random point so a group doesn't breathe in step.
	a.anim.seek(randf() * a.anim.current_animation_length, true)


func _make_box(a: Actor, spec: Dictionary) -> void:
	var material := StandardMaterial3D.new()
	material.albedo_color = spec.color
	a.tinted.append(material)
	var mesh := BoxMesh.new()
	mesh.size = spec.size
	a.body = MeshInstance3D.new()
	a.body.mesh = mesh
	a.body.material_override = material
	a.hover = float(spec.get("hover", 0.0))
	a.height = (spec.size as Vector3).y
	a.body.position = Vector3(0, spec.size.y / 2.0 + a.hover, 0)
	a.root.add_child(a.body)
	# A nose so facing reads.
	var nose := MeshInstance3D.new()
	var nm := BoxMesh.new()
	nm.size = Vector3(0.08, 0.08, 0.1)
	nose.mesh = nm
	nose.material_override = material
	nose.position = Vector3(0, spec.size.y * 0.75 + a.hover, -spec.size.z / 2.0 - 0.05)
	a.root.add_child(nose)


func _play(a: Actor, anim_name: String, speed := 1.0) -> void:
	if a.anim == null:
		return
	a.anim.play(anim_name, 0.12, speed)
	a.playing = anim_name


func _set_flash(a: Actor, on: bool) -> void:
	if a.flashing == on:
		return
	a.flashing = on
	for m: BaseMaterial3D in a.tinted:
		m.emission_enabled = on
		if on:
			m.emission = Color(1, 0.15, 0.1)
			m.emission_energy_multiplier = 1.5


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
		var moving := false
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
			if now >= s.start:
				moving = s.anim == "move"
				if not s.started:
					s.started = true
					_start_segment_anim(a, s)
			break
		if a.anim != null:
			if a.playing == "move" and not moving:
				_play(a, "idle")
			elif a.playing in ["attack", "hit"] and not a.anim.is_playing():
				_play(a, "idle")
		var group: Array = by_cell[a.cell]
		var offset := Vector3.ZERO
		if group.size() > 1:
			var i := group.find(a)
			var ang := TAU * float(i) / float(group.size())
			offset = Vector3(cos(ang), 0, sin(ang)) * SPREAD
		a.root.position = p + offset + extra
		a.root.rotation = Vector3(0, y, 0)
		if a.hover > 0.0 and a.body != null:
			a.body.position.y = a.height / 2.0 + a.hover + sin(now / 180.0) * 0.04
		_set_flash(a, now < a.flash_until)


## Fit the segment's animation to its duration: one walk cycle per step, and an attack that
## is never slower than its swing.
func _start_segment_anim(a: Actor, s: Dictionary) -> void:
	if a.anim == null or s.anim == "":
		return
	var secs := maxf(0.05, float(s.end - s.start) / 1000.0)
	var length := a.anim.get_animation(s.anim).length
	if s.anim == "move":
		_play(a, "move", clampf(length / secs, 0.5, 3.0))
	else:
		_play(a, "attack", clampf(length / secs, 1.0, 3.0))
