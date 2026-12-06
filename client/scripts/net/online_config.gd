class_name OnlineConfig
extends RefCounted
## Reads res://config/online.json: which server and database to join, and the SpacetimeAuth
## client to sign in with. Command-line overrides (after `--`): --server=URL --db=NAME.

const PATH := "res://config/online.json"

var server := "http://127.0.0.1:3000"
var database := "dungeon"
var allow_dev_login := true
var auth: Dictionary = {}


static func load_default() -> OnlineConfig:
	var c := OnlineConfig.new()
	var text := FileAccess.get_file_as_string(PATH)
	var parsed: Variant = JSON.parse_string(text) if text != "" else null
	if parsed is Dictionary:
		c.server = str(parsed.get("server", c.server))
		c.database = str(parsed.get("database", c.database))
		c.allow_dev_login = bool(parsed.get("allow_dev_login", true))
		c.auth = parsed.get("auth", {})
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--server="):
			c.server = a.trim_prefix("--server=")
		elif a.begins_with("--db="):
			c.database = a.trim_prefix("--db=")
	return c


## Sign-in needs a SpacetimeAuth client id (create one in the SpacetimeAuth dashboard).
func auth_ready() -> bool:
	return str(auth.get("client_id", "")) != "" and str(auth.get("authorize_url", "")) != "" \
		and str(auth.get("token_url", "")) != ""
