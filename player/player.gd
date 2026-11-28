extends CharacterBody3D

const ControlIntentScript = preload("res://control/control_intent.gd")
const ControlSessionScript = preload("res://control/control_session.gd")
const EquipmentComponentScript = preload("res://control/equipment_component.gd")
const EquipmentPresenterScript = preload("res://control/equipment_presenter.gd")
const HumanInputSourceScript = preload("res://control/human_input_source.gd")
const SmartCameraRigScript = preload("res://addons/smart_camera/smart_camera_rig.gd")

@export var walk_speed := 1.5
@export var move_speed := 2.35
@export var sprint_speed := 4.2
@export var acceleration := 10.0
@export var deceleration := 15.0
@export var mouse_sensitivity := 0.0025

@onready var avatar: Node3D = $Avatar
@onready var camera_yaw: Node3D = $CameraYaw
@onready var arm: Node3D = $CameraYaw/CameraPitch
@onready var camera_rig: SmartCameraRigScript = $SmartCameraRig
@onready var camera: Camera3D = $SmartCameraRig/Camera
@onready var animator: AnimationPlayer = avatar.find_child("AnimationPlayer", true, false) as AnimationPlayer
@onready var _ground_collision_layer := collision_layer
@onready var _ground_collision_mask := collision_mask

var developer_flying := false
var developer_speed_scale := 1.0
var developer_input_locked := false:
	set(value):
		developer_input_locked = value
		if _human_input:
			_human_input.locked = value

var is_driving := false
var active_vehicle: Node3D = null

var control_session: ControlSessionScript = ControlSessionScript.new()
var equipment: EquipmentComponentScript
var equipment_presenter: EquipmentPresenterScript
var _human_input: HumanInputSourceScript = HumanInputSourceScript.new()
var _shoulder := 1.0
var _animation: StringName
var _last_synced_yaw := 0.0
var _last_synced_pitch := -0.24
var _last_player_pos := Vector3.ZERO


func _ready() -> void:
	equipment = find_child("Equipment", false, false) as EquipmentComponentScript
	if equipment == null:
		equipment = EquipmentComponentScript.new()
		equipment.name = "Equipment"
		add_child(equipment)
	equipment_presenter = avatar.find_child("EquipmentPresenter", false, false) as EquipmentPresenterScript
	if equipment_presenter == null:
		equipment_presenter = EquipmentPresenterScript.new()
		equipment_presenter.name = "EquipmentPresenter"
		avatar.add_child(equipment_presenter)
	equipment_presenter.setup(equipment, true)
	_human_input.locked = developer_input_locked
	if control_session.intent_source == null:
		control_session.attach(self, _human_input)
	if animator:
		for clip in [&"idle", &"walk"]:
			if animator.has_animation(clip):
				animator.get_animation(clip).loop_mode = Animation.LOOP_LINEAR
		_play_animation(&"idle")

	camera_rig.setup(self, camera)
	camera_rig.bind_avatar(avatar, [equipment_presenter])
	camera_rig.set_look_angles(camera_yaw.rotation.y, arm.rotation.x)
	_last_synced_yaw = camera_rig.yaw
	_last_synced_pitch = camera_rig.pitch
	_last_player_pos = global_position
	camera_rig.step(0.0)

	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func set_intent_source(source: RefCounted) -> void:
	control_session.attach(self, source if source != null else _human_input)


func get_human_input() -> HumanInputSourceScript:
	return _human_input


func equip_item(preset_id: StringName) -> void:
	if equipment:
		equipment.equip_preset(preset_id)


func cycle_camera_mode() -> int:
	return camera_rig.cycle_mode()


func set_camera_mode(new_mode: int) -> void:
	camera_rig.set_mode(new_mode)


