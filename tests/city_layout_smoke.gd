extends SceneTree
## Independent headless verification smoke suite for Gulf Port City Layout (`addons/city_layout/`).
## Verifies repeatability, backbone/snapshot integrity, O(E^2) graph invariants, RoadCorridor,
## closed CCW blocks, CityBlocks subdivision, terrain/exclusion screening, density/exclusion
## responsiveness, terrain_source vs control_map separation, and addon independence.

const Contract = preload("res://addons/city_layout/city_layout_contract.gd")
const TerrainConstraints = preload("res://addons/city_layout/terrain_constraints.gd")
const CityGraphGenerator = preload("res://addons/city_layout/city_graph_generator.gd")
const BlockExtractor = preload("res://addons/city_layout/block_extractor.gd")
const GulfPortRunner = preload("res://addons/city_layout/gulf_port_runner.gd")
const BlockLayout = preload("res://addons/city_blocks/block_layout.gd")

const SEED := 88807732
const SNAPSHOT_DIR := "res://terrain-v4-88807732-ff07e9a6"
const EXPORT_JSON_PATH := "res://exports/gulf_port_layout_88807732.json"

const EXPECTED_SNAPSHOT_FILES := [
	"backbone-proposal.json",
	"elevation-m.exr",
	"exploration-water.json",
	"preview.png",
	"road-network-review.png",
	"settlement-network.json",
	"terrain.json",
	"water-dry.png",
	"water-monsoon.png",
]

const EXPECTED_ATTACHMENTS := [
	"gulf_harbor",
	"gulf_port_west",
	"gulf_port_core",
	"gulf_port_east",
]

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(ok: bool, label: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)


func _run() -> void:
	var tc := TerrainConstraints.new()
	var load_err := tc.load_data(SNAPSHOT_DIR)
	_check(load_err == OK, "TerrainConstraints loaded Gulf Port snapshot")
	if load_err != OK:
		quit(1)
		return

	# 1. Repeatability & exported JSON parity
	var layout_a := GulfPortRunner.generate_gulf_port(SEED)
	var layout_b := GulfPortRunner.generate_gulf_port(SEED)
	_check(bool(layout_a.get("validation", {}).get("ok", false)), "layout_a validation.ok == true: %s" % [layout_a.get("validation", {}).get("errors", [])])
	_check(bool(layout_b.get("validation", {}).get("ok", false)), "layout_b validation.ok == true")

	var canon_a := _canonical_json_string(layout_a)
	var canon_b := _canonical_json_string(layout_b)
	_check(canon_a == canon_b, "two runs of generate_gulf_port(88807732) are byte-identical (excluding generation_ms)")

	var export_file := FileAccess.open(EXPORT_JSON_PATH, FileAccess.READ)
	_check(export_file != null, "exported JSON exists at %s" % EXPORT_JSON_PATH)
	if export_file != null:
		var parsed: Variant = JSON.parse_string(export_file.get_as_text())
		export_file.close()
		_check(parsed is Dictionary, "exported JSON parses to Dictionary")
		if parsed is Dictionary:
			var exp_dict: Dictionary = parsed
			_check(int(exp_dict.get("seed", -1)) == SEED, "exported JSON seed == 88807732")
			_check(int(exp_dict.get("schema_version", -1)) == Contract.SCHEMA_VERSION, "exported JSON schema_version == 1")
			var canon_exp := _canonical_json_string(exp_dict)
			_check(canon_a == canon_exp, "exported JSON matches fresh generate_gulf_port(88807732) canonically")

	var nodes: Array = layout_a.get("nodes", [])
	var edges: Array = layout_a.get("edges", [])
	var blocks: Array = layout_a.get("blocks", [])
	var stats: Dictionary = layout_a.get("stats", {})

	# 2. Backbone & Snapshot Integrity
	_audit_snapshot_dir()
	_audit_backbone_attachments(layout_a, nodes, edges)

	# 3. Independent O(E^2) Graph Invariants + RoadCorridor
	_audit_graph_and_road_corridor(layout_a, nodes, edges, tc)

	# 4. Independent Block Invariants + CityBlocks
	var block_summary := _audit_blocks_and_city_blocks(nodes, edges, blocks, tc)

	# 5. Terrain Screening, Density/Exclusion Responsiveness, Separation & Addon Independence
	_audit_terrain_screening(nodes, edges, tc)
	var resp_summary := _audit_responsiveness(layout_a, tc)
	_audit_separation_and_tags(layout_a, nodes, edges, blocks)
	_audit_addon_independence()

	print("CITY_LAYOUT_SMOKE | seed=%d nodes=%d junctions=%d edges=%d blocks=%d (direct=%d strips=%d lots=%d) density_lo=%d/%d density_hi=%d/%d excl=%d/%d | failures=%d" % [
		SEED,
		nodes.size(),
		int(stats.get("junction_count", 0)),
		edges.size(),
		blocks.size(),
		int(stats.get("direct_rect_count", 0)),
		int(stats.get("frontage_strips_count", 0)),
		int(block_summary.get("total_lots", 0)),
		int(resp_summary.get("lo_nodes", 0)),
		int(resp_summary.get("lo_edges", 0)),
		int(resp_summary.get("hi_nodes", 0)),
		int(resp_summary.get("hi_edges", 0)),
		int(resp_summary.get("ex_nodes", 0)),
		int(resp_summary.get("ex_edges", 0)),
		_failures,
	])
	quit(0 if _failures == 0 else 1)


