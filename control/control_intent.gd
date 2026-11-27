extends RefCounted

var move: Vector2 = Vector2.ZERO
var look_delta: Vector2 = Vector2.ZERO
var walk: bool = false
var sprint: bool = false
var aim: bool = false
var focus_optic: bool = false
var primary_action: bool = false
var interact: bool = false
var swap_shoulder: bool = false
var cycle_camera_mode: bool = false
var equip_preset_request: StringName = &""

# Vehicle adapter channels
var throttle: float = 0.0
var brake: float = 0.0
var steer: float = 0.0


func reset() -> void:
	move = Vector2.ZERO
	look_delta = Vector2.ZERO
	walk = false
	sprint = false
	aim = false
	focus_optic = false
	primary_action = false
	interact = false
	swap_shoulder = false
	cycle_camera_mode = false
	equip_preset_request = &""
	throttle = 0.0
	brake = 0.0
	steer = 0.0


func duplicate_intent():
	var copy = get_script().new()
	copy.move = move.limit_length(1.0)
	copy.look_delta = look_delta
	copy.walk = walk
	copy.sprint = sprint
	copy.aim = aim
	copy.focus_optic = focus_optic
	copy.primary_action = primary_action
	copy.interact = interact
	copy.swap_shoulder = swap_shoulder
	copy.cycle_camera_mode = cycle_camera_mode
	copy.equip_preset_request = equip_preset_request
	copy.throttle = clampf(throttle, -1.0, 1.0)
	copy.brake = clampf(brake, 0.0, 1.0)
	copy.steer = clampf(steer, -1.0, 1.0)
	return copy
