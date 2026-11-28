extends RefCounted
## Procedural street graph generator based on Parish & Müller (2001) / t-mw/citygen.
## Uses a deterministic priority queue (`global_goals` + `local_constraints`),
## spatial-hash-accelerated intersection/snapping/splitting, locked backbone preservation,
## and full-segment constraint screening.

const Contract = preload("res://addons/city_layout/city_layout_contract.gd")
const PriorityQueue = preload("res://addons/city_layout/priority_queue.gd")

const DEFAULT_SEGMENT_LENGTHS := {
	Contract.ROAD_CLASS_ARTERIAL: 500.0,
	Contract.ROAD_CLASS_COLLECTOR: 250.0,
	Contract.ROAD_CLASS_LOCAL: 165.0,
}

const DEFAULT_MAX_DEPTH := {
	Contract.ROAD_CLASS_ARTERIAL: 10,
	Contract.ROAD_CLASS_COLLECTOR: 6,
	Contract.ROAD_CLASS_LOCAL: 3,
}

const DEFAULT_BRANCH_PROBABILITY := {
	Contract.ROAD_CLASS_ARTERIAL: 0.78,
	Contract.ROAD_CLASS_COLLECTOR: 0.68,
	Contract.ROAD_CLASS_LOCAL: 0.55,
}

const DEFAULT_SNAP_RADIUS_M := 45.0
const DEFAULT_MIN_LENGTH_M := 32.0
const DEFAULT_SPLIT_MIN_SUBSEGMENT_M := 14.0
const DEFAULT_MAX_NODES := 520
const DEFAULT_MAX_EDGES := 760
const DEFAULT_SPATIAL_CELL_M := 250.0
const ANGLE_LIMIT_DEG := 28.0
const COLLINEAR_CROSS_EPS := 0.0872 # ~sin(5 deg)
const COLLINEAR_DIST_EPS_M := 6.0


static func generate(config: Dictionary, constraint_query: Object = null) -> Dictionary:
	return new().run(config, constraint_query)


var _rng := RandomNumberGenerator.new()
var _queue := PriorityQueue.new()
var _query: Object
var _control_map: Dictionary = {}
var _bounds := Rect2()
var _density_scale := 1.0
var _pattern_override := ""
var _max_grade_override := -1.0

var _segment_lengths: Dictionary = DEFAULT_SEGMENT_LENGTHS.duplicate()
var _max_depth: Dictionary = DEFAULT_MAX_DEPTH.duplicate()
var _branch_prob: Dictionary = DEFAULT_BRANCH_PROBABILITY.duplicate()
var _snap_radius_m := DEFAULT_SNAP_RADIUS_M
var _min_length_m := DEFAULT_MIN_LENGTH_M
var _max_nodes := DEFAULT_MAX_NODES
var _max_edges := DEFAULT_MAX_EDGES
var _cell_size_m := DEFAULT_SPATIAL_CELL_M

## Creation-ordered storage (never iterated via Dictionary.keys()).
var _nodes: Array[Dictionary] = []
var _edges: Array[Dictionary] = []
var _node_adj: Array[Array] = [] # Array of Array[int] (active edge indices per node)
var _node_grid: Dictionary = {} # Vector2i -> Array[int]
var _edge_grid: Dictionary = {} # Vector2i -> Array[int]
var _edge_stamp: Array[int] = []
var _node_stamp: Array[int] = []
var _query_stamp := 0

var _expected_attachments: Array[Dictionary] = []
var _attachment_node_by_id: Dictionary = {}
var _active_edge_count := 0
var _rejected_counts: Dictionary = {}


func run(config: Dictionary, constraint_query: Object = null) -> Dictionary:
	_reset_state(config, constraint_query)

	var backbone_segments: Array = config.get("backbone_segments", _control_map.get("backbone_segments", []))
	var backbone_attachments: Array = config.get("backbone_attachments", _control_map.get("backbone_attachments", []))

	_insert_backbone(backbone_segments, backbone_attachments)
	_seed_initial_proposals()

	while not _queue.is_empty():
		if _nodes.size() >= _max_nodes or _active_edge_count >= _max_edges:
			break
		var cand: Variant = _queue.pop()
		if not (cand is Dictionary):
			continue
		var result := local_constraints(cand, _graph_view(), _query)
		if bool(result.get("accepted", false)):
			if not bool(result.get("terminated", false)):
				var edge_idx := int(result["edge_idx"])
				global_goals(_edges[edge_idx], _build_goal_context(cand, result))
		else:
			var reason := str(result.get("reason", "rejected"))
			_rejected_counts[reason] = int(_rejected_counts.get(reason, 0)) + 1

	return _export_graph()


func global_goals(accepted_edge: Dictionary, ctx: Dictionary) -> Array:
	var proposals: Array = []
	var end_node_idx := int(accepted_edge["v_idx"])
	var start_xz := Contract.to_vec2(accepted_edge["u_xz"])
	var end_xz := Contract.to_vec2(accepted_edge["v_xz"])
	var road_class := str(accepted_edge["road_class"])
	var t := float(ctx.get("t", 0.0))
	var depth := int(ctx.get("step_depth", 0))
	var max_d := int(_max_depth.get(road_class, 4))
	if depth >= max_d:
		return proposals

	var district := _sample_district(end_xz)
	var district_id := str(district.get("id", accepted_edge.get("district_id", "")))
	var pattern := _resolve_pattern(district, str(accepted_edge.get("pattern", "")))
	var local_density := clampf(float(district.get("effective_density", float(district.get("density", 1.0)) * _density_scale)), 0.25, 2.5)
	var base_angle := (end_xz - start_xz).angle()

	# 1. Straight continuation (t + 1.0)
	var cont_angle := _steer_angle(base_angle, end_xz, pattern, district, true)
	var cont_class := road_class
	var cont_len := _segment_length_for(cont_class, local_density, district)
	var cont_cand := _make_candidate(
		end_node_idx, end_xz, cont_angle, cont_len, cont_class,
		t + 1.0, depth + 1, int(accepted_edge["idx"]), district_id, pattern
	)
	_queue.push(cont_cand, float(cont_cand["t"]))
	proposals.append(cont_cand)

	# 2. Left and right branches (+-90 deg +- pattern jitter), delayed so arterials build first
	var district_bp := float(district.get("branch_probability", 0.85))
	var branch_spec := _branch_targets(road_class, local_density, depth, district_bp)
	for b_info in branch_spec:
		var b_class := str(b_info["road_class"])
		var b_prob := clampf(float(b_info["prob"]), 0.0, 0.98)
		var b_delay_min := float(b_info["delay_min"])
		var b_delay_max := float(b_info["delay_max"])
		for side_sign: float in [-1.0, 1.0]:
			if _rng.randf() > b_prob:
				continue
			var raw_branch := base_angle + side_sign * PI * 0.5
			var b_angle := _steer_angle(raw_branch, end_xz, pattern, district, false)
			var b_len := _segment_length_for(b_class, local_density, district)
			var b_delay := _rng.randf_range(b_delay_min, b_delay_max)
			var b_cand := _make_candidate(
				end_node_idx, end_xz, b_angle, b_len, b_class,
				t + b_delay, 1 if b_class != road_class else depth + 1,
				int(accepted_edge["idx"]), district_id, pattern
			)
			_queue.push(b_cand, float(b_cand["t"]))
			proposals.append(b_cand)

	return proposals