func _canonical_json_string(layout: Dictionary) -> String:
	var copy: Dictionary = layout.duplicate(true)
	copy.erase("generation_ms")
	if copy.has("stats") and copy["stats"] is Dictionary:
		var st: Dictionary = copy["stats"]
		st.erase("generation_ms")
	# Round-trip through JSON so int/float representation matches file-loaded JSON identically.
	var rt: Variant = JSON.parse_string(JSON.stringify(copy))
	return JSON.stringify(rt, "", true)


func _audit_snapshot_dir() -> void:
	var dir := DirAccess.open(SNAPSHOT_DIR)
	_check(dir != null, "snapshot directory opens cleanly")
	if dir == null:
		return
	var found: Array[String] = []
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not name.begins_with("."):
			found.append(name)
		name = dir.get_next()
	dir.list_dir_end()
	found.sort()
	var expected: Array[String] = []
	for f in EXPECTED_SNAPSHOT_FILES:
		expected.append(f)
	expected.sort()
	_check(found == expected, "terrain snapshot directory has exact expected 9 files (found=%s)" % [found])


func _audit_backbone_attachments(layout: Dictionary, nodes: Array, edges: Array) -> void:
	var bb_file := FileAccess.open(SNAPSHOT_DIR.path_join("backbone-proposal.json"), FileAccess.READ)
	_check(bb_file != null, "backbone-proposal.json readable")
	if bb_file == null:
		return
	var bb_data: Dictionary = JSON.parse_string(bb_file.get_as_text())
	bb_file.close()

	var harbor_node_raw: Dictionary = bb_data.get("nodes", {}).get("gulf_harbor", {})
	var harbor_xz_km: Array = harbor_node_raw.get("xz_km", [])
	_check(harbor_xz_km.size() == 2, "backbone-proposal has gulf_harbor xz_km")
	var expected_harbor_xz := Vector2(float(harbor_xz_km[0]) * 1000.0, float(harbor_xz_km[1]) * 1000.0)

	var harbor_polyline: Array[Vector2] = []
	for link_var in bb_data.get("links", []):
		var link: Dictionary = link_var
		if str(link.get("from", "")) == "port_junction" and str(link.get("to", "")) == "gulf_harbor":
			for pair in link.get("path_xz_km", []):
				harbor_polyline.append(Vector2(float(pair[0]) * 1000.0, float(pair[1]) * 1000.0))
			break
	_check(harbor_polyline.size() >= 2, "backbone-proposal has port_junction__gulf_harbor polyline")

	var node_by_id := {}
	for n_var in nodes:
		var n: Dictionary = n_var
		node_by_id[str(n.get("id", ""))] = n

	var non_bb_incident := {}
	for e_var in edges:
		var e: Dictionary = e_var
		if not bool(e.get("is_backbone", false)):
			var u := str(e.get("from_node_id", ""))
			var v := str(e.get("to_node_id", ""))
			non_bb_incident[u] = int(non_bb_incident.get(u, 0)) + 1
			non_bb_incident[v] = int(non_bb_incident.get(v, 0)) + 1

	var att_by_id := {}
	for att_var in layout.get("backbone_attachments", []):
		var att: Dictionary = att_var
		att_by_id[str(att.get("attachment_id", ""))] = att

	_check(att_by_id.size() >= 4, "at least 4 backbone attachments present (got %d)" % att_by_id.size())
	for aid in EXPECTED_ATTACHMENTS:
		_check(att_by_id.has(aid), "backbone attachment %s present" % aid)
		if not att_by_id.has(aid):
			continue
		var att: Dictionary = att_by_id[aid]
		_check(bool(att.get("fixed", false)), "attachment %s has fixed=true" % aid)
		var nid := str(att.get("node_id", ""))
		_check(node_by_id.has(nid), "attachment %s node_id %s exists in nodes" % [aid, nid])
		var att_xz := Contract.to_vec2(att.get("xz_m", []))
		if aid == "gulf_harbor":
			_check(att_xz.distance_to(expected_harbor_xz) < 1e-3, "gulf_harbor attachment matches backbone-proposal within 1e-3m")
		var dist_to_poly := _point_to_polyline_dist(att_xz, harbor_polyline)
		_check(dist_to_poly < 1e-3, "attachment %s lies on port_junction__gulf_harbor polyline within 1e-3m (dist=%.6f)" % [aid, dist_to_poly])
		if node_by_id.has(nid):
			var n: Dictionary = node_by_id[nid]
			var n_xz := Contract.to_vec2(n)
			_check(n_xz.distance_to(att_xz) < 1e-3, "attachment %s node coord matches attachment within 1e-3m" % aid)
			_check(bool(n.get("is_backbone", false)), "attachment %s node has is_backbone=true" % aid)
			_check(int(non_bb_incident.get(nid, 0)) >= 1, "attachment %s (%s) connects to city street(s) (non_bb=%d)" % [aid, nid, int(non_bb_incident.get(nid, 0))])


