extends Node3D

const RoadSurfaceMask = preload("road_surface_mask.gd")
const RoadProfile = preload("road_profile.gd")
const WIDTH := RoadProfile.DEFAULT_PAVEMENT_WIDTH
const SHOULDER_WIDTH := RoadProfile.DEFAULT_SHOULDER_WIDTH
const JUNCTION_TRIM := 5.5
const LANE_OFFSET := 2.15

var junctions: Dictionary = {}
var segments: Dictionary = {}
var crossings: Dictionary = {}
var map_areas: Array[Dictionary] = []
@export var profile := RoadProfile.new()
@export_range(0.3, 12.0, 0.05, "suffix:m") var lane_offset := LANE_OFFSET
@export_range(0.5, 50.0, 0.05, "suffix:m") var junction_trim := JUNCTION_TRIM
@export var marking_material: Material


func add_junction(id: StringName, at: Vector3) -> void:
	assert(not id.is_empty() and not junctions.has(id))
	junctions[id] = {"position": at, "segments": []}


func add_segment(id: StringName, start: StringName, end: StringName, curve: Curve3D, speed_mps: float) -> void:
	assert(junctions.has(start) and junctions.has(end) and start != end)
	assert(not segments.has(id) and curve.point_count >= 2 and speed_mps > 0.0)
	assert(curve.get_point_position(0).is_equal_approx(junctions[start].position))
	assert(curve.get_point_position(curve.point_count - 1).is_equal_approx(junctions[end].position))
	var plan := Curve3D.new()
	plan.bake_interval = curve.bake_interval
	for i in curve.point_count:
		plan.add_point(curve.get_point_position(i) * Vector3(1, 0, 1),
			curve.get_point_in(i) * Vector3(1, 0, 1), curve.get_point_out(i) * Vector3(1, 0, 1))
	segments[id] = {"start": start, "end": end, "curve": curve, "plan": plan, "speed_mps": speed_mps}
	junctions[start].segments.append(id)
	junctions[end].segments.append(id)


func add_crossing(id: StringName, segment: StringName, station: float) -> void:
	assert(segments.has(segment) and not crossings.has(id))
	assert(station > junction_trim and station < length(segment) - junction_trim)
	crossings[id] = {"segment": segment, "station": station}


func length(id: StringName) -> float:
	return (segments[id].curve as Curve3D).get_baked_length()


func sample(segment: StringName, station: float, across: float = 0.0) -> Transform3D:
	var curve: Curve3D = segments[segment].curve
	var frame := curve_frame(curve, station)
	frame.origin += frame.basis.x * across
	return frame


func curve_frame(curve: Curve3D, station: float) -> Transform3D:
	var limit := curve.get_baked_length()
	var at := clampf(station, 0, limit)
	var forward := (curve.sample_baked(minf(limit, at + 0.2)) - curve.sample_baked(maxf(0.0, at - 0.2))).normalized()
	var right := forward.cross(Vector3.UP).normalized()
	return Transform3D(Basis(right, right.cross(forward), -forward), curve.sample_baked(at))


func sample_lane(segment: StringName, station: float, reverse: bool = false) -> Transform3D:
	var frame := sample(segment, length(segment) - station if reverse else station, lane_offset if reverse else -lane_offset)
	if reverse:
		frame.basis = Basis(-frame.basis.x, frame.basis.y, -frame.basis.z)
	return frame


func crosswalk(id: StringName, across: float = 0.0) -> Transform3D:
	var crossing: Dictionary = crossings[id]
	return sample(crossing.segment, crossing.station, across)


func connected_segments(id: StringName) -> Array:
	return junctions[id].segments.duplicate()


