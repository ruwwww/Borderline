extends SceneTree

const STAGE = preload("res://world/gulf_port/gulf_port.tscn")
const Weather = preload("res://world/weather/weather.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")
const Player = preload("res://player/player.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level := STAGE.instantiate()
	root.add_child(level)
	await physics_frame
	var weather := level.get_node_or_null("Weather") as Weather
	if not _check(weather != null, "Gulf Port gameplay instantiates the weather controller"):
		quit(1)
		return
	var field := weather.field
	var env: Environment = level.get("_world_env").environment
	_check(env.fog_enabled and env.fog_mode == Environment.FOG_MODE_DEPTH and env.fog_depth_begin >= 20.0,
		"Gulf Port starts with distance haze and a clear foreground")
	_press(KEY_H, false)
	await physics_frame
	_check(not env.fog_enabled, "H hides distance haze for comparison")
	_press(KEY_H, false)
	var start := field.storm_center()
	var traffic: Node = level.get("_traffic_manager")
	var district_origin: Vector2 = level.GULF_PORT_ORIGIN
	_check(traffic.call("_sample_weather_slowdown", start - district_origin) > 0.90
		and traffic.call("_sample_weather_slowdown", start - district_origin + Vector2.LEFT * 40000.0) < 0.01,
		"traffic receives local rain by absolute map position")
	_check(weather.day_night.hour == 12.0, "world starts at the established noon preset")
	_press(KEY_3, true)
	await physics_frame
	_check(field.mode == WeatherField.Mode.STORM and weather.day_night.hour == 12.0, "Shift+3 forces storm without changing time")
	_check(traffic.call("_lights_needed", Vector2.ZERO), "traffic turns its lights on in heavy rain")
	field.tick(6.0)
	var wetness := field.wetness_at(district_origin)
	_press(KEY_2, true)
	await physics_frame
	field.tick(1.0)
	_check(field.rain_at(district_origin) == 0.0 and wetness > 0.70
		and field.wetness_at(district_origin) < wetness and field.wetness_at(district_origin) > 0.67,
		"clear stops rain while pavement dries gradually")
	_press(KEY_4, false)
	await physics_frame
	_check(weather.day_night.hour == 0.0 and traffic.call("_lights_needed", Vector2.ZERO), "unmodified 4 selects night")
	_press(KEY_2, false)
	_press(KEY_4, true)
	await physics_frame
	_check(not weather.clouds_enabled and field.mode == WeatherField.Mode.CLEAR, "Shift+4 only toggles clouds")
	_press(KEY_4, true)
	_press(KEY_1, true)
	await physics_frame
	_check(weather.clouds_enabled and field.mode == WeatherField.Mode.LOCAL, "local weather and clouds restore via shortcuts")
	var spawn := level.get("_player") as Player
	var spawn_xz: Vector2 = level.call("_world_xz")
	var spawn_height := spawn.global_position.y
	level.call("_fly_to", district_origin + Vector2(21000.0, -14000.0), 150.0)
	await physics_frame
	var shifted_origin: Vector2 = level.get("_origin")
	_check(shifted_origin != district_origin and weather.get("_scene_origin") == shifted_origin
		and traffic.call("_sample_weather_slowdown", field.storm_center() - district_origin) > 0.90,
		"rebasing moves weather visuals and keeps the rain cell and traffic in map coordinates")
	level.call("_on_map_teleport_requested", spawn_xz, 0.0)
	spawn.position.y = spawn_height
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "--capture-folder":
		await _capture(level, weather, spawn, args[1])
	elif args.size() == 2 and args[0] == "--capture-haze":
		await _capture_haze(level, weather, spawn_xz, env, args[1])
	print("Gulf Port weather failures: ", _failures)
	quit(0 if _failures == 0 else 1)


func _press(key: Key, shifted: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = key
	event.shift_pressed = shifted
	event.pressed = true
	root.push_input(event, true)


func _capture_haze(level: Node, weather: Weather, spawn_xz: Vector2, env: Environment, folder: String) -> void:
	if not _check(DisplayServer.get_name() != "headless", "haze captures require a display renderer"):
		return
	DirAccess.make_dir_recursive_absolute(folder)
	level.get_node("HUD").hide()
	level.get_node("GulfPortMap").hide()
	level.call("_fly_to", spawn_xz + Vector2(-110.0, 150.0), 72.0, -0.82, -0.15)
	level.get("_surface").set_guides_visible(false)
	weather.field.mode = WeatherField.Mode.CLEAR
	weather.set_time_of_day(17.3)
	for i in 50:
		await physics_frame
	paused = true
	env.fog_enabled = false
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var before := root.get_texture().get_image()
	env.fog_enabled = true
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var after := root.get_texture().get_image()
	_check(before.save_png(folder.path_join("gulf-port-haze-off.png")) == OK, "saved the haze-off frame")
	_check(after.save_png(folder.path_join("gulf-port-haze-on.png")) == OK, "saved the haze-on frame")
	var foreground := _image_difference(before, after, Rect2(0.20, 0.79, 0.60, 0.14))
	var distance := _image_difference(before, after, Rect2(0.20, 0.43, 0.60, 0.08))
	print("Haze RGB delta | foreground %.3f | distance %.3f" % [foreground, distance])
	_check(distance > 0.025 and distance > foreground * 1.9, "distance haze softens the horizon more than the foreground")
	paused = false


func _image_difference(before: Image, after: Image, area: Rect2) -> float:
	var size := Vector2(before.get_size())
	var start := Vector2i(area.position * size)
	var end := Vector2i(area.end * size)
	var total := 0.0
	var count := 0
	for y in range(start.y, end.y, 3):
		for x in range(start.x, end.x, 3):
			var difference := before.get_pixel(x, y) - after.get_pixel(x, y)
			total += (absf(difference.r) + absf(difference.g) + absf(difference.b)) / 3.0
			count += 1
	return total / maxi(1, count)


func _capture(level: Node, weather: Weather, player: Player, folder: String) -> void:
	if not _check(DisplayServer.get_name() != "headless", "weather captures require a display renderer"):
		return
	DirAccess.make_dir_recursive_absolute(folder)
	level.get_node("HUD").hide()
	level.get_node("GulfPortMap").hide()
	# Keep the actual third-person street view and use the same angle for all three captures.
	player.developer_input_locked = true
	var developer := level.get_node_or_null("DeveloperTools")
	if developer:
		developer.call("_toggle_metrics")
	var viewport := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(viewport, true)
	weather.field.mode = WeatherField.Mode.CLEAR
	weather.field.tick(180.0)
	var clear := await _capture_image(folder.path_join("gulf-port-clear.png"))
	weather.field.mode = WeatherField.Mode.STORM
	weather.field.tick(16.0)
	var storm := await _capture_image(folder.path_join("gulf-port-storm.png"))
	weather.set_clouds_enabled(false)
	var no_clouds := await _capture_image(folder.path_join("gulf-port-storm-clouds-off.png"), 12)
	var clear_sky := 0.0
	var storm_sky := 0.0
	var clouds_difference := 0.0
	var samples := 0
	var size := Vector2(clear.get_size())
	for y in range(roundi(size.y * 0.026), roundi(size.y * 0.133), 4):
		for x in range(roundi(size.x * 0.20), roundi(size.x * 0.53), 4):
			clear_sky += clear.get_pixel(x, y).get_luminance()
			var luma := storm.get_pixel(x, y).get_luminance()
			storm_sky += luma
			clouds_difference += absf(luma - no_clouds.get_pixel(x, y).get_luminance())
			samples += 1
	print("Sky mean luminance | clear %.3f | storm %.3f | cloud delta %.3f" % [
		clear_sky / samples, storm_sky / samples, clouds_difference / samples])
	_check(clear_sky > storm_sky * 1.08, "storm visibly darkens the midday sky")
	_check(clouds_difference / samples > 0.025, "cloud toggle visibly changes the storm sky")


func _capture_image(path: String, wait_ticks := 125) -> Image:
	for i in wait_ticks:
		await physics_frame
	var times := PackedFloat32Array()
	for i in 18:
		await RenderingServer.frame_post_draw
		times.append(RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid()))
	times.sort()
	var snapshot := root.get_texture().get_image()
	_check(snapshot.save_png(path) == OK, "capture saved to " + path)
	print("%s | viewport GPU p50 %.2f ms | p95 %.2f ms" % [path.get_file(), times[9], times[17]])
	return snapshot


func _check(ok: bool, label: String) -> bool:
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)
	return ok