func _audit_graph_and_road_corridor(layout: Dictionary, nodes: Array, edges: Array, tc: TerrainConstraints) -> void:
	var g_val := CityGraphGenerator.validate_graph(layout, layout.get("backbone_attachments", []))
	_check(bool(g_val.get("ok", false)), "CityGraphGenerator.validate_graph ok (%s)" % [g_val.get("errors", [])])
	var l_val := Contract.validate_layout(layout)
	_check(bool(l_val.get("ok", false)), "Contract.validate_layout ok (%s)" % [l_val.get("errors", [])])

	var node_pos := {}
	var actual_deg := {}
	for n_var in nodes:
		var n: Dictionary = n_var
		var nid := str(n.get("id", ""))
		node_pos[nid] = Contract.to_vec2(n)
		actual_deg[nid] = 0

	var edge_pairs := {}
	var self_loops := 0
	var dup_edges := 0
	var zero_len := 0
	var edge_u: Array[String] = []
	var edge_v: Array[String] = []
	var edge_p0: Array[Vector2] = []
	var edge_p1: Array[Vector2] = []

	for e_var in edges:
		var e: Dictionary = e_var
		var u := str(e.get("from_node_id", ""))
		var v := str(e.get("to_node_id", ""))
		if u == v:
			self_loops += 1
		var k := "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		if edge_pairs.has(k):
			dup_edges += 1
		edge_pairs[k] = true
		actual_deg[u] = int(actual_deg.get(u, 0)) + 1
		actual_deg[v] = int(actual_deg.get(v, 0)) + 1
		var p0: Vector2 = node_pos.get(u, Vector2.ZERO)
		var p1: Vector2 = node_pos.get(v, Vector2.ZERO)
		if p0.distance_to(p1) <= 1e-3 or float(e.get("length_m", 0.0)) <= 1e-3:
			zero_len += 1
		edge_u.append(u)
		edge_v.append(v)
		edge_p0.append(p0)
		edge_p1.append(p1)

	_check(self_loops == 0, "0 self-loops (got %d)" % self_loops)
	_check(dup_edges == 0, "0 duplicate edges (got %d)" % dup_edges)
	_check(zero_len == 0, "0 zero-length edges (got %d)" % zero_len)

	var deg_mismatches := 0
	for n_var in nodes:
		var n: Dictionary = n_var
		var nid := str(n.get("id", ""))
		var d_exp := int(actual_deg.get(nid, 0))
		if int(n.get("degree", -1)) != d_exp or bool(n.get("is_junction", false)) != (d_exp >= 3):
			deg_mismatches += 1
	_check(deg_mismatches == 0, "all node degree & is_junction flags match topology (mismatches=%d)" % deg_mismatches)

	# Exact O(E^2) un-split crossing, T-touch, and collinear overlap audit
	var crossings := 0
	var unsplit_touches := 0
	var collinear_overlaps := 0
	var ec := edges.size()
	for i in range(ec):
		var a1 := edge_p0[i]
		var a2 := edge_p1[i]
		var u1 := edge_u[i]
		var v1 := edge_v[i]
		var min_ax := minf(a1.x, a2.x) - 1.0
		var max_ax := maxf(a1.x, a2.x) + 1.0
		var min_ay := minf(a1.y, a2.y) - 1.0
		var max_ay := maxf(a1.y, a2.y) + 1.0
		for j in range(i + 1, ec):
			var b1 := edge_p0[j]
			var b2 := edge_p1[j]
			if maxf(b1.x, b2.x) < min_ax or minf(b1.x, b2.x) > max_ax or maxf(b1.y, b2.y) < min_ay or minf(b1.y, b2.y) > max_ay:
				continue
			if _segments_collinear_overlap(a1, a2, b1, b2):
				collinear_overlaps += 1
			var u2 := edge_u[j]
			var v2 := edge_v[j]
			var shares_endpoint := (u1 == u2 or u1 == v2 or v1 == u2 or v1 == v2)
			if not shares_endpoint:
				if Geometry2D.segment_intersects_segment(a1, a2, b1, b2) != null:
					crossings += 1
				else:
					if _pt_seg_dist(a1, b1, b2) < 1e-2 or _pt_seg_dist(a2, b1, b2) < 1e-2 or _pt_seg_dist(b1, a1, a2) < 1e-2 or _pt_seg_dist(b2, a1, a2) < 1e-2:
						unsplit_touches += 1

	_check(crossings == 0, "O(E^2) audit: 0 un-split segment crossings (got %d)" % crossings)
	_check(unsplit_touches == 0, "O(E^2) audit: 0 un-split T-junction touches (got %d)" % unsplit_touches)
	_check(collinear_overlaps == 0, "O(E^2) audit: 0 collinear overlapping edges (got %d)" % collinear_overlaps)

	# RoadCorridor compatibility
	var road_net: Node3D = Contract.build_road_corridor_network(layout, Callable(tc, "height_at"))
	_check(road_net != null, "Contract.build_road_corridor_network returned valid Node3D")
	if road_net != null:
		var j_cnt := (road_net.get("junctions") as Dictionary).size() if road_net.get("junctions") is Dictionary else -1
		var s_cnt := (road_net.get("segments") as Dictionary).size() if road_net.get("segments") is Dictionary else -1
		_check(j_cnt == nodes.size(), "RoadCorridor junctions (%d) == nodes (%d)" % [j_cnt, nodes.size()])
		_check(s_cnt == edges.size(), "RoadCorridor segments (%d) == edges (%d)" % [s_cnt, edges.size()])
		road_net.free()


