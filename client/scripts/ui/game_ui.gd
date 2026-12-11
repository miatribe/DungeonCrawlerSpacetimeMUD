class_name GameUi
extends CanvasLayer
## All 2D UI, built in code: the login, name, loading and login-code screens, the HUD (name, level, HP and XP
## bars, map), the message log and the chat box. Emits what the player chose; game.gd decides.

signal continue_pressed
signal new_account_pressed
signal code_submitted(code: String)
signal offline_pressed
## The player closed the "save your login code" screen.
signal code_saved
signal name_submitted(name: String)
signal chat_submitted(text: String)
## The chat box took or released focus (movement keys are off while typing).
signal typing_changed(typing: bool)

const LOG_LINES := 5
const LOG_SECONDS := 7.0
const CHAT_LINES := 8
const KIND_COLORS := {
	"info": Color(0.85, 0.85, 0.85), "message": Color(1, 0.93, 0.75), "warn": Color(1, 0.6, 0.3),
	"error": Color(1, 0.45, 0.4), "combat": Color(1, 0.75, 0.55), "level": Color(0.6, 1, 0.6),
	"death": Color(1, 0.35, 0.35), "custom": Color(0.7, 0.85, 1),
}

var hud: Label
var hp_bar: ProgressBar
var xp_bar: ProgressBar
var bars: VBoxContainer
var log_box: VBoxContainer
var chat_log: RichTextLabel
var chat_input: LineEdit
var chat_panel: PanelContainer
var hurt_flash: ColorRect
var loading_screen: ColorRect
var loading_label: Label
var _loading_text := ""
var _loading_tween: Tween

var login_panel: PanelContainer
var login_status: Label
var continue_button: Button
var new_button: Button
var code_input: LineEdit
var code_panel: PanelContainer
var code_label: Label
var name_panel: PanelContainer
var name_input: LineEdit
var name_error: Label

var _log: Array = []   # {text, kind, at}
var _chat: Array[String] = []


func _ready() -> void:
	layer = 10
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	hurt_flash = ColorRect.new()
	hurt_flash.set_anchors_preset(Control.PRESET_FULL_RECT)
	hurt_flash.color = Color(0.8, 0, 0, 0)
	hurt_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(hurt_flash)

	bars = VBoxContainer.new()
	bars.position = Vector2(12, 8)
	bars.custom_minimum_size = Vector2(260, 0)
	root.add_child(bars)
	hud = _label(18)
	bars.add_child(hud)
	hp_bar = _bar(Color(0.75, 0.15, 0.15))
	bars.add_child(hp_bar)
	xp_bar = _bar(Color(0.85, 0.7, 0.2))
	bars.add_child(xp_bar)
	set_bars_visible(false)

	log_box = VBoxContainer.new()
	log_box.anchor_left = 0.2
	log_box.anchor_right = 0.8
	log_box.anchor_top = 1.0
	log_box.anchor_bottom = 1.0
	log_box.offset_top = -190
	log_box.offset_bottom = -20
	log_box.alignment = BoxContainer.ALIGNMENT_END
	log_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(log_box)

	chat_panel = PanelContainer.new()
	chat_panel.anchor_top = 1.0
	chat_panel.anchor_bottom = 1.0
	chat_panel.offset_left = 10
	chat_panel.offset_right = 380
	chat_panel.offset_top = -230
	chat_panel.offset_bottom = -10
	chat_panel.self_modulate = Color(1, 1, 1, 0.55)
	root.add_child(chat_panel)
	var cv := VBoxContainer.new()
	chat_panel.add_child(cv)
	chat_log = RichTextLabel.new()
	chat_log.bbcode_enabled = true
	chat_log.scroll_following = true
	chat_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chat_log.add_theme_font_size_override("normal_font_size", 14)
	chat_log.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cv.add_child(chat_log)
	chat_input = LineEdit.new()
	chat_input.placeholder_text = "Enter to chat"
	chat_input.max_length = 200
	chat_input.text_submitted.connect(_on_chat_submitted)
	chat_input.focus_entered.connect(func() -> void: typing_changed.emit(true))
	chat_input.focus_exited.connect(func() -> void: typing_changed.emit(false))
	cv.add_child(chat_input)
	chat_panel.visible = false

	# Covers the HUD, chat and the half-built world; the login and code screens stay above it.
	loading_screen = ColorRect.new()
	loading_screen.set_anchors_preset(Control.PRESET_FULL_RECT)
	loading_screen.color = Color(0.02, 0.02, 0.03)
	loading_screen.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(loading_screen)
	var lc := VBoxContainer.new()
	lc.set_anchors_preset(Control.PRESET_CENTER)
	lc.grow_horizontal = Control.GROW_DIRECTION_BOTH
	lc.grow_vertical = Control.GROW_DIRECTION_BOTH
	lc.add_theme_constant_override("separation", 12)
	loading_screen.add_child(lc)
	lc.add_child(_title("Dungeon Crawler"))
	loading_label = _label(18)
	loading_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	loading_label.custom_minimum_size = Vector2(380, 0)
	lc.add_child(loading_label)
	loading_screen.visible = false

	login_panel = _panel(root)
	var lv: VBoxContainer = login_panel.get_child(0)
	lv.add_child(_title("Dungeon Crawler"))
	login_status = _label(16)
	login_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	login_status.custom_minimum_size = Vector2(380, 0)
	lv.add_child(login_status)
	continue_button = Button.new()
	continue_button.text = "Continue"
	continue_button.pressed.connect(func() -> void: continue_pressed.emit())
	lv.add_child(continue_button)
	new_button = Button.new()
	new_button.text = "New character"
	new_button.pressed.connect(func() -> void: new_account_pressed.emit())
	lv.add_child(new_button)
	var code_hint := _label(14)
	code_hint.text = "Have a login code?"
	lv.add_child(code_hint)
	var code_row := HBoxContainer.new()
	code_input = LineEdit.new()
	code_input.placeholder_text = "1234 5678"
	code_input.max_length = 12
	code_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	code_input.text_submitted.connect(func(t: String) -> void: code_submitted.emit(t))
	code_row.add_child(code_input)
	var code_go := Button.new()
	code_go.text = "Log in"
	code_go.pressed.connect(func() -> void: code_submitted.emit(code_input.text))
	code_row.add_child(code_go)
	lv.add_child(code_row)
	var offline := Button.new()
	offline.text = "Play the tutorial offline"
	offline.pressed.connect(func() -> void: offline_pressed.emit())
	lv.add_child(offline)

	code_panel = _panel(root)
	var cpv: VBoxContainer = code_panel.get_child(0)
	cpv.add_child(_title("Your login code"))
	code_label = _label(44)
	code_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	code_label.add_theme_color_override("font_color", Color(1, 0.9, 0.5))
	cpv.add_child(code_label)
	var code_text := _label(15)
	code_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	code_text.custom_minimum_size = Vector2(420, 0)
	code_text.text = "Write this down or save it somewhere safe. It's how you log in to this character " 		+ "from now on: on another device, or if this one forgets you. Anyone with the code can " 		+ "play as you, so keep it to yourself.

