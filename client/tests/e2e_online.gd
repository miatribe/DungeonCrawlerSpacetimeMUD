extends Node
## End-to-end check against a running server with hub and crypt loaded:
##   spacetime start; spacetime publish -s local dungeon -p server
##   python tools/import_map.py client/maps/hub.json client/maps/crypt.json
##   godot --headless --path client res://tests/e2e_online.tscn [-- --server=URL --db=NAME]
## Two fresh anonymous clients: names, login codes (and logging in with one), tutorial reward, hub placement, seeing each other,
## chat, the action cooldown, a shared door, a portal to the crypt, map-filtered rows,
## combat with a monster and, if it happens in time, death and respawn in the hub.
## Prints "E2E ok/FAIL" lines and ends with "E2E PASS" or "E2E FAIL".

var server := "http://127.0.0.1:3000"
var database := "dungeon"
var failures := 0
var hub_id := 0
var crypt_id := 0


class Bot:
	extends RefCounted
	var label := ""
	var c: DungeonModuleClient
	var identity := PackedByteArray()
	var hex := ""
	var token := ""
	var errors: Array[String] = []
	var messages: Array[String] = []
	var chat: Array[String] = []
	var map_sub: SpacetimeDBSubscription

	func me() -> DungeonPlayer:
		return c.db.player.identity.find(identity)

	func send(reducer: String, args: Array = []) -> void:
		var rc: SpacetimeDBReducerCall = c.reducers.callv(reducer, args)
		rc.on_error.connect(func(e: String) -> void: errors.append("%s: %s" % [reducer, e]))


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--server="):
			server = a.trim_prefix("--server=")
		elif a.begins_with("--db="):
			database = a.trim_prefix("--db=")
	_run()


