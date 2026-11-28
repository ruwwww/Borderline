extends Node3D

const WeatherField = preload("res://world/weather/weather_field.gd")
const DROP_COUNT := 820
const SPLASH_COUNT := 90
const FALL_SPEED := 8.8
const VELOCITY := Vector3(WeatherField.WIND.x, -FALL_SPEED, WeatherField.WIND.y)
const SPLASH_TIME := 0.38
const RADIUS := 16.0
const MAX_RAIN_RAYCASTS_PER_TICK := 64
const CAMERA_CUT_DISTANCE := 12.0
const INACTIVE := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)

var _drops := PackedVector3Array()
var _hits := PackedVector3Array()
var _lengths := PackedFloat32Array()
var _active := PackedByteArray()
var _rings := PackedVector3Array()
var _ages := PackedFloat32Array()
var _streaks: MultiMesh
var _splashes: MultiMesh
var _next_splash := 0
var _random := RandomNumberGenerator.new()
var _scene_origin := Vector2.ZERO
var _has_drops := false
var raycast_count := 0
var active_drop_count := 0
var _raycast_budget := 0
var _hit_ray := PhysicsRayQueryParameters3D.new()
var _rain_material := ShaderMaterial.new()


func _ready() -> void:
	_random.seed = 58110
	_hit_ray.collision_mask = 1
	_drops.resize(DROP_COUNT)
	_hits.resize(DROP_COUNT)
	_lengths.resize(DROP_COUNT)
	_active.resize(DROP_COUNT)
	_rings.resize(SPLASH_COUNT)
	_ages.resize(SPLASH_COUNT)
	_ages.fill(SPLASH_TIME)
	var quad := QuadMesh.new()
	_rain_material.shader = preload("res://world/weather/rain_streak.gdshader")
	_rain_material.set_shader_parameter("fall_direction", VELOCITY.normalized())
	quad.material = _rain_material
	_streaks = _batch("Streaks", quad, DROP_COUNT, false)
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE
	var splash_material := ShaderMaterial.new()
	splash_material.shader = preload("res://world/weather/splash.gdshader")
	plane.material = splash_material
	_splashes = _batch("Splashes", plane, SPLASH_COUNT, true)


func tick(delta: float, camera: Camera3D, field: WeatherField, scene_origin := Vector2.ZERO,
		exposure := 1.0) -> void:
	var focus := camera.get_camera_transform().origin
	var local_rain := field.rain_at(scene_origin + Vector2(focus.x, focus.z)) * exposure
	var count := clampi(roundi(DROP_COUNT * local_rain), 0, DROP_COUNT)
	if count == 0:
		_clear()
		return
	if _scene_origin != scene_origin or global_position.distance_to(focus) > CAMERA_CUT_DISTANCE:
		_clear()
	_scene_origin = scene_origin
	global_position = focus
	_has_drops = true
	_streaks.visible_instance_count = count
	_splashes.visible_instance_count = SPLASH_COUNT
	var space := get_world_3d().direct_space_state
	_raycast_budget = MAX_RAIN_RAYCASTS_PER_TICK
	raycast_count = 0
	active_drop_count = 0
	for i in count:
		var drop := _drops[i]
		if _active[i]:
			drop += VELOCITY * delta
			if drop.distance_squared_to(focus) > RADIUS * RADIUS:
				_active[i] = 0
			elif drop.y <= _hits[i].y:
				if _hits[i].distance_squared_to(focus) < RADIUS * RADIUS:
					_rings[_next_splash] = _hits[i] + Vector3.UP * 0.035
					_ages[_next_splash] = 0.0
					_next_splash = (_next_splash + 1) % SPLASH_COUNT
				_active[i] = 0
		if not _active[i]:
			# Spread retries over a few ticks so sheltered areas do not raycast the entire batch every frame.
			if _raycast_budget > 0:
				drop = _spawn(i, focus, space)
		_drops[i] = drop
		if not _active[i]:
			_streaks.set_instance_transform(i, INACTIVE)
		else:
			active_drop_count += 1
			var offset := drop - focus
			var distance := offset.length()
			var fade := smoothstep(0.48, 2.0, distance) * (1.0 - smoothstep(10.0, RADIUS, distance))
			var alpha := fade * lerpf(0.29, 0.60, local_rain)
			_streaks.set_instance_color(i, Color(0.76, 0.84, 0.90, alpha))
			var size := Basis.from_scale(Vector3(1.0, _lengths[i], 1.0))
			_streaks.set_instance_transform(i, Transform3D(size, offset))
	for i in SPLASH_COUNT:
		_ages[i] = minf(SPLASH_TIME, _ages[i] + delta)
		var age := _ages[i] / SPLASH_TIME
		var ring_scale := Basis.from_scale(Vector3(0.22, 1.0, 0.22))
		_splashes.set_instance_transform(i, Transform3D(ring_scale, _rings[i] - focus) if age < 1.0 else INACTIVE)
		_splashes.set_instance_custom_data(i, Color(age, 0, 0, 0))


func _spawn(index: int, focus: Vector3, space: PhysicsDirectSpaceState3D) -> Vector3:
	var offset := Vector3(_random.randf_range(-RADIUS, RADIUS), _random.randf_range(-RADIUS, RADIUS),
		_random.randf_range(-RADIUS, RADIUS))
	if offset.length_squared() > RADIUS * RADIUS:
		return Vector3.ZERO
	var start := focus + offset
	# Trace upwind before spawning so drips do not start on the sheltered side of a roof.
	_hit_ray.from = start - VELOCITY * 6.0
	_hit_ray.to = start + VELOCITY * 4.0
	_raycast_budget -= 1
	raycast_count += 1
	var hit := space.intersect_ray(_hit_ray)
	if not hit.is_empty() and hit.position.y >= start.y - 0.06:
		return Vector3.ZERO
	_hits[index] = hit.get("position", Vector3(0.0, -INF, 0.0))
	_lengths[index] = _random.randf_range(0.18, 0.57)
	_active[index] = 1
	return start


func _clear() -> void:
	if not _has_drops:
		return
	_streaks.visible_instance_count = 0
	_splashes.visible_instance_count = 0
	_active.fill(0)
	_ages.fill(SPLASH_TIME)
	_has_drops = false


func _batch(label: String, mesh: Mesh, count: int, custom: bool) -> MultiMesh:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = not custom
	batch.use_custom_data = custom
	batch.mesh = mesh
	batch.instance_count = count
	var extent := Vector3.ONE * (RADIUS + 1.0)
	batch.custom_aabb = AABB(-extent, 2.0 * extent)
	batch.visible_instance_count = 0
	for i in count:
		batch.set_instance_transform(i, INACTIVE)
	var instance := MultiMeshInstance3D.new()
	instance.name = label
	instance.multimesh = batch
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	return batch
