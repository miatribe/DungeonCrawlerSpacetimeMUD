class_name AuthLogin
extends Node
## Sign in through SpacetimeAuth (Discord or GitHub are picked on its page) with the OpenID
## Connect authorization-code flow and PKCE, as a public client (no secret). Oidc does the
## arithmetic; this node opens the browser, catches the redirect and trades the code for an
## ID token, which is then the SpacetimeDB connection token.
##
## Adapted from QwenWorld's discord_auth.gd. Two transports:
##  - web: the tab navigates to SpacetimeAuth and comes back with ?code=. The verifier and
##    state survive the reload in localStorage; call resume_if_pending() at startup.
##  - desktop: OS.shell_open() plus a loopback TCPServer on 127.0.0.1:<port><path>.
## Register both redirect URIs on the SpacetimeAuth client. The module checks iss and aud.

signal signed_in(display_name: String)
signal login_failed(reason: String)

const PENDING_PATH := "user://auth_pending.json"
const TOKEN_PATH := "user://auth_token.json"
const LS_PENDING := "dungeon.auth.pending"
const LS_TOKEN := "dungeon.auth.token"
const PENDING_LIVE_SECONDS := 900

var config: OnlineConfig
var id_token := ""
var refresh_token := ""
var claims: Dictionary = {}

var _pending: Dictionary = {}
var _server: TCPServer
var _reply: StreamPeerTCP
var _request: HTTPRequest
var _bound_port := -1


func _ready() -> void:
	_request = HTTPRequest.new()
	_request.use_threads = false
	add_child(_request)
	_request.request_completed.connect(_on_token_response)


func is_web() -> bool:
	return OS.has_feature("web")


func _auth() -> Dictionary:
	return config.auth if config != null else {}


func has_credential() -> bool:
	return id_token != "" and not Oidc.is_expired(claims, Time.get_unix_time_from_system())


func display_name() -> String:
	return Oidc.display_name(claims)


## Starts a login. Returns false (after login_failed) when it couldn't even try.
func begin_login() -> bool:
	if config == null or not config.auth_ready():
		_fail("sign-in isn't configured (config/online.json has no SpacetimeAuth client_id)")
		return false
	if not is_web() and not _start_listener():
		return false
	var pair: Dictionary = Oidc.make_pkce_pair(Crypto.new(), null)
	var state := Oidc.make_state(Crypto.new(), null)
	var redirect := _redirect_uri()
	_pending = {"verifier": str(pair.verifier), "state": state, "redirect": redirect,
		"sent_at": int(Time.get_unix_time_from_system())}
	if not _store(PENDING_PATH, LS_PENDING, _pending):
		_fail("can't store the login in progress on this device")
		return false
	var url := Oidc.authorize_url(str(_auth().authorize_url), {
		"response_type": "code",
		"client_id": str(_auth().client_id),
		"redirect_uri": redirect,
		"scope": str(_auth().get("scopes", "openid profile")),
		"state": state,
		"code_challenge": str(pair.challenge),
		"code_challenge_method": "S256",
	})
	if is_web():
		_js("window.location.href = '%s';" % _js_escape(url))
		return true
	if OS.shell_open(url) != OK:
		_fail("couldn't open a browser")
		return false
	return true


## Web: finishes a login the page came back from. Returns true if an exchange started.
func resume_if_pending() -> bool:
	if not is_web() or config == null or not config.auth_ready():
		return false
	var href := str(_js("window.location.href", true))
	if not href.contains("?"):
		return false
	return _finish_redirect(href)


static func pending_is_live(pending: Dictionary, now_seconds: int) -> bool:
	var sent := int(pending.get("sent_at", 0))
	return sent > 0 and now_seconds - sent <= PENDING_LIVE_SECONDS


func _finish_redirect(url: String) -> bool:
	var pending := _pending if not _pending.is_empty() else _load(PENDING_PATH, LS_PENDING)
	_clear_web_query()
	if pending.is_empty() or not pending_is_live(pending, int(Time.get_unix_time_from_system())):
		return false
	var got := Oidc.parse_response(url)
	var err := Oidc.redirect_error(got)
	if err != "":
		_wipe_pending()
		_fail("cancelled" if err == "access_denied" else "sign-in failed: %s" % err)
		return false
	var code := Oidc.redirect_code(got)
	if code == "" or not Oidc.state_matches(str(pending.get("state", "")), str(got.get("state", ""))):
		_wipe_pending()
		_fail("the sign-in redirect didn't match this login")
		return false
	var params := {
		"grant_type": "authorization_code", "code": code,
		"redirect_uri": str(pending.get("redirect", "")),
		"client_id": str(_auth().client_id), "code_verifier": str(pending.get("verifier", "")),
	}
	var e := _request.request(str(_auth().token_url),
		PackedStringArray(["Content-Type: application/x-www-form-urlencoded"]),
		HTTPClient.METHOD_POST, Oidc.form_body(params))
	if e != OK:
		_fail("couldn't request a token (%s)" % error_string(e))
		return false
	return true