func _run() -> void:
	var a := await _connect("A", SpacetimeDB.Dungeon)
	var b := await _connect("B", _new_client())
	if a == null or b == null:
		return _finish()
	for m: DungeonMapDef in a.c.db.map_def.iter():
		if m.key == "hub":
			hub_id = m.id
		elif m.key == "crypt":
			crypt_id = m.id
	_check(hub_id > 0 and crypt_id > 0, "hub and crypt are loaded (ids %d, %d)" % [hub_id, crypt_id])
	if hub_id == 0 or crypt_id == 0:
		return _finish()

	# --- M3: names, tutorial, chat ---
	var suffix := str(randi() % 100000)
	var name_a := "Ann" + suffix
	a.send("set_name", ["x"])
	await _until(func() -> bool: return not a.errors.is_empty(), 3.0)
	_check(a.errors.size() == 1 and a.me() == null, "a bad name is refused (%s)" % ", ".join(a.errors))
	a.errors.clear()
	a.send("set_name", [name_a])
	b.send("set_name", [name_a.to_upper()])
	await _until(func() -> bool: return a.me() != null and not b.errors.is_empty(), 3.0)
	_check(a.me() != null and a.me().name == name_a, "A is named %s" % name_a)
	_check(b.errors.size() == 1 and b.errors[0].contains("taken"), "names are unique ignoring case (%s)" % ", ".join(b.errors))
	b.errors.clear()
	b.send("set_name", ["Bo" + suffix])
	await _until(func() -> bool: return b.me() != null, 3.0)
	_check(a.me().map_id == 0 and not a.me().tutorial_done, "new players start in the tutorial (map 0)")

	a.send("complete_tutorial")
	b.send("complete_tutorial")
	await _until(func() -> bool: return a.me().map_id == hub_id and b.me().map_id == hub_id, 3.0)
	var pa := a.me()
	_check(pa.map_id == hub_id and pa.tutorial_done and pa.total_xp == 50, "tutorial done: on the hub with 50 XP")
	_check(Vector3i(pa.x, pa.y, pa.z) == Vector3i(6, 6, 0) and pa.facing == 0, "placed on the hub start facing north")
	a.send("complete_tutorial")
	await _wait(0.5)
	_check(a.me().total_xp == 50, "the tutorial reward is granted once")

	await _sub_map(a, hub_id)
	await _sub_map(b, hub_id)
	var b_seen: DungeonPlayer = a.c.db.player.identity.find(b.identity)
	_check(b_seen != null and b_seen.map_id == hub_id, "A sees B on the hub")

	a.send("send_chat", ["hello from " + name_a])
	await _until(func() -> bool: return b.chat.any(func(t: String) -> bool: return t.contains(name_a)), 3.0)
	_check(b.chat.any(func(t: String) -> bool: return t.contains("hello from " + name_a)), "B receives A's chat")
	a.send("send_chat", ["spam"])
	await _until(func() -> bool: return not a.errors.is_empty(), 2.0)
	_check(a.errors.any(func(e: String) -> bool: return e.contains("too fast")), "chat is rate limited")
	a.errors.clear()

	await _login_codes(a, b)

	# --- M4: movement, cooldown ---
	a.send("turn", [-1])            # face west
	a.send("request_move", [3])     # too soon: refused as busy
	await _until(func() -> bool: return not a.errors.is_empty(), 2.0)
	_check(a.errors.any(func(e: String) -> bool: return e.contains("busy")), "an action inside the cooldown is refused")
	a.errors.clear()
	for i in 3:
		await _act(a, "request_move", [3])
	var after := a.me()
	_check(Vector3i(after.x, after.y, after.z) == Vector3i(3, 6, 0), "A walked west to (3,6,0) (at %d,%d)" % [after.x, after.y])
	var seen: DungeonPlayer = b.c.db.player.identity.find(a.identity)
	_check(seen != null and seen.x == 3 and seen.y == 6, "B sees A's new position")
	# --- M5: shared door (its state persists on the server between runs) ---
	if _edge_state(b, "2,6,0:east") == "open":
		await _act(a, "use")
		await _until(func() -> bool: return _edge_state(b, "2,6,0:east") == "closed", 2.0)
		_check(_edge_state(b, "2,6,0:east") == "closed", "A closed the shrine door and B sees it closed")
	await _act(a, "request_move", [3])
	_check(a.me().x == 3 and a.me().last_motion == 3, "walking into the closed shrine door bumps")
	await _act(a, "use")
	await _until(func() -> bool: return _edge_state(b, "2,6,0:east") == "open", 2.0)
	_check(_edge_state(b, "2,6,0:east") == "open", "A opened the shrine door and B sees it open")
	await _act(a, "request_move", [3])
	_check(a.me().x == 2, "A walks through the open door")
	await _act(a, "request_move", [1])

	# --- M8: portal to the crypt ---
	await _act(a, "turn", [1])      # north
	await _act(a, "turn", [1])      # east
	for i in 3:
		await _act(a, "request_move", [1])
	await _act(a, "turn", [-1])     # north
	for i in 6:
		await _act(a, "request_move", [0])
		if a.me().map_id != hub_id:
			break
	var pc := a.me()
	_check(pc.map_id == crypt_id and Vector3i(pc.x, pc.y, pc.z) == Vector3i(2, 1, 0), "the road north leads into the crypt (map %d at %d,%d)" % [pc.map_id, pc.x, pc.y])
	await _sub_map(a, crypt_id)
	await _wait(0.5)
	_check(a.c.db.enemy.count() > 0, "A sees the crypt's monsters (%d)" % a.c.db.enemy.count())
	_check(b.c.db.enemy.iter().all(func(e: DungeonEnemy) -> bool: return e.map_id == hub_id), "B, on the hub, gets no crypt monsters")
	await _until(func() -> bool: return b.c.db.player.identity.find(a.identity) == null \
		or b.c.db.player.identity.find(a.identity).map_id != hub_id, 2.0)
	var gone: DungeonPlayer = b.c.db.player.identity.find(a.identity)
	_check(gone == null, "A left B's hub view")

	# --- M6/M7: combat ---
	await _act(a, "request_move", [1])     # step east toward the rats
	var hits := 0
	var deadline := Time.get_ticks_msec() + 25000
	var start_kills := a.me().kills
	while Time.get_ticks_msec() < deadline:
		var me := a.me()
		if me.map_id != crypt_id:
			break
		var front := _enemy_next_to(a, me)
		if front >= 0:
			if front != me.facing:
				await _act(a, "turn", [1 if posmod(front - me.facing, 4) == 1 else -1])
			else:
				await _act(a, "attack")
				hits += 1
		else:
			await _wait(0.2)
		if a.me().kills > start_kills:
			break
	var events_a := a.c.db.combat_event.iter()
	_check(hits > 0, "a monster came to A and A attacked it (%d swings)" % hits)
	_check(a.me().kills > start_kills or events_a.size() > 0, "combat happened (kills %d, combat rows %d)" % [a.me().kills - start_kills, events_a.size()])
	if a.me().kills > start_kills:
		_check(a.me().total_xp > 50, "killing gave XP (%d)" % a.me().total_xp)
		_check(a.messages.any(func(t: String) -> bool: return t.contains("You slay")), "A was told about the kill")

	# --- Death: stand still and let the crypt win (soft: depends on monsters finding A) ---
	var deaths := a.me().deaths
	await _until(func() -> bool: return a.me().deaths > deaths, 45.0)
	if a.me().deaths > deaths:
		var pd := a.me()
		_check(pd.map_id == hub_id and pd.hp == pd.max_hp, "death returns A to the hub at full health")
		_check(a.messages.any(func(t: String) -> bool: return t.contains("slain")), "A was told how they died")
	else:
		_out("note: A wasn't killed within 45 s (hp %d/%d); death not exercised" % [a.me().hp, a.me().max_hp])
	_finish()


