extends RefCounted
## Standalone 2D road-network graph with automatic endpoint/intersection snapping,
## point-on-edge projection, and A* shortest-path routing.
## Zero dependencies on game world or UI scenes.

const EPSILON := 0.001

var merge_tolerance := 1.5
var nodes: Array[Vector2] = []
var edges: Array[Dictionary] = []
var adjacency: Array = []

var _raw_polylines: Array[Dictionary] = []
var _dirty := false
var _max_speed := 10.0


func clear() -> void:
	_raw_polylines.clear()
	nodes.clear()
	edges.clear()
	adjacency.clear()
	_dirty = false
	_max_speed = 10.0


func add_polyline(id: StringName, points: PackedVector2Array, speed_mps := 10.0, bidirectional := true) -> void:
	var cleaned := _clean_polyline(points)
	if cleaned.size() < 2:
		return
	var safe_speed := maxf(0.1, speed_mps)
	_raw_polylines.append({
		"id": id,
		"points": cleaned,
		"speed_mps": safe_speed,
		"bidirectional": bidirectional,
		"bounds": _polyline_bounds(cleaned),
	})
	_max_speed = maxf(_max_speed, safe_speed)
	_dirty = true


func build() -> void:
	nodes.clear()
	edges.clear()
	adjacency.clear()
	_dirty = false

	var count := _raw_polylines.size()
	if count == 0:
		return

	# Working copies of polylines + per-polyline split distances (metres along polyline).
	var working: Array[PackedVector2Array] = []
	var cum_lengths: Array[PackedFloat32Array] = []
	var splits: Array = []
	var bounds_list: Array[Rect2] = []
	for i in count:
		var pts: PackedVector2Array = _raw_polylines[i].points.duplicate()
		working.append(pts)
		var cum := _cumulative_lengths(pts)
		cum_lengths.append(cum)
		splits.append([0.0, cum[cum.size() - 1]])
		bounds_list.append((_raw_polylines[i].bounds as Rect2).grow(merge_tolerance))

	# Detect T-junctions (endpoint-to-segment) and interior segment crossings across polyline pairs.
	for i in count:
		var pts_i: PackedVector2Array = working[i]
		var cum_i: PackedFloat32Array = cum_lengths[i]
		var b_i: Rect2 = bounds_list[i]
		for j in range(i + 1, count):
			var b_j: Rect2 = bounds_list[j]
			if not b_i.intersects(b_j):
				continue
			var pts_j: PackedVector2Array = working[j]
			var cum_j: PackedFloat32Array = cum_lengths[j]

			# 1. Endpoint snapping (T-junctions): endpoints of i onto segments of j, and vice versa.
			for end_idx in [0, pts_i.size() - 1]:
				var ep := pts_i[end_idx]
				var proj := _project_onto_polyline(ep, pts_j, cum_j)
				if proj.distance <= merge_tolerance:
					splits[j].append(proj.along)
			for end_idx in [0, pts_j.size() - 1]:
				var ep := pts_j[end_idx]
				var proj := _project_onto_polyline(ep, pts_i, cum_i)
				if proj.distance <= merge_tolerance:
					splits[i].append(proj.along)

			# 2. Segment-segment intersections between polyline i and polyline j.
			for si in range(pts_i.size() - 1):
				var a0 := pts_i[si]
				var a1 := pts_i[si + 1]
				var seg_a_bounds := Rect2(a0, Vector2.ZERO).expand(a1).grow(0.05)
				if not seg_a_bounds.intersects(b_j):
					continue
				for sj in range(pts_j.size() - 1):
					var b0 := pts_j[sj]
					var b1 := pts_j[sj + 1]
					var hit: Variant = Geometry2D.segment_intersects_segment(a0, a1, b0, b1)
					if hit is Vector2:
						var hit_pt: Vector2 = hit
						splits[i].append(cum_i[si] + a0.distance_to(hit_pt))
						splits[j].append(cum_j[sj] + b0.distance_to(hit_pt))

	# Split each polyline at its sorted split distances and register merged graph nodes & edges.
	for i in count:
		var raw: Dictionary = _raw_polylines[i]
		var pts: PackedVector2Array = working[i]
		var cum: PackedFloat32Array = cum_lengths[i]
		var total_len := cum[cum.size() - 1]
		if total_len <= EPSILON:
			continue
		var s_list: Array = splits[i]
		s_list.sort()
		var unique_splits: Array[float] = []
		for d_val in s_list:
			var d := clampf(float(d_val), 0.0, total_len)
			if unique_splits.is_empty() or d - unique_splits.back() > 0.15:
				unique_splits.append(d)
		if total_len - unique_splits.back() > 0.05:
			unique_splits.append(total_len)
		else:
			unique_splits[unique_splits.size() - 1] = total_len

		for k in range(unique_splits.size() - 1):
			var sub_pts := _slice_polyline(pts, cum, unique_splits[k], unique_splits[k + 1])
			if sub_pts.size() < 2:
				continue
			var node_a := _get_or_add_node(sub_pts[0])
			var node_b := _get_or_add_node(sub_pts[sub_pts.size() - 1])
			if node_a == node_b and _polyline_length(sub_pts) <= merge_tolerance * 2.0:
				continue
			sub_pts[0] = nodes[node_a]
			sub_pts[sub_pts.size() - 1] = nodes[node_b]
			var edge_len := _polyline_length(sub_pts)
			if edge_len <= EPSILON:
				continue
			var edge_idx := edges.size()
			edges.append({
				"id": raw.id,
				"a": node_a,
				"b": node_b,
				"points": sub_pts,
				"cum": _cumulative_lengths(sub_pts),
				"length": edge_len,
				"speed_mps": raw.speed_mps,
				"bidirectional": raw.bidirectional,
				"bounds": _polyline_bounds(sub_pts),
			})
			adjacency[node_a].append({"edge": edge_idx, "to": node_b, "reverse": false})
			if raw.bidirectional:
				adjacency[node_b].append({"edge": edge_idx, "to": node_a, "reverse": true})


