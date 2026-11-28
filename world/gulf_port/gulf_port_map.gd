extends CanvasLayer

## Corner Heading-Up Minimap + Full M World/GPS/Teleport Map for Playable 3D Gulf Port.

signal teleport_requested(world_xz: Vector2, altitude_m: float)

const MapView = preload("res://ui/map_view.gd")
const NavGraph = preload("res://addons/gps_navigation/nav_graph.gd")
const GpsRouter = preload("res://addons/gps_navigation/gps_router.gd")
const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const GULF_PORT_LOCAL_BOUNDS := Rect2(-8500.0, -4000.0, 12000.0, 12500.0)

const TELEPORT_DESTINATIONS := [
	{"label": "Gulf Port Core (Street)", "xz_m": Vector2(-56000.0, 28000.0), "alt_m": 0.0},
	{"label": "Gulf Harbor", "xz_m": Vector2(-62000.0, 28000.0), "alt_m": 220.0},
	{"label": "Port Junction", "xz_m": Vector2(-46000.0, 28000.0), "alt_m": 320.0},
	{"label": "Coastal Market", "xz_m": Vector2(-54000.0, -42000.0), "alt_m": 450.0},
	{"label": "River Hub", "xz_m": Vector2(64000.0, 64000.0), "alt_m": 520.0},
	{"label": "Inland Hub", "xz_m": Vector2(-18000.0, -104000.0), "alt_m": 550.0},
	{"label": "East Market", "xz_m": Vector2(116000.0, -16000.0), "alt_m": 600.0},
]

var _mini: MapView
var _map: MapView
var _overlay: ColorRect
var _legend: Label
var _header: Label
var _help: Label
var _map_switch: Button
var _orientation_button: Button
var _dest_opt: OptionButton

var _player: CharacterBody3D
var _roads: Node
var _buildings: Node
var _waypoint_marker: Label3D
var _district_node: Node3D

var _world_areas: Array[Dictionary] = []
var _world_points: Array[Dictionary] = []
var _world_bounds := GULF_PORT_LOCAL_BOUNDS
var _has_waypoint := false
var _waypoint := Vector2.ZERO
var _interior: Node3D = null
var _interior_floor := 0
var _show_world_inside := false
var _minimap_follow_heading := true
var _capture_mode := false

var _nav_graph: NavGraph = NavGraph.new()
var _gps: GpsRouter
var _player_local_xz := Vector2.ZERO
var _mini_mode := ""
var _map_mode := ""


func setup(
	layout: Dictionary,
	roads_node: Node,
	buildings_node: Node,
	player_node: CharacterBody3D,
	district_node: Node3D,
	capture_mode: bool = false
) -> void:
	_roads = roads_node
	_buildings = buildings_node
	_player = player_node
	_district_node = district_node
	_capture_mode = capture_mode
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 5

	_build_ui()
	_populate_map_geometry(layout)
	_build_nav_graph()
	_gps = GpsRouter.new(_nav_graph)

	if _district_node != null:
		_waypoint_marker = Label3D.new()
		_waypoint_marker.text = "GPS PIN"
		_waypoint_marker.font_size = 42
		_waypoint_marker.modulate = Color("#a3e7e3")
		_waypoint_marker.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		_waypoint_marker.visible = false
		_district_node.add_child(_waypoint_marker)

	_map.waypoint_requested.connect(_set_waypoint)
	_map.waypoint_cleared.connect(_clear_waypoint)
	_apply_map_data()


func is_map_open() -> bool:
	return _overlay != null and _overlay.visible


