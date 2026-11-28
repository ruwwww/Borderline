extends SceneTree
## Run with a display renderer and --fixed-fps 60 to check rendered rain.

const RainEffects = preload("res://world/weather/rain_effects.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")
const MIN_CHANGED_PIXELS := 32

var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("Rain visibility test requires a display renderer")
		quit(1)
		return
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color("#263141")
	root.add_child(environment)
	var ground := CSGBox3D.new()
	ground.size = Vector3(70.0, 1.0, 70.0)
	ground.position.y = -0.5
	ground.use_collision = true
	root.add_child(ground)
	var camera := Camera3D.new()
	camera.position = Vector3(0.0, 3.0, 0.0)
	root.add_child(camera)
	camera.make_current()
	var effects := RainEffects.new()
	root.add_child(effects)
	var field := WeatherField.new()
	field.mode = WeatherField.Mode.STORM
	for i in 35:
		await physics_frame
		effects.tick(1.0 / 60.0, camera, field)
	var weakest := INF
	var strongest := 0.0
	for i in 8:
		var pixels := await _check_view(effects, camera, field, Vector3(-0.08, TAU * i / 8.0, 0.0), "heading %d" % (i * 45))
		weakest = minf(weakest, pixels)
		strongest = maxf(strongest, pixels)
	if weakest < strongest * 0.45:
		failures += 1
		printerr("FAIL: rain coverage drops disproportionately while turning")
	await _check_view(effects, camera, field, Vector3(1.45, 0.5, 0.0), "look up")
	await _check_view(effects, camera, field, Vector3(-1.24, 0.8, 0.0), "look down")
	var into_rain := Basis.looking_at(-RainEffects.VELOCITY).get_euler()
	await _check_view(effects, camera, field, into_rain, "look into falling drops")
	ground.position.x = 1100.0
	camera.position.x = 1100.0
	await _check_view(effects, camera, field, Vector3(-0.08, PI, 0.0), "outside old city bounds")
	camera.position.y = 160.0
	await _check_view(effects, camera, field, Vector3(-0.08, PI, 0.0), "airborne without ground collision")
	var roof := CSGBox3D.new()
	roof.size = Vector3(80.0, 1.0, 80.0)
	roof.position = Vector3(1100.0, 8.0, 0.0)
	roof.use_collision = true
	root.add_child(roof)
	camera.position.y = 3.0
	await _check_view(effects, camera, field, Vector3.ZERO, "under a roof", false)
	field.mode = WeatherField.Mode.CLEAR
	await _check_view(effects, camera, field, Vector3(1.45, 0.5, 0.0), "clear weather", false)
	print("Rain visibility failures: ", failures)
	quit(0 if failures == 0 else 1)


func _check_view(effects: Node3D, camera: Camera3D, field: WeatherField, rotation: Vector3, label: String,
		expects_rain := true) -> int:
	camera.rotation = rotation
	# Give physics one tick to commit new colliders, then measure immediately after rotation.
	await physics_frame
	await physics_frame
	effects.tick(1.0 / 60.0, camera, field)
	effects.show()
	await RenderingServer.frame_post_draw
	var rain := root.get_texture().get_image()
	effects.hide()
	await RenderingServer.frame_post_draw
	var clear := root.get_texture().get_image()
	var count := 0
	for y in range(roundi(rain.get_height() * 0.125), roundi(rain.get_height() * 0.875)):
		for x in range(roundi(rain.get_width() * 0.125), roundi(rain.get_width() * 0.875)):
			if absf(rain.get_pixel(x, y).get_luminance() - clear.get_pixel(x, y).get_luminance()) > 0.035:
				count += 1
	print("%s | precipitation pixels: %d" % [label, count])
	if (expects_rain and count < MIN_CHANGED_PIXELS) or (not expects_rain and count > 0):
		failures += 1
		printerr("FAIL: ", label)
	return count