func _audit_blocks_and_city_blocks(nodes: Array, edges: Array, blocks: Array, tc: TerrainConstraints) -> Dictionary:
	_check(blocks.size() > 0, "closed blocks extracted (count=%d)" % blocks.size())
	var b_val := BlockExtractor.validate_blocks(blocks)
	_check(bool(b_val.get("ok", false)), "BlockExtractor.validate_blocks ok (%s)" % [b_val.get("errors", [])])

	var edge_by_id := {}
	for e_var in edges:
		var e: Dictionary = e_var
		edge_by_id[str(e.get("id", ""))] = e
	var node_by_id := {}
	for n_var in nodes:
		var n: Dictionary = n_var
		node_by_id[str(n.get("id", ""))] = n

	var non_ccw := 0
	var self_intersect := 0
	var bad_area := 0
	var missing_frontage := 0
	var bad_mode := 0
	var bad_envelope := 0
	var total_lots := 0
	var height_cb := Callable(tc, "height_at")

	for i in range(blocks.size()):
		var blk: Dictionary = blocks[i]
		var poly := PackedVector2Array()
		for pt in blk.get("polygon_xz_m", []):
			poly.append(Contract.to_vec2(pt))
		if poly.size() < 3:
			bad_area += 1
			continue
		var area := _signed_area(poly)
		if area <= 0.0:
			non_ccw += 1
		if absf(area - float(blk.get("area_m2", 0.0))) > 1.0 or area < 100.0:
			bad_area += 1
		if not _is_simple_poly(poly):
			self_intersect += 1

		var fids: Array = blk.get("frontage_edge_ids", [])
		var nids: Array = blk.get("node_ids", [])
		if fids.size() != poly.size() or nids.size() != poly.size():
			missing_frontage += 1
		else:
			for k in range(fids.size()):
				var fid := str(fids[k])
				if not edge_by_id.has(fid):
					missing_frontage += 1
				else:
					var e: Dictionary = edge_by_id[fid]
					var u := str(e.get("from_node_id", ""))
					var v := str(e.get("to_node_id", ""))
					var n0 := str(nids[k])
					var n1 := str(nids[(k + 1) % nids.size()])
					if not ((u == n0 and v == n1) or (u == n1 and v == n0)):
						missing_frontage += 1
				if not node_by_id.has(str(nids[k])):
					missing_frontage += 1

		var mode := str(blk.get("city_blocks_mode", ""))
		if mode != Contract.BLOCK_MODE_DIRECT_RECT and mode != Contract.BLOCK_MODE_FRONTAGE_STRIPS:
			bad_mode += 1

		var cb_in: Dictionary = blk.get("city_blocks_input", {})
		var env_arr: Array = cb_in.get("envelope_xz_m", [])
		if env_arr.size() != 4 or float(env_arr[2]) <= 0.0 or float(env_arr[3]) <= 0.0:
			bad_envelope += 1
			continue
		var env := Rect2(float(env_arr[0]), float(env_arr[1]), float(env_arr[2]), float(env_arr[3]))
		var wr: Array = cb_in.get("width_range_m", [14.0, 28.0])
		var lots := BlockLayout.subdivide(
			StringName(str(blk.get("id", "blk"))),
			env,
			bool(cb_in.get("frontage_along_x", true)),
			SEED + i,
			Vector2(float(wr[0]), float(wr[1])),
			height_cb,
			[],
			float(cb_in.get("max_foundation_drop_m", 2.4))
		)
		total_lots += lots.size()

	_check(non_ccw == 0, "all blocks have CCW winding (non_ccw=%d)" % non_ccw)
	_check(self_intersect == 0, "all blocks are simple non-self-intersecting polygons (self_intersect=%d)" % self_intersect)
	_check(bad_area == 0, "all blocks have valid areas matching polygon (bad_area=%d)" % bad_area)
	_check(missing_frontage == 0, "all block frontage_edge_ids exist and match boundary edges (missing=%d)" % missing_frontage)
	_check(bad_mode == 0, "all blocks have valid city_blocks_mode (bad=%d)" % bad_mode)
	_check(bad_envelope == 0, "all blocks have valid city_blocks_input envelopes (bad=%d)" % bad_envelope)
	_check(total_lots > 0, "CityBlocks BlockLayout.subdivide() produced lots across blocks (total_lots=%d)" % total_lots)

	return {"total_lots": total_lots}


