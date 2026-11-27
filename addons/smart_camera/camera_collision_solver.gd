class_name CameraCollisionSolver
extends RefCounted

## Multi-stage 3D camera collision solver over PhysicsDirectSpaceState3D.
## Replaces bare SpringArm3D with:
##   1. Overhead ceiling / stair soffit headroom probe -> smooth indoor distance & pivot adaptation
##   2. Dual-side lateral shoulder sweeps + wall-away bias (zero unchecked Camera3D.h_offset clipping)
##   3. Primary sphere cast_motion (r=0.20m) + 5 Lyra-style predictive whiskers
##   4. Asymmetric damping (instant non-penetration clamp, fast pull-in, held & damped pull-out)

const WHISKER_SPECS: Array = [
	# [yaw_rad, pitch_rad, weight]
	[-0.244, 0.0, 0.42],   # -14 deg left
	[0.244, 0.0, 0.42],    # +14 deg right
	[-0.489, 0.0, 0.20],   # -28 deg wide left
	[0.489, 0.0, 0.20],    # +28 deg wide right
	[0.0, -0.244, 0.52],   # +14 deg upper ceiling feeler (+Y tilt around +X is negative rad)
]

var _primary_shape: SphereShape3D = SphereShape3D.new()
var _lateral_shape: SphereShape3D = SphereShape3D.new()
var _overhead_shape: SphereShape3D = SphereShape3D.new()
var _shape_query: PhysicsShapeQueryParameters3D = PhysicsShapeQueryParameters3D.new()
var _ray_query: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.new()

var _initialized: bool = false
var _current_dist: float = 3.40
var _current_shoulder: float = 0.0
var _smoothed_enclosure: float = 0.0
var _hold_timer: float = 0.0
var _last_ideal_dist: float = 3.40


func _init() -> void:
	_primary_shape.radius = 0.20
	_lateral_shape.radius = 0.16
	_overhead_shape.radius = 0.16
	_shape_query.collide_with_areas = false
	_shape_query.collide_with_bodies = true
	_ray_query.collide_with_areas = false
	_ray_query.collide_with_bodies = true


func reset(distance: float = 3.40, shoulder: float = 0.0) -> void:
	_initialized = true
	_current_dist = maxf(distance, 0.0)
	_current_shoulder = shoulder
	_smoothed_enclosure = 0.0
	_hold_timer = 0.0
	_last_ideal_dist = maxf(distance, 0.0)


func get_current_distance() -> float:
	return _current_dist


func get_current_shoulder() -> float:
	return _current_shoulder


func get_enclosure() -> float:
	return _smoothed_enclosure


