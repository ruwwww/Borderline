class_name SmartCameraRig
extends Node3D

## Standalone, reusable smart camera rig for Godot 4.7 (GL Compatibility safe).
## Supports:
##   - Perspective modes: THIRD_PERSON_BACK, THIRD_PERSON_FRONT (Minecraft F5), FIRST_PERSON
##   - Multi-stage indoor collision adaptation (overhead, dual-lateral, sphere + whiskers, asymmetric damping)
##   - GL Compatibility-safe avatar dither fade (BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER)
##     + Layer 2 Camera3D.cull_mask auto-1P hide (preserves directional shadows & Layer 1 held props)
##   - Equipment ADS/scope framing + temporary override out of 3P-Front
##   - Developer flight collision bypass & teleport interpolation reset
##   - Optional smooth vehicle camera handoff

const ProfileScript = preload("res://addons/smart_camera/smart_camera_profile.gd")
const SolverScript = preload("res://addons/smart_camera/camera_collision_solver.gd")

enum Mode {
	THIRD_PERSON_BACK = 0,
	THIRD_PERSON_FRONT = 1,
	FIRST_PERSON = 2,
}

signal mode_changed(new_mode: Mode)

@export var collision_mask: int = 1
@export var avatar_render_layer: int = 2
@export var fade_start_distance: float = 1.05
@export var collapse_enter_distance: float = 0.42
@export var collapse_exit_distance: float = 0.58
@export var mode_blend_rate: float = 12.0
@export var fov_blend_rate: float = 12.0
@export var camera_near: float = 0.08
@export var camera_far: float = 2000.0

var profile_back: ProfileScript = ProfileScript.create_third_person_back()
var profile_front: ProfileScript = ProfileScript.create_third_person_front()
var profile_first_person: ProfileScript = ProfileScript.create_first_person()
var profile_aim: ProfileScript = ProfileScript.create_aim_over_shoulder()
var profile_vehicle: ProfileScript = ProfileScript.create_vehicle_chase()

var camera: Camera3D
var solver: SolverScript = SolverScript.new()

var mode: Mode = Mode.THIRD_PERSON_BACK
var shoulder_sign: float = 1.0
var yaw: float = 0.0
var pitch: float = -0.24
var collision_enabled: bool = true

var _target_body: Node3D
var _exclude_rids: Array[RID] = []
var _avatar_root: Node3D
var _avatar_meshes: Array[MeshInstance3D] = []
var _avatar_hidden: bool = false
var _auto_first_person: bool = false

# Equipment / framing context
var _is_aiming: bool = false
var _is_scoped: bool = false
var _target_fov: float = 66.0

# Smooth transition state
var _azimuth_offset: float = 0.0
var _pending_radial_flip: bool = false
var _radial_flip_target_azimuth: float = 0.0
var _needs_snap: bool = true
var _last_result: Dictionary = {}

# Vehicle handoff state
var _vehicle_node: Node3D
var _vehicle_mouse_idle_time: float = 0.0
var _handoff_blend_t: float = 1.0
var _handoff_blend_duration: float = 0.30
var _handoff_start_transform: Transform3D = Transform3D.IDENTITY


func _ready() -> void:
	top_level = true
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_ensure_camera()


func _ensure_camera() -> void:
	if camera != null and is_instance_valid(camera):
		return
	camera = find_child("Camera", false, false) as Camera3D
	if camera == null:
		camera = Camera3D.new()
		camera.name = "Camera"
		add_child(camera)
	camera.h_offset = 0.0
	camera.v_offset = 0.0
	camera.near = camera_near
	camera.far = camera_far
	camera.fov = _target_fov
	camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF


func setup(target_body: Node3D, existing_camera: Camera3D = null) -> void:
	_target_body = target_body
	if existing_camera != null:
		camera = existing_camera
		if camera.get_parent() != self:
			if camera.get_parent() != null:
				camera.get_parent().remove_child(camera)
			add_child(camera)
	_ensure_camera()
	_rebuild_exclude_rids()
	snap_to_target()


func bind_avatar(avatar_root: Node3D, exclude_nodes: Array[Node] = []) -> void:
	_avatar_root = avatar_root
	_avatar_meshes.clear()
	if _avatar_root == null:
		return
	var layer_bit: int = 1 << (avatar_render_layer - 1)
	_collect_avatar_meshes(_avatar_root, exclude_nodes, layer_bit)
	_apply_avatar_visibility(_avatar_hidden)


