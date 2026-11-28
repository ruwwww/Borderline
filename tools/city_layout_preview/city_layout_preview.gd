extends Control

## F6-runnable preview tool for the Gulf Port City Layout Generator.

const MapCanvas = preload("res://tools/city_layout_preview/city_layout_canvas.gd")
const TERRAIN_FOLDER := "res://terrain-v4-88807732-ff07e9a6"
const RUNNER_PATH := "res://addons/city_layout/gulf_port_runner.gd"
const PREBAKED_JSON_PATH := "res://exports/gulf_port_layout_88807732.json"
const DEFAULT_SEED := 88807732
const PATTERNS: Array[String] = ["District Default", "grid", "organic", "coastal_grid"]

const BG_MAIN := Color("#111d23")
const BG_PANEL := Color("#15232b")
const TEXT_PRIMARY := Color("#e9efeb")
const TEXT_MUTED := Color("#9ab0b8")
const TEXT_ACCENT := Color("#6ce0c7")


class FallbackTerrainSampler extends RefCounted:
	var origin_xz := Vector2(-160000.0, -128000.0)
	var spacing_m := Vector2(1000.0, 1000.0)
	var size_px := Vector2i(321, 257)
	var heights := PackedFloat32Array()
	var dry := PackedByteArray()
	var monsoon := PackedByteArray()

	func load_from_folder(folder: String) -> bool:
		var meta_file := FileAccess.open(folder.path_join("terrain.json"), FileAccess.READ)
		if meta_file == null:
			return false
		var meta: Variant = JSON.parse_string(meta_file.get_as_text())
		if meta is Dictionary:
			var nw: Array = meta.get("northwest_sample_xz_m", [-160000.0, -128000.0])
			var sp: Array = meta.get("sample_spacing_m", [1000.0, 1000.0])
			var sz: Array = meta.get("raster_size_px", [321, 257])
			origin_xz = Vector2(float(nw[0]), float(nw[1]))
			spacing_m = Vector2(float(sp[0]), float(sp[1]))
			size_px = Vector2i(int(sz[0]), int(sz[1]))

		var elev_img := Image.load_from_file(ProjectSettings.globalize_path(folder.path_join("elevation-m.exr")))
		var dry_img := Image.load_from_file(ProjectSettings.globalize_path(folder.path_join("water-dry.png")))
		var mon_img := Image.load_from_file(ProjectSettings.globalize_path(folder.path_join("water-monsoon.png")))
		if elev_img == null or dry_img == null or mon_img == null:
			return false
		elev_img.convert(Image.FORMAT_RF)
		dry_img.convert(Image.FORMAT_L8)
		mon_img.convert(Image.FORMAT_L8)

		var total := size_px.x * size_px.y
		heights.resize(total)
		dry.resize(total)
		monsoon.resize(total)
		for z in size_px.y:
			for x in size_px.x:
				var idx := z * size_px.x + x
				heights[idx] = elev_img.get_pixel(x, z).r
				dry[idx] = dry_img.get_pixel(x, z).r8
				monsoon[idx] = mon_img.get_pixel(x, z).r8
		return true

	func height_at(xz: Vector2) -> float:
		if heights.is_empty():
			return 0.0
		var fx := clampf((xz.x - origin_xz.x) / spacing_m.x, 0.0, float(size_px.x - 1))
		var fz := clampf((xz.y - origin_xz.y) / spacing_m.y, 0.0, float(size_px.y - 1))
		var ix := mini(int(floorf(fx)), size_px.x - 2)
		var iz := mini(int(floorf(fz)), size_px.y - 2)
		var tx := fx - float(ix)
		var tz := fz - float(iz)
		var h00 := heights[iz * size_px.x + ix]
		var h10 := heights[iz * size_px.x + ix + 1]
		var h01 := heights[(iz + 1) * size_px.x + ix]
		var h11 := heights[(iz + 1) * size_px.x + ix + 1]
		# Match TerrainMesh triangle split (a, a+1, b) and (a+1, b+1, b)
		if tx + tz <= 1.0:
			return h00 + tx * (h10 - h00) + tz * (h01 - h00)
		return h11 + (1.0 - tx) * (h01 - h11) + (1.0 - tz) * (h10 - h11)

	func grade_at(xz: Vector2) -> float:
		var eps := 50.0
		var hx0 := height_at(xz - Vector2(eps, 0.0))
		var hx1 := height_at(xz + Vector2(eps, 0.0))
		var hz0 := height_at(xz - Vector2(0.0, eps))
		var hz1 := height_at(xz + Vector2(0.0, eps))
		var dx := (hx1 - hx0) / (2.0 * eps)
		var dz := (hz1 - hz0) / (2.0 * eps)
		return sqrt(dx * dx + dz * dz)

	func water_code_at(xz: Vector2) -> int:
		if dry.is_empty():
			return 0
		var ix := clampi(roundi((xz.x - origin_xz.x) / spacing_m.x), 0, size_px.x - 1)
		var iz := clampi(roundi((xz.y - origin_xz.y) / spacing_m.y), 0, size_px.y - 1)
		var idx := iz * size_px.x + ix
		var wd := int(dry[idx])
		if wd != 0:
			return wd
		return int(monsoon[idx])


