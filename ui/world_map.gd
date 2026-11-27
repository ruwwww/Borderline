extends CanvasLayer

const MapView = preload("res://ui/map_view.gd")
const NavGraph = preload("res://addons/gps_navigation/nav_graph.gd")
const GpsRouter = preload("res://addons/gps_navigation/gps_router.gd")
const Countryside = preload("res://world/nature/countryside.gd")
const Region = preload("res://world/region/region.gd")
const Interior = preload("res://addons/enterable_buildings/enterable_building.gd")
var _mini: MapView
var _map: MapView
var _overlay: ColorRect
var _legend: Label
var _header: Label
var _help: Label
var _map_switch: Button
var _orientation_button: Button
var _player: CharacterBody3D
var _countryside: Countryside
var _region: Region
var _waypoint_label: Label3D
var _has_waypoint := false
var _waypoint := Vector2.ZERO
var _mission_id: StringName = &"dispatch"
var _world_areas: Array[Dictionary] = []
var _world_points: Array[Dictionary] = []
var _world_bounds: Rect2
var _interior: Interior
var _interior_floor := 0
var _show_world_inside := false
var _minimap_follow_heading := true
var _nav_graph: NavGraph = NavGraph.new()
var _gps: GpsRouter


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_player = get_tree().get_first_node_in_group("player") as CharacterBody3D
	_countryside = get_parent().get_node_or_null("Countryside") as Countryside
	_region = get_parent().get_node_or_null("Region") as Region
	_waypoint_label = get_parent().get_node("PlayerWaypoint") as Label3D
	_build_ui()
	var footprints: Array[Dictionary] = []
	if _region:
		footprints.append_array(_region.map_areas)
	for shape in get_tree().get_nodes_in_group("map_area"):
		var box := shape as CSGBox3D
		var polygon := PackedVector2Array()
		for sign_pair in [Vector2(-1,-1), Vector2(1,-1), Vector2(1,1), Vector2(-1,1)]:
			var corner: Vector3 = box.to_global(Vector3(box.size.x * sign_pair.x * 0.5, 0, box.size.z * sign_pair.y * 0.5))
			polygon.append(Vector2(corner.x, corner.z))
		footprints.append({"kind": box.get_meta("kind"), "polygon": polygon})
	var points: Array[Dictionary] = []
	if _region:
		points.append_array(_region.map_points)
	for poi in get_tree().get_nodes_in_group("map_poi"):
		var marker := poi as Marker3D
		points.append({"id": StringName(marker.get_meta("map_id")), "label": marker.get_meta("label"),
			"position": Vector2(marker.global_position.x, marker.global_position.z)})
	if _countryside:
		footprints.append_array(_countryside.map_areas)
		footprints.append_array(_countryside.roads.map_areas)
		points.append({"id": &"shelter", "label": "Roadside Sala",
			"position": Vector2(_countryside.shelter_position.x, _countryside.shelter_position.z)})
		points.append({"id": &"wetland", "label": "Canal wetland", "position": Countryside.POND})
	_map.waypoint_requested.connect(_set_waypoint)
	_map.waypoint_cleared.connect(_clear_waypoint)
	_world_areas = footprints
	_world_points = points
	_world_bounds = _map.world_bounds
	if _countryside:
		_world_bounds = _world_bounds.merge(Countryside.BOUNDS)
	if _region:
		_world_bounds = _world_bounds.merge(_region.bounds)
	_build_nav_graph()
	_gps = GpsRouter.new(_nav_graph)
	_sync_gps_destination()
	_apply_map_data()


