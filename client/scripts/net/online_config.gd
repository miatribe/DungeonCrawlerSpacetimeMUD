class_name OnlineConfig
extends RefCounted
## Reads res://config/online.json: which server and database to join.
## Command-line overrides (after `--`): --server=URL --db=NAME.
## In a web build served from a real host (not localhost), the server is the page's origin + /api:
## the game's site serves SpacetimeDB under /api on the same domain.

const PATH := "res://config/online.json"

var server := "http://127.0.0.1:3000"
var database := "dungeon"


static func load_default() -> OnlineConfig:
	var c := OnlineConfig.new()
	var text := FileAccess.get_file_as_string(PATH)
	var parsed: Variant = JSON.parse_string(text) if text != "" else null
	if parsed is Dictionary:
		c.server = str(parsed.get("server", c.server))
		c.database = str(parsed.get("database", c.database))
	if OS.has_feature("web"):
		var origin: Variant = JavaScriptBridge.eval("window.location.origin", true)
		if origin is String and _is_public_origin(origin):
			c.server = origin + "/api"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--server="):
			c.server = a.trim_prefix("--server=")
		elif a.begins_with("--db="):
			c.database = a.trim_prefix("--db=")
	return c


## True for an http(s) origin that isn't this machine (local web previews keep online.json).
static func _is_public_origin(origin: String) -> bool:
	if not origin.begins_with("http"):
		return false
	var host := origin.get_slice("://", 1)
	return not (host.begins_with("localhost") or host.begins_with("127.0.0.1") or host.begins_with("[::1]"))
