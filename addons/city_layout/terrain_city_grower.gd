extends RefCounted
## Reusable terrain-aware urban street network grower ported from `Terrain city grower.html`.
## Uses a 3-tier priority queue (arterial=0, collector=1, local=2), heading scoring
## (terrain slope, density, grid_bias, radial_bias, right_angle_junctions), bridge stepping,
## and spatial-hash planar edge splitting.

const Contract = preload("res://addons/city_layout/city_layout_contract.gd")

const DEFAULT_GRID_BIAS := 0.25
const DEFAULT_RIGHT_ANGLE_JUNCTIONS := 0.15
const DEFAULT_RADIAL_BIAS := 0.30
const DEFAULT_SLOPE_TOLERANCE := 0.08
const DEFAULT_STREET_BRANCHING := 0.58
const DEFAULT_MAX_BRIDGE_M := 240.0
const DEFAULT_BASE_LENGTHS_M := [240.0, 145.0, 88.0]
const DEFAULT_CAPS := [24, 9, 5]
const DEFAULT_THRESHOLDS := [0.0, 0.04, 0.08]

const MIN_SEGMENT_LEN_M := 14.0
const MIN_SPLIT_SUBSEGMENT_M := 12.0
const MIN_JUNCTION_ANGLE_DEG := 18.0
const COLLINEAR_CROSS_EPS := 0.0872 # ~sin(5 deg)
const COLLINEAR_DIST_EPS_M := 5.0


static func grow_settlement(config: Dictionary) -> Dictionary:
	return new()._run_settlement(config)


static func grow_district(config: Dictionary, constraint_query: Object = null) -> Dictionary:
	return new()._run_district(config, constraint_query)


var _rng := RandomNumberGenerator.new()
var _grid_bias := DEFAULT_GRID_BIAS
var _ortho := DEFAULT_RIGHT_ANGLE_JUNCTIONS
var _radial_bias := DEFAULT_RADIAL_BIAS
var _slope_tol := DEFAULT_SLOPE_TOLERANCE
var _branching := DEFAULT_STREET_BRANCHING
var _max_bridge_m := DEFAULT_MAX_BRIDGE_M
var _base_lengths: Array[float] = [240.0, 145.0, 88.0]
var _caps: Array[int] = [24, 9, 5]
var _cell_size := 120.0
var _grid_angle := 0.0

var _height_fn: Callable = Callable()
var _submerged_fn: Callable = Callable()
var _excluded_fn: Callable = Callable()
var _density_fn: Callable = Callable()
var _query: Object = null
var _max_grade_override := -1.0
var _bounds := Rect2()

var _nodes: Array[Dictionary] = [] # {xz: Vector2, elev: float, is_backbone: bool, attachment_id: String, district_id: String, needs_local_data: Array}
var _edges: Array[Dictionary] = [] # {u: int, v: int, cls: int, road_class: String, is_backbone: bool, is_bridge: bool, link_id: String, district_id: String, pattern: String, max_grade: float, min_elev: float, needs: Array, active: bool}
var _adj: Array[Array] = [] # node_idx -> Array[int] active edge indices
var _node_grid: Dictionary = {} # int cell -> Array[int]
var _edge_grid: Dictionary = {} # int cell -> Array[int]
var _node_stamp: Array[int] = []
var _edge_stamp: Array[int] = []
var _stamp := 0
var _active_edges := 0
var _centres: Array[Vector2] = []
var _expected_attachments: Array[Dictionary] = []
var _attachment_node_by_id: Dictionary = {}
var _rejected_counts: Dictionary = {}


func _run_settlement(config: Dictionary) -> Dictionary:
	var seed_val := int(config.get("seed", 1))
	var center := Contract.to_vec2(config.get("center_xz", Vector2.ZERO))
	var radius_m := maxf(250.0, float(config.get("radius_m", 1200.0)))
	var max_segments := maxi(12, int(config.get("max_segments", 140)))
	_init_common(seed_val, config)
	_bounds = Rect2(center - Vector2(radius_m, radius_m), Vector2(radius_m * 2.0, radius_m * 2.0))
	_centres = [center]

	_height_fn = config.get("height_at", Callable())
	_submerged_fn = config.get("is_submerged", Callable())
	_excluded_fn = config.get("is_excluded", Callable())
	_density_fn = config.get("density_at", Callable())
	if not _density_fn.is_valid():
		_density_fn = func(xz: Vector2) -> float:
			var dist := xz.distance_to(center)
			return clampf(exp(-(dist * dist) / maxf(1.0, 2.0 * (radius_m * 0.45) * (radius_m * 0.45))), 0.05, 1.0)

	var root_idx := _add_node(center, _sample_height(center), false, "", "", [])
	var queue: Array[Array] = [[], [], []]
	var seeded_dirs: Array[float] = []
	var entry_dirs: Variant = config.get("entry_dirs", [])
	if entry_dirs is Array:
		for ed in entry_dirs:
			var ang := 0.0
			if ed is Vector2:
				if (ed as Vector2).length_squared() > 1e-4:
					ang = (ed as Vector2).angle()
					seeded_dirs.append(ang)
			elif ed is float or ed is int:
				seeded_dirs.append(float(ed))

	if seeded_dirs.is_empty():
		for k in range(4):
			seeded_dirs.append(_grid_angle + float(k) * PI * 0.5 + _rng.randf_range(-0.1, 0.1) + (1.0 - _ortho) * _rng.randf_range(-0.6, 0.6))
	else:
		# Ensure cross-streets also radiate out from the settlement hub alongside incoming highways
		var base_ang := seeded_dirs[0]
		for k in range(4):
			var cand_ang := base_ang + float(k) * PI * 0.5 + (1.0 - _ortho) * _rng.randf_range(-0.35, 0.35)
			var too_close := false
			for existing in seeded_dirs:
				if absf(wrapf(cand_ang - existing, -PI, PI)) < 0.45:
					too_close = true
					break
			if not too_close:
				seeded_dirs.append(cand_ang)

	for dir_ang in seeded_dirs:
		queue[0].append({"n": root_idx, "dir": dir_ang, "cls": 0, "steps": 0, "tries": 0})

	var max_nodes := maxi(16, int(config.get("max_nodes", max_segments * 2)))
	_grow_loop(queue, max_segments, max_nodes, center, radius_m, false)

	var out := _build_settlement_output(center)
	return out


