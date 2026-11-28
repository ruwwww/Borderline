extends Control

## Interactive 2D world-space (X/Z metres) canvas for the Gulf Port City Layout Preview.

const INK := Color("#0e181e")
const BG_FILL := Color("#0f1b22")
const BOUNDS_COLOR := Color("#6ce0c7")
const EXCLUSION_COLOR := Color("#ef6f7a")
const BACKBONE_COLORS := {
	"harbor_branch": Color("#55e3ff"),
	"coastal": Color("#ffd166"),
	"inland": Color("#8ce0a8"),
	"central_cross": Color("#e89ce8"),
	"east_link": Color("#e89ce8"),
	"southern_link": Color("#d0d4be"),
}
const STREET_COLORS := {
	"backbone": Color("#ffba5a"),
	"arterial": Color("#f4c063"),
	"collector": Color("#e6e1cf"),
	"local": Color("#94aab6"),
}
const STREET_WIDTHS_M := {
	"backbone": 14.0,
	"arterial": 12.0,
	"collector": 10.5,
	"local": 8.0,
}
const DISTRICT_PALETTE := [
	Color("#3cb4ac"),
	Color("#e3b34c"),
	Color("#79b8ff"),
	Color("#9fd67a"),
	Color("#d98ce2"),
]
const WATER_LABELS := {
	0: "Land",
	1: "Ocean",
	2: "Lake",
	3: "River",
	4: "Monsoon",
}

signal item_selected(item: Dictionary)
signal hover_updated(world_xz: Vector2, inside: bool)

var regional_texture: Texture2D
var regional_bounds_m := Rect2(-160000.0, -128000.0, 320000.0, 256000.0)
var local_terrain_texture: Texture2D
var local_terrain_bounds_m := Rect2(-68000.0, 20000.0, 25000.0, 20000.0)
var default_gulf_bounds_m := Rect2(-64500.0, 24000.0, 12000.0, 12500.0)

var layout_data: Dictionary = {}
var terrain_sampler: Variant = null
var regional_backbone: Dictionary = {}

var layers := {
	"terrain_water": true,
	"control_map": true,
	"approved_backbone": true,
	"city_streets": true,
	"junctions": true,
	"closed_blocks": true,
	"block_envelopes": false,
}

var _nodes_by_id: Dictionary = {}
var _nodes_list: Array[Dictionary] = []
var _edges_list: Array[Dictionary] = []
var _blocks_list: Array[Dictionary] = []
var _districts_list: Array[Dictionary] = []
var _exclusions_list: Array[Dictionary] = []
var _backbone_polylines: Array[Dictionary] = []
var _backbone_attachments: Array[Dictionary] = []
var _district_bounds_m := Rect2(-64500.0, 24000.0, 12000.0, 12500.0)

var _view_center_m := Vector2(-58500.0, 30250.0)
var _pixels_per_m := 0.06
var _initialized_camera := false

var _selected_kind := ""
var _selected_id := ""
var _hover_world_m := Vector2(-56000.0, 28000.0)
var _hover_inside := false


func _ready() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	resized.connect(_on_resized)
	mouse_exited.connect(_on_mouse_exited)


func _on_resized() -> void:
	if not _initialized_camera and size.x > 64.0 and size.y > 64.0:
		fit_gulf_port()
		_initialized_camera = true


func set_terrain_assets(
	reg_tex: Texture2D,
	reg_bounds: Rect2,
	loc_tex: Texture2D,
	loc_bounds: Rect2,
	reg_backbone: Dictionary,
	sampler: Variant
) -> void:
	regional_texture = reg_tex
	regional_bounds_m = reg_bounds
	local_terrain_texture = loc_tex
	local_terrain_bounds_m = loc_bounds
	regional_backbone = reg_backbone
	terrain_sampler = sampler
	queue_redraw()


func set_layout(data: Dictionary) -> void:
	layout_data = data
	_rebuild_caches()
	_clear_selection_silent()
	if not _initialized_camera and size.x > 64.0 and size.y > 64.0:
		fit_gulf_port()
		_initialized_camera = true
	queue_redraw()


func set_layer_visible(layer_key: String, enabled: bool) -> void:
	layers[layer_key] = enabled
	queue_redraw()


func fit_gulf_port() -> void:
	# Extra right/top margin keeps the top-right Legend clear of district geometry
	var target := _district_bounds_m.grow_individual(1500.0, 1500.0, 4200.0, 1300.0)
	fit_rect(target, 28.0)


func fit_regional() -> void:
	fit_rect(regional_bounds_m, 28.0)


func fit_rect(world_rect: Rect2, padding_px: float = 36.0) -> void:
	if world_rect.size.x <= 0.0 or world_rect.size.y <= 0.0:
		return
	var avail := (size - Vector2(padding_px * 2.0, padding_px * 2.0)).max(Vector2(64.0, 64.0))
	_view_center_m = world_rect.get_center()
	_pixels_per_m = minf(avail.x / world_rect.size.x, avail.y / world_rect.size.y)
	_initialized_camera = true
	queue_redraw()


func world_to_screen(world_xz: Vector2) -> Vector2:
	return size * 0.5 + (world_xz - _view_center_m) * _pixels_per_m


func screen_to_world(screen_pt: Vector2) -> Vector2:
	return _view_center_m + (screen_pt - size * 0.5) / maxf(_pixels_per_m, 1e-6)


func _clear_selection_silent() -> void:
	_selected_kind = ""
	_selected_id = ""