Type /code in chat to see it again."
	cpv.add_child(code_text)
	var copy := Button.new()
	copy.text = "Copy to clipboard"
	copy.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(code_label.text.replace(" ", ""))
		copy.text = "Copied")
	cpv.add_child(copy)
	var saved := Button.new()
	saved.text = "I've saved it"
	saved.pressed.connect(func() -> void:
		code_panel.visible = false
		copy.text = "Copy to clipboard"
		code_saved.emit())
	cpv.add_child(saved)
	code_panel.visible = false

	name_panel = _panel(root)
	var nv: VBoxContainer = name_panel.get_child(0)
	nv.add_child(_title("Choose a name"))
	var hint := _label(14)
	hint.text = "3-16 letters, digits, _ or -. Starts with a letter. Unique."
	nv.add_child(hint)
	name_input = LineEdit.new()
	name_input.max_length = 16
	name_input.text_submitted.connect(func(t: String) -> void: name_submitted.emit(t.strip_edges()))
	nv.add_child(name_input)
	name_error = _label(14)
	name_error.add_theme_color_override("font_color", KIND_COLORS.error)
	nv.add_child(name_error)
	var ok := Button.new()
	ok.text = "Start"
	ok.pressed.connect(func() -> void: name_submitted.emit(name_input.text.strip_edges()))
	nv.add_child(ok)
	name_panel.visible = false


func _label(size: int) -> Label:
	var l := Label.new()
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_font_size_override("font_size", size)
	return l


func _title(text: String) -> Label:
	var l := _label(28)
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _bar(color: Color) -> ProgressBar:
	var b := ProgressBar.new()
	b.custom_minimum_size = Vector2(240, 16)
	b.show_percentage = false
	var fill := StyleBoxFlat.new()
	fill.bg_color = color
	b.add_theme_stylebox_override("fill", fill)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.6)
	b.add_theme_stylebox_override("background", bg)
	var l := Label.new()
	l.set_anchors_preset(Control.PRESET_FULL_RECT)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 11)
	l.name = "Text"
	b.add_child(l)
	return b


func _panel(root: Control) -> PanelContainer:
	var p := PanelContainer.new()
	p.set_anchors_preset(Control.PRESET_CENTER)
	p.grow_horizontal = Control.GROW_DIRECTION_BOTH
	p.grow_vertical = Control.GROW_DIRECTION_BOTH
	var pad := StyleBoxFlat.new()
	pad.bg_color = Color(0.08, 0.08, 0.1, 0.92)
	pad.set_content_margin_all(18)
	pad.set_corner_radius_all(6)
	p.add_theme_stylebox_override("panel", pad)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	p.add_child(v)
	root.add_child(p)
	return p


# --- Screens ------------------------------------------------------------------------------

## `saved_login`: this device remembers a character, so offer Continue.
func show_login(status: String, saved_login: bool) -> void:
	login_status.text = status
	continue_button.visible = saved_login
	login_panel.visible = true
	name_panel.visible = false