func _run_district(config: Dictionary, constraint_query: Object) -> Dictionary:
	_query = constraint_query
	var cm: Dictionary = config.get("control_map", config)
	var seed_val := int(config.get("seed", cm.get("seed", 88807732)))
	_init_common(seed_val, config)
	_max_bridge_m = 0.0 # District layout strictly avoids water/exclusions per CityLayout verification
	_max_grade_override = float(config.get("max_grade_override", cm.get("max_grade_override", -1.0)))
	_bounds = Contract.to_rect2(cm.get("district_bounds_xz_m", config.get("district_bounds_xz_m", Rect2())))

	var density_scale := clampf(float(config.get("density_scale", cm.get("density_scale", 1.0))), 0.25, 2.5)
	var pattern_override := str(config.get("pattern_override", cm.get("pattern_override", "")))
	if pattern_override == "grid":
		_grid_bias = 1.65
		_ortho = 0.95
		_radial_bias = 0.05
	elif pattern_override == "coastal_grid":
		_grid_bias = 1.25
		_ortho = 0.78
		_radial_bias = 0.12
	elif pattern_override == "organic":
		_grid_bias = 0.10
		_ortho = 0.10
		_radial_bias = 0.25

	if not config.has("caps"):
		_caps = [19, 6, 5]
	var max_segments := int(config.get("max_edges", roundi(2400.0 * clampf(0.6 + 0.4 * density_scale, 0.5, 1.5))))
	var max_nodes := int(config.get("max_nodes", roundi(1750.0 * clampf(0.6 + 0.4 * density_scale, 0.5, 1.5))))
	_branching = clampf(DEFAULT_STREET_BRANCHING * clampf(0.65 + 0.35 * density_scale, 0.4, 1.35), 0.20, 0.92)

	if _query != null:
		if _query.has_method("height_at"):
			_height_fn = Callable(_query, "height_at")
		if _query.has_method("is_submerged"):
			_submerged_fn = Callable(_query, "is_submerged")

	var backbone_segments: Array = config.get("backbone_segments", cm.get("backbone_segments", []))
	var backbone_attachments: Array = config.get("backbone_attachments", cm.get("backbone_attachments", []))
	_insert_backbone(backbone_segments, backbone_attachments)

	_centres.clear()
	var queue: Array[Array] = [[], [], []]
	for att in _expected_attachments:
		var att_id := str(att["id"])
		if not _attachment_node_by_id.has(att_id):
			continue
		var n_idx := int(_attachment_node_by_id[att_id])
		var pos: Vector2 = _nodes[n_idx]["xz"]
		_centres.append(pos)
		for k in range(4):
			var ang := float(k) * PI * 0.5 + (1.0 - _ortho) * _rng.randf_range(-0.18, 0.18)
			queue[0].append({"n": n_idx, "dir": ang, "cls": 0, "steps": 0, "tries": 0})

	if _centres.is_empty() and _bounds.has_area():
		_centres.append(_bounds.get_center())

	_density_fn = func(xz: Vector2) -> float:
		var best_d := 0.25
		for c in _centres:
			var dist := xz.distance_to(c)
			best_d = maxf(best_d, exp(-(dist * dist) / (2.0 * 3400.0 * 3400.0)))
		if _query != null and _query.has_method("district_at"):
			var d_info: Variant = _query.call("district_at", xz)
			if d_info is Dictionary and not (d_info as Dictionary).is_empty():
				var eff := float((d_info as Dictionary).get("effective_density", (d_info as Dictionary).get("density", 1.0)))
				best_d = clampf(best_d * 0.5 + eff * 0.5 * density_scale, 0.15, 1.35)
		return clampf(best_d * density_scale, 0.12, 1.35)

	_grow_loop(queue, max_segments, max_nodes, _bounds.get_center(), maxf(_bounds.size.x, _bounds.size.y), true)
	return _export_district_graph()


func _init_common(seed_val: int, config: Dictionary) -> void:
	_rng.seed = seed_val * 7 + 13
	_grid_bias = float(config.get("grid_bias", DEFAULT_GRID_BIAS))
	_ortho = float(config.get("ortho", config.get("right_angle_junctions", DEFAULT_RIGHT_ANGLE_JUNCTIONS)))
	_radial_bias = float(config.get("radial_bias", DEFAULT_RADIAL_BIAS))
	_slope_tol = maxf(0.02, float(config.get("slope_tolerance", DEFAULT_SLOPE_TOLERANCE)))
	_branching = clampf(float(config.get("street_branching", DEFAULT_STREET_BRANCHING)), 0.05, 0.95)
	_max_bridge_m = float(config.get("max_bridge_m", DEFAULT_MAX_BRIDGE_M))

	_base_lengths = [DEFAULT_BASE_LENGTHS_M[0], DEFAULT_BASE_LENGTHS_M[1], DEFAULT_BASE_LENGTHS_M[2]]
	var custom_lens: Variant = config.get("base_lengths_m", null)
	if custom_lens is Array and (custom_lens as Array).size() >= 3:
		_base_lengths = [float(custom_lens[0]), float(custom_lens[1]), float(custom_lens[2])]

	_caps = [DEFAULT_CAPS[0], DEFAULT_CAPS[1], DEFAULT_CAPS[2]]
	var custom_caps: Variant = config.get("caps", null)
	if custom_caps is Array and (custom_caps as Array).size() >= 3:
		_caps = [int(custom_caps[0]), int(custom_caps[1]), int(custom_caps[2])]

	_cell_size = maxf(64.0, _base_lengths[0] * 0.75)
	_grid_angle = float(config.get("grid_angle", _hash01(seed_val, 9, 9) * PI * 0.5))

	_nodes.clear()
	_edges.clear()
	_adj.clear()
	_node_grid.clear()
	_edge_grid.clear()
	_node_stamp.clear()
	_edge_stamp.clear()
	_stamp = 0
	_active_edges = 0
	_centres.clear()
	_expected_attachments.clear()
	_attachment_node_by_id.clear()
	_rejected_counts.clear()