func enter_vehicle_state(car: Node3D) -> void:
	if car == null:
		return
	if developer_flying:
		set_developer_flight(false)
	is_driving = true
	active_vehicle = car
	velocity = Vector3.ZERO
	# Keep Layer 2 active so mission arrival Areas (CustomsArrival / CivicArrival) still trigger,
	# while zeroing collision_mask so Player never collides with the car chassis or walls.
	collision_layer = _ground_collision_layer
	collision_mask = 0
	avatar.visible = false
	global_position = car.global_position
	reset_physics_interpolation()
	if camera_rig:
		camera_rig.set_equipment_state(false, false, 66.0)
		camera_rig.attach_to_vehicle(car, 0.35)
		camera_yaw.rotation.y = camera_rig.yaw
		arm.rotation.x = camera_rig.pitch
		_last_synced_yaw = camera_rig.yaw
		_last_synced_pitch = camera_rig.pitch
	_last_player_pos = global_position


func exit_vehicle_state(exit_pos: Vector3) -> void:
	is_driving = false
	active_vehicle = null
	velocity = Vector3.ZERO
	collision_layer = _ground_collision_layer
	collision_mask = _ground_collision_mask
	avatar.visible = true
	global_position = exit_pos
	reset_physics_interpolation()
	if control_session.intent_source == null:
		control_session.attach(self, _human_input)
	else:
		control_session.attach(self, control_session.intent_source)
	if camera_rig:
		camera_rig.detach_from_vehicle(0.30)
		camera_yaw.rotation.y = camera_rig.yaw
		arm.rotation.x = camera_rig.pitch
		_last_synced_yaw = camera_rig.yaw
		_last_synced_pitch = camera_rig.pitch
	_last_player_pos = global_position


func _unhandled_input(event: InputEvent) -> void:
	if developer_input_locked:
		return
	if control_session.intent_source == _human_input:
		_human_input.handle_input_event(event)


func _physics_process(delta: float) -> void:
	if is_driving:
		if active_vehicle != null and is_instance_valid(active_vehicle):
			global_position = active_vehicle.global_position
			avatar.global_rotation.y = active_vehicle.global_rotation.y
			var drive_intent: ControlIntentScript = control_session.current_intent
			if drive_intent != null and not developer_input_locked:
				if drive_intent.cycle_camera_mode:
					camera_rig.cycle_mode()
					drive_intent.cycle_camera_mode = false
				if drive_intent.look_delta != Vector2.ZERO:
					camera_rig.apply_look_delta(drive_intent.look_delta, mouse_sensitivity)
					drive_intent.look_delta = Vector2.ZERO
			camera_rig.collision_enabled = true
			camera_rig.step(delta)
			camera_yaw.rotation.y = camera_rig.yaw
			arm.rotation.x = camera_rig.pitch
			_last_synced_yaw = camera_rig.yaw
			_last_synced_pitch = camera_rig.pitch
			_last_player_pos = global_position
		return

	# Detect external yaw/pitch edits (e.g. developer/tools.gd bookmarks or traversal smoke tests)
	if not is_equal_approx(camera_yaw.rotation.y, _last_synced_yaw) or not is_equal_approx(arm.rotation.x, _last_synced_pitch):
		camera_rig.set_look_angles(camera_yaw.rotation.y, arm.rotation.x)
	# Detect external teleports so camera snaps cleanly without interpolation streaking
	if global_position.distance_squared_to(_last_player_pos) > 9.0:
		camera_rig.snap_to_target()

	var intent: ControlIntentScript = control_session.step(delta)
	if developer_input_locked:
		intent.reset()
	if intent.equip_preset_request != &"":
		equip_item(intent.equip_preset_request)
	if equipment:
		equipment.update_from_intent(intent)

	if intent.swap_shoulder:
		_shoulder = camera_rig.swap_shoulder()
	if intent.cycle_camera_mode:
		camera_rig.cycle_mode()
	if intent.look_delta != Vector2.ZERO:
		var sens := mouse_sensitivity * (equipment.get_sensitivity_scale() if equipment else 1.0)
		camera_rig.apply_look_delta(intent.look_delta, sens)

	camera_yaw.rotation.y = camera_rig.yaw
	arm.rotation.x = camera_rig.pitch
	_last_synced_yaw = camera_rig.yaw
	_last_synced_pitch = camera_rig.pitch

	var direction := camera_yaw.global_basis * Vector3(intent.move.x, 0.0, intent.move.y)
	if developer_flying:
		if not developer_input_locked:
			direction.y = float(Input.is_physical_key_pressed(KEY_SPACE)) - float(intent.walk)
		velocity = direction.limit_length() * 12.0 * developer_speed_scale
		global_position += velocity * delta
		_play_animation(&"idle")
		_update_camera(delta)
		_last_player_pos = global_position
		return

	var target_speed := move_speed
	if intent.walk:
		target_speed = walk_speed
	elif intent.sprint and (equipment == null or equipment.can_sprint()):
		target_speed = sprint_speed
	if equipment:
		target_speed *= equipment.get_speed_scale()
	target_speed *= developer_speed_scale

	var rate := acceleration if direction.length_squared() > 0.001 else deceleration
	var horizontal := Vector2(velocity.x, velocity.z)
	horizontal = horizontal.move_toward(Vector2(direction.x, direction.z) * target_speed, rate * delta)
	velocity.x = horizontal.x
	velocity.z = horizontal.y
	if not is_on_floor():
		velocity += get_gravity() * delta
	move_and_slide()

	var strafe_facing := (equipment != null and equipment.should_strafe_facing()) or camera_rig.is_first_person_view()
	if strafe_facing:
		var forward := -camera_yaw.global_basis.z
		avatar.rotation.y = lerp_angle(avatar.rotation.y, atan2(forward.x, forward.z), minf(delta * 15.0, 1.0))
	elif direction.length_squared() > 0.015:
		# The imported avatar faces +Z. Camera yaw and body facing are independent.
		avatar.rotation.y = lerp_angle(avatar.rotation.y, atan2(direction.x, direction.z), minf(delta * 13.0, 1.0))
	var movement := get_real_velocity()
	var actual_speed := Vector2(movement.x, movement.z).length()
	_play_animation(&"walk" if actual_speed > 0.16 else &"idle")
	if animator:
		animator.speed_scale = clampf(actual_speed / 1.65, 0.72, 1.85) if _animation == &"walk" else 1.0

	_update_camera(delta)
	_last_player_pos = global_position


