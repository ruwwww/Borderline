extends Control

const Terrain = preload("res://addons/regional_terrain/regional_terrain.gd")
const Planning = preload("res://addons/regional_planning/settlement_network.gd")
const Preview = preload("terrain_preview.gd")
const NetworkCanvas = preload("network_canvas.gd")
const REVIEW_PATH := "user://regional_terrain_reviews_v%d.cfg" % Terrain.VERSION
const PRESET_SIZES := [Vector2i(144, 112), Vector2i(192, 144), Vector2i(256, 192)]

class MapCanvas extends Control:
	var texture: Texture2D
	var extent_km: Vector2

	func _draw() -> void:
		if texture == null:
			return
		var pixels_per_km := minf(size.x / extent_km.x, size.y / extent_km.y)
		var map_size := extent_km * pixels_per_km
		var rect := Rect2((size - map_size) * 0.5, map_size)
		draw_texture_rect(texture, rect, false)
		draw_rect(rect, Color("#54727a"), false)
		var font := ThemeDB.fallback_font
		var north := rect.position + Vector2(16, 28)
		draw_string_outline(font, north, "↑ N", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 5, Color("#14242d"))
		draw_string(font, north, "↑ N", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color.WHITE)
		var km := 20 if extent_km.x >= 100.0 else 10
		var start := rect.position + Vector2(16, map_size.y - 23.0)
		var end := start + Vector2(km * pixels_per_km, 0)
		draw_line(start, end, Color("#14242d"), 6.0)
		draw_line(start, end, Color.WHITE, 2.0)
		var label := Vector2(start.x, start.y - 6.0)
		draw_string_outline(font, label, "%d km" % km, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, 5, Color("#14242d"))
		draw_string(font, label, "%d km" % km, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color.WHITE)

var _settings: Dictionary[String, SpinBox] = {}
var _grid: Terrain.Grid
var _tabs: TabContainer
var _map: MapCanvas
var _network_map: NetworkCanvas
var _network_plan: Planning.Plan
var _network_header: Label
var _network_details: Label
var _metrics: Label
var _status: Label
var _wet: CheckButton
var _shortlist: OptionButton
var _note: TextEdit
var _export_dialog: FileDialog
var _reviews := ConfigFile.new()
var _review_keys := PackedStringArray()
var _preferred := ""
var _view_3d: SubViewportContainer
var _relief: MeshInstance3D
var _camera: Camera3D
var _azimuth := -0.7
var _pitch := 0.72
var _distance := 113.0
var _relief_current := false
var _busy := false
var _worker := Thread.new()

func _ready() -> void:
	get_window().title = "Borderline | Regional Terrain Lab v%d · Network" % Terrain.VERSION
	_build_layout()
	var loaded := _reviews.load(REVIEW_PATH)
	if loaded != OK and loaded != ERR_FILE_NOT_FOUND:
		_status.text = "Couldn't read saved reviews (%s)." % error_string(loaded)
	_preferred = str(_reviews.get_value("review", "preferred", ""))
	_refresh_shortlist()
	var initial: Dictionary = Terrain.DEFAULTS
	if _reviews.has_section_key(_preferred, "settings"):
		initial = _reviews.get_value(_preferred, "settings")
	_set_settings(initial)
	_generate()

func _exit_tree() -> void:
	if _worker.is_started():
		_worker.wait_to_finish()

