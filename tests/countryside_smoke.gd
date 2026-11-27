extends SceneTree

const WeatherField = preload("res://world/weather/weather_field.gd")
const Weather = preload("res://world/weather/weather.gd")
const Countryside = preload("res://world/nature/countryside.gd")
const RoadUsers = preload("res://world/traffic/road_users.gd")
const LEVEL = preload("res://world/ban_klang.tscn")

var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, detail: String) -> void:
	if not condition:
		failures += 1
		printerr("FAIL: ", detail)


func _run() -> void:
	var level := LEVEL.instantiate()
	root.add_child(level)
	for i in 8:
		await physics_frame
	var country := level.get_node("Countryside") as Countryside
	var weather := level.get_node("Weather") as Weather
	var users := level.get_node("RoadUsers") as RoadUsers
	var player := level.get_node("Player") as CharacterBody3D
	var options := OS.get_cmdline_user_args()
	if options.size() == 2 and options[0] == "--capture-folder":
		await _capture(level, weather, player, options[1])
		print("Visual validation failures: ", failures)
		quit(0 if failures == 0 else 1)
		return
	_check(weather.field.rain_at(Vector2.ZERO) < 0.01, "market stays dry in localized weather")
	_check(weather.field.rain_at(weather.field.storm_center()) > 0.91, "active cell core is rainy")
	_check(weather.is_sheltered(country.shelter_position), "the shelter roof catches rain")
	_check(weather.is_sheltered(Vector3(0.0, 0.05, -6.0)), "the warehouse roof also catches rain")
	_check(not weather.is_sheltered(country.roads.crosswalk(Countryside.CROSSING).origin), "the crossing is exposed")
	_check(country.plant_footprints.size() >= 350, "the landscape has vegetation")
	_check(country.roads.connected_segments(&"canal_junction").size() == 3, "three roads join at the canal")
	_check(country.roads.build_lane_route([&"market_east", &"canal_end"]).is_empty(), "an unconnected hop is rejected")
	var forward := country.roads.sample_lane(&"market_approach", 16.0)
	var reverse := country.roads.sample_lane(&"market_approach", country.roads.length(&"market_approach") - 16.0, true)
	_check(forward.origin.z < reverse.origin.z and forward.basis.z.dot(reverse.basis.z) < -0.99,
		"opposing lanes use left-hand travel and opposite headings")
	_check(country.roads.route_between(&"market_east", &"ridge_end", [&"ridge_road"]).is_empty(),
		"route planning respects a closed road")
	_check(country.roads.map_areas.size() == 4, "map uses three pavement strips and the junction")
	for footprint: Vector3 in country.plant_footprints:
		var xz := Vector2(footprint.x, footprint.z)
		var closest := country.roads.closest_road(Vector3(footprint.x, country.ground_height(xz), footprint.z))
		_check(closest.x >= Countryside.VERGE_CLEARANCE + footprint.y - 0.01, "plant canopy radius stays clear of the road")
	var ground := country.get_node("Ground")
	for destination in [&"ridge_end", &"canal_end"]:
		var route: Dictionary = country.roads.route_between(&"market_east", destination)
		var curve: Curve3D = route.curve
		for station in range(2, floori(curve.get_baked_length()), 2):
			var lane_point := curve.sample_baked(station)
			var ray := PhysicsRayQueryParameters3D.create(lane_point + Vector3.UP * 5, lane_point - Vector3.UP, 1)
			ray.exclude = [users.cars[0].body.get_rid(), users.cars[1].body.get_rid()]
			var hit := player.get_world_3d().direct_space_state.intersect_ray(ray)
			if hit.is_empty() or hit.collider.get_parent() != ground or absf(hit.position.y - lane_point.y) >= 0.13:
				_check(false, "lane %s at %d m must follow pavement. Expected %s, ray hit %s" % [destination, station, lane_point, hit])

	var start_center := weather.field.storm_center()
	weather.field.mode = WeatherField.Mode.STORM
	var wet_speed := 0.0
	var stopped_for_crossing := false
	var crossed := false
	var resumed := false
	for i in 900:
		await physics_frame
		var car := users.cars[0]
		if i < 30:
			wet_speed = maxf(wet_speed, car.target_speed)
		if car.yielding and car.speed < 0.1 and car.crossing - car.station >= RoadUsers.STOP_DISTANCE - 0.1:
			stopped_for_crossing = true
		if users.pedestrian_state == RoadUsers.PedestrianState.CROSS:
			crossed = true
			for vehicle in users.cars:
				_check(absf(vehicle.crossing - vehicle.station) >= RoadUsers.CROSSWALK_CLEARANCE - 0.03,
					"both lanes stay clear while the pedestrian crosses")
		if crossed and not car.yielding and car.station > car.crossing and car.speed > 1.0:
			resumed = true
		if stopped_for_crossing and resumed and users.intent == &"wait_under_shelter":
			break
	_check(stopped_for_crossing and crossed and resumed, "vehicle stops, yields and resumes")
	_check(users.intent == &"wait_under_shelter", "storm causes the pedestrian to wait under shelter")
	_check(wet_speed > 0.0 and wet_speed < users.cars[0].limit * 0.88, "rain reduces the planned vehicle speed")
	_check(weather.field.storm_center().distance_to(start_center) > 1.0, "weather core moves in world space")
	var tracked := users.cars[0]
	player.position = tracked.curve.sample_baked(tracked.station + 3.4) + Vector3.UP * 0.08
	for i in 2:
		await physics_frame
	_check(tracked.target_speed < 0.15, "the driver brakes for the player standing in its lane")

	var sample := Vector2(country.shelter_position.x, country.shelter_position.z)
	var previous_wet := weather.field.wetness_at(sample)
	weather.field.mode = WeatherField.Mode.CLEAR
	for i in 80:
		await physics_frame
	var dry_wet := weather.field.wetness_at(sample)
	_check(previous_wet > 0.70 and dry_wet > 0.50 and dry_wet < previous_wet, "pavement dries gradually after rain stops")
	weather.field.mode = WeatherField.Mode.LOCAL

	player.position = Vector3(45.0, 0.07, 19.0)
	player.velocity = Vector3.ZERO
	Input.action_press("move_right")
	Input.action_press("sprint")
	for i in 950:
		await physics_frame
		if player.position.x > 104.0:
			break
	Input.action_release("move_right")
	Input.action_release("sprint")
	_check(player.position.x > 104.0 and player.is_on_floor(), "player walks from the district onto the uphill rural road")
	_check(weather.field.rain_at(Vector2(player.position.x, player.position.z)) > 0.45, "walking enters the local storm")
	_check(level.get_node("Player") == player and level.get_parent() == root, "traversal keeps the scene and player")
	print("Countryside failures: ", failures)
	quit(0 if failures == 0 else 1)


