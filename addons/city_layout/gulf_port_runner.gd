extends RefCounted
## End-to-end Gulf Port city layout runner combining TerrainConstraints,
## CityGraphGenerator, BlockExtractor, CityLayoutContract, CityBlocks, and RoadCorridor.

const Contract = preload("res://addons/city_layout/city_layout_contract.gd")
const TerrainConstraints = preload("res://addons/city_layout/terrain_constraints.gd")
const CityGraphGenerator = preload("res://addons/city_layout/city_graph_generator.gd")
const TerrainCityGrower = preload("res://addons/city_layout/terrain_city_grower.gd")
const BlockExtractor = preload("res://addons/city_layout/block_extractor.gd")
const BlockLayout = preload("res://addons/city_blocks/block_layout.gd")

const DEFAULT_SEED := 88807732
const DEFAULT_TERRAIN_FOLDER := TerrainConstraints.DEFAULT_TERRAIN_FOLDER
const DEFAULT_EXPORT_PATH := "res://exports/gulf_port_layout_88807732.json"


static func generate_gulf_port(seed_value: int = DEFAULT_SEED, overrides: Dictionary = {}) -> Dictionary:
	var t_start := Time.get_ticks_usec()
	var terrain_folder := str(overrides.get("terrain_folder", DEFAULT_TERRAIN_FOLDER))
	var tc := TerrainConstraints.new()
	var load_err := tc.load_data(terrain_folder, overrides)
	if load_err != OK:
		return {
			"schema_version": Contract.SCHEMA_VERSION,
			"schema_id": Contract.SCHEMA_ID,
			"seed": seed_value,
			"error": "Failed to load terrain data: %s" % tc.terrain.load_error,
			"validation": {"ok": false, "errors": [tc.terrain.load_error]},
		}

	var cm_dict := tc.control_map.to_dict()
	var gen_config := {
		"seed": seed_value,
		"control_map": cm_dict,
		"backbone_segments": tc.control_map.backbone_segments,
		"backbone_attachments": tc.control_map.backbone_attachments,
		"density_scale": tc.control_map.density_scale,
		"pattern_override": tc.control_map.pattern_override,
		"max_grade_override": tc.control_map.max_grade_override,
		"max_nodes": int(overrides.get("max_nodes", roundi(1750.0 * clampf(0.6 + 0.4 * tc.control_map.density_scale, 0.5, 1.5)))),
		"max_edges": int(overrides.get("max_edges", roundi(2400.0 * clampf(0.6 + 0.4 * tc.control_map.density_scale, 0.5, 1.5)))),
		"max_depth": overrides.get("max_depth", {"arterial": 26, "collector": 9, "local": 5}),
	}
	if overrides.has("segment_lengths"):
		gen_config["segment_lengths"] = overrides["segment_lengths"]
	if overrides.has("branch_probability"):
		gen_config["branch_probability"] = overrides["branch_probability"]

	var graph: Dictionary
	if str(overrides.get("generator", "terrain_city_grower")) == "legacy":
		graph = CityGraphGenerator.generate(gen_config, tc)
	else:
		graph = TerrainCityGrower.grow_district(gen_config, tc)
		graph["validation"] = CityGraphGenerator.validate_graph(graph, graph.get("backbone_attachments", []))
	var raw_nodes: Array = graph.get("nodes", [])
	var raw_edges: Array = graph.get("edges", [])

	var nodes := _enrich_nodes(raw_nodes, raw_edges, tc)
	var edges := _enrich_edges(raw_edges)
	var blocks := BlockExtractor.extract_blocks(nodes, edges, tc)

	var attachments := _resolve_backbone_attachments(tc.control_map.backbone_attachments, nodes)
	var graph_val: Dictionary = graph.get("validation", {"ok": true, "errors": []})
	var block_val := BlockExtractor.validate_blocks(blocks)

	var direct_rect_count := 0
	var frontage_strips_count := 0
	var total_block_area_m2 := 0.0
	for blk in blocks:
		total_block_area_m2 += float(blk.get("area_m2", 0.0))
		if str(blk.get("city_blocks_mode", "")) == Contract.BLOCK_MODE_DIRECT_RECT:
			direct_rect_count += 1
		else:
			frontage_strips_count += 1

	var total_road_length_m := 0.0
	var edges_by_class := {
		Contract.ROAD_CLASS_BACKBONE: 0,
		Contract.ROAD_CLASS_ARTERIAL: 0,
		Contract.ROAD_CLASS_COLLECTOR: 0,
		Contract.ROAD_CLASS_LOCAL: 0,
	}
	for e in edges:
		total_road_length_m += float(e.get("length_m", 0.0))
		var rc := str(e.get("road_class", Contract.ROAD_CLASS_LOCAL))
		edges_by_class[rc] = int(edges_by_class.get(rc, 0)) + 1

	var junction_count := 0
	for n in nodes:
		if bool(n.get("is_junction", false)):
			junction_count += 1

	var generation_ms := (Time.get_ticks_usec() - t_start) / 1000.0
	var graph_stats: Dictionary = graph.get("stats", {})
	var stats := {
		"node_count": nodes.size(),
		"junction_count": junction_count,
		"edge_count": edges.size(),
		"edges_by_class": edges_by_class,
		"block_count": blocks.size(),
		"direct_rect_count": direct_rect_count,
		"frontage_strips_count": frontage_strips_count,
		"total_road_length_m": total_road_length_m,
		"total_block_area_m2": total_block_area_m2,
		"generation_ms": generation_ms,
		"rejected_counts": graph_stats.get("rejected_counts", {}),
	}

	var terrain_source := tc.terrain.terrain_source_metadata()
	var layout := Contract.make_layout(
		seed_value,
		"gulf_port",
		tc.control_map.district_bounds_xz_m,
		nodes,
		edges,
		blocks,
		terrain_source,
		cm_dict,
		stats,
		{}
	)
	layout["settlement_id"] = tc.control_map.settlement_id
	layout["settlement_name"] = tc.control_map.settlement_name
	layout["generation_ms"] = generation_ms
	layout["terrain_source"] = terrain_source
	layout["backbone_attachments"] = attachments
	layout["backbone_polylines"] = tc.control_map.backbone_polylines.duplicate(true)

	var layout_val := Contract.validate_layout(layout)
	var combined_errors: Array[String] = []
	for err_msg in graph_val.get("errors", []):
		combined_errors.append("graph: %s" % str(err_msg))
	for err_msg in block_val.get("errors", []):
		combined_errors.append("blocks: %s" % str(err_msg))
	for err_msg in layout_val.get("errors", []):
		combined_errors.append("layout: %s" % str(err_msg))

	layout["validation"] = {
		"ok": bool(graph_val.get("ok", false)) and bool(block_val.get("ok", false)) and bool(layout_val.get("ok", false)),
		"graph_ok": bool(graph_val.get("ok", false)),
		"blocks_ok": bool(block_val.get("ok", false)),
		"layout_ok": bool(layout_val.get("ok", false)),
		"errors": combined_errors,
		"warnings": layout_val.get("warnings", []),
	}
	return layout