func local_constraints(candidate: Dictionary, _graph: Dictionary, query: Object) -> Dictionary:
	var start_idx := int(candidate.get("start_node_idx", -1))
	if start_idx < 0 or start_idx >= _nodes.size():
		return {"accepted": false, "reason": "invalid_start_node"}

	var a := _nodes[start_idx]["xz"] as Vector2
	var b := Contract.to_vec2(candidate.get("end_xz", a))
	var road_class := str(candidate.get("road_class", Contract.ROAD_CLASS_LOCAL))
	var district_id := str(candidate.get("district_id", ""))
	var pattern := str(candidate.get("pattern", Contract.PATTERN_GRID))

	# Bound clipping before screening
	if _bounds.has_area() and not _bounds.has_point(b):
		var clip_bounds := _clip_ray_to_rect(a, b, _bounds)
		if clip_bounds < 0.0:
			return {"accepted": false, "reason": "out_of_bounds"}
		b = a.lerp(b, clip_bounds)

	if a.distance_to(b) < _min_length_m:
		return {"accepted": false, "reason": "too_short"}

	# Screen full segment (allow shortening at clip_t > 0)
	var scr := _screen_with_clip(a, b, road_class, query)
	if not bool(scr.get("ok", false)):
		return {"accepted": false, "reason": str(scr.get("reason", "screen_rejected"))}
	b = scr["end_xz"]

	var end_node_idx := -1
	var split_edge_idx := -1
	var split_point := Vector2.ZERO
	var terminated := false

	# Priority (a): Closest intersection against existing edges
	var nearby_edges := _query_edges(a, b, _snap_radius_m)
	var best_t := INF
	var best_hit_edge := -1
	var best_hit_pt := Vector2.ZERO

	for e_idx in nearby_edges:
		var edge := _edges[e_idx]
		if not bool(edge["active"]):
			continue
		if int(edge["u_idx"]) == start_idx or int(edge["v_idx"]) == start_idx:
			continue
		var u_xz: Vector2 = _nodes[int(edge["u_idx"])]["xz"]
		var v_xz: Vector2 = _nodes[int(edge["v_idx"])]["xz"]
		var hit := _segment_intersection(a, b, u_xz, v_xz)
		if bool(hit["hit"]):
			var tc := float(hit["t1"])
			if tc > 1e-4 and tc < best_t:
				best_t = tc
				best_hit_edge = e_idx
				best_hit_pt = hit["point"]

	if best_hit_edge >= 0:
		terminated = true
		var hit_edge := _edges[best_hit_edge]
		var hu_idx := int(hit_edge["u_idx"])
		var hv_idx := int(hit_edge["v_idx"])
		var hu_xz: Vector2 = _nodes[hu_idx]["xz"]
		var hv_xz: Vector2 = _nodes[hv_idx]["xz"]
		var du := best_hit_pt.distance_to(hu_xz)
		var dv := best_hit_pt.distance_to(hv_xz)
		if du <= _snap_radius_m and du <= dv and hu_idx != start_idx:
			end_node_idx = hu_idx
			b = hu_xz
		elif dv <= _snap_radius_m and hv_idx != start_idx:
			end_node_idx = hv_idx
			b = hv_xz
		else:
			split_edge_idx = best_hit_edge
			split_point = best_hit_pt
			b = best_hit_pt
	else:
		# Priority (b): Node snapping / loop closure near candidate end
		var nearby_nodes := _query_nodes(b, _snap_radius_m)
		var best_node_dist := _snap_radius_m
		var best_node_idx := -1
		for n_idx in nearby_nodes:
			if n_idx == start_idx:
				continue
			var n_xz: Vector2 = _nodes[n_idx]["xz"]
			var d := b.distance_to(n_xz)
			if d <= best_node_dist:
				best_node_dist = d
				best_node_idx = n_idx
		if best_node_idx >= 0:
			terminated = true
			end_node_idx = best_node_idx
			b = _nodes[best_node_idx]["xz"]
		else:
			# Priority (c): Edge proximity / T-junction snap near candidate end
			var end_edges := _query_edges(b, b, _snap_radius_m)
			var best_edge_dist := _snap_radius_m
			var best_prox_edge := -1
			var best_prox_pt := Vector2.ZERO
			for e_idx in end_edges:
				var edge := _edges[e_idx]
				if not bool(edge["active"]):
					continue
				if int(edge["u_idx"]) == start_idx or int(edge["v_idx"]) == start_idx:
					continue
				var u_xz: Vector2 = _nodes[int(edge["u_idx"])]["xz"]
				var v_xz: Vector2 = _nodes[int(edge["v_idx"])]["xz"]
				var closest := Geometry2D.get_closest_point_to_segment(b, u_xz, v_xz)
				var d := b.distance_to(closest)
				if d <= best_edge_dist:
					best_edge_dist = d
					best_prox_edge = e_idx
					best_prox_pt = closest
			if best_prox_edge >= 0:
				terminated = true
				var prox_edge := _edges[best_prox_edge]
				var pu_idx := int(prox_edge["u_idx"])
				var pv_idx := int(prox_edge["v_idx"])
				var pu_xz: Vector2 = _nodes[pu_idx]["xz"]
				var pv_xz: Vector2 = _nodes[pv_idx]["xz"]
				var du := best_prox_pt.distance_to(pu_xz)
				var dv := best_prox_pt.distance_to(pv_xz)
				if du <= _snap_radius_m and du <= dv and pu_idx != start_idx:
					end_node_idx = pu_idx
					b = pu_xz
				elif dv <= _snap_radius_m and pv_idx != start_idx:
					end_node_idx = pv_idx
					b = pv_xz
				else:
					split_edge_idx = best_prox_edge
					split_point = best_prox_pt
					b = best_prox_pt

	# Priority (d): Validity guards BEFORE mutating graph
	var seg_len := a.distance_to(b)
	if seg_len < _min_length_m:
		return {"accepted": false, "reason": "post_snap_too_short"}

	if end_node_idx == start_idx:
		return {"accepted": false, "reason": "self_loop"}

	if end_node_idx >= 0 and _has_edge_between(start_idx, end_node_idx):
		return {"accepted": false, "reason": "duplicate_edge"}

	if split_edge_idx >= 0:
		var se := _edges[split_edge_idx]
		var su_xz: Vector2 = _nodes[int(se["u_idx"])]["xz"]
		var sv_xz: Vector2 = _nodes[int(se["v_idx"])]["xz"]
		if split_point.distance_to(su_xz) < DEFAULT_SPLIT_MIN_SUBSEGMENT_M or split_point.distance_to(sv_xz) < DEFAULT_SPLIT_MIN_SUBSEGMENT_M:
			return {"accepted": false, "reason": "split_subsegment_too_short"}

	# Re-verify no residual crossing caused by snapping b
	var post_edges := _query_edges(a, b, 2.0)
	for e_idx in post_edges:
		if e_idx == split_edge_idx:
			continue
		var edge := _edges[e_idx]
		if not bool(edge["active"]):
			continue
		var eu := int(edge["u_idx"])
		var ev := int(edge["v_idx"])
		if eu == start_idx or ev == start_idx or (end_node_idx >= 0 and (eu == end_node_idx or ev == end_node_idx)):
			continue
		var hit := _segment_intersection(a, b, _nodes[eu]["xz"], _nodes[ev]["xz"])
		if bool(hit["hit"]):
			return {"accepted": false, "reason": "post_snap_residual_crossing"}

	# Collinear overlap check against nearby edges
	for e_idx in post_edges:
		var edge := _edges[e_idx]
		if not bool(edge["active"]) or e_idx == split_edge_idx:
			continue
		var eu := int(edge["u_idx"])
		var ev := int(edge["v_idx"])
		if _segments_collinear_overlap(a, b, _nodes[eu]["xz"], _nodes[ev]["xz"]):
			return {"accepted": false, "reason": "collinear_overlap"}

	# Acute angle guard (< 28 deg) at start_idx, end_node_idx, or split_edge_idx
	var dir_from_start := (b - a).normalized()
	if not _check_incident_angles(start_idx, dir_from_start):
		return {"accepted": false, "reason": "acute_angle_start"}

	if end_node_idx >= 0:
		if not _check_incident_angles(end_node_idx, -dir_from_start):
			return {"accepted": false, "reason": "acute_angle_end"}
	elif split_edge_idx >= 0:
		var se := _edges[split_edge_idx]
		var su_xz: Vector2 = _nodes[int(se["u_idx"])]["xz"]
		var sv_xz: Vector2 = _nodes[int(se["v_idx"])]["xz"]
		if _angle_deg(-dir_from_start, (su_xz - split_point).normalized()) < ANGLE_LIMIT_DEG:
			return {"accepted": false, "reason": "acute_angle_split_u"}
		if _angle_deg(-dir_from_start, (sv_xz - split_point).normalized()) < ANGLE_LIMIT_DEG:
			return {"accepted": false, "reason": "acute_angle_split_v"}

	# Post-snap full segment screening
	var final_scr := _call_screen_segment(query, a, b, road_class)
	if not bool(final_scr.get("ok", false)):
		return {"accepted": false, "reason": str(final_scr.get("reason", "post_snap_screen_rejected"))}

	# Bounds check on final endpoint (if snapped to an existing backbone node near border, allow if inside or existing)
	if end_node_idx < 0 and _bounds.has_area() and not _bounds.has_point(b):
		return {"accepted": false, "reason": "post_snap_out_of_bounds"}

	# Commit mutations atomically
	if split_edge_idx >= 0:
		var split_elev := _sample_height(b, float(final_scr.get("elevation_b", 0.0)))
		end_node_idx = _add_node(b, split_elev, false, "", district_id, final_scr.get("needs_local_data", []))
		_split_edge(split_edge_idx, end_node_idx, query)
	elif end_node_idx < 0:
		var end_elev := _sample_height(b, float(final_scr.get("elevation_b", 0.0)))
		end_node_idx = _add_node(b, end_elev, false, "", district_id, final_scr.get("needs_local_data", []))

	var new_edge_idx := _add_edge(
		start_idx, end_node_idx, road_class, false, "",
		district_id, pattern, final_scr
	)
	return {
		"accepted": true,
		"edge_idx": new_edge_idx,
		"end_node_idx": end_node_idx,
		"terminated": terminated,
	}