var _canvas: MapCanvas
var _seed_spin: SpinBox
var _density_slider: HSlider
var _density_value_lbl: Label
var _pattern_opt: OptionButton
var _grade_slider: HSlider
var _grade_value_lbl: Label
var _stats_label: RichTextLabel
var _inspector_label: RichTextLabel
var _status_label: Label
var _layer_checks: Dictionary = {}

var _sampler := FallbackTerrainSampler.new()
var _runner_script: Script = null
var _current_layout: Dictionary = {}
var _backbone_data: Dictionary = {}
var _capture_path := ""


func _ready() -> void:
	get_window().title = "Borderline | Gulf Port City Layout Preview"
	_parse_capture_arg()
	_build_ui()
	_load_terrain_assets()
	_load_or_regenerate(true)

	if not _capture_path.is_empty():
		_run_capture_and_quit()


func _parse_capture_arg() -> void:
	var args := OS.get_cmdline_user_args()
	for i in args.size():
		var arg := args[i]
		if arg.begins_with("--capture="):
			_capture_path = arg.substr("--capture=".length()).strip_edges()
			break
		elif arg == "--capture" and i + 1 < args.size():
			_capture_path = args[i + 1].strip_edges()
			break


func _run_capture_and_quit() -> void:
	for _i in 4:
		await get_tree().process_frame
	var img := get_viewport().get_texture().get_image()
	if img != null:
		var out_path := _capture_path
		if out_path.begins_with("res://") or out_path.begins_with("user://"):
			out_path = ProjectSettings.globalize_path(out_path)
		elif not out_path.is_absolute_path():
			out_path = ProjectSettings.globalize_path("res://").path_join(out_path)
		var dir_err := DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
		if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
			push_warning("Could not create capture directory: %s" % out_path.get_base_dir())
		var err := img.save_png(out_path)
		if err != OK:
			push_error("Failed to save capture PNG to %s: %s" % [out_path, error_string(err)])
	get_tree().quit(0)


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = BG_MAIN
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	add_child(margin)

	var root_hbox := HBoxContainer.new()
	root_hbox.add_theme_constant_override("separation", 12)
	margin.add_child(root_hbox)

	# Left sidebar (compact enough to fit 1600x960 cleanly without vertical scrollbar)
	var sidebar_panel := PanelContainer.new()
	sidebar_panel.custom_minimum_size.x = 348.0
	var style := StyleBoxFlat.new()
	style.bg_color = BG_PANEL
	style.border_color = Color("#243944")
	style.set_border_width_all(1)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(10)
	sidebar_panel.add_theme_stylebox_override("panel", style)
	root_hbox.add_child(sidebar_panel)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sidebar_panel.add_child(scroll)

	var side := VBoxContainer.new()
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.size_flags_vertical = Control.SIZE_EXPAND_FILL
	side.add_theme_constant_override("separation", 4)
	scroll.add_child(side)

	_add_label(side, "Gulf Port City Layout", 18, TEXT_PRIMARY)
	_add_label(side, "Parish & Muller L-system + CityBlocks preview", 11, TEXT_MUTED)
	side.add_child(HSeparator.new())

	# Generator Controls
	_add_label(side, "GENERATOR PARAMETERS", 10, TEXT_ACCENT)

	var seed_row := HBoxContainer.new()
	seed_row.add_theme_constant_override("separation", 6)
	side.add_child(seed_row)
	var seed_lbl := _add_label(seed_row, "Seed", 12, TEXT_PRIMARY)
	seed_lbl.custom_minimum_size.x = 42.0
	_seed_spin = SpinBox.new()
	_seed_spin.min_value = 0
	_seed_spin.max_value = 2147483647
	_seed_spin.value = DEFAULT_SEED
	_seed_spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seed_row.add_child(_seed_spin)
	var regen_btn := Button.new()
	regen_btn.text = "Regenerate"
	regen_btn.pressed.connect(_regenerate)
	seed_row.add_child(regen_btn)

	# Density Scale slider (single compact row)
	var dens_row := HBoxContainer.new()
	dens_row.add_theme_constant_override("separation", 6)
	side.add_child(dens_row)
	var d_lbl := _add_label(dens_row, "Density", 12, TEXT_PRIMARY)
	d_lbl.custom_minimum_size.x = 56.0
	_density_slider = HSlider.new()
	_density_slider.min_value = 0.4
	_density_slider.max_value = 1.6
	_density_slider.step = 0.05
	_density_slider.value = 1.0
	_density_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_density_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_density_slider.value_changed.connect(func(v: float) -> void:
		_density_value_lbl.text = "%.2fx" % v
	)
	dens_row.add_child(_density_slider)
	_density_value_lbl = _add_label(dens_row, "1.00x", 12, TEXT_ACCENT)
	_density_value_lbl.custom_minimum_size.x = 42.0
	_density_value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	# Pattern dropdown
	var pat_row := HBoxContainer.new()
	pat_row.add_theme_constant_override("separation", 6)
	side.add_child(pat_row)
	var p_lbl := _add_label(pat_row, "Pattern", 12, TEXT_PRIMARY)
	p_lbl.custom_minimum_size.x = 56.0
	_pattern_opt = OptionButton.new()
	_pattern_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for p in PATTERNS:
		_pattern_opt.add_item(p)
	pat_row.add_child(_pattern_opt)

	# Max Grade % slider (single compact row)
	var grade_row := HBoxContainer.new()
	grade_row.add_theme_constant_override("separation", 6)
	side.add_child(grade_row)
	var g_lbl := _add_label(grade_row, "Max Grade", 12, TEXT_PRIMARY)
	g_lbl.custom_minimum_size.x = 68.0
	_grade_slider = HSlider.new()
	_grade_slider.min_value = 4.0
	_grade_slider.max_value = 15.0
	_grade_slider.step = 0.5
	_grade_slider.value = 10.0
	_grade_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grade_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_grade_slider.value_changed.connect(func(v: float) -> void:
		_grade_value_lbl.text = "%.1f%%" % v
	)
	grade_row.add_child(_grade_slider)
	_grade_value_lbl = _add_label(grade_row, "10.0%", 12, TEXT_ACCENT)
	_grade_value_lbl.custom_minimum_size.x = 42.0
	_grade_value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	side.add_child(HSeparator.new())
	_add_label(side, "VISUAL LAYERS", 10, TEXT_ACCENT)
	var layer_grid := GridContainer.new()
	layer_grid.columns = 2
	layer_grid.add_theme_constant_override("h_separation", 6)
	layer_grid.add_theme_constant_override("v_separation", 1)
	side.add_child(layer_grid)
	var layer_defs := [
		["terrain_water", "Terrain & Water", true],
		["control_map", "Control Map", true],
		["approved_backbone", "Approved Backbone", true],
		["city_streets", "City Streets", true],
		["junctions", "Junctions & Pins", true],
		["closed_blocks", "Closed Blocks", true],
		["block_envelopes", "Block Envelopes", false],
	]
	for ld in layer_defs:
		var cb := CheckBox.new()
		cb.text = str(ld[1])
		cb.button_pressed = bool(ld[2])
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cb.add_theme_font_size_override("font_size", 11)
		var key := str(ld[0])
		cb.toggled.connect(func(on: bool) -> void:
			_canvas.set_layer_visible(key, on)
		)
		layer_grid.add_child(cb)
		_layer_checks[key] = cb

	side.add_child(HSeparator.new())
	_add_label(side, "CAMERA & EXPORT", 10, TEXT_ACCENT)
	var cam_row := HBoxContainer.new()
	cam_row.add_theme_constant_override("separation", 6)
	side.add_child(cam_row)
	var fit_gp := Button.new()
	fit_gp.text = "Fit Gulf Port"
	fit_gp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fit_gp.pressed.connect(func() -> void: _canvas.fit_gulf_port())
	cam_row.add_child(fit_gp)

	var fit_reg := Button.new()
	fit_reg.text = "Fit Regional"
	fit_reg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fit_reg.pressed.connect(func() -> void: _canvas.fit_regional())
	cam_row.add_child(fit_reg)

	var export_btn := Button.new()
	export_btn.text = "Export JSON"
	export_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	export_btn.pressed.connect(_export_current_json)
	cam_row.add_child(export_btn)

	_status_label = _add_label(side, "Ready.", 11, TEXT_MUTED)
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	side.add_child(HSeparator.new())
	_add_label(side, "LAYOUT STATS", 10, TEXT_ACCENT)
	_stats_label = _add_rich_panel(side, 80.0)

	side.add_child(HSeparator.new())
	_add_label(side, "SELECTED ITEM INSPECTOR", 10, TEXT_ACCENT)
	_inspector_label = _add_rich_panel(side, 88.0)
	_inspector_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_inspector_label.text = "[color=#9ab0b8]Left-click any node, street edge, block polygon, or control zone on the map to inspect.[/color]"

	# Right Main Canvas
	var canvas_frame := PanelContainer.new()
	canvas_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var cstyle := StyleBoxFlat.new()
	cstyle.bg_color = Color("#0c151b")
	cstyle.border_color = Color("#243944")
	cstyle.set_border_width_all(1)
	cstyle.set_corner_radius_all(6)
	canvas_frame.add_theme_stylebox_override("panel", cstyle)
	root_hbox.add_child(canvas_frame)

	_canvas = MapCanvas.new()
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.item_selected.connect(_on_item_selected)
	canvas_frame.add_child(_canvas)