func _capture(level: Node, weather: Weather, player: CharacterBody3D, folder: String) -> void:
	if DisplayServer.get_name() == "headless":
		_check(false, "visual capture requires a display renderer")
		return
	DirAccess.make_dir_recursive_absolute(folder)
	level.get_node("HUD").hide()
	level.get_node("WorldMap").hide()
	player.position = Vector3(103, 2.08, 19)
	player.hide()
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.position = Vector3(81, 4.45, 23.8)
	camera.look_at(Vector3(138, 5.9, 14.0))
	camera.fov = 67.0
	camera.make_current()
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
	print("Capture view ready at ", root.size)
	weather.field.mode = WeatherField.Mode.CLEAR
	weather.field.tick(125.0)
	await _save_after_frames(folder.path_join("countryside-clear.png"), 85)
	weather.field.mode = WeatherField.Mode.STORM
	for i in 170:
		await physics_frame
	paused = true
	var storm := await _save_after_frames(folder.path_join("countryside-storm.png"), 25)
	weather.set_clouds_enabled(false)
	var no_clouds := await _save_after_frames(folder.path_join("countryside-storm-clouds-off.png"), 25)
	var difference := 0.0
	for x in range(100, storm.get_width() - 100, 10):
		for y in range(8, 78, 5):
			var cloudy := storm.get_pixel(x, y).get_luminance()
			var plain := no_clouds.get_pixel(x, y).get_luminance()
			difference += absf(cloudy - plain)
	_check(no_clouds.get_pixel(floori(storm.get_width() * 0.5), 8).get_luminance() > 0.09, "sky background renders")
	_check(difference > 4.0, "raymarched volumes visibly affect the sky")
	paused = false
	weather.set_clouds_enabled(true)
	weather.field.mode = WeatherField.Mode.LOCAL
	player.position = Vector3(142.0, 5.0, -24.0)
	camera.position = Vector3(141.2, 5.75, -22.8)
	camera.look_at(Vector3(153.0, 0.3, -38.0))
	await _save_after_frames(folder.path_join("countryside-wetland.png"), 65)


func _save_after_frames(path: String, count: int) -> Image:
	for i in count:
		await RenderingServer.frame_post_draw
	var viewport := root.get_viewport_rid()
	var cpu := PackedFloat32Array()
	var gpu := PackedFloat32Array()
	for i in 45:
		await RenderingServer.frame_post_draw
		cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(viewport))
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(viewport))
	var draw_calls := RenderingServer.viewport_get_render_info(viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE,
		RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	cpu.sort()
	gpu.sort()
	print("%s | viewport CPU p95 %.2f ms | GPU p95 %.2f ms | draw calls %d" % [
		path.get_file(), cpu[42], gpu[42], draw_calls])
	await RenderingServer.frame_post_draw
	var snapshot := root.get_texture().get_image()
	_check(snapshot.save_png(path) == OK, "capture saved to " + path)
	return snapshot
