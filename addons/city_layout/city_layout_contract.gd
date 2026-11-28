extends RefCounted
## Frozen Schema v1 contract, canonical builders/validators, and RoadCorridor adapter
## for the reusable City Layout module (`res://addons/city_layout/`).

const RoadNetwork = preload("res://addons/road_corridor/road_network.gd")

const SCHEMA_VERSION := 1
const SCHEMA_ID := "city_layout.v1"
const AXES := "local metres; X east, Z south, Y up"

const ROAD_CLASS_BACKBONE := "backbone"
const ROAD_CLASS_ARTERIAL := "arterial"
const ROAD_CLASS_COLLECTOR := "collector"
const ROAD_CLASS_LOCAL := "local"

const ROAD_CLASSES := [
	ROAD_CLASS_BACKBONE,
	ROAD_CLASS_ARTERIAL,
	ROAD_CLASS_COLLECTOR,
	ROAD_CLASS_LOCAL,
]

## Frozen road class specifications: width (m), design speed (m/s), lane offset (m),
## junction trim (m), default max grade (rise/run), and hierarchy priority (0 = highest).
const ROAD_CLASS_SPECS := {
	ROAD_CLASS_BACKBONE: {
		"width_m": 14.0,
		"speed_mps": 18.0,
		"lane_offset_m": 2.8,
		"junction_trim_m": 6.5,
		"default_max_grade": 0.08,
		"priority": 0,
	},
	ROAD_CLASS_ARTERIAL: {
		"width_m": 12.0,
		"speed_mps": 13.9,
		"lane_offset_m": 2.4,
		"junction_trim_m": 6.0,
		"default_max_grade": 0.09,
		"priority": 1,
	},
	ROAD_CLASS_COLLECTOR: {
		"width_m": 10.5,
		"speed_mps": 11.1,
		"lane_offset_m": 2.15,
		"junction_trim_m": 5.5,
		"default_max_grade": 0.11,
		"priority": 2,
	},
	ROAD_CLASS_LOCAL: {
		"width_m": 8.0,
		"speed_mps": 8.3,
		"lane_offset_m": 1.8,
		"junction_trim_m": 4.5,
		"default_max_grade": 0.12,
		"priority": 3,
	},
}

const PATTERN_GRID := "grid"
const PATTERN_COASTAL_GRID := "coastal_grid"
const PATTERN_ORGANIC := "organic"
const PATTERN_RADIAL := "radial"

const PATTERNS := [
	PATTERN_GRID,
	PATTERN_COASTAL_GRID,
	PATTERN_ORGANIC,
	PATTERN_RADIAL,
]

const WATER_LAND := 0
const WATER_OCEAN := 1
const WATER_LAKE := 2
const WATER_RIVER := 3
const WATER_SEASONAL := 4

const WATER_CODES := {
	WATER_LAND: "land",
	WATER_OCEAN: "ocean",
	WATER_LAKE: "lake",
	WATER_RIVER: "river",
	WATER_SEASONAL: "seasonal",
}

const BLOCK_MODE_DIRECT_RECT := "direct_rect"
const BLOCK_MODE_FRONTAGE_STRIPS := "frontage_strips"

const COORD_EPSILON_M := 1e-4
const MIN_INTERIOR_ANGLE_DEG := 28.0
const ROAD_CORRIDOR_JUNCTION_TRIM_M := 5.5


static func is_valid_road_class(road_class: String) -> bool:
	return ROAD_CLASS_SPECS.has(road_class)


static func get_road_spec(road_class: String) -> Dictionary:
	if ROAD_CLASS_SPECS.has(road_class):
		return ROAD_CLASS_SPECS[road_class]
	return ROAD_CLASS_SPECS[ROAD_CLASS_LOCAL]


static func to_vec2(value: Variant) -> Vector2:
	if value is Vector2:
		return value
	if value is Vector2i:
		return Vector2(value.x, value.y)
	if value is Array and value.size() >= 2:
		return Vector2(float(value[0]), float(value[1]))
	if value is PackedFloat32Array and value.size() >= 2:
		return Vector2(value[0], value[1])
	if value is PackedFloat64Array and value.size() >= 2:
		return Vector2(float(value[0]), float(value[1]))
	if value is Dictionary:
		if value.has("xz_m"):
			return to_vec2(value["xz_m"])
		if value.has("position_xz_m"):
			return to_vec2(value["position_xz_m"])
		if value.has("x") and value.has("z"):
			return Vector2(float(value["x"]), float(value["z"]))
		if value.has("x") and value.has("y"):
			return Vector2(float(value["x"]), float(value["y"]))
	return Vector2.ZERO