func _rebuild_caches() -> void:
	_nodes_by_id.clear()
	_nodes_list.clear()
	_edges_list.clear()
	_blocks_list.clear()
	_districts_list.clear()
	_exclusions_list.clear()
	_backbone_polylines.clear()
	_backbone_attachments.clear()

	var cm: Dictionary = layout_data.get("control_map", layout_data.get("control_map_summary", {}))
	if cm.has("district_bounds_xz_m"):
		_district_bounds_m = _parse_rect2(cm.get("district_bounds_xz_m"), default_gulf_bounds_m)
	elif layout_data.has("bounds_xz_m"):
		_district_bounds_m = _parse_rect2(layout_data.get("bounds_xz_m"), default_gulf_bounds_m)
	else:
		_district_bounds_m = default_gulf_bounds_m

	for raw_d in _as_array(cm.get("districts", [])):
		if raw_d is Dictionary:
			_districts_list.append(raw_d)
	for raw_ex in _as_array(cm.get("exclusions", [])):
		if raw_ex is Dictionary:
			_exclusions_list.append(raw_ex)
	for raw_extra in _as_array(cm.get("extra_exclusions", [])):
		if raw_extra is Dictionary:
			_exclusions_list.append(raw_extra)

	var bp_raw: Variant = layout_data.get("backbone_polylines", [])
	if bp_raw is Dictionary:
		for k in bp_raw:
			var entry: Variant = bp_raw[k]
			if entry is Dictionary:
				var d: Dictionary = entry.duplicate()
				if not d.has("id"):
					d["id"] = str(k)
				_backbone_polylines.append(d)
	else:
		for item in _as_array(bp_raw):
			if item is Dictionary:
				_backbone_polylines.append(item)

	for att in _as_array(layout_data.get("backbone_attachments", [])):
		if att is Dictionary:
			_backbone_attachments.append(att)

	for n in _as_array(layout_data.get("nodes", [])):
		if n is Dictionary:
			var nid := str(n.get("id", ""))
			_nodes_by_id[nid] = n
			_nodes_list.append(n)

	for e in _as_array(layout_data.get("edges", [])):
		if e is Dictionary:
			_edges_list.append(e)

	for b in _as_array(layout_data.get("blocks", [])):
		if b is Dictionary:
			_blocks_list.append(b)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_hover_world_m = screen_to_world(event.position)
		_hover_inside = true
		hover_updated.emit(_hover_world_m, true)
		if (event.button_mask & (MOUSE_BUTTON_MASK_RIGHT | MOUSE_BUTTON_MASK_MIDDLE)) != 0:
			_view_center_m -= event.relative / maxf(_pixels_per_m, 1e-6)
			queue_redraw()
			accept_event()
		else:
			queue_redraw()
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			var factor := 1.18 if event.button_index == MOUSE_BUTTON_WHEEL_UP else (1.0 / 1.18)
			var world_before := screen_to_world(event.position)
			var min_ppm := minf(size.x / regional_bounds_m.size.x, size.y / regional_bounds_m.size.y) * 0.55
			_pixels_per_m = clampf(_pixels_per_m * factor, maxf(min_ppm, 0.001), 4.0)
			_view_center_m = world_before - (event.position - size * 0.5) / _pixels_per_m
			_hover_world_m = screen_to_world(event.position)
			hover_updated.emit(_hover_world_m, true)
			queue_redraw()
			accept_event()
		elif event.button_index == MOUSE_BUTTON_LEFT:
			_inspect_at(event.position)
			accept_event()


func _on_mouse_exited() -> void:
	_hover_inside = false
	hover_updated.emit(_hover_world_m, false)
	queue_redraw()


func _inspect_at(screen_pt: Vector2) -> void:
	var best_dist := 12.0
	var best_node: Dictionary = {}

	# 1. Check backbone attachment pins & graph nodes
	if layers.get("junctions", true) or layers.get("city_streets", true):
		for n in _nodes_list:
			var pt := world_to_screen(_parse_vec2(n.get("xz_m", [0.0, 0.0])))
			var d := pt.distance_to(screen_pt)
			if d < best_dist:
				best_dist = d
				best_node = n
	if not best_node.is_empty():
		_selected_kind = "node"
		_selected_id = str(best_node.get("id", ""))
		item_selected.emit({"kind": "node", "data": best_node})
		queue_redraw()
		return

	if layers.get("approved_backbone", true):
		for att in _backbone_attachments:
			var pt := world_to_screen(_parse_vec2(att.get("xz_m", [0.0, 0.0])))
			var d := pt.distance_to(screen_pt)
			if d < 13.0:
				_selected_kind = "attachment"
				_selected_id = str(att.get("attachment_id", att.get("backbone_node_id", "")))
				item_selected.emit({"kind": "attachment", "data": att})
				queue_redraw()
				return

	# 2. Check street edges
	if layers.get("city_streets", true):
		var edge_dist := 7.5
		var best_edge: Dictionary = {}
		for e in _edges_list:
			var from_n: Variant = _nodes_by_id.get(str(e.get("from_node_id", "")), null)
			var to_n: Variant = _nodes_by_id.get(str(e.get("to_node_id", "")), null)
			if not (from_n is Dictionary and to_n is Dictionary):
				continue
			var a := world_to_screen(_parse_vec2(from_n.get("xz_m", [0.0, 0.0])))
			var b := world_to_screen(_parse_vec2(to_n.get("xz_m", [0.0, 0.0])))
			var closest := Geometry2D.get_closest_point_to_segment(screen_pt, a, b)
			var d := closest.distance_to(screen_pt)
			if d < edge_dist:
				edge_dist = d
				best_edge = e
		if not best_edge.is_empty():
			_selected_kind = "edge"
			_selected_id = str(best_edge.get("id", ""))
			item_selected.emit({"kind": "edge", "data": best_edge})
			queue_redraw()
			return

	# 3. Check closed blocks (world point-in-polygon)
	var world_pt := screen_to_world(screen_pt)
	if layers.get("closed_blocks", true):
		for b in _blocks_list:
			var poly := _parse_poly2(b.get("polygon_xz_m", []))
			if poly.size() >= 3 and Geometry2D.is_point_in_polygon(world_pt, poly):
				_selected_kind = "block"
				_selected_id = str(b.get("id", ""))
				item_selected.emit({"kind": "block", "data": b})
				queue_redraw()
				return

	# 4. Check exclusions / districts / backbone lines
	if layers.get("control_map", true):
		for ex in _exclusions_list:
			var poly := _parse_poly2(ex.get("polygon_xz_m", []))
			if poly.size() >= 3 and Geometry2D.is_point_in_polygon(world_pt, poly):
				_selected_kind = "exclusion"
				_selected_id = str(ex.get("id", ex.get("name", "")))
				item_selected.emit({"kind": "exclusion", "data": ex})
				queue_redraw()
				return
		for dist in _districts_list:
			var poly := _district_poly(dist)
			if poly.size() >= 3 and Geometry2D.is_point_in_polygon(world_pt, poly):
				_selected_kind = "district"
				_selected_id = str(dist.get("id", dist.get("name", "")))
				item_selected.emit({"kind": "district", "data": dist})
				queue_redraw()
				return

	_clear_selection_silent()
	item_selected.emit({"kind": "", "data": {}})
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG_FILL, true)

	if layers.get("terrain_water", true):
		_draw_terrain_and_water()

	if layers.get("control_map", true):
		_draw_control_map()

	if layers.get("closed_blocks", true):
		_draw_closed_blocks()

	if layers.get("approved_backbone", true):
		_draw_approved_backbone()

	if layers.get("city_streets", true):
		_draw_city_streets()

	if layers.get("junctions", true):
		_draw_junctions()

	_draw_map_labels()
	_draw_selection_highlight()
	_draw_hud()


