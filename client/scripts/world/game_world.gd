class_name GameWorld
extends RefCounted
## What the view and input talk to: the player's GridActor plus action requests. LocalWorld
## runs the rules itself (the solo tutorial); OnlineWorld sends them to the server as reducer
## calls and updates the actor from the player's row.

## The actor changed. `motion` is "spawn", "step", "fall", "climb", "turn", "bump",
## "teleport", "attack", "hurt" or "death".
signal actor_changed(actor: GridActor, motion: String)
## Feedback text for the player ("The door is closed.").
signal info(text: String)

var map: DcmmMap
var player := GridActor.new()


## Whether the player may act now (the action window is open and nothing is in flight).
func can_act(now_ms: int) -> bool:
	return MoveRules.can_act(now_ms, player.next_action_at)


## `dir` is an absolute horizontal direction. Returns true if the request was made.
func request_move(_dir: String, _now_ms: int, _allow_bump := true) -> bool:
	return false


## Turn by `delta` quarter turns (+1 right, -1 left).
func request_turn(_delta: int, _now_ms: int) -> bool:
	return false


func request_use(_now_ms: int) -> bool:
	return false


func request_attack(_now_ms: int) -> bool:
	return false