func set_login_status(text: String) -> void:
	login_status.text = text


func show_name_prompt(error := "") -> void:
	login_panel.visible = false
	name_panel.visible = true
	name_error.text = error
	name_input.grab_focus()


func show_login_code(code: String) -> void:
	code_label.text = LoginStore.pretty_code(code)
	code_panel.visible = true


func is_code_shown() -> bool:
	return code_panel.visible


## Leaves the login-code screen up: it has to be closed on purpose.
func hide_screens() -> void:
	login_panel.visible = false
	name_panel.visible = false


## Puts the loading screen up at once (no fade in), over the HUD, chat and world.
func show_loading(text := "Loading") -> void:
	if _loading_tween != null:
		_loading_tween.kill()
		_loading_tween = null
	_loading_text = text
	loading_screen.modulate.a = 1.0
	loading_screen.visible = true
	_update_loading_label()


## Fades the loading screen out.
func hide_loading() -> void:
	if not loading_screen.visible or _loading_tween != null:
		return
	_loading_tween = create_tween()
	_loading_tween.tween_property(loading_screen, "modulate:a", 0.0, 0.3)
	_loading_tween.tween_callback(func() -> void:
		loading_screen.visible = false
		_loading_tween = null)


func is_loading() -> bool:
	return loading_screen.visible and _loading_tween == null


func _update_loading_label() -> void:
	var dots := int(Time.get_ticks_msec() / 400) % 4
	loading_label.text = _loading_text + ".".repeat(dots) + " ".repeat(3 - dots)


func set_bars_visible(on: bool) -> void:
	hp_bar.visible = on
	xp_bar.visible = on


func set_chat_visible(on: bool) -> void:
	chat_panel.visible = on


# --- HUD ------------------------------------------------------------------------------------

func set_hud(text: String) -> void:
	hud.text = text


func set_stats(hp: int, max_hp: int, level: int, total_xp: int) -> void:
	set_bars_visible(true)
	hp_bar.max_value = maxi(1, max_hp)
	hp_bar.value = hp
	(hp_bar.get_node("Text") as Label).text = "HP %d / %d" % [hp, max_hp]
	var prog := Progression.level_progress(level, total_xp)
	xp_bar.max_value = maxi(1, prog.y)
	xp_bar.value = prog.x if prog.y > 0 else 1
	(xp_bar.get_node("Text") as Label).text = "Level %d   XP %d / %d" % [level, prog.x, prog.y] if prog.y > 0 \
		else "Level %d (max)" % level


func flash_hurt() -> void:
	hurt_flash.color.a = 0.35
	var t := create_tween()
	t.tween_property(hurt_flash, "color:a", 0.0, 0.4)


func show_message(text: String, kind := "message") -> void:
	print("[%s] %s" % [kind, text])
	_log.append({"text": text, "kind": kind, "at": Time.get_ticks_msec()})
	while _log.size() > LOG_LINES:
		_log.pop_front()
	_rebuild_log()


## Makes player text inert in a BBCode label: an opening bracket becomes the [lb] tag, so
## nothing a player types can start a tag (sizes, colours, fake "[b]Name[/b]:" lines).
static func bbcode_escape(text: String) -> String:
	return text.replace("[", "[lb]")


func add_chat(sender: String, text: String) -> void:
	print("[chat] %s: %s" % [sender, text])
	_chat.append("[b]%s[/b]: %s" % [bbcode_escape(sender), bbcode_escape(text)])
	while _chat.size() > 50:
		_chat.pop_front()
	chat_log.text = "\n".join(_chat.slice(maxi(0, _chat.size() - CHAT_LINES)))


func _process(_delta: float) -> void:
	if loading_screen.visible:
		_update_loading_label()
	var now := Time.get_ticks_msec()
	var changed := false
	while not _log.is_empty() and now - int(_log[0].at) > LOG_SECONDS * 1000:
		_log.pop_front()
		changed = true
	if changed:
		_rebuild_log()


func _rebuild_log() -> void:
	for c in log_box.get_children():
		c.queue_free()
	for entry: Dictionary in _log:
		var l := _label(19)
		l.text = entry.text
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_color_override("font_color", KIND_COLORS.get(entry.kind, Color.WHITE))
		log_box.add_child(l)


func _unhandled_input(event: InputEvent) -> void:
	if not chat_panel.visible or not (event is InputEventKey) or not event.pressed or event.echo:
		return
	var k := event as InputEventKey
	if k.physical_keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_T] and not chat_input.has_focus():
		chat_input.grab_focus()
		get_viewport().set_input_as_handled()


func _input(event: InputEvent) -> void:
	if chat_input.has_focus() and event is InputEventKey and event.pressed \
			and (event as InputEventKey).physical_keycode == KEY_ESCAPE:
		chat_input.text = ""
		chat_input.release_focus()
		get_viewport().set_input_as_handled()


func _on_chat_submitted(text: String) -> void:
	var t := text.strip_edges()
	chat_input.text = ""
	chat_input.release_focus()
	if t != "":
		chat_submitted.emit(t)
