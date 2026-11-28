extends RefCounted
## Terrain & ControlMap constraint layer for Gulf Port city layout generation.
## Strictly separates factual 1 km regional screening data (TerrainData) from
## authored planning zones, exclusions, and backbone attachments (ControlMap).

const DEFAULT_TERRAIN_FOLDER := "res://terrain-v4-88807732-ff07e9a6"
const GULF_PORT_SETTLEMENT_ID := "port_104_156"
const GULF_PORT_SETTLEMENT_NAME := "Gulf Port"
const GULF_PORT_BOUNDS := Rect2(-64500.0, 24000.0, 12000.0, 12500.0)

const WATER_LAND := 0
const WATER_OCEAN := 1
const WATER_LAKE := 2
const WATER_RIVER := 3
const WATER_SEASONAL := 4

const WATER_NAMES := {
	WATER_LAND: "land",
	WATER_OCEAN: "ocean",
	WATER_LAKE: "lake",
	WATER_RIVER: "river",
	WATER_SEASONAL: "seasonal",
}

const DEFAULT_MAX_GRADE_BY_CLASS := {
	"backbone": 0.08,
	"arterial": 0.09,
	"collector": 0.11,
	"local": 0.13,
}

const SAMPLE_STEP_M := 25.0
const SHORELINE_SURVEY_RADIUS_M := 1500.0
const RIVERBANK_SURVEY_RADIUS_M := 1500.0
const MONSOON_SURVEY_RADIUS_M := 1500.0
const SHORELINE_ELEVATION_THRESHOLD_M := 2.5
const MONSOON_ELEVATION_THRESHOLD_M := 4.0

const FINE_LOCAL_DATA_TAGS := [
	"coarse_1km_terrain_screening_only",
	"road_corridor_fine_grading_required",
	"shoreline_fine_dem_required",
	"riverbank_bridge_survey_required",
	"monsoon_drainage_survey_required",
]