func _unhandled_input(event: InputEvent) -> void:
	if (event.is_action_pressed("world_map") and (_overlay.visible or not _is_hotkey_blocked())) or (
			_overlay.visible and event.is_action_pressed("ui_cancel")):
		_toggle_map()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.physical_keycode == KEY_N and not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed:
			if _is_hotkey_blocked():
				return
			toggle_minimap_follow_heading()
			get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not is_instance_valid(_player):
		return
	var current := _region.active_interior if _region else null
	var next_floor := 0
	if current != null and current.plan != null:
		if current.has_method("current_floor"):
			next_floor = current.current_floor(_player.global_position.y)
		else:
			var local_y := current.to_local(_player.global_position).y
			next_floor = clampi(int(floor((local_y + 0.15) / maxf(0.1, current.plan.story_height))),
				0, maxi(0, current.plan.stories - 1))
	if current != _interior or (current != null and next_floor != _interior_floor):
		var building_changed := current != _interior
		_interior = current
		_interior_floor = next_floor
		if current == null or building_changed:
			_show_world_inside = false
		_apply_map_data()
	_waypoint_label.visible = _has_waypoint and _interior == null
	var pos := Vector2(_player.global_position.x, _player.global_position.z)
	var player_heading: Vector2 = _player.get_map_heading()
	if _gps != null and _interior == null:
		_gps.update(pos, player_heading)
	for view: MapView in [_mini, _map]:
		if not view.is_visible_in_tree():
			continue
		if view.indoor:
			var local := _interior.to_local(_player.global_position)
			var facing := _interior.global_basis.inverse() * Vector3(player_heading.x, 0, player_heading.y)
			var north_local := _interior.global_basis.inverse() * Vector3(0.0, 0.0, -1.0)
			view.player_position = Vector2(local.x, local.z)
			view.heading = Vector2(facing.x, facing.z).normalized()
			view.north_direction = Vector2(north_local.x, north_local.z).normalized()
		else:
			view.player_position = pos
			view.heading = player_heading
			view.north_direction = Vector2.UP
		view.update_orientation(delta)
		view.mission_id = &"" if view.indoor else _mission_id
		view.has_waypoint = _has_waypoint and not view.indoor
		view.waypoint = _waypoint
		if not view.indoor and _gps != null and _gps.active and not _gps.arrived:
			view.gps_active = true
			view.gps_route = _gps.active_route
			view.gps_destination = _gps.destination
			view.gps_distance_text = _gps.format_distance()
			view.gps_turn_hint = _gps.next_turn
		else:
			view.gps_active = false
			view.gps_route = PackedVector2Array()
			view.gps_distance_text = ""
			view.gps_turn_hint = &""
		view.queue_redraw()
	var mode_tag := "HDG" if _minimap_follow_heading else "N↑"
	if _interior:
		_legend.text = "%s · F%d/%d · M Floor" % [mode_tag, _interior_floor + 1, maxi(1, _interior.plan.stories)] if _interior.plan.stories > 1 else "%s · M Floor plan" % mode_tag
	elif _has_waypoint and _gps != null and _gps.active:
		_legend.text = "%s · GPS %s" % [mode_tag, "Arrived" if _gps.arrived else _gps.format_distance()]
	else:
		_legend.text = "%s · N Mode · M Map" % mode_tag


func set_mission_marker(id: StringName) -> void:
	_mission_id = id
	_sync_gps_destination()


func get_gps_router() -> GpsRouter:
	return _gps


func get_nav_graph() -> NavGraph:
	return _nav_graph


func set_minimap_follow_heading(enabled: bool) -> void:
	_minimap_follow_heading = enabled
	if _mini:
		_mini.rotate_with_heading = enabled
		_mini.snap_orientation()
	_update_orientation_ui()


func toggle_minimap_follow_heading() -> void:
	set_minimap_follow_heading(not _minimap_follow_heading)


func is_minimap_following_heading() -> bool:
	return _minimap_follow_heading


func _is_hotkey_blocked() -> bool:
	if is_instance_valid(_player) and bool(_player.get("developer_input_locked")):
		return true
	var focused := get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


func _update_orientation_ui() -> void:
	if _orientation_button:
		_orientation_button.text = "Map: Follow [N]" if _minimap_follow_heading else "Map: North-Up [N]"


func _toggle_map() -> void:
	_overlay.visible = not _overlay.visible
	get_tree().paused = _overlay.visible
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if _overlay.visible else Input.MOUSE_MODE_CAPTURED
	if _overlay.visible:
		_show_world_inside = false
		_apply_map_data()
		_map.reset_camera()


func _toggle_map_scope() -> void:
	_show_world_inside = not _show_world_inside
	_apply_map_data()