func _load_terrain_assets() -> void:
	_sampler.load_from_folder(TERRAIN_FOLDER)

	var reg_img := Image.load_from_file(ProjectSettings.globalize_path(TERRAIN_FOLDER.path_join("preview.png")))
	var reg_tex: Texture2D = ImageTexture.create_from_image(reg_img) if reg_img != null and not reg_img.is_empty() else null

	var loc_bounds := Rect2(-68000.0, 20000.0, 25000.0, 20000.0)
	var loc_tex := _build_local_terrain_texture(loc_bounds, 250, 200)

	var bp_file := FileAccess.open(TERRAIN_FOLDER.path_join("backbone-proposal.json"), FileAccess.READ)
	if bp_file != null:
		var parsed: Variant = JSON.parse_string(bp_file.get_as_text())
		if parsed is Dictionary:
			_backbone_data = parsed

	var reg_bounds := Rect2(-160000.0, -128000.0, 320000.0, 256000.0)
	_canvas.set_terrain_assets(reg_tex, reg_bounds, loc_tex, loc_bounds, _backbone_data, _sampler)


func _build_local_terrain_texture(bounds: Rect2, w_px: int, h_px: int) -> ImageTexture:
	if _sampler.heights.is_empty():
		return null
	var bytes := PackedByteArray()
	bytes.resize(w_px * h_px * 3)
	for py in h_px:
		for px in w_px:
			var xz := bounds.position + Vector2((float(px) + 0.5) / float(w_px), (float(py) + 0.5) / float(h_px)) * bounds.size
			var h := _sampler.height_at(xz)
			var wc := _sampler.water_code_at(xz)
			var grade := _sampler.grade_at(xz)
			var col := _shade_local_cell(h, wc, grade, xz)
			var offset := (py * w_px + px) * 3
			bytes[offset] = col.r8
			bytes[offset + 1] = col.g8
			bytes[offset + 2] = col.b8
	var img := Image.create_from_data(w_px, h_px, false, Image.FORMAT_RGB8, bytes)
	return ImageTexture.create_from_image(img)


