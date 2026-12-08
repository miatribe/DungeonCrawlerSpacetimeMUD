class_name OnlineConfig
extends RefCounted
## Reads res://config/online.json: which server and database to join.
## Command-line overrides (after `--`): --server=URL --db=NAME.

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
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--server="):
			c.server = a.trim_prefix("--server=")
		elif a.begins_with("--db="):
			c.database = a.trim_prefix("--db=")
	return c