func _new_client() -> DungeonModuleClient:
	var c: DungeonModuleClient = load("res://spacetime_bindings/schema/module_dungeon_client.gd").new()
	add_child(c)
	return c


func _connect(label: String, client: DungeonModuleClient, token := "") -> Bot:
	var bot := Bot.new()
	bot.label = label
	bot.c = client
	var o := SpacetimeDBConnectionOptions.new()
	o.threading = false
	o.one_time_token = true
	o.token = token
	client._token = token
	client.save_token = false
	client.connect_db(server, database, o)
	var got: Array = []
	client.connected.connect(func(id: PackedByteArray, t: String) -> void: got.append([id, t]), CONNECT_ONE_SHOT)
	await _until(func() -> bool: return not got.is_empty(), 5.0)
	if got.is_empty():
		_check(false, "%s connects to %s/%s" % [label, server, database])
		return null
	bot.identity = got[0][0]
	bot.token = got[0][1]
	bot.hex = bot.identity.hex_encode()
	client.db.player_message.on_insert(func(m: DungeonPlayerMessage) -> void:
		if m.owner == bot.identity:
			bot.messages.append(m.text)
			_out("%s told: %s" % [label, m.text]))
	client.db.chat_message.on_insert(func(m: DungeonChatMessage) -> void: bot.chat.append("%s: %s" % [m.sender_name, m.text]))
	var sub := client.subscribe([
		"SELECT * FROM player WHERE identity = 0x%s" % bot.hex,
		"SELECT * FROM player_message WHERE owner = 0x%s" % bot.hex,
		"SELECT * FROM chat_message",
		"SELECT * FROM map_def",
	])
	_check(sub.error == OK, "%s subscribes" % label)
	await sub.applied
	return bot