static func export_json(layout: Dictionary, path: String = DEFAULT_EXPORT_PATH) -> Error:
	var global_path := ProjectSettings.globalize_path(path) if path.begins_with("res://") or path.begins_with("user://") else path
	var dir_path := global_path.get_base_dir()
	if not dir_path.is_empty():
		DirAccess.make_dir_recursive_absolute(dir_path)
	var file := FileAccess.open(global_path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(layout, "\t"))
	file.close()
	return OK


static func verify_downstream_compatibility(layout: Dictionary, height_at: Callable) -> Dictionary:
	var errors: Array[String] = []
	var road_net: Node3D = Contract.build_road_corridor_network(layout, height_at)
	if road_net == null:
		errors.append("RoadCorridor build_road_corridor_network returned null")
	else:
		var seg_count: int = road_net.get("segments").size() if road_net.get("segments") is Dictionary else 0
		var junc_count: int = road_net.get("junctions").size() if road_net.get("junctions") is Dictionary else 0
		if seg_count != (layout.get("edges", []) as Array).size():
			errors.append("RoadCorridor segment count %d != layout edge count %d" % [seg_count, (layout.get("edges", []) as Array).size()])
		if junc_count != (layout.get("nodes", []) as Array).size():
			errors.append("RoadCorridor junction count %d != layout node count %d" % [junc_count, (layout.get("nodes", []) as Array).size()])
		road_net.free()

	var total_lots := 0
	var subdivided_blocks := 0
	var seed_val := int(layout.get("seed", DEFAULT_SEED))
	var blocks: Array = layout.get("blocks", [])
	for i in range(blocks.size()):
		var blk: Dictionary = blocks[i]
		var cb_in: Dictionary = blk.get("city_blocks_input", {})
		var env_arr: Array = cb_in.get("envelope_xz_m", [])
		if env_arr.size() != 4 or float(env_arr[2]) <= 0.0 or float(env_arr[3]) <= 0.0:
			errors.append("Block %s invalid envelope_xz_m" % str(blk.get("id", "")))
			continue
		var env := Rect2(float(env_arr[0]), float(env_arr[1]), float(env_arr[2]), float(env_arr[3]))
		var wr: Array = cb_in.get("width_range_m", [14.0, 28.0])
		var width_range := Vector2(float(wr[0]), float(wr[1]))
		var max_drop := float(cb_in.get("max_foundation_drop_m", 2.4))
		var lots := BlockLayout.subdivide(
			StringName(str(blk.get("id", ""))),
			env,
			bool(cb_in.get("frontage_along_x", true)),
			seed_val + i,
			width_range,
			height_at,
			[],
			max_drop
		)
		subdivided_blocks += 1
		total_lots += lots.size()

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"subdivided_blocks": subdivided_blocks,
		"total_lots": total_lots,
	}


