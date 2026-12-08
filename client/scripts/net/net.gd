extends Node
## Autoload "Net": the one SpacetimeDB connection. Owns logging in (the token saved on this
## device, a new account, or a login code traded for an account's token), the always-on
## subscriptions (own player row, own login code, own server messages, global chat, map list)
## and one per-map subscription that OnlineWorld moves between maps.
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
## The server stored a login code made in this session: show it to the player once.
signal login_code_created(code: String)

const REGISTER_TRIES := 5

var config: OnlineConfig
var client: DungeonModuleClient
var identity := PackedByteArray()
var identity_hex := ""
var me: DungeonPlayer
var online := false
var login_code := ""       ## this account's code, once it has one

var _token := ""
var _token_file := LoginStore.DEFAULT_PATH
var _redeem_code := ""     ## set while a throwaway connection trades a code for a token
var _reopen_token := ""    ## connect with this once the throwaway connection has closed
var _closed_reason := ""   ## or report this then (a refused code)
var _registering := false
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


## Logs in with the token this device saved (see has_saved_login), or makes a new account if
## there's none. `token_file` lets tests and bots keep several accounts.
func connect_saved(token_file := LoginStore.DEFAULT_PATH) -> void:
	_token_file = token_file
	_redeem_code = ""
	_open(LoginStore.load_token(token_file))


## A fresh identity; it becomes an account once it picks a name. Replaces the saved login.
func connect_new(token_file := LoginStore.DEFAULT_PATH) -> void:
	_token_file = token_file
	_redeem_code = ""
	_open("")


## Trades a login code for its account's token on a throwaway connection, then reconnects
## with that token and saves it. A wrong code ends in session_lost(reason).
func connect_with_code(code: String, token_file := LoginStore.DEFAULT_PATH) -> void:
	_token_file = token_file
	_redeem_code = LoginStore.clean_code(code)
	_open("")


func has_saved_login(token_file := LoginStore.DEFAULT_PATH) -> bool:
	return LoginStore.has_token(token_file)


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
	# The SDK keeps the last token when given an empty one; a new identity needs it cleared.
	client._token = token
	o.compression = SpacetimeDBConnection.CompressionPreference.GZIP
	client.save_token = false
	status_changed.emit("Checking your code..." if _redeem_code != "" else "Connecting to %s..." % config.server)
	client.connect_db(config.server, config.database, o)


func close() -> void:
	if client == null:
		return
	_closing = true
	online = false
	me = null
	login_code = ""
	_registering = false
	_map_sub = null
	_map_sub_id = 0
	client.disconnect_db(true)


func _on_connected(id: PackedByteArray, token: String) -> void:
	_connecting = false
	identity = id
	identity_hex = id.hex_encode()
	_token = token
	if _redeem_code != "":
		_start_redeem()
		return
	LoginStore.save_token(token, _token_file)
	var d := client.db
	d.player.on_insert(_on_player_row)
	d.player.on_update(func(_old: DungeonPlayer, row: DungeonPlayer) -> void: _on_player_row(row))
	d.player_message.on_insert(_on_player_message)
	d.chat_message.on_insert(_on_chat)
	d.login_code.on_insert(_on_login_code)
	status_changed.emit("Connected. Loading...")
	_base_sub = client.subscribe([
		"SELECT * FROM player WHERE identity = 0x%s" % identity_hex,
		"SELECT * FROM player_message WHERE owner = 0x%s" % identity_hex,
		"SELECT * FROM chat_message",
		"SELECT * FROM map_def",
		"SELECT * FROM login_code WHERE owner = 0x%s" % identity_hex,
	])
	if _base_sub.error != OK:
		_fail("subscribe failed (%s)" % error_string(_base_sub.error))
		return
	await _base_sub.applied
	online = true
	me = d.player.identity.find(identity)
	var lc: DungeonLoginCode = d.login_code.owner.find(identity)
	login_code = lc.code if lc != null else ""
	# Old messages that came with the subscription aren't news.
	for m: DungeonPlayerMessage in d.player_message.iter():
		_seen_messages[m.id] = true
	status_changed.emit("")
	session_started.emit()
	own_player_changed.emit(me)
	_ensure_login_code()


func _on_player_row(row: DungeonPlayer) -> void:
	if row.identity != identity:
		return
	me = row
	if online:
		own_player_changed.emit(row)
		_ensure_login_code()


# --- Login codes ------------------------------------------------------------------------

## Once the account has a name it gets a code: the client picks one at random and the server
## refuses it only if another account has it, in which case we pick again.
func _ensure_login_code(tries := REGISTER_TRIES) -> void:
	if not online or me == null or login_code != "" or (_registering and tries == REGISTER_TRIES):
		return
	_registering = true
	var rc := send("register_login_code", [LoginStore.make_code(), _token], ["code taken"])
	rc.on_error.connect(func(err: String) -> void:
		if err.contains("code taken") and tries > 1:
			_ensure_login_code(tries - 1)
		else:
			_registering = false)


func _on_login_code(row: DungeonLoginCode) -> void:
	if row.owner != identity:
		return
	var fresh := login_code == ""
	login_code = row.code
	_registering = false
	if online and fresh:
		login_code_created.emit(row.code)


func _start_redeem() -> void:
	client.db.login_redeem.on_insert(_on_redeem)
	client.db.login_redeem.on_update(func(_old: DungeonLoginRedeem, row: DungeonLoginRedeem) -> void: _on_redeem(row))
	var sub := client.subscribe(["SELECT * FROM login_redeem WHERE owner = 0x%s" % identity_hex])
	if sub.error != OK:
		_fail("subscribe failed (%s)" % error_string(sub.error))
		return
	await sub.applied
	send("redeem_login_code", [_redeem_code], [])


func _on_redeem(row: DungeonLoginRedeem) -> void:
	if row.owner != identity or _redeem_code == "":
		return
	_redeem_code = ""
	if row.error != "":
		_closed_reason = row.error
	else:
		LoginStore.save_token(row.token, _token_file)
		_reopen_token = row.token
	close()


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
		# Not from inside this handler: the SDK still thinks it's connected (sdk-notes 2).
		if _reopen_token != "":
			_open.call_deferred(_reopen_token)
		elif _closed_reason != "":
			_fail.call_deferred(_closed_reason)
		_reopen_token = ""
		_closed_reason = ""
		return
	_fail("Disconnected from the server." if was_online else "Couldn't connect to the server.")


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