func update_player_state(player_district_xz: Vector2, delta: float) -> void:
	_player_local_xz = player_district_xz
	if _player == null or not is_instance_valid(_player) or _mini == null:
		return

	var current: Node3D = _buildings.get("active_interior") as Node3D if _buildings != null else null
	var next_floor := 0
	if current != null and current.get("plan") != null:
		if current.has_method("current_floor"):
			next_floor = int(current.call("current_floor", _player.global_position.y))
		else:
			var local_y := current.to_local(_player.global_position).y
			var story_h := maxf(0.1, float(current.plan.story_height))
			next_floor = clampi(int(floor((local_y + 0.15) / story_h)), 0, maxi(0, int(current.plan.stories) - 1))

	if current != _interior or (current != null and next_floor != _interior_floor):
		var building_changed := current != _interior
		_interior = current
		_interior_floor = next_floor
		if current == null or building_changed:
			_show_world_inside = false
		_apply_map_data()
	elif not _mini.indoor:
		var near_gulf := _world_bounds.grow(2000.0).has_point(player_district_xz)
		var want_mini_mode := "world" if near_gulf else "empty"
		if want_mini_mode != _mini_mode:
			_apply_map_data()

	_sync_dynamic_overlays(true, delta)


func _sync_dynamic_overlays(recompute_gps: bool = false, delta: float = 0.0) -> void:
	if _player == null or not is_instance_valid(_player) or _mini == null or _map == null:
		return
	if _waypoint_marker != null:
		_waypoint_marker.visible = _has_waypoint and _interior == null

	var player_heading: Vector2 = _player.get_map_heading() if _player.has_method("get_map_heading") else Vector2.UP
	if recompute_gps and _gps != null and _interior == null:
		_gps.update(_player_local_xz, player_heading)

	var target_mini_scale := 0.45
	if bool(_player.get("developer_flying")):
		target_mini_scale = 0.14
	elif bool(_player.get("is_driving")):
		target_mini_scale = 0.30
	if "minimap_scale" in _mini:
		_mini.set("minimap_scale", target_mini_scale)

	for view: MapView in [_mini, _map]:
		if not view.is_visible_in_tree():
			continue
		if view.indoor and _interior != null:
			var local := _interior.to_local(_player.global_position)
			var facing := _interior.global_basis.inverse() * Vector3(player_heading.x, 0.0, player_heading.y)
			var north_local := _interior.global_basis.inverse() * Vector3(0.0, 0.0, -1.0)
			view.player_position = Vector2(local.x, local.z)
			view.heading = Vector2(facing.x, facing.z).normalized()
			view.north_direction = Vector2(north_local.x, north_local.z).normalized()
		else:
			view.player_position = _player_local_xz
			view.heading = player_heading
			view.north_direction = Vector2.UP
		view.update_orientation(delta)
		view.mission_id = &""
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
	if _interior != null and _interior.get("plan") != null:
		var stories := int(_interior.plan.stories)
		_legend.text = "%s · F%d/%d · M Floor" % [mode_tag, _interior_floor + 1, maxi(1, stories)] if stories > 1 else "%s · M Floor plan" % mode_tag
	elif _has_waypoint and _gps != null and _gps.active:
		_legend.text = "%s · GPS %s" % [mode_tag, "Arrived" if _gps.arrived else _gps.format_distance()]
	else:
		_legend.text = "%s · N Mode · M Map" % mode_tag

	if _help != null and not _map.indoor:
		if _has_waypoint and _gps != null and _gps.active:
			_help.text = "GPS Route: %s  ·  Drag to pan  ·  Scroll to zoom  ·  Left-click to move pin  ·  Right-click to clear" % ("Arrived" if _gps.arrived else _gps.format_distance())
		else:
			_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Left-click to set GPS pin   ·   Right-click to clear"


func get_gps_status_text() -> String:
	if _gps != null and _gps.active:
		if _gps.arrived:
			return "GPS: Arrived at pin"
		return "GPS: %s" % _gps.format_distance()
	return ""


func get_gps_router() -> GpsRouter:
	return _gps


func get_nav_graph() -> NavGraph:
	return _nav_graph


func toggle_minimap_follow_heading() -> void:
	_minimap_follow_heading = not _minimap_follow_heading
	if _mini != null:
		_mini.rotate_with_heading = _minimap_follow_heading
		_mini.snap_orientation()
	_update_orientation_ui()


func set_gps_waypoint(local_xz: Vector2) -> void:
	_set_waypoint(local_xz)