static func to_rect2(value: Variant) -> Rect2:
	if value is Rect2:
		return value
	if value is Array and value.size() >= 4:
		return Rect2(float(value[0]), float(value[1]), float(value[2]), float(value[3]))
	if value is Dictionary:
		if value.has("bounds_xz_m"):
			return to_rect2(value["bounds_xz_m"])
		if value.has("x") and value.has("z") and value.has("w") and value.has("h"):
			return Rect2(float(value["x"]), float(value["z"]), float(value["w"]), float(value["h"]))
	return Rect2()


static func xz_pair(xz: Vector2) -> Array:
	return [xz.x, xz.y]


static func rect_array(rect: Rect2) -> Array:
	return [rect.position.x, rect.position.y, rect.size.x, rect.size.y]


static func make_node(
		id: String,
		xz: Vector2,
		elevation_m: float = 0.0,
		degree: int = 0,
		is_backbone: bool = false,
		attachment_id: String = "",
		district_id: String = "",
		needs_local_data: Array = []
) -> Dictionary:
	return {
		"id": id,
		"xz_m": [xz.x, xz.y],
		"elevation_m": elevation_m,
		"degree": degree,
		"is_junction": degree >= 3,
		"is_backbone": is_backbone,
		"attachment_id": attachment_id,
		"district_id": district_id,
		"needs_local_data": _unique_strings(needs_local_data),
	}


static func make_edge(
		id: String,
		u_id: String,
		v_id: String,
		road_class: String,
		u_xz: Vector2,
		v_xz: Vector2,
		max_grade: float = 0.0,
		min_elevation_m: float = 0.0,
		is_backbone: bool = false,
		backbone_link_id: String = "",
		district_id: String = "",
		pattern: String = "",
		needs_local_data: Array = [],
		points_xz_m: Array = []
) -> Dictionary:
	var spec := get_road_spec(road_class)
	var pts: Array = []
	if points_xz_m.size() >= 2:
		for p in points_xz_m:
			var pv := to_vec2(p)
			pts.append([pv.x, pv.y])
	else:
		pts = [[u_xz.x, u_xz.y], [v_xz.x, v_xz.y]]
	var length_m := 0.0
	for i in range(pts.size() - 1):
		length_m += to_vec2(pts[i]).distance_to(to_vec2(pts[i + 1]))
	return {
		"id": id,
		"from_node_id": u_id,
		"to_node_id": v_id,
		"road_class": road_class if is_valid_road_class(road_class) else ROAD_CLASS_LOCAL,
		"width_m": float(spec["width_m"]),
		"speed_mps": float(spec["speed_mps"]),
		"length_m": length_m,
		"max_grade": max_grade,
		"min_elevation_m": min_elevation_m,
		"is_backbone": is_backbone,
		"backbone_link_id": backbone_link_id,
		"district_id": district_id,
		"pattern": pattern,
		"needs_local_data": _unique_strings(needs_local_data),
		"points_xz_m": pts,
	}


static func make_block(
		id: String,
		polygon_xz: Array,
		area_m2: float,
		perimeter_m: float,
		centroid_xz: Vector2,
		frontage_edge_ids: Array,
		node_ids: Array,
		district_id: String = "",
		city_blocks_mode: String = BLOCK_MODE_DIRECT_RECT,
		city_blocks_input: Dictionary = {},
		needs_local_data: Array = []
) -> Dictionary:
	var poly_pairs: Array = []
	for p in polygon_xz:
		var pv := to_vec2(p)
		poly_pairs.append([pv.x, pv.y])
	return {
		"id": id,
		"polygon_xz_m": poly_pairs,
		"area_m2": area_m2,
		"perimeter_m": perimeter_m,
		"centroid_xz_m": [centroid_xz.x, centroid_xz.y],
		"frontage_edge_ids": _unique_strings(frontage_edge_ids),
		"node_ids": _string_array(node_ids),
		"district_id": district_id,
		"city_blocks_mode": city_blocks_mode,
		"city_blocks_input": city_blocks_input.duplicate(true),
		"needs_local_data": _unique_strings(needs_local_data),
	}


