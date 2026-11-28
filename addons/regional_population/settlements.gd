extends Node3D
## Builds lots and proxy buildings from regional settlement anchors.

const Blocks = preload("res://addons/city_blocks/block_layout.gd")
const Batch = preload("instance_batch.gd")
const LOT_BUCKET_M := 160.0
const BODY_R := 280.0
const PROFILES := {
	"port": [9, 150.0], "hub": [7, 118.0], "town": [5, 95.0],
	"village": [3, 70.0], "coast_dock": [4, 132.0], "island": [3, 78.0],
}
const WALLS := [Color("#e4c6a0"), Color("#c9c6b0"), Color("#d6b3a0"), Color("#b0b9ad"), Color("#c2cfca")]
const ROOFS := [Color("#903f37"), Color("#656e68"), Color("#414f57"), Color("#ab8456")]

var settlement_count := 0
var building_count := 0
var _buckets: Dictionary[Vector2i, Array] = {}
var _built_areas: Array[Rect2] = []
var _active_bodies: Dictionary[int, StaticBody3D] = {}
var _collision_origin := Vector2(INF, INF)

func populate(sites: Array, corridors: Array, world_seed: int, height_at: Callable, can_stand: Callable) -> void:
	var mesh := BoxMesh.new()
	mesh.material = Batch.material()
	for site: Dictionary in sites:
		var role := str(site.role)
		if not PROFILES.has(role):
			continue
		var pair: Array = site.position_xz_m
		var center := Vector2(pair[0], pair[1])
		var rng := RandomNumberGenerator.new()
		rng.seed = world_seed ^ str(site.id).hash()
		var outline := FastNoiseLite.new()
		outline.seed = int(rng.seed)
		outline.frequency = 0.006
		var profile: Array = PROFILES[role]
		var half_span: float = profile[0] * profile[1] * 0.5
		var area := Rect2(center - Vector2.ONE * half_span, Vector2.ONE * half_span * 2.0)
		var reserved: Array[Rect2] = [Rect2(center - Vector2(24, 24), Vector2(48, 48))]
		var route_segments := _local_segments(area.grow(45.0), corridors)
		var transforms: Array[Transform3D] = []
		var colors := PackedColorArray()
		var count_before := building_count
		for z: int in profile[0]:
			for x: int in profile[0]:
				var anchor := area.position + Vector2(x, z) * float(profile[1])
				var envelope := Rect2(anchor, Vector2.ONE * (float(profile[1]) - 15.0))
				var local := (envelope.get_center() - center) / half_span
				var form := Vector2(local.x * 0.88, local.y * 1.13).length() + outline.get_noise_2dv(anchor) * 0.27
				var distance_factor := local.length()
				if form > 1.18 or (form > 0.64 and rng.randf() < smoothstep(0.64, 1.22, form) * 0.64):
					continue
				var width := Vector2(25, 48) if role == "coast_dock" else Vector2(10, 23)
				var lots := Blocks.subdivide(StringName("%s_%d_%d" % [site.id, x, z]), envelope, true,
					rng.randi(), width, height_at, reserved, 3.5 if role == "coast_dock" else 2.8)
				for lot in lots:
					var rect: Rect2 = lot.footprint
					if not _usable_lot(rect, route_segments, can_stand):
						continue
					var height := _building_height(role, distance_factor, rng)
					var ground_low: float = lot.ground_low
					var roof: float = float(lot.ground_high) + height
					var base := ground_low - 0.12
					var at := rect.get_center()
					var location := Vector3(at.x, (base + roof) * 0.5, at.y)
					var size := Vector3(rect.size.x, roof - base, rect.size.y)
					transforms.append(Transform3D(Basis.from_scale(size), location))
					colors.append(WALLS[rng.randi_range(0, WALLS.size() - 1)])
					var cap_height := 0.36 if role == "coast_dock" else 0.65
					transforms.append(Transform3D(Basis.from_scale(Vector3(size.x + 0.55, cap_height, size.z + 0.55)),
						Vector3(at.x, roof + cap_height * 0.5, at.y)))
					colors.append(ROOFS[rng.randi_range(0, ROOFS.size() - 1)])
					var lot_data := {"id": building_count, "footprint": rect, "position": location, "size": size}
					var key := _bucket(at)
					if not _buckets.has(key):
						_buckets[key] = []
					_buckets[key].append(lot_data)
					building_count += 1
		if building_count > count_before:
			var city := Batch.make_node(mesh, transforms, colors)
			city.name = str(site.id).validate_node_name()
			add_child(city)
			_built_areas.append(area.grow(8.0))
			settlement_count += 1