class TerrainData extends RefCounted:
	var folder: String = DEFAULT_TERRAIN_FOLDER
	var seed: int = 0
	var size: Vector2i = Vector2i.ZERO
	var step: Vector2 = Vector2(1000.0, 1000.0)
	var bounds: Rect2 = Rect2()
	var heights: PackedFloat32Array = PackedFloat32Array()
	var water_dry: PackedByteArray = PackedByteArray()
	var water_monsoon: PackedByteArray = PackedByteArray()
	var lake_stages: Dictionary = {}
	var metadata: Dictionary = {}
	var backbone_nodes: Dictionary = {}
	var backbone_links: Array = []
	var settlements: Array = []
	var loaded: bool = false
	var load_error: String = ""

	func load_from_folder(terrain_folder: String = DEFAULT_TERRAIN_FOLDER) -> Error:
		folder = terrain_folder
		loaded = false
		load_error = ""
		metadata = _read_json(folder.path_join("terrain.json"))
		var water_meta := _read_json(folder.path_join("exploration-water.json"))
		var backbone := _read_json(folder.path_join("backbone-proposal.json"))
		var settlement_net := _read_json(folder.path_join("settlement-network.json"))
		if metadata.is_empty() or water_meta.is_empty() or backbone.is_empty():
			load_error = "missing_json_metadata"
			return ERR_FILE_NOT_FOUND

		var elev_img := _load_image("elevation-m.exr")
		var dry_img := _load_image("water-dry.png")
		var mon_img := _load_image("water-monsoon.png")
		if elev_img == null or dry_img == null or mon_img == null:
			load_error = "missing_raster_image"
			return ERR_FILE_NOT_FOUND

		size = elev_img.get_size()
		if size.x < 2 or size.y < 2 or dry_img.get_size() != size or mon_img.get_size() != size:
			load_error = "raster_size_mismatch"
			return ERR_INVALID_DATA

		var raster_px: Array = metadata.get("raster_size_px", [])
		if raster_px.size() != 2 or Vector2i(int(raster_px[0]), int(raster_px[1])) != size:
			load_error = "terrain_json_size_mismatch"
			return ERR_INVALID_DATA

		var settings: Dictionary = metadata.get("settings", {})
		seed = int(settings.get("seed", 0))
		var spacing: Array = metadata.get("sample_spacing_m", [1000.0, 1000.0])
		step = Vector2(float(spacing[0]), float(spacing[1]))
		var nw: Array = metadata.get("northwest_sample_xz_m", [0.0, 0.0])
		bounds = Rect2(Vector2(float(nw[0]), float(nw[1])), Vector2(size - Vector2i.ONE) * step)

		elev_img.convert(Image.FORMAT_RF)
		dry_img.convert(Image.FORMAT_L8)
		mon_img.convert(Image.FORMAT_L8)
		heights = elev_img.get_data().to_float32_array()
		water_dry = dry_img.get_data()
		water_monsoon = mon_img.get_data()
		if heights.size() != size.x * size.y or water_dry.size() != size.x * size.y or water_monsoon.size() != size.x * size.y:
			load_error = "raster_buffer_length_mismatch"
			return ERR_INVALID_DATA

		lake_stages = water_meta.get("lake_stages_m", {})
		backbone_nodes = backbone.get("nodes", {})
		backbone_links = backbone.get("links", [])
		settlements = settlement_net.get("settlements", [])
		loaded = true
		return OK

	func _load_image(filename: String) -> Image:
		var res_path := folder.path_join(filename)
		var global_path := ProjectSettings.globalize_path(res_path)
		var img := Image.load_from_file(global_path)
		if img == null or img.is_empty():
			img = Image.load_from_file(res_path)
		if img == null or img.is_empty():
			return null
		return img

	func _read_json(res_path: String) -> Dictionary:
		var file := FileAccess.open(res_path, FileAccess.READ)
		if file == null:
			file = FileAccess.open(ProjectSettings.globalize_path(res_path), FileAccess.READ)
		if file == null:
			return {}
		var parsed: Variant = JSON.parse_string(file.get_as_text())
		return parsed if parsed is Dictionary else {}

	func cell_index(cell: Vector2i) -> int:
		return cell.y * size.x + cell.x

	func has_point(xz: Vector2) -> bool:
		return xz.x >= bounds.position.x and xz.x <= bounds.end.x and xz.y >= bounds.position.y and xz.y <= bounds.end.y

	func height_at(xz: Vector2) -> float:
		if not loaded:
			return 0.0
		var sample := ((xz - bounds.position) / step).clamp(Vector2.ZERO, Vector2(size - Vector2i.ONE))
		var cell := Vector2i(sample.floor()).min(size - Vector2i(2, 2))
		var fraction := sample - Vector2(cell)
		var a := cell_index(cell)
		var b := a + size.x
		# Triangle-matched interpolation matching regional terrain surface diagonal.
		if fraction.x + fraction.y <= 1.0:
			return heights[a] + (heights[a + 1] - heights[a]) * fraction.x + (heights[b] - heights[a]) * fraction.y
		return heights[b + 1] + (heights[b] - heights[b + 1]) * (1.0 - fraction.x) + (heights[a + 1] - heights[b + 1]) * (1.0 - fraction.y)

	func slope_vector_at(xz: Vector2, delta_m: float = 25.0) -> Vector2:
		if not loaded:
			return Vector2.ZERO
		var x_lo := maxf(bounds.position.x, xz.x - delta_m)
		var x_hi := minf(bounds.end.x, xz.x + delta_m)
		var z_lo := maxf(bounds.position.y, xz.y - delta_m)
		var z_hi := minf(bounds.end.y, xz.y + delta_m)
		var dx := maxf(0.01, x_hi - x_lo)
		var dz := maxf(0.01, z_hi - z_lo)
		var east_grade := (height_at(Vector2(x_hi, xz.y)) - height_at(Vector2(x_lo, xz.y))) / dx
		var south_grade := (height_at(Vector2(xz.x, z_hi)) - height_at(Vector2(xz.x, z_lo))) / dz
		return Vector2(east_grade, south_grade)

	func grade_at(xz: Vector2, delta_m: float = 25.0) -> float:
		return slope_vector_at(xz, delta_m).length()

	func nearest_cell(xz: Vector2) -> Vector2i:
		return Vector2i(((xz - bounds.position) / step).round()).clamp(Vector2i.ZERO, size - Vector2i.ONE)

	func water_code_at(xz: Vector2, season: String = "dry") -> int:
		if not loaded:
			return WATER_LAND
		var idx := cell_index(nearest_cell(xz))
		return int(water_monsoon[idx]) if season == "monsoon" else int(water_dry[idx])

	func is_submerged(xz: Vector2, include_monsoon: bool = true) -> bool:
		if not loaded or not has_point(xz):
			return true
		var h := height_at(xz)
		if h <= 0.05:
			return true
		var idx := cell_index(nearest_cell(xz))
		var dry_code := int(water_dry[idx])
		if dry_code == WATER_OCEAN or dry_code == WATER_RIVER or dry_code == WATER_SEASONAL:
			return true
		if dry_code == WATER_LAKE and h <= float(lake_stages.get(str(idx), h)):
			return true
		if include_monsoon:
			var mon_code := int(water_monsoon[idx])
			if mon_code == WATER_OCEAN or mon_code == WATER_RIVER or mon_code == WATER_SEASONAL:
				return true
			if mon_code == WATER_LAKE and h <= float(lake_stages.get(str(idx), h)):
				return true
		return false

	func has_water_within(xz: Vector2, radius_m: float, water_codes: Array, season: String = "dry") -> bool:
		if not loaded:
			return false
		var center := nearest_cell(xz)
		var rx := ceili(radius_m / step.x) + 1
		var rz := ceili(radius_m / step.y) + 1
		var min_cx := maxi(0, center.x - rx)
		var max_cx := mini(size.x - 1, center.x + rx)
		var min_cz := maxi(0, center.y - rz)
		var max_cz := mini(size.y - 1, center.y + rz)
		var half_step := step * 0.5
		var r2 := radius_m * radius_m
		for cz in range(min_cz, max_cz + 1):
			for cx in range(min_cx, max_cx + 1):
				var idx := cz * size.x + cx
				var code := int(water_monsoon[idx]) if season == "monsoon" else int(water_dry[idx])
				if not (code in water_codes):
					continue
				var cell_pos := bounds.position + Vector2(float(cx), float(cz)) * step
				var dx := maxf(0.0, absf(xz.x - cell_pos.x) - half_step.x)
				var dz := maxf(0.0, absf(xz.y - cell_pos.y) - half_step.y)
				if dx * dx + dz * dz <= r2:
					return true
		return false

	func has_monsoon_water_within(xz: Vector2, radius_m: float) -> bool:
		return has_water_within(xz, radius_m, [WATER_OCEAN, WATER_LAKE, WATER_RIVER, WATER_SEASONAL], "monsoon")

	func terrain_source_metadata() -> Dictionary:
		var nw: Array = metadata.get("northwest_sample_xz_m", [-160000.0, -128000.0])
		var settings: Dictionary = metadata.get("settings", {})
		return {
			"folder": folder,
			"seed": seed,
			"generator_version": int(metadata.get("generator_version", 4)),
			"raster_size_px": [size.x, size.y],
			"sample_spacing_m": [step.x, step.y],
			"northwest_sample_xz_m": [float(nw[0]), float(nw[1])],
			"width_km": int(settings.get("width_km", 320)),
			"depth_km": int(settings.get("depth_km", 256)),
			"water_codes": metadata.get("water_codes", WATER_NAMES),
			"screening_only": true,
			"finer_local_data_required_for": FINE_LOCAL_DATA_TAGS.duplicate(),
		}