func toggle_map() -> void:
	if _overlay == null:
		return
	_overlay.visible = not _overlay.visible
	get_tree().paused = _overlay.visible
	if not _capture_mode:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if _overlay.visible else Input.MOUSE_MODE_CAPTURED
	if _overlay.visible:
		_show_world_inside = false
		_apply_map_data()
		_sync_dynamic_overlays(true)


func _unhandled_input(event: InputEvent) -> void:
	if _overlay == null:
		return
	if (event.is_action_pressed("world_map") and (_overlay.visible or not _is_hotkey_blocked())) or (
			_overlay.visible and event.is_action_pressed("ui_cancel")):
		toggle_map()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.physical_keycode == KEY_N and not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed:
			if _is_hotkey_blocked():
				return
			toggle_minimap_follow_heading()
			get_viewport().set_input_as_handled()


func _is_hotkey_blocked() -> bool:
	if is_instance_valid(_player) and bool(_player.get("developer_input_locked")):
		return true
	var focused := get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


func _populate_map_geometry(layout: Dictionary) -> void:
	_world_areas.clear()
	_world_points.clear()

	# Base district extent polygon
	var cm: Dictionary = layout.get("control_map", {})
	var b_arr: Array = cm.get("district_bounds_xz_m", [-64500.0, 24000.0, 12000.0, 12500.0])
	var world_rect := GULF_PORT_LOCAL_BOUNDS
	if b_arr.size() >= 4:
		world_rect = Rect2(
			Vector2(float(b_arr[0]), float(b_arr[1])) - GULF_PORT_ORIGIN,
			Vector2(float(b_arr[2]), float(b_arr[3]))
		)
	_world_bounds = world_rect
	_world_areas.append({
		"kind": "district",
		"polygon": PackedVector2Array([
			world_rect.position,
			Vector2(world_rect.end.x, world_rect.position.y),
			world_rect.end,
			Vector2(world_rect.position.x, world_rect.end.y),
		]),
	})

	if _roads != null:
		var r_areas: Variant = _roads.get("map_areas")
		if r_areas is Array:
			for a in r_areas:
				if a is Dictionary:
					_world_areas.append(a)
	if _buildings != null:
		var b_areas: Variant = _buildings.get("map_areas")
		if b_areas is Array:
			for a in b_areas:
				if a is Dictionary:
					_world_areas.append(a)

	for att in layout.get("backbone_attachments", []):
		if att is Dictionary:
			var xz: Array = att.get("xz_m", [0.0, 0.0])
			if xz.size() >= 2:
				var aid := str(att.get("attachment_id", "pin"))
				_world_points.append({
					"id": StringName(aid),
					"label": aid.replace("_", " ").capitalize(),
					"position": Vector2(float(xz[0]), float(xz[1])) - GULF_PORT_ORIGIN,
				})


func _build_nav_graph() -> void:
	_nav_graph.clear()
	_nav_graph.merge_tolerance = 2.0
	if _roads != null and _roads.has_method("get_traffic_polylines"):
		var polylines: Variant = _roads.call("get_traffic_polylines", 2400.0)
		if polylines is Array:
			for seg in polylines:
				if seg is Dictionary:
					var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
					if pts.size() >= 2:
						_nav_graph.add_polyline(
							StringName(str(seg.get("id", "seg"))),
							pts,
							float(seg.get("speed_mps", 10.0)),
							bool(seg.get("bidirectional", true))
						)
	_nav_graph.build()


func _set_waypoint(xz: Vector2) -> void:
	_waypoint = xz
	_has_waypoint = true
	if _waypoint_marker != null:
		var h := 0.0
		if _roads != null and _roads.has_method("ground_height"):
			h = float(_roads.call("ground_height", xz))
		_waypoint_marker.position = Vector3(xz.x, h + 3.2, xz.y)
		_waypoint_marker.visible = _interior == null
	if _gps != null:
		_gps.set_destination(_waypoint)
	_sync_dynamic_overlays(true)


func _clear_waypoint() -> void:
	_has_waypoint = false
	if _waypoint_marker != null:
		_waypoint_marker.visible = false
	if _gps != null:
		_gps.clear_destination()
	_sync_dynamic_overlays(true)


