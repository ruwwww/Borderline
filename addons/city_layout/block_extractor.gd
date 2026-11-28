extends RefCounted
## Planar half-edge minimal-face extractor & CityBlocks adapter for city_layout graphs.
## Extracts closed simple CCW block polygons from street graphs, emits exact
## frontage_edge_ids, and prepares CityBlocks (BlockLayout.subdivide) compatibility inputs.

const MIN_BLOCK_AREA_M2 := 400.0
const MAX_BLOCK_AREA_M2 := 900000.0
const MIN_FRONTAGE_LENGTH_M := 16.0
const DEFAULT_SETBACK_M := 7.0
const DEFAULT_WIDTH_RANGE := Vector2(14.0, 28.0)
const DEFAULT_MAX_FOUNDATION_DROP_M := 2.4
const RECT_AREA_RATIO_THRESHOLD := 0.82
const MIN_DIRECT_RECT_SIDE_M := 22.0


static func extract_blocks(nodes: Array, edges: Array, constraint_query: Variant = null) -> Array[Dictionary]:
	if nodes.is_empty() or edges.is_empty():
		return []

	var node_pos := {}
	var node_district := {}
	var node_needs := {}
	for n in nodes:
		if not (n is Dictionary):
			continue
		var nid := str(n.get("id", ""))
		if nid.is_empty():
			continue
		var xz: Array = n.get("xz_m", [0.0, 0.0])
		node_pos[nid] = Vector2(float(xz[0]), float(xz[1]))
		node_district[nid] = str(n.get("district_id", ""))
		node_needs[nid] = n.get("needs_local_data", [])

	# Build working undirected edge list & adjacency, ignoring invalid edges.
	var active_edges := {}
	var adj := {}
	for nid in node_pos.keys():
		adj[nid] = []

	for e in edges:
		if not (e is Dictionary):
			continue
		var eid := str(e.get("id", ""))
		var u := str(e.get("from_node_id", ""))
		var v := str(e.get("to_node_id", ""))
		if eid.is_empty() or u.is_empty() or v.is_empty() or u == v:
			continue
		if not node_pos.has(u) or not node_pos.has(v):
			continue
		if active_edges.has(eid):
			continue
		active_edges[eid] = e
		adj[u].append(eid)
		adj[v].append(eid)

	# Prune degree-1 dead-end spurs iteratively on the working copy.
	var queue: Array[String] = []
	for nid in adj.keys():
		if (adj[nid] as Array).size() == 1:
			queue.append(str(nid))

	while not queue.is_empty():
		var nid: String = queue.pop_back()
		var incident: Array = adj.get(nid, [])
		if incident.size() != 1:
			continue
		var eid := str(incident[0])
		if not active_edges.has(eid):
			adj[nid].clear()
			continue
		var e: Dictionary = active_edges[eid]
		var u := str(e.get("from_node_id", ""))
		var v := str(e.get("to_node_id", ""))
		var other := v if u == nid else u
		active_edges.erase(eid)
		adj[nid].clear()
		var other_list: Array = adj.get(other, [])
		other_list.erase(eid)
		if other_list.size() == 1:
			queue.append(other)

	if active_edges.size() < 3:
		return []

	# Build directed half-edges: each active edge produces 2 half-edges.
	var half_edges: Array[Dictionary] = []
	var outgoing := {}
	var sorted_eids := active_edges.keys()
	sorted_eids.sort()

	for eid in sorted_eids:
		var e: Dictionary = active_edges[eid]
		var u := str(e.get("from_node_id", ""))
		var v := str(e.get("to_node_id", ""))
		var pu: Vector2 = node_pos[u]
		var pv: Vector2 = node_pos[v]
		if pu.distance_squared_to(pv) < 1e-4:
			continue
		var idx_fwd := half_edges.size()
		var idx_rev := idx_fwd + 1
		half_edges.append({
			"id": idx_fwd,
			"from": u,
			"to": v,
			"edge_id": eid,
			"edge": e,
			"twin": idx_rev,
			"angle": atan2(pv.y - pu.y, pv.x - pu.x),
			"visited": false,
		})
		half_edges.append({
			"id": idx_rev,
			"from": v,
			"to": u,
			"edge_id": eid,
			"edge": e,
			"twin": idx_fwd,
			"angle": atan2(pu.y - pv.y, pu.x - pv.x),
			"visited": false,
		})
		if not outgoing.has(u):
			outgoing[u] = []
		if not outgoing.has(v):
			outgoing[v] = []
		outgoing[u].append(idx_fwd)
		outgoing[v].append(idx_rev)

	# Sort outgoing half-edges CCW by angle at each vertex and map (he_id -> slot index).
	var slot_of := {}
	for nid in outgoing.keys():
		var list: Array = outgoing[nid]
		list.sort_custom(func(a_idx: int, b_idx: int) -> bool:
			var ang_a: float = half_edges[a_idx]["angle"]
			var ang_b: float = half_edges[b_idx]["angle"]
			if not is_equal_approx(ang_a, ang_b):
				return ang_a < ang_b
			return str(half_edges[a_idx]["to"]) < str(half_edges[b_idx]["to"])
		)
		for slot in range(list.size()):
			slot_of[int(list[slot])] = slot

	# Walk minimal closed faces.
	var candidates: Array[Dictionary] = []
	var max_steps := half_edges.size() + 4
	for start_he in range(half_edges.size()):
		if bool(half_edges[start_he]["visited"]):
			continue
		var face_he: Array[int] = []
		var curr := start_he
		var closed := false
		var steps := 0
		while steps < max_steps:
			if bool(half_edges[curr]["visited"]):
				if curr == start_he:
					closed = true
				break
			half_edges[curr]["visited"] = true
			face_he.append(curr)
			var twin_id := int(half_edges[curr]["twin"])
			var v_id := str(half_edges[curr]["to"])
			var out_list: Array = outgoing.get(v_id, [])
			if out_list.is_empty():
				break
			var twin_slot := int(slot_of.get(twin_id, -1))
			if twin_slot < 0:
				break
			var next_slot := (twin_slot - 1 + out_list.size()) % out_list.size()
			curr = int(out_list[next_slot])
			steps += 1
			if curr == start_he:
				closed = true
				break

		if not closed or face_he.size() < 3:
			continue

		var poly := PackedVector2Array()
		var face_node_ids: Array[String] = []
		var face_edge_ids: Array[String] = []
		var seen_nodes := {}
		var seen_edges := {}
		var has_repeat := false

		for he_idx in face_he:
			var he: Dictionary = half_edges[he_idx]
			var u := str(he["from"])
			var eid := str(he["edge_id"])
			if seen_nodes.has(u) or seen_edges.has(eid):
				has_repeat = true
				break
			seen_nodes[u] = true
			seen_edges[eid] = true
			poly.append(node_pos[u])
			face_node_ids.append(u)
			face_edge_ids.append(eid)

		if has_repeat or poly.size() < 3:
			continue

		var signed_area := _signed_area(poly)
		# Discard unbounded outer faces (negative signed area) and zero-area slivers.
		if signed_area <= MIN_BLOCK_AREA_M2 or signed_area > MAX_BLOCK_AREA_M2:
			continue

		if not _is_simple_polygon(poly):
			continue

		# Compute perimeter, centroid, width-aware setback, district & needs_local_data.
		var perimeter := 0.0
		var max_half_width := 4.0
		var needs_set := {}
		for i in range(face_he.size()):
			var p0 := poly[i]
			var p1 := poly[(i + 1) % poly.size()]
			perimeter += p0.distance_to(p1)
			var e: Dictionary = half_edges[face_he[i]]["edge"]
			max_half_width = maxf(max_half_width, float(e.get("width_m", 8.0)) * 0.5)
			for tag in e.get("needs_local_data", []):
				needs_set[str(tag)] = true

		if perimeter <= 1.0:
			continue
		# Reject very thin needle slivers (isoperimetric quotient < 0.06).
		var compactness := (4.0 * PI * signed_area) / (perimeter * perimeter)
		if compactness < 0.06:
			continue

		var centroid := _polygon_centroid(poly, signed_area)
		var district_id := _resolve_district_id(centroid, face_node_ids, node_district, constraint_query)
		var setback_m := clampf(max_half_width + 2.0, DEFAULT_SETBACK_M, 14.0)
		var cb_prep := _prepare_city_blocks_input(poly, face_edge_ids, setback_m)
		if cb_prep.is_empty():
			continue

		var needs_tags := PackedStringArray()
		for k in needs_set.keys():
			needs_tags.append(str(k))
		needs_tags.sort()

		var poly_out: Array = []
		for pt in poly:
			poly_out.append([pt.x, pt.y])

		candidates.append({
			"polygon_xz_m": poly_out,
			"node_ids": face_node_ids,
			"frontage_edge_ids": face_edge_ids,
			"area_m2": signed_area,
			"perimeter_m": perimeter,
			"centroid_xz_m": [centroid.x, centroid.y],
			"district_id": district_id,
			"city_blocks_mode": cb_prep["mode"],
			"city_blocks_input": cb_prep["input"],
			"needs_local_data": Array(needs_tags),
		})

	# Deterministic spatial sort (Z north->south, then X west->east, then area).
	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ca: Array = a["centroid_xz_m"]
		var cb: Array = b["centroid_xz_m"]
		var za := snappedf(float(ca[1]), 1.0)
		var zb := snappedf(float(cb[1]), 1.0)
		if not is_equal_approx(za, zb):
			return za < zb
		var xa := snappedf(float(ca[0]), 1.0)
		var xb := snappedf(float(cb[0]), 1.0)
		if not is_equal_approx(xa, xb):
			return xa < xb
		return float(a["area_m2"]) < float(b["area_m2"])
	)

	var out: Array[Dictionary] = []
	for i in range(candidates.size()):
		var blk := candidates[i]
		var blk_id := "blk_%04d" % (i + 1)
		blk["id"] = blk_id
		blk["city_blocks_input"]["id"] = blk_id
		out.append(blk)
	return out


