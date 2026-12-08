class_name LoginStore
extends RefCounted
## Where this device keeps its SpacetimeDB token (a file in user://, or localStorage on the
## web), and how login codes are made and written. The code is the player's way back in on
## another device; the token is what actually connects.

const DEFAULT_PATH := "user://login_token.txt"
const CODE_LENGTH := 8


static func _ls_key(path: String) -> String:
	return "dungeon.token:" + path


static func _js_escape(s: String) -> String:
	return s.replace("\\", "\\\\").replace("'", "\'")


static func load_token(path := DEFAULT_PATH) -> String:
	if OS.has_feature("web"):
		return str(JavaScriptBridge.eval("localStorage.getItem('%s')||''" % _js_escape(_ls_key(path)), true)).strip_edges()
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path).strip_edges()


static func has_token(path := DEFAULT_PATH) -> bool:
	return load_token(path) != ""


static func save_token(token: String, path := DEFAULT_PATH) -> void:
	if OS.has_feature("web"):
		JavaScriptBridge.eval("try{localStorage.setItem('%s','%s');}catch(e){}" % [_js_escape(_ls_key(path)), _js_escape(token)])
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(token)


## A random code of CODE_LENGTH digits (leading zeros allowed).
static func make_code() -> String:
	var crypto := Crypto.new()
	var code := ""
	while code.length() < CODE_LENGTH:
		for b in crypto.generate_random_bytes(CODE_LENGTH):
			if b < 250 and code.length() < CODE_LENGTH:  # 250 = 25 * 10, so no digit is favoured
				code += str(b % 10)
	return code


## Keeps only the digits, so "1234 5678" and "1234-5678" both work.
static func clean_code(text: String) -> String:
	var out := ""
	for c in text:
		if c >= "0" and c <= "9":
			out += c
	return out


## "12345678" -> "1234 5678", easier to read back and copy down.
static func pretty_code(code: String) -> String:
	if code.length() != CODE_LENGTH:
		return code
	return code.substr(0, 4) + " " + code.substr(4)
