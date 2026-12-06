class_name MoveRules
extends RefCounted
## Timing rules shared by players and enemies, locally and (mirrored in C#) on
## the server: one action per cooldown, and acting early never makes anyone
## faster because the next slot is counted from max(now, NextActionAt).

const STEP_MS := 300    ## one grid step
const TURN_MS := 150    ## quarter turn
const USE_MS := 250     ## use a door, lever, prop
const FALL_MS := 220    ## drop one level
const CLIMB_MS := 450   ## climb one level on a ladder
const BUMP_MS := 200    ## walking into a wall or closed door
## How early an action may be requested before the current one ends. The client
## queues held input inside this window so steps chain without a gap.
const QUEUE_WINDOW_MS := 60


static func can_act(now_ms: int, next_action_at: int) -> bool:
	return now_ms >= next_action_at - QUEUE_WINDOW_MS


static func next_action_after(now_ms: int, next_action_at: int, duration_ms: int) -> int:
	return maxi(now_ms, next_action_at) + duration_ms