func _collect_avatar_meshes(node: Node, exclude_nodes: Array[Node], layer_bit: int) -> void:
	for ex in exclude_nodes:
		if ex == node:
			return
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.layers = layer_bit
		_configure_dither_fade(mi)
		_avatar_meshes.append(mi)
	for child in node.get_children():
		_collect_avatar_meshes(child, exclude_nodes, layer_bit)


func _configure_dither_fade(mi: MeshInstance3D) -> void:
	# GL Compatibility ignores GeometryInstance3D.transparency.
	# BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER runs in the opaque pass cleanly in Compatibility.
	if mi.material_override is BaseMaterial3D:
		var dup := (mi.material_override as BaseMaterial3D).duplicate() as BaseMaterial3D
		dup.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
		dup.distance_fade_min_distance = collapse_enter_distance
		dup.distance_fade_max_distance = fade_start_distance
		mi.material_override = dup
		return
	if mi.mesh == null:
		return
	for surf_idx in mi.mesh.get_surface_count():
		var src_mat: Material = mi.get_active_material(surf_idx)
		if src_mat is BaseMaterial3D:
			var dup := (src_mat as BaseMaterial3D).duplicate() as BaseMaterial3D
			dup.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
			dup.distance_fade_min_distance = collapse_enter_distance
			dup.distance_fade_max_distance = fade_start_distance
			mi.set_surface_override_material(surf_idx, dup)


func cycle_mode() -> Mode:
	match mode:
		Mode.THIRD_PERSON_BACK:
			set_mode(Mode.THIRD_PERSON_FRONT)
		Mode.THIRD_PERSON_FRONT:
			set_mode(Mode.FIRST_PERSON)
		_:
			set_mode(Mode.THIRD_PERSON_BACK)
	return mode


func set_mode(new_mode: Mode) -> void:
	if mode == new_mode:
		return
	var prev_mode := mode
	mode = new_mode
	_begin_mode_transition(prev_mode, new_mode)
	mode_changed.emit(mode)


func swap_shoulder() -> float:
	shoulder_sign *= -1.0
	return shoulder_sign


func set_equipment_state(aiming: bool, scoped: bool, target_fov: float) -> void:
	var prev_eff := get_effective_mode()
	_is_aiming = aiming
	_is_scoped = scoped
	_target_fov = target_fov
	var next_eff := get_effective_mode()
	if prev_eff != next_eff:
		_begin_mode_transition(prev_eff, next_eff)


func get_effective_mode() -> Mode:
	if _is_scoped:
		return Mode.FIRST_PERSON
	if _is_aiming and mode == Mode.THIRD_PERSON_FRONT:
		# Aiming in 3P-Front temporarily yields to over-shoulder 3P-Back
		return Mode.THIRD_PERSON_BACK
	return mode


func is_first_person_view() -> bool:
	return get_effective_mode() == Mode.FIRST_PERSON or _auto_first_person


func is_avatar_hidden() -> bool:
	return _avatar_hidden


func apply_look_delta(delta_xy: Vector2, sensitivity: float) -> void:
	if delta_xy == Vector2.ZERO:
		return
	_vehicle_mouse_idle_time = 0.0
	yaw -= delta_xy.x * sensitivity
	var bounds := get_pitch_limits()
	pitch = clampf(pitch - delta_xy.y * sensitivity, bounds.x, bounds.y)


func set_look_angles(new_yaw: float, new_pitch: float) -> void:
	yaw = new_yaw
	var bounds := get_pitch_limits()
	pitch = clampf(new_pitch, bounds.x, bounds.y)


func get_pitch_limits() -> Vector2:
	var prof := _active_profile()
	return Vector2(prof.pitch_min, prof.pitch_max)


func get_last_solve() -> Dictionary:
	return _last_result


func snap_to_target() -> void:
	_needs_snap = true
	_pending_radial_flip = false
	var eff := get_effective_mode()
	_azimuth_offset = PI if eff == Mode.THIRD_PERSON_FRONT else 0.0
	if camera != null:
		camera.reset_physics_interpolation()


func attach_to_vehicle(car: Node3D, blend_time: float = 0.35) -> void:
	if car == null:
		return
	if camera != null:
		_handoff_start_transform = camera.global_transform
	_vehicle_node = car
	_vehicle_mouse_idle_time = 0.0
	_handoff_blend_duration = maxf(blend_time, 0.01)
	_handoff_blend_t = 0.0
	var car_fwd := car.global_basis.z
	if Vector2(car_fwd.x, car_fwd.z).length_squared() > 0.001:
		yaw = atan2(-car_fwd.x, -car_fwd.z)
	pitch = deg_to_rad(-14.0)
	_rebuild_exclude_rids()
	if car.has_node("Camera3D"):
		(car.get_node("Camera3D") as Camera3D).current = false
	elif "cam" in car and car.cam is Camera3D:
		car.cam.current = false
	if camera != null:
		camera.current = true


