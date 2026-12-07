class_name PlayerInput
extends Node
## Reads first-person controls and turns them into LocalWorld requests with
## absolute directions. A held movement key repeats as soon as the action window opens;
## turning, use and attack happen once per press. A press that arrives slightly early is
## buffered briefly instead of dropped.

const BUFFER_MS := 250

const BINDINGS := {
	"move_forward": [KEY_W, KEY_UP],
	"move_back": [KEY_S, KEY_DOWN],
	"strafe_left": [KEY_A],
	"strafe_right": [KEY_D],
	"turn_left": [KEY_Q, KEY_LEFT],
	"turn_right": [KEY_E, KEY_RIGHT],
	"use": [KEY_SPACE],
	"attack": [KEY_F],
}
## Relative move -> quarter turns from facing.
const MOVE_OFFSET := {"move_forward": 0, "strafe_right": 1, "move_back": 2, "strafe_left": 3}

var world: GameWorld
## Set while a text box has focus, so typing doesn't walk.
var enabled := true
var _buffered := ""
var _buffered_at := 0


static func register_actions() -> void:
	for action: String in BINDINGS:
		if InputMap.has_action(action):
			continue
		InputMap.add_action(action)
		for key: Key in BINDINGS[action]:
			var ev := InputEventKey.new()
			ev.physical_keycode = key
			InputMap.action_add_event(action, ev)


func _ready() -> void:
	register_actions()


func _process(_delta: float) -> void:
	if world == null or not enabled:
		_buffered = ""
		return
	var now := Time.get_ticks_msec()
	for action: String in BINDINGS:
		if Input.is_action_just_pressed(action):
			_buffered = action
			_buffered_at = now
	if _buffered != "" and now - _buffered_at > BUFFER_MS:
		_buffered = ""
	if not world.can_act(now):
		return
	if _buffered != "":
		var action := _buffered
		_buffered = ""
		_perform(action, now, true)
		return
	# Held movement keys repeat (no bump spam against walls). Turns, use and attack don't:
	# one per press.
	for action: String in ["move_forward", "move_back", "strafe_left", "strafe_right"]:
		if Input.is_action_pressed(action) and _perform(action, now, false):
			return


## Scripted input for tests and screenshots: F/B/L/R move, < > turn, U use, X attack.
static func scripted(w: GameWorld, c: String, now: int) -> bool:
	var f := w.player.facing
	match c:
		"F": return w.request_move(DcmmMap.FACINGS[f], now)
		"B": return w.request_move(DcmmMap.FACINGS[(f + 2) % 4], now)
		"L": return w.request_move(DcmmMap.FACINGS[(f + 3) % 4], now)
		"R": return w.request_move(DcmmMap.FACINGS[(f + 1) % 4], now)
		"<": return w.request_turn(-1, now)
		">": return w.request_turn(1, now)
		"U": return w.request_use(now)
		"X": return w.request_attack(now)
	return false


func _perform(action: String, now: int, allow_bump: bool) -> bool:
	match action:
		"turn_left":
			return world.request_turn(-1, now)
		"turn_right":
			return world.request_turn(1, now)
		"use":
			return world.request_use(now)
		"attack":
			return world.request_attack(now)
		_:
			var dir: String = DcmmMap.FACINGS[(world.player.facing + MOVE_OFFSET[action]) % 4]
			return world.request_move(dir, now, allow_bump)