func _audit_terrain_screening(nodes: Array, edges: Array, tc: TerrainConstraints) -> void:
	var node_pos := {}
	for n_var in nodes:
		var n: Dictionary = n_var
		node_pos[str(n.get("id", ""))] = Contract.to_vec2(n)

	var bounds: Rect2 = tc.control_map.district_bounds_xz_m
	var water_hits := 0
	var exclusion_hits := 0
	var slope_hits := 0
	var oob_hits := 0

	for e_var in edges:
		var e: Dictionary = e_var
		if bool(e.get("is_backbone", false)):
			continue
		var a: Vector2 = node_pos[str(e.get("from_node_id", ""))]
		var b: Vector2 = node_pos[str(e.get("to_node_id", ""))]
		var rc := str(e.get("road_class", "local"))
		var max_g := tc.max_grade_for_class(rc)
		var seg_len := a.distance_to(b)
		var steps := maxi(2, ceili(seg_len / 20.0))
		var prev_h := tc.height_at(a)
		var step_dist := maxf(0.01, seg_len / float(steps))
		for s in range(steps + 1):
			var t := float(s) / float(steps)
			var p := a.lerp(b, t)
			if p.x < bounds.position.x - 0.5 or p.x > bounds.end.x + 0.5 or p.y < bounds.position.y - 0.5 or p.y > bounds.end.y + 0.5:
				oob_hits += 1
			if tc.is_submerged(p) or tc.water_code_at(p, "dry") != 0 or tc.water_code_at(p, "monsoon") != 0:
				water_hits += 1
			if bool(tc.control_map.exclusion_at(p).get("excluded", false)):
				exclusion_hits += 1
			var h := tc.height_at(p)
			var g := tc.grade_at(p)
			if s > 0:
				g = maxf(g, absf(h - prev_h) / step_dist)
			prev_h = h
			if g > max_g + 0.002:
				slope_hits += 1

	_check(water_hits == 0, "0 non-backbone edge samples enter dry/monsoon water or submerged terrain (hits=%d)" % water_hits)
	_check(exclusion_hits == 0, "0 non-backbone edge samples enter authored exclusion polygons (hits=%d)" % exclusion_hits)
	_check(slope_hits == 0, "0 non-backbone edge samples exceed road-class slope limit (hits=%d)" % slope_hits)
	_check(oob_hits == 0, "0 non-backbone edge samples outside district bounds (hits=%d)" % oob_hits)


