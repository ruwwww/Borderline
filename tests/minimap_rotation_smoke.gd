extends SceneTree

const MapView = preload("res://ui/map_view.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)


func _press_key(code: Key) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = true
	Input.parse_input_event(event)
	await process_frame
	event = InputEventKey.new()
	event.physical_keycode = code
	event.pressed = false
	Input.parse_input_event(event)
	await process_frame


func _run() -> void:
	# 1. Pure MapView transform & smoothing checks
	var view := MapView.new()
	view.size = Vector2(200.0, 200.0)
	view.player_position = Vector2(10.0, 20.0)
	view.heading = Vector2.RIGHT # Facing East (+X)
	view.rotate_with_heading = true
	view.snap_orientation()

	var center := view._to_screen(view.player_position)
	_check(center.distance_to(Vector2(100.0, 100.0)) < 0.01, "player sits at minimap center")

	var forward_world := view.player_position + Vector2.RIGHT * 10.0 # 10 m East (ahead)
	var forward_screen := view._to_screen(forward_world)
	_check(absf(forward_screen.x - 100.0) < 0.05 and forward_screen.y < 100.0 - 20.0,
		"Heading-Up: forward world point maps straight UP (-Y) in screen space, got %s" % forward_screen)

	var north_world := view.player_position + Vector2.UP * 10.0 # 10 m North (-Z)
	var north_screen := view._to_screen(north_world)
	_check(north_screen.x < 100.0 - 20.0 and absf(north_screen.y - 100.0) < 0.05,
		"Heading-Up facing East: North maps to LEFT (-X) in screen space, got %s" % north_screen)

	var roundtrip := view._to_world(forward_screen)
	_check(roundtrip.distance_to(forward_world) < 0.01,
		"Heading-Up: _to_world is exact inverse of _to_screen, got %s vs %s" % [roundtrip, forward_world])

	# Test smooth lerp_angle interpolation when turning from East to South
	view.heading = Vector2.DOWN # Facing South (+Z)
	var rot_before := view.get_view_rotation()
	view.update_orientation(0.05)
	var rot_mid := view.get_view_rotation()
	_check(absf(angle_difference(rot_before, rot_mid)) > 0.1 and absf(angle_difference(rot_mid, -PI)) > 0.1,
		"Heading-Up: update_orientation smoothly interpolates with lerp_angle")
	for i in 40:
		view.update_orientation(0.05)
	var south_forward := view._to_screen(view.player_position + Vector2.DOWN * 10.0)
	_check(absf(south_forward.x - 100.0) < 0.5 and south_forward.y < 100.0 - 20.0,
		"Heading-Up facing South: forward (+Z) settles to UP (-Y), got %s" % south_forward)

	# Switch to North-Up (rotate_with_heading = false)
	view.rotate_with_heading = false
	_check(absf(view.get_view_rotation()) < 0.001, "North-Up resets view rotation to 0")
	var north_up_screen := view._to_screen(north_world)
	_check(absf(north_up_screen.x - 100.0) < 0.05 and north_up_screen.y < 100.0 - 20.0,
		"North-Up: North (-Z) maps straight UP (-Y) in screen space, got %s" % north_up_screen)
	var east_up_screen := view._to_screen(forward_world)
	_check(east_up_screen.x > 100.0 + 20.0 and absf(east_up_screen.y - 100.0) < 0.05,
		"North-Up: East (+X) maps to RIGHT (+X) in screen space, got %s" % east_up_screen)
	view.free()

	# 2. WorldMap integration checks (defaults, API, hotkey N, developer_input_locked guard, toggle button)
	var level: Node3D = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	for i in 10:
		await physics_frame
	var player: CharacterBody3D = level.get_node("Player")
	var world_map: CanvasLayer = level.get_node("WorldMap")

	_check(world_map._mini.rotate_with_heading == true and world_map.is_minimap_following_heading(),
		"corner minimap defaults to Heading-Up (rotate_with_heading = true)")
	_check(world_map._map.rotate_with_heading == false,
		"full pause map defaults to North-Up (rotate_with_heading = false)")
	_check(world_map._orientation_button.text.contains("Follow"),
		"orientation button initially reflects Follow mode")

	# Hotkey N toggles to North-Up
	await _press_key(KEY_N)
	_check(not world_map._mini.rotate_with_heading and not world_map.is_minimap_following_heading()
		and world_map._orientation_button.text.contains("North-Up"),
		"N hotkey switches minimap to North-Up")

	# developer_input_locked blocks N hotkey
	player.developer_input_locked = true
	await _press_key(KEY_N)
	_check(not world_map._mini.rotate_with_heading,
		"N hotkey is ignored while developer_input_locked is true")
	player.developer_input_locked = false

	# Toggle button switches back to Follow
	world_map._orientation_button.pressed.emit()
	await process_frame
	_check(world_map._mini.rotate_with_heading and world_map.is_minimap_following_heading(),
		"orientation toggle button switches minimap back to Follow")

	# Explicit API setter
	world_map.set_minimap_follow_heading(false)
	_check(not world_map._mini.rotate_with_heading, "set_minimap_follow_heading(false) disables rotation")
	world_map.toggle_minimap_follow_heading()
	_check(world_map._mini.rotate_with_heading, "toggle_minimap_follow_heading() re-enables rotation")

	print("Minimap rotation checks · %d failures" % _failures)
	level.queue_free()
	for i in 3:
		await process_frame
	quit(int(_failures > 0))
