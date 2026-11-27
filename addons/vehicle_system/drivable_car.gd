class_name DrivableCar
extends VehicleBody3D

## Spec-driven drivable VehicleBody3D (+Z forward in Godot) with VehicleCatalog tuning,
## speed-sensitive steering, headlights, [F] enter/exit, and optional ControlIntent/ControlSession driver adapter.

const VehCat := preload("res://addons/vehicle_system/vehicle_catalog.gd")
const VehBuilder := preload("res://addons/vehicle_system/vehicle_body_builder.gd")
const VehicleLights := preload("res://addons/vehicle_system/vehicle_lights.gd")
const DriverAdapter := preload("res://addons/vehicle_system/vehicle_driver_adapter.gd")

signal exit_requested(car: DrivableCar)
signal driving_started(car: DrivableCar)

const MOUSE_SENS := 0.0024

var vehicle_type: String = "SEDAN"
var car_color: Color = Color("#ef4444")
var display_mode: bool = false
var display_slot_id: int = -1
var spec: Dictionary = {}
var lights: VehicleLights
var _automatic_lights := false
var _lights_overridden := false

var max_engine_force := 3400.0
var max_brake_force := 110.0
var max_steer := 0.44
var min_steer_at_speed := 0.17
var max_speed_mps := 28.0

var is_occupied := false
var controls_enabled := false
var crashed_free_roll := false
var _crashed_free_roll_timer := 0.0

var cam_pivot: Node3D
var spring_arm: SpringArm3D
var cam: Camera3D
var look_yaw := 0.0
var look_pitch := deg_to_rad(-14.0)
var pressed_keys: Dictionary = {}

# Optional ControlIntent/ControlSession driver adapter
var driver_adapter: DriverAdapter = DriverAdapter.new()
var _prev_intent_interact := false

# Optional test overrides for headless physics verification
var test_throttle := 0.0
var test_steer := 0.0
var test_handbrake := false
var use_test_inputs := false


func _ready() -> void:
	add_to_group("drivable_car")
	spec = VehCat.spec_for(vehicle_type)
	mass = float(spec.get("mass", 1250.0))
	max_engine_force = float(spec.get("engine_force", 3400.0))
	max_brake_force = float(spec.get("brake_force", 110.0))
	max_steer = float(spec.get("steer_max", 0.44))
	min_steer_at_speed = float(spec.get("min_steer", 0.17))
	max_speed_mps = float(spec.get("max_speed", 28.0))
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = spec.get("com_offset", Vector3(0.0, -0.25, 0.0))
	lights = VehBuilder.build_drivable_body(self, car_color, vehicle_type)
	lights.set_enabled(is_occupied and _automatic_lights)
	_build_camera()
	if not is_occupied and not controls_enabled:
		brake = max_brake_force * 1.5


func set_controls_enabled(enabled: bool) -> void:
	controls_enabled = enabled
	pressed_keys.clear()
	_prev_intent_interact = false
	if enabled:
		crashed_free_roll = false
		_crashed_free_roll_timer = 0.0
	else:
		engine_force = 0.0
		steering = 0.0
		brake = 2.5 if crashed_free_roll else max_brake_force * 1.5


func set_crashed_free_roll(enabled: bool, duration: float = 2.5) -> void:
	crashed_free_roll = enabled
	_crashed_free_roll_timer = duration if enabled else 0.0
	if not controls_enabled:
		engine_force = 0.0
		steering = 0.0
		brake = 2.5 if enabled else max_brake_force * 1.5


func set_intent_source(source: RefCounted) -> void:
	driver_adapter.attach_source(self, source)
	_prev_intent_interact = false


func set_control_session(session: RefCounted) -> void:
	driver_adapter.bind_session(session)
	_prev_intent_interact = false


func clear_intent_source() -> void:
	driver_adapter.detach()
	_prev_intent_interact = false


func set_automatic_lights(enabled: bool) -> void:
	_automatic_lights = enabled
	if lights != null and is_occupied and not _lights_overridden:
		lights.set_enabled(enabled)


func toggle_lights() -> void:
	if is_occupied and controls_enabled and lights != null:
		_lights_overridden = true
		lights.set_enabled(not lights.visible)


func set_occupied(occupied: bool) -> void:
	if is_occupied != occupied:
		_lights_overridden = false
	is_occupied = occupied
	set_controls_enabled(occupied)
	if lights != null and not _lights_overridden:
		lights.set_enabled(occupied and _automatic_lights)
	if cam:
		cam.current = occupied
	if occupied:
		look_yaw = 0.0
		look_pitch = deg_to_rad(-14.0)
		if display_mode:
			display_mode = false
		driving_started.emit(self)
		_update_camera_pivot()


func get_exit_position() -> Vector3:
	var half_w := float(spec.get("body_w", 1.90)) * 0.5 + 0.95
	return global_position + global_transform.basis.x * half_w + Vector3.UP * 0.45


func _input(event: InputEvent) -> void:
	if not is_occupied or not controls_enabled or driver_adapter.has_active_session():
		return
	if event is InputEventKey and event.physical_keycode != 0:
		if event.pressed:
			pressed_keys[event.physical_keycode] = true
		else:
			pressed_keys.erase(event.physical_keycode)