func _grow_loop(queue: Array[Array], max_segments: int, max_nodes: int, center: Vector2, radius_m: float, use_query_screen: bool) -> void:
	var guard := 0
	var max_guard := maxi(8000, max_segments * 18)
	var r_limit_sq := (radius_m * 1.05) * (radius_m * 1.05)

	while _active_edges < max_segments and _nodes.size() < max_nodes and guard < max_guard:
		guard += 1
		var tier := 0 if not queue[0].is_empty() else (1 if not queue[1].is_empty() else (2 if not queue[2].is_empty() else -1))
		if tier < 0:
			break
		var it: Dictionary = queue[tier].pop_front()
		var n_idx := int(it["n"])
		var cls := int(it["cls"])
		var steps := int(it["steps"])
		var dir_ang := float(it["dir"])
		var tries := int(it.get("tries", 0))

		var A: Vector2 = _nodes[n_idx]["xz"]
		var hA := float(_nodes[n_idx]["elev"])
		var d0 := float(_nodes[n_idx]["d0"])
		var sl_a := float(_nodes[n_idx]["sl"]) / _slope_tol
		var L := _base_lengths[cls] * clampf(1.25 - 0.55 * clampf(d0, 0.0, 1.2), 0.72, 1.25) * (0.82 if sl_a > 0.5 else 1.0)
		L = maxf(MIN_SEGMENT_LEN_M + 8.0, L)
		var span := (1 if cls == 0 else 2) + (1 if sl_a > 0.45 else 0)
		var stp := (0.14 if cls == 0 else 0.22) * (1.0 + minf(sl_a, 1.5) * 0.8)
		var flat := clampf(1.0 - sl_a * 1.3, 0.0, 1.0)
		var cc := _nearest_centre(A)
		var road_class := _class_name(cls)

		var best: Dictionary = {}
		var best_score := -1e9
		for k in range(-span, span + 1):
			var a := dir_ang + float(k) * stp + _rng.randf_range(-0.025, 0.025)
			var px := A.x + cos(a) * L
			var py := A.y + sin(a) * L
			var P := Vector2(px, py)
			if not _in_bounds(P, center, r_limit_sq, use_query_screen):
				continue

			var sc := 0.0
			var is_bridge := false
			var wet_flag := _is_wet_or_excluded(P) or _is_wet_or_excluded((A + P) * 0.5)
			if wet_flag:
				if use_query_screen or cls > 1 or _max_bridge_m <= L:
					continue
				var landed := false
				var t_step := L + 20.0
				while t_step <= _max_bridge_m:
					var Q := A + Vector2(cos(a), sin(a)) * t_step
					if not _in_bounds(Q, center, r_limit_sq, false):
						break
					if not _is_wet_or_excluded(Q):
						P = Q
						landed = true
						break
					t_step += 20.0
				if not landed:
					continue
				var hP_br := _sample_height(P)
				if _sample_slope_fast(P, hP_br) / _slope_tol > 1.25:
					continue
				is_bridge = true
				sc -= 1.8
			else:
				var hP := _sample_height(P)
				var ps := absf(hP - hA) / (L * _slope_tol)
				if ps > 1.2:
					continue
				var s2 := _sample_slope_fast(P, hP) / _slope_tol
				if s2 > 1.2:
					continue
				sc -= 1.8 * absf(ps - minf(0.45, sl_a * 0.6)) + 1.2 * s2

			sc += 1.3 * _sample_density(P)
			sc += _grid_bias * flat * cos(4.0 * (a - _grid_angle)) * (0.6 if cls == 0 else 1.0)
			if _radial_bias > 0.0:
				var rel := a - atan2(cc.y - A.y, cc.x - A.x)
				sc += _radial_bias * (absf(cos(rel)) if cls == 0 else absf(sin(rel)))
			sc += _rng.randf() * 0.25

			if sc > best_score:
				best_score = sc
				best = {"a": a, "P": P, "br": is_bridge}

		if best.is_empty():
			if tries < 3 and cls < 2:
				var retry_dir := dir_ang + (-1.1 if tries % 2 == 1 else 1.1)
				queue[cls].append({"n": n_idx, "dir": retry_dir, "cls": cls, "steps": steps, "tries": tries + 1})
			continue

		var cand_P: Vector2 = best["P"]
		var cand_a := float(best["a"])
		var cand_br := bool(best["br"])

		# Preliminary district screen (may clip along segment)
		var scr_info: Dictionary = {}
		if use_query_screen:
			scr_info = _screen_district_segment(A, cand_P, road_class)
			if not bool(scr_info.get("ok", false)):
				var reason := str(scr_info.get("reason", "screen_rejected"))
				_rejected_counts[reason] = int(_rejected_counts.get(reason, 0)) + 1
				continue
			cand_P = scr_info["end_xz"]

		# Planar intersection, node snap, T-junction snap & edge splitting
		var commit := _resolve_planar_constraints(n_idx, A, cand_P, cls, cand_br, road_class, use_query_screen)
		if not bool(commit.get("accepted", false)):
			var rej := str(commit.get("reason", "rejected"))
			_rejected_counts[rej] = int(_rejected_counts.get(rej, 0)) + 1
			continue

		var end_idx := int(commit["end_idx"])
		var hit := bool(commit["hit"])
		if hit or cand_br:
			continue

		var end_P: Vector2 = _nodes[end_idx]["xz"]
		var dp := float(_nodes[end_idx]["d0"])
		if steps < _caps[cls] and (cls == 0 or dp > DEFAULT_THRESHOLDS[cls]):
			queue[cls].append({"n": end_idx, "dir": cand_a, "cls": cls, "steps": steps + 1, "tries": 0})

		if cls == 0:
			if _rng.randf() < (0.52 if use_query_screen else 0.26):
				queue[1].append({"n": end_idx, "dir": cand_a + _rand_side() * _branch_angle(), "cls": 1, "steps": 0, "tries": 0})
			if use_query_screen and _rng.randf() < 0.16:
				queue[0].append({"n": end_idx, "dir": cand_a + _rand_side() * _branch_angle(), "cls": 0, "steps": steps + 2, "tries": 0})
		elif cls == 1:
			if _rng.randf() < 0.55:
				queue[2].append({"n": end_idx, "dir": cand_a + _rand_side() * _branch_angle(), "cls": 2, "steps": 0, "tries": 0})
			if _rng.randf() < 0.10:
				queue[1].append({"n": end_idx, "dir": cand_a + _rand_side() * _branch_angle(), "cls": 1, "steps": steps + 1, "tries": 0})
		elif cls == 2 and dp > DEFAULT_THRESHOLDS[2]:
			for sg: float in [1.0, -1.0]:
				if _rng.randf() < _branching * dp * 0.9:
					queue[2].append({"n": end_idx, "dir": cand_a + sg * _branch_angle(), "cls": 2, "steps": steps + 3, "tries": 0})