func _draw_terrain_and_water() -> void:
	if regional_texture != null:
		var reg_tl := world_to_screen(regional_bounds_m.position)
		var reg_br := world_to_screen(regional_bounds_m.end)
		var reg_rect := Rect2(reg_tl, reg_br - reg_tl)
		draw_texture_rect(regional_texture, reg_rect, false, Color(0.68, 0.74, 0.74, 0.92))
		draw_rect(reg_rect, Color("#3a525e"), false, 1.0)

	if local_terrain_texture != null:
		var loc_tl := world_to_screen(local_terrain_bounds_m.position)
		var loc_br := world_to_screen(local_terrain_bounds_m.end)
		var loc_rect := Rect2(loc_tl, loc_br - loc_tl)
		draw_texture_rect(local_terrain_texture, loc_rect, false, Color(1.0, 1.0, 1.0, 0.94))
		draw_rect(loc_rect, Color(0.28, 0.44, 0.50, 0.35), false, 1.0)

	# Subtle 2km world grid inside Gulf Port when zoomed in
	if _pixels_per_m >= 0.025:
		var step_m := 2000.0 if _pixels_per_m < 0.1 else 1000.0
		var world_tl := screen_to_world(Vector2.ZERO)
		var world_br := screen_to_world(size)
		var x0 := floorf(world_tl.x / step_m) * step_m
		var z0 := floorf(world_tl.y / step_m) * step_m
		var grid_col := Color(1.0, 1.0, 1.0, 0.055)
		var x := x0
		while x <= world_br.x:
			var sx := world_to_screen(Vector2(x, 0.0)).x
			draw_line(Vector2(sx, 0.0), Vector2(sx, size.y), grid_col, 1.0)
			x += step_m
		var z := z0
		while z <= world_br.y:
			var sz := world_to_screen(Vector2(0.0, z)).y
			draw_line(Vector2(0.0, sz), Vector2(size.x, sz), grid_col, 1.0)
			z += step_m


func _draw_control_map() -> void:
	# Authored districts (density tint + subtle outline)
	for i in _districts_list.size():
		var dist: Dictionary = _districts_list[i]
		var poly := _district_poly(dist)
		if poly.size() < 3:
			continue
		var screen_poly := _project_poly(poly)
		var base_col: Color = DISTRICT_PALETTE[i % DISTRICT_PALETTE.size()]
		var density := float(dist.get("density", dist.get("density_scale", 1.0)))
		var alpha := clampf(0.06 + density * 0.08, 0.06, 0.22)
		draw_colored_polygon(screen_poly, Color(base_col.r, base_col.g, base_col.b, alpha))
		_draw_closed_polyline(screen_poly, Color(base_col.r, base_col.g, base_col.b, 0.55), 1.4)

	# Authored exclusions (hatched warm coral/rose — clearly distinct from terrain water)
	for ex in _exclusions_list:
		var poly := _parse_poly2(ex.get("polygon_xz_m", []))
		if poly.size() < 3:
			continue
		var screen_poly := _project_poly(poly)
		draw_colored_polygon(screen_poly, Color(EXCLUSION_COLOR.r, EXCLUSION_COLOR.g, EXCLUSION_COLOR.b, 0.18))
		_draw_hatched_polygon(screen_poly, Color(EXCLUSION_COLOR.r, EXCLUSION_COLOR.g, EXCLUSION_COLOR.b, 0.48), 8.0)
		_draw_dashed_closed_polyline(screen_poly, EXCLUSION_COLOR, 1.8, 7.0, 5.0)

	# Dashed Gulf Port district bounds
	var b_tl := world_to_screen(_district_bounds_m.position)
	var b_br := world_to_screen(_district_bounds_m.end)
	var bounds_poly := PackedVector2Array([
		b_tl, Vector2(b_br.x, b_tl.y), b_br, Vector2(b_tl.x, b_br.y),
	])
	_draw_dashed_closed_polyline(bounds_poly, BOUNDS_COLOR, 2.0, 10.0, 6.0)