func _shade_local_cell(h: float, wc: int, grade: float, xz: Vector2) -> Color:
	if wc == 1:
		return Color("#1b4f68").lerp(Color("#12364a"), clampf(-h / 40.0, 0.0, 1.0))
	if wc == 2:
		return Color("#286e82")
	if wc == 3:
		return Color("#2f839c")
	if wc == 4:
		return Color("#3d7c79")

	var col: Color
	if h < 4.0:
		col = Color("#3d584b").lerp(Color("#4c6a57"), clampf(h / 4.0, 0.0, 1.0))
	elif h < 20.0:
		col = Color("#4c6a57").lerp(Color("#607958"), clampf((h - 4.0) / 16.0, 0.0, 1.0))
	elif h < 80.0:
		col = Color("#607958").lerp(Color("#546148"), clampf((h - 20.0) / 60.0, 0.0, 1.0))
	else:
		col = Color("#546148").lerp(Color("#6c6257"), clampf((h - 80.0) / 160.0, 0.0, 1.0))

	# Subtle NW hillshade
	var h_w := _sampler.height_at(xz - Vector2(100.0, 0.0))
	var h_n := _sampler.height_at(xz - Vector2(0.0, 100.0))
	var shade := clampf(((h - h_w) + (h - h_n)) / 18.0, -0.22, 0.20)
	col = (col * (1.0 + shade)).clamp()

	# Slope shading for steep terrain (> 8% amber, > 12% terracotta)
	if grade > 0.08:
		var t := clampf((grade - 0.08) / 0.08, 0.0, 1.0)
		col = col.lerp(Color("#8c4a38"), t * 0.65)
	return col


