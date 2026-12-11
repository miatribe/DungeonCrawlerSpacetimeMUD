extends Node3D
## The game: log in -> pick a name (a new character gets a login code) -> the solo tutorial (client-only) -> shared maps on the
## server (hub, dungeons), with chat, combat and map transitions. The local map harness is
## still scenes/main.tscn.
##
## Command line (after `--`):
##   --server=URL --db=NAME     override config/online.json
##   --account=user://file      log in at once with the token kept in that file (a new
##                              character if it doesn't exist), e.g. one per test bot
##   --code=12345678            log in with a login code (saved to --account's file)
##   --name=Name                answer the name prompt
##   --tutorial-walk=FFRU       scripted inputs in the tutorial (F/B/L/R, < >, U use, X attack)
##   --walk=FFRU                scripted inputs once on a shared map
##   --screenshot=path.png      save a frame after the walk, then quit

const TUTORIAL_MAP := "res://maps/tutorial.json"

var builder: DcmmLevelBuilder
var view: FirstPersonView
var actors: ActorsLayer
var input: PlayerInput
var ui: GameUi

var map: DcmmMap
var world: GameWorld
var events: DcmmEvents           ## tutorial only
var mode := "login"              ## login, name, tutorial, entering, online, offline
var _args := {}
var _entering_map := 0
var _walk_done := false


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
	builder.destination_name = Net.map_name_of
	add_child(builder)
	view = FirstPersonView.new()
	view.name = "View"
	view.builder = builder
	add_child(view)
	actors = ActorsLayer.new()
	actors.name = "Actors"
	actors.builder = builder
	add_child(actors)
	input = PlayerInput.new()
	add_child(input)

	ui = GameUi.new()
	add_child(ui)
	ui.continue_pressed.connect(func() -> void: Net.connect_saved())
	ui.new_account_pressed.connect(_on_new_account)
	ui.code_submitted.connect(_on_code_submitted)
	ui.offline_pressed.connect(_start_offline_tutorial)
	ui.name_submitted.connect(_on_name_submitted)
	ui.chat_submitted.connect(_on_chat_submitted)
	ui.typing_changed.connect(func(typing: bool) -> void: input.enabled = not typing and not ui.is_code_shown())
	ui.code_saved.connect(func() -> void: input.enabled = true)

	Net.status_changed.connect(func(t: String) -> void:
		if mode in ["login", "entering"] and t != "":
			ui.set_login_status(t))
	Net.session_started.connect(_on_session_started)
	Net.session_lost.connect(_on_session_lost)
	Net.own_player_changed.connect(_on_own_player)
	Net.server_message.connect(func(text: String, kind: String) -> void: ui.show_message(text, kind))
	Net.chat_received.connect(func(r: DungeonChatMessage) -> void: ui.add_chat(r.sender_name, r.text))
	Net.login_code_created.connect(func(code: String) -> void:
		input.enabled = false
		ui.show_login_code(code))

	_show_login("")
	var account: String = _args.get("account", "")
	if account == "":
		account = LoginStore.DEFAULT_PATH
	if _args.has("code"):
		Net.connect_with_code(_args["code"], account)
	elif _args.has("account"):
		Net.connect_saved(account)
	elif Net.has_saved_login():
		ui.set_login_status("Welcome back. Connecting...")
		Net.connect_saved()


var _confirm_new := false


func _show_login(status: String) -> void:
	mode = "login"
	_confirm_new = false
	ui.show_login(status if status != "" else "Make a new character, or log in with your code.",
		Net.has_saved_login())


func _on_new_account() -> void:
	# This device forgets its current character, so make sure that's meant.
	if Net.has_saved_login() and not _confirm_new:
		_confirm_new = true
		ui.set_login_status("This device is logged in to a character already. Unless you have " 			+ "its login code, you won't get back to it. Press New character again to go ahead.")
		return
	ui.set_login_status("Connecting...")
	Net.connect_new()


func _on_code_submitted(text: String) -> void:
	var code := LoginStore.clean_code(text)
	if code.length() != LoginStore.CODE_LENGTH:
		ui.set_login_status("A login code is %d digits." % LoginStore.CODE_LENGTH)
		return
	Net.connect_with_code(code)