func _toggle_map_scope() -> void:
	_show_world_inside = not _show_world_inside
	_apply_map_data()


func _apply_map_data() -> void:
	if _mini == null or _map == null:
		return
	var near_gulf := _world_bounds.grow(2000.0).has_point(_player_local_xz)
	var interior_id := str(_interior.get_instance_id()) if _interior != null else ""

	for view: MapView in [_mini, _map]:
		var show_floor := _interior != null and (not view.full_map or not _show_world_inside)
		var target_mode := ""
		if show_floor:
			target_mode = "indoor:%s:%d" % [interior_id, _interior_floor]
		elif view == _mini and not near_gulf:
			target_mode = "empty"
		else:
			target_mode = "world"

		var prev_mode := _map_mode if view.full_map else _mini_mode
		if target_mode == prev_mode:
			continue
		if view.full_map:
			_map_mode = target_mode
		else:
			_mini_mode = target_mode

		view.indoor = show_floor
		view.has_waypoint = _has_waypoint and not show_floor
		view.waypoint = _waypoint
		if show_floor and _interior != null:
			var plan: Dictionary = _interior.call("floor_map_for_floor", _interior_floor) if _interior.has_method("floor_map_for_floor") else _interior.get("floor_map")
			var typed_areas: Array[Dictionary] = []
			var typed_rooms: Array[Dictionary] = []
			for a in plan.get("areas", []):
				if a is Dictionary and (not a.has("floor") or int(a.floor) == _interior_floor):
					typed_areas.append(a)
			for r in plan.get("rooms", []):
				if r is Dictionary and (not r.has("floor") or int(r.floor) == _interior_floor):
					typed_rooms.append(r)
			view.areas = typed_areas
			view.rooms = typed_rooms
			view.world_bounds = (plan.get("bounds", Rect2(-10, -10, 20, 20)) as Rect2).grow(1.0)
			var exits: Array[Dictionary] = [{"id": &"exit", "label": "Exit", "position": plan.get("exit", Vector2.ZERO), "kind": "entrance"}]
			view.points = exits
		elif target_mode == "empty":
			var empty_pts: Array[Dictionary] = []
			var empty_areas: Array[Dictionary] = []
			var no_rooms: Array[Dictionary] = []
			view.areas = empty_areas
			view.world_bounds = _world_bounds
			view.rooms = no_rooms
			view.points = empty_pts
		else:
			view.areas = _world_areas
			view.world_bounds = _world_bounds
			var no_rooms: Array[Dictionary] = []
			view.rooms = no_rooms
			view.points = _world_points
		view.reset_camera()

	_map_switch.visible = _interior != null
	_map_switch.text = "Floor plan" if _show_world_inside else "World map"
	if _map.indoor and _interior != null:
		var floor_tag := "GROUND FLOOR" if _interior_floor == 0 else "FLOOR %d" % (_interior_floor + 1)
		var label_str := str(_interior.plan.label).to_upper() if _interior.get("plan") != null else "INTERIOR"
		_header.text = "%s  /  %s" % [label_str, floor_tag]
		_help.text = "Drag to pan   ·   Scroll to zoom"
	else:
		_header.text = "GULF PORT  /  CITY MAP"
		if _has_waypoint and _gps != null and _gps.active:
			_help.text = "GPS Route: %s  ·  Drag to pan  ·  Scroll to zoom  ·  Left-click to move pin  ·  Right-click to clear" % ("Arrived" if _gps.arrived else _gps.format_distance())
		else:
			_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Left-click to set GPS pin   ·   Right-click to clear"


func _update_orientation_ui() -> void:
	if _orientation_button != null:
		_orientation_button.text = "Map: Follow [N]" if _minimap_follow_heading else "Map: North-Up [N]"