func _build_layout() -> void:
	var backdrop := ColorRect.new()
	backdrop.color = Color("#111d23")
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	add_child(margin)
	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", 16)
	margin.add_child(body)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.x = 298
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	var controls := VBoxContainer.new()
	controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	controls.add_theme_constant_override("separation", 6)
	scroll.add_child(controls)
	_label(controls, "Regional Terrain Lab", 23)
	var presets := OptionButton.new()
	presets.add_item("Gulf & Floodplain    144 × 112 km")
	presets.add_item("Extended Mainland    192 × 144 km")
	presets.add_item("Greater Region    256 × 192 km")
	presets.add_item("Custom dimensions")
	controls.add_child(presets)
	presets.item_selected.connect(func(index: int) -> void:
		if index < PRESET_SIZES.size() and not _busy:
			_apply_inputs()
			var dimensions: Vector2i = PRESET_SIZES[index]
			_settings["width_km"].value = dimensions.x
			_settings["depth_km"].value = dimensions.y
			_generate()
	)
	_add_setting(controls, "Width (km)", "width_km", 64, 320)
	_add_setting(controls, "Depth (km)", "depth_km", 48, 256)
	_add_setting(controls, "Seed", "seed", 0, 2147483647)
	_add_setting(controls, "Map rotation (°)", "rotation", -25, 30)
	_add_setting(controls, "Ocean target (%)", "ocean_percent", 14, 38)
	_add_setting(controls, "Relief strength (%)", "relief_percent", 45, 160)
	_add_setting(controls, "Erosion passes", "erosion_passes", 0, 8)
	_add_setting(controls, "Lake cap (% land)", "lake_limit_percent", 0, 10, 0.1)
	_add_setting(controls, "Flood spread (%)", "flood_percent", 0, 160)
	_settings["width_km"].value_changed.connect(func(_value: float) -> void: _sync_preset(presets))
	_settings["depth_km"].value_changed.connect(func(_value: float) -> void: _sync_preset(presets))
	var generation := HBoxContainer.new()
	controls.add_child(generation)
	_button(generation, "Generate", _generate_from_controls)
	_button(generation, "New seed ↻", _reroll)
	controls.add_child(HSeparator.new())
	_label(controls, "Terrain review", 18)
	_shortlist = OptionButton.new()
	_shortlist.clip_text = true
	_shortlist.item_selected.connect(_restore)
	controls.add_child(_shortlist)
	_note = TextEdit.new()
	_note.placeholder_text = "Notes for the current terrain"
	_note.custom_minimum_size.y = 64
	_note.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	controls.add_child(_note)
	var review := HBoxContainer.new()
	controls.add_child(review)
	_button(review, "Save to shortlist", _save_review.bind(false))
	_button(review, "Mark preferred", _save_review.bind(true))
	_status = _label(controls, "", 13)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	var workspace := VBoxContainer.new()
	workspace.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	workspace.add_theme_constant_override("separation", 8)
	body.add_child(workspace)
	var toolbar := HBoxContainer.new()
	workspace.add_child(toolbar)
	_metrics = _label(toolbar, "", 15)
	_metrics.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_metrics.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_wet = CheckButton.new()
	_wet.text = "Monsoon"
	_wet.button_pressed = true
	_wet.toggled.connect(func(_enabled: bool) -> void: _update_previews())
	toolbar.add_child(_wet)
	var export_button := Button.new()
	export_button.text = "Export current…"
	export_button.pressed.connect(_start_export)
	toolbar.add_child(export_button)
	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	workspace.add_child(_tabs)
	_map = MapCanvas.new()
	_map.name = "2D Map"
	_tabs.add_child(_map)
	_build_relief_view()
	_build_network_view()
	_tabs.tab_changed.connect(func(_tab: int) -> void: _update_relief())
	var legend := HFlowContainer.new()
	legend.add_theme_constant_override("h_separation", 14)
	workspace.add_child(legend)
	_legend(legend, "Gulf", "#347a8a")
	_legend(legend, "Permanent lake", "#4195a0")
	_legend(legend, "River", "#4eabba")
	_legend(legend, "Seasonal water", "#69ac9a")
	_legend(legend, "Low plain", "#c7c89b")
	_legend(legend, "Uplands", "#415950")
	_export_dialog = FileDialog.new()
	_export_dialog.title = "Choose an export folder"
	_export_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_export_dialog.current_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	_export_dialog.dir_selected.connect(_export)
	add_child(_export_dialog)

func _build_relief_view() -> void:
	var panel := VBoxContainer.new()
	panel.name = "3D Relief"
	_tabs.add_child(panel)
	var hint := _label(panel, "Drag to orbit · Scroll to zoom · %.0f× vertical exaggeration" % Preview.VERTICAL_EXAGGERATION, 14)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_view_3d = SubViewportContainer.new()
	_view_3d.stretch = true
	_view_3d.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_view_3d.gui_input.connect(_orbit)
	panel.add_child(_view_3d)
	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	_view_3d.add_child(viewport)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("#20343f")
	environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.environment.ambient_light_color = Color("#c1daeb")
	environment.environment.ambient_light_energy = 0.55
	viewport.add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, -35, 0)
	sun.light_color = Color("#f8ebd9")
	sun.light_energy = 0.85
	viewport.add_child(sun)
	_relief = MeshInstance3D.new()
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.95
	_relief.material_override = material
	viewport.add_child(_relief)
	_camera = Camera3D.new()
	_camera.fov = 49.0
	_camera.current = true
	viewport.add_child(_camera)
	_update_camera()