func _regenerate() -> void:
	_load_or_regenerate(false)


func _load_or_regenerate(allow_prebaked: bool) -> void:
	var seed_val := int(_seed_spin.value)
	var density := float(_density_slider.value)
	var pat_idx := _pattern_opt.selected
	var pat_text: String = PATTERNS[pat_idx] if pat_idx >= 0 and pat_idx < PATTERNS.size() else "District Default"
	var pattern_override: String = "" if pat_text == "District Default" else pat_text
	var max_grade_pct := float(_grade_slider.value)

	if allow_prebaked and seed_val == DEFAULT_SEED and is_equal_approx(density, 1.0) and pattern_override.is_empty() and is_equal_approx(max_grade_pct, 10.0):
		var t0 := Time.get_ticks_usec()
		var prebaked := _try_load_prebaked_json(PREBAKED_JSON_PATH)
		if not prebaked.is_empty():
			var load_ms := (Time.get_ticks_usec() - t0) / 1000.0
			_current_layout = prebaked
			_canvas.set_layout(_current_layout)
			_update_stats_panel()
			_status_label.text = "Loaded pre-baked Gulf Port (seed %d) in %.1f ms (gen %.1f ms)." % [
				seed_val, load_ms, float(_current_layout.get("generation_ms", 0.0)),
			]
			return

	if _runner_script == null and ResourceLoader.exists(RUNNER_PATH):
		_runner_script = load(RUNNER_PATH)

	if _runner_script != null and _runner_script.has_method("generate_gulf_port"):
		var overrides := {
			"density_scale": density,
			"pattern_override": pattern_override,
			"max_grade_override": -1.0 if is_equal_approx(max_grade_pct, 10.0) else max_grade_pct * 0.01,
			"max_grade_scale": max_grade_pct / 10.0,
		}
		var result: Variant = _runner_script.call("generate_gulf_port", seed_val, overrides)
		if result is Dictionary and not result.is_empty():
			_current_layout = result
			_canvas.set_layout(_current_layout)
			_update_stats_panel()
			_status_label.text = "Generated Gulf Port (seed %d) in %.1f ms." % [
				seed_val, float(_current_layout.get("generation_ms", 0.0)),
			]
			return

	# Fallback preview before GulfPortRunner lands
	_current_layout = _build_fallback_layout(seed_val, density, pattern_override)
	_canvas.set_layout(_current_layout)
	_update_stats_panel()
	_status_label.text = "Terrain + Backbone preview (waiting for GulfPortRunner)."