func _on_chat_submitted(text: String) -> void:
	if text.strip_edges().to_lower() == "/code":
		if Net.login_code != "":
			ui.show_message("Your login code: %s" % LoginStore.pretty_code(Net.login_code), "custom")
		else:
			ui.show_message("You don't have a login code yet.", "warn")
		return
	Net.send("send_chat", [text], [])


func _on_session_started() -> void:
	ui.set_login_status("")


func _on_session_lost(reason: String) -> void:
	_leave_world()
	ui.hide_loading()
	ui.set_chat_visible(false)
	ui.set_bars_visible(false)
	_show_login(reason)


# --- Player row drives the flow -------------------------------------------------------------

func _on_own_player(row: DungeonPlayer) -> void:
	if row == null:
		mode = "name"
		ui.show_name_prompt()
		if _args.has("name"):
			_on_name_submitted(_args["name"])
		return
	ui.hide_screens()
	ui.set_chat_visible(true)
	if mode == "online" and world is OnlineWorld:
		(world as OnlineWorld).apply_own_row(row)
		return
	if mode == "entering":
		return  # the world reads the latest row once its subscription is in
	if row.map_id == 0:
		if mode != "tutorial":
			_start_tutorial()
		return
	_enter_map(row)


func _on_name_submitted(n: String) -> void:
	if n == "":
		return
	var rc := Net.send("set_name", [n], [])
	rc.on_error.connect(func(err: String) -> void: ui.show_name_prompt(err))


# --- Tutorial (solo, client-only) -----------------------------------------------------------

func _start_tutorial() -> void:
	mode = "tutorial"
	ui.show_loading("Loading the tutorial")
	ui.hide_screens()
	_load_local(TUTORIAL_MAP)
	_reveal(world)


func _start_offline_tutorial() -> void:
	mode = "offline"
	ui.show_loading("Loading the tutorial")
	ui.hide_screens()
	_load_local(TUTORIAL_MAP)
	_reveal(world)


## Lifts the loading screen once world `w` has been drawn a few times (the first frames of a
## new level compile its shaders and stall), unless another world replaced it meanwhile.
func _reveal(w: GameWorld) -> void:
	for _i in 3:
		await get_tree().process_frame
	if w != null and world == w:
		ui.hide_loading()


func _load_local(path: String) -> void:
	_leave_world()
	map = DcmmMap.load_file(path)
	if map == null:
		ui.show_message("Failed to load %s" % path, "error")
		return
	builder.build(map)
	actors.clear()
	var lw := LocalWorld.new(map)
	world = lw
	lw.actor_changed.connect(view.on_actor_changed)
	lw.info.connect(func(text: String) -> void: ui.show_message(text, "info"))
	lw.prop_used.connect(func(p: Dictionary) -> void: builder.pulse_prop(p.id))
	events = DcmmEvents.new(lw)
	events.schedule = func(fn: Callable, ms: int) -> void:
		var w := world
		get_tree().create_timer(ms / 1000.0).timeout.connect(func() -> void:
			if world == w:
				fn.call())
	events.message.connect(func(text: String, kind: String) -> void: ui.show_message(text, kind))
	events.custom_action.connect(_on_tutorial_custom)
	input.world = lw
	lw.spawn(Time.get_ticks_msec())
	events.begin()
	if mode == "tutorial" and _args.has("tutorial-walk"):
		_run_walk.call_deferred(_args["tutorial-walk"], false)


func _on_tutorial_custom(id: String, _params: Dictionary) -> void:
	if id != "completeTutorial":
		return
	if mode == "offline":
		ui.show_message("Tutorial complete! Make a character to enter the shared world.", "level")
		return
	ui.show_message("Tutorial complete! Heading to town...", "level")
	# The server grants the XP and places us on the hub; the row update moves us there.
	Net.send("complete_tutorial", [], [])


# --- Shared maps ---------------------------------------------------------------------------