func _audit_responsiveness(base_layout: Dictionary, _tc: TerrainConstraints) -> Dictionary:
	var lo := GulfPortRunner.generate_gulf_port(SEED, {"density_scale": 0.5})
	var hi := GulfPortRunner.generate_gulf_port(SEED, {"density_scale": 1.5})
	_check(bool(lo.get("validation", {}).get("ok", false)), "density_scale=0.5 validation ok")
	_check(bool(hi.get("validation", {}).get("ok", false)), "density_scale=1.5 validation ok")

	var lo_nodes := (lo.get("nodes", []) as Array).size()
	var lo_edges := (lo.get("edges", []) as Array).size()
	var lo_blocks := (lo.get("blocks", []) as Array).size()
	var hi_nodes := (hi.get("nodes", []) as Array).size()
	var hi_edges := (hi.get("edges", []) as Array).size()
	var hi_blocks := (hi.get("blocks", []) as Array).size()
	_check(hi_nodes > lo_nodes, "density_scale 1.5 nodes (%d) > 0.5 nodes (%d)" % [hi_nodes, lo_nodes])
	_check(hi_edges > lo_edges, "density_scale 1.5 edges (%d) > 0.5 edges (%d)" % [hi_edges, lo_edges])
	_check(hi_blocks != lo_blocks, "density_scale 1.5 blocks (%d) != 0.5 blocks (%d)" % [hi_blocks, lo_blocks])

	# Extra exclusion polygon placed over active Port Downtown area (south of Z=28000 backbone)
	var ex_rect := Rect2(-58500.0, 28600.0, 2600.0, 2400.0)
	var ex_layout := GulfPortRunner.generate_gulf_port(SEED, {"extra_exclusions": [ex_rect]})
	_check(bool(ex_layout.get("validation", {}).get("ok", false)), "extra_exclusions validation ok")
	var ex_nodes: Array = ex_layout.get("nodes", [])
	var ex_edges: Array = ex_layout.get("edges", [])
	var ex_blocks: Array = ex_layout.get("blocks", [])
	var base_nodes := (base_layout.get("nodes", []) as Array).size()
	var base_edges := (base_layout.get("edges", []) as Array).size()
	var base_blocks := (base_layout.get("blocks", []) as Array).size()
	_check(
		ex_nodes.size() != base_nodes or ex_edges.size() != base_edges or ex_blocks.size() != base_blocks,
		"extra_exclusions measurably changes layout counts (base=%d/%d/%d vs excl=%d/%d/%d)" % [
			base_nodes, base_edges, base_blocks, ex_nodes.size(), ex_edges.size(), ex_blocks.size()
		]
	)

	var ex_node_pos := {}
	for n_var in ex_nodes:
		var n: Dictionary = n_var
		ex_node_pos[str(n.get("id", ""))] = Contract.to_vec2(n)
	var extra_ex_hits := 0
	var inner_rect := ex_rect.grow(-1.0)
	for e_var in ex_edges:
		var e: Dictionary = e_var
		if bool(e.get("is_backbone", false)):
			continue
		var a: Vector2 = ex_node_pos[str(e.get("from_node_id", ""))]
		var b: Vector2 = ex_node_pos[str(e.get("to_node_id", ""))]
		var steps := maxi(2, ceili(a.distance_to(b) / 20.0))
		for s in range(steps + 1):
			var p := a.lerp(b, float(s) / float(steps))
			if inner_rect.has_point(p):
				extra_ex_hits += 1
	_check(extra_ex_hits == 0, "0 non-backbone edge samples enter runtime extra_exclusions rect (hits=%d)" % extra_ex_hits)

	return {
		"lo_nodes": lo_nodes,
		"lo_edges": lo_edges,
		"hi_nodes": hi_nodes,
		"hi_edges": hi_edges,
		"ex_nodes": ex_nodes.size(),
		"ex_edges": ex_edges.size(),
	}