func _resolve_planar_constraints(
		start_idx: int,
		A: Vector2,
		B: Vector2,
		cls: int,
		is_bridge: bool,
		road_class: String,
		use_query_screen: bool
) -> Dictionary:
	var L := A.distance_to(B)
	if L < MIN_SEGMENT_LEN_M:
		return {"accepted": false, "reason": "too_short"}

	var snap_r := maxf(14.0, (24.0 if cls == 0 else L * 0.42))
	var nearby_edges := _query_edges(A, B, snap_r + 6.0)

	var end_idx := -1
	var split_edge_idx := -1
	var split_pt := Vector2.ZERO
	var hit := false
	var final_B := B

	# (a) Closest intersection against existing edges
	var best_t := INF
	var best_hit_edge := -1
	var best_hit_pt := Vector2.ZERO
	for e_idx in nearby_edges:
		var edge := _edges[e_idx]
		if not bool(edge["active"]):
			continue
		var eu := int(edge["u"])
		var ev := int(edge["v"])
		if eu == start_idx or ev == start_idx:
			continue
		var hit_res := _segment_intersection(A, final_B, _nodes[eu]["xz"], _nodes[ev]["xz"])
		if bool(hit_res["hit"]):
			var t1 := float(hit_res["t1"])
			if t1 > 1e-4 and t1 < best_t:
				best_t = t1
				best_hit_edge = e_idx
				best_hit_pt = hit_res["point"]

	if best_hit_edge >= 0:
		hit = true
		var he := _edges[best_hit_edge]
		var hu := int(he["u"])
		var hv := int(he["v"])
		var hu_xz: Vector2 = _nodes[hu]["xz"]
		var hv_xz: Vector2 = _nodes[hv]["xz"]
		var du := best_hit_pt.distance_to(hu_xz)
		var dv := best_hit_pt.distance_to(hv_xz)
		if du <= maxf(snap_r * 0.55, MIN_SPLIT_SUBSEGMENT_M) and du <= dv and hu != start_idx:
			end_idx = hu
			final_B = hu_xz
		elif dv <= maxf(snap_r * 0.55, MIN_SPLIT_SUBSEGMENT_M) and hv != start_idx:
			end_idx = hv
			final_B = hv_xz
		else:
			split_edge_idx = best_hit_edge
			split_pt = best_hit_pt
			final_B = best_hit_pt
	else:
		# (b) Node snapping / loop closure
		var nearby_nodes := _query_nodes(final_B, snap_r)
		var best_nd := snap_r
		var best_n := -1
		for n_idx in nearby_nodes:
			if n_idx == start_idx:
				continue
			var d := final_B.distance_to(_nodes[n_idx]["xz"])
			if d <= best_nd:
				best_nd = d
				best_n = n_idx
		if best_n >= 0:
			hit = true
			end_idx = best_n
			final_B = _nodes[best_n]["xz"]
		else:
			# (c) Edge interior proximity / T-junction snap
			var end_edges := _query_edges(final_B, final_B, snap_r)
			var best_ed := snap_r
			var best_pe := -1
			var best_pp := Vector2.ZERO
			for e_idx in end_edges:
				var edge := _edges[e_idx]
				if not bool(edge["active"]):
					continue
				var eu := int(edge["u"])
				var ev := int(edge["v"])
				if eu == start_idx or ev == start_idx:
					continue
				var closest := Geometry2D.get_closest_point_to_segment(final_B, _nodes[eu]["xz"], _nodes[ev]["xz"])
				var d := final_B.distance_to(closest)
				if d <= best_ed:
					best_ed = d
					best_pe = e_idx
					best_pp = closest
			if best_pe >= 0:
				hit = true
				var pe := _edges[best_pe]
				var pu := int(pe["u"])
				var pv := int(pe["v"])
				var pu_xz: Vector2 = _nodes[pu]["xz"]
				var pv_xz: Vector2 = _nodes[pv]["xz"]
				var du := best_pp.distance_to(pu_xz)
				var dv := best_pp.distance_to(pv_xz)
				if du <= maxf(snap_r * 0.55, MIN_SPLIT_SUBSEGMENT_M) and du <= dv and pu != start_idx:
					end_idx = pu
					final_B = pu_xz
				elif dv <= maxf(snap_r * 0.55, MIN_SPLIT_SUBSEGMENT_M) and pv != start_idx:
					end_idx = pv
					final_B = pv_xz
				else:
					split_edge_idx = best_pe
					split_pt = best_pp
					final_B = best_pp

	# (d) Validity guards BEFORE graph mutation
	if A.distance_to(final_B) < MIN_SEGMENT_LEN_M:
		return {"accepted": false, "reason": "post_snap_too_short"}
	if end_idx == start_idx:
		return {"accepted": false, "reason": "self_loop"}
	if end_idx >= 0 and _has_edge_between(start_idx, end_idx):
		return {"accepted": false, "reason": "duplicate_edge"}

	if split_edge_idx >= 0:
		var se := _edges[split_edge_idx]
		var su_xz: Vector2 = _nodes[int(se["u"])]["xz"]
		var sv_xz: Vector2 = _nodes[int(se["v"])]["xz"]
		if split_pt.distance_to(su_xz) < MIN_SPLIT_SUBSEGMENT_M or split_pt.distance_to(sv_xz) < MIN_SPLIT_SUBSEGMENT_M:
			return {"accepted": false, "reason": "split_subsegment_too_short"}

	# Post-snap residual crossing & T-touch & collinearity checks
	var post_edges := _query_edges(A, final_B, 2.0)
	for e_idx in post_edges:
		if e_idx == split_edge_idx:
			continue
		var edge := _edges[e_idx]
		if not bool(edge["active"]):
			continue
		var eu := int(edge["u"])
		var ev := int(edge["v"])
		var eu_xz: Vector2 = _nodes[eu]["xz"]
		var ev_xz: Vector2 = _nodes[ev]["xz"]
		if _segments_collinear_overlap(A, final_B, eu_xz, ev_xz):
			return {"accepted": false, "reason": "collinear_overlap"}
		if eu == start_idx or ev == start_idx or (end_idx >= 0 and (eu == end_idx or ev == end_idx)):
			continue
		var rhit := _segment_intersection(A, final_B, eu_xz, ev_xz)
		if bool(rhit["hit"]):
			return {"accepted": false, "reason": "post_snap_crossing"}
		# Prevent un-split T-touch within 0.05 m of another edge
		if _pt_seg_dist(final_B, eu_xz, ev_xz) < 0.05:
			return {"accepted": false, "reason": "post_snap_t_touch"}

	# Prevent passing within 0.05 m of any unrelated existing node (would look like un-split T-touch)
	var touch_nodes := _query_nodes(final_B, 0.5)
	for tn in _query_nodes((A + final_B) * 0.5, A.distance_to(final_B) * 0.5 + 0.5):
		if tn == start_idx or tn == end_idx:
			continue
		if _pt_seg_dist(_nodes[tn]["xz"], A, final_B) < 0.05:
			return {"accepted": false, "reason": "node_interior_touch"}
	for tn in touch_nodes:
		if tn != start_idx and tn != end_idx and (_nodes[tn]["xz"] as Vector2).distance_to(final_B) < 0.05:
			return {"accepted": false, "reason": "node_collision"}

	# Acute angle guard at start, end, or split point
	var out_dir := (final_B - A).normalized()
	if not _check_incident_angles(start_idx, out_dir):
		return {"accepted": false, "reason": "acute_angle_start"}
	if end_idx >= 0:
		if not _check_incident_angles(end_idx, -out_dir):
			return {"accepted": false, "reason": "acute_angle_end"}
	elif split_edge_idx >= 0:
		var se := _edges[split_edge_idx]
		var su_xz: Vector2 = _nodes[int(se["u"])]["xz"]
		var sv_xz: Vector2 = _nodes[int(se["v"])]["xz"]
		if _angle_deg(-out_dir, (su_xz - split_pt).normalized()) < MIN_JUNCTION_ANGLE_DEG:
			return {"accepted": false, "reason": "acute_angle_split"}
		if _angle_deg(-out_dir, (sv_xz - split_pt).normalized()) < MIN_JUNCTION_ANGLE_DEG:
			return {"accepted": false, "reason": "acute_angle_split"}

	var final_scr := {}
	if use_query_screen:
		final_scr = _call_screen_segment(A, final_B, road_class)
		if not bool(final_scr.get("ok", false)):
			return {"accepted": false, "reason": str(final_scr.get("reason", "post_snap_screen_rejected"))}

	# Commit mutations atomically
	var district_id := ""
	var needs: Array = final_scr.get("needs_local_data", [])
	if _query != null and _query.has_method("district_at"):
		var d_info: Variant = _query.call("district_at", final_B)
		if d_info is Dictionary:
			district_id = str((d_info as Dictionary).get("id", ""))

	if split_edge_idx >= 0:
		var elev_mid := _sample_height(split_pt)
		end_idx = _add_node(split_pt, elev_mid, false, "", district_id, needs)
		_split_edge(split_edge_idx, end_idx, use_query_screen)
	elif end_idx < 0:
		var elev_end := _sample_height(final_B)
		end_idx = _add_node(final_B, elev_end, false, "", district_id, needs)

	_add_edge(start_idx, end_idx, cls, road_class, false, is_bridge, "", district_id, "terrain_grower", final_scr)
	return {"accepted": true, "end_idx": end_idx, "hit": hit}


