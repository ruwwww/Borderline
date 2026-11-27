class_name TrafficNetwork
extends RefCounted

## Standalone directed road-lane graph for map-wide vehicle traffic, roadside parking,
## and pedestrian verges. Zero dependencies on world/ or game-specific singletons.

const DEFAULT_MERGE_TOLERANCE := 2.5

class LaneEdge:
	extends RefCounted
	var id: StringName = &""
	var index: int = -1
	var points: PackedVector2Array = PackedVector2Array()
	var center_points: PackedVector2Array = PackedVector2Array()
	var cum_dist: PackedFloat32Array = PackedFloat32Array()
	var total_length: float = 0.0
	var speed_mps: float = 10.0
	var lane_offset: float = 1.8
	var from_node: int = -1
	var to_node: int = -1
	var reverse_edge: int = -1
	var next_edges: Array[int] = []

var merge_tolerance: float = DEFAULT_MERGE_TOLERANCE
var edges: Array[LaneEdge] = []
var nodes: Array[Vector2] = []
var _raw_polylines: Array[Dictionary] = []
var _dirty: bool = false


func clear() -> void:
	_raw_polylines.clear()
	edges.clear()
	nodes.clear()
	_dirty = false


## Ingests a 2D (Vector2) or 3D (Vector3 -> XZ) road centerline polyline.
func add_road_polyline(
	id: StringName,
	points: Variant,
	speed_mps: float = 10.0,
	lane_offset: float = 1.8,
	bidirectional: bool = true
) -> void:
	var pts2 := _to_packed_vec2(points)
	if pts2.size() < 2:
		return
	_raw_polylines.append({
		"id": id,
		"points": pts2,
		"speed_mps": maxf(speed_mps, 1.0),
		"lane_offset": maxf(lane_offset, 0.0),
		"bidirectional": bidirectional,
	})
	_dirty = true


func ensure_built() -> void:
	if _dirty:
		rebuild()


func rebuild() -> void:
	edges.clear()
	nodes.clear()
	_dirty = false
	if _raw_polylines.is_empty():
		return

	# 1. Collect all raw endpoints for T-junction splitting
	var split_candidates: Array[Vector2] = []
	for raw in _raw_polylines:
		var pts: PackedVector2Array = raw["points"]
		split_candidates.append(pts[0])
		split_candidates.append(pts[pts.size() - 1])

	# 2. Split polylines at interior T-junctions & build directed lane edges
	for raw in _raw_polylines:
		var pts: PackedVector2Array = raw["points"]
		var sub_chains := _split_at_tjunctions(pts, split_candidates, merge_tolerance)
		for chain in sub_chains:
			if chain.size() < 2:
				continue
			var fwd_idx := _add_directed_edge(
				raw["id"],
				chain,
				float(raw["speed_mps"]),
				float(raw["lane_offset"])
			)
			if bool(raw["bidirectional"]) and fwd_idx >= 0:
				var rev_chain := PackedVector2Array()
				for i in range(chain.size() - 1, -1, -1):
					rev_chain.append(chain[i])
				var rev_idx := _add_directed_edge(
					raw["id"],
					rev_chain,
					float(raw["speed_mps"]),
					float(raw["lane_offset"])
				)
				if rev_idx >= 0:
					edges[fwd_idx].reverse_edge = rev_idx
					edges[rev_idx].reverse_edge = fwd_idx

	# 3. Connect outgoing edges at each node
	var outgoing_by_node: Dictionary = {}
	for e in edges:
		if not outgoing_by_node.has(e.from_node):
			outgoing_by_node[e.from_node] = []
		(outgoing_by_node[e.from_node] as Array).append(e.index)

	for e in edges:
		var candidates: Array = outgoing_by_node.get(e.to_node, [])
		for next_idx_v in candidates:
			var next_idx := int(next_idx_v)
			if next_idx != e.reverse_edge:
				e.next_edges.append(next_idx)