static func validate_blocks(blocks: Array) -> Dictionary:
	var errors: Array[String] = []
	var seen_ids := {}
	for blk in blocks:
		if not (blk is Dictionary):
			errors.append("non_dict_block")
			continue
		var bid := str(blk.get("id", ""))
		if bid.is_empty() or seen_ids.has(bid):
			errors.append("duplicate_or_empty_id:%s" % bid)
		seen_ids[bid] = true
		var poly := _array_to_packed(blk.get("polygon_xz_m", []))
		if poly.size() < 3:
			errors.append("%s:fewer_than_3_vertices" % bid)
			continue
		if _signed_area(poly) <= 0.0:
			errors.append("%s:not_ccw" % bid)
		if not _is_simple_polygon(poly):
			errors.append("%s:self_intersecting" % bid)
		var nids: Array = blk.get("node_ids", [])
		var eids: Array = blk.get("frontage_edge_ids", [])
		if nids.size() != poly.size() or eids.size() != poly.size():
			errors.append("%s:topology_count_mismatch" % bid)
		var cb_in: Dictionary = blk.get("city_blocks_input", {})
		var env: Array = cb_in.get("envelope_xz_m", [])
		if env.size() != 4 or float(env[2]) <= 0.0 or float(env[3]) <= 0.0:
			errors.append("%s:invalid_city_blocks_envelope" % bid)
	return {"ok": errors.is_empty(), "errors": errors}