static func make_layout(
		seed_value: int,
		district_id: String,
		bounds: Rect2,
		nodes: Array,
		edges: Array,
		blocks: Array = [],
		terrain_provenance: Dictionary = {},
		control_map_summary: Dictionary = {},
		stats: Dictionary = {},
		validation: Dictionary = {}
) -> Dictionary:
	return {
		"schema_version": SCHEMA_VERSION,
		"schema_id": SCHEMA_ID,
		"axes": AXES,
		"seed": seed_value,
		"district_id": district_id,
		"bounds_xz_m": rect_array(bounds),
		"road_class_specs": ROAD_CLASS_SPECS.duplicate(true),
		"terrain_provenance": terrain_provenance.duplicate(true),
		"control_map": control_map_summary.duplicate(true),
		"nodes": nodes,
		"edges": edges,
		"blocks": blocks,
		"stats": stats.duplicate(true),
		"validation": validation.duplicate(true),
	}


static func validate_layout(layout: Dictionary) -> Dictionary:
	var errors: Array[String] = []
	var warnings: Array[String] = []

	if int(layout.get("schema_version", -1)) != SCHEMA_VERSION:
		errors.append("schema_version must equal %d" % SCHEMA_VERSION)
	if not (layout.get("nodes") is Array):
		errors.append("missing nodes array")
	if not (layout.get("edges") is Array):
		errors.append("missing edges array")
	if not (layout.get("blocks") is Array):
		warnings.append("missing blocks array")
	if not errors.is_empty():
		return {"ok": false, "errors": errors, "warnings": warnings}

	var nodes: Array = layout["nodes"]
	var edges: Array = layout["edges"]
	var node_map: Dictionary = {}
	for i in range(nodes.size()):
		var n: Variant = nodes[i]
		if not (n is Dictionary):
			errors.append("node[%d] is not a Dictionary" % i)
			continue
		var nid := str(n.get("id", ""))
		if nid.is_empty():
			errors.append("node[%d] has empty id" % i)
			continue
		if node_map.has(nid):
			errors.append("duplicate node id: %s" % nid)
			continue
		var xz_raw: Variant = n.get("xz_m", null)
		if not (xz_raw is Array) or xz_raw.size() < 2:
			errors.append("node %s missing valid xz_m [x, z]" % nid)
			continue
		var xz := to_vec2(xz_raw)
		if not (is_finite(xz.x) and is_finite(xz.y)):
			errors.append("node %s has non-finite coordinates" % nid)
			continue
		node_map[nid] = n

	var edge_ids: Dictionary = {}
	for i in range(edges.size()):
		var e: Variant = edges[i]
		if not (e is Dictionary):
			errors.append("edge[%d] is not a Dictionary" % i)
			continue
		var eid := str(e.get("id", ""))
		if eid.is_empty():
			errors.append("edge[%d] has empty id" % i)
			continue
		if edge_ids.has(eid):
			errors.append("duplicate edge id: %s" % eid)
			continue
		edge_ids[eid] = true
		var u_id := str(e.get("from_node_id", e.get("u", "")))
		var v_id := str(e.get("to_node_id", e.get("v", "")))
		if not node_map.has(u_id) or not node_map.has(v_id):
			errors.append("edge %s references missing node (%s -> %s)" % [eid, u_id, v_id])
		elif u_id == v_id:
			errors.append("edge %s is a self-loop on %s" % [eid, u_id])
		var rc := str(e.get("road_class", ""))
		if not is_valid_road_class(rc):
			errors.append("edge %s has invalid road_class '%s'" % [eid, rc])
		if float(e.get("width_m", 0.0)) <= 0.0:
			errors.append("edge %s must have width_m > 0" % eid)
		if float(e.get("speed_mps", 0.0)) <= 0.0:
			errors.append("edge %s must have speed_mps > 0" % eid)
		if float(e.get("length_m", 0.0)) <= 0.0:
			errors.append("edge %s must have length_m > 0" % eid)

	var blocks: Variant = layout.get("blocks", [])
	if blocks is Array:
		var block_ids: Dictionary = {}
		for i in range(blocks.size()):
			var b: Variant = blocks[i]
			if not (b is Dictionary):
				errors.append("block[%d] is not a Dictionary" % i)
				continue
			var bid := str(b.get("id", ""))
			if bid.is_empty():
				errors.append("block[%d] has empty id" % i)
				continue
			if block_ids.has(bid):
				errors.append("duplicate block id: %s" % bid)
				continue
			block_ids[bid] = true
			var poly: Variant = b.get("polygon_xz_m", [])
			if not (poly is Array) or poly.size() < 3:
				errors.append("block %s polygon_xz_m must have >= 3 vertices" % bid)
			var fids: Variant = b.get("frontage_edge_ids", [])
			if fids is Array:
				for fid in fids:
					if not edge_ids.has(str(fid)):
						errors.append("block %s references missing frontage edge %s" % [bid, str(fid)])

	return {"ok": errors.is_empty(), "errors": errors, "warnings": warnings}