func _try_load_prebaked_json(res_path: String) -> Dictionary:
	var f := FileAccess.open(res_path, FileAccess.READ)
	if f == null:
		f = FileAccess.open(ProjectSettings.globalize_path(res_path), FileAccess.READ)
	if f == null:
		return {}
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if parsed is Dictionary and parsed.has("nodes") and parsed.has("edges"):
		return parsed
	return {}


func _build_fallback_layout(seed_val: int, density: float, pattern_override: String) -> Dictionary:
	return {
		"schema_version": 1,
		"seed": seed_val,
		"settlement_id": "port_104_156",
		"settlement_name": "Gulf Port",
		"generation_ms": 0.0,
		"control_map": {
			"district_bounds_xz_m": [-64500.0, 24000.0, 12000.0, 12500.0],
			"density_scale": density,
			"pattern_override": pattern_override,
			"districts": [],
			"exclusions": [],
		},
		"backbone_attachments": [
			{"attachment_id": "gulf_harbor", "xz_m": [-62000.0, 28000.0], "elevation_m": 1.05, "fixed": true},
			{"attachment_id": "gulf_port_west", "xz_m": [-58000.0, 28000.0], "elevation_m": _sampler.height_at(Vector2(-58000.0, 28000.0)), "fixed": true},
			{"attachment_id": "gulf_port_core", "xz_m": [-56000.0, 28000.0], "elevation_m": _sampler.height_at(Vector2(-56000.0, 28000.0)), "fixed": true},
			{"attachment_id": "gulf_port_east", "xz_m": [-54000.0, 28000.0], "elevation_m": _sampler.height_at(Vector2(-54000.0, 28000.0)), "fixed": true},
		],
		"backbone_polylines": [],
		"nodes": [],
		"edges": [],
		"blocks": [],
		"stats": {},
	}


