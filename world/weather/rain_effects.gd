extends Node3D

const WeatherField = preload("res://world/weather/weather_field.gd")
const DROP_COUNT := 460
const SPLASH_COUNT := 90
const FALL_SPEED := 8.8
const SPLASH_TIME := 0.38
const INVALID := Vector3(0, -500, 0)

var _drops := PackedVector3Array()
var _hits := PackedVector3Array()
var _lengths := PackedFloat32Array()
var _rings := PackedVector3Array()
var _ages := PackedFloat32Array()
var _streaks: MultiMesh
var _splashes: MultiMesh
var _next_splash := 0
var _random := RandomNumberGenerator.new()


func _ready() -> void:
	_random.seed = 58110
	_drops.resize(DROP_COUNT)
	_drops.fill(INVALID)
	_hits.resize(DROP_COUNT)
	_lengths.resize(DROP_COUNT)
	_rings.resize(SPLASH_COUNT)
	_ages.resize(SPLASH_COUNT)
	_ages.fill(SPLASH_TIME)
	var quad := QuadMesh.new()
	var rain_material := ShaderMaterial.new()
	rain_material.shader = preload("res://world/weather/rain_streak.gdshader")
	quad.material = rain_material
	_streaks = _batch("Streaks", quad, DROP_COUNT, false)
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE
	var splash_material := ShaderMaterial.new()
	splash_material.shader = preload("res://world/weather/splash.gdshader")
	plane.material = splash_material
	_splashes = _batch("Splashes", plane, SPLASH_COUNT, true)


func tick(delta: float, camera: Camera3D, field: WeatherField) -> void:
	var focus := camera.global_position - camera.global_basis.z * 6.5
	var horizontal := camera.global_basis.x
	var velocity := Vector3(WeatherField.WIND.x, -FALL_SPEED, WeatherField.WIND.y)
	var vertical := -velocity.normalized()
	var space := get_world_3d().direct_space_state
	for i in DROP_COUNT:
		var drop := _drops[i]
		if drop != INVALID:
			if drop.distance_squared_to(focus) > 500.0 or field.rain_at(Vector2(drop.x, drop.z)) < 0.05:
				drop = INVALID
			else:
				drop += velocity * delta
				if drop.y <= _hits[i].y:
					_rings[_next_splash] = _hits[i] + Vector3.UP * 0.035
					_ages[_next_splash] = 0.0
					_next_splash = (_next_splash + 1) % SPLASH_COUNT
					drop = INVALID
		if drop == INVALID:
			drop = _spawn(i, focus, velocity, space, field)
		_drops[i] = drop
		if drop == INVALID:
			_streaks.set_instance_transform(i, Transform3D(Basis.IDENTITY, INVALID))
		else:
			var near_fade := smoothstep(0.42, 1.5, drop.distance_to(camera.global_position))
			var alpha := near_fade * lerpf(0.18, 0.39, field.rain_at(Vector2(drop.x, drop.z)))
			_streaks.set_instance_color(i, Color(0.69, 0.79, 0.85, alpha))
			var aim := Basis(horizontal * 0.022, vertical * _lengths[i], horizontal.cross(vertical))
			_streaks.set_instance_transform(i, Transform3D(aim, drop + vertical * _lengths[i] * 0.5))
	for i in SPLASH_COUNT:
		_ages[i] = minf(SPLASH_TIME, _ages[i] + delta)
		var age := _ages[i] / SPLASH_TIME
		var ring_scale := Basis.from_scale(Vector3(0.17, 1.0, 0.17))
		_splashes.set_instance_transform(i, Transform3D(ring_scale, _rings[i] if age < 1.0 else INVALID))
		_splashes.set_instance_custom_data(i, Color(age, 0, 0, 0))


func _spawn(index: int, focus: Vector3, velocity: Vector3, space: PhysicsDirectSpaceState3D, field: WeatherField) -> Vector3:
	var start := focus + Vector3(_random.randf_range(-11, 11), _random.randf_range(1.0, 11.0), _random.randf_range(-11, 11))
	if _random.randf() > field.rain_at(Vector2(start.x, start.z)):
		return INVALID
	# Trace above the visible spawn band so an interior drop cannot begin below a roof.
	var end := start + velocity * 3.5
	var top := start - velocity * 1.75
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(top, end, 1))
	if hit.is_empty() or hit.position.y >= start.y - 0.06:
		return INVALID
	_hits[index] = hit.position
	_lengths[index] = _random.randf_range(0.22, 0.64)
	return start


func _batch(label: String, mesh: Mesh, count: int, custom: bool) -> MultiMesh:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = not custom
	batch.use_custom_data = custom
	batch.mesh = mesh
	batch.instance_count = count
	batch.custom_aabb = AABB(Vector3(-90, -12, -90), Vector3(300, 70, 170))
	for i in count:
		batch.set_instance_transform(i, Transform3D(Basis.IDENTITY, INVALID))
	var instance := MultiMeshInstance3D.new()
	instance.name = label
	instance.multimesh = batch
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	return batch