class ControlMap extends RefCounted:
	var settlement_id: String = GULF_PORT_SETTLEMENT_ID
	var settlement_name: String = GULF_PORT_SETTLEMENT_NAME
	var district_bounds_xz_m: Rect2 = GULF_PORT_BOUNDS
	var density_scale: float = 1.0
	var pattern_override: String = ""
	var max_grade_scale: float = 1.0
	var max_grade_override: float = -1.0
	var districts: Array[Dictionary] = []
	var exclusions: Array[Dictionary] = []
	var extra_exclusions: Array[Dictionary] = []
	var backbone_attachments: Array[Dictionary] = []
	var backbone_segments: Array[Dictionary] = []
	var backbone_polylines: Array[Dictionary] = []

	static func create_gulf_port(terrain: TerrainData, overrides: Dictionary = {}) -> ControlMap:
		var cm := ControlMap.new()
		cm.district_bounds_xz_m = GULF_PORT_BOUNDS
		cm.density_scale = clampf(float(overrides.get("density_scale", 1.0)), 0.25, 2.5)
		cm.pattern_override = str(overrides.get("pattern_override", "")).strip_edges()
		cm.max_grade_scale = clampf(float(overrides.get("max_grade_scale", 1.0)), 0.25, 3.0)
		cm.max_grade_override = float(overrides.get("max_grade_override", -1.0))

		cm.districts = [
			{
				"id": "port_downtown",
				"label": "Port Downtown",
				"authored_control_map": true,
				"pattern": "grid",
				"angle_deg": 0.0,
				"density": 1.0,
				"branch_probability": 0.90,
				"arterial_spacing_m": 620.0,
				"collector_spacing_m": 300.0,
				"local_spacing_m": 160.0,
				"bounds_xz_m": [-59500.0, 25000.0, 4500.0, 6500.0],
				"polygon_xz_m": _rect_to_poly(Rect2(-59500.0, 25000.0, 4500.0, 6500.0)),
				"anchor_xz_m": [-56000.0, 28000.0],
			},
			{
				"id": "harbor_quay",
				"label": "Harbor Quay",
				"authored_control_map": true,
				"pattern": "coastal_grid",
				"angle_deg": 6.0,
				"density": 0.90,
				"branch_probability": 0.85,
				"arterial_spacing_m": 650.0,
				"collector_spacing_m": 310.0,
				"local_spacing_m": 165.0,
				"bounds_xz_m": [-64500.0, 24000.0, 5000.0, 8500.0],
				"polygon_xz_m": _rect_to_poly(Rect2(-64500.0, 24000.0, 5000.0, 8500.0)),
				"anchor_xz_m": [-62000.0, 28000.0],
			},
			{
				"id": "corridor_midtown",
				"label": "Corridor Midtown",
				"authored_control_map": true,
				"pattern": "grid",
				"angle_deg": 0.0,
				"density": 0.80,
				"branch_probability": 0.80,
				"arterial_spacing_m": 660.0,
				"collector_spacing_m": 320.0,
				"local_spacing_m": 175.0,
				"bounds_xz_m": [-55000.0, 24000.0, 2500.0, 8000.0],
				"polygon_xz_m": [
					[-59500.0, 24000.0],
					[-52500.0, 24000.0],
					[-52500.0, 32000.0],
					[-55000.0, 32000.0],
					[-55000.0, 25000.0],
					[-59500.0, 25000.0],
				],
				"anchor_xz_m": [-54000.0, 28000.0],
			},
			{
				"id": "south_river_edge",
				"label": "South River Edge",
				"authored_control_map": true,
				"pattern": "organic",
				"angle_deg": -10.0,
				"density": 0.78,
				"branch_probability": 0.78,
				"arterial_spacing_m": 640.0,
				"collector_spacing_m": 300.0,
				"local_spacing_m": 170.0,
				"bounds_xz_m": [-64500.0, 31500.0, 12000.0, 5000.0],
				"polygon_xz_m": [
					[-64500.0, 32500.0],
					[-59500.0, 32500.0],
					[-59500.0, 31500.0],
					[-55000.0, 31500.0],
					[-55000.0, 32000.0],
					[-52500.0, 32000.0],
					[-52500.0, 36500.0],
					[-64500.0, 36500.0],
				],
				"anchor_xz_m": [-56000.0, 33000.0],
			},
		]

		cm.exclusions = [
			{
				"id": "harbor_container_apron",
				"label": "Harbor Container Apron",
				"authored_control_map": true,
				"kind": "industrial_apron",
				"polygon_xz_m": [
					[-62900.0, 28450.0],
					[-61500.0, 28450.0],
					[-61500.0, 29450.0],
					[-62900.0, 29450.0],
				],
			},
			{
				"id": "gulf_port_civic_plaza",
				"label": "Gulf Port Civic Plaza",
				"authored_control_map": true,
				"kind": "civic_reserve",
				"polygon_xz_m": [
					[-56550.0, 27050.0],
					[-55950.0, 27050.0],
					[-55950.0, 27500.0],
					[-56550.0, 27500.0],
				],
			},
			{
				"id": "coastal_wetland_reserve",
				"label": "Coastal Wetland Reserve",
				"authored_control_map": true,
				"kind": "ecological_reserve",
				"polygon_xz_m": [
					[-63500.0, 31100.0],
					[-61400.0, 31100.0],
					[-61200.0, 33100.0],
					[-63400.0, 33100.0],
				],
			},
		]

		var raw_extra: Variant = overrides.get("extra_exclusions", [])
		if raw_extra is Array:
			for i in range(raw_extra.size()):
				var item: Variant = raw_extra[i]
				if item is Dictionary and item.has("polygon_xz_m"):
					var copy := (item as Dictionary).duplicate(true)
					if not copy.has("id"):
						copy["id"] = "extra_exclusion_%02d" % (i + 1)
					copy["authored_control_map"] = true
					cm.extra_exclusions.append(copy)
				elif item is Rect2:
					var r: Rect2 = item
					cm.extra_exclusions.append({
						"id": "extra_exclusion_%02d" % (i + 1),
						"label": "Runtime Exclusion %d" % (i + 1),
						"authored_control_map": true,
						"kind": "runtime_override",
						"polygon_xz_m": _rect_to_poly(r),
					})

		cm._extract_backbone(terrain)
		return cm

	func _extract_backbone(terrain: TerrainData) -> void:
		backbone_attachments.clear()
		backbone_segments.clear()
		backbone_polylines.clear()

		var harbor_branch_id := "port_junction__gulf_harbor"
		for link in terrain.backbone_links:
			if not (link is Dictionary):
				continue
			var from_id := str(link.get("from", ""))
			var to_id := str(link.get("to", ""))
			var link_id := "%s__%s" % [from_id, to_id]
			var touches_port := from_id == "gulf_harbor" or to_id == "gulf_harbor" or from_id == "port_junction" or to_id == "port_junction"
			if not touches_port:
				continue
			var pts: Array = []
			for pair in link.get("path_xz_km", []):
				if pair is Array and pair.size() >= 2:
					pts.append([float(pair[0]) * 1000.0, float(pair[1]) * 1000.0])
			backbone_polylines.append({
				"id": link_id,
				"from_id": from_id,
				"to_id": to_id,
				"role": str(link.get("role", "")),
				"km": float(link.get("km", 0.0)),
				"path_xz_m": pts,
			})
			if link_id == harbor_branch_id:
				_build_gulf_port_backbone_segments(terrain, link_id, pts)

		# Fallback if backbone-proposal did not carry port_junction__gulf_harbor explicitly.
		if backbone_segments.is_empty():
			var fallback_pts := [
				[-52500.0, 28000.0],
				[-54000.0, 28000.0],
				[-56000.0, 28000.0],
				[-58000.0, 28000.0],
				[-60000.0, 28000.0],
				[-62000.0, 28000.0],
			]
			_build_gulf_port_backbone_segments(terrain, harbor_branch_id, fallback_pts)

		var pinned_specs := [
			{
				"attachment_id": "gulf_harbor",
				"backbone_node_id": "gulf_harbor",
				"backbone_link_id": harbor_branch_id,
				"xz": Vector2(-62000.0, 28000.0),
			},
			{
				"attachment_id": "gulf_port_west",
				"backbone_node_id": "",
				"backbone_link_id": harbor_branch_id,
				"xz": Vector2(-58000.0, 28000.0),
			},
			{
				"attachment_id": "gulf_port_core",
				"backbone_node_id": "",
				"backbone_link_id": harbor_branch_id,
				"xz": Vector2(-56000.0, 28000.0),
			},
			{
				"attachment_id": "gulf_port_east",
				"backbone_node_id": "",
				"backbone_link_id": harbor_branch_id,
				"xz": Vector2(-54000.0, 28000.0),
			},
		]
		for spec in pinned_specs:
			var p: Vector2 = spec["xz"]
			var elev := terrain.height_at(p) if terrain.loaded else 0.0
			backbone_attachments.append({
				"attachment_id": spec["attachment_id"],
				"backbone_node_id": spec["backbone_node_id"],
				"backbone_link_id": spec["backbone_link_id"],
				"node_id": "",
				"xz_m": [p.x, p.y],
				"elevation_m": elev,
				"fixed": true,
			})

	func _build_gulf_port_backbone_segments(terrain: TerrainData, link_id: String, raw_pts: Array) -> void:
		var clipped: Array[Vector2] = []
		var prev_v := Vector2.ZERO
		var has_prev := false
		for pair in raw_pts:
			var v := Vector2(float(pair[0]), float(pair[1]))
			if has_prev:
				var seg_clipped := _clip_segment_to_rect(prev_v, v, district_bounds_xz_m)
				if seg_clipped.size() == 2:
					_append_unique_pt(clipped, seg_clipped[0])
					_append_unique_pt(clipped, seg_clipped[1])
			elif _rect_contains_inclusive(district_bounds_xz_m, v, 0.5):
				_append_unique_pt(clipped, v)
			prev_v = v
			has_prev = true

		# Ensure exact vertices at the 4 pinned attachment positions (east-to-west order along Z=28000).
		var must_pins := [
			Vector2(-52500.0, 28000.0),
			Vector2(-54000.0, 28000.0),
			Vector2(-56000.0, 28000.0),
			Vector2(-58000.0, 28000.0),
			Vector2(-62000.0, 28000.0),
		]
		for pin in must_pins:
			if _rect_contains_inclusive(district_bounds_xz_m, pin, 0.5):
				_append_unique_pt(clipped, pin)

		clipped.sort_custom(func(a: Vector2, b: Vector2) -> bool:
			return a.x > b.x if not is_equal_approx(a.x, b.x) else a.y < b.y
		)

		var attach_by_pos := {
			"-62000,28000": "gulf_harbor",
			"-58000,28000": "gulf_port_west",
			"-56000,28000": "gulf_port_core",
			"-54000,28000": "gulf_port_east",
		}
		for i in range(clipped.size() - 1):
			var a := clipped[i]
			var b := clipped[i + 1]
			if a.distance_to(b) < 1.0:
				continue
			var key_a := "%d,%d" % [roundi(a.x), roundi(a.y)]
			var key_b := "%d,%d" % [roundi(b.x), roundi(b.y)]
			backbone_segments.append({
				"id": link_id,
				"link_id": link_id,
				"backbone_link_id": link_id,
				"role": "harbor_branch",
				"road_class": "backbone",
				"from_xz_m": [a.x, a.y],
				"to_xz_m": [b.x, b.y],
				"from_attachment_id": str(attach_by_pos.get(key_a, "")),
				"to_attachment_id": str(attach_by_pos.get(key_b, "")),
				"elevation_a": terrain.height_at(a) if terrain.loaded else 0.0,
				"elevation_b": terrain.height_at(b) if terrain.loaded else 0.0,
			})

	func all_exclusions() -> Array[Dictionary]:
		var combined: Array[Dictionary] = []
		for ex in exclusions:
			combined.append(ex)
		for ex in extra_exclusions:
			combined.append(ex)
		return combined

	func exclusion_at(xz: Vector2) -> Dictionary:
		for ex in all_exclusions():
			var poly := _to_packed_vec2(ex.get("polygon_xz_m", []))
			if poly.size() >= 3 and _point_in_poly_inclusive(xz, poly):
				return {
					"excluded": true,
					"id": str(ex.get("id", "")),
					"kind": str(ex.get("kind", "exclusion")),
				}
		return {"excluded": false, "id": "", "kind": ""}

	func district_at(xz: Vector2) -> Dictionary:
		var chosen: Dictionary = {}
		for d in districts:
			var poly := _to_packed_vec2(d.get("polygon_xz_m", []))
			if poly.size() >= 3 and _point_in_poly_inclusive(xz, poly):
				chosen = d.duplicate(true)
				break
		if chosen.is_empty():
			if _rect_contains_inclusive(district_bounds_xz_m, xz, 0.5):
				chosen = districts[0].duplicate(true) if not districts.is_empty() else {
					"id": "gulf_port_default",
					"label": "Gulf Port",
					"authored_control_map": true,
					"pattern": "grid",
					"angle_deg": 0.0,
					"density": 0.85,
					"branch_probability": 0.82,
					"arterial_spacing_m": 500.0,
					"collector_spacing_m": 250.0,
					"local_spacing_m": 140.0,
				}
			else:
				return {}
		chosen["effective_density"] = clampf(float(chosen.get("density", 1.0)) * density_scale, 0.2, 2.5)
		if not pattern_override.is_empty():
			chosen["pattern"] = pattern_override
		return chosen

	func to_dict() -> Dictionary:
		var dist_out: Array = []
		for d in districts:
			var item := d.duplicate(true)
			item["effective_density"] = clampf(float(d.get("density", 1.0)) * density_scale, 0.2, 2.5)
			if not pattern_override.is_empty():
				item["effective_pattern"] = pattern_override
			else:
				item["effective_pattern"] = str(d.get("pattern", "grid"))
			dist_out.append(item)
		return {
			"authored_control_map": true,
			"settlement_id": settlement_id,
			"settlement_name": settlement_name,
			"district_bounds_xz_m": [
				district_bounds_xz_m.position.x,
				district_bounds_xz_m.position.y,
				district_bounds_xz_m.size.x,
				district_bounds_xz_m.size.y,
			],
			"density_scale": density_scale,
			"pattern_override": pattern_override,
			"max_grade_scale": max_grade_scale,
			"max_grade_override": max_grade_override,
			"districts": dist_out,
			"exclusions": all_exclusions(),
		}

	static func _rect_to_poly(r: Rect2) -> Array:
		return [
			[r.position.x, r.position.y],
			[r.end.x, r.position.y],
			[r.end.x, r.end.y],
			[r.position.x, r.end.y],
		]

	static func _to_packed_vec2(pts: Array) -> PackedVector2Array:
		var out := PackedVector2Array()
		for p in pts:
			if p is Array and p.size() >= 2:
				out.append(Vector2(float(p[0]), float(p[1])))
			elif p is Vector2:
				out.append(p)
		return out

	static func _append_unique_pt(arr: Array[Vector2], pt: Vector2) -> void:
		for existing in arr:
			if existing.distance_squared_to(pt) < 1.0:
				return
		arr.append(pt)

	static func _clip_segment_to_rect(a: Vector2, b: Vector2, r: Rect2) -> Array[Vector2]:
		var d := b - a
		var t0 := 0.0
		var t1 := 1.0
		var p: Array[float] = [-d.x, d.x, -d.y, d.y]
		var q: Array[float] = [a.x - r.position.x, r.end.x - a.x, a.y - r.position.y, r.end.y - a.y]
		for i in range(4):
			if absf(p[i]) < 1e-9:
				if q[i] < -0.5:
					return []
			else:
				var t: float = q[i] / p[i]
				if p[i] < 0.0:
					t0 = maxf(t0, t)
				else:
					t1 = minf(t1, t)
		if t0 > t1:
			return []
		return [a + d * t0, a + d * t1]

	static func _point_in_poly_inclusive(pt: Vector2, poly: PackedVector2Array) -> bool:
		if Geometry2D.is_point_in_polygon(pt, poly):
			return true
		var n := poly.size()
		for i in range(n):
			var a := poly[i]
			var b := poly[(i + 1) % n]
			var closest := Geometry2D.get_closest_point_to_segment(pt, a, b)
			if closest.distance_squared_to(pt) <= 0.25:
				return true
		return false

	static func _rect_contains_inclusive(rect: Rect2, p: Vector2, eps: float = 0.5) -> bool:
		return p.x >= rect.position.x - eps and p.x <= rect.end.x + eps and p.y >= rect.position.y - eps and p.y <= rect.end.y + eps


