extends CanvasLayer

const Player = preload("res://player/player.gd")
const Region = preload("res://world/region/region.gd")
const Bookmarks = preload("bookmarks.gd")
const Weather = preload("res://world/weather/weather.gd")
const RainEffects = preload("res://world/weather/rain_effects.gd")
const DayNightCycle = preload("res://world/weather/day_night_cycle.gd")
const SPEEDS := [1.0, 2.0, 4.0, 8.0]
const FRAME_SAMPLE_COUNT := 120
const PRESETS := [
	["Freight Yard", Vector2(0, 20.5), 0.0],
	["Civic Plaza", Vector2(-225, -5), 0.0],
	["North Terrace", Vector2(-74, -233), PI / 2.0],
	["Ridge Overlook", Vector2(331, -65), PI / 2.0],
	["South Fields", Vector2(-21, 218), 0.0],
]

var bookmarks := Bookmarks.new()
var _player: Player
var _region: Region
var _level: Node
var _weather: Weather
var _traffic_manager: Node
var _panel: PanelContainer
var _metrics_panel: PanelContainer
var _metrics_label: Label
var _mode: Label
var _status: Label
var _locations: OptionButton
var _bookmark_name: LineEdit
var _world_clock: Label
var _cycle_duration: SpinBox
var _clock_pause: CheckButton
var _destinations: Array[Dictionary] = []
var _last_walk_pose: Dictionary
var _pending: Dictionary
var _arrival: Dictionary
var _previous: Dictionary
var _flight_requested := false
var _npcs_enabled := true
var _cursor_before_panel := Input.MOUSE_MODE_CAPTURED
var _speed_index := 0
var _frame_times := PackedFloat32Array()
var _frame_index := 0
var _metric_timer := 0.0


func _ready() -> void:
	layer = 7
	_player = get_parent().get_node("Player")
	_level = get_parent()
	_region = _level.get_node_or_null("Region") as Region
	_weather = get_parent().get_node("Weather")
	_traffic_manager = _level.find_child("TrafficManager", true, false)
	_last_walk_pose = _snapshot()
	_build_ui()
	var result := bookmarks.read()
	if result != OK:
		_status.text = "Bookmarks could not be read (%s)." % error_string(result)
	_reload_locations()
	_show_mode()


func _input(event: InputEvent) -> void:
	if _panel.visible and not _locations.get_popup().visible:
		if event.is_action_pressed("world_map") and not _panel_has_text_focus():
			_set_panel(false)
			return
		if event.is_action_pressed("ui_cancel"):
			_release_panel_focus()
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			_panel.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_INHERITED
			get_viewport().set_input_as_handled()
			return
		if (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed
				and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and not _panel.get_global_rect().has_point(event.position)):
			_release_panel_focus()
			_player.get_human_input().capture_mouse()
			_panel.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
			get_viewport().set_input_as_handled()
			return
	if event is not InputEventKey or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_F6: _set_panel(not _panel.visible)
		KEY_F7: _flight_requested = true
		KEY_F8: _cycle_speed()
		KEY_F9: _toggle_npcs()
		KEY_F10: _toggle_metrics()
		_: return
	get_viewport().set_input_as_handled()


func _physics_process(_delta: float) -> void:
	if not _arrival.is_empty():
		_finish_teleport()
		return
	if not _pending.is_empty():
		_begin_teleport(_pending)
		_pending = {}
		return
	if _flight_requested:
		_flight_requested = false
		_toggle_flight()