func _unhandled_input(event: InputEvent) -> void:
	if not is_occupied or not controls_enabled or driver_adapter.has_active_session():
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		look_yaw -= event.relative.x * MOUSE_SENS
		look_pitch = clampf(look_pitch - event.relative.y * MOUSE_SENS, deg_to_rad(-50.0), deg_to_rad(15.0))
		_update_camera_pivot()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		exit_requested.emit(self)
		get_viewport().set_input_as_handled()


func _physics_process(delta: float) -> void:
	if crashed_free_roll and _crashed_free_roll_timer > 0.0:
		_crashed_free_roll_timer -= delta
		if _crashed_free_roll_timer <= 0.0:
			crashed_free_roll = false

	var throttle_in := 0.0
	var steer_in := 0.0
	var brake_in := 0.0
	var handbrake := false

	if use_test_inputs:
		throttle_in = test_throttle
		steer_in = test_steer
		handbrake = test_handbrake
	elif not controls_enabled:
		engine_force = 0.0
		steering = 0.0
		brake = 2.5 if crashed_free_roll else max_brake_force * 1.5
		return
	elif driver_adapter.has_active_session():
		var ctrl := driver_adapter.step(delta)
		throttle_in = float(ctrl.get("throttle", 0.0))
		steer_in = float(ctrl.get("steer", 0.0))
		brake_in = float(ctrl.get("brake", 0.0))
		handbrake = bool(ctrl.get("handbrake", false))
		var look_delta := ctrl.get("look_delta", Vector2.ZERO) as Vector2
		if look_delta != Vector2.ZERO:
			look_yaw -= look_delta.x * MOUSE_SENS
			look_pitch = clampf(look_pitch - look_delta.y * MOUSE_SENS, deg_to_rad(-50.0), deg_to_rad(15.0))
			_update_camera_pivot()
		var interact_now := bool(ctrl.get("interact", false))
		if interact_now and not _prev_intent_interact and is_occupied:
			exit_requested.emit(self)
		_prev_intent_interact = interact_now
	elif is_occupied:
		throttle_in = float(_key(KEY_W) or _key(KEY_UP)) - float(_key(KEY_S) or _key(KEY_DOWN))
		steer_in = float(_key(KEY_A) or _key(KEY_LEFT)) - float(_key(KEY_D) or _key(KEY_RIGHT))
		handbrake = _key(KEY_SPACE)
	else:
		engine_force = 0.0
		steering = 0.0
		brake = max_brake_force * 1.5
		return

	apply_drive_controls(throttle_in, steer_in, brake_in, handbrake, delta)


func apply_drive_controls(throttle_in: float, steer_in: float, brake_in: float, handbrake: bool, delta: float) -> void:
	# VehicleBody3D forward axis is +Z
	var fwd_speed := linear_velocity.dot(global_transform.basis.z)
	var speed_t := clampf(absf(fwd_speed) / max_speed_mps, 0.0, 1.0)
	var max_steer_now := lerpf(max_steer, min_steer_at_speed, speed_t)
	steering = move_toward(steering, steer_in * max_steer_now, delta * 3.2)

	if handbrake:
		engine_force = 0.0
		brake = max_brake_force
	elif brake_in > 0.05:
		engine_force = 0.0
		brake = max_brake_force * clampf(brake_in, 0.0, 1.0)
	elif throttle_in > 0.1:
		brake = 0.0
		engine_force = max_engine_force * clampf(throttle_in, 0.0, 1.0) if fwd_speed < max_speed_mps else 0.0
	elif throttle_in < -0.1:
		if fwd_speed > 1.5:
			engine_force = 0.0
			brake = max_brake_force * 0.85
		else:
			brake = 0.0
			engine_force = -max_engine_force * 0.55 * clampf(-throttle_in, 0.0, 1.0) if fwd_speed > -12.0 else 0.0
	else:
		engine_force = 0.0
		brake = 6.0

	if is_occupied and absf(fwd_speed) > 3.0 and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		look_yaw = lerp_angle(look_yaw, 0.0, delta * 1.4)
		_update_camera_pivot()


func _update_camera_pivot() -> void:
	if cam_pivot:
		# +PI rotates SpringArm (-Z) to extend behind the car (-Z) while Camera3D looks forward (+Z)
		cam_pivot.rotation = Vector3(look_pitch, PI + look_yaw, 0.0)


func _key(k: int) -> bool:
	return pressed_keys.has(k) or Input.is_physical_key_pressed(k)


func _build_camera() -> void:
	cam_pivot = Node3D.new()
	cam_pivot.position = Vector3(0.0, 1.45, 0.0)
	add_child(cam_pivot)

	spring_arm = SpringArm3D.new()
	spring_arm.spring_length = 6.5
	spring_arm.collision_mask = 1
	cam_pivot.add_child(spring_arm)

	cam = Camera3D.new()
	cam.far = 2000.0
	cam.current = false
	spring_arm.add_child(cam)
	_update_camera_pivot()