static func validate_graph(graph: Dictionary, expected_attachments: Array = []) -> Dictionary:
	var errors: Array[String] = []
	var nodes: Variant = graph.get("nodes", [])
	var edges: Variant = graph.get("edges", [])
	if not (nodes is Array) or not (edges is Array):
		return {"ok": false, "errors": ["graph must contain nodes and edges arrays"]}

	var node_by_id: Dictionary = {}
	var node_xz_by_id: Dictionary = {}
	var attachment_nodes: Dictionary = {}
	for n_var in nodes:
		var n: Dictionary = n_var
		var nid := str(n.get("id", ""))
		if nid.is_empty() or node_by_id.has(nid):
			errors.append("invalid or duplicate node id: %s" % nid)
			continue
		var xz := Contract.to_vec2(n)
		node_by_id[nid] = n
		node_xz_by_id[nid] = xz
		var att_id := str(n.get("attachment_id", ""))
		if not att_id.is_empty():
			attachment_nodes[att_id] = n

	var pair_seen: Dictionary = {}
	var edge_records: Array[Dictionary] = []
	var computed_degree: Dictionary = {}
	for nid in node_by_id:
		computed_degree[nid] = 0

	for e_var in edges:
		var e: Dictionary = e_var
		var eid := str(e.get("id", ""))
		var u := str(e.get("from_node_id", e.get("u", "")))
		var v := str(e.get("to_node_id", e.get("v", "")))
		if not node_xz_by_id.has(u) or not node_xz_by_id.has(v):
			errors.append("edge %s references missing endpoint" % eid)
			continue
		if u == v:
			errors.append("self-loop on %s (%s)" % [u, eid])
			continue
		var pair_key := "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		if pair_seen.has(pair_key):
			errors.append("duplicate edge between %s and %s (%s, %s)" % [u, v, pair_seen[pair_key], eid])
			continue
		pair_seen[pair_key] = eid
		var u_xz: Vector2 = node_xz_by_id[u]
		var v_xz: Vector2 = node_xz_by_id[v]
		if u_xz.distance_to(v_xz) <= Contract.COORD_EPSILON_M:
			errors.append("zero-length edge %s (%s -> %s)" % [eid, u, v])
			continue
		computed_degree[u] = int(computed_degree[u]) + 1
		computed_degree[v] = int(computed_degree[v]) + 1
		edge_records.append({"id": eid, "u": u, "v": v, "u_xz": u_xz, "v_xz": v_xz})

	# Check degree / is_junction consistency
	for n_var in nodes:
		var n: Dictionary = n_var
		var nid := str(n.get("id", ""))
		if not computed_degree.has(nid):
			continue
		var deg := int(computed_degree[nid])
		if int(n.get("degree", -1)) != deg:
			errors.append("node %s degree mismatch: stored %d vs actual %d" % [nid, int(n.get("degree", -1)), deg])
		if bool(n.get("is_junction", false)) != (deg >= 3):
			errors.append("node %s is_junction mismatch" % nid)

	# Check un-split crossings & collinear overlaps
	for i in range(edge_records.size()):
		var a := edge_records[i]
		for j in range(i + 1, edge_records.size()):
			var b := edge_records[j]
			var share_endpoint: bool = (
				a["u"] == b["u"] or a["u"] == b["v"] or a["v"] == b["u"] or a["v"] == b["v"]
			)
			if _segments_collinear_overlap(a["u_xz"], a["v_xz"], b["u_xz"], b["v_xz"], 0.05):
				errors.append("collinear overlapping edges %s and %s" % [a["id"], b["id"]])
			if not share_endpoint:
				var hit := _segment_intersection(a["u_xz"], a["v_xz"], b["u_xz"], b["v_xz"])
				if bool(hit["hit"]):
					errors.append("un-split crossing between %s and %s" % [a["id"], b["id"]])

	# Check exact backbone attachment coordinate preservation (< 1e-4 m)
	var attachments_to_check := expected_attachments
	if attachments_to_check.is_empty():
		var embedded: Variant = graph.get("backbone_attachments", [])
		if embedded is Array:
			attachments_to_check = embedded
	for att_var in attachments_to_check:
		if not (att_var is Dictionary):
			continue
		var att: Dictionary = att_var
		var att_id := str(att.get("id", att.get("attachment_id", "")))
		if att_id.is_empty():
			continue
		if not attachment_nodes.has(att_id):
			errors.append("missing backbone attachment node: %s" % att_id)
			continue
		var expected_xz := Contract.to_vec2(att)
		var actual_xz := Contract.to_vec2(attachment_nodes[att_id])
		var dist := expected_xz.distance_to(actual_xz)
		if dist >= Contract.COORD_EPSILON_M:
			errors.append("backbone attachment %s drifted by %.6f m" % [att_id, dist])
		if not bool(attachment_nodes[att_id].get("is_backbone", false)):
			errors.append("backbone attachment %s missing is_backbone=true" % att_id)

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"node_count": node_by_id.size(),
		"edge_count": edge_records.size(),
	}