var terrain: TerrainData = TerrainData.new()
var control_map: ControlMap = null


static func load_gulf_port(terrain_folder: String = DEFAULT_TERRAIN_FOLDER, overrides: Dictionary = {}) -> Variant:
	var script_res: GDScript = load("res://addons/city_layout/terrain_constraints.gd")
	var instance: Variant = script_res.new()
	var err: Error = instance.load_data(terrain_folder, overrides)
	if err != OK:
		push_warning("TerrainConstraints failed to load %s (%s)" % [terrain_folder, instance.terrain.load_error])
	return instance


func load_data(terrain_folder: String = DEFAULT_TERRAIN_FOLDER, overrides: Dictionary = {}) -> Error:
	var err := terrain.load_from_folder(terrain_folder)
	if err != OK:
		return err
	control_map = ControlMap.create_gulf_port(terrain, overrides)
	return OK


func apply_overrides(overrides: Dictionary) -> void:
	control_map = ControlMap.create_gulf_port(terrain, overrides)


func height_at(xz: Vector2) -> float:
	return terrain.height_at(xz)


func grade_at(xz: Vector2) -> float:
	return terrain.grade_at(xz)


func water_code_at(xz: Vector2, season: String = "dry") -> int:
	return terrain.water_code_at(xz, season)