func _audit_separation_and_tags(layout: Dictionary, nodes: Array, edges: Array, blocks: Array) -> void:
	var ts: Dictionary = layout.get("terrain_source", {})
	var cm: Dictionary = layout.get("control_map", {})
	_check(bool(ts.get("screening_only", false)), "terrain_source.screening_only == true")
	_check((ts.get("finer_local_data_required_for", []) as Array).size() >= 2, "terrain_source lists finer_local_data_required_for")
	_check(bool(cm.get("authored_control_map", false)), "control_map.authored_control_map == true")
	_check((cm.get("districts", []) as Array).size() >= 4, "control_map carries >= 4 authored districts")
	_check((cm.get("exclusions", []) as Array).size() >= 3, "control_map carries >= 3 authored exclusions")

	var missing_node_tags := 0
	for n_var in nodes:
		var tags: Array = (n_var as Dictionary).get("needs_local_data", [])
		if not tags.has("coarse_1km_terrain_screening_only"):
			missing_node_tags += 1
	_check(missing_node_tags == 0, "all nodes carry coarse_1km_terrain_screening_only flag (missing=%d)" % missing_node_tags)

	var missing_edge_tags := 0
	for e_var in edges:
		var tags: Array = (e_var as Dictionary).get("needs_local_data", [])
		if not tags.has("coarse_1km_terrain_screening_only") or not tags.has("road_corridor_fine_grading_required"):
			missing_edge_tags += 1
	_check(missing_edge_tags == 0, "all edges carry fine-grading & 1km-screening flags (missing=%d)" % missing_edge_tags)

	var missing_block_tags := 0
	for b_var in blocks:
		var tags: Array = (b_var as Dictionary).get("needs_local_data", [])
		if tags.is_empty():
			missing_block_tags += 1
	_check(missing_block_tags == 0, "all blocks carry needs_local_data flags (missing=%d)" % missing_block_tags)