## A registers a code; nobody else can read it or take it; a fresh client trades it for A's
## token, and connecting with that token is A again.
func _login_codes(a: Bot, b: Bot) -> void:
	var sub_a := a.c.subscribe(["SELECT * FROM login_code"])
	var sub_b := b.c.subscribe(["SELECT * FROM login_code"])
	await sub_a.applied
	await sub_b.applied
	var code := LoginStore.make_code()
	a.send("register_login_code", ["123", a.token])
	await _until(func() -> bool: return not a.errors.is_empty(), 3.0)
	_check(a.errors.size() == 1, "a malformed code is refused (%s)" % ", ".join(a.errors))
	a.errors.clear()
	a.send("register_login_code", [code, a.token])
	await _until(func() -> bool: return a.c.db.login_code.owner.find(a.identity) != null, 3.0)
	var row: DungeonLoginCode = a.c.db.login_code.owner.find(a.identity)
	_check(row != null and row.code == code, "A has login code %s" % code)
	a.send("register_login_code", [LoginStore.make_code(), a.token])
	await _until(func() -> bool: return not a.errors.is_empty(), 3.0)
	_check(a.errors.any(func(e: String) -> bool: return e.contains("already")), "a second code is refused")
	a.errors.clear()
	b.send("register_login_code", [code, b.token])
	await _until(func() -> bool: return not b.errors.is_empty(), 3.0)
	_check(b.errors.any(func(e: String) -> bool: return e.contains("taken")), "B can't take A's code")
	b.errors.clear()
	await _wait(0.3)
	_check(b.c.db.login_code.owner.find(a.identity) == null and b.c.db.login_code.code.find(code) == null,
		"B can't see A's code")

	var c := await _connect("C", _new_client())
	if c == null:
		return
	var answers: Array[DungeonLoginRedeem] = []
	c.c.db.login_redeem.on_insert(func(r: DungeonLoginRedeem) -> void: answers.append(r))
	c.c.db.login_redeem.on_update(func(_o: DungeonLoginRedeem, r: DungeonLoginRedeem) -> void: answers.append(r))
	var sub_c := c.c.subscribe(["SELECT * FROM login_redeem"])
	await sub_c.applied
	var wrong := "00000000" if code != "00000000" else "11111111"
	c.send("redeem_login_code", [wrong])
	await _until(func() -> bool: return answers.size() >= 1, 3.0)
	_check(answers.size() == 1 and answers[0].token == "" and answers[0].error != "",
		"a wrong code gets no token (%s)" % (answers[0].error if answers.size() > 0 else "no answer"))
	c.send("redeem_login_code", [code.substr(0, 4) + " " + code.substr(4)])
	await _until(func() -> bool: return answers.size() >= 2, 3.0)
	var got := answers[answers.size() - 1].token if answers.size() >= 2 else ""
	_check(got == a.token, "the right code (typed with a space) gets A's token")
	c.c.disconnect_db(true)
	var a2 := await _connect("A2", _new_client(), got)
	_check(a2 != null and a2.identity == a.identity, "logging in with that token is A again")
	if a2 != null:
		a2.c.disconnect_db(true)


func _sub_map(bot: Bot, map_id: int) -> void:
	var where := "WHERE map_id = %d" % map_id
	var old := bot.map_sub
	bot.map_sub = bot.c.subscribe(["SELECT * FROM player %s AND identity != 0x%s" % [where, bot.hex], "SELECT * FROM enemy " + where,
		"SELECT * FROM edge_state " + where, "SELECT * FROM prop_state " + where,
		"SELECT * FROM surface_state " + where, "SELECT * FROM combat_event " + where])
	await bot.map_sub.applied
	if old != null:
		old.unsubscribe()


## Sends an action once its cooldown allows, and waits for the row to show it was taken.
func _act(bot: Bot, reducer: String, args: Array = []) -> void:
	var before := bot.me()
	var stamp := before.next_action_at
	await _wait(maxf(0.0, float(before.next_action_at - before.move_started_at) / 1000.0) + 0.02)
	bot.send(reducer, args)
	await _until(func() -> bool: return bot.me().next_action_at != stamp or not bot.errors.is_empty(), 2.0)
	if not bot.errors.is_empty():
		_out("%s %s refused: %s" % [bot.label, reducer, ", ".join(bot.errors)])
		bot.errors.clear()


func _edge_state(bot: Bot, key: String) -> String:
	for r: DungeonEdgeState in bot.c.db.edge_state.iter():
		if r.key == key:
			return r.state
	return ""


## Direction (0-3) of an enemy in a horizontally adjacent cell, or -1.
func _enemy_next_to(bot: Bot, p: DungeonPlayer) -> int:
	for e: DungeonEnemy in bot.c.db.enemy.iter():
		if e.map_id != p.map_id or e.z != p.z:
			continue
		var d := Vector2i(e.x - p.x, e.y - p.y)
		match d:
			Vector2i(0, -1): return 0
			Vector2i(1, 0): return 1
			Vector2i(0, 1): return 2
			Vector2i(-1, 0): return 3
	return -1


func _until(cond: Callable, timeout_s: float) -> void:
	var end := Time.get_ticks_msec() + int(timeout_s * 1000)
	while Time.get_ticks_msec() < end and not cond.call():
		await get_tree().process_frame


func _wait(s: float) -> void:
	await get_tree().create_timer(s).timeout


func _check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
	_out("%s %s" % ["ok  " if ok else "FAIL", what])


func _out(s: String) -> void:
	print("E2E " + s)


func _finish() -> void:
	_out("PASS" if failures == 0 else "FAIL (%d)" % failures)
	get_tree().quit(0 if failures == 0 else 1)