func _build_network_view() -> void:
	var panel := VBoxContainer.new()
	panel.name = "Settlements & Network"
	_tabs.add_child(panel)
	var toolbar := HBoxContainer.new()
	panel.add_child(toolbar)
	_network_header = _label(toolbar, "", 14)
	_network_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_network_header.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_network_map = NetworkCanvas.new()
	_network_map.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_network_map.inspected.connect(_show_network_details)
	var fit := Button.new()
	fit.text = "Fit map"
	fit.pressed.connect(_network_map.reset_inspection)
	toolbar.add_child(fit)
	panel.add_child(_network_map)
	_network_details = _label(panel, "", 13)
	_network_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_show_network_details("")
	var legend := HFlowContainer.new()
	legend.add_theme_constant_override("h_separation", 13)
	panel.add_child(legend)
	_legend(legend, "Main corridor", "#ffda85")
	_legend(legend, "Regional road", "#e5aa67")
	_legend(legend, "Ferry", "#72d9ed")
	_legend(legend, "River crossing", "#f7eee2")

func _show_network_details(description: String) -> void:
	_network_details.text = "Click a place or route to inspect · Scroll to zoom · Right drag to pan" if description.is_empty() else description

func _add_setting(parent: Control, title: String, key: String, minimum: int, maximum: int, step: float = 1.0) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	_label(row, title, 15).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var input := SpinBox.new()
	input.min_value = minimum
	input.max_value = maximum
	input.step = step
	if key == "lake_limit_percent":
		input.tooltip_text = "Maximum share of land covered by permanent lakes. 0 disables lakes."
	input.custom_minimum_size.x = 115
	input.select_all_on_focus = true
	input.get_line_edit().text_changed.connect(func(_value: String) -> void: _mark_draft())
	input.value_changed.connect(func(_value: float) -> void: _mark_draft())
	row.add_child(input)
	_settings[key] = input

