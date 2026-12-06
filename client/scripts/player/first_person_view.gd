class_name FirstPersonView
extends Node3D
## First-person camera for a GridActor. Each state change becomes a motion
## segment from move_started_at to next_action_at; the camera interpolates
## through queued segments, so chained steps glide without stopping.

const EYE_HEIGHT := 0.5      ## fraction of a level above the floor
const BUMP_DEPTH := 0.08     ## how far the camera nudges into a wall

var builder: DcmmLevelBuilder
var camera: Camera3D
var torch: OmniLight3D

var _segments: Array = []    # {from_pos, to_pos, from_yaw, to_yaw, start, end, bump}
var _pos := Vector3.ZERO
var _yaw := 0.0


func _ready() -> void:
	camera = Camera3D.new()
	camera.fov = 75.0
	camera.near = 0.02
	add_child(camera)
	torch = OmniLight3D.new()
	torch.light_color = Color(1.0, 0.85, 0.65)
	torch.light_energy = 1.4
	torch.omni_range = 4.5
	torch.omni_attenuation = 1.2
	torch.position = Vector3(0, 0.05, 0)
	camera.add_child(torch)


static func yaw_for(facing: int) -> float:
	# north looks down -Z (Godot's default forward); turning right is clockwise.
	return -facing * PI / 2.0


func eye_position(cell: Vector3i) -> Vector3:
	var lh := builder.map.level_height
	return builder.cell_floor_center(cell) + Vector3(0, lh * EYE_HEIGHT, 0)


func on_actor_changed(actor: GridActor, motion: String) -> void:
	var target_pos := eye_position(actor.cell)
	var target_yaw := yaw_for(actor.facing)
	if motion == "spawn":
		_segments.clear()
		_pos = target_pos
		_yaw = target_yaw
		_apply()
		return
	var last_pos := _pos
	var last_yaw := _yaw
	if not _segments.is_empty():
		last_pos = _segments[-1].to_pos
		last_yaw = _segments[-1].to_yaw
	# Take the short way round when turning.
	target_yaw = last_yaw + wrapf(target_yaw - last_yaw, -PI, PI)
	var seg := {
		"from_pos": last_pos, "to_pos": target_pos,
		"from_yaw": last_yaw, "to_yaw": target_yaw,
		"start": actor.move_started_at, "end": actor.next_action_at,
		"bump": Vector3.ZERO,
	}
	if motion == "bump":
		seg.bump = Basis(Vector3.UP, last_yaw) * Vector3.FORWARD * BUMP_DEPTH
	_segments.append(seg)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	while not _segments.is_empty():
		var s: Dictionary = _segments[0]
		if now >= s.end:
			_pos = s.to_pos
			_yaw = s.to_yaw
			_segments.pop_front()
			continue
		var t := 0.0 if now <= s.start else float(now - s.start) / float(maxi(1, s.end - s.start))
		var eased := smoothstep(0.0, 1.0, t)
		var bump_amount := sin(t * PI)
		_apply_values(s.from_pos.lerp(s.to_pos, eased) + s.bump * bump_amount, lerpf(s.from_yaw, s.to_yaw, eased))
		return
	_apply()


func _apply() -> void:
	_apply_values(_pos, _yaw)


func _apply_values(p: Vector3, yaw: float) -> void:
	position = p
	rotation = Vector3(0, yaw, 0)