func sample_edge(edge_idx: int, s: float) -> Dictionary:
	if edge_idx < 0 or edge_idx >= edges.size():
		return {}
	var e := edges[edge_idx]
	var clamped_s := clampf(s, 0.0, e.total_length)
	var pts := e.points
	var cdist := e.cum_dist
	if pts.size() < 2:
		return {}

	var seg_idx := 0
	for i in range(pts.size() - 1):
		if clamped_s <= cdist[i + 1] or i == pts.size() - 2:
			seg_idx = i
			break

	var s0 := cdist[seg_idx]
	var s1 := cdist[seg_idx + 1]
	var seg_len := maxf(s1 - s0, 0.0001)
	var t := clampf((clamped_s - s0) / seg_len, 0.0, 1.0)
	var pos := pts[seg_idx].lerp(pts[seg_idx + 1], t)
	var dir := (pts[seg_idx + 1] - pts[seg_idx]).normalized()
	if dir.length_squared() < 0.0001:
		dir = Vector2.UP
	return {
		"pos_xz": pos,
		"dir_xz": dir,
		"s": clamped_s,
	}


func pick_next_edge(edge_idx: int, rng: RandomNumberGenerator) -> int:
	if edge_idx < 0 or edge_idx >= edges.size():
		return -1
	var e := edges[edge_idx]
	if not e.next_edges.is_empty():
		return e.next_edges[rng.randi() % e.next_edges.size()]
	if e.reverse_edge >= 0:
		return e.reverse_edge
	return -1


## Returns candidate lane spawn points within [min_dist, max_dist] of pos_xz.
func query_lanes_near(pos_xz: Vector2, min_dist: float, max_dist: float, step_m: float = 28.0) -> Array[Dictionary]:
	ensure_built()
	var results: Array[Dictionary] = []
	var min_sq := min_dist * min_dist
	var max_sq := max_dist * max_dist
	for e in edges:
		if e.total_length < 6.0:
			continue
		var s := minf(4.0, e.total_length * 0.25)
		while s < e.total_length - 2.0:
			var sample := sample_edge(e.index, s)
			if not sample.is_empty():
				var p: Vector2 = sample["pos_xz"]
				var d_sq := p.distance_squared_to(pos_xz)
				if d_sq >= min_sq and d_sq <= max_sq:
					results.append({
						"edge_idx": e.index,
						"s": s,
						"pos_xz": p,
						"dir_xz": sample["dir_xz"],
						"speed_mps": e.speed_mps,
					})
			s += step_m
	return results


## Returns roadside shoulder/verge slots offset outward from lane edges.
func get_shoulder_slots_near(
	pos_xz: Vector2,
	min_dist: float,
	max_dist: float,
	extra_offset: float = 2.2,
	step_m: float = 36.0
) -> Array[Dictionary]:
	ensure_built()
	var results: Array[Dictionary] = []
	var min_sq := min_dist * min_dist
	var max_sq := max_dist * max_dist
	for e in edges:
		if e.total_length < 10.0:
			continue
		var s := 6.0
		while s < e.total_length - 6.0:
			var sample := sample_edge(e.index, s)
			if not sample.is_empty():
				var lane_p: Vector2 = sample["pos_xz"]
				var dir: Vector2 = sample["dir_xz"]
				var right := Vector2(-dir.y, dir.x)
				var shoulder_p := lane_p + right * extra_offset
				var d_sq := shoulder_p.distance_squared_to(pos_xz)
				if d_sq >= min_sq and d_sq <= max_sq:
					results.append({
						"edge_idx": e.index,
						"s": s,
						"pos_xz": shoulder_p,
						"dir_xz": dir,
					})
			s += step_m
	return results