func _reset_state(config: Dictionary, constraint_query: Object) -> void:
	_query = constraint_query
	_control_map = config.get("control_map", config)
	_rng.seed = int(config.get("seed", _control_map.get("seed", 88807732)))
	_queue.clear()

	_bounds = Contract.to_rect2(_control_map.get("district_bounds_xz_m", config.get("district_bounds_xz_m", Rect2())))
	_density_scale = clampf(float(config.get("density_scale", _control_map.get("density_scale", 1.0))), 0.2, 3.0)
	_pattern_override = str(config.get("pattern_override", _control_map.get("pattern_override", "")))
	_max_grade_override = float(config.get("max_grade_override", _control_map.get("max_grade_override", -1.0)))

	_segment_lengths = DEFAULT_SEGMENT_LENGTHS.duplicate()
	var custom_lens: Variant = config.get("segment_lengths", _control_map.get("segment_lengths", {}))
	if custom_lens is Dictionary:
		for k in custom_lens:
			_segment_lengths[str(k)] = float(custom_lens[k])

	_max_depth = DEFAULT_MAX_DEPTH.duplicate()
	var custom_depth: Variant = config.get("max_depth", _control_map.get("max_depth", {}))
	if custom_depth is Dictionary:
		for k in custom_depth:
			_max_depth[str(k)] = int(custom_depth[k])

	_branch_prob = DEFAULT_BRANCH_PROBABILITY.duplicate()
	var custom_prob: Variant = config.get("branch_probability", _control_map.get("branch_probability", {}))
	if custom_prob is Dictionary:
		for k in custom_prob:
			_branch_prob[str(k)] = float(custom_prob[k])

	_snap_radius_m = float(config.get("snap_radius_m", _control_map.get("snap_radius_m", DEFAULT_SNAP_RADIUS_M)))
	_min_length_m = maxf(DEFAULT_SPLIT_MIN_SUBSEGMENT_M, float(config.get("min_length_m", _control_map.get("min_length_m", DEFAULT_MIN_LENGTH_M))))
	_max_nodes = int(config.get("max_nodes", _control_map.get("max_nodes", roundi(DEFAULT_MAX_NODES * clampf(0.6 + 0.4 * _density_scale, 0.5, 1.5)))))
	_max_edges = int(config.get("max_edges", _control_map.get("max_edges", roundi(DEFAULT_MAX_EDGES * clampf(0.6 + 0.4 * _density_scale, 0.5, 1.5)))))
	_cell_size_m = maxf(_snap_radius_m * 2.0, float(config.get("spatial_cell_m", DEFAULT_SPATIAL_CELL_M)))

	_nodes.clear()
	_edges.clear()
	_node_adj.clear()
	_node_grid.clear()
	_edge_grid.clear()
	_edge_stamp.clear()
	_node_stamp.clear()
	_query_stamp = 0
	_expected_attachments.clear()
	_attachment_node_by_id.clear()
	_active_edge_count = 0
	_rejected_counts.clear()


