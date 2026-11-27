extends RefCounted
## Stateful live GPS route tracker over a standalone NavGraph.
## Projects the player onto the active route, trims passed segments behind them,
## auto-reroutes on off-route deviation, computes remaining distance, arrival,
## and upcoming turn hints (&"left", &"right", &"straight", &"arrive").

const NavGraph = preload("nav_graph.gd")

var graph: NavGraph
var off_route_threshold := 14.0
var arrival_radius := 7.5
var turn_angle_threshold_rad := deg_to_rad(32.0)

var active := false
var arrived := false
var destination := Vector2.ZERO
var full_route := PackedVector2Array()
var active_route := PackedVector2Array()
var remaining_distance_m := 0.0
var next_turn: StringName = &""
var distance_to_turn_m := 0.0
var reroute_count := 0

var _needs_route := false


func _init(nav_graph: NavGraph = null) -> void:
	graph = nav_graph if nav_graph != null else NavGraph.new()


func set_destination(pos: Vector2) -> void:
	if active and not _needs_route and destination.distance_squared_to(pos) < 0.01:
		return
	destination = pos
	active = true
	arrived = false
	full_route = PackedVector2Array()
	active_route = PackedVector2Array()
	remaining_distance_m = 0.0
	next_turn = &""
	distance_to_turn_m = 0.0
	_needs_route = true


func clear_destination() -> void:
	active = false
	arrived = false
	destination = Vector2.ZERO
	full_route = PackedVector2Array()
	active_route = PackedVector2Array()
	remaining_distance_m = 0.0
	next_turn = &""
	distance_to_turn_m = 0.0
	_needs_route = false


func update(player_pos: Vector2, _player_heading := Vector2.UP) -> void:
	if not active:
		return

	if player_pos.distance_to(destination) <= arrival_radius:
		arrived = true
		active_route = PackedVector2Array()
		remaining_distance_m = 0.0
		next_turn = &"arrive"
		distance_to_turn_m = 0.0
		return
	arrived = false

	if _needs_route or full_route.size() < 2:
		_compute_route(player_pos)
		_needs_route = false

	if full_route.size() < 2:
		active_route = PackedVector2Array([player_pos, destination])
		remaining_distance_m = player_pos.distance_to(destination)
		next_turn = &"arrive" if remaining_distance_m <= 25.0 else &"straight"
		distance_to_turn_m = remaining_distance_m
		return

	var proj := _project_onto_route(player_pos, full_route)
	if proj.distance > off_route_threshold:
		reroute_count += 1
		_compute_route(player_pos)
		if full_route.size() < 2:
			active_route = PackedVector2Array([player_pos, destination])
			remaining_distance_m = player_pos.distance_to(destination)
			next_turn = &"arrive" if remaining_distance_m <= 25.0 else &"straight"
			distance_to_turn_m = remaining_distance_m
			return
		proj = _project_onto_route(player_pos, full_route)

	# Build trimmed active ribbon starting cleanly at the player's projected road position.
	var trimmed := PackedVector2Array()
	var proj_pt: Vector2 = proj.point
	if proj.distance > 1.25:
		trimmed.append(player_pos)
	trimmed.append(proj_pt)
	var next_idx: int = proj.segment + 1
	for i in range(next_idx, full_route.size()):
		var pt := full_route[i]
		if trimmed[trimmed.size() - 1].distance_squared_to(pt) > 0.04:
			trimmed.append(pt)
	if trimmed.size() < 2:
		trimmed.append(destination)

	active_route = trimmed
	remaining_distance_m = _polyline_length(active_route)
	_update_turn_hint()


func format_distance(meters := -1.0) -> String:
	var d := remaining_distance_m if meters < 0.0 else meters
	if d >= 1000.0:
		return "%.2f km" % (d / 1000.0)
	return "%d m" % maxi(0, roundi(d))


func _compute_route(player_pos: Vector2) -> void:
	if graph == null:
		full_route = PackedVector2Array([player_pos, destination])
		return
	var res := graph.find_path(player_pos, destination)
	if res.found and res.points.size() >= 2:
		full_route = res.points
	else:
		full_route = PackedVector2Array([player_pos, destination])


func _update_turn_hint() -> void:
	if active_route.size() < 2:
		next_turn = &"arrive"
		distance_to_turn_m = 0.0
		return
	if remaining_distance_m <= 20.0:
		next_turn = &"arrive"
		distance_to_turn_m = remaining_distance_m
		return

	# Simplify tightly spaced curve vertices slightly for clean turn detection.
	var dist_acc := 0.0
	for i in range(1, active_route.size() - 1):
		dist_acc += active_route[i - 1].distance_to(active_route[i])
		var d_in := _direction_before(active_route, i, 6.0)
		var d_out := _direction_after(active_route, i, 6.0)
		if d_in.length_squared() < 0.001 or d_out.length_squared() < 0.001:
			continue
		var angle := d_in.angle_to(d_out)
		if absf(angle) >= turn_angle_threshold_rad:
			# In 2D map coordinates (+X East, +Y South, -Y North):
			# angle_to < 0 (cross < 0) is a LEFT turn; angle_to > 0 (cross > 0) is a RIGHT turn.
			next_turn = &"left" if angle < 0.0 else &"right"
			distance_to_turn_m = dist_acc
			return

	next_turn = &"straight"
	distance_to_turn_m = remaining_distance_m


static func _direction_before(pts: PackedVector2Array, idx: int, span: float) -> Vector2:
	var acc := 0.0
	var anchor := pts[idx]
	var prev := anchor
	for i in range(idx - 1, -1, -1):
		var step := pts[i].distance_to(prev)
		acc += step
		prev = pts[i]
		if acc >= span:
			return (anchor - pts[i]).normalized()
	return (anchor - pts[0]).normalized()


static func _direction_after(pts: PackedVector2Array, idx: int, span: float) -> Vector2:
	var acc := 0.0
	var anchor := pts[idx]
	var prev := anchor
	for i in range(idx + 1, pts.size()):
		var step := prev.distance_to(pts[i])
		acc += step
		prev = pts[i]
		if acc >= span:
			return (pts[i] - anchor).normalized()
	return (pts[pts.size() - 1] - anchor).normalized()


static func _project_onto_route(pos: Vector2, pts: PackedVector2Array) -> Dictionary:
	var best_d_sq := INF
	var best_pt := pts[0]
	var best_seg := 0
	for i in range(pts.size() - 1):
		var closest := Geometry2D.get_closest_point_to_segment(pos, pts[i], pts[i + 1])
		var d_sq := pos.distance_squared_to(closest)
		if d_sq < best_d_sq:
			best_d_sq = d_sq
			best_pt = closest
			best_seg = i
	return {"point": best_pt, "distance": sqrt(best_d_sq), "segment": best_seg}


static func _polyline_length(pts: PackedVector2Array) -> float:
	var total := 0.0
	for i in range(1, pts.size()):
		total += pts[i - 1].distance_to(pts[i])
	return total
