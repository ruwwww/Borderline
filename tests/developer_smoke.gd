extends SceneTree

const Player = preload("res://player/player.gd")
const DevTools = preload("res://developer/tools.gd")
const Store = preload("res://developer/bookmarks.gd")
var _errors := 0
var _player: Player
var _dev: DevTools


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level: Node3D = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	_player = level.get_node("Player")
	_dev = level.get_node("DeveloperTools")
	await _wait_ticks(15)
	var temp_path := "user://developer-smoke-%d.cfg" % OS.get_process_id()
	_dev.bookmarks.path = temp_path
	_dev.bookmarks.items.clear()
	_dev._reload_locations()
	var spawn := _player.global_position
	var identity := _player.get_instance_id()
	await _key(KEY_F8)
	_check(_player.developer_speed_scale == 2, "F8 changes movement scale without changing the game clock")
	Input.action_press("move_forward")
	await _wait_ticks(60)
	Input.action_release("move_forward")
	await _wait_ticks(12)
	_check(_player.global_position.distance_to(spawn) > 3.5 and _player.is_on_floor(), "2x is applied to grounded movement")
	for i in 3:
		await _key(KEY_F8)
	_check(_player.developer_speed_scale == 1, "speed presets wrap to normal")

	await _key(KEY_F6)
	await _test_day_night_controls(level)
	var open_ground := _player.global_position
	Input.action_press("move_forward")
	await _wait_ticks(22)
	Input.action_release("move_forward")
	await _wait_ticks(15)
	_check(_dev._panel.visible and _player.global_position.distance_to(open_ground) > 0.45,
		"ground movement remains active while the developer panel is open")
	_dev._bookmark_name.text = "QA = Market Road"
	_button("Save").pressed.emit()
	var first: Dictionary = _dev.bookmarks.items.get("QA = Market Road", {})
	_check(not first.is_empty(), "developer panel saves a named grounded bookmark")
	_dev._bookmark_name.text = "QA Second"
	_button("Save").pressed.emit()
	var reopened := Store.new()
	reopened.path = temp_path
	_check(reopened.read() == OK and reopened.items.size() == 2 and reopened.items.get("QA = Market Road") == first,
		"multiple saves survive a fresh store instance")
	await _key(KEY_M)
	_check(paused and not _dev._panel.visible, "the world map takes over from the developer panel")
	await _key(KEY_M)
	_check(not paused, "world map closes normally")

	await _key(KEY_F7)
	_check(_player.developer_flying and _player.collision_layer == 0, "F7 activates free fly outside gameplay Area masks")
	var ground := _player.global_position
	await _press(KEY_SPACE, true)
	await _wait_ticks(70)
	await _press(KEY_SPACE, false)
	var aerial := _player.global_position
	_check(aerial.y > ground.y + 10.0, "Space climbs without an intervening floor")
	Input.action_press("walk")
	await _wait_ticks(15)
	Input.action_release("walk")
	_check(_player.global_position.y < aerial.y - 2.0, "Ctrl descends")
	await _key(KEY_F6)
	var open_panel_pos := _player.global_position
	Input.action_press("move_forward")
	await _wait_ticks(15)
	Input.action_release("move_forward")
	_check(_dev._panel.visible and _player.global_position.distance_to(open_panel_pos) > 2.0,
		"free fly remains active with the developer panel open")
	_dev._bookmark_name.grab_focus()
	var edit_pos := _player.global_position
	Input.action_press("move_forward")
	await _wait_ticks(8)
	Input.action_release("move_forward")
	_check(_player.developer_input_locked and _player.global_position.is_equal_approx(edit_pos),
		"typing a bookmark temporarily holds gameplay input")
	await _key(KEY_M)
	_check(_dev._panel.visible and not paused, "M does not open the world map while editing a bookmark")
	await _key(KEY_ESCAPE)
	_check(_dev._panel.visible and not _player.developer_input_locked,
		"Escape releases text focus and restores gameplay input without closing the panel")
	_dev._bookmark_name.text = "QA Skyline"
	_button("Save").pressed.emit()
	await _key(KEY_F6)
	await _key(KEY_F7)
	await _wait_ticks(12)
	_check(not _player.developer_flying and _player.collision_layer == 2 and _player.is_on_floor()
		and _player.global_position.distance_to(ground) < 0.12, "leaving fly high up returns to safe ground")

	for i in DevTools.PRESETS.size():
		await _go(i)
		var preset: Vector2 = DevTools.PRESETS[i][1]
		_check(Vector2(_player.position.x, _player.position.z).distance_to(preset) < 0.12
			and _player.is_on_floor() and not _player.developer_flying, "preset lands with collision: " + DevTools.PRESETS[i][0])
	var region := level.get_node("Region")
	_check(region.active_cells.has(region.cell_id(Vector2(-21, 218))), "distant teleport warms destination terrain")
	var stored_world := _player.global_position
	_dev._pending = {"position": Vector3(0, 300, 0), "look": Vector2.ZERO, "flying": false}
	await _wait_ticks(12)
	_check(_player.global_position.distance_to(stored_world) < 0.12 and _player.is_on_floor(),
		"invalid grounded destination restores the previous stable pose")

	await _go(_find("QA Skyline (saved)"))
	var sky: Dictionary = _dev.bookmarks.items.get("QA Skyline", {})
	_check(_player.developer_flying and _player.global_position.is_equal_approx(sky.get("position", Vector3.INF)),
		"aerial bookmark restores the exact flight position")
	await _go(_find("QA = Market Road (saved)"))
	_check(_player.global_position.distance_to(first.get("position", Vector3.INF)) < 0.12 and _player.is_on_floor()
		and _player.get_instance_id() == identity, "ground bookmark restores the same actor and world")

	await _key(KEY_F10)
	await _wait_ticks(25)
	_check(_dev._metrics_panel.visible and _dev._metrics_label.text.contains("Frame p95") and
		_dev._metrics_label.text.contains("Active tiles"), "metrics refresh while gameplay is running")
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "--capture" and DisplayServer.get_name() != "headless":
		await _key(KEY_F6)
		_dev._locations.select(1)
		await RenderingServer.frame_post_draw
		_check(root.get_texture().get_image().save_png(args[1]) == OK, "developer UI capture saved")
	DirAccess.remove_absolute(temp_path)
	level.queue_free()
	await process_frame
	print("Developer tools failures: ", _errors)
	quit(int(_errors > 0))