func _insert_backbone(backbone_segments: Array, backbone_attachments: Array) -> void:
	# Normalize attachment descriptors
	var attachments: Array[Dictionary] = []
	for att_var in backbone_attachments:
		if not (att_var is Dictionary):
			continue
		var att: Dictionary = att_var
		var att_id := str(att.get("id", att.get("attachment_id", "")))
		var xz := Contract.to_vec2(att)
		var item := {
			"id": att_id,
			"xz_m": [xz.x, xz.y],
			"xz": xz,
			"directions_deg": att.get("directions_deg", []),
			"road_class": str(att.get("road_class", Contract.ROAD_CLASS_ARTERIAL)),
		}
		attachments.append(item)
		_expected_attachments.append({"id": att_id, "xz_m": [xz.x, xz.y]})

	# Pre-insert backbone segments, splitting any segment that passes through an attachment point
	for seg_var in backbone_segments:
		if not (seg_var is Dictionary):
			continue
		var seg: Dictionary = seg_var
		var link_id := str(seg.get("id", seg.get("link_id", "backbone")))
		var road_class := str(seg.get("road_class", Contract.ROAD_CLASS_BACKBONE))
		var pts_raw: Variant = seg.get("points_xz_m", seg.get("path_xz_m", null))
		var pts: Array[Vector2] = []
		if pts_raw is Array and (pts_raw as Array).size() >= 2:
			for p in pts_raw:
				pts.append(Contract.to_vec2(p))
		elif seg.has("from_xz_m") and seg.has("to_xz_m"):
			pts.append(Contract.to_vec2(seg["from_xz_m"]))
			pts.append(Contract.to_vec2(seg["to_xz_m"]))
		elif seg.has("u_xz") and seg.has("v_xz"):
			pts.append(Contract.to_vec2(seg["u_xz"]))
			pts.append(Contract.to_vec2(seg["v_xz"]))
		if pts.size() < 2:
			continue

		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			if p0.distance_to(p1) <= Contract.COORD_EPSILON_M:
				continue
			# Find any attachments lying strictly along (p0, p1) so they become exact locked nodes
			var chain: Array[Dictionary] = [{"t": 0.0, "xz": p0, "att": {}}, {"t": 1.0, "xz": p1, "att": {}}]
			var seg_vec := p1 - p0
			var seg_len_sq := seg_vec.length_squared()
			for att in attachments:
				var axz: Vector2 = att["xz"]
				var t := clampf((axz - p0).dot(seg_vec) / seg_len_sq, 0.0, 1.0)
				var proj := p0 + seg_vec * t
				if proj.distance_to(axz) <= 1.0:
					if t <= 1e-4:
						chain[0]["xz"] = axz
						chain[0]["att"] = att
					elif t >= 1.0 - 1e-4:
						chain[-1]["xz"] = axz
						chain[-1]["att"] = att
					else:
						chain.append({"t": t, "xz": axz, "att": att})

			chain.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["t"]) < float(b["t"]))
			for k in range(chain.size() - 1):
				var ca := chain[k]
				var cb := chain[k + 1]
				var axz: Vector2 = ca["xz"]
				var bxz: Vector2 = cb["xz"]
				if axz.distance_to(bxz) <= Contract.COORD_EPSILON_M:
					continue
				var u_idx := _find_or_add_backbone_node(axz, ca["att"])
				var v_idx := _find_or_add_backbone_node(bxz, cb["att"])
				if u_idx != v_idx and not _has_edge_between(u_idx, v_idx):
					var scr := _call_screen_segment(_query, axz, bxz, road_class)
					_add_edge(u_idx, v_idx, road_class, true, link_id, "", Contract.PATTERN_GRID, scr)

	# Ensure any standalone attachment not on a polyline still exists as a locked node
	for att in attachments:
		var att_id := str(att["id"])
		if not _attachment_node_by_id.has(att_id):
			_find_or_add_backbone_node(att["xz"], att)


func _find_or_add_backbone_node(xz: Vector2, att: Dictionary) -> int:
	var att_id := str(att.get("id", ""))
	if not att_id.is_empty() and _attachment_node_by_id.has(att_id):
		return int(_attachment_node_by_id[att_id])

	# Match existing backbone node within 1e-4 m (or 0.5 m if same position)
	for n_idx in _query_nodes(xz, 0.5):
		var n := _nodes[n_idx]
		if bool(n["is_backbone"]) and (n["xz"] as Vector2).distance_to(xz) <= 0.5:
			if not att_id.is_empty() and str(n["attachment_id"]).is_empty():
				n["attachment_id"] = att_id
				n["xz"] = xz # Snap exact attachment coordinate
				_attachment_node_by_id[att_id] = n_idx
			return n_idx

	var district := _sample_district(xz)
	var elev := _sample_height(xz, 0.0)
	var idx := _add_node(xz, elev, true, att_id, str(district.get("id", "")), [])
	if not att_id.is_empty():
		_attachment_node_by_id[att_id] = idx
	return idx


func _seed_initial_proposals() -> void:
	var cardinal_deg := [0.0, 90.0, 180.0, -90.0]
	for att in _expected_attachments:
		var att_id := str(att["id"])
		if not _attachment_node_by_id.has(att_id):
			continue
		var n_idx := int(_attachment_node_by_id[att_id])
		var start_xz: Vector2 = _nodes[n_idx]["xz"]
		var district := _sample_district(start_xz)
		var district_id := str(district.get("id", ""))
		var pattern := _resolve_pattern(district, "")
		var density := clampf(float(district.get("effective_density", float(district.get("density", 1.0)) * _density_scale)), 0.25, 2.5)
		var step_len := _segment_length_for(Contract.ROAD_CLASS_ARTERIAL, density, district)
		for deg in cardinal_deg:
			var angle := deg_to_rad(float(deg))
			if pattern == Contract.PATTERN_COASTAL_GRID and district.has("angle_deg"):
				angle += deg_to_rad(float(district["angle_deg"]))
			var cand := _make_candidate(
				n_idx, start_xz, angle, step_len, Contract.ROAD_CLASS_ARTERIAL,
				0.0, 1, -1, district_id, pattern
			)
			_queue.push(cand, 0.0)


func _build_goal_context(cand: Dictionary, result: Dictionary) -> Dictionary:
	return {
		"t": float(cand.get("t", 0.0)),
		"step_depth": int(cand.get("step_depth", 0)),
		"terminated": bool(result.get("terminated", false)),
	}


func _make_candidate(
		start_node_idx: int,
		start_xz: Vector2,
		angle_rad: float,
		length_m: float,
		road_class: String,
		t: float,
		step_depth: int,
		parent_edge_idx: int,
		district_id: String,
		pattern: String
) -> Dictionary:
	var end_xz := start_xz + Vector2.from_angle(angle_rad) * length_m
	return {
		"start_node_idx": start_node_idx,
		"start_xz": start_xz,
		"end_xz": end_xz,
		"angle_rad": angle_rad,
		"road_class": road_class,
		"t": t,
		"step_depth": step_depth,
		"parent_edge_idx": parent_edge_idx,
		"district_id": district_id,
		"pattern": pattern,
	}