func _draw_closed_blocks() -> void:
	var show_env := bool(layers.get("block_envelopes", false))
	for blk in _blocks_list:
		var poly := _parse_poly2(blk.get("polygon_xz_m", []))
		if poly.size() < 3:
			continue
		var screen_poly := _project_poly(poly)
		var mode := str(blk.get("city_blocks_mode", "frontage_strips"))
		var fill_col := Color(0.22, 0.78, 0.62, 0.24) if mode == "direct_rect" else Color(0.86, 0.68, 0.26, 0.20)
		var border_col := Color(0.38, 0.90, 0.74, 0.68) if mode == "direct_rect" else Color(0.92, 0.76, 0.36, 0.62)
		draw_colored_polygon(screen_poly, fill_col)
		if _pixels_per_m >= 0.03:
			_draw_closed_polyline(screen_poly, border_col, 1.1)

		if show_env and _pixels_per_m >= 0.045:
			var cb_in: Dictionary = blk.get("city_blocks_input", {})
			if cb_in.has("envelope_xz_m"):
				var env := _parse_rect2(cb_in.get("envelope_xz_m"), Rect2())
				if env.has_area():
					var e_tl := world_to_screen(env.position)
					var e_br := world_to_screen(env.end)
					var e_rect := Rect2(e_tl, e_br - e_tl)
					draw_rect(e_rect, Color(0.45, 0.95, 1.0, 0.12), true)
					draw_rect(e_rect, Color(0.45, 0.95, 1.0, 0.80), false, 1.2)
			for strip in _as_array(cb_in.get("frontage_strips", [])):
				if strip is Dictionary:
					var spoly := _parse_poly2(strip.get("polygon_xz_m", []))
					if spoly.size() < 3 and strip.has("origin_xz_m") and strip.has("dir_xz") and strip.has("normal_xz"):
						var orig := _parse_vec2(strip.get("origin_xz_m", [0.0, 0.0]))
						var dir_v := _parse_vec2(strip.get("dir_xz", [1.0, 0.0]))
						var norm_v := _parse_vec2(strip.get("normal_xz", [0.0, 1.0]))
						var len_m := float(strip.get("length_m", 0.0))
						var dep_m := float(strip.get("depth_m", 0.0))
						if len_m > 0.0 and dep_m > 0.0:
							spoly = PackedVector2Array([
								orig,
								orig + dir_v * len_m,
								orig + dir_v * len_m + norm_v * dep_m,
								orig + norm_v * dep_m,
							])
					if spoly.size() >= 3:
						var s_screen := _project_poly(spoly)
						draw_colored_polygon(s_screen, Color(1.0, 0.85, 0.42, 0.22))
						_draw_closed_polyline(s_screen, Color(1.0, 0.85, 0.42, 0.78), 1.0)
					elif strip.has("envelope_xz_m"):
						var srect := _parse_rect2(strip.get("envelope_xz_m"), Rect2())
						if srect.has_area():
							var stl := world_to_screen(srect.position)
							var sbr := world_to_screen(srect.end)
							draw_rect(Rect2(stl, sbr - stl), Color(1.0, 0.85, 0.42, 0.75), false, 1.0)


