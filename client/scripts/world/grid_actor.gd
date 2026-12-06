class_name GridActor
extends RefCounted
## Grid position and action timing for a player or an enemy. Mirrors the
## movement columns of the server's Player and Enemy rows.

var cell := Vector3i.ZERO
var facing := 0              ## index into DcmmMap.FACINGS
var move_started_at := 0     ## ms, when the current motion started
var next_action_at := 0      ## ms, when the current motion ends / next action may start


func facing_name() -> String:
	return DcmmMap.FACINGS[facing]