func _test_day_night_controls(level: Node3D) -> void:
	var weather := level.get_node("Weather")
	var sun := level.get_node("Daylight") as DirectionalLight3D
	var environment: Environment = level.get_node("WorldEnvironment").environment
	var duration := _dev._panel.find_child("CycleDuration", true, false) as SpinBox
	var pause := _dev._panel.find_child("PauseWorldClock", true, false) as CheckButton
	var start_hour: float = weather.day_night.hour
	var start_duration: float = weather.day_night.duration_minutes
	_check(duration != null and pause != null, "F6 exposes the cycle duration and pause controls")
	if duration == null or pause == null:
		return
	duration.value = 1.0
	pause.button_pressed = true
	_button("Midnight").pressed.emit()
	var night_ambient := environment.ambient_light_energy
	var weather_elapsed: float = weather.field.elapsed
	await _wait_ticks(12)
	_check(weather.day_night.hour == 0.0 and weather.field.elapsed > weather_elapsed,
		"Midnight preset and pause hold the solar clock while weather advances")
	_check(sun.light_energy == 0.0 and not sun.shadow_enabled, "midnight turns off direct sunlight and shadows")
	_button("Dawn").pressed.emit()
	_check(sun.global_basis.z.x > 0.9, "dawn lights the sky from the east")
	_button("Dusk").pressed.emit()
	_check(sun.global_basis.z.x < -0.9, "dusk lights the sky from the west")
	_button("Noon").pressed.emit()
	_check(weather.day_night.hour == 12.0 and sun.light_energy > 0.6 and sun.shadow_enabled
		and environment.ambient_light_energy > night_ambient, "noon restores daylight and shadows immediately")
	weather.set_time_of_day(23.96)
	pause.button_pressed = false
	await _wait_ticks(12)
	_check(weather.day_night.duration_minutes == 1.0 and weather.day_night.hour > 0.02
		and weather.day_night.hour < 0.05, "a one-minute cycle advances at the adjusted rate and wraps past midnight")
	duration.value = start_duration
	weather.set_time_of_day(start_hour)


func _go(index: int) -> void:
	await _key(KEY_F6)
	_dev._locations.select(index)
	_button("Go").pressed.emit()
	await _wait_ticks(18)


func _find(label: String) -> int:
	for i in _dev._locations.item_count:
		if _dev._locations.get_item_text(i) == label:
			return i
	_check(false, "missing saved location: " + label)
	return 0


func _button(label: String) -> Button:
	for node in _dev._panel.find_children("*", "Button", true, false):
		if node.text == label:
			return node
	return null


func _key(code: Key) -> void:
	await _press(code, true)
	await _press(code, false)


func _press(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)
	await process_frame
	await process_frame


func _wait_ticks(count: int) -> void:
	for i in count:
		await physics_frame


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
