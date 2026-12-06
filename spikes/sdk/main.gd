## SDK spike (milestone 0): scripted check of the flametime GDScript SDK against a local SpacetimeDB.
## Every line printed with "SPIKE" is a result; "SPIKE PASS"/"SPIKE FAIL" are the verdicts.
## Steps: connect -> subscribe filtered by map_id -> reducer insert -> reducer update ->
## disconnect -> reconnect with a bad token (stands in for an expired one) -> reconnect with the
## good token (same identity?) -> resubscribe -> move to another map (row should leave the view).
extends Control

const HOST := "http://127.0.0.1:3000"
const DB := "sdk-spike"
const MAP := 7

@onready var _log: RichTextLabel = $Log

var _st: SdkSpikeModuleClient
var _phase: String = "start"
var _token: String = ""
var _identity: PackedByteArray
var _failures: int = 0


func _ready() -> void:
	_st = SpacetimeDB.SdkSpike
	_st.connected.connect(_on_connected)
	_st.disconnected.connect(_on_disconnected)
	_st.connection_error.connect(_on_connection_error)
	_out("platform=%s threads=%s" % [OS.get_name(), OS.has_feature("threads")])
	_phase = "connect1"
	_connect_with("")


func _options(token: String) -> SpacetimeDBConnectionOptions:
	var o := SpacetimeDBConnectionOptions.new()
	o.threading = false          # thread-less web export
	o.one_time_token = true      # don't load a saved token
	o.token = token              # empty => SDK asks /v1/identity for an anonymous one
	o.compression = SpacetimeDBConnection.CompressionPreference.GZIP
	o.debug_mode = OS.get_environment("SPIKE_DEBUG") == "1"
	return o


func _connect_with(token: String) -> void:
	_st.save_token = false
	_out("phase %s: connect_db(token=%s)" % [_phase, "<anon>" if token.is_empty() else token.left(12) + "..."])
	_st.connect_db(HOST, DB, _options(token))


func _on_connected(identity: PackedByteArray, token: String) -> void:
	_out("connected identity=%s" % identity.hex_encode().left(16))
	# db exists only after the first connect_db; the SDK dedupes listeners, so re-adding is safe.
	_st.db.player_pos.on_insert(_on_insert)
	_st.db.player_pos.on_update(_on_update)
	_st.db.player_pos.on_delete(_on_delete)
	match _phase:
		"connect1":
			_identity = identity
			_token = token
			_check(not token.is_empty(), "got a token from the server")
		"good_token":
			_check(identity == _identity, "reconnect with own token keeps the same identity")
		"bad_token":
			_check(false, "bad token must not connect")
			return
	_subscribe()


func _subscribe() -> void:
	# Parameterized subscription = a WHERE clause built client-side; SpacetimeDB 2.x SQL has no bind params.
	var sql := "SELECT * FROM player_pos WHERE map_id = %d" % MAP
	var sub: SpacetimeDBSubscription = _st.subscribe([sql])
	if sub.error != OK:
		_check(false, "subscribe failed: %s" % error_string(sub.error))
		return
	await sub.applied
	_out("subscription applied: %s rows=%d" % [sql, _st.db.player_pos.count()])
	for r: SdkSpikePlayerPos in _st.db.player_pos.iter():
		_check(r.map_id == MAP, "cached row is on map %d (got %d)" % [MAP, r.map_id])
	match _phase:
		"connect1":
			_phase = "insert"
			_call(MAP, 1, 1)
		"good_token":
			_phase = "leave_map"
			_check(_st.db.player_pos.identity.find(_identity) != null, "own row back in cache after resubscribe")
			_call(MAP + 1, 0, 0)


func _call(map_id: int, x: int, y: int) -> void:
	_out("phase %s: reducers.set_pos(%d, %d, %d)" % [_phase, map_id, x, y])
	var c: SpacetimeDBReducerCall = _st.reducers.set_pos(map_id, x, y)
	if c.error != OK:
		_check(false, "reducer call error %s" % error_string(c.error))
		return
	c.on_error.connect(func(err: String) -> void: _check(false, "reducer failed: " + err))


func _on_insert(row: SdkSpikePlayerPos) -> void:
	var mine: bool = row.identity == _identity
	_out("on_insert mine=%s map=%d (%d,%d)" % [mine, row.map_id, row.x, row.y])
	_check(row.map_id == MAP, "insert only for subscribed map")
	if mine and _phase == "insert":
		_check(true, "reducer insert came back as on_insert")
		_phase = "update"
		_call(MAP, 2, 2)


func _on_update(old_row: SdkSpikePlayerPos, row: SdkSpikePlayerPos) -> void:
	var mine: bool = row.identity == _identity
	_out("on_update mine=%s map=%d (%d,%d)->(%d,%d)" % [mine, row.map_id, old_row.x, old_row.y, row.x, row.y])
	if mine and _phase == "update":
		_check(row.x == 2 and row.y == 2, "reducer update came back as on_update")
		_phase = "disconnect"
		_out("phase disconnect: disconnect_db(clear_db=true)")
		_st.disconnect_db(true)


func _on_delete(row: SdkSpikePlayerPos) -> void:
	var mine: bool = row.identity == _identity
	_out("on_delete mine=%s map=%d" % [mine, row.map_id])
	if mine and _phase == "leave_map":
		_check(_st.db.player_pos.identity.find(_identity) == null, "row that left map %d is gone from cache" % MAP)
		_phase = "done"
		_out("%s (%d failures)" % ["PASS" if _failures == 0 else "FAIL", _failures])


func _on_disconnected() -> void:
	_out("disconnected (phase %s)" % _phase)
	if _phase == "disconnect":
		_check(_st.db.player_pos.count() == 0, "local cache cleared on disconnect")
		_phase = "bad_token"
		# Must be deferred: `disconnected` fires while the connection still has _is_connected=true,
		# so a connect_db() made inside the handler is silently dropped ("Already connected").
		_connect_with.call_deferred("not.a.valid-jwt")
	elif _phase == "bad_token":
		_retry_good()


func _on_connection_error(code: int, reason: String) -> void:
	_out("connection_error code=%d reason=%s (phase %s)" % [code, reason, _phase])
	if _phase == "bad_token":
		_retry_good()


func _retry_good() -> void:
	if _phase != "bad_token":
		return
	_check(true, "bad token was refused and surfaced as connection_error/disconnected")
	_phase = "good_token"
	# Fresh token in hand (in the game: refreshed OIDC id_token) -> connect_db again.
	_connect_with.call_deferred(_token)


func _check(ok: bool, what: String) -> void:
	if not ok:
		_failures += 1
	_out("%s %s" % ["ok  " if ok else "FAIL", what])


func _out(s: String) -> void:
	var line := "SPIKE " + s
	print(line)
	_log.append_text(line + "\n")