func _apply_map_data() -> void:
	for view: MapView in [_mini, _map]:
		var show_floor := _interior != null and (not view.full_map or not _show_world_inside)
		view.indoor = show_floor
		view.has_waypoint = _has_waypoint and not show_floor
		view.waypoint = _waypoint
		if show_floor:
			var plan: Dictionary = _interior.floor_map_for_floor(_interior_floor) if _interior.has_method("floor_map_for_floor") else _interior.floor_map
			if plan.has("floors") and _interior_floor < plan.floors.size():
				var fdata: Dictionary = plan.floors[_interior_floor]
				var typed_areas: Array[Dictionary] = []
				typed_areas.assign(fdata.get("areas", plan.areas))
				var typed_rooms: Array[Dictionary] = []
				typed_rooms.assign(fdata.get("rooms", plan.rooms))
				view.areas = typed_areas
				view.rooms = typed_rooms
			else:
				var typed_areas: Array[Dictionary] = []
				for a: Dictionary in plan.areas:
					if not a.has("floor") or int(a.floor) == _interior_floor:
						typed_areas.append(a)
				var typed_rooms: Array[Dictionary] = []
				for r: Dictionary in plan.rooms:
					if not r.has("floor") or int(r.floor) == _interior_floor:
						typed_rooms.append(r)
				view.areas = typed_areas
				view.rooms = typed_rooms
			view.world_bounds = plan.bounds.grow(1.0)
			var exits: Array[Dictionary] = [{"id": &"exit", "label": "Exit", "position": plan.exit, "kind": "entrance"}]
			view.points = exits
		else:
			view.areas = _world_areas
			view.world_bounds = _world_bounds
			var no_rooms: Array[Dictionary] = []
			view.rooms = no_rooms
			view.points = _world_points
		view.reset_camera()
	_map_switch.visible = _interior != null
	_map_switch.text = "Floor plan" if _show_world_inside else "World map"
	if _map.indoor:
		var floor_tag := "GROUND FLOOR" if _interior_floor == 0 else "FLOOR %d" % (_interior_floor + 1)
		_header.text = "%s  /  %s" % [_interior.plan.label.to_upper(), floor_tag]
		_help.text = "Drag to pan   ·   Scroll to zoom"
	else:
		_header.text = "BORDERLINE  /  WORLD MAP"
		_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Click to set GPS pin   ·   Right-click to clear"


func _set_waypoint(xz: Vector2) -> void:
	_waypoint = xz
	_has_waypoint = true
	var height := _region.ground_height(xz) if _region else 0.0
	_waypoint_label.position = Vector3(xz.x, height + 2.65, xz.y)
	_waypoint_label.visible = _interior == null
	_sync_gps_destination()


func _clear_waypoint() -> void:
	_has_waypoint = false
	_waypoint_label.visible = false
	_sync_gps_destination()


func _sync_gps_destination() -> void:
	if _gps == null:
		return
	if _has_waypoint:
		_gps.set_destination(_waypoint)
		return
	if not _mission_id.is_empty():
		for point in _world_points:
			if point["id"] == _mission_id:
				_gps.set_destination(point["position"])
				return
	_gps.clear_destination()


func _build_nav_graph() -> void:
	_nav_graph.clear()
	_nav_graph.merge_tolerance = 1.6
	if _region and _region.roads:
		_add_road_network_to_graph(_region.roads, "region_")
	if _countryside and _countryside.roads:
		_add_road_network_to_graph(_countryside.roads, "country_")
	for shape in get_tree().get_nodes_in_group("map_area"):
		var box := shape as CSGBox3D
		if box == null or box.get_meta("kind", "") != "road":
			continue
		var major_x := box.size.x >= box.size.z
		var long_dim := maxf(box.size.x, box.size.z)
		var short_dim := minf(box.size.x, box.size.z)
		var use_x := major_x if (long_dim / maxf(0.1, short_dim) >= 2.0) else (not major_x)
		var half_len := (box.size.x if use_x else box.size.z) * 0.5
		var ext := (box.size.z if use_x else box.size.x) * 0.55
		var local_a := Vector3(-half_len - ext, 0.0, 0.0) if use_x else Vector3(0.0, 0.0, -half_len - ext)
		var local_b := Vector3(half_len + ext, 0.0, 0.0) if use_x else Vector3(0.0, 0.0, half_len + ext)
		if long_dim > 80.0:
			local_a = Vector3(-half_len, 0.0, 0.0) if use_x else Vector3(0.0, 0.0, -half_len)
			local_b = Vector3(half_len, 0.0, 0.0) if use_x else Vector3(0.0, 0.0, half_len)
		var wa := box.to_global(local_a)
		var wb := box.to_global(local_b)
		_nav_graph.add_polyline(StringName("district_" + box.name),
			PackedVector2Array([Vector2(wa.x, wa.z), Vector2(wb.x, wb.z)]), 9.0, true)
	_nav_graph.build()