func _insert_backbone(backbone_segments: Array, backbone_attachments: Array) -> void:
	var attachments: Array[Dictionary] = []
	for att_var in backbone_attachments:
		if not (att_var is Dictionary):
			continue
		var att: Dictionary = att_var
		var att_id := str(att.get("id", att.get("attachment_id", "")))
		var xz := Contract.to_vec2(att)
		attachments.append({"id": att_id, "xz": xz})
		_expected_attachments.append({"id": att_id, "xz_m": [xz.x, xz.y]})

	for seg_var in backbone_segments:
		if not (seg_var is Dictionary):
			continue
		var seg: Dictionary = seg_var
		var link_id := str(seg.get("id", seg.get("backbone_link_id", seg.get("link_id", "backbone"))))
		var road_class := str(seg.get("road_class", Contract.ROAD_CLASS_BACKBONE))
		var pts_raw: Variant = seg.get("points_xz_m", seg.get("path_xz_m", null))
		var pts: Array[Vector2] = []
		if pts_raw is Array and (pts_raw as Array).size() >= 2:
			for p in pts_raw:
				pts.append(Contract.to_vec2(p))
		elif seg.has("from_xz_m") and seg.has("to_xz_m"):
			pts.append(Contract.to_vec2(seg["from_xz_m"]))
			pts.append(Contract.to_vec2(seg["to_xz_m"]))
		if pts.size() < 2:
			continue

		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			if p0.distance_to(p1) <= Contract.COORD_EPSILON_M:
				continue
			var chain: Array[Dictionary] = [{"t": 0.0, "xz": p0, "att": {}}, {"t": 1.0, "xz": p1, "att": {}}]
			var seg_vec := p1 - p0
			var seg_len_sq := seg_vec.length_squared()
			for att in attachments:
				var axz: Vector2 = att["xz"]
				var t := clampf((axz - p0).dot(seg_vec) / seg_len_sq, 0.0, 1.0)
				if (p0 + seg_vec * t).distance_to(axz) <= 1.0:
					if t <= 1e-4:
						chain[0] = {"t": 0.0, "xz": axz, "att": att}
					elif t >= 1.0 - 1e-4:
						chain[-1] = {"t": 1.0, "xz": axz, "att": att}
					else:
						chain.append({"t": t, "xz": axz, "att": att})

			chain.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["t"]) < float(b["t"]))
			for k in range(chain.size() - 1):
				var axz: Vector2 = chain[k]["xz"]
				var bxz: Vector2 = chain[k + 1]["xz"]
				if axz.distance_to(bxz) <= Contract.COORD_EPSILON_M:
					continue
				var u_idx := _find_or_add_backbone_node(axz, chain[k]["att"])
				var v_idx := _find_or_add_backbone_node(bxz, chain[k + 1]["att"])
				if u_idx != v_idx and not _has_edge_between(u_idx, v_idx):
					var scr := _call_screen_segment(axz, bxz, road_class)
					_add_edge(u_idx, v_idx, 0, road_class, true, false, link_id, "", Contract.PATTERN_GRID, scr)

	for att in attachments:
		var att_id := str(att["id"])
		if not _attachment_node_by_id.has(att_id):
			_find_or_add_backbone_node(att["xz"], att)


