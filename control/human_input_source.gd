extends RefCounted

const ControlIntentScript = preload("res://control/control_intent.gd")

var locked: bool = false
var _pending_look: Vector2 = Vector2.ZERO
var _swap_shoulder_queued: bool = false
var _cycle_camera_queued: bool = false
var _scope_toggled: bool = false
var _equip_request: StringName = &""
var _capture_click := false


func handle_input_event(event: InputEvent) -> void:
	if locked:
		return
	if event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_pending_look += event.relative
	elif event.is_action_pressed("swap_shoulder"):
		_swap_shoulder_queued = true
	elif InputMap.has_action("cycle_camera_mode") and event.is_action_pressed("cycle_camera_mode"):
		_cycle_camera_queued = true
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_F5:
				_cycle_camera_queued = true
			KEY_V:
				_scope_toggled = not _scope_toggled
			KEY_5:
				_equip_request = &"hands_free"
			KEY_6:
				_equip_request = &"parcel"
			KEY_7:
				_equip_request = &"ar_rifle"
			KEY_8:
				_equip_request = &"sniper_rifle"
	elif (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed
			and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED):
		capture_mouse()


func capture_mouse() -> void:
	_capture_click = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func sample_intent(_delta: float) -> ControlIntentScript:
	var intent := ControlIntentScript.new()
	if locked:
		_pending_look = Vector2.ZERO
		_swap_shoulder_queued = false
		_cycle_camera_queued = false
		_equip_request = &""
		return intent
	intent.move = Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	intent.look_delta = _pending_look
	_pending_look = Vector2.ZERO
	intent.walk = Input.is_action_pressed("walk")
	intent.sprint = Input.is_action_pressed("sprint") and not intent.walk
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	var primary_pressed := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	if not primary_pressed:
		_capture_click = false
	intent.aim = captured and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	intent.focus_optic = intent.aim and _scope_toggled
	intent.primary_action = captured and primary_pressed and not _capture_click
	intent.interact = Input.is_action_pressed("interact")
	intent.swap_shoulder = _swap_shoulder_queued
	_swap_shoulder_queued = false
	intent.cycle_camera_mode = _cycle_camera_queued
	_cycle_camera_queued = false
	intent.equip_preset_request = _equip_request
	_equip_request = &""
	intent.brake = 1.0 if Input.is_physical_key_pressed(KEY_SPACE) else 0.0
	return intent