func set_developer_flight(enabled: bool) -> void:
	if developer_flying == enabled:
		return
	developer_flying = enabled
	# Flying bypasses move_and_slide and cannot activate player-only Areas.
	collision_layer = 0 if enabled else _ground_collision_layer
	velocity = Vector3.ZERO
	if camera_rig:
		camera_rig.collision_enabled = not enabled


func _update_camera(delta: float) -> void:
	var target_fov := equipment.get_target_fov() if equipment else 66.0
	var aiming := equipment.is_aiming if equipment else false
	var scoped := equipment.is_scoped if equipment else false
	camera_rig.collision_enabled = not developer_flying
	camera_rig.set_equipment_state(aiming, scoped, target_fov)
	camera_rig.step(delta)
	arm.rotation.x = camera_rig.pitch
	_last_synced_pitch = camera_rig.pitch


func get_map_heading() -> Vector2:
	var vp := get_viewport() if is_inside_tree() else null
	var active_cam := vp.get_camera_3d() if vp != null else null
	if is_instance_valid(active_cam):
		var active_fwd := -active_cam.global_basis.z
		var active_flat := Vector2(active_fwd.x, active_fwd.z)
		if active_flat.length_squared() > 0.01:
			return active_flat.normalized()
	if is_instance_valid(camera):
		var cam_fwd := -camera.global_basis.z
		var cam_flat := Vector2(cam_fwd.x, cam_fwd.z)
		if cam_flat.length_squared() > 0.01:
			return cam_flat.normalized()
	if is_instance_valid(camera_yaw):
		var yaw_fwd := -camera_yaw.global_basis.z
		var yaw_flat := Vector2(yaw_fwd.x, yaw_fwd.z)
		if yaw_flat.length_squared() > 0.0001:
			return yaw_flat.normalized()
	if is_instance_valid(avatar):
		var av_flat := Vector2(avatar.global_basis.z.x, avatar.global_basis.z.z)
		if av_flat.length_squared() > 0.0001:
			return av_flat.normalized()
	return Vector2.UP


func _play_animation(clip: StringName) -> void:
	if animator and _animation != clip and animator.has_animation(clip):
		_animation = clip
		animator.play(clip, 0.16)