func snap_point(pos: Vector2) -> Dictionary:
	_ensure_built()
	if edges.is_empty():
		return {
			"valid": false,
			"point": pos,
			"edge_index": -1,
			"distance": INF,
			"along": 0.0,
			"edge_length": 0.0,
		}
	var best_dist_sq := INF
	var best_pt := pos
	var best_edge := -1
	var best_along := 0.0

	for ei in edges.size():
		var edge: Dictionary = edges[ei]
		var b: Rect2 = edge.bounds
		var clamped := pos.clamp(b.position, b.end)
		if pos.distance_squared_to(clamped) >= best_dist_sq:
			continue
		var pts: PackedVector2Array = edge.points
		var cum: PackedFloat32Array = edge.cum
		for si in range(pts.size() - 1):
			var p0 := pts[si]
			var p1 := pts[si + 1]
			var closest := Geometry2D.get_closest_point_to_segment(pos, p0, p1)
			var d_sq := pos.distance_squared_to(closest)
			if d_sq < best_dist_sq:
				best_dist_sq = d_sq
				best_pt = closest
				best_edge = ei
				best_along = cum[si] + p0.distance_to(closest)

	return {
		"valid": best_edge >= 0,
		"point": best_pt,
		"edge_index": best_edge,
		"distance": sqrt(best_dist_sq) if best_edge >= 0 else INF,
		"along": best_along,
		"edge_length": edges[best_edge].length if best_edge >= 0 else 0.0,
	}