func _find_or_add_backbone_node(xz: Vector2, att: Dictionary) -> int:
	var att_id := str(att.get("id", ""))
	if not att_id.is_empty() and _attachment_node_by_id.has(att_id):
		return int(_attachment_node_by_id[att_id])
	for n_idx in _query_nodes(xz, 0.5):
		var n := _nodes[n_idx]
		if bool(n["is_backbone"]) and (n["xz"] as Vector2).distance_to(xz) <= 0.5:
			if not att_id.is_empty() and str(n["attachment_id"]).is_empty():
				n["attachment_id"] = att_id
				n["xz"] = xz
				_attachment_node_by_id[att_id] = n_idx
			return n_idx
	var idx := _add_node(xz, _sample_height(xz), true, att_id, "", [])
	if not att_id.is_empty():
		_attachment_node_by_id[att_id] = idx
	return idx


func _split_edge(edge_idx: int, mid_node_idx: int, use_query_screen: bool) -> void:
	var old_edge := _edges[edge_idx]
	old_edge["active"] = false
	_active_edges -= 1

	var u_idx := int(old_edge["u"])
	var v_idx := int(old_edge["v"])
	_adj[u_idx].erase(edge_idx)
	_adj[v_idx].erase(edge_idx)

	var u_xz: Vector2 = _nodes[u_idx]["xz"]
	var m_xz: Vector2 = _nodes[mid_node_idx]["xz"]
	var v_xz: Vector2 = _nodes[v_idx]["xz"]
	var rc := str(old_edge["road_class"])
	var cls := int(old_edge["cls"])
	var is_bb := bool(old_edge["is_backbone"])
	var is_br := bool(old_edge["is_bridge"])
	var link_id := str(old_edge["link_id"])
	var dist_id := str(old_edge["district_id"])
	var pat := str(old_edge["pattern"])

	var scr_a := _call_screen_segment(u_xz, m_xz, rc) if use_query_screen else {}
	var scr_b := _call_screen_segment(m_xz, v_xz, rc) if use_query_screen else {}
	if scr_a.get("needs_local_data", []).is_empty():
		scr_a["needs_local_data"] = old_edge["needs"]
	if scr_b.get("needs_local_data", []).is_empty():
		scr_b["needs_local_data"] = old_edge["needs"]

	_add_edge(u_idx, mid_node_idx, cls, rc, is_bb, is_br, link_id, dist_id, pat, scr_a)
	_add_edge(mid_node_idx, v_idx, cls, rc, is_bb, is_br, link_id, dist_id, pat, scr_b)


func _add_node(xz: Vector2, elev: float, is_bb: bool, att_id: String, dist_id: String, needs: Array) -> int:
	var idx := _nodes.size()
	_nodes.append({
		"xz": xz,
		"elev": elev,
		"d0": _sample_density(xz),
		"sl": _sample_slope_fast(xz, elev),
		"is_backbone": is_bb,
		"attachment_id": att_id,
		"district_id": dist_id,
		"needs_local_data": needs.duplicate(),
	})
	_adj.append([])
	_node_stamp.append(0)
	var c := _cell_key(floori(xz.x / _cell_size), floori(xz.y / _cell_size))
	if not _node_grid.has(c):
		_node_grid[c] = []
	_node_grid[c].append(idx)
	return idx