static func _signed_area(poly: PackedVector2Array) -> float:
	var n := poly.size()
	var sum := 0.0
	for i in range(n):
		var p0 := poly[i]
		var p1 := poly[(i + 1) % n]
		sum += p0.x * p1.y - p1.x * p0.y
	return 0.5 * sum


static func _polygon_centroid(poly: PackedVector2Array, signed_area: float) -> Vector2:
	var n := poly.size()
	if absf(signed_area) < 1e-6:
		var avg := Vector2.ZERO
		for p in poly:
			avg += p
		return avg / float(maxi(1, n))
	var cx := 0.0
	var cy := 0.0
	for i in range(n):
		var p0 := poly[i]
		var p1 := poly[(i + 1) % n]
		var cross := p0.x * p1.y - p1.x * p0.y
		cx += (p0.x + p1.x) * cross
		cy += (p0.y + p1.y) * cross
	var factor := 1.0 / (6.0 * signed_area)
	return Vector2(cx * factor, cy * factor)


static func _is_simple_polygon(poly: PackedVector2Array) -> bool:
	var n := poly.size()
	if n < 3:
		return false
	for i in range(n):
		var a1 := poly[i]
		var a2 := poly[(i + 1) % n]
		if a1.distance_squared_to(a2) < 1e-4:
			return false
		for j in range(i + 1, n):
			if j == i or j == (i + 1) % n or (i == 0 and j == n - 1):
				continue
			var b1 := poly[j]
			var b2 := poly[(j + 1) % n]
			if Geometry2D.segment_intersects_segment(a1, a2, b1, b2) != null:
				return false
	return true