func _update_stats_panel() -> void:
	var nodes_arr := MapCanvas._as_array(_current_layout.get("nodes", []))
	var edges_arr := MapCanvas._as_array(_current_layout.get("edges", []))
	var blocks_arr := MapCanvas._as_array(_current_layout.get("blocks", []))

	var junctions := 0
	for n in nodes_arr:
		if n is Dictionary and bool(n.get("is_junction", int(n.get("degree", 0)) >= 3)):
			junctions += 1

	var class_counts := {"backbone": 0, "arterial": 0, "collector": 0, "local": 0}
	for e in edges_arr:
		if e is Dictionary:
			var cls := str(e.get("road_class", "local"))
			class_counts[cls] = int(class_counts.get(cls, 0)) + 1

	var direct_count := 0
	var strips_count := 0
	for b in blocks_arr:
		if b is Dictionary:
			if str(b.get("city_blocks_mode", "")) == "direct_rect":
				direct_count += 1
			else:
				strips_count += 1

	var gen_ms := float(_current_layout.get("generation_ms", 0.0))
	var stats: Dictionary = _current_layout.get("stats", {})
	var validation: Dictionary = _current_layout.get("validation", {})
	var valid_str := ""
	if validation.has("ok") or stats.has("validation_ok"):
		var ok_val := bool(validation.get("ok", stats.get("validation_ok", false)))
		valid_str = "  ·  Graph: %s" % ("[color=#6ce0c7]OK[/color]" if ok_val else "[color=#ef6f7a]ERR[/color]")

	_stats_label.text = (
		"[color=#e9efeb]Nodes:[/color] %d   [color=#e9efeb]Junctions:[/color] %d\n" +
		"[color=#e9efeb]Edges:[/color] %d  (BB %d · Art %d · Col %d · Loc %d)\n" +
		"[color=#e9efeb]Blocks:[/color] %d  (DirectRect %d · Strips %d)\n" +
		"[color=#e9efeb]Gen time:[/color] %.1f ms%s"
	) % [
		nodes_arr.size(), junctions,
		edges_arr.size(), class_counts["backbone"], class_counts["arterial"], class_counts["collector"], class_counts["local"],
		blocks_arr.size(), direct_count, strips_count,
		gen_ms, valid_str,
	]


func _on_item_selected(item: Dictionary) -> void:
	var kind := str(item.get("kind", ""))
	var data: Dictionary = item.get("data", {})
	if kind.is_empty() or data.is_empty():
		_inspector_label.text = "[color=#9ab0b8]Nothing selected.[/color]"
		return

	if kind == "node" or kind == "attachment":
		var xz := MapCanvas._parse_vec2(data.get("xz_m", [0.0, 0.0]))
		var nid := str(data.get("id", data.get("attachment_id", "")))
		var att := str(data.get("attachment_id", data.get("backbone_attachment_id", data.get("backbone_node_id", ""))))
		var dist_id := str(data.get("district_id", "-"))
		var flags := _format_flags(data.get("needs_local_data", []))
		_inspector_label.text = (
			"[b][color=#6ce0c7]%s[/color][/b]  [color=#9ab0b8](%s)[/color]\n" +
			"Pos: (%.1f, %.1f) m  ·  Elev: %.2f m\n" +
			"Degree: %d  ·  Junction: %s  ·  District: %s\n" +
			"Attachment ID: %s\n" +
			"Survey flags: %s"
		) % [
			nid, kind.capitalize(),
			xz.x, xz.y, float(data.get("elevation_m", 0.0)),
			int(data.get("degree", 0)), str(data.get("is_junction", false)), dist_id if not dist_id.is_empty() else "-",
			"-" if att.is_empty() else att,
			flags,
		]
	elif kind == "edge":
		var eid := str(data.get("id", ""))
		var cls := str(data.get("road_class", ""))
		var flags := _format_flags(data.get("needs_local_data", []))
		var max_g := float(data.get("max_grade", data.get("max_screened_grade", 0.0)))
		var min_e := float(data.get("min_elevation_m", data.get("min_screened_elevation_m", 0.0)))
		_inspector_label.text = (
			"[b][color=#f4c063]%s[/color][/b]  [color=#9ab0b8](Street Edge)[/color]\n" +
			"Class: %s  ·  Length: %.1f m  ·  Width: %.1f m\n" +
			"Nodes: %s ↔ %s\n" +
			"Max Grade: %.1f%%  ·  Min Elev: %.1f m\n" +
			"Backbone Link: %s\n" +
			"Survey flags: %s"
		) % [
			eid, cls, float(data.get("length_m", 0.0)), float(data.get("width_m", 0.0)),
			str(data.get("from_node_id", "")), str(data.get("to_node_id", "")),
			max_g * 100.0,
			min_e,
			str(data.get("backbone_link_id", "-")) if not str(data.get("backbone_link_id", "")).is_empty() else "-",
			flags,
		]
	elif kind == "block":
		var bid := str(data.get("id", ""))
		var cent := MapCanvas._parse_vec2(data.get("centroid_xz_m", [0.0, 0.0]))
		var frontage := PackedStringArray()
		for fid in MapCanvas._as_array(data.get("frontage_edge_ids", [])):
			frontage.append(str(fid))
		var cb_in: Dictionary = data.get("city_blocks_input", {})
		var flags := _format_flags(data.get("needs_local_data", []))
		_inspector_label.text = (
			"[b][color=#45d9b2]%s[/color][/b]  [color=#9ab0b8](Closed Block)[/color]\n" +
			"Centroid: (%.1f, %.1f) m  ·  Area: %.0f m²\n" +
			"Mode: %s  ·  District: %s\n" +
			"Strips: %d  ·  Frontage X: %s\n" +
			"Frontage Edges (%d): %s\n" +
			"Survey flags: %s"
		) % [
			bid, cent.x, cent.y, float(data.get("area_m2", 0.0)),
			str(data.get("city_blocks_mode", "")), str(data.get("district_id", "-")),
			MapCanvas._as_array(cb_in.get("frontage_strips", [])).size(),
			str(cb_in.get("frontage_along_x", false)),
			frontage.size(), ", ".join(frontage.slice(0, 6)) + ("..." if frontage.size() > 6 else ""),
			flags,
		]
	else:
		var title := str(data.get("name", data.get("id", kind)))
		_inspector_label.text = "[b]%s[/b] (%s)\n%s" % [title, kind, JSON.stringify(data)]