static func _enrich_nodes(raw_nodes: Array, raw_edges: Array, tc: TerrainConstraints) -> Array[Dictionary]:
	var incident_tags := {}
	for e_var in raw_edges:
		if not (e_var is Dictionary):
			continue
		var e: Dictionary = e_var
		var u_id := str(e.get("from_node_id", ""))
		var v_id := str(e.get("to_node_id", ""))
		var tags: Array = e.get("needs_local_data", [])
		for nid in [u_id, v_id]:
			if nid.is_empty():
				continue
			if not incident_tags.has(nid):
				incident_tags[nid] = {}
			for t in tags:
				incident_tags[nid][str(t)] = true

	var out: Array[Dictionary] = []
	for n_var in raw_nodes:
		if not (n_var is Dictionary):
			continue
		var n: Dictionary = (n_var as Dictionary).duplicate(true)
		var nid := str(n.get("id", ""))
		var xz := Contract.to_vec2(n)
		var tag_set: Dictionary = incident_tags.get(nid, {}).duplicate()
		for t in n.get("needs_local_data", []):
			tag_set[str(t)] = true
		if tag_set.is_empty():
			var pt_scr := tc.screen_point(xz, "local")
			for t in pt_scr.get("needs_local_data", []):
				tag_set[str(t)] = true
		var sorted_tags := PackedStringArray()
		for k in tag_set.keys():
			sorted_tags.append(str(k))
		sorted_tags.sort()
		n["needs_local_data"] = Array(sorted_tags)
		n["backbone_attachment_id"] = str(n.get("attachment_id", ""))
		out.append(n)
	return out


static func _enrich_edges(raw_edges: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e_var in raw_edges:
		if not (e_var is Dictionary):
			continue
		var e: Dictionary = (e_var as Dictionary).duplicate(true)
		e["max_screened_grade"] = float(e.get("max_grade", 0.0))
		e["min_screened_elevation_m"] = float(e.get("min_elevation_m", 0.0))
		out.append(e)
	return out


static func _resolve_backbone_attachments(authored_atts: Array[Dictionary], nodes: Array[Dictionary]) -> Array[Dictionary]:
	var node_by_att := {}
	for n in nodes:
		var aid := str(n.get("attachment_id", ""))
		if not aid.is_empty():
			node_by_att[aid] = n
	var out: Array[Dictionary] = []
	for att in authored_atts:
		var item := att.duplicate(true)
		var aid := str(item.get("attachment_id", ""))
		if node_by_att.has(aid):
			var n: Dictionary = node_by_att[aid]
			item["node_id"] = str(n.get("id", ""))
			item["elevation_m"] = float(n.get("elevation_m", item.get("elevation_m", 0.0)))
		out.append(item)
	return out