func find_path(from_pos: Vector2, to_pos: Vector2, optimize_time := false) -> Dictionary:
	_ensure_built()
	var start_snap := snap_point(from_pos)
	var goal_snap := snap_point(to_pos)
	if not start_snap.valid or not goal_snap.valid:
		return {"found": false, "points": PackedVector2Array(), "distance": INF, "start_snap": start_snap, "goal_snap": goal_snap}

	var start_id := nodes.size()
	var goal_id := nodes.size() + 1
	var total_nodes := nodes.size() + 2
	var start_pt: Vector2 = start_snap.point
	var goal_pt: Vector2 = goal_snap.point
	var start_edge: Dictionary = edges[start_snap.edge_index]
	var goal_edge: Dictionary = edges[goal_snap.edge_index]

	# Virtual outgoing links from start_id and incoming links into goal_id.
	var virtual_out: Dictionary = {} # node_id -> Array[Dictionary]
	var start_links: Array = []
	var d_to_b: float = maxf(0.0, start_edge.length - start_snap.along)
	start_links.append({"to": start_edge.b, "edge": start_snap.edge_index, "from_along": start_snap.along, "to_along": start_edge.length, "len": d_to_b, "speed": start_edge.speed_mps})
	if start_edge.bidirectional:
		var d_to_a: float = maxf(0.0, start_snap.along)
		start_links.append({"to": start_edge.a, "edge": start_snap.edge_index, "from_along": start_snap.along, "to_along": 0.0, "len": d_to_a, "speed": start_edge.speed_mps})
	if start_snap.edge_index == goal_snap.edge_index:
		if goal_snap.along >= start_snap.along or start_edge.bidirectional:
			var direct_len := absf(goal_snap.along - start_snap.along)
			start_links.append({"to": goal_id, "edge": start_snap.edge_index, "from_along": start_snap.along, "to_along": goal_snap.along, "len": direct_len, "speed": start_edge.speed_mps})
	virtual_out[start_id] = start_links

	# Goal connections from goal_edge.a and goal_edge.b.
	var from_a_len: float = maxf(0.0, goal_snap.along)
	var a_list: Array = virtual_out.get(goal_edge.a, [])
	a_list.append({"to": goal_id, "edge": goal_snap.edge_index, "from_along": 0.0, "to_along": goal_snap.along, "len": from_a_len, "speed": goal_edge.speed_mps})
	virtual_out[goal_edge.a] = a_list
	if goal_edge.bidirectional:
		var from_b_len: float = maxf(0.0, goal_edge.length - goal_snap.along)
		var b_list: Array = virtual_out.get(goal_edge.b, [])
		b_list.append({"to": goal_id, "edge": goal_snap.edge_index, "from_along": goal_edge.length, "to_along": goal_snap.along, "len": from_b_len, "speed": goal_edge.speed_mps})
		virtual_out[goal_edge.b] = b_list

	# A* search with binary min-heap.
	var g_score := PackedFloat64Array()
	g_score.resize(total_nodes)
	g_score.fill(INF)
	g_score[start_id] = 0.0

	var came_from := PackedInt32Array()
	came_from.resize(total_nodes)
	came_from.fill(-1)
	var came_step: Dictionary = {}

	var closed := PackedByteArray()
	closed.resize(total_nodes)
	closed.fill(0)

	var heap_nodes: Array[int] = []
	var heap_f: Array[float] = []
	var inv_max_speed := (1.0 / _max_speed) if optimize_time else 1.0
	_heap_push(heap_nodes, heap_f, start_id, start_pt.distance_to(goal_pt) * inv_max_speed)

	var found := false
	while not heap_nodes.is_empty():
		var current := _heap_pop(heap_nodes, heap_f)
		if closed[current] == 1:
			continue
		if current == goal_id:
			found = true
			break
		closed[current] = 1
		var cur_g := g_score[current]

		# Regular graph neighbors.
		if current < nodes.size():
			for link: Dictionary in adjacency[current]:
				var nxt: int = link.to
				if closed[nxt] == 1:
					continue
				var edge: Dictionary = edges[link.edge]
				var step_cost: float = edge.length / edge.speed_mps if optimize_time else edge.length
				var cand_g := cur_g + step_cost
				if cand_g < g_score[nxt]:
					g_score[nxt] = cand_g
					came_from[nxt] = current
					came_step[nxt] = {
						"edge": link.edge,
						"from_along": edge.length if link.reverse else 0.0,
						"to_along": 0.0 if link.reverse else edge.length,
					}
					var h := nodes[nxt].distance_to(goal_pt) * inv_max_speed
					_heap_push(heap_nodes, heap_f, nxt, cand_g + h)

		# Virtual neighbors (start / goal links).
		if virtual_out.has(current):
			for vlink: Dictionary in virtual_out[current]:
				var nxt: int = vlink.to
				if closed[nxt] == 1:
					continue
				var step_cost: float = vlink.len / vlink.speed if optimize_time else vlink.len
				var cand_g := cur_g + step_cost
				if cand_g < g_score[nxt]:
					g_score[nxt] = cand_g
					came_from[nxt] = current
					came_step[nxt] = {
						"edge": vlink.edge,
						"from_along": vlink.from_along,
						"to_along": vlink.to_along,
					}
					var nxt_pos := goal_pt if nxt == goal_id else nodes[nxt]
					var h := nxt_pos.distance_to(goal_pt) * inv_max_speed
					_heap_push(heap_nodes, heap_f, nxt, cand_g + h)

	if not found:
		return {"found": false, "points": PackedVector2Array(), "distance": INF, "start_snap": start_snap, "goal_snap": goal_snap}

	# Reconstruct ordered polyline waypoints.
	var steps: Array[Dictionary] = []
	var cursor := goal_id
	while cursor != start_id:
		steps.append(came_step[cursor])
		cursor = came_from[cursor]
	steps.reverse()

	var route := PackedVector2Array()
	for step in steps:
		var edge: Dictionary = edges[step.edge]
		var slice := _slice_oriented(edge.points, edge.cum, step.from_along, step.to_along)
		for pt in slice:
			if route.is_empty() or route[route.size() - 1].distance_squared_to(pt) > 0.0025:
				route.append(pt)

	if route.is_empty():
		route.append(start_pt)
	if route[route.size() - 1].distance_to(goal_pt) > 0.05:
		route.append(goal_pt)
	if to_pos.distance_to(goal_pt) > 1.5:
		route.append(to_pos)

	return {
		"found": true,
		"points": route,
		"distance": _polyline_length(route),
		"start_snap": start_snap,
		"goal_snap": goal_snap,
	}


func _ensure_built() -> void:
	if _dirty:
		build()