static func _resolve_district_id(centroid: Vector2, node_ids: Array[String], node_district: Dictionary, constraint_query: Variant) -> String:
	if constraint_query != null and constraint_query.has_method("district_at"):
		var d: Dictionary = constraint_query.district_at(centroid)
		if d.has("id") and not str(d["id"]).is_empty():
			return str(d["id"])
	var counts := {}
	for nid in node_ids:
		var did := str(node_district.get(nid, ""))
		if not did.is_empty():
			counts[did] = int(counts.get(did, 0)) + 1
	var best := ""
	var best_count := 0
	var keys := counts.keys()
	keys.sort()
	for k in keys:
		if int(counts[k]) > best_count:
			best_count = int(counts[k])
			best = str(k)
	return best


static func _prepare_city_blocks_input(poly: PackedVector2Array, edge_ids: Array[String], setback_m: float) -> Dictionary:
	var inset_polys := Geometry2D.offset_polygon(poly, -setback_m, Geometry2D.JOIN_MITER)
	var work_poly := poly
	if not inset_polys.is_empty():
		var best_area := -1.0
		for cand in inset_polys:
			var a := absf(_signed_area(cand))
			if a > best_area:
				best_area = a
				work_poly = cand
		if _signed_area(work_poly) < 0.0:
			work_poly.reverse()

	var inscribed := _largest_inscribed_rect(work_poly)
	if not inscribed.has_area() or inscribed.size.x < 8.0 or inscribed.size.y < 8.0:
		# Try smaller setback fallback if block is narrow but valid.
		var soft_polys := Geometry2D.offset_polygon(poly, -3.0, Geometry2D.JOIN_MITER)
		if not soft_polys.is_empty():
			var soft_best := soft_polys[0]
			if _signed_area(soft_best) < 0.0:
				soft_best.reverse()
			inscribed = _largest_inscribed_rect(soft_best)
		if not inscribed.has_area():
			var centroid := _polygon_centroid(poly, _signed_area(poly))
			if Geometry2D.is_point_in_polygon(centroid, poly):
				inscribed = Rect2(centroid - Vector2(6.0, 6.0), Vector2(12.0, 12.0))
			else:
				return {}

	var work_area := absf(_signed_area(work_poly))
	var rect_area := inscribed.get_area()
	var is_near_rect := poly.size() <= 6 and rect_area / maxf(1.0, work_area) >= RECT_AREA_RATIO_THRESHOLD and inscribed.size.x >= MIN_DIRECT_RECT_SIDE_M and inscribed.size.y >= MIN_DIRECT_RECT_SIDE_M
	var mode := "direct_rect" if is_near_rect else "frontage_strips"
	var frontage_along_x := inscribed.size.x >= inscribed.size.y

	var strips: Array[Dictionary] = []
	if mode == "frontage_strips":
		strips = _build_frontage_strips(poly, edge_ids, setback_m)

	return {
		"mode": mode,
		"input": {
			"id": "",
			"envelope_xz_m": [inscribed.position.x, inscribed.position.y, inscribed.size.x, inscribed.size.y],
			"frontage_along_x": frontage_along_x,
			"setback_m": setback_m,
			"width_range_m": [DEFAULT_WIDTH_RANGE.x, DEFAULT_WIDTH_RANGE.y],
			"max_foundation_drop_m": DEFAULT_MAX_FOUNDATION_DROP_M,
			"frontage_strips": strips,
		},
	}