func _add_edge(
		u_idx: int,
		v_idx: int,
		cls: int,
		road_class: String,
		is_bb: bool,
		is_br: bool,
		link_id: String,
		dist_id: String,
		pattern: String,
		scr: Dictionary
) -> int:
	var idx := _edges.size()
	var u_xz: Vector2 = _nodes[u_idx]["xz"]
	var v_xz: Vector2 = _nodes[v_idx]["xz"]
	_edges.append({
		"u": u_idx,
		"v": v_idx,
		"cls": cls,
		"road_class": road_class,
		"is_backbone": is_bb,
		"is_bridge": is_br,
		"link_id": link_id,
		"district_id": dist_id,
		"pattern": pattern,
		"max_grade": float(scr.get("max_grade", 0.0)),
		"min_elev": float(scr.get("min_elevation_m", minf(float(_nodes[u_idx]["elev"]), float(_nodes[v_idx]["elev"])))),
		"needs": scr.get("needs_local_data", []).duplicate(),
		"active": true,
	})
	_edge_stamp.append(0)
	_adj[u_idx].append(idx)
	_adj[v_idx].append(idx)
	_active_edges += 1

	var min_cx := floori(minf(u_xz.x, v_xz.x) / _cell_size)
	var max_cx := floori(maxf(u_xz.x, v_xz.x) / _cell_size)
	var min_cy := floori(minf(u_xz.y, v_xz.y) / _cell_size)
	var max_cy := floori(maxf(u_xz.y, v_xz.y) / _cell_size)
	for cx in range(min_cx, max_cx + 1):
		for cy in range(min_cy, max_cy + 1):
			var c := _cell_key(cx, cy)
			if not _edge_grid.has(c):
				_edge_grid[c] = []
			_edge_grid[c].append(idx)
	return idx


func _query_nodes(center: Vector2, pad: float) -> Array[int]:
	_stamp += 1
	var out: Array[int] = []
	var min_cx := floori((center.x - pad) / _cell_size)
	var max_cx := floori((center.x + pad) / _cell_size)
	var min_cy := floori((center.y - pad) / _cell_size)
	var max_cy := floori((center.y + pad) / _cell_size)
	for cx in range(min_cx, max_cx + 1):
		for cy in range(min_cy, max_cy + 1):
			var c := _cell_key(cx, cy)
			if not _node_grid.has(c):
				continue
			for n_idx: int in _node_grid[c]:
				if _node_stamp[n_idx] != _stamp:
					_node_stamp[n_idx] = _stamp
					out.append(n_idx)
	return out


func _query_edges(a: Vector2, b: Vector2, pad: float) -> Array[int]:
	_stamp += 1
	var out: Array[int] = []
	var min_cx := floori((minf(a.x, b.x) - pad) / _cell_size)
	var max_cx := floori((maxf(a.x, b.x) + pad) / _cell_size)
	var min_cy := floori((minf(a.y, b.y) - pad) / _cell_size)
	var max_cy := floori((maxf(a.y, b.y) + pad) / _cell_size)
	for cx in range(min_cx, max_cx + 1):
		for cy in range(min_cy, max_cy + 1):
			var c := _cell_key(cx, cy)
			if not _edge_grid.has(c):
				continue
			for e_idx: int in _edge_grid[c]:
				if _edge_stamp[e_idx] != _stamp:
					_edge_stamp[e_idx] = _stamp
					out.append(e_idx)
	return out


func _build_settlement_output(center: Vector2) -> Dictionary:
	var degrees: Array[int] = []
	degrees.resize(_nodes.size())
	degrees.fill(0)
	for e in _edges:
		if bool(e["active"]):
			degrees[int(e["u"])] += 1
			degrees[int(e["v"])] += 1

	var out_nodes: Array[Dictionary] = []
	var node_ids: Array[String] = []
	node_ids.resize(_nodes.size())
	var bounds := Rect2(center, Vector2.ZERO)
	for i in range(_nodes.size()):
		var n := _nodes[i]
		var xz: Vector2 = n["xz"]
		bounds = bounds.expand(xz)
		var nid := "n_%04d" % (i + 1)
		node_ids[i] = nid
		out_nodes.append(Contract.make_node(nid, xz, float(n["elev"]), degrees[i]))

	var out_edges: Array[Dictionary] = []
	var polylines: Array[Dictionary] = []
	var enum_id := 1
	for e in _edges:
		if not bool(e["active"]):
			continue
		var u := int(e["u"])
		var v := int(e["v"])
		var u_xz: Vector2 = _nodes[u]["xz"]
		var v_xz: Vector2 = _nodes[v]["xz"]
		var rc := str(e["road_class"])
		var eid := "e_%04d" % enum_id
		enum_id += 1
		var edge_dict := Contract.make_edge(eid, node_ids[u], node_ids[v], rc, u_xz, v_xz)
		out_edges.append(edge_dict)
		polylines.append({
			"points": PackedVector2Array([u_xz, v_xz]),
			"road_class": rc,
			"speed_mps": float(edge_dict["speed_mps"]),
		})

	return {
		"nodes": out_nodes,
		"edges": out_edges,
		"polylines_world": polylines,
		"bounds": bounds,
	}


func _export_district_graph() -> Dictionary:
	var degrees: Array[int] = []
	degrees.resize(_nodes.size())
	degrees.fill(0)
	for e in _edges:
		if bool(e["active"]):
			degrees[int(e["u"])] += 1
			degrees[int(e["v"])] += 1

	var node_ids: Array[String] = []
	node_ids.resize(_nodes.size())
	var out_nodes: Array[Dictionary] = []
	var junction_count := 0
	for i in range(_nodes.size()):
		var n := _nodes[i]
		var nid := "n_%04d" % (i + 1)
		node_ids[i] = nid
		var deg := degrees[i]
		if deg >= 3:
			junction_count += 1
		out_nodes.append(Contract.make_node(
			nid,
			n["xz"],
			float(n["elev"]),
			deg,
			bool(n["is_backbone"]),
			str(n["attachment_id"]),
			str(n["district_id"]),
			n["needs_local_data"]
		))

	var out_edges: Array[Dictionary] = []
	var enum_id := 1
	var counts_by_class := {
		Contract.ROAD_CLASS_BACKBONE: 0,
		Contract.ROAD_CLASS_ARTERIAL: 0,
		Contract.ROAD_CLASS_COLLECTOR: 0,
		Contract.ROAD_CLASS_LOCAL: 0,
	}
	for e in _edges:
		if not bool(e["active"]):
			continue
		var eid := "e_%04d" % enum_id
		enum_id += 1
		var u := int(e["u"])
		var v := int(e["v"])
		var rc := str(e["road_class"])
		counts_by_class[rc] = int(counts_by_class.get(rc, 0)) + 1
		out_edges.append(Contract.make_edge(
			eid,
			node_ids[u],
			node_ids[v],
			rc,
			_nodes[u]["xz"],
			_nodes[v]["xz"],
			float(e["max_grade"]),
			float(e["min_elev"]),
			bool(e["is_backbone"]),
			str(e["link_id"]),
			str(e["district_id"]),
			str(e["pattern"]),
			e["needs"]
		))

	return {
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
		"validation": {"ok": true, "errors": []},
	}