func _audit_addon_independence() -> void:
	var dir := DirAccess.open("res://addons/city_layout")
	_check(dir != null, "res://addons/city_layout opens cleanly")
	if dir == null:
		return
	var forbidden := ["res://world/", "res://player/", "res://ui/"]
	var violations: Array[String] = []
	dir.list_dir_begin()
	var fname := dir.get_next()
	while not fname.is_empty():
		if fname.ends_with(".gd"):
			var f := FileAccess.open("res://addons/city_layout".path_join(fname), FileAccess.READ)
			if f != null:
				var txt := f.get_as_text()
				f.close()
				for bad in forbidden:
					if txt.find(bad) >= 0:
						violations.append("%s contains %s" % [fname, bad])
		fname = dir.get_next()
	dir.list_dir_end()
	_check(violations.is_empty(), "addons/city_layout has zero forbidden scene references (%s)" % [violations])


static func _signed_area(poly: PackedVector2Array) -> float:
	var n := poly.size()
	var sum := 0.0
	for i in range(n):
		var p0 := poly[i]
		var p1 := poly[(i + 1) % n]
		sum += p0.x * p1.y - p1.x * p0.y
	return 0.5 * sum


static func _is_simple_poly(poly: PackedVector2Array) -> bool:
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


static func _segments_collinear_overlap(a1: Vector2, a2: Vector2, b1: Vector2, b2: Vector2) -> bool:
	var da := a2 - a1
	var db := b2 - b1
	var la := da.length()
	var lb := db.length()
	if la < 1e-5 or lb < 1e-5:
		return false
	var ua := da / la
	var ub := db / lb
	if absf(ua.cross(ub)) > 0.02:
		return false
	if absf((b1 - a1).cross(ua)) > 0.25 or absf((b2 - a1).cross(ua)) > 0.25:
		return false
	var p1 := (b1 - a1).dot(ua)
	var p2 := (b2 - a1).dot(ua)
	var overlap := minf(la, maxf(p1, p2)) - maxf(0.0, minf(p1, p2))
	return overlap > 0.5


static func _pt_seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
	return p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b))


static func _point_to_polyline_dist(p: Vector2, pts: Array[Vector2]) -> float:
	var best := INF
	for i in range(pts.size() - 1):
		best = minf(best, _pt_seg_dist(p, pts[i], pts[i + 1]))
	return best