func route_between(start: StringName, end: StringName, closed: Array[StringName] = []) -> Dictionary:
	if start == end or not junctions.has(start) or not junctions.has(end):
		return {}
	var distance := {start: 0.0}
	var previous := {}
	var pending := junctions.keys()
	while not pending.is_empty():
		var nearest: StringName = pending[0]
		for id: StringName in pending:
			if distance.get(id, INF) < distance.get(nearest, INF):
				nearest = id
		if not distance.has(nearest):
			return {}
		if nearest == end:
			var stops: Array[StringName] = [end]
			while stops[0] != start:
				stops.push_front(previous[stops[0]])
			return build_lane_route(stops)
		pending.erase(nearest)
		for id: StringName in connected_segments(nearest):
			if id in closed:
				continue
			var edge: Dictionary = segments[id]
			var other: StringName = edge.end if edge.start == nearest else edge.start
			var cost: float = distance[nearest] + length(id) / edge.speed_mps
			if cost < distance.get(other, INF):
				distance[other] = cost
				previous[other] = nearest
	return {}


func build_lane_route(stops: Array[StringName]) -> Dictionary:
	if stops.size() < 2:
		return {}
	var curve := Curve3D.new()
	curve.bake_interval = 0.35
	var route_segments: Array[StringName] = []
	var speed := INF
	for i in range(stops.size() - 1):
		var segment_id := _segment_between(stops[i], stops[i + 1])
		if segment_id.is_empty():
			return {}
		var segment: Dictionary = segments[segment_id]
		var reverse: bool = stops[i] == segment.end
		var from := junction_trim if junctions[stops[i]].segments.size() > 1 else 0.0
		var to := length(segment_id) - (junction_trim if junctions[stops[i + 1]].segments.size() > 1 else 0.0)
		var steps := maxi(1, ceili((to - from) / 1.3))
		var tangent := (to - from) / steps / 3.0
		for j in range(steps + 1):
			var frame := sample_lane(segment_id, lerpf(from, to, float(j) / steps), reverse)
			var incoming := 2.4 if j == 0 else tangent
			var outgoing := 2.4 if j == steps else tangent
			curve.add_point(frame.origin, frame.basis.z * incoming, -frame.basis.z * outgoing)
		route_segments.append(segment_id)
		speed = minf(speed, segment.speed_mps)
	var route_crossings: Dictionary = {}
	for id: StringName in crossings:
		if crossings[id].segment in route_segments:
			route_crossings[id] = curve.get_closest_offset(crosswalk(id).origin)
	return {"curve": curve, "speed_mps": speed, "crossings": route_crossings, "segments": route_segments}


func _segment_between(start: StringName, end: StringName) -> StringName:
	if not junctions.has(start):
		return &""
	for id: StringName in connected_segments(start):
		var segment: Dictionary = segments[id]
		if segment.start == end or segment.end == end:
			return id
	return &""


func closest_road(world_position: Vector3) -> Vector2:
	var distance_squared := INF
	var road_height := 0.0
	var xz := world_position * Vector3(1, 0, 1)
	for segment: Dictionary in segments.values():
		var plan: Curve3D = segment.plan
		var curve: Curve3D = segment.curve
		var along := plan.get_closest_offset(xz)
		var lateral_squared := plan.sample_baked(along).distance_squared_to(xz)
		if lateral_squared < distance_squared:
			distance_squared = lateral_squared
			road_height = curve.sample_baked(along * curve.get_baked_length() / plan.get_baked_length()).y
	return Vector2(sqrt(distance_squared), road_height)


func build() -> void:
	map_areas.clear()
	var half_width := profile.pavement_width * 0.5
	var junction_edges: Dictionary = {}
	for id: StringName in segments:
		var segment: Dictionary = segments[id]
		var limits := _segment_limits(id)
		var left_side := PackedVector2Array()
		var right_side := PackedVector2Array()
		var steps := maxi(1, ceili((limits.y - limits.x) / 1.1))
		for step in range(steps + 1):
			var station := lerpf(limits.x, limits.y, float(step) / steps)
			var frame := sample(id, station)
			left_side.append(_xz(frame.origin - frame.basis.x * half_width))
			right_side.append(_xz(frame.origin + frame.basis.x * half_width))
		_register_edges(junction_edges, segment.start, left_side[0], right_side[0])
		_register_edges(junction_edges, segment.end, left_side[-1], right_side[-1])
		right_side.reverse()
		left_side.append_array(right_side)
		map_areas.append({"kind": "road", "polygon": left_side})

	for id: StringName in junction_edges:
		var hull := Geometry2D.convex_hull(junction_edges[id])
		hull.remove_at(hull.size() - 1)
		map_areas.append({"kind": "road", "polygon": hull})