func detach_from_vehicle(blend_time: float = 0.30) -> void:
	if _vehicle_node == null:
		return
	if camera != null:
		_handoff_start_transform = camera.global_transform
	_vehicle_node = null
	_handoff_blend_duration = maxf(blend_time, 0.01)
	_handoff_blend_t = 0.0
	_rebuild_exclude_rids()
	if camera != null:
		camera.current = true


func step(delta: float) -> void:
	_ensure_camera()
	var anchor_target := _vehicle_node if _vehicle_node != null and is_instance_valid(_vehicle_node) else _target_body
	if anchor_target == null or not is_instance_valid(anchor_target):
		return

	var eff_mode := get_effective_mode()
	var prof := _active_profile()
	var dt := maxf(delta, 0.0)

	# Auto-align chase yaw behind a moving vehicle when user is not actively orbiting the mouse
	if _vehicle_node != null and is_instance_valid(_vehicle_node):
		_vehicle_mouse_idle_time += dt
		if _vehicle_mouse_idle_time > 0.55 and _vehicle_node is RigidBody3D:
			var vel: Vector3 = (_vehicle_node as RigidBody3D).linear_velocity
			var fwd_speed := vel.dot(_vehicle_node.global_basis.z)
			if fwd_speed > 2.5:
				var car_fwd := _vehicle_node.global_basis.z
				if Vector2(car_fwd.x, car_fwd.z).length_squared() > 0.001:
					var target_yaw := atan2(-car_fwd.x, -car_fwd.z)
					yaw = lerp_angle(yaw, target_yaw, _exp_alpha(2.4, dt))

	# Smoothly re-clamp pitch when transitioning from wider (1P) to narrower (3P) pitch envelope
	var clamped_pitch := clampf(pitch, prof.pitch_min, prof.pitch_max)
	if _needs_snap:
		pitch = clamped_pitch
	elif not is_equal_approx(pitch, clamped_pitch):
		pitch = lerpf(pitch, clamped_pitch, _exp_alpha(16.0, dt))

	# Smooth azimuth transition between 3P-Back (0) and 3P-Front (PI)
	var target_azimuth := PI if eff_mode == Mode.THIRD_PERSON_FRONT else 0.0
	if _needs_snap:
		_azimuth_offset = target_azimuth
		_pending_radial_flip = false
	elif _pending_radial_flip:
		if solver.get_current_distance() <= 0.38:
			_azimuth_offset = _radial_flip_target_azimuth
			_pending_radial_flip = false
	elif eff_mode != Mode.FIRST_PERSON:
		_azimuth_offset = lerp_angle(_azimuth_offset, target_azimuth, _exp_alpha(mode_blend_rate, dt))
	else:
		_azimuth_offset = 0.0

	var desired_dist := prof.distance
	var indoor_dist := prof.indoor_distance
	var tight_dist := prof.tight_distance
	if _pending_radial_flip:
		desired_dist = 0.0
		indoor_dist = 0.0
		tight_dist = 0.0

	var desired_shoulder := 0.0
	if eff_mode == Mode.THIRD_PERSON_BACK and not _pending_radial_flip and _vehicle_node == null:
		desired_shoulder = prof.shoulder_offset * shoulder_sign

	var arm_basis := Basis(Vector3.UP, yaw + _azimuth_offset) * Basis(Vector3.RIGHT, pitch)
	var origin: Vector3 = anchor_target.global_position if Engine.is_in_physics_frame() else anchor_target.get_global_transform_interpolated().origin

	var world := get_world_3d()
	var space_state: PhysicsDirectSpaceState3D = world.direct_space_state if world != null else null

	var solve_params := {
		"origin": origin,
		"arm_basis": arm_basis,
		"pitch": pitch,
		"desired_distance": desired_dist,
		"indoor_distance": indoor_dist,
		"tight_distance": tight_dist,
		"pivot_height": prof.pivot_height,
		"tight_pivot_drop": prof.tight_pivot_drop,
		"desired_shoulder": desired_shoulder,
		"probe_radius": prof.probe_radius,
		"lateral_radius": prof.lateral_radius,
		"margin": prof.collision_margin,
		"collision_mask": collision_mask,
		"exclude_rids": _exclude_rids,
		"damping_in": prof.damping_in if not _pending_radial_flip else 26.0,
		"damping_out": prof.damping_out,
		"shoulder_damping": prof.shoulder_damping,
		"occlusion_hold": prof.occlusion_hold,
		"collision_enabled": collision_enabled and eff_mode != Mode.FIRST_PERSON,
		"snap": _needs_snap,
	}

	_last_result = solver.solve(space_state, solve_params, dt)

	# Auto-1P collapse hysteresis when compressed very close to avatar indoors
	var solved_dist: float = float(_last_result["distance"])
	var solved_safe_dist: float = float(_last_result["safe_distance"])
	if eff_mode == Mode.FIRST_PERSON or _is_scoped:
		_auto_first_person = false
	elif _vehicle_node != null:
		_auto_first_person = false
	else:
		if not _auto_first_person and solved_dist < collapse_enter_distance:
			_auto_first_person = true
		elif _auto_first_person and solved_safe_dist > collapse_exit_distance and not _pending_radial_flip:
			_auto_first_person = false

	var should_hide_avatar := (eff_mode == Mode.FIRST_PERSON) or _is_scoped or _auto_first_person
	if should_hide_avatar != _avatar_hidden:
		_apply_avatar_visibility(should_hide_avatar)

	# Compute final camera transform (always with camera.h_offset == 0.0!)
	var final_pos: Vector3 = _last_result["camera_position"]
	var final_basis: Basis = arm_basis

	if eff_mode == Mode.FIRST_PERSON or _auto_first_person:
		if _vehicle_node != null and is_instance_valid(_vehicle_node):
			final_pos = _vehicle_node.global_transform * Vector3(0.0, prof.eye_height, 0.25)
		else:
			final_pos = origin + Vector3(0.0, prof.eye_height, 0.0)
		final_basis = Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch)

	var target_xform := Transform3D(final_basis.orthonormalized(), final_pos)

	# Smooth vehicle handoff blend if active
	if _handoff_blend_t < 1.0:
		_handoff_blend_t = minf(_handoff_blend_t + dt / _handoff_blend_duration, 1.0)
		var ease_t := smoothstep(0.0, 1.0, _handoff_blend_t)
		target_xform = _handoff_start_transform.interpolate_with(target_xform, ease_t)

	global_transform = Transform3D.IDENTITY
	camera.h_offset = 0.0
	camera.v_offset = 0.0
	camera.global_transform = target_xform

	# Frame-rate-independent FOV damping
	if _needs_snap:
		camera.fov = _target_fov
		camera.reset_physics_interpolation()
		_needs_snap = false
	else:
		camera.fov = lerpf(camera.fov, _target_fov, _exp_alpha(fov_blend_rate, dt))