func _draw_approved_backbone() -> void:
	var font := ThemeDB.fallback_font
	var drawn_ids := {}

	# Draw backbone polylines from layout_data first
	for bp in _backbone_polylines:
		var bid := str(bp.get("id", bp.get("backbone_link_id", "")))
		if not bid.is_empty():
			drawn_ids[bid] = true
		var role := str(bp.get("role", bp.get("class", "coastal")))
		var pts := _parse_backbone_path(bp)
		if pts.size() < 2:
			continue
		var screen_pts := _project_poly(pts)
		var col: Color = BACKBONE_COLORS.get(role, Color("#ffd166"))
		var w := clampf(14.0 * _pixels_per_m, 3.2, 8.5)
		draw_polyline(screen_pts, INK, w + 3.0, true)
		draw_polyline(screen_pts, col, w, true)

	# Also draw regional backbone links from backbone-proposal.json for regional context
	for raw_link in _as_array(regional_backbone.get("links", [])):
		if not (raw_link is Dictionary):
			continue
		var bid := "%s__%s" % [str(raw_link.get("from", "")), str(raw_link.get("to", ""))]
		if drawn_ids.has(bid):
			continue
		var role := str(raw_link.get("role", "coastal"))
		# In Gulf Port zoom, emphasize harbor_branch and coastal; in regional zoom show all
		if _pixels_per_m > 0.015 and role != "harbor_branch" and role != "coastal":
			continue
		var path_km := _as_array(raw_link.get("path_xz_km", []))
		if path_km.size() < 2:
			continue
		var pts := PackedVector2Array()
		for pair in path_km:
			pts.append(_parse_vec2(pair) * 1000.0)
		var screen_pts := _project_poly(pts)
		var col: Color = BACKBONE_COLORS.get(role, Color("#ffd166"))
		var alpha := 0.92 if (role == "harbor_branch" or role == "coastal") else 0.55
		var w := clampf(12.0 * _pixels_per_m, 2.2, 6.0)
		draw_polyline(screen_pts, Color(INK.r, INK.g, INK.b, alpha), w + 2.4, true)
		draw_polyline(screen_pts, Color(col.r, col.g, col.b, alpha), w, true)

	# Draw regional backbone reference nodes (port_junction, coastal_market, etc.)
	var attachment_ids := {}
	for att in _backbone_attachments:
		attachment_ids[str(att.get("backbone_node_id", att.get("attachment_id", "")))] = true
		attachment_ids[str(att.get("attachment_id", ""))] = true

	var reg_nodes: Variant = regional_backbone.get("nodes", {})
	if reg_nodes is Dictionary:
		for node_id in reg_nodes:
			if attachment_ids.has(str(node_id)):
				continue
			var nd: Dictionary = reg_nodes[node_id]
			var pos_m := _parse_vec2(nd.get("xz_km", [0.0, 0.0])) * 1000.0
			var sp := world_to_screen(pos_m)
			if not _is_on_screen(sp, 60.0):
				continue
			if str(node_id) == "gulf_harbor" or str(node_id) == "port_junction" or _pixels_per_m < 0.02:
				_draw_diamond(sp, 7.5, INK)
				_draw_diamond(sp, 5.0, Color("#6be4ff"))
				draw_string_outline(font, sp + Vector2(10.0, -5.0), str(node_id), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, 4, INK)
				draw_string(font, sp + Vector2(10.0, -5.0), str(node_id), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#99f0ff"))

	# Draw fixed backbone attachments diamonds (labels drawn later in _draw_map_labels)
	for att in _backbone_attachments:
		var pos_m := _parse_vec2(att.get("xz_m", [0.0, 0.0]))
		var sp := world_to_screen(pos_m)
		_draw_diamond(sp, 7.5, INK)
		_draw_diamond(sp, 5.2, Color("#ffe066"))
		_draw_diamond(sp, 2.2, INK)


func _draw_city_streets() -> void:
	var order := ["local", "collector", "arterial", "backbone"]
	var buckets := {"local": [], "collector": [], "arterial": [], "backbone": []}
	for e in _edges_list:
		var cls := str(e.get("road_class", "local"))
		if not buckets.has(cls):
			buckets[cls] = []
		buckets[cls].append(e)

	for cls in order:
		var list: Array = buckets.get(cls, [])
		var width_m := float(STREET_WIDTHS_M.get(cls, 8.0))
		var col: Color = STREET_COLORS.get(cls, STREET_COLORS["local"])
		var min_px := 2.8 if cls == "backbone" else (2.0 if cls == "arterial" else (1.35 if cls == "collector" else 0.9))
		var w_px := clampf(width_m * _pixels_per_m, min_px, 10.0)

		# Casing pass
		for e in list:
			var pts := _edge_screen_points(e)
			if pts.size() < 2:
				continue
			draw_line(pts[0], pts[1], INK, w_px + 1.6, true)

		# Core stroke + subtle fine-survey visual cue
		for e in list:
			var pts := _edge_screen_points(e)
			if pts.size() < 2:
				continue
			draw_line(pts[0], pts[1], col, w_px, true)
			if _has_site_survey_flag(e.get("needs_local_data", [])):
				if _pixels_per_m >= 0.055:
					_draw_dashed_line(pts[0], pts[1], Color(0.35, 0.89, 1.0, 0.55), maxf(1.0, w_px * 0.28), 4.0, 6.0)
				elif cls != "backbone":
					var mid := (pts[0] + pts[1]) * 0.5
					draw_circle(mid, 1.3, Color(0.35, 0.89, 1.0, 0.65))


func _draw_junctions() -> void:
	var zoom_scale := clampf(_pixels_per_m / 0.04, 0.75, 1.8)
	for n in _nodes_list:
		var degree := int(n.get("degree", 0))
		var is_junc := bool(n.get("is_junction", degree >= 3))
		var is_bb := bool(n.get("is_backbone", false))
		var att_id := str(n.get("attachment_id", n.get("backbone_attachment_id", "")))
		if not is_junc and not is_bb and att_id.is_empty():
			if _pixels_per_m < 0.09:
				continue
		var sp := world_to_screen(_parse_vec2(n.get("xz_m", [0.0, 0.0])))
		if not _is_on_screen(sp, 20.0):
			continue
		if not att_id.is_empty():
			_draw_diamond(sp, 5.2 * zoom_scale, INK)
			_draw_diamond(sp, 3.6 * zoom_scale, Color("#ffd166"))
		elif is_bb:
			draw_circle(sp, 3.3 * zoom_scale, INK, true, -1.0, true)
			draw_circle(sp, 2.2 * zoom_scale, Color("#ffd166"), true, -1.0, true)
		elif is_junc:
			var r := clampf((1.5 + float(degree) * 0.35) * zoom_scale, 2.0, 5.2)
			draw_circle(sp, r + 1.0, INK, true, -1.0, true)
			draw_circle(sp, r, Color("#f2f6f7"), true, -1.0, true)
		else:
			draw_circle(sp, 1.7, Color(0.85, 0.90, 0.92, 0.60), true, -1.0, true)


func _draw_selection_highlight() -> void:
	if _selected_kind.is_empty() or _selected_id.is_empty():
		return
	if _selected_kind == "node":
		var n: Variant = _nodes_by_id.get(_selected_id, null)
		if n is Dictionary:
			var sp := world_to_screen(_parse_vec2(n.get("xz_m", [0.0, 0.0])))
			draw_circle(sp, 10.5, Color("#ffffff"), false, 2.2, true)
			draw_circle(sp, 6.5, Color("#55e3ff"), true, -1.0, true)
	elif _selected_kind == "attachment":
		for att in _backbone_attachments:
			var aid := str(att.get("attachment_id", att.get("backbone_node_id", "")))
			if aid == _selected_id:
				var sp := world_to_screen(_parse_vec2(att.get("xz_m", [0.0, 0.0])))
				_draw_diamond(sp, 12.0, Color("#ffffff"))
				_draw_diamond(sp, 8.5, Color("#55e3ff"))
				break
	elif _selected_kind == "edge":
		for e in _edges_list:
			if str(e.get("id", "")) == _selected_id:
				var pts := _edge_screen_points(e)
				if pts.size() == 2:
					draw_line(pts[0], pts[1], Color("#ffffff"), 5.5, true)
					draw_line(pts[0], pts[1], Color("#55e3ff"), 3.0, true)
				break
	elif _selected_kind == "block":
		for b in _blocks_list:
			if str(b.get("id", "")) == _selected_id:
				var poly := _parse_poly2(b.get("polygon_xz_m", []))
				if poly.size() >= 3:
					var sp := _project_poly(poly)
					draw_colored_polygon(sp, Color(0.35, 0.92, 1.0, 0.28))
					_draw_closed_polyline(sp, Color("#ffffff"), 2.4)
				break


func _draw_hud() -> void:
	var font := ThemeDB.fallback_font

	# 1. Top-Left: North indicator + View Scale pill
	var tl_rect := Rect2(14.0, 14.0, 148.0, 44.0)
	_draw_hud_card(tl_rect)
	draw_string_outline(font, Vector2(26.0, 34.0), "↑ N", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, 4, INK)
	draw_string(font, Vector2(26.0, 34.0), "↑ N", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color("#ffffff"))
	var meters_per_100px := 100.0 / maxf(_pixels_per_m, 1e-6)
	var scale_hint := "100px ≈ %.0f m" % meters_per_100px if meters_per_100px < 1000.0 else "100px ≈ %.1f km" % (meters_per_100px / 1000.0)
	draw_string(font, Vector2(68.0, 33.0), scale_hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#9fb5be"))
	draw_string(font, Vector2(26.0, 50.0), "X East  ·  Z South", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("#7e97a1"))

	# 2. Top-Right: Compact Legend Card
	var legend_items := [
		{"col": Color("#55e3ff"), "label": "Harbor Backbone", "shape": "line"},
		{"col": Color("#ffd166"), "label": "Coastal Backbone", "shape": "line"},
		{"col": STREET_COLORS["arterial"], "label": "Arterial (12 m)", "shape": "line"},
		{"col": STREET_COLORS["collector"], "label": "Collector (10.5 m)", "shape": "line"},
		{"col": STREET_COLORS["local"], "label": "Local (8 m)", "shape": "line"},
		{"col": Color("#55e3ff"), "label": "Site Survey Flag", "shape": "dash"},
		{"col": Color("#ffe066"), "label": "Backbone Pin", "shape": "diamond"},
		{"col": Color("#f2f6f7"), "label": "Junction (deg >= 3)", "shape": "dot"},
		{"col": Color("#45d9b2"), "label": "Block: DirectRect", "shape": "box"},
		{"col": Color("#e5b54c"), "label": "Block: FrontageStrip", "shape": "box"},
		{"col": EXCLUSION_COLOR, "label": "Authored Exclusion", "shape": "hatch"},
		{"col": Color("#2a7694"), "label": "Ocean / River Water", "shape": "box"},
	]
	var lw := 178.0
	var row_h := 17.0
	var lh := 26.0 + legend_items.size() * row_h + 8.0
	var legend_rect := Rect2(size.x - lw - 14.0, 14.0, lw, lh)
	if size.x > 460.0 and size.y > lh + 100.0:
		_draw_hud_card(legend_rect)
		draw_string(font, Vector2(legend_rect.position.x + 10.0, legend_rect.position.y + 18.0), "LEGEND", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#8ab0bd"))
		for idx in legend_items.size():
			var item: Dictionary = legend_items[idx]
			var y := legend_rect.position.y + 32.0 + idx * row_h
			var sx := legend_rect.position.x + 12.0
			var c: Color = item["col"]
			var shape := str(item["shape"])
			if shape == "line":
				draw_line(Vector2(sx, y - 4.0), Vector2(sx + 16.0, y - 4.0), c, 3.0)
			elif shape == "dash":
				_draw_dashed_line(Vector2(sx, y - 4.0), Vector2(sx + 16.0, y - 4.0), c, 2.2, 4.0, 3.0)
			elif shape == "diamond":
				_draw_diamond(Vector2(sx + 8.0, y - 4.0), 4.8, c)
			elif shape == "dot":
				draw_circle(Vector2(sx + 8.0, y - 4.0), 3.8, c)
			elif shape == "hatch":
				var r := Rect2(sx + 1.0, y - 10.0, 14.0, 11.0)
				draw_rect(r, Color(c.r, c.g, c.b, 0.25), true)
				draw_line(r.position, r.end, c, 1.3)
				draw_rect(r, c, false, 1.0)
			else:
				var r := Rect2(sx + 1.0, y - 10.0, 14.0, 11.0)
				draw_rect(r, Color(c.r, c.g, c.b, 0.45), true)
				draw_rect(r, c, false, 1.0)
			draw_string(font, Vector2(sx + 24.0, y), str(item["label"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#dde8eb"))

	# 3. Bottom-Left: Crisp Scale Bar (m / km)
	var nice_distances_m := [
		50.0, 100.0, 200.0, 250.0, 500.0,
		1000.0, 2000.0, 5000.0, 10000.0, 20000.0, 50000.0, 100000.0,
	]
	var chosen_m := 1000.0
	for d in nice_distances_m:
		var px: float = d * _pixels_per_m
		if px >= 70.0 and px <= 190.0:
			chosen_m = d
			break
		if px < 70.0:
			chosen_m = d
	var bar_px := clampf(chosen_m * _pixels_per_m, 40.0, 220.0)
	var scale_box := Rect2(14.0, size.y - 52.0, bar_px + 28.0, 38.0)
	_draw_hud_card(scale_box)
	var bar_start := Vector2(28.0, size.y - 24.0)
	var bar_end := bar_start + Vector2(bar_px, 0.0)
	draw_line(bar_start, bar_end, Color("#ffffff"), 2.5)
	draw_line(bar_start + Vector2(0.0, -5.0), bar_start + Vector2(0.0, 4.0), Color("#ffffff"), 2.0)
	draw_line(bar_end + Vector2(0.0, -5.0), bar_end + Vector2(0.0, 4.0), Color("#ffffff"), 2.0)
	var scale_label := "%.0f m" % chosen_m if chosen_m < 1000.0 else "%.0f km" % (chosen_m / 1000.0)
	draw_string(font, bar_start + Vector2(0.0, -9.0), scale_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#ffffff"))

	# 4. Bottom-Right: Live Cursor (X, Z) + Elevation / Grade / Water Readout
	var readout := _format_hover_readout(_hover_world_m)
	var rw := maxf(300.0, font.get_string_size(readout, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x + 24.0)
	if size.x > rw + scale_box.end.x + 20.0:
		var hover_rect := Rect2(size.x - rw - 14.0, size.y - 42.0, rw, 28.0)
		_draw_hud_card(hover_rect)
		draw_string(font, Vector2(hover_rect.position.x + 12.0, hover_rect.position.y + 18.0), readout, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#dce8eb"))


func _format_hover_readout(xz: Vector2) -> String:
	var prefix := "Cursor" if _hover_inside else "Gulf Port"
	var elev_str := "--"
	var grade_str := "--"
	var water_str := ""
	if terrain_sampler != null:
		if terrain_sampler.has_method("height_at"):
			var h := float(terrain_sampler.height_at(xz))
			if not is_nan(h):
				elev_str = "%.1f m" % h
		if terrain_sampler.has_method("grade_at"):
			var g := float(terrain_sampler.grade_at(xz))
			if not is_nan(g):
				grade_str = "%.1f%%" % (g * 100.0)
		if terrain_sampler.has_method("water_code_at"):
			var wc := int(terrain_sampler.water_code_at(xz))
			water_str = "  ·  %s" % str(WATER_LABELS.get(wc, "Code %d" % wc))
	return "%s: X %.0f m, Z %.0f m  ·  Elev %s  ·  Grade %s%s" % [
		prefix, xz.x, xz.y, elev_str, grade_str, water_str,
	]


func _draw_hud_card(rect: Rect2) -> void:
	draw_rect(rect, Color(0.06, 0.10, 0.13, 0.86), true)
	draw_rect(rect, Color(0.24, 0.36, 0.42, 0.85), false, 1.0)


func _draw_diamond(center: Vector2, radius: float, color: Color) -> void:
	var pts := PackedVector2Array([
		center + Vector2(0.0, -radius),
		center + Vector2(radius, 0.0),
		center + Vector2(0.0, radius),
		center + Vector2(-radius, 0.0),
	])
	draw_colored_polygon(pts, color)


func _draw_closed_polyline(pts: PackedVector2Array, color: Color, width: float) -> void:
	if pts.size() < 2:
		return
	var closed := PackedVector2Array(pts)
	closed.append(pts[0])
	draw_polyline(closed, color, width, true)


func _draw_dashed_closed_polyline(pts: PackedVector2Array, color: Color, width: float, dash_len: float, gap_len: float) -> void:
	if pts.size() < 2:
		return
	for i in pts.size():
		var a := pts[i]
		var b := pts[(i + 1) % pts.size()]
		_draw_dashed_line(a, b, color, width, dash_len, gap_len)


func _draw_dashed_line(a: Vector2, b: Vector2, color: Color, width: float, dash_len: float, gap_len: float) -> void:
	var delta := b - a
	var total := delta.length()
	if total < 1.0:
		return
	var dir := delta / total
	var cursor := 0.0
	while cursor < total:
		var seg_end := minf(cursor + dash_len, total)
		draw_line(a + dir * cursor, a + dir * seg_end, color, width, true)
		cursor += dash_len + gap_len


func _draw_hatched_polygon(screen_poly: PackedVector2Array, color: Color, spacing: float) -> void:
	if screen_poly.size() < 3:
		return
	var min_v := screen_poly[0]
	var max_v := screen_poly[0]
	for p in screen_poly:
		min_v = min_v.min(p)
		max_v = max_v.max(p)
	var span := (max_v.x - min_v.x) + (max_v.y - min_v.y)
	var offset := -span
	while offset <= span:
		var p1 := Vector2(min_v.x + offset, min_v.y)
		var p2 := Vector2(min_v.x + offset + (max_v.y - min_v.y), max_v.y)
		var clipped := Geometry2D.intersect_polyline_with_polygon(PackedVector2Array([p1, p2]), screen_poly)
		for seg in clipped:
			if seg.size() >= 2:
				draw_polyline(seg, color, 1.1)
		offset += spacing


func _edge_screen_points(edge: Dictionary) -> Array[Vector2]:
	var from_n: Variant = _nodes_by_id.get(str(edge.get("from_node_id", "")), null)
	var to_n: Variant = _nodes_by_id.get(str(edge.get("to_node_id", "")), null)
	if not (from_n is Dictionary and to_n is Dictionary):
		return []
	var a := world_to_screen(_parse_vec2(from_n.get("xz_m", [0.0, 0.0])))
	var b := world_to_screen(_parse_vec2(to_n.get("xz_m", [0.0, 0.0])))
	return [a, b]


func _has_site_survey_flag(flags: Variant) -> bool:
	if not (flags is Array):
		return false
	for f in flags:
		var s := str(f)
		if s != "coarse_1km_terrain_screening_only" and s != "road_corridor_fine_grading_required" and not s.is_empty():
			return true
	return false


func _project_poly(world_pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(world_pts.size())
	for i in world_pts.size():
		out[i] = world_to_screen(world_pts[i])
	return out


func _poly_centroid(pts: PackedVector2Array) -> Vector2:
	if pts.is_empty():
		return Vector2.ZERO
	var sum := Vector2.ZERO
	for p in pts:
		sum += p
	return sum / float(pts.size())


func _draw_map_labels() -> void:
	var font := ThemeDB.fallback_font
	if layers.get("control_map", true):
		var b_tl := world_to_screen(_district_bounds_m.position)
		if _pixels_per_m >= 0.01:
			var tag := "GULF PORT CONTROL BOUNDS (12.0 x 12.5 km)"
			draw_string_outline(font, b_tl + Vector2(6.0, -6.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, 3, INK)
			draw_string(font, b_tl + Vector2(6.0, -6.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, BOUNDS_COLOR)

		if _pixels_per_m >= 0.025:
			for i in _districts_list.size():
				var dist: Dictionary = _districts_list[i]
				var poly := _district_poly(dist)
				if poly.size() < 3:
					continue
				var base_col: Color = DISTRICT_PALETTE[i % DISTRICT_PALETTE.size()]
				var dist_name := str(dist.get("label", dist.get("name", dist.get("id", "District"))))
				var pat := str(dist.get("pattern", ""))
				var label := "%s (%s)" % [dist_name, pat] if not pat.is_empty() else dist_name
				var anchor := _district_label_anchor(dist, poly)
				var sa := world_to_screen(anchor)
				var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
				var pill := Rect2(sa.x - 4.0, sa.y - 11.0, tw + 8.0, 15.0)
				draw_rect(pill, Color(0.06, 0.10, 0.13, 0.82), true)
				draw_rect(pill, Color(base_col.r, base_col.g, base_col.b, 0.45), false, 1.0)
				draw_string(font, sa, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(base_col.r, base_col.g, base_col.b, 0.98))

			for ex in _exclusions_list:
				var poly := _parse_poly2(ex.get("polygon_xz_m", []))
				if poly.size() < 3:
					continue
				var screen_poly := _project_poly(poly)
				var centroid := _poly_centroid(screen_poly)
				var ex_name := str(ex.get("label", ex.get("name", ex.get("id", "Exclusion"))))
				var tw := font.get_string_size(ex_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
				var lpos := Vector2(centroid.x - tw * 0.5, centroid.y + 4.0)
				var pill := Rect2(lpos.x - 4.0, lpos.y - 11.0, tw + 8.0, 14.0)
				draw_rect(pill, Color(0.14, 0.07, 0.09, 0.86), true)
				draw_rect(pill, Color(EXCLUSION_COLOR.r, EXCLUSION_COLOR.g, EXCLUSION_COLOR.b, 0.5), false, 1.0)
				draw_string(font, lpos, ex_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("#ffb8bf"))

	if layers.get("approved_backbone", true) and _pixels_per_m >= 0.025:
		var sorted_atts := _backbone_attachments.duplicate()
		sorted_atts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return _parse_vec2(a.get("xz_m", [0.0, 0.0])).x < _parse_vec2(b.get("xz_m", [0.0, 0.0])).x
		)
		for idx in sorted_atts.size():
			var att: Dictionary = sorted_atts[idx]
			var pos_m := _parse_vec2(att.get("xz_m", [0.0, 0.0]))
			var sp := world_to_screen(pos_m)
			var label := str(att.get("attachment_id", att.get("backbone_node_id", "")))
			if label.is_empty():
				continue
			var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			# Put gulf_harbor above; stagger gulf_port_west/core/east below Z=28000
			# so none of them overlap Gulf Port Civic Plaza above Z=28000.
			var y_off := 20.0
			if label == "gulf_harbor":
				y_off = -14.0
			elif label == "gulf_port_core":
				y_off = 36.0
			var lpos := Vector2(sp.x - tw * 0.5, sp.y + y_off)
			var pill := Rect2(lpos.x - 4.0, lpos.y - 11.0, tw + 8.0, 14.0)
			draw_rect(pill, Color(0.06, 0.10, 0.13, 0.90), true)
			draw_rect(pill, Color(1.0, 0.88, 0.40, 0.55), false, 1.0)
			draw_string(font, lpos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("#ffe885"))


func _district_label_anchor(dist: Dictionary, poly: PackedVector2Array) -> Vector2:
	var did := str(dist.get("id", ""))
	if did == "harbor_quay":
		return Vector2(-64150.0, 24650.0)
	if did == "port_downtown":
		return Vector2(-59300.0, 31150.0)
	if did == "corridor_midtown":
		return Vector2(-58800.0, 24650.0)
	if did == "south_river_edge":
		return Vector2(-58200.0, 33800.0)
	return _poly_centroid(poly)


func _district_poly(dist: Dictionary) -> PackedVector2Array:
	if dist.has("polygon_xz_m"):
		return _parse_poly2(dist.get("polygon_xz_m", []))
	if dist.has("bounds_xz_m") or dist.has("rect_xz_m"):
		var r := _parse_rect2(dist.get("bounds_xz_m", dist.get("rect_xz_m")), Rect2())
		if r.has_area():
			return PackedVector2Array([
				r.position,
				Vector2(r.end.x, r.position.y),
				r.end,
				Vector2(r.position.x, r.end.y),
			])
	return PackedVector2Array()


func _parse_backbone_path(bp: Dictionary) -> PackedVector2Array:
	if bp.has("path_xz_m"):
		return _parse_poly2(bp.get("path_xz_m", []))
	if bp.has("path_xz_km"):
		var raw := _parse_poly2(bp.get("path_xz_km", []))
		for i in raw.size():
			raw[i] *= 1000.0
		return raw
	return PackedVector2Array()


func _is_on_screen(pt: Vector2, margin: float) -> bool:
	return pt.x >= -margin and pt.y >= -margin and pt.x <= size.x + margin and pt.y <= size.y + margin


static func _as_array(v: Variant) -> Array:
	if v is Array:
		return v
	if v is Dictionary:
		return v.values()
	return []


static func _parse_vec2(v: Variant) -> Vector2:
	if v is Vector2:
		return v
	if v is Array and v.size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	if v is PackedFloat32Array and v.size() >= 2:
		return Vector2(v[0], v[1])
	return Vector2.ZERO


static func _parse_poly2(v: Variant) -> PackedVector2Array:
	var out := PackedVector2Array()
	if v is PackedVector2Array:
		return v
	if v is Array:
		out.resize(v.size())
		for i in v.size():
			out[i] = _parse_vec2(v[i])
	return out


static func _parse_rect2(v: Variant, fallback: Rect2) -> Rect2:
	if v is Rect2:
		return v
	if v is Array and v.size() >= 4:
		return Rect2(float(v[0]), float(v[1]), float(v[2]), float(v[3]))
	if v is Dictionary:
		if v.has("x") and v.has("z") and v.has("w") and v.has("d"):
			return Rect2(float(v.x), float(v.z), float(v.w), float(v.d))
		if v.has("position") and v.has("size"):
			return Rect2(_parse_vec2(v.position), _parse_vec2(v.size))
	return fallback