func _sample_district(xz: Vector2) -> Dictionary:
	if _query != null and _query.has_method("district_at"):
		var d: Variant = _query.call("district_at", xz)
		if d is Dictionary:
			return d
	var districts: Variant = _control_map.get("districts", [])
	if districts is Array:
		for d_var in districts:
			if not (d_var is Dictionary):
				continue
			var d: Dictionary = d_var
			if d.has("bounds_xz_m"):
				if Contract.to_rect2(d["bounds_xz_m"]).has_point(xz):
					return d
	return {}


func _resolve_pattern(district: Dictionary, fallback: String) -> String:
	if not _pattern_override.is_empty():
		return _pattern_override
	var dp := str(district.get("pattern", ""))
	if not dp.is_empty():
		return dp
	if not fallback.is_empty():
		return fallback
	return Contract.PATTERN_GRID


func _segment_length_for(road_class: String, density: float, district: Dictionary = {}) -> float:
	var spacing_key := "%s_spacing_m" % road_class
	var base := float(district.get(spacing_key, _segment_lengths.get(road_class, 200.0)))
	var scale := clampf(1.10 - 0.10 * density, 0.82, 1.25)
	return maxf(_min_length_m + 5.0, base * scale)


func _steer_angle(raw_angle: float, at_xz: Vector2, pattern: String, district: Dictionary, is_continuation: bool) -> float:
	match pattern:
		Contract.PATTERN_COASTAL_GRID:
			var pref_rad := deg_to_rad(float(district.get("angle_deg", 0.0)))
			var rel := wrapf(raw_angle - pref_rad, -PI, PI)
			var snapped_quad := roundf(rel / (PI * 0.5)) * (PI * 0.5)
			var jitter := deg_to_rad(_rng.randf_range(-1.5, 1.5))
			return pref_rad + snapped_quad + jitter
		Contract.PATTERN_ORGANIC:
			var limit := 14.0 if is_continuation else 12.0
			return raw_angle + deg_to_rad(_rng.randf_range(-limit, limit))
		Contract.PATTERN_RADIAL:
			var anchor := Contract.to_vec2(district.get("anchor_xz_m", _bounds.get_center()))
			var to_anchor := anchor - at_xz
			if to_anchor.length() > 80.0:
				var radial_angle := to_anchor.angle()
				var tangent_angle := radial_angle + PI * 0.5
				# Gently align toward nearest radial or tangential direction
				var best_target := radial_angle
				var best_diff := INF
				for candidate_dir in [radial_angle, radial_angle + PI, tangent_angle, tangent_angle + PI]:
					var diff := absf(wrapf(raw_angle - float(candidate_dir), -PI, PI))
					if diff < best_diff:
						best_diff = diff
						best_target = float(candidate_dir)
				if best_diff < deg_to_rad(42.0):
					return lerpf(raw_angle, raw_angle + wrapf(best_target - raw_angle, -PI, PI), 0.55) + deg_to_rad(_rng.randf_range(-3.0, 3.0))
			return raw_angle + deg_to_rad(_rng.randf_range(-4.0, 4.0))
		_:
			# PATTERN_GRID
			var grid_deg := float(district.get("angle_deg", 0.0))
			if absf(grid_deg) > 0.01:
				var pref := deg_to_rad(grid_deg)
				var rel := wrapf(raw_angle - pref, -PI, PI)
				var quad := roundf(rel / (PI * 0.5)) * (PI * 0.5)
				return pref + quad + deg_to_rad(_rng.randf_range(-0.5, 0.5))
			return raw_angle + deg_to_rad(_rng.randf_range(-0.5, 0.5))


func _branch_targets(road_class: String, density: float, depth: int, district_branch_prob: float = 0.85) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var bp_scale := clampf(district_branch_prob / 0.85, 0.5, 1.2)
	match road_class:
		Contract.ROAD_CLASS_ARTERIAL:
			var art_prob := float(_branch_prob.get(Contract.ROAD_CLASS_ARTERIAL, 0.78)) * bp_scale * clampf(0.75 + 0.25 * density, 0.5, 1.25)
			if depth % 3 == 1:
				out.append({"road_class": Contract.ROAD_CLASS_ARTERIAL, "prob": art_prob, "delay_min": 2.0, "delay_max": 2.6})
			else:
				var col_prob := float(_branch_prob.get(Contract.ROAD_CLASS_COLLECTOR, 0.68)) * bp_scale * clampf(0.6 + 0.4 * density, 0.35, 1.3)
				out.append({"road_class": Contract.ROAD_CLASS_COLLECTOR, "prob": col_prob, "delay_min": 2.4, "delay_max": 3.2})
		Contract.ROAD_CLASS_COLLECTOR:
			var col_prob := float(_branch_prob.get(Contract.ROAD_CLASS_COLLECTOR, 0.68)) * bp_scale * clampf(0.55 + 0.45 * density, 0.3, 1.3)
			if depth % 2 == 1:
				out.append({"road_class": Contract.ROAD_CLASS_COLLECTOR, "prob": col_prob * 0.78, "delay_min": 2.2, "delay_max": 3.0})
			if density >= 0.55:
				var loc_prob := float(_branch_prob.get(Contract.ROAD_CLASS_LOCAL, 0.55)) * bp_scale * clampf(density, 0.3, 1.35)
				out.append({"road_class": Contract.ROAD_CLASS_LOCAL, "prob": loc_prob * 0.85, "delay_min": 3.2, "delay_max": 4.2})
		Contract.ROAD_CLASS_LOCAL:
			if density >= 0.70:
				var loc_prob := float(_branch_prob.get(Contract.ROAD_CLASS_LOCAL, 0.55)) * bp_scale * clampf(0.65 * density, 0.2, 0.95)
				out.append({"road_class": Contract.ROAD_CLASS_LOCAL, "prob": loc_prob, "delay_min": 3.5, "delay_max": 4.8})
	return out


func _screen_with_clip(a: Vector2, b: Vector2, road_class: String, query: Object) -> Dictionary:
	var scr := _call_screen_segment(query, a, b, road_class)
	if bool(scr.get("ok", false)):
		scr["end_xz"] = b
		return scr
	var clip_t := float(scr.get("clip_t", -1.0))
	if clip_t > 0.0 and clip_t < 1.0:
		var b_short := a.lerp(b, clip_t * 0.96)
		if a.distance_to(b_short) >= _min_length_m:
			var rescr := _call_screen_segment(query, a, b_short, road_class)
			if bool(rescr.get("ok", false)):
				rescr["end_xz"] = b_short
				return rescr
			return rescr
	return scr


