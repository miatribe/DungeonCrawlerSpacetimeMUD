## Headless codegen: godot --headless --path spikes/sdk --script res://tools/codegen_cli.gd -- <schema.json> <db_name>
## Mirrors SpacetimePlugin._on_generate_schema without the editor dock. The schema comes from
## GET /v1/database/<db>/schema?version=10, fetched beforehand with curl.
extends SceneTree


func _init() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if args.size() < 2:
		printerr("usage: -- <schema.json> <db_name>")
		quit(1)
		return
	var json_text: String = FileAccess.get_file_as_string(args[0])
	var db_name: String = args[1]
	var mc := SpacetimeDBModuleConfig.new()
	mc.name = db_name
	mc.alias = db_name.replace("-", "_")
	mc.unparsed_module_schema = json_text
	var pc := SpacetimeDBPluginConfig.new()
	pc.uri = "http://127.0.0.1:3000"
	pc.module_configs[mc.alias] = mc
	var codegen := SpacetimeCodegen.new(SpacetimePlugin.BINDINGS_SCHEMA_PATH)
	codegen._plugin_config = pc
	var files: Array[String] = codegen.generate_bindings()
	print("generated %d files" % files.size())
	quit(0 if files.size() > 0 else 1)
