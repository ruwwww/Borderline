extends SceneTree

const RoadNetwork = preload("../road_network.gd")
const BOUNDS := Rect2(-48.0, -30.0, 135.0, 90.0)
const STEP := 0.75
const GRID_SIZE := Vector2i(181, 121)
const RUNS := 9
const WARMUPS := 2


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var geometry_ms := PackedFloat64Array()
	var mask_ms := PackedFloat64Array()
	var height_ms := PackedFloat64Array()
	var valid := true
	var max_edge_rise := 0.0
	for run in range(RUNS + WARMUPS):
		var start := Time.get_ticks_usec()
		var roads := _fixture()
		var geometry_end := Time.get_ticks_usec()
		var mask := roads.bake_surface_mask(BOUNDS)
		var mask_end := Time.get_ticks_usec()
		var heights := _grade_grid(roads)
		var height_end := Time.get_ticks_usec()
		if run >= WARMUPS:
			geometry_ms.append((geometry_end - start) / 1000.0)
			mask_ms.append((mask_end - geometry_end) / 1000.0)
			height_ms.append((height_end - mask_end) / 1000.0)
		var road_color := _coverage(mask, Vector2(-22.0, 0.0))
		var shoulder_color := _coverage(mask, Vector2(-22.0, 6.0))
		var ground_color := _coverage(mask, Vector2(-22.0, 9.0))
		var junction_color := _coverage(mask, Vector2.ZERO)
		var route := roads.route_between(&"west", &"north")
		max_edge_rise = maxf(max_edge_rise, _edge_probe(roads))
		valid = (valid and roads.map_areas.size() == 4 and not route.is_empty()
			and road_color.r > 0.9 and shoulder_color.r < 0.1 and shoulder_color.g > 0.9
			and junction_color.r > 0.9 and ground_color.g < 0.1
			and heights.size() == GRID_SIZE.x * GRID_SIZE.y and max_edge_rise < 0.025)
		roads.free()
	print(JSON.stringify({
		"fixture": "rolling_t_junction_v1",
		"engine": Engine.get_version_info().string,
		"platform": OS.get_name(),
		"warmup_runs": WARMUPS,
		"measured_runs": RUNS,
		"terrain_spacing_m": STEP,
		"terrain_bounds_m": [BOUNDS.position.x, BOUNDS.position.y, BOUNDS.size.x, BOUNDS.size.y],
		"terrain_samples": GRID_SIZE.x * GRID_SIZE.y,
		"alignment_and_footprint_ms": _timings(geometry_ms),
		"material_mask_cpu_ms": _timings(mask_ms),
		"terrain_grading_cpu_ms": _timings(height_ms),
		"max_edge_rise_over_11_cm_m": max_edge_rise,
		"checks_passed": valid,
	}, "\t"))
	quit(0 if valid else 1)


func _fixture() -> RoadNetwork:
	var roads := RoadNetwork.new()
	roads.add_junction(&"west", Vector3(-42.0, 0.6, 0.0))
	roads.add_junction(&"junction", Vector3(0.0, 2.0, 0.0))
	roads.add_junction(&"ridge", Vector3(78.0, 4.3, -14.0))
	roads.add_junction(&"north", Vector3(4.0, 2.0, -24.0))
	_segment(roads, &"west_to_junction", &"west", &"junction", Vector3(-17.0, 0.0, 0.0), Vector3(16.0, 0.0, 0.0))
	_segment(roads, &"junction_to_ridge", &"junction", &"ridge", Vector3(-27.0, 0.0, 0.0), Vector3(25.0, 0.0, -5.0))
	_segment(roads, &"junction_to_north", &"junction", &"north", Vector3(0.0, 0.0, -8.0), Vector3(2.0, 0.0, -7.0))
	roads.build()
	return roads


func _segment(roads: RoadNetwork, id: StringName, start: StringName, end: StringName, handle_out: Vector3, handle_end: Vector3) -> void:
	var curve := Curve3D.new()
	curve.bake_interval = 0.5
	curve.add_point(roads.junctions[start].position, Vector3.ZERO, handle_out)
	curve.add_point(roads.junctions[end].position, -handle_end)
	roads.add_segment(id, start, end, curve, 10.0)


func _grade_grid(roads: RoadNetwork) -> PackedFloat32Array:
	var heights := PackedFloat32Array()
	heights.resize(GRID_SIZE.x * GRID_SIZE.y)
	for z in GRID_SIZE.y:
		for x in GRID_SIZE.x:
			heights[z * GRID_SIZE.x + x] = _height(roads, BOUNDS.position + Vector2(x, z) * STEP)
	return heights


func _height(roads: RoadNetwork, xz: Vector2) -> float:
	var alignment := roads.closest_road(Vector3(xz.x, 0, xz.y))
	var base := 0.024 * xz.x + 1.3 * sin(xz.x / 22.0) * cos(xz.y / 11.0) + 0.044 * xz.y
	return roads.profile.grade(alignment.x, alignment.y, base)


func _edge_probe(roads: RoadNetwork) -> float:
	var maximum := 0.0
	var half_width := roads.profile.pavement_width * 0.5
	for x in range(-36, -7):
		for side: float in [-1.0, 1.0]:
			var before := _height(roads, Vector2(x, (half_width - 0.055) * side))
			var after := _height(roads, Vector2(x, (half_width + 0.055) * side))
			maximum = maxf(maximum, absf(before - after))
	return maximum


func _coverage(mask: Image, xz: Vector2) -> Color:
	var pixel := (xz - BOUNDS.position) / BOUNDS.size * Vector2(mask.get_size())
	return mask.get_pixelv(Vector2i(pixel))


func _timings(samples: PackedFloat64Array) -> Dictionary:
	samples.sort()
	return {"p50": samples[floori(samples.size() * 0.5)], "p95": samples[ceili(samples.size() * 0.95) - 1]}