func bake_surface_mask(bounds: Rect2, resolution := RoadSurfaceMask.SIZE, joins: Array[Dictionary] = []) -> Image:
	var areas := map_areas.duplicate()
	areas.append_array(joins)
	return RoadSurfaceMask.bake(areas, bounds, profile.shoulder_width, resolution)


func build_markings(height_at: Callable) -> void:
	var paint := SurfaceTool.new()
	paint.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half_width := profile.pavement_width * 0.5
	for id: StringName in segments:
		var limits := _segment_limits(id)
		var edge := half_width * 0.91
		for side: float in [-1.0, 1.0]:
			var across := side * edge
			_append_marking(paint, id, limits.x, limits.y, across - 0.06, across + 0.06, height_at)
		for station in range(3 + ceili(limits.x), floori(limits.y) - 3, 7):
			if not _near_crossing(id, station):
				_append_marking(paint, id, station, station + 2.8, -0.07, 0.07, height_at)
	for crossing: Dictionary in crossings.values():
		var stripes_per_side := floori((half_width - 0.4) / 0.81)
		for stripe in range(-stripes_per_side, stripes_per_side + 1):
			var across := stripe * 0.81
			_append_marking(paint, crossing.segment, crossing.station - 1.08, crossing.station + 1.08,
				across - 0.22, across + 0.22, height_at)
	paint.generate_normals()
	var instance := MeshInstance3D.new()
	instance.name = "Markings"
	instance.mesh = paint.commit()
	instance.material_override = marking_material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)


func _segment_limits(id: StringName) -> Vector2:
	var segment: Dictionary = segments[id]
	var from := junction_trim if junctions[segment.start].segments.size() > 1 else 0.0
	var to := length(id) - (junction_trim if junctions[segment.end].segments.size() > 1 else 0.0)
	assert(from < to)
	return Vector2(from, to)


func _near_crossing(id: StringName, station: float) -> bool:
	for crossing: Dictionary in crossings.values():
		if crossing.segment == id and absf(crossing.station - station - 1.4) < 5.0:
			return true
	return false


func _register_edges(edges: Dictionary, junction: StringName, left: Vector2, right: Vector2) -> void:
	if junctions[junction].segments.size() < 2:
		return
	if not edges.has(junction):
		edges[junction] = PackedVector2Array()
	edges[junction].append(left)
	edges[junction].append(right)


func _append_marking(tool: SurfaceTool, id: StringName, from: float, to: float, left: float, right: float, height_at: Callable) -> void:
	var previous_left := Vector3.ZERO
	var previous_right := Vector3.ZERO
	var steps := maxi(1, ceili((to - from) / 0.38))
	for step in range(steps + 1):
		var station := lerpf(from, to, float(step) / steps)
		var frame := sample(id, station)
		var a := frame.origin + frame.basis.x * left
		var b := frame.origin + frame.basis.x * right
		a.y = height_at.call(_xz(a)) + 0.012
		b.y = height_at.call(_xz(b)) + 0.012
		if step > 0:
			_triangle(tool, previous_left, previous_right, a)
			_triangle(tool, a, previous_right, b)
		previous_left = a
		previous_right = b


func _triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	var flip := (b - a).cross(c - a).y > 0.0
	for point: Vector3 in [a, c if flip else b, b if flip else c]:
		tool.add_vertex(point)


func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