func _call_screen_segment(query: Object, a: Vector2, b: Vector2, road_class: String) -> Dictionary:
	if query != null and query.has_method("screen_segment"):
		var res: Variant = query.call("screen_segment", a, b, road_class, _max_grade_override)
		if res is Dictionary:
			return res
	var ea := _sample_height(a, 0.0)
	var eb := _sample_height(b, 0.0)
	var dist := maxf(a.distance_to(b), 1.0)
	return {
		"ok": true,
		"clip_t": 1.0,
		"reason": "",
		"max_grade": absf(eb - ea) / dist,
		"min_elevation_m": minf(ea, eb),
		"needs_local_data": [],
		"elevation_a": ea,
		"elevation_b": eb,
	}


func _sample_height(xz: Vector2, fallback: float) -> float:
	if _query != null and _query.has_method("height_at"):
		return float(_query.call("height_at", xz))
	return fallback


func _add_node(xz: Vector2, elevation_m: float, is_backbone: bool, attachment_id: String, district_id: String, needs_local_data: Array) -> int:
	var idx := _nodes.size()
	_nodes.append({
		"idx": idx,
		"xz": xz,
		"elevation_m": elevation_m,
		"is_backbone": is_backbone,
		"attachment_id": attachment_id,
		"district_id": district_id,
		"needs_local_data": needs_local_data.duplicate(),
	})
	_node_adj.append([])
	_node_stamp.append(0)
	var cell := _cell_of(xz)
	if not _node_grid.has(cell):
		_node_grid[cell] = []
	_node_grid[cell].append(idx)
	return idx


func _add_edge(
		u_idx: int,
		v_idx: int,
		road_class: String,
		is_backbone: bool,
		backbone_link_id: String,
		district_id: String,
		pattern: String,
		scr: Dictionary
) -> int:
	var idx := _edges.size()
	var u_xz: Vector2 = _nodes[u_idx]["xz"]
	var v_xz: Vector2 = _nodes[v_idx]["xz"]
	_edges.append({
		"idx": idx,
		"u_idx": u_idx,
		"v_idx": v_idx,
		"u_xz": u_xz,
		"v_xz": v_xz,
		"road_class": road_class,
		"is_backbone": is_backbone,
		"backbone_link_id": backbone_link_id,
		"district_id": district_id,
		"pattern": pattern,
		"max_grade": float(scr.get("max_grade", 0.0)),
		"min_elevation_m": float(scr.get("min_elevation_m", 0.0)),
		"needs_local_data": scr.get("needs_local_data", []).duplicate(),
		"active": true,
	})
	_edge_stamp.append(0)
	_node_adj[u_idx].append(idx)
	_node_adj[v_idx].append(idx)
	_index_edge_cells(idx, u_xz, v_xz)
	_active_edge_count += 1
	return idx


func _split_edge(edge_idx: int, mid_node_idx: int, query: Object) -> void:
	var old_edge := _edges[edge_idx]
	old_edge["active"] = false
	_active_edge_count -= 1

	var u_idx := int(old_edge["u_idx"])
	var v_idx := int(old_edge["v_idx"])
	_node_adj[u_idx].erase(edge_idx)
	_node_adj[v_idx].erase(edge_idx)

	var u_xz: Vector2 = _nodes[u_idx]["xz"]
	var m_xz: Vector2 = _nodes[mid_node_idx]["xz"]
	var v_xz: Vector2 = _nodes[v_idx]["xz"]

	var rc := str(old_edge["road_class"])
	var is_bb := bool(old_edge["is_backbone"])
	var link_id := str(old_edge["backbone_link_id"])
	var dist_id := str(old_edge["district_id"])
	var pat := str(old_edge["pattern"])

	var scr_a := _call_screen_segment(query, u_xz, m_xz, rc)
	var scr_b := _call_screen_segment(query, m_xz, v_xz, rc)
	if scr_a.get("needs_local_data", []).is_empty():
		scr_a["needs_local_data"] = old_edge["needs_local_data"]
	if scr_b.get("needs_local_data", []).is_empty():
		scr_b["needs_local_data"] = old_edge["needs_local_data"]

	_add_edge(u_idx, mid_node_idx, rc, is_bb, link_id, dist_id, pat, scr_a)
	_add_edge(mid_node_idx, v_idx, rc, is_bb, link_id, dist_id, pat, scr_b)


func _index_edge_cells(edge_idx: int, a: Vector2, b: Vector2) -> void:
	var min_c := _cell_of(Vector2(minf(a.x, b.x), minf(a.y, b.y)))
	var max_c := _cell_of(Vector2(maxf(a.x, b.x), maxf(a.y, b.y)))
	for cx in range(min_c.x, max_c.x + 1):
		for cy in range(min_c.y, max_c.y + 1):
			var cell := Vector2i(cx, cy)
			if not _edge_grid.has(cell):
				_edge_grid[cell] = []
			_edge_grid[cell].append(edge_idx)


func _query_nodes(center: Vector2, radius_m: float) -> Array[int]:
	_query_stamp += 1
	var out: Array[int] = []
	var min_c := _cell_of(center - Vector2(radius_m, radius_m))
	var max_c := _cell_of(center + Vector2(radius_m, radius_m))
	for cx in range(min_c.x, max_c.x + 1):
		for cy in range(min_c.y, max_c.y + 1):
			var cell := Vector2i(cx, cy)
			if not _node_grid.has(cell):
				continue
			for n_idx: int in _node_grid[cell]:
				if _node_stamp[n_idx] != _query_stamp:
					_node_stamp[n_idx] = _query_stamp
					out.append(n_idx)
	return out


func _query_edges(a: Vector2, b: Vector2, pad_m: float) -> Array[int]:
	_query_stamp += 1
	var out: Array[int] = []
	var min_p := Vector2(minf(a.x, b.x) - pad_m, minf(a.y, b.y) - pad_m)
	var max_p := Vector2(maxf(a.x, b.x) + pad_m, maxf(a.y, b.y) + pad_m)
	var min_c := _cell_of(min_p)
	var max_c := _cell_of(max_p)
	for cx in range(min_c.x, max_c.x + 1):
		for cy in range(min_c.y, max_c.y + 1):
			var cell := Vector2i(cx, cy)
			if not _edge_grid.has(cell):
				continue
			for e_idx: int in _edge_grid[cell]:
				if _edge_stamp[e_idx] != _query_stamp:
					_edge_stamp[e_idx] = _query_stamp
					out.append(e_idx)
	return out


func _cell_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / _cell_size_m), floori(p.y / _cell_size_m))


