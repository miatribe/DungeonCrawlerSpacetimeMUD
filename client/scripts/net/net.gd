extends Node
## Autoload "Net": the one SpacetimeDB connection. Owns connecting (SpacetimeAuth token or a
## dev/anonymous one), the always-on subscriptions (own player row, own server messages,
## global chat, map list) and one per-map subscription that OnlineWorld moves between maps.
## Reducer calls go through send(); refusals other than "busy" become server messages.
##
## SDK gotchas (docs/sdk-notes.md): register table listeners after `connected` (db is null
## before), never connect_db inside the `disconnected` handler, and ignore the on_delete burst
## that disconnect_db(true) fires.

signal status_changed(text: String)
signal session_started             ## connected and the base subscription is applied
signal session_lost(reason: String)
signal own_player_changed(row: DungeonPlayer)   ## null if no row yet (pick a name)
signal server_message(text: String, kind: String)
signal chat_received(row: DungeonChatMessage)

const DEV_TOKEN_PATH := "user://dev_token.txt"

var config: OnlineConfig
var client: DungeonModuleClient
var identity := PackedByteArray()
var identity_hex := ""
var me: DungeonPlayer
var online := false
var token_kind := ""       ## "auth" or "dev"

var _token := ""
var _connecting := false
var _closing := false
var _base_sub: SpacetimeDBSubscription
var _map_sub: SpacetimeDBSubscription
var _map_sub_id := 0
var _seen_messages := {}


func _ready() -> void:
	config = OnlineConfig.load_default()


func db() -> DungeonModuleDb:
	return client.db if client != null else null


func reducers() -> DungeonModuleReducers:
	return client.reducers


## Connects with an ID token from AuthLogin.
func connect_with_token(token: String) -> void:
	token_kind = "auth"
	_open(token)


## Dev login: an anonymous SpacetimeDB identity, kept in user:// so the name sticks. Only works
## when the server has RequireAuth off (admin_configure_auth false). `token_file` lets tests run
## several identities.
func connect_dev(token_file := DEV_TOKEN_PATH) -> void:
	token_kind = "dev:" + token_file
	var saved := FileAccess.get_file_as_string(token_file).strip_edges() if FileAccess.file_exists(token_file) else ""
	_open(saved)


func _open(token: String) -> void:
	if _connecting or online:
		return
	_connecting = true
	_closing = false
	if client == null:
		client = SpacetimeDB.Dungeon
		client.connected.connect(_on_connected)
		client.disconnected.connect(_on_disconnected)
		client.connection_error.connect(_on_connection_error)
	var o := SpacetimeDBConnectionOptions.new()
	o.threading = false
	o.one_time_token = true
	o.token = token
	o.compression = SpacetimeDBConnection.CompressionPreference.GZIP
	client.save_token = false
	status_changed.emit("Connecting to %s..." % config.server)
	client.connect_db(config.server, config.database, o)


func close() -> void:
	if client == null:
		return
	_closing = true
	online = false
	me = null
	_map_sub = null
	_map_sub_id = 0
	client.disconnect_db(true)


func _on_connected(id: PackedByteArray, token: String) -> void:
	_connecting = false
	identity = id
	identity_hex = id.hex_encode()
	_token = token
	if token_kind.begins_with("dev:"):
		var f := FileAccess.open(token_kind.trim_prefix("dev:"), FileAccess.WRITE)
		if f != null:
			f.store_string(token)
	var d := client.db
	d.player.on_insert(_on_player_row)
	d.player.on_update(func(_old: DungeonPlayer, row: DungeonPlayer) -> void: _on_player_row(row))
	d.player_message.on_insert(_on_player_message)
	d.chat_message.on_insert(_on_chat)
	status_changed.emit("Connected. Loading...")
	_base_sub = client.subscribe([
		"SELECT * FROM player WHERE identity = 0x%s" % identity_hex,
		"SELECT * FROM player_message WHERE owner = 0x%s" % identity_hex,
		"SELECT * FROM chat_message",
		"SELECT * FROM map_def",
	])
	if _base_sub.error != OK:
		_fail("subscribe failed (%s)" % error_string(_base_sub.error))
		return
	await _base_sub.applied
	online = true
	me = d.player.identity.find(identity)
	# Old messages that came with the subscription aren't news.
	for m: DungeonPlayerMessage in d.player_message.iter():
		_seen_messages[m.id] = true
	status_changed.emit("")
	session_started.emit()
	own_player_changed.emit(me)


func _on_player_row(row: DungeonPlayer) -> void:
	if row.identity != identity:
		return
	me = row
	if online:
		own_player_changed.emit(row)


func _on_player_message(m: DungeonPlayerMessage) -> void:
	if m.owner != identity or _seen_messages.has(m.id) or not online:
		return
	_seen_messages[m.id] = true
	server_message.emit(m.text, m.kind)


func _on_chat(row: DungeonChatMessage) -> void:
	if online:
		chat_received.emit(row)


func _on_disconnected() -> void:
	var was_online := online
	online = false
	_connecting = false
	if _closing:
		_closing = false
		return
	_fail("Disconnected from the server." if was_online else "Couldn't connect (server down, or sign-in refused).")


func _on_connection_error(code: int, reason: String) -> void:
	push_warning("Net: connection error %d %s" % [code, reason])


func _fail(reason: String) -> void:
	_connecting = false
	status_changed.emit(reason)
	session_lost.emit(reason)


## Moves the per-map subscription to `map_id`: subscribes the new map first, then drops the
## old one. Emits nothing itself; OnlineWorld reads the rows.
func subscribe_map(map_id: int) -> SpacetimeDBSubscription:
	if _map_sub != null and _map_sub_id == map_id:
		return _map_sub
	var old := _map_sub
	var where := "WHERE map_id = %d" % map_id
	var sub := client.subscribe([
		# Not our own row: the identity query has it, and the SDK's cache doesn't ref-count
		# overlapping queries (leaving the map would delete it from the cache).
		"SELECT * FROM player %s AND identity != 0x%s" % [where, identity_hex],
		"SELECT * FROM enemy " + where,
		"SELECT * FROM edge_state " + where,
		"SELECT * FROM prop_state " + where,
		"SELECT * FROM surface_state " + where,
		"SELECT * FROM combat_event " + where,
	])
	_map_sub = sub
	_map_sub_id = map_id
	if sub.error == OK:
		await sub.applied
		if old != null and old.active:
			old.unsubscribe()
	return sub


## Calls a reducer by name. Refusals become server_message("...", "error") unless quiet.
func send(reducer: String, args: Array = [], quiet_errors: Array[String] = ["busy"]) -> SpacetimeDBReducerCall:
	var rc: SpacetimeDBReducerCall = reducers().callv(reducer, args)
	if rc.error != OK:
		server_message.emit("Couldn't send %s (%s)" % [reducer, error_string(rc.error)], "error")
		return rc
	rc.on_error.connect(func(err: String) -> void:
		for q in quiet_errors:
			if err.contains(q):
				return
		server_message.emit(err, "error"))
	return rc


func map_def_by_id(id: int) -> DungeonMapDef:
	return client.db.map_def.id.find(id) if client != null and client.db != null else null


## The display name of a loaded map, or "" if the server doesn't have it.
func map_name_of(key: String) -> String:
	if client == null or client.db == null:
		return ""
	var def: DungeonMapDef = client.db.map_def.key.find(key)
	return def.name if def != null else ""


func player_name_of(id: PackedByteArray) -> String:
	var p: DungeonPlayer = client.db.player.identity.find(id)
	return p.name if p != null else "?"