func is_submerged(xz: Vector2) -> bool:
	return terrain.is_submerged(xz)


func district_at(xz: Vector2) -> Dictionary:
	if control_map == null:
		return {}
	return control_map.district_at(xz)


func max_grade_for_class(road_class: String, max_grade_override: float = -1.0) -> float:
	if max_grade_override > 0.0:
		return max_grade_override
	if control_map != null and control_map.max_grade_override > 0.0:
		return control_map.max_grade_override
	var base := float(DEFAULT_MAX_GRADE_BY_CLASS.get(road_class, 0.11))
	var scale := control_map.max_grade_scale if control_map != null else 1.0
	return base * scale


func screen_segment(a: Vector2, b: Vector2, road_class: String, max_grade_override: float = -1.0) -> Dictionary:
	var elev_a := terrain.height_at(a)
	var elev_b := terrain.height_at(b)
	if not terrain.loaded or control_map == null:
		return {
			"ok": false,
			"clip_t": 0.0,
			"reason": "terrain_not_loaded",
			"max_grade": 0.0,
			"min_elevation_m": minf(elev_a, elev_b),
			"needs_local_data": ["coarse_1km_terrain_screening_only", "road_corridor_fine_grading_required"],
			"elevation_a": elev_a,
			"elevation_b": elev_b,
		}

	var seg_len := a.distance_to(b)
	var steps := maxi(2, ceili(seg_len / SAMPLE_STEP_M))
	var step_dist := maxf(0.01, seg_len / float(steps))
	var grade_limit := max_grade_for_class(road_class, max_grade_override)

	var ok := true
	var clip_t := 1.0
	var reason := ""
	var max_grade := 0.0
	var min_elev := minf(elev_a, elev_b)
	var prev_elev := elev_a

	var near_shoreline := false
	var near_river := false
	var near_monsoon := false

	for i in range(steps + 1):
		var t := float(i) / float(steps)
		var p := a.lerp(b, t)
		var h := terrain.height_at(p)
		min_elev = minf(min_elev, h)

		var g := terrain.grade_at(p)
		if i > 0:
			var chord_g := absf(h - prev_elev) / step_dist
			g = maxf(g, chord_g)
		max_grade = maxf(max_grade, g)
		prev_elev = h

		if h < SHORELINE_ELEVATION_THRESHOLD_M or terrain.has_water_within(p, SHORELINE_SURVEY_RADIUS_M, [WATER_OCEAN], "dry"):
			near_shoreline = true
		if terrain.has_water_within(p, RIVERBANK_SURVEY_RADIUS_M, [WATER_RIVER], "dry"):
			near_river = true
		if h < MONSOON_ELEVATION_THRESHOLD_M or terrain.has_monsoon_water_within(p, MONSOON_SURVEY_RADIUS_M):
			near_monsoon = true

		if ok:
			var reject_reason := _point_rejection_reason(p, h, g, grade_limit)
			if not reject_reason.is_empty():
				ok = false
				reason = reject_reason
				clip_t = 0.0 if i == 0 else maxf(0.0, float(i - 1) / float(steps))

	var tags := PackedStringArray([
		"coarse_1km_terrain_screening_only",
		"road_corridor_fine_grading_required",
	])
	if near_shoreline:
		tags.append("shoreline_fine_dem_required")
	if near_river:
		tags.append("riverbank_bridge_survey_required")
	if near_monsoon:
		tags.append("monsoon_drainage_survey_required")

	return {
		"ok": ok,
		"clip_t": clip_t,
		"reason": reason,
		"max_grade": max_grade,
		"min_elevation_m": min_elev,
		"needs_local_data": Array(tags),
		"elevation_a": elev_a,
		"elevation_b": elev_b,
	}