func _add_road_network_to_graph(road_net: Node, prefix: String) -> void:
	var segs: Dictionary = road_net.get("segments")
	if segs == null:
		return
	for id: StringName in segs:
		var seg: Dictionary = segs[id]
		var curve: Curve3D = seg.get("plan", seg.get("curve"))
		if curve == null:
			continue
		var baked := curve.get_baked_points()
		var pts := PackedVector2Array()
		for p3 in baked:
			var p2 := Vector2(p3.x, p3.z)
			if pts.is_empty() or pts[pts.size() - 1].distance_squared_to(p2) > 0.25:
				pts.append(p2)
		if not baked.is_empty():
			var last3 := baked[baked.size() - 1]
			var last2 := Vector2(last3.x, last3.z)
			if pts.is_empty() or pts[pts.size() - 1].distance_squared_to(last2) > 0.01:
				pts.append(last2)
		if pts.size() >= 2:
			_nav_graph.add_polyline(StringName(prefix + String(id)), pts, float(seg.get("speed_mps", 10.0)), true)


func _build_ui() -> void:
	var mini_frame := Control.new()
	add_child(mini_frame)
	mini_frame.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	mini_frame.offset_left = 22
	mini_frame.offset_top = -190
	mini_frame.offset_right = 207
	mini_frame.offset_bottom = -22
	mini_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_frame.clip_contents = true
	_mini = MapView.new()
	_mini.rotate_with_heading = _minimap_follow_heading
	mini_frame.add_child(_mini)
	_mini.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_mini.offset_bottom = -25
	_legend = Label.new()
	mini_frame.add_child(_legend)
	_legend.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_legend.offset_top = -24
	_legend.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_legend.add_theme_color_override("font_color", Color("#deece4"))

	_overlay = ColorRect.new()
	_overlay.color = Color("#0b151c")
	_overlay.visible = false
	add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_header = Label.new()
	_overlay.add_child(_header)
	_header.position = Vector2(32, 22)
	_header.add_theme_font_size_override("font_size", 25)
	_header.text = "BORDERLINE  /  WORLD MAP"
	var body := Control.new()
	_overlay.add_child(body)
	body.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.offset_left = 30
	body.offset_right = -30
	body.offset_top = 71
	body.offset_bottom = -52
	body.clip_contents = true
	_map = MapView.new()
	_map.full_map = true
	_map.rotate_with_heading = false
	body.add_child(_map)
	_map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_help = Label.new()
	_overlay.add_child(_help)
	_help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_help.offset_left = 32
	_help.offset_top = -36
	_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Click to set GPS pin   ·   Right-click to clear"
	var top_bar := HBoxContainer.new()
	_overlay.add_child(top_bar)
	top_bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	top_bar.offset_right = -29
	top_bar.offset_left = -460
	top_bar.offset_top = 23
	top_bar.offset_bottom = 58
	top_bar.alignment = BoxContainer.ALIGNMENT_END
	top_bar.add_theme_constant_override("separation", 8)
	_orientation_button = Button.new()
	_orientation_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_orientation_button)
	_orientation_button.pressed.connect(toggle_minimap_follow_heading)
	_map_switch = Button.new()
	_map_switch.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_map_switch)
	_map_switch.hide()
	_map_switch.pressed.connect(_toggle_map_scope)
	var close_button := Button.new()
	close_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(close_button)
	close_button.text = "Close  [M]"
	close_button.pressed.connect(_toggle_map)
	_update_orientation_ui()
