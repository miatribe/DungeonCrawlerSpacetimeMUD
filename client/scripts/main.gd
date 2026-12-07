extends Node3D
## Local play harness: loads a DCMM map, builds it, runs its logic and lets you walk it.
## Tab cycles maps. Command-line (after `--`):
##   --map=res://maps/x.json      start on this map
##   --screenshot=path.png        save a frame shortly after load, then quit
##   --walk=FFRF                  scripted inputs before the screenshot (F/B/L/R moves, < > turns, U use)

const MAPS: Array[String] = [
	"res://maps/tutorial.json",
	"res://tests/maps/doors-levers-levels.json",
	"res://tests/maps/keep-of-echoes.json",
	"res://tests/maps/trap-gauntlet.json",
]

var map: DcmmMap
var world: LocalWorld
var events: DcmmEvents
var builder: DcmmLevelBuilder
var view: FirstPersonView
var input: PlayerInput
var hud: Label
var log_label: Label
var _log: Array = []  # {text, at}
var _map_index := 0
var _args := {}


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else ""

	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.02, 0.02, 0.03)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.35, 0.33, 0.38)
	env.environment.ambient_light_energy = 0.6
	add_child(env)

	builder = DcmmLevelBuilder.new()
	builder.name = "Level"
	add_child(builder)
	view = FirstPersonView.new()
	view.name = "View"
	view.builder = builder
	add_child(view)
	input = PlayerInput.new()
	add_child(input)

	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	hud.position = Vector2(12, 8)
	hud.add_theme_color_override("font_outline_color", Color.BLACK)
	hud.add_theme_constant_override("outline_size", 4)
	layer.add_child(hud)
	log_label = Label.new()
	log_label.anchor_left = 0.0
	log_label.anchor_right = 1.0
	log_label.anchor_top = 1.0
	log_label.anchor_bottom = 1.0
	log_label.offset_top = -140
	log_label.offset_bottom = -16
	log_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	log_label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	log_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	log_label.add_theme_color_override("font_outline_color", Color.BLACK)
	log_label.add_theme_constant_override("outline_size", 5)
	log_label.add_theme_font_size_override("font_size", 20)
	layer.add_child(log_label)

	var start_path: String = _args.get("map", MAPS[0])
	_map_index = maxi(0, MAPS.find(start_path))
	load_map(start_path)

	if _args.has("screenshot"):
		_run_capture.call_deferred()


func load_map(path: String) -> void:
	var m := DcmmMap.load_file(path)
	if m == null:
		hud.text = "Failed to load %s" % path
		return
	map = m
	builder.build(map)
	_log.clear()
	world = LocalWorld.new(map)
	world.actor_changed.connect(view.on_actor_changed)
	world.info.connect(func(text: String) -> void: show_message(text, "info"))
	world.prop_used.connect(func(p: Dictionary) -> void: builder.pulse_prop(p.id))
	var unsupported := DcmmEvents.unsupported_actions(map)
	if not unsupported.is_empty():
		show_message("Map uses unsupported actions: %s" % ", ".join(unsupported), "warn")
	events = DcmmEvents.new(world)
	events.schedule = _schedule
	events.message.connect(show_message)
	events.custom_action.connect(_on_custom_action)
	input.world = world
	world.spawn(Time.get_ticks_msec())
	events.begin()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_TAB:
		_map_index = (_map_index + 1) % MAPS.size()
		load_map(MAPS[_map_index])


func _process(_delta: float) -> void:
	if world == null:
		return
	_update_log()
	var p := world.player
	var level_name := ""
	for l in map.raw.get("levels", []):
		if int(l.z) == p.cell.z:
			level_name = l.get("name", "")
	hud.text = "%s  [Tab: next map]\n(%d, %d, %d) %s  facing %s\nWASD move/strafe  Q/E turn  Space use" % [
		map.name, p.cell.x, p.cell.y, p.cell.z, level_name, p.facing_name()]


const LOG_LINES := 4
const LOG_SECONDS := 6.0


func show_message(text: String, kind: String = "message") -> void:
	print("[%s] %s" % [kind, text])
	_log.append({"text": text, "kind": kind, "at": Time.get_ticks_msec()})
	while _log.size() > LOG_LINES:
		_log.pop_front()


func _update_log() -> void:
	var now := Time.get_ticks_msec()
	while not _log.is_empty() and now - int(_log[0].at) > LOG_SECONDS * 1000:
		_log.pop_front()
	var lines: PackedStringArray = []
	for entry: Dictionary in _log:
		lines.append(entry.text)
	log_label.text = "
".join(lines)


func _schedule(fn: Callable, ms: int) -> void:
	var w := world
	get_tree().create_timer(ms / 1000.0).timeout.connect(func() -> void:
		if world == w:  # drop timers from a map we've since left
			fn.call())


## Custom actions the client understands. Shared maps run these on the server.
func _on_custom_action(id: String, params: Dictionary) -> void:
	match id:
		"completeTutorial":
			# Milestone 3: call the CompleteTutorial reducer, then load the hub.
			show_message("Tutorial complete! (The hub opens up in milestone 3.)", "custom")
		_:
			show_message("[%s] %s" % [id, params], "custom")


func _run_capture() -> void:
	var walk: String = _args.get("walk", "")
	for c in walk:
		await get_tree().create_timer(0.05).timeout
		var now := Time.get_ticks_msec()
		# Wait for the action window so every scripted input lands.
		while not MoveRules.can_act(now, world.player.next_action_at):
			await get_tree().process_frame
			now = Time.get_ticks_msec()
		PlayerInput.scripted(world, c, now)
	await get_tree().create_timer(0.8).timeout
	var img := get_viewport().get_texture().get_image()
	img.save_png(_args.screenshot)
	print("saved %s at %s facing %s" % [_args.screenshot, world.player.cell, world.player.facing_name()])
	get_tree().quit()