static func _build_frontage_strips(poly: PackedVector2Array, edge_ids: Array[String], setback_m: float) -> Array[Dictionary]:
	var strips: Array[Dictionary] = []
	var n := poly.size()
	for i in range(n):
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var edge_vec := b - a
		var edge_len := edge_vec.length()
		if edge_len < MIN_FRONTAGE_LENGTH_M:
			continue
		var dir := edge_vec / edge_len
		# For CCW polygon in (X, Z), left-hand normal (-dir.y, dir.x) points inward.
		var inward := Vector2(-dir.y, dir.x)
		var trim := minf(setback_m, edge_len * 0.25)
		var span := edge_len - 2.0 * trim
		if span < 10.0:
			continue
		var best_strip := {}
		var sample_count := clampi(ceili(span / 8.0), 6, 24)
		for probe: float in [28.0, 20.0, 14.0, 10.0]:
			var run_start := -1
			var best_run_start := -1
			var best_run_end := -1
			for k in range(sample_count + 1):
				var s := trim + span * (float(k) / float(sample_count))
				var p_front := a + dir * s + inward * setback_m
				var p_back := p_front + inward * probe
				var p_mid := p_front + inward * (probe * 0.5)
				var inside := Geometry2D.is_point_in_polygon(p_front, poly) and Geometry2D.is_point_in_polygon(p_mid, poly) and Geometry2D.is_point_in_polygon(p_back, poly)
				if inside:
					if run_start < 0:
						run_start = k
					if k - run_start > best_run_end - best_run_start:
						best_run_start = run_start
						best_run_end = k
				else:
					run_start = -1
			if best_run_start >= 0 and best_run_end > best_run_start:
				var s0 := trim + span * (float(best_run_start) / float(sample_count))
				var s1 := trim + span * (float(best_run_end) / float(sample_count))
				var usable_len := s1 - s0
				if usable_len >= 12.0:
					var origin := a + dir * s0 + inward * setback_m
					best_strip = {
						"edge_id": edge_ids[i] if i < edge_ids.size() else "",
						"origin_xz_m": [origin.x, origin.y],
						"dir_xz": [dir.x, dir.y],
						"normal_xz": [inward.x, inward.y],
						"length_m": usable_len,
						"depth_m": probe,
					}
					break
		if not best_strip.is_empty():
			strips.append(best_strip)
	return strips


static func _largest_inscribed_rect(poly: PackedVector2Array) -> Rect2:
	if poly.size() < 3:
		return Rect2()
	var aabb := Rect2(poly[0], Vector2.ZERO)
	for p in poly:
		aabb = aabb.expand(p)
	if not aabb.has_area():
		return Rect2()
	var poly_area := absf(_signed_area(poly))
	if aabb.get_area() > 0.0 and poly_area / aabb.get_area() >= 0.96 and _rect_corners_inside(aabb.grow(-0.25), poly):
		return aabb.grow(-0.25)

	# Sample an adaptive grid inside the polygon AABB and find the largest histogram rectangle.
	var cols := 24
	var rows := 24
	var dx := aabb.size.x / float(cols)
	var dy := aabb.size.y / float(rows)
	if dx <= 0.1 or dy <= 0.1:
		return Rect2()

	var heights := PackedInt32Array()
	heights.resize(cols)
	heights.fill(0)

	var best_area := 0.0
	var best_rect := Rect2()

	for r in range(rows):
		var cy := aabb.position.y + (float(r) + 0.5) * dy
		for c in range(cols):
			var cx := aabb.position.x + (float(c) + 0.5) * dx
			if Geometry2D.is_point_in_polygon(Vector2(cx, cy), poly):
				heights[c] += 1
			else:
				heights[c] = 0
		# Largest rectangle in histogram row r.
		for c0 in range(cols):
			var min_h := heights[c0]
			if min_h <= 0:
				continue
			for c1 in range(c0, cols):
				min_h = mini(min_h, heights[c1])
				if min_h <= 0:
					break
				var w := float(c1 - c0 + 1) * dx
				var h := float(min_h) * dy
				var area := w * h
				if area > best_area:
					var rx := aabb.position.x + float(c0) * dx
					var ry := aabb.position.y + float(r - min_h + 1) * dy
					var cand := Rect2(rx, ry, w, h)
					if _rect_corners_inside(cand, poly):
						best_area = area
						best_rect = cand
	return best_rect


static func _rect_corners_inside(rect: Rect2, poly: PackedVector2Array) -> bool:
	var pts := [
		rect.position,
		Vector2(rect.end.x, rect.position.y),
		rect.end,
		Vector2(rect.position.x, rect.end.y),
		rect.get_center(),
	]
	for pt in pts:
		if not Geometry2D.is_point_in_polygon(pt, poly):
			return false
	return true


static func _array_to_packed(pts: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		if p is Array and p.size() >= 2:
			out.append(Vector2(float(p[0]), float(p[1])))
	return out