func _screen_district_segment(a: Vector2, b: Vector2, road_class: String) -> Dictionary:
	var scr := _call_screen_segment(a, b, road_class)
	if bool(scr.get("ok", false)):
		scr["end_xz"] = b
		return scr
	var clip_t := float(scr.get("clip_t", -1.0))
	if clip_t > 0.0 and clip_t < 1.0:
		var b_short := a.lerp(b, clip_t * 0.95)
		if a.distance_to(b_short) >= MIN_SEGMENT_LEN_M:
			var rescr := _call_screen_segment(a, b_short, road_class)
			if bool(rescr.get("ok", false)):
				rescr["end_xz"] = b_short
				return rescr
			return rescr
	return scr


func _call_screen_segment(a: Vector2, b: Vector2, road_class: String) -> Dictionary:
	if _query != null and _query.has_method("screen_segment"):
		var res: Variant = _query.call("screen_segment", a, b, road_class, _max_grade_override)
		if res is Dictionary:
			return res
	var ea := _sample_height(a)
	var eb := _sample_height(b)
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


func _sample_height(xz: Vector2) -> float:
	if _height_fn.is_valid():
		return float(_height_fn.call(xz))
	return 0.0


func _sample_slope_fast(xz: Vector2, h_at_xz: float) -> float:
	if not _height_fn.is_valid():
		return 0.0
	var d := 20.0
	var gx := (float(_height_fn.call(xz + Vector2(d, 0.0))) - h_at_xz) / d
	var gz := (float(_height_fn.call(xz + Vector2(0.0, d))) - h_at_xz) / d
	return sqrt(gx * gx + gz * gz)


func _sample_slope(xz: Vector2) -> float:
	return _sample_slope_fast(xz, _sample_height(xz))


func _sample_density(xz: Vector2) -> float:
	if _density_fn.is_valid():
		return float(_density_fn.call(xz))
	return 0.8


func _is_wet_or_excluded(xz: Vector2) -> bool:
	if _submerged_fn.is_valid() and bool(_submerged_fn.call(xz)):
		return true
	if _excluded_fn.is_valid() and bool(_excluded_fn.call(xz)):
		return true
	return false


func _in_bounds(p: Vector2, center: Vector2, r_limit_sq: float, use_query_screen: bool) -> bool:
	if use_query_screen and _bounds.has_area():
		return _bounds.has_point(p)
	return p.distance_squared_to(center) <= r_limit_sq


func _nearest_centre(xz: Vector2) -> Vector2:
	if _centres.is_empty():
		return xz
	var best := _centres[0]
	var best_d2 := xz.distance_squared_to(best)
	for i in range(1, _centres.size()):
		var c := _centres[i]
		var d2 := xz.distance_squared_to(c)
		if d2 < best_d2:
			best_d2 = d2
			best = c
	return best


func _has_edge_between(u_idx: int, v_idx: int) -> bool:
	for e_idx: int in _adj[u_idx]:
		var e := _edges[e_idx]
		if not bool(e["active"]):
			continue
		if (int(e["u"]) == u_idx and int(e["v"]) == v_idx) or (int(e["u"]) == v_idx and int(e["v"]) == u_idx):
			return true
	return false


func _check_incident_angles(node_idx: int, out_dir: Vector2) -> bool:
	var n_xz: Vector2 = _nodes[node_idx]["xz"]
	for e_idx: int in _adj[node_idx]:
		var e := _edges[e_idx]
		if not bool(e["active"]):
			continue
		var other := int(e["v"]) if int(e["u"]) == node_idx else int(e["u"])
		var other_dir := ((_nodes[other]["xz"] as Vector2) - n_xz).normalized()
		if _angle_deg(out_dir, other_dir) < MIN_JUNCTION_ANGLE_DEG:
			return false
	return true


func _rand_side() -> float:
	return 1.0 if _rng.randf() < 0.5 else -1.0


func _branch_angle() -> float:
	return (1.0 - _ortho) * _rng.randf_range(0.55, 1.38) + _ortho * (PI * 0.5)


static func _class_name(cls: int) -> String:
	if cls <= 0:
		return Contract.ROAD_CLASS_ARTERIAL
	if cls == 1:
		return Contract.ROAD_CLASS_COLLECTOR
	return Contract.ROAD_CLASS_LOCAL


static func _cell_key(cx: int, cy: int) -> int:
	return ((cx + 32768) << 16) | ((cy + 32768) & 0xFFFF)


static func _angle_deg(a: Vector2, b: Vector2) -> float:
	return rad_to_deg(acos(clampf(a.dot(b), -1.0, 1.0)))


static func _pt_seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
	return p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b))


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


static func _segments_collinear_overlap(a1: Vector2, a2: Vector2, b1: Vector2, b2: Vector2) -> bool:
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
	if absf((b1 - a1).cross(ua)) > COLLINEAR_DIST_EPS_M or absf((b2 - a1).cross(ua)) > COLLINEAR_DIST_EPS_M:
		return false
	var p1 := (b1 - a1).dot(ua)
	var p2 := (b2 - a1).dot(ua)
	var overlap := minf(la, maxf(p1, p2)) - maxf(0.0, minf(p1, p2))
	return overlap > 0.5


static func _hash01(a: int, b: int, s: int) -> float:
	var h := (a * 374761393 + b * 668265263 + s * 1442695041) & 0xFFFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float(h) / 4294967296.0
