extends "res://addons/road_corridor/road_network.gd"

const Layout = preload("layout.gd")
const BUCKET_WIDTH := 24.0

var _local_segments: Dictionary = {}


func build_region(target_height: Callable, east_height: float) -> void:
	for x in Layout.CITY_X.size():
		for z in Layout.CITY_Z.size():
			_add_site(Layout.grid_id(x, z), Vector2(Layout.CITY_X[x], Layout.CITY_Z[z]), target_height)
	for id: StringName in Layout.SPINE:
		var at: Vector2 = Layout.SPINE[id]
		if id == &"market_west" or id == &"ridge_gateway":
			add_junction(id, Vector3(at.x, 0.017 if id == &"market_west" else east_height, at.y))
		else:
			_add_site(id, at, target_height)
	for x in Layout.CITY_X.size():
		for z in Layout.CITY_Z.size():
			if x > 0:
				_link(Layout.grid_id(x - 1, z), Layout.grid_id(x, z), 8.5)
			if z > 0:
				_link(Layout.grid_id(x, z - 1), Layout.grid_id(x, z), 8.5)
	for chain in Layout.CHAINS:
		for i in range(1, chain.size()):
			_link(chain[i - 1], chain[i], 13.0)
	build()


func _add_site(id: StringName, at: Vector2, height: Callable) -> void:
	add_junction(id, Vector3(at.x, height.call(at), at.y))


func _link(start: StringName, end: StringName, speed: float) -> void:
	var a: Vector3 = junctions[start].position
	var b: Vector3 = junctions[end].position
	var curve := Curve3D.new()
	curve.bake_interval = 2.0
	var tangent := (b - a) / 3.0
	curve.add_point(a, Vector3.ZERO, tangent)
	curve.add_point(b, -tangent)
	add_segment(StringName("%s__%s" % [start, end]), start, end, curve, speed)
	var p := Vector2(a.x, a.z)
	var q := Vector2(b.x, b.z)
	var grade_limit := profile.pavement_width * 0.5 + profile.shoulder_width + profile.grading_width
	var min_bucket := _bucket(p.min(q) - Vector2.ONE * grade_limit)
	var max_bucket := _bucket(p.max(q) + Vector2.ONE * grade_limit)
	var offset := q - p
	var section := [p, offset, 1.0 / offset.length_squared(), a.y, b.y]
	for x in range(min_bucket.x, max_bucket.x + 1):
		for z in range(min_bucket.y, max_bucket.y + 1):
			var key := Vector2i(x, z)
			if not _local_segments.has(key):
				_local_segments[key] = []
			_local_segments[key].append(section)


func local_alignment(at: Vector2) -> Vector2:
	var key := _bucket(at)
	if not _local_segments.has(key):
		return Vector2(INF, 0)
	var best_distance := INF
	var height := 0.0
	for section: Array in _local_segments[key]:
		var offset: Vector2 = at - section[0]
		var segment: Vector2 = section[1]
		var ratio := clampf(offset.dot(segment) * section[2], 0.0, 1.0)
		var distance := (offset - segment * ratio).length_squared()
		if distance < best_distance:
			best_distance = distance
			height = lerpf(section[3], section[4], ratio)
	return Vector2(sqrt(best_distance), height)


func _bucket(point: Vector2) -> Vector2i:
	return Vector2i((point / BUCKET_WIDTH).floor())