func _active_profile() -> ProfileScript:
	if _vehicle_node != null and is_instance_valid(_vehicle_node):
		return profile_vehicle
	var eff := get_effective_mode()
	match eff:
		Mode.FIRST_PERSON:
			return profile_first_person
		Mode.THIRD_PERSON_FRONT:
			return profile_front
		_:
			if _is_aiming:
				return profile_aim
			return profile_back


func _begin_mode_transition(from_mode: Mode, to_mode: Mode) -> void:
	if (from_mode == Mode.THIRD_PERSON_BACK and to_mode == Mode.THIRD_PERSON_FRONT) or (from_mode == Mode.THIRD_PERSON_FRONT and to_mode == Mode.THIRD_PERSON_BACK):
		var target_az := PI if to_mode == Mode.THIRD_PERSON_FRONT else 0.0
		var tight_space := solver.get_enclosure() > 0.55 or solver.get_current_distance() < 1.20
		if tight_space:
			_pending_radial_flip = true
			_radial_flip_target_azimuth = target_az
		else:
			_pending_radial_flip = false
	else:
		_pending_radial_flip = false
		if to_mode == Mode.THIRD_PERSON_FRONT:
			_azimuth_offset = PI
		elif to_mode == Mode.THIRD_PERSON_BACK:
			_azimuth_offset = 0.0


func _apply_avatar_visibility(hidden: bool) -> void:
	_avatar_hidden = hidden
	if camera == null:
		return
	var layer_bit: int = 1 << (avatar_render_layer - 1)
	if hidden:
		camera.cull_mask &= ~layer_bit
	else:
		camera.cull_mask |= layer_bit


func _rebuild_exclude_rids() -> void:
	_exclude_rids.clear()
	if _target_body is CollisionObject3D:
		_exclude_rids.append((_target_body as CollisionObject3D).get_rid())
	if _vehicle_node is CollisionObject3D:
		_exclude_rids.append((_vehicle_node as CollisionObject3D).get_rid())


static func _exp_alpha(rate: float, delta: float) -> float:
	if delta <= 0.0:
		return 0.0
	if rate <= 0.0:
		return 1.0
	return 1.0 - exp(-rate * delta)
