extends SceneTree

const SAMPLE_COUNT := 32
var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("Visibility benchmark requires a rendering driver.")
		quit(1)
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var level: Node3D = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	var region := level.get_node("Region")
	var weather := level.get_node("Weather")
	weather.field.mode = 1
	weather.set_clouds_enabled(false)
	for i in 25:
		await process_frame
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.current = true
	camera.far = 1600.0
	camera.fov = 66.0
	paused = true
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
	print("Visibility A/B · ", RenderingServer.get_video_adapter_name(), " · ", RenderingServer.get_video_adapter_api_version(),
		" · ", root.size, " · full detail vs enabled · visible 3D pass")
	var ground: float = region.ground_height(Vector2(-206, 7))
	var cases := [
		["Civic Plaza", Vector3(-206, ground + 2.8, 7), Vector3(-280, ground + 5.0, -47)],
		["Regional overlook", Vector3(55, 315, 439), Vector3(27, 0, -64)],
	]
	for shot: Array in cases:
		camera.look_at_from_position(shot[1], shot[2])
		var samples := [[], []]
		for enabled in [false, true, true, false]:
			region.set_visibility_lod(enabled)
			for i in 10:
				await RenderingServer.frame_post_draw
			for i in SAMPLE_COUNT:
				await RenderingServer.frame_post_draw
				samples[int(enabled)].append(_snapshot())
		var full := _report(shot[0], "full", samples[0])
		var optimized := _report(shot[0], "LOD", samples[1])
		if optimized.y >= full.y or optimized.x > full.x:
			_failures += 1
			printerr("FAIL: range culling should reduce visible geometry without adding draws at ", shot[0])
	level.queue_free()
	for i in 3:
		await process_frame
	quit(int(_failures > 0))


func _snapshot() -> Vector4:
	var viewport := root.get_viewport_rid()
	return Vector4(root.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME),
		root.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_PRIMITIVES_IN_FRAME),
		RenderingServer.viewport_get_measured_render_time_cpu(viewport),
		RenderingServer.viewport_get_measured_render_time_gpu(viewport))


func _report(shot: String, config: String, samples: Array) -> Vector2i:
	var draw := int(_percentile(samples, 0, 0.5))
	var triangles := int(_percentile(samples, 1, 0.5))
	print("%s | %s | %d draws | %d primitives | CPU p95 %.2f ms | GPU p95 %.2f ms" %
		[shot, config, draw, triangles, _percentile(samples, 2, 0.95), _percentile(samples, 3, 0.95)])
	return Vector2i(draw, triangles)


func _percentile(samples: Array, component: int, rank: float) -> float:
	var values: Array[float] = []
	for value: Vector4 in samples:
		values.append(value[component])
	values.sort()
	return values[ceili(values.size() * rank) - 1]