func is_developed(at: Vector2) -> bool:
	for area in _built_areas:
		if area.has_point(at):
			return true
	return false

func footprint_blocks(at: Vector2) -> bool:
	for lot in _nearby(at, 1):
		var rect: Rect2 = lot.footprint
		if rect.grow(0.7).has_point(at):
			return true
	return false

func update_collision(at: Vector2, walking: bool) -> void:
	if not walking:
		if not _active_bodies.is_empty():
			for body in _active_bodies.values():
				body.queue_free()
			_active_bodies.clear()
		_collision_origin = Vector2(INF, INF)
		return
	if at.distance_squared_to(_collision_origin) < 38.0 * 38.0:
		return
	_collision_origin = at
	var keep := {}
	for lot in _nearby(at, 3):
		var target: Vector3 = lot.position
		if at.distance_squared_to(Vector2(target.x, target.z)) > BODY_R * BODY_R:
			continue
		var id: int = lot.id
		keep[id] = true
		if _active_bodies.has(id):
			continue
		var body := StaticBody3D.new()
		body.position = target
		var collision := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = lot.size
		collision.shape = shape
		body.add_child(collision)
		add_child(body)
		_active_bodies[id] = body
	for id in _active_bodies.keys():
		if not keep.has(id):
			_active_bodies[id].queue_free()
			_active_bodies.erase(id)

func _nearby(at: Vector2, radius: int) -> Array:
	var result := []
	var center := _bucket(at)
	for z in range(-radius, radius + 1):
		for x in range(-radius, radius + 1):
			var id := center + Vector2i(x, z)
			if _buckets.has(id):
				result.append_array(_buckets[id])
	return result

func _bucket(at: Vector2) -> Vector2i:
	return Vector2i((at / LOT_BUCKET_M).floor())

func _local_segments(area: Rect2, corridors: Array) -> Array[PackedVector2Array]:
	var result: Array[PackedVector2Array] = []
	for corridor in corridors:
		var path: PackedVector2Array = corridor.path
		for index in range(1, path.size()):
			var a := path[index - 1]
			var b := path[index]
			var segment_bounds := Rect2(a.min(b), (b - a).abs()).grow(1.0)
			if area.intersects(segment_bounds):
				result.append(PackedVector2Array([a, b]))
	return result

func _usable_lot(rect: Rect2, segments: Array[PackedVector2Array], can_stand: Callable) -> bool:
	for x in [rect.position.x + 0.2, rect.end.x - 0.2]:
		for z in [rect.position.y + 0.2, rect.end.y - 0.2]:
			if not can_stand.call(Vector2(x, z)):
				return false
	for segment in segments:
		var at := rect.get_center()
		if Geometry2D.get_closest_point_to_segment(at, segment[0], segment[1]).distance_to(at) < 18.0 + rect.size.length() * 0.5:
			return false
	return true

func _building_height(role: String, distance: float, random: RandomNumberGenerator) -> float:
	match role:
		"port":
			return random.randf_range(16.0, 82.0) if distance < 0.42 and random.randf() < 0.48 else random.randf_range(8.0, 24.0)
		"hub":
			return random.randf_range(11.0, 33.0) if distance < 0.62 else random.randf_range(6.0, 16.0)
		"town":
			return random.randf_range(5.0, 14.0)
		"coast_dock":
			return random.randf_range(7.0, 14.0)
	return random.randf_range(3.5, 8.0)