func screen_point(xz: Vector2, road_class: String = "local", max_grade_override: float = -1.0) -> Dictionary:
	return screen_segment(xz, xz, road_class, max_grade_override)


func _point_rejection_reason(p: Vector2, h: float, grade: float, grade_limit: float) -> String:
	if not terrain.has_point(p):
		return "out_of_terrain_bounds"
	if not ControlMap._rect_contains_inclusive(control_map.district_bounds_xz_m, p, 0.5):
		return "out_of_district_bounds"
	var excl := control_map.exclusion_at(p)
	if bool(excl.get("excluded", false)):
		return "authored_exclusion:" + str(excl.get("id", ""))
	var dry_code := terrain.water_code_at(p, "dry")
	var mon_code := terrain.water_code_at(p, "monsoon")
	if dry_code == WATER_OCEAN or mon_code == WATER_OCEAN:
		return "ocean"
	if dry_code == WATER_RIVER or mon_code == WATER_RIVER:
		return "river"
	if dry_code == WATER_SEASONAL or mon_code == WATER_SEASONAL:
		return "flood_seasonal"
	if dry_code == WATER_LAKE or mon_code == WATER_LAKE:
		return "lake"
	if h <= 0.05 or terrain.is_submerged(p, true):
		return "submerged"
	if grade > grade_limit:
		return "excessive_slope"
	return ""
