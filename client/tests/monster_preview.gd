extends Node3D
## Shows the monster models in the crypt's first hall through the real ActorsLayer, with the
## game's lighting, and plays them through idle, move, attack, hit and die.
##
##   godot res://tests/monster_preview.tscn [-- --shots=<dir>]
##
## With --shots, saves a sheet per monster type to <dir>/<type>.png (idle, move, attack /
## hit, dying, dead) and quits.

const TYPES := ["slime", "bat", "goblin"]
const NEAR := Vector3i(3, 1, 0)
const FAR := Vector3i(4, 1, 0)

var actors: ActorsLayer
var shots := ""
var _stamp := 0
var _sheet: Image
var _shot_i := 0


func _ready() -> void:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			shots = a.trim_prefix("--shots=")
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.02, 0.02, 0.03)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.35, 0.33, 0.38)
	env.environment.ambient_light_energy = 0.6
	add_child(env)
	var builder := DcmmLevelBuilder.new()
	add_child(builder)
	builder.build(DcmmMap.load_file("res://maps/crypt.json"))
	actors = ActorsLayer.new()
	actors.builder = builder
	add_child(actors)

	var cam := Camera3D.new()
	cam.fov = 75.0
	cam.near = 0.02
	add_child(cam)
	cam.position = builder.cell_floor_center(Vector3i(2, 1, 0)) + Vector3(-0.3, 0.55, 0)
	cam.rotation = Vector3(-0.08, -PI / 2, 0)
	var torch := OmniLight3D.new()
	torch.light_color = Color(1.0, 0.85, 0.65)
	torch.light_energy = 1.4
	torch.omni_range = 4.5
	torch.omni_attenuation = 1.2
	cam.add_child(torch)
	_run()


func _run() -> void:
	for type_id: String in TYPES:
		_sheet = null
		_shot_i = 0
		_place(type_id, FAR, "spawn", 0)
		await _wait(1.0)
		await _shot()
		_place(type_id, NEAR, "step", 600)
		await _wait(0.3)
		await _shot()
		await _wait(0.6)
		_place(type_id, NEAR, "attack", 1200)
		await _wait(0.33)
		await _shot()
		await _wait(1.2)
		actors.flash("e:0")
		await _wait(0.1)
		await _shot()
		await _wait(0.8)
		actors.remove("e:0")
		await _wait(0.45)
		await _shot()
		await _wait(1.0)
		await _shot()
		if _sheet != null:
			_sheet.save_png(shots.path_join(type_id + ".png"))
		actors.clear()
	if shots != "":
		get_tree().quit()


func _place(type_id: String, cell: Vector3i, motion: String, duration: int) -> void:
	_stamp += 1
	actors.update_actor("e:0", {
		"kind": "enemy", "name": type_id.capitalize(), "cell": cell,
		"facing": DcmmMap.FACINGS.find("west"), "hp": 10, "max_hp": 10, "type_id": type_id,
		"level": 0, "duration": duration, "stamp": _stamp, "motion": motion,
	})


func _wait(secs: float) -> void:
	await get_tree().create_timer(secs).timeout


## Adds a half-size frame to the current type's 3 x 2 sheet: idle, move, attack / hit, dying, dead.
func _shot() -> void:
	if shots == "":
		return
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.resize(img.get_width() / 2, img.get_height() / 2)
	var w := img.get_width()
	var h := img.get_height()
	if _sheet == null:
		_sheet = Image.create(w * 3, h * 2, false, img.get_format())
	_sheet.blit_rect(img, Rect2i(0, 0, w, h), Vector2i((_shot_i % 3) * w, (_shot_i / 3) * h))
	_shot_i += 1