func _label(parent: Control, title: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = title
	label.add_theme_font_size_override("font_size", font_size)
	parent.add_child(label)
	return label

func _legend(parent: Control, title: String, swatch_color: String) -> void:
	var entry := HBoxContainer.new()
	parent.add_child(entry)
	var swatch := ColorRect.new()
	swatch.color = Color(swatch_color)
	swatch.custom_minimum_size = Vector2(13, 13)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	entry.add_child(swatch)
	_label(entry, title, 13)

func _button(parent: Control, title: String, action: Callable) -> void:
	var button := Button.new()
	button.text = title
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.pressed.connect(action)
	parent.add_child(button)

func _set_settings(config: Dictionary) -> void:
	for key in _settings:
		_settings[key].value = config.get(key, Terrain.DEFAULTS[key])

func _sync_preset(presets: OptionButton) -> void:
	var dimensions := Vector2i(int(_settings["width_km"].value), int(_settings["depth_km"].value))
	var index := PRESET_SIZES.find(dimensions)
	presets.select(index if index >= 0 else PRESET_SIZES.size())

func _mark_draft() -> void:
	if _grid != null and not _busy:
		_status.text = "Settings changed. Generate to update the preview."

func _reroll() -> void:
	if _busy:
		return
	_apply_inputs()
	_settings["seed"].value = randi_range(0, 2147483647)
	_generate()

func _generate_from_controls() -> void:
	if _busy:
		return
	_apply_inputs()
	_generate()

func _apply_inputs() -> void:
	for input in _settings.values():
		input.apply()

func _generate() -> void:
	if _busy:
		return
	var settings := {}
	for key in _settings:
		settings[key] = _settings[key].value
	var previous_key := _key(_grid.config) if _grid != null else ""
	_busy = true
	_status.text = "Simulating terrain and planning regional links…"
	var started := _worker.start(_generate_preview.bind(settings))
	if started != OK:
		_status.text = "Couldn't start simulation (%s)." % error_string(started)
		_busy = false
		return
	while _worker.is_alive():
		await get_tree().process_frame
	var result: Dictionary = _worker.wait_to_finish()
	_grid = result.terrain
	_network_plan = result.network
	_metrics.text = "%d × %d km   ·   Ocean %.1f%%   ·   Lakes %.0f km²   ·   Seasonal water %.0f km²   ·   Peak %.0f m" % [
		_grid.config.width_km, _grid.config.depth_km, _grid.ocean_share * 100.0,
		_grid.lake_area_km2, _grid.flood_area_km2, _grid.max_height,
	]
	_network_header.text = "%d places   ·   %.0f km of road corridors   ·   %d river crossings   ·   %d unlinked" % [
		_network_plan.sites.size(), _network_plan.routed_road_km, _network_plan.crossings.size(), _network_plan.disconnected.size(),
	]
	_network_map.reset_inspection()
	_update_previews()
	_refresh_shortlist()
	var key := _key(_grid.config)
	if key != previous_key:
		_note.text = str(_reviews.get_value(key, "note", ""))
	_status.text = "Seed %d · %d m per sample · Lakes %.2f%% of land" % [
		_grid.config.seed, roundi(_grid.spacing_m().x), _grid.lake_land_fraction * 100.0,
	]
	_busy = false

func _generate_preview(settings: Dictionary) -> Dictionary:
	var grid := Terrain.generate(settings)
	return {"terrain": grid, "network": Planning.generate(grid)}

func _update_previews() -> void:
	if _grid == null:
		return
	_map.texture = ImageTexture.create_from_image(Preview.map_image(_grid, _wet.button_pressed))
	_map.extent_km = _grid.extent_m / 1000.0
	_map.queue_redraw()
	_network_map.update_map(_map.texture, _network_plan, _grid.world_bounds())
	_relief_current = false
	_update_relief()

func _update_relief() -> void:
	if _tabs.current_tab != 1 or _relief_current or _grid == null:
		return
	_relief.mesh = Preview.relief_mesh(_grid, _wet.button_pressed)
	_relief_current = true

func _orbit(event: InputEvent) -> void:
	if event is InputEventMouseMotion and (event.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0:
		_azimuth -= event.relative.x * 0.009
		_pitch = clampf(_pitch + event.relative.y * 0.008, 0.18, 1.52)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_distance = maxf(24.0, _distance / 1.12)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_distance = minf(260.0, _distance * 1.12)
		else:
			return
	else:
		return
	_update_camera()
	_view_3d.accept_event()

func _update_camera() -> void:
	var horizontal := cos(_pitch) * _distance
	_camera.position = Vector3(sin(_azimuth) * horizontal, sin(_pitch) * _distance, cos(_azimuth) * horizontal)
	_camera.look_at(Vector3.ZERO)

func _key(settings: Dictionary) -> String:
	return "candidate_" + JSON.stringify(settings).sha256_text().left(16)

func _refresh_shortlist() -> void:
	_shortlist.clear()
	_shortlist.add_item("Saved candidates")
	_shortlist.set_item_disabled(0, true)
	_review_keys.clear()
	_review_keys.append("")
	var current_key := _key(_grid.config) if _grid != null else ""
	var selected := 0
	for key in _reviews.get_sections():
		if not key.begins_with("candidate_") or not _reviews.has_section_key(key, "settings"):
			continue
		var config: Dictionary = _reviews.get_value(key, "settings")
		var marker := "★  " if key == _preferred else ""
		_shortlist.add_item("%sSeed %d · %d × %d · %.1f%% lakes max" % [
			marker, config.seed, config.width_km, config.depth_km, config.lake_limit_percent,
		])
		_review_keys.append(key)
		if current_key == key:
			selected = _review_keys.size() - 1
	_shortlist.select(selected)

func _save_review(preferred: bool) -> void:
	if _grid == null or _busy:
		return
	var key := _key(_grid.config)
	_reviews.set_value(key, "settings", _grid.config)
	_reviews.set_value(key, "note", _note.text.strip_edges())
	if preferred:
		_preferred = key
		_reviews.set_value("review", "preferred", key)
	var result := _reviews.save(REVIEW_PATH)
	_refresh_shortlist()
	if result != OK:
		_status.text = "Couldn't write the review file (%s)." % error_string(result)
	elif preferred:
		_status.text = "Preferred terrain saved. Export this candidate to share it."
	else:
		_status.text = "Preview and note saved to the shortlist."

func _restore(index: int) -> void:
	if index < 1 or _busy:
		return
	var config: Dictionary = _reviews.get_value(_review_keys[index], "settings")
	_set_settings(config)
	_generate()

func _start_export() -> void:
	if _grid != null and not _busy:
		_export_dialog.popup_centered_ratio(0.72)

func _export(parent_dir: String) -> void:
	if _busy or _grid == null:
		return
	_busy = true
	_status.text = "Exporting regional raster…"
	var wet_preview := _wet.button_pressed
	await get_tree().process_frame
	var grid := _grid
	var candidate_key := _key(grid.config)
	var base := parent_dir.path_join("terrain-v%d-%d-%s" % [Terrain.VERSION, grid.config.seed, candidate_key.right(8)])
	var folder := base
	var suffix := 2
	while DirAccess.dir_exists_absolute(folder) or FileAccess.file_exists(folder):
		folder = "%s-%d" % [base, suffix]
		suffix += 1
	var result := DirAccess.make_dir_absolute(folder)
	if result == OK:
		result = _write_export(folder, grid, wet_preview)
	_status.text = "Exported to %s" % folder if result == OK else "Export stopped (%s) at %s" % [error_string(result), folder]
	_busy = false

func _write_export(folder: String, grid: Terrain.Grid, wet_preview: bool) -> Error:
	var elevation := Image.create_from_data(grid.size.x, grid.size.y, false, Image.FORMAT_RF, grid.heights.to_byte_array())
	var result := elevation.save_exr(folder.path_join("elevation-m.exr"), true)
	if result != OK:
		return result
	for season in ["dry", "monsoon"]:
		var mask := grid.dry if season == "dry" else grid.monsoon
		var image := Image.create_from_data(grid.size.x, grid.size.y, false, Image.FORMAT_L8, mask)
		result = image.save_png(folder.path_join("water-%s.png" % season))
		if result != OK:
			return result
	result = Preview.map_image(grid, wet_preview).save_png(folder.path_join("preview.png"))
	if result != OK:
		return result
	var metadata := FileAccess.open(folder.path_join("terrain.json"), FileAccess.WRITE)
	if metadata == null:
		return FileAccess.get_open_error()
	metadata.store_string(JSON.stringify({
		"generator_version": Terrain.VERSION,
		"settings": grid.config,
		"raster_size_px": [grid.size.x, grid.size.y],
		"sample_spacing_m": [grid.spacing_m().x, grid.spacing_m().y],
		"northwest_sample_xz_m": [grid.world_bounds().position.x, grid.world_bounds().position.y],
		"axes": "columns east (+X), rows south (+Z), height up (+Y)",
		"sea_level_m": 0,
		"min_height_m": grid.min_height,
		"max_height_m": grid.max_height,
		"ocean_fraction": grid.ocean_share,
		"lake_area_km2": grid.lake_area_km2,
		"lake_land_fraction": grid.lake_land_fraction,
		"seasonal_water_area_km2": grid.flood_area_km2,
		"eroded_m3": grid.eroded_m3,
		"deposited_m3": grid.deposited_m3,
		"water_codes": {"0": "land", "1": "ocean", "2": "permanent lake", "3": "river", "4": "seasonal water"},
		"preview_season": "monsoon" if wet_preview else "dry",
		"preferred": _preferred == _key(grid.config),
		"review_note": _note.text.strip_edges(),
	}, "\t") + "\n")
	metadata.flush()
	result = metadata.get_error()
	if result != OK:
		return result
	var network_file := FileAccess.open(folder.path_join("settlement-network.json"), FileAccess.WRITE)
	if network_file == null:
		return FileAccess.get_open_error()
	var network_data := _network_plan.document()
	network_data.terrain_generator_version = Terrain.VERSION
	network_data.terrain_settings = grid.config
	network_data.terrain_sample_spacing_m = [grid.spacing_m().x, grid.spacing_m().y]
	network_file.store_string(JSON.stringify(network_data, "\t") + "\n")
	network_file.flush()
	return network_file.get_error()