func _enter_map(row: DungeonPlayer) -> void:
	var def := Net.map_def_by_id(row.map_id)
	if def == null:
		ui.hide_loading()
		ui.show_message("Unknown map %d on the server." % row.map_id, "error")
		return
	var path := "res://maps/%s.json" % def.key
	var m := DcmmMap.load_file(path)
	if m == null:
		ui.hide_loading()
		ui.show_message("This client doesn't have the map '%s'. Update the game." % def.key, "error")
		return
	if def.content_hash != "" and FileAccess.get_sha256(path) != def.content_hash:
		ui.show_message("Map '%s' differs from the server's copy; things may not line up." % def.key, "warn")
	mode = "entering"
	_entering_map = row.map_id
	ui.show_loading("Entering %s" % def.name)
	_leave_world()
	map = m
	builder.build(map)
	actors.clear()
	var ow := OnlineWorld.new(map, row.map_id)
	world = ow
	ow.actor_changed.connect(view.on_actor_changed)
	ow.info.connect(func(text: String) -> void: ui.show_message(text, "info"))
	ow.prop_used.connect(func(p: Dictionary) -> void: builder.pulse_prop(p.id))
	ow.entity_changed.connect(actors.update_actor)
	ow.entity_removed.connect(actors.remove)
	ow.combat.connect(_on_combat)
	ow.stats_changed.connect(func(r: DungeonPlayer) -> void: ui.set_stats(r.hp, r.max_hp, r.level, r.total_xp))
	ow.map_left.connect(func(r: DungeonPlayer) -> void: _enter_map.call_deferred(r))
	input.world = null
	await Net.subscribe_map(row.map_id)
	if world != ow or not Net.online:
		return
	mode = "online"
	ow.start(Net.me)
	await _reveal(ow)
	if world != ow:
		return
	input.world = ow
	ui.show_message("%s" % def.name, "custom")
	if _args.has("walk") and not _walk_done:
		_walk_done = true
		_run_walk.call_deferred(_args["walk"], true)


func _leave_world() -> void:
	if world is OnlineWorld:
		(world as OnlineWorld).close()
	world = null
	events = null
	input.world = null


func _on_combat(r: DungeonCombatEvent) -> void:
	var me_hit := r.target_is_player and r.target_player == Net.identity
	var mine := Net.me != null and r.attacker_name == Net.me.name and not r.target_is_player
	var key := ("p:" + r.target_player.hex_encode()) if r.target_is_player else ("e:%d" % r.target_enemy_id)
	actors.flash(key)
	actors.float_text(key, "-%d" % r.damage, Color(1, 0.4, 0.3) if r.target_is_player else Color(1, 0.9, 0.4))
	if me_hit:
		ui.flash_hurt()
		ui.show_message("The %s hits you for %d." % [r.attacker_name, r.damage], "combat")
	elif mine and not r.killed:
		ui.show_message("You hit the %s for %d." % [r.target_name, r.damage], "combat")


func _process(_delta: float) -> void:
	if world == null or map == null:
		return
	var p := world.player
	var level_name := ""
	for l in map.raw.get("levels", []):
		if int(l.z) == p.cell.z:
			level_name = l.get("name", "")
	var who := ""
	if Net.me != null and mode == "online":
		who = "%s  " % Net.me.name
	ui.set_hud("%s%s\n(%d, %d, %d) %s  facing %s\nWASD move  Q/E turn  Space use  F attack  Enter chat" % [
		who, map.name, p.cell.x, p.cell.y, p.cell.z, level_name, p.facing_name()])


func _run_walk(walk: String, then_capture: bool) -> void:
	var w := world
	for c in walk:
		await get_tree().create_timer(0.05).timeout
		var give_up := Time.get_ticks_msec() + 5000
		while Time.get_ticks_msec() < give_up:
			if world != w:
				if not then_capture or mode == "tutorial":
					return  # the tutorial ended; the online walk takes over
				# A portal or death moved us: carry on in the next map.
				if mode == "online" and world != null:
					w = world
			elif world.can_act(Time.get_ticks_msec()):
				break
			await get_tree().process_frame
		if world == null:
			return
		PlayerInput.scripted(world, c, Time.get_ticks_msec())
	if not then_capture:
		return
	await get_tree().create_timer(1.2).timeout
	if _args.has("screenshot"):
		var img := get_viewport().get_texture().get_image()
		img.save_png(_args.screenshot)
		print("saved %s at %s facing %s" % [_args.screenshot, world.player.cell, world.player.facing_name()])
		get_tree().quit()