## Adapts a Schema v1 layout dictionary (or graph dictionary) into a built RoadNetwork Node3D.
## `height_at` is a Callable taking `Vector2(x, z)` -> `float` elevation in metres.
static func build_road_corridor_network(layout_dict: Dictionary, height_at: Callable) -> Node3D:
	var net := RoadNetwork.new()
	var nodes: Array = layout_dict.get("nodes", [])
	var edges: Array = layout_dict.get("edges", [])
	var has_sampler := height_at.is_valid()

	var node_positions: Dictionary = {}
	for n_var in nodes:
		if not (n_var is Dictionary):
			continue
		var n: Dictionary = n_var
		var id_str := str(n.get("id", ""))
		if id_str.is_empty():
			continue
		var id_sn := StringName(id_str)
		var xz := to_vec2(n)
		var y := float(height_at.call(xz)) if has_sampler else float(n.get("elevation_m", 0.0))
		var pos := Vector3(xz.x, y, xz.y)
		node_positions[id_sn] = pos
		net.add_junction(id_sn, pos)

	var min_edge_len := INF
	for e_var in edges:
		if not (e_var is Dictionary):
			continue
		var e: Dictionary = e_var
		var u_sn := StringName(str(e.get("from_node_id", e.get("u", ""))))
		var v_sn := StringName(str(e.get("to_node_id", e.get("v", ""))))
		if not node_positions.has(u_sn) or not node_positions.has(v_sn) or u_sn == v_sn:
			continue
		var p0: Vector3 = node_positions[u_sn]
		var p1: Vector3 = node_positions[v_sn]
		var seg_len := Vector2(p0.x, p0.z).distance_to(Vector2(p1.x, p1.z))
		if seg_len > 0.0:
			min_edge_len = minf(min_edge_len, seg_len)

	if is_finite(min_edge_len) and min_edge_len <= net.junction_trim * 2.0 + 0.25:
		net.junction_trim = maxf(0.5, min_edge_len * 0.4)

	for e_var in edges:
		if not (e_var is Dictionary):
			continue
		var e: Dictionary = e_var
		var eid_str := str(e.get("id", ""))
		var u_sn := StringName(str(e.get("from_node_id", e.get("u", ""))))
		var v_sn := StringName(str(e.get("to_node_id", e.get("v", ""))))
		if eid_str.is_empty() or not node_positions.has(u_sn) or not node_positions.has(v_sn) or u_sn == v_sn:
			continue

		var curve := Curve3D.new()
		curve.bake_interval = 2.0
		var start_pos: Vector3 = node_positions[u_sn]
		var end_pos: Vector3 = node_positions[v_sn]
		curve.add_point(start_pos)

		var pts: Variant = e.get("points_xz_m", [])
		if pts is Array and pts.size() > 2:
			for idx in range(1, pts.size() - 1):
				var mid_xz := to_vec2(pts[idx])
				var mid_y := float(height_at.call(mid_xz)) if has_sampler else lerpf(start_pos.y, end_pos.y, float(idx) / float(pts.size() - 1))
				curve.add_point(Vector3(mid_xz.x, mid_y, mid_xz.y))

		curve.add_point(end_pos)

		var rc := str(e.get("road_class", ROAD_CLASS_LOCAL))
		var spec := get_road_spec(rc)
		var speed_mps := float(e.get("speed_mps", spec["speed_mps"]))
		if speed_mps <= 0.0:
			speed_mps = float(spec["speed_mps"])
		net.add_segment(StringName(eid_str), u_sn, v_sn, curve, speed_mps)

	net.build()
	return net


static func _unique_strings(items: Array) -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	for item in items:
		var s := str(item)
		if not s.is_empty() and not seen.has(s):
			seen[s] = true
			out.append(s)
	return out


static func _string_array(items: Array) -> Array:
	var out: Array = []
	for item in items:
		out.append(str(item))
	return out