func solve(space_state: PhysicsDirectSpaceState3D, params: Dictionary, delta: float) -> Dictionary:
	var origin: Vector3 = params.get("origin", Vector3.ZERO)
	var arm_basis: Basis = params.get("arm_basis", Basis.IDENTITY)
	var pitch: float = float(params.get("pitch", -0.24))
	var desired_distance: float = maxf(float(params.get("desired_distance", 3.40)), 0.0)
	var indoor_distance: float = minf(maxf(float(params.get("indoor_distance", 2.35)), 0.0), desired_distance)
	var tight_distance: float = minf(maxf(float(params.get("tight_distance", 1.85)), 0.0), indoor_distance)
	var pivot_height: float = float(params.get("pivot_height", 1.52))
	var tight_pivot_drop: float = float(params.get("tight_pivot_drop", 0.16))
	var desired_shoulder: float = float(params.get("desired_shoulder", 0.0))
	var probe_radius: float = maxf(float(params.get("probe_radius", 0.20)), 0.05)
	var lateral_radius: float = maxf(float(params.get("lateral_radius", 0.16)), 0.05)
	var margin: float = maxf(float(params.get("margin", 0.02)), 0.0)
	var collision_mask: int = int(params.get("collision_mask", 1))
	var exclude_rids: Array = params.get("exclude_rids", [])
	var damping_in: float = float(params.get("damping_in", 18.0))
	var damping_out: float = float(params.get("damping_out", 5.5))
	var shoulder_damping: float = float(params.get("shoulder_damping", 10.0))
	var occlusion_hold: float = float(params.get("occlusion_hold", 0.10))
	var collision_enabled: bool = bool(params.get("collision_enabled", true))
	var snap: bool = bool(params.get("snap", false)) or not _initialized
	var dt: float = maxf(delta, 0.0)

	_primary_shape.radius = probe_radius
	_lateral_shape.radius = lateral_radius
	_overhead_shape.radius = lateral_radius
	_shape_query.collision_mask = collision_mask
	_shape_query.exclude = exclude_rids
	_ray_query.collision_mask = collision_mask
	_ray_query.exclude = exclude_rids

	# Stage 1: Overhead ceiling / doorway lintel / stair soffit headroom probe
	var raw_enclosure := 0.0
	var ceiling_clearance := INF
	if collision_enabled and space_state != null and desired_distance > 0.05:
		var up_start := origin + Vector3(0.0, 1.30, 0.0)
		var up_span := 1.85
		var safe_up := _cast_sphere(space_state, _overhead_shape, up_start, Vector3.UP * up_span, margin)
		if safe_up < 0.999:
			var ceiling_y := 1.30 + safe_up * up_span + lateral_radius
			ceiling_clearance = maxf(ceiling_y - pivot_height, 0.0)
			# Standard ~3.2m room -> ~1.7m above pivot (enclosure ~0.35)
			# Door lintel 2.45m / stair soffit 2.08m -> 0.56-0.93m above pivot (enclosure -> 1.0)
			raw_enclosure = clampf((2.20 - ceiling_clearance) / (2.20 - 0.72), 0.0, 1.0)

	if snap:
		_smoothed_enclosure = raw_enclosure
	else:
		var enc_rate := 6.5 if raw_enclosure > _smoothed_enclosure else 3.5
		_smoothed_enclosure = lerpf(_smoothed_enclosure, raw_enclosure, _exp_alpha(enc_rate, dt))

	var tight_factor := smoothstep(0.40, 1.0, _smoothed_enclosure)
	var adaptive_pivot_y := pivot_height - tight_pivot_drop * tight_factor
	if ceiling_clearance < INF:
		# Never let the anchor itself sit within probe_radius of a low soffit
		adaptive_pivot_y = minf(adaptive_pivot_y, pivot_height + ceiling_clearance - (probe_radius + margin + 0.04))
		adaptive_pivot_y = maxf(adaptive_pivot_y, 1.15)

	var adaptive_ideal_dist := desired_distance
	if desired_distance > 0.05:
		if _smoothed_enclosure <= 0.5:
			adaptive_ideal_dist = lerpf(desired_distance, indoor_distance, _smoothed_enclosure * 2.0)
		else:
			adaptive_ideal_dist = lerpf(indoor_distance, tight_distance, (_smoothed_enclosure - 0.5) * 2.0)
	else:
		adaptive_ideal_dist = 0.0

	var anchor := origin + Vector3(0.0, adaptive_pivot_y, 0.0)

	# Compute arm extension direction, compressing upward lift slightly under low ceilings/stairs
	var arm_dir: Vector3 = arm_basis.z.normalized()
	if collision_enabled and _smoothed_enclosure > 0.20 and arm_dir.y > 0.05 and pitch < -0.10:
		var lift_compress := lerpf(1.0, 0.48, tight_factor)
		arm_dir.y *= lift_compress
		if arm_dir.length_squared() > 0.0001:
			arm_dir = arm_dir.normalized()

	# Stage 2: Dual-side lateral shoulder sweep + wall-away bias (zero unchecked h_offset!)
	var right: Vector3 = arm_basis.x.normalized()
	var target_shoulder := desired_shoulder
	var max_lat_positive := absf(desired_shoulder)
	var max_lat_negative := absf(desired_shoulder)
	var lateral_clear_left := INF
	var lateral_clear_right := INF

	if collision_enabled and space_state != null:
		var lat_probe_dist := maxf(absf(desired_shoulder) + 0.35, 0.75)
		var safe_pos := _cast_sphere(space_state, _lateral_shape, anchor, right * lat_probe_dist, margin)
		var safe_neg := _cast_sphere(space_state, _lateral_shape, anchor, -right * lat_probe_dist, margin)
		lateral_clear_right = safe_pos * lat_probe_dist
		lateral_clear_left = safe_neg * lat_probe_dist
		max_lat_positive = lateral_clear_right
		max_lat_negative = lateral_clear_left

		if absf(desired_shoulder) > 0.001:
			var sgn := signf(desired_shoulder)
			var mag := absf(desired_shoulder)
			var active_clear := lateral_clear_right if sgn > 0.0 else lateral_clear_left
			var opp_clear := lateral_clear_left if sgn > 0.0 else lateral_clear_right

			# If hugging a wall on the active shoulder side while the opposite side is open,
			# smoothly yield toward center or slightly away from the wall without mutating user toggle.
			if active_clear < mag + 0.14:
				var wall_squeeze := clampf((mag + 0.14 - active_clear) / (mag + 0.14), 0.0, 1.0)
				if opp_clear > active_clear + 0.22:
					var away_shift := minf(0.18, maxf(opp_clear - 0.35, 0.0)) * wall_squeeze
					target_shoulder = lerpf(desired_shoulder, -sgn * away_shift, wall_squeeze)
				else:
					target_shoulder = sgn * minf(mag, active_clear)

			# Hard lateral non-penetration clamp in signed space
			target_shoulder = clampf(target_shoulder, -max_lat_negative, max_lat_positive)

	if snap:
		_current_shoulder = target_shoulder
	else:
		_current_shoulder = lerpf(_current_shoulder, target_shoulder, _exp_alpha(shoulder_damping, dt))
		if collision_enabled and space_state != null:
			_current_shoulder = clampf(_current_shoulder, -max_lat_negative, max_lat_positive)

	# Final lateral sweep guarantee so shoulder_anchor never penetrates geometry
	if collision_enabled and space_state != null and absf(_current_shoulder) > 0.001:
		var lat_vec := right * _current_shoulder
		var safe_lat := _cast_sphere(space_state, _lateral_shape, anchor, lat_vec, margin)
		_current_shoulder *= safe_lat

	var shoulder_anchor := anchor + right * _current_shoulder

	# Stage 3: Primary sphere sweep + 5 predictive whiskers
	var safe_dist := adaptive_ideal_dist
	var whisker_dist := adaptive_ideal_dist

	if collision_enabled and space_state != null and adaptive_ideal_dist > 0.001:
		var safe_primary := _cast_sphere(space_state, _primary_shape, shoulder_anchor, arm_dir * adaptive_ideal_dist, margin)
		safe_dist = safe_primary * adaptive_ideal_dist
		whisker_dist = safe_dist

		# Predictive feeler rays fan out around arm_dir to pre-compress before hard wall contact
		var arm_frame := Basis(right, arm_dir.cross(right).normalized(), arm_dir)
		for spec in WHISKER_SPECS:
			var yaw_off: float = spec[0]
			var pitch_off: float = spec[1]
			var weight: float = spec[2]
			var local_dir := (Basis(Vector3.UP, yaw_off) * Basis(Vector3.RIGHT, pitch_off) * Vector3.BACK).normalized()
			var world_dir := (arm_frame * local_dir).normalized()
			var ray_end := shoulder_anchor + world_dir * adaptive_ideal_dist
			_ray_query.from = shoulder_anchor
			_ray_query.to = ray_end
			var hit := space_state.intersect_ray(_ray_query)
			if not hit.is_empty():
				var hit_pos: Vector3 = hit["position"]
				var d_hit := maxf(shoulder_anchor.distance_to(hit_pos) - (probe_radius + margin), 0.0)
				var weighted := lerpf(adaptive_ideal_dist, d_hit, weight)
				if weighted < whisker_dist:
					whisker_dist = weighted

	var target_dist := minf(safe_dist, whisker_dist)

	# Stage 4: Asymmetric damping & occlusion hold hysteresis
	var ideal_grew := adaptive_ideal_dist > _last_ideal_dist + 0.15
	_last_ideal_dist = adaptive_ideal_dist

	if snap:
		_current_dist = safe_dist
		_hold_timer = 0.0
		_initialized = true
	else:
		# Hard invariant: camera NEVER penetrates a wall even for 1 frame
		if _current_dist > safe_dist:
			_current_dist = safe_dist
			if safe_dist < adaptive_ideal_dist - 0.08:
				_hold_timer = occlusion_hold

		if target_dist < _current_dist:
			_current_dist = lerpf(_current_dist, target_dist, _exp_alpha(damping_in, dt))
			if safe_dist < adaptive_ideal_dist - 0.08:
				_hold_timer = occlusion_hold
		elif target_dist > _current_dist:
			if ideal_grew:
				_hold_timer = 0.0
			if _hold_timer > 0.0:
				_hold_timer = maxf(_hold_timer - dt, 0.0)
			else:
				_current_dist = lerpf(_current_dist, target_dist, _exp_alpha(damping_out, dt))

		# Final hard non-penetration guard
		_current_dist = minf(_current_dist, safe_dist)

	var camera_position := shoulder_anchor + arm_dir * _current_dist

	return {
		"camera_position": camera_position,
		"shoulder_anchor": shoulder_anchor,
		"anchor": anchor,
		"arm_dir": arm_dir,
		"distance": _current_dist,
		"safe_distance": safe_dist,
		"ideal_distance": adaptive_ideal_dist,
		"shoulder_offset": _current_shoulder,
		"enclosure": _smoothed_enclosure,
		"pivot_height": adaptive_pivot_y,
		"ceiling_clearance": ceiling_clearance,
		"lateral_clear_left": lateral_clear_left,
		"lateral_clear_right": lateral_clear_right,
	}


func _cast_sphere(space_state: PhysicsDirectSpaceState3D, shape: SphereShape3D, from: Vector3, motion: Vector3, margin: float) -> float:
	if motion.length_squared() <= 1e-8:
		return 1.0
	_shape_query.shape = shape
	_shape_query.transform = Transform3D(Basis.IDENTITY, from)
	_shape_query.motion = motion
	_shape_query.margin = margin
	var res := space_state.cast_motion(_shape_query)
	if res.size() < 2:
		return 1.0
	return clampf(res[0], 0.0, 1.0)


static func _exp_alpha(rate: float, delta: float) -> float:
	if delta <= 0.0:
		return 0.0
	if rate <= 0.0:
		return 1.0
	return 1.0 - exp(-rate * delta)