func _has_edge_between(u_idx: int, v_idx: int) -> bool:
	for e_idx: int in _node_adj[u_idx]:
		var e := _edges[e_idx]
		if not bool(e["active"]):
			continue
		if (int(e["u_idx"]) == u_idx and int(e["v_idx"]) == v_idx) or (int(e["u_idx"]) == v_idx and int(e["v_idx"]) == u_idx):
			return true
	return false


func _check_incident_angles(node_idx: int, out_dir: Vector2) -> bool:
	var n_xz: Vector2 = _nodes[node_idx]["xz"]
	for e_idx: int in _node_adj[node_idx]:
		var e := _edges[e_idx]
		if not bool(e["active"]):
			continue
		var other_idx := int(e["v_idx"]) if int(e["u_idx"]) == node_idx else int(e["u_idx"])
		var other_dir := ((_nodes[other_idx]["xz"] as Vector2) - n_xz).normalized()
		if _angle_deg(out_dir, other_dir) < ANGLE_LIMIT_DEG:
			return false
	return true


func _graph_view() -> Dictionary:
	return {"nodes": _nodes, "edges": _edges}


func _export_graph() -> Dictionary:
	# Assign deterministic canonical IDs `n_0001..`, `e_0001..` in creation order
	var node_id_by_idx: Array[String] = []
	node_id_by_idx.resize(_nodes.size())
	var degree_by_idx: Array[int] = []
	degree_by_idx.resize(_nodes.size())
	degree_by_idx.fill(0)

	for e in _edges:
		if not bool(e["active"]):
			continue
		degree_by_idx[int(e["u_idx"])] += 1
		degree_by_idx[int(e["v_idx"])] += 1

	var out_nodes: Array[Dictionary] = []
	for i in range(_nodes.size()):
		var n := _nodes[i]
		var nid := "n_%04d" % (i + 1)
		node_id_by_idx[i] = nid
		out_nodes.append(Contract.make_node(
			nid,
			n["xz"],
			float(n["elevation_m"]),
			degree_by_idx[i],
			bool(n["is_backbone"]),
			str(n["attachment_id"]),
			str(n["district_id"]),
			n["needs_local_data"]
		))

	var out_edges: Array[Dictionary] = []
	var edge_num := 1
	var counts_by_class := {
		Contract.ROAD_CLASS_BACKBONE: 0,
		Contract.ROAD_CLASS_ARTERIAL: 0,
		Contract.ROAD_CLASS_COLLECTOR: 0,
		Contract.ROAD_CLASS_LOCAL: 0,
	}
	for e in _edges:
		if not bool(e["active"]):
			continue
		var eid := "e_%04d" % edge_num
		edge_num += 1
		var u_idx := int(e["u_idx"])
		var v_idx := int(e["v_idx"])
		var rc := str(e["road_class"])
		counts_by_class[rc] = int(counts_by_class.get(rc, 0)) + 1
		out_edges.append(Contract.make_edge(
			eid,
			node_id_by_idx[u_idx],
			node_id_by_idx[v_idx],
			rc,
			_nodes[u_idx]["xz"],
			_nodes[v_idx]["xz"],
			float(e["max_grade"]),
			float(e["min_elevation_m"]),
			bool(e["is_backbone"]),
			str(e["backbone_link_id"]),
			str(e["district_id"]),
			str(e["pattern"]),
			e["needs_local_data"]
		))

	var junction_count := 0
	for deg in degree_by_idx:
		if deg >= 3:
			junction_count += 1

	var graph := {
		"schema_version": Contract.SCHEMA_VERSION,
		"schema_id": Contract.SCHEMA_ID,
		"nodes": out_nodes,
		"edges": out_edges,
		"backbone_attachments": _expected_attachments.duplicate(true),
		"stats": {
			"node_count": out_nodes.size(),
			"junction_count": junction_count,
			"edge_count": out_edges.size(),
			"edges_by_class": counts_by_class,
			"rejected_counts": _rejected_counts.duplicate(true),
		},
	}
	graph["validation"] = validate_graph(graph, _expected_attachments)
	return graph


static func _angle_deg(a: Vector2, b: Vector2) -> float:
	return rad_to_deg(acos(clampf(a.dot(b), -1.0, 1.0)))


static func _segment_intersection(a1: Vector2, a2: Vector2, b1: Vector2, b2: Vector2) -> Dictionary:
	var r := a2 - a1
	var s := b2 - b1
	var denom := r.cross(s)
	if absf(denom) < 1e-8:
		return {"hit": false}
	var qp := b1 - a1
	var t := qp.cross(s) / denom
	var u := qp.cross(r) / denom
	if t >= -1e-5 and t <= 1.0 + 1e-5 and u >= -1e-5 and u <= 1.0 + 1e-5:
		return {"hit": true, "t1": clampf(t, 0.0, 1.0), "t2": clampf(u, 0.0, 1.0), "point": a1 + r * clampf(t, 0.0, 1.0)}
	return {"hit": false}


static func _segments_collinear_overlap(a1: Vector2, a2: Vector2, b1: Vector2, b2: Vector2, dist_eps: float = COLLINEAR_DIST_EPS_M) -> bool:
	var da := a2 - a1
	var db := b2 - b1
	var la := da.length()
	var lb := db.length()
	if la < 1e-5 or lb < 1e-5:
		return false
	var ua := da / la
	var ub := db / lb
	if absf(ua.cross(ub)) > COLLINEAR_CROSS_EPS:
		return false
	# Perpendicular distance from b1 and b2 to infinite line (a1, ua)
	if absf((b1 - a1).cross(ua)) > dist_eps or absf((b2 - a1).cross(ua)) > dist_eps:
		return false
	# 1D interval projection along ua
	var p1 := (b1 - a1).dot(ua)
	var p2 := (b2 - a1).dot(ua)
	var b_min := minf(p1, p2)
	var b_max := maxf(p1, p2)
	var overlap := minf(la, b_max) - maxf(0.0, b_min)
	return overlap > 0.5


static func _clip_ray_to_rect(a: Vector2, b: Vector2, rect: Rect2) -> float:
	if not rect.has_point(a):
		return -1.0
	if rect.has_point(b):
		return 1.0
	var d := b - a
	var t_max := 1.0
	if absf(d.x) > 1e-8:
		if d.x > 0.0:
			t_max = minf(t_max, (rect.position.x + rect.size.x - a.x) / d.x)
		else:
			t_max = minf(t_max, (rect.position.x - a.x) / d.x)
	if absf(d.y) > 1e-8:
		if d.y > 0.0:
			t_max = minf(t_max, (rect.position.y + rect.size.y - a.y) / d.y)
		else:
			t_max = minf(t_max, (rect.position.y - a.y) / d.y)
	return clampf(t_max, 0.0, 1.0)