func _process(delta: float) -> void:
	if _panel.visible:
		_refresh_clock_label()
	if not _metrics_panel.visible:
		return
	var milliseconds := delta * 1000.0
	if _frame_times.size() < FRAME_SAMPLE_COUNT:
		_frame_times.append(milliseconds)
	else:
		_frame_times[_frame_index] = milliseconds
		_frame_index = (_frame_index + 1) % FRAME_SAMPLE_COUNT
	_metric_timer += delta
	if _metric_timer < 0.25:
		return
	_metric_timer = 0.0
	var sorted := _frame_times.duplicate()
	sorted.sort()
	var p95 := sorted[ceili(0.95 * sorted.size()) - 1]
	var viewport := get_viewport()
	var draws := viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
	var primitives := viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_PRIMITIVES_IN_FRAME)
	var objects := viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_OBJECTS_IN_FRAME)
	var nodes := Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	var resources := Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)
	var physics_objects := Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)
	var video_mem := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)
	var render_cpu := RenderingServer.get_frame_setup_time_cpu() + RenderingServer.viewport_get_measured_render_time_cpu(viewport.get_viewport_rid())
	var render_gpu := RenderingServer.viewport_get_measured_render_time_gpu(viewport.get_viewport_rid())
	var scripts_ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var fitouts := 0
	if _region:
		for interior in _region.interiors:
			fitouts += int(interior.is_content_loaded())
	var rain := _level.get_node_or_null("Weather/RainEffects") as RainEffects
	var rain_stats := "off" if rain == null or not rain.is_visible_in_tree() else "%d active · %d rays" % [rain.active_drop_count, rain.raycast_count]
	var at := _player.global_position
	var movement := _player.velocity if _player.developer_flying else _player.get_real_velocity()
	var streaming := "Active tiles %d/%d · %d fit-outs" % [_region.active_cells.size(), _region.cells.size(), fitouts] if _region else "Streaming n/a"
	var lines: Array[String] = [
		"%d FPS  ·  Frame p95 %.1f ms (%d samples)" % [Engine.get_frames_per_second(), p95, sorted.size()],
		"Scripts %.1f ms  ·  physics %.1f ms" % [
			scripts_ms, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0],
		"Render CPU %.1f ms  ·  GPU %.1f ms" % [render_cpu, render_gpu],
		"Draws %d  ·  objects %d  ·  tris %d" % [draws, objects, primitives],
		"Nodes %d  ·  resources %d  ·  physics bodies %d" % [nodes, resources, physics_objects],
		"VRAM %.0f MB  ·  rain %s" % [video_mem / 1048576.0, rain_stats],
		streaming,
		"%s %.0fx  ·  speed %.1f m/s" % [
			"Fly" if _player.developer_flying else "Ground", _player.developer_speed_scale, movement.length()],
		"XYZ %.1f, %.1f, %.1f" % [at.x, at.y, at.z],
	]
	_metrics_label.text = "\n".join(lines)


func _snapshot() -> Dictionary:
	return {"position": _player.global_position, "look": Vector2(_player.camera_yaw.rotation.y, _player.arm.rotation.x),
		"flying": _player.developer_flying}


func _toggle_flight() -> void:
	if not _player.developer_flying:
		if _player.is_on_floor():
			_last_walk_pose = _snapshot()
		_player.set_developer_flight(true)
	elif _can_land():
		_player.set_developer_flight(false)
	else:
		_begin_teleport(_last_walk_pose)
	_show_mode()


func _cycle_speed() -> void:
	_speed_index = (_speed_index + 1) % SPEEDS.size()
	_player.developer_speed_scale = SPEEDS[_speed_index]
	_show_mode()


func _can_land() -> bool:
	var at := _player.global_position
	if not _region.bounds.has_point(Vector2(at.x, at.z)):
		return false
	var body: CollisionShape3D = _player.get_node("BodyCollision")
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = body.shape
	query.transform = body.global_transform.translated(Vector3.UP * 0.05)
	query.collision_mask = _player.collision_mask
	query.exclude = [_player.get_rid()]
	var space := _player.get_world_3d().direct_space_state
	if not space.intersect_shape(query, 1).is_empty():
		return false
	var ray := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 0.08, at - Vector3.UP * 2.0,
		query.collision_mask, query.exclude)
	var floor_hit := space.intersect_ray(ray)
	return not floor_hit.is_empty() and floor_hit.normal.y >= cos(_player.floor_max_angle)


func _begin_teleport(pose: Dictionary) -> void:
	_previous = _snapshot()
	_arrival = pose
	_player.developer_input_locked = true
	_player.set_developer_flight(true)
	_apply_pose(pose)
	_region.refresh_player_streaming(true)


func _apply_pose(pose: Dictionary) -> void:
	_player.global_position = pose.position
	_player.reset_physics_interpolation()
	_player.velocity = Vector3.ZERO
	_player.camera_yaw.rotation.y = pose.look.x
	_player.arm.rotation.x = clampf(pose.look.y, -0.98, 0.52)


func _finish_teleport() -> void:
	var target := _arrival
	_arrival = {}
	if not target.flying and not _can_land():
		_apply_pose(_previous)
		_region.refresh_player_streaming(true)
		_player.set_developer_flight(_previous.flying)
		_status.text = "Destination is obstructed or has no walkable floor."
	else:
		_player.set_developer_flight(target.flying)
		if not target.flying:
			_last_walk_pose = target
		_status.text = "Teleported."
	_sync_input_lock()
	_show_mode()