func _get_or_add_node(pt: Vector2) -> int:
	var tol_sq := merge_tolerance * merge_tolerance
	for i in nodes.size():
		if nodes[i].distance_squared_to(pt) <= tol_sq:
			return i
	var idx := nodes.size()
	nodes.append(pt)
	adjacency.append([])
	return idx


static func _clean_polyline(points: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for pt in points:
		if out.is_empty() or out[out.size() - 1].distance_squared_to(pt) > 0.0025:
			out.append(pt)
	return out


static func _cumulative_lengths(points: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(points.size())
	if points.is_empty():
		return cum
	cum[0] = 0.0
	var acc := 0.0
	for i in range(1, points.size()):
		acc += points[i - 1].distance_to(points[i])
		cum[i] = acc
	return cum


static func _polyline_length(points: PackedVector2Array) -> float:
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
	return total


static func _polyline_bounds(points: PackedVector2Array) -> Rect2:
	var rect := Rect2(points[0], Vector2.ZERO)
	for i in range(1, points.size()):
		rect = rect.expand(points[i])
	return rect


static func _project_onto_polyline(pos: Vector2, pts: PackedVector2Array, cum: PackedFloat32Array) -> Dictionary:
	var best_d_sq := INF
	var best_pt := pos
	var best_along := 0.0
	for i in range(pts.size() - 1):
		var p0 := pts[i]
		var p1 := pts[i + 1]
		var closest := Geometry2D.get_closest_point_to_segment(pos, p0, p1)
		var d_sq := pos.distance_squared_to(closest)
		if d_sq < best_d_sq:
			best_d_sq = d_sq
			best_pt = closest
			best_along = cum[i] + p0.distance_to(closest)
	return {"point": best_pt, "distance": sqrt(best_d_sq), "along": best_along}


static func _sample_at_distance(pts: PackedVector2Array, cum: PackedFloat32Array, d: float) -> Vector2:
	if d <= 0.0:
		return pts[0]
	var total := cum[cum.size() - 1]
	if d >= total:
		return pts[pts.size() - 1]
	for i in range(pts.size() - 1):
		if d <= cum[i + 1]:
			var seg_len := cum[i + 1] - cum[i]
			if seg_len <= EPSILON:
				return pts[i]
			return pts[i].lerp(pts[i + 1], (d - cum[i]) / seg_len)
	return pts[pts.size() - 1]


static func _slice_polyline(pts: PackedVector2Array, cum: PackedFloat32Array, d0: float, d1: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	if d1 <= d0 + EPSILON:
		out.append(_sample_at_distance(pts, cum, d0))
		return out
	out.append(_sample_at_distance(pts, cum, d0))
	for i in range(1, pts.size() - 1):
		if cum[i] > d0 + EPSILON and cum[i] < d1 - EPSILON:
			out.append(pts[i])
	out.append(_sample_at_distance(pts, cum, d1))
	return out


static func _slice_oriented(pts: PackedVector2Array, cum: PackedFloat32Array, from_d: float, to_d: float) -> PackedVector2Array:
	if to_d >= from_d:
		return _slice_polyline(pts, cum, from_d, to_d)
	var sliced := _slice_polyline(pts, cum, to_d, from_d)
	sliced.reverse()
	return sliced


static func _heap_push(heap_nodes: Array[int], heap_f: Array[float], node: int, f_val: float) -> void:
	heap_nodes.append(node)
	heap_f.append(f_val)
	var i := heap_nodes.size() - 1
	while i > 0:
		var parent := (i - 1) >> 1
		if heap_f[i] >= heap_f[parent]:
			break
		var tmp_n := heap_nodes[i]
		var tmp_f := heap_f[i]
		heap_nodes[i] = heap_nodes[parent]
		heap_f[i] = heap_f[parent]
		heap_nodes[parent] = tmp_n
		heap_f[parent] = tmp_f
		i = parent


static func _heap_pop(heap_nodes: Array[int], heap_f: Array[float]) -> int:
	var top := heap_nodes[0]
	var last_n: int = heap_nodes.pop_back()
	var last_f: float = heap_f.pop_back()
	if not heap_nodes.is_empty():
		heap_nodes[0] = last_n
		heap_f[0] = last_f
		var n := heap_nodes.size()
		var i := 0
		while true:
			var left := (i << 1) + 1
			var right := left + 1
			var smallest := i
			if left < n and heap_f[left] < heap_f[smallest]:
				smallest = left
			if right < n and heap_f[right] < heap_f[smallest]:
				smallest = right
			if smallest == i:
				break
			var tmp_n := heap_nodes[i]
			var tmp_f := heap_f[i]
			heap_nodes[i] = heap_nodes[smallest]
			heap_f[i] = heap_f[smallest]
			heap_nodes[smallest] = tmp_n
			heap_f[smallest] = tmp_f
			i = smallest
	return top