func _on_token_response(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_wipe_pending()
	if result != HTTPRequest.RESULT_SUCCESS:
		_fail("couldn't reach SpacetimeAuth (result %d, HTTP %d)" % [result, code])
		return
	var answered := Oidc.parse_token_response(JSON.parse_string(body.get_string_from_utf8()))
	if str(answered.error) != "":
		_fail("SpacetimeAuth refused the sign-in: %s" % answered.error)
		return
	if str(answered.id_token) == "":
		_fail("SpacetimeAuth sent no id_token (is the openid scope enabled?)")
		return
	adopt_credential(str(answered.id_token), str(answered.refresh_token))
	signed_in.emit(display_name())


func adopt_credential(token: String, refresh := "") -> void:
	id_token = token
	refresh_token = refresh
	claims = Oidc.decode_jwt(token)
	_store(TOKEN_PATH, LS_TOKEN, {"id_token": token, "refresh_token": refresh})


## Loads the previous visit's token. True if it's still usable.
func load_saved() -> bool:
	var saved := _load(TOKEN_PATH, LS_TOKEN)
	id_token = str(saved.get("id_token", ""))
	refresh_token = str(saved.get("refresh_token", ""))
	claims = Oidc.decode_jwt(id_token)
	return has_credential()


func sign_out() -> void:
	id_token = ""
	refresh_token = ""
	claims = {}
	_wipe(TOKEN_PATH, LS_TOKEN)


# --- Desktop loopback ---------------------------------------------------------------

func _start_listener() -> bool:
	if _server != null and _server.is_listening():
		return true
	_server = TCPServer.new()
	var err := _server.listen(int(_auth().get("desktop_redirect_port", 8077)), "127.0.0.1")
	if err != OK:
		_fail("can't listen on 127.0.0.1:%s for the sign-in redirect" % _auth().get("desktop_redirect_port"))
		_server = null
		return false
	_bound_port = _server.get_local_port()
	return true


func _redirect_uri() -> String:
	if is_web():
		var configured := str(_auth().get("web_redirect_uri", ""))
		if configured != "":
			return configured
		return str(_js("window.location.origin + window.location.pathname", true))
	return "http://127.0.0.1:%d%s" % [_bound_port, str(_auth().get("desktop_redirect_path", "/callback"))]


func _process(_delta: float) -> void:
	if _server == null or not _server.is_listening():
		return
	if _reply != null:
		if _reply.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			_reply.put_data(BYE.to_utf8_buffer())
			_reply.disconnect_from_host()
		_reply = null
		_server.stop()
		_server = null
		return
	if not _server.is_connection_available():
		return
	var peer := _server.take_connection()
	var got: Array = peer.get_partial_data(4096)
	if got[0] != OK or (got[1] as PackedByteArray).is_empty():
		return
	var request_line := (got[1] as PackedByteArray).get_string_from_utf8().split("\n", false, 1)[0]
	var parts := request_line.split(" ", false)
	var target := "" if parts.size() < 2 else parts[1]
	if not target.begins_with(str(_auth().get("desktop_redirect_path", "/callback"))):
		return
	_reply = peer
	_finish_redirect("http://127.0.0.1%s" % target)


const BYE := "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n" \
	+ "<html><body style=\"font:16px system-ui;background:#111;color:#ddd;padding:2rem\">" \
	+ "Signed in. You can close this tab and return to the game.</body></html>\r\n"


# --- Platform plumbing ----------------------------------------------------------------

func _fail(reason: String) -> void:
	push_warning("AuthLogin: %s" % reason)
	login_failed.emit(reason)


func _js(script: String, ret := false) -> Variant:
	if not is_web():
		return null
	return JavaScriptBridge.eval(script, ret)


func _js_escape(s: String) -> String:
	return s.replace("\\", "\\\\").replace("'", "\\'")


func _clear_web_query() -> void:
	_js("history.replaceState(null, document.title, window.location.pathname);")


func _wipe_pending() -> void:
	_pending = {}
	_wipe(PENDING_PATH, LS_PENDING)


func _store(path: String, ls_key: String, data: Dictionary) -> bool:
	var text := JSON.stringify(data)
	if is_web():
		_js("try{localStorage.setItem('%s','%s');}catch(e){}" % [ls_key, _js_escape(text)])
		return str(_js("localStorage.getItem('%s')||''" % ls_key, true)) == text
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	return true


func _load(path: String, ls_key: String) -> Dictionary:
	var text := ""
	if is_web():
		text = str(_js("localStorage.getItem('%s')||''" % ls_key, true))
	elif FileAccess.file_exists(path):
		text = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text) if text != "" else null
	return parsed if parsed is Dictionary else {}


func _wipe(path: String, ls_key: String) -> void:
	if is_web():
		_js("localStorage.removeItem('%s');" % ls_key)
	elif FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