func _set_panel(open: bool) -> void:
	if open:
		_cursor_before_panel = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_panel.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_INHERITED
		_cycle_duration.set_value_no_signal(_weather.day_night.duration_minutes)
		_clock_pause.set_pressed_no_signal(_weather.day_night.paused)
		_refresh_clock_label()
	else:
		_locations.get_popup().hide()
		_release_panel_focus()
		Input.mouse_mode = _cursor_before_panel
	_panel.visible = open
	_sync_input_lock()


func _panel_has_text_focus() -> bool:
	var focused := get_viewport().gui_get_focus_owner()
	return focused == _bookmark_name or focused == _cycle_duration.get_line_edit()


func _release_panel_focus() -> void:
	if _panel_has_text_focus():
		get_viewport().gui_get_focus_owner().release_focus()


func _sync_input_lock() -> void:
	_player.developer_input_locked = not _arrival.is_empty() or (_panel.visible
		and (_panel_has_text_focus() or _locations.get_popup().visible))


func _toggle_metrics() -> void:
	_metrics_panel.visible = not _metrics_panel.visible
	_frame_times.clear()
	_frame_index = 0
	_metric_timer = 0.0


func _reload_locations() -> void:
	_locations.clear()
	_destinations.clear()
	for row: Array in PRESETS:
		var at: Vector2 = row[1]
		var elevation := _region.ground_height(at) if _region else float(_level.call("ground_height_local", at))
		var pose := {"position": Vector3(at.x, elevation + 0.1, at.y),
			"look": Vector2(row[2], -0.24), "flying": false}
		_add_location(row[0], pose)
	var names := bookmarks.items.keys()
	names.sort()
	for label: String in names:
		_add_location(label + " (saved)", bookmarks.items[label])


func _add_location(label: String, pose: Dictionary) -> void:
	_locations.add_item(label)
	_destinations.append(pose)


func _save_bookmark() -> void:
	var label := _bookmark_name.text.strip_edges()
	if label.is_empty():
		_status.text = "Enter a bookmark name."
		return
	if not _arrival.is_empty() or not _pending.is_empty() or not (_player.developer_flying or _player.is_on_floor()):
		_status.text = "Wait for arrival or stand on a floor before saving."
		return
	var result := bookmarks.store_location(label, _snapshot())
	_status.text = "Saved %s." % label if result == OK else "Save failed (%s)." % error_string(result)
	if result == OK:
		_reload_locations()
		for index in range(PRESETS.size(), _locations.item_count):
			if _locations.get_item_text(index) == label + " (saved)":
				_locations.select(index)
				break
		_bookmark_name.clear()


func _teleport_selected() -> void:
	if _locations.selected >= 0 and _arrival.is_empty():
		_pending = _destinations[_locations.selected]
		_set_panel(false)


func _show_mode() -> void:
	_mode.text = "%s   |   Speed %.0fx" % ["Free fly" if _player.developer_flying else "Ground", _player.developer_speed_scale]


func _toggle_npcs() -> void:
	if not is_instance_valid(_traffic_manager):
		_traffic_manager = _level.find_child("TrafficManager", true, false)
	if not is_instance_valid(_traffic_manager) or not _traffic_manager.has_method("set_npcs_enabled"):
		_status.text = "NPC toggle unavailable in this scene."
		return
	_npcs_enabled = not _npcs_enabled
	_traffic_manager.call("set_npcs_enabled", _npcs_enabled)
	_status.text = "Ambient NPC traffic and pedestrians %s." % ("enabled" if _npcs_enabled else "disabled")