func _build_ui() -> void:
	var mini_frame := PanelContainer.new()
	add_child(mini_frame)
	mini_frame.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	mini_frame.offset_left = 18
	mini_frame.offset_top = -226
	mini_frame.offset_right = 242
	mini_frame.offset_bottom = -18
	mini_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_frame.clip_contents = true
	var mini_style := StyleBoxFlat.new()
	mini_style.bg_color = Color("#0b151ce0")
	mini_style.border_color = Color("#314954")
	mini_style.set_border_width_all(1)
	mini_style.set_corner_radius_all(6)
	mini_style.set_content_margin_all(2)
	mini_frame.add_theme_stylebox_override("panel", mini_style)

	var mini_vbox := VBoxContainer.new()
	mini_vbox.add_theme_constant_override("separation", 2)
	mini_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_frame.add_child(mini_vbox)

	_mini = MapView.new()
	_mini.rotate_with_heading = _minimap_follow_heading
	_mini.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_mini.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mini_vbox.add_child(_mini)

	_legend = Label.new()
	_legend.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_legend.add_theme_font_size_override("font_size", 11)
	_legend.add_theme_color_override("font_color", Color("#deece4"))
	mini_vbox.add_child(_legend)

	_overlay = ColorRect.new()
	_overlay.color = Color("#0b151c")
	_overlay.visible = false
	add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var header_bar := HBoxContainer.new()
	_overlay.add_child(header_bar)
	header_bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	header_bar.offset_left = 28
	header_bar.offset_right = -28
	header_bar.offset_top = 16
	header_bar.offset_bottom = 54
	header_bar.add_theme_constant_override("separation", 12)

	_header = Label.new()
	_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header.clip_text = true
	_header.add_theme_font_size_override("font_size", 21)
	_header.text = "GULF PORT  /  CITY MAP"
	header_bar.add_child(_header)

	var body := Control.new()
	_overlay.add_child(body)
	body.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.offset_left = 28
	body.offset_right = -28
	body.offset_top = 66
	body.offset_bottom = -48
	body.clip_contents = true

	_map = MapView.new()
	_map.full_map = true
	_map.rotate_with_heading = false
	body.add_child(_map)
	_map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_help = Label.new()
	_overlay.add_child(_help)
	_help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_help.offset_left = 28
	_help.offset_top = -34
	_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Left-click to set GPS pin   ·   Right-click to clear"

	var top_bar := HBoxContainer.new()
	header_bar.add_child(top_bar)
	top_bar.alignment = BoxContainer.ALIGNMENT_END
	top_bar.add_theme_constant_override("separation", 8)

	var dest_lbl := Label.new()
	dest_lbl.text = "Region Jump:"
	dest_lbl.add_theme_color_override("font_color", Color("#9ab0b8"))
	top_bar.add_child(dest_lbl)

	_dest_opt = OptionButton.new()
	_dest_opt.focus_mode = Control.FOCUS_NONE
	for d: Dictionary in TELEPORT_DESTINATIONS:
		_dest_opt.add_item(str(d["label"]))
	top_bar.add_child(_dest_opt)

	var go_btn := Button.new()
	go_btn.focus_mode = Control.FOCUS_NONE
	go_btn.text = "Go / Fly"
	go_btn.pressed.connect(func() -> void:
		var idx := _dest_opt.selected
		if idx >= 0 and idx < TELEPORT_DESTINATIONS.size():
			var d: Dictionary = TELEPORT_DESTINATIONS[idx]
			toggle_map()
			teleport_requested.emit(d["xz_m"] as Vector2, float(d["alt_m"]))
	)
	top_bar.add_child(go_btn)

	_orientation_button = Button.new()
	_orientation_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_orientation_button)
	_orientation_button.pressed.connect(toggle_minimap_follow_heading)

	var reset_btn := Button.new()
	reset_btn.focus_mode = Control.FOCUS_NONE
	reset_btn.text = "Reset View"
	top_bar.add_child(reset_btn)
	reset_btn.pressed.connect(func() -> void:
		if _map != null:
			_map.reset_camera()
	)

	_map_switch = Button.new()
	_map_switch.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_map_switch)
	_map_switch.hide()
	_map_switch.pressed.connect(_toggle_map_scope)

	var close_button := Button.new()
	close_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(close_button)
	close_button.text = "Close [M]"
	close_button.pressed.connect(toggle_map)
	_update_orientation_ui()