func _add_directed_edge(
	id: StringName,
	center_pts: PackedVector2Array,
	speed_mps: float,
	lane_offset: float
) -> int:
	var lane_pts := _offset_polyline_right(center_pts, lane_offset)
	var cum := PackedFloat32Array()
	cum.resize(lane_pts.size())
	cum[0] = 0.0
	var total := 0.0
	for i in range(1, lane_pts.size()):
		total += lane_pts[i - 1].distance_to(lane_pts[i])
		cum[i] = total
	if total < 1.0:
		return -1

	var e := LaneEdge.new()
	e.id = id
	e.index = edges.size()
	e.center_points = center_pts
	e.points = lane_pts
	e.cum_dist = cum
	e.total_length = total
	e.speed_mps = speed_mps
	e.lane_offset = lane_offset
	e.from_node = _intern_node(center_pts[0])
	e.to_node = _intern_node(center_pts[center_pts.size() - 1])
	edges.append(e)
	return e.index


func _intern_node(pos: Vector2) -> int:
	var tol_sq := merge_tolerance * merge_tolerance
	for i in range(nodes.size()):
		if nodes[i].distance_squared_to(pos) <= tol_sq:
			return i
	nodes.append(pos)
	return nodes.size() - 1


static func _offset_polyline_right(pts: PackedVector2Array, offset: float) -> PackedVector2Array:
	if is_zero_approx(offset) or pts.size() < 2:
		return pts
	var out := PackedVector2Array()
	out.resize(pts.size())
	for i in range(pts.size()):
		var dir := Vector2.ZERO
		if i == 0:
			dir = (pts[1] - pts[0]).normalized()
		elif i == pts.size() - 1:
			dir = (pts[i] - pts[i - 1]).normalized()
		else:
			var d0 := (pts[i] - pts[i - 1]).normalized()
			var d1 := (pts[i + 1] - pts[i]).normalized()
			dir = (d0 + d1).normalized()
			if dir.length_squared() < 0.001:
				dir = d1
		var right := Vector2(-dir.y, dir.x)
		out[i] = pts[i] + right * offset
	return out


static func _split_at_tjunctions(
	pts: PackedVector2Array,
	candidates: Array[Vector2],
	tol: float
) -> Array[PackedVector2Array]:
	# Build a list of points with interior split projections inserted
	var expanded: Array[Vector2] = [pts[0]]
	var split_flags: Array[bool] = [false]
	var tol_sq := tol * tol

	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var ab := b - a
		var ab_len_sq := ab.length_squared()
		if ab_len_sq > 4.0:
			var hits: Array[Dictionary] = []
			for c in candidates:
				if c.distance_squared_to(a) <= tol_sq or c.distance_squared_to(b) <= tol_sq:
					continue
				var t := clampf((c - a).dot(ab) / ab_len_sq, 0.0, 1.0)
				if t <= 0.02 or t >= 0.98:
					continue
				var proj := a + ab * t
				if proj.distance_squared_to(c) <= tol_sq:
					hits.append({"t": t, "pt": proj})
			hits.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return float(x["t"]) < float(y["t"]))
			var last_t := 0.0
			for h in hits:
				var ht := float(h["t"])
				if ht - last_t > 0.02:
					expanded.append(h["pt"])
					split_flags.append(true)
					last_t = ht
		expanded.append(b)
		split_flags.append(false)

	var chains: Array[PackedVector2Array] = []
	var cur := PackedVector2Array([expanded[0]])
	for i in range(1, expanded.size()):
		cur.append(expanded[i])
		if split_flags[i] and i < expanded.size() - 1:
			chains.append(cur)
			cur = PackedVector2Array([expanded[i]])
	if cur.size() >= 2:
		chains.append(cur)
	return chains


static func _to_packed_vec2(points: Variant) -> PackedVector2Array:
	var out := PackedVector2Array()
	if points is PackedVector2Array:
		return points
	if points is PackedVector3Array:
		for p in points:
			out.append(Vector2(p.x, p.z))
		return out
	if points is Array:
		for p in points:
			if p is Vector2:
				out.append(p)
			elif p is Vector3:
				out.append(Vector2(p.x, p.z))
	return out