func _build_ui() -> void:
	_panel = PanelContainer.new()
	add_child(_panel)
	_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_panel.offset_left = -331
	_panel.offset_right = -17
	_panel.offset_top = 16
	var controls := _panel_stack(_panel)
	_label(controls, "Developer tools   [F6]", 18)
	_mode = _label(controls, "", 14)
	var movement := HBoxContainer.new()
	controls.add_child(movement)
	_button(movement, "Fly [F7]", func() -> void: _flight_requested = true)
	_button(movement, "Speed [F8]", _cycle_speed)
	_button(movement, "NPCs [F9]", _toggle_npcs)
	_button(movement, "Metrics [F10]", _toggle_metrics)
	_label(controls, "Flight   WASD / Space ↑ / Ctrl ↓", 13)
	_label(controls, "Click the game to look · Esc for cursor", 13)
	var destinations := HBoxContainer.new()
	controls.add_child(destinations)
	_locations = OptionButton.new()
	_locations.focus_mode = Control.FOCUS_NONE
	_locations.fit_to_longest_item = false
	_locations.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	destinations.add_child(_locations)
	_locations.get_popup().about_to_popup.connect(_release_panel_focus)
	_locations.get_popup().visibility_changed.connect(_sync_input_lock)
	_button(destinations, "Go", _teleport_selected)
	var save := HBoxContainer.new()
	controls.add_child(save)
	_bookmark_name = LineEdit.new()
	_bookmark_name.placeholder_text = "Bookmark name"
	_bookmark_name.max_length = 40
	_bookmark_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save.add_child(_bookmark_name)
	_bookmark_name.text_submitted.connect(func(_submitted: String) -> void:
		_save_bookmark()
		_release_panel_focus())
	_button(save, "Save", _save_bookmark)
	_status = _label(controls, "", 13)
	_status.custom_minimum_size.x = 280
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_day_night_controls(controls)
	for field: LineEdit in [_bookmark_name, _cycle_duration.get_line_edit()]:
		field.focus_entered.connect(_sync_input_lock)
		field.focus_exited.connect(_sync_input_lock)
	_panel.hide()
	_metrics_panel = PanelContainer.new()
	add_child(_metrics_panel)
	_metrics_panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	_metrics_panel.offset_left = -455
	_metrics_panel.offset_right = -17
	_metrics_panel.offset_top = -290
	_metrics_panel.offset_bottom = -17
	_metrics_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_metrics_label = _label(_panel_stack(_metrics_panel), "Collecting metrics…", 13)
	_metrics_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_metrics_panel.hide()


func _build_day_night_controls(controls: VBoxContainer) -> void:
	controls.add_child(HSeparator.new())
	var header := HBoxContainer.new()
	controls.add_child(header)
	_world_clock = _label(header, "", 14)
	_world_clock.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clock_pause = CheckButton.new()
	_clock_pause.name = "PauseWorldClock"
	_clock_pause.focus_mode = Control.FOCUS_NONE
	_clock_pause.text = "Pause"
	_clock_pause.tooltip_text = "Pause time of day while gameplay and weather continue."
	header.add_child(_clock_pause)
	_clock_pause.toggled.connect(func(paused: bool) -> void:
		_release_panel_focus()
		_weather.day_night.paused = paused)

	var duration := HBoxContainer.new()
	controls.add_child(duration)
	var label := _label(duration, "Full 24h cycle", 13)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cycle_duration = SpinBox.new()
	_cycle_duration.name = "CycleDuration"
	_cycle_duration.min_value = DayNightCycle.MIN_DURATION_MINUTES
	_cycle_duration.max_value = DayNightCycle.MAX_DURATION_MINUTES
	_cycle_duration.step = 0.5
	_cycle_duration.suffix = "min"
	_cycle_duration.tooltip_text = "Real-time minutes per 24 in-game hours."
	duration.add_child(_cycle_duration)
	_cycle_duration.value_changed.connect(func(minutes: float) -> void: _weather.day_night.duration_minutes = minutes)

	var presets := HBoxContainer.new()
	controls.add_child(presets)
	_button(presets, "Dawn", _weather.set_time_of_day.bind(6.0))
	_button(presets, "Noon", _weather.set_time_of_day.bind(12.0))
	_button(presets, "Dusk", _weather.set_time_of_day.bind(18.0))
	_button(presets, "Midnight", _weather.set_time_of_day.bind(0.0))


func _refresh_clock_label() -> void:
	var time := "World time   " + _weather.day_night.time_label()
	if _world_clock.text != time:
		_world_clock.text = time


func _panel_stack(panel: PanelContainer) -> VBoxContainer:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#101c24f5")
	style.set_content_margin_all(12.0)
	panel.add_theme_stylebox_override("panel", style)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 7)
	panel.add_child(stack)
	return stack


func _label(parent: Control, value: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", font_size)
	parent.add_child(label)
	return label


func _button(parent: Control, value: String, action: Callable) -> void:
	var button := Button.new()
	button.text = value
	button.focus_mode = Control.FOCUS_NONE
	parent.add_child(button)
	button.pressed.connect(func() -> void:
		_release_panel_focus()
		action.call())