func _format_flags(raw_flags: Variant) -> String:
	var arr := MapCanvas._as_array(raw_flags)
	if arr.is_empty():
		return "none"
	var parts := PackedStringArray()
	for f in arr:
		parts.append(str(f))
	return ", ".join(parts)


func _export_current_json() -> void:
	var seed_val := int(_seed_spin.value)
	var out_res := "res://exports/gulf_port_layout_%d.json" % seed_val
	if _runner_script != null and _runner_script.has_method("export_json"):
		var ok: Variant = _runner_script.call("export_json", _current_layout, out_res)
		if ok == true or ok == OK:
			_status_label.text = "Exported %s" % out_res
			return
	var abs_path := ProjectSettings.globalize_path(out_res)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var file := FileAccess.open(abs_path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(_current_layout, "\t"))
		_status_label.text = "Exported %s" % out_res
	else:
		_status_label.text = "Failed to write %s" % out_res


func _add_label(parent: Control, text_val: String, font_size: int, color: Color) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_color", color)
	parent.add_child(lbl)
	return lbl


func _add_rich_panel(parent: Control, min_h: float) -> RichTextLabel:
	var rtl := RichTextLabel.new()
	rtl.bbcode_enabled = true
	rtl.fit_content = false
	rtl.scroll_active = true
	rtl.selection_enabled = true
	rtl.custom_minimum_size.y = min_h
	rtl.add_theme_font_size_override("normal_font_size", 12)
	rtl.add_theme_font_size_override("bold_font_size", 12)
	var box := StyleBoxFlat.new()
	box.bg_color = Color("#0e181e")
	box.border_color = Color("#22343e")
	box.set_border_width_all(1)
	box.set_corner_radius_all(4)
	box.set_content_margin_all(7)
	rtl.add_theme_stylebox_override("normal", box)
	parent.add_child(rtl)
	return rtl
