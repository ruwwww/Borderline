extends SceneTree
## Headless verification smoke suite for Gulf Port Map performance, paused interactivity,
## wider road-ahead minimap scaling, and camera-direction minimap rotation (`#170`, `#171`, `#175`).

const ControlIntentScript = preload("res://control/control_intent.gd")
const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const RIVER_HUB_XZ := Vector2(64000.0, 64000.0)

var _failures := 0


class ScriptedIntentSource:
	extends RefCounted
	var next_intent: ControlIntentScript = ControlIntentScript.new()

	func sample_intent(_delta: float) -> ControlIntentScript:
		var out: ControlIntentScript = next_intent.duplicate_intent()
		next_intent.swap_shoulder = false
		next_intent.cycle_camera_mode = false
		next_intent.equip_preset_request = &""
		next_intent.look_delta = Vector2.ZERO
		return out


func _initialize() -> void:
	call_deferred("_run")


func _check(ok: bool, label: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)


func _wait_physics(ticks: int) -> void:
	for _i in ticks:
		await physics_frame


func _wait_process(frames: int) -> void:
	for _i in frames:
		await process_frame


func _run() -> void:
	var scene_res := load("res://world/gulf_port/gulf_port.tscn") as PackedScene
	_check(scene_res != null, "gulf_port.tscn loads")
	if scene_res == null:
		quit(1)
		return
	var level := scene_res.instantiate() as Node3D
	root.add_child(level)
	await _wait_physics(24)

	var player: CharacterBody3D = level.get_node("Player") as CharacterBody3D
	var map_layer: CanvasLayer = level.get("_map_layer") as CanvasLayer
	var tm: Node = level.get("_traffic_manager") as Node
	var boarding: Node = level.get("_vehicle_boarding") as Node
	var full_map: Control = map_layer.get("_map") as Control
	var mini: Control = map_layer.get("_mini") as Control

	_check(player != null and map_layer != null and full_map != null and mini != null, "Core map & player nodes exist")

	# 1. Map Fit, Performance & Zero Re-Upload
	map_layer.call("toggle_map")
	await _wait_process(2)
	_check(bool(map_layer.call("is_map_open")) and paused, "toggle_map() opens map and pauses SceneTree")

	var full_mesh: Variant = full_map.get("_areas_mesh")
	var mini_mesh: Variant = mini.get("_areas_mesh")
	_check(full_mesh is ArrayMesh and mini_mesh is ArrayMesh, "Both _map and _mini have baked ArrayMesh _areas_mesh")

	var full_scale := float(full_map.call("_scale"))
	_check(full_scale > 0.005 and full_scale < 0.1, "_map._scale() fits 12km bounds without old 0.1 clamp (scale=%.5f)" % full_scale)

	var orig_mesh_id := (full_mesh as Object).get_instance_id() if full_mesh is Object else 0
	var toggle_total_ms := 0.0
	var max_toggle_ms := 0.0
	for _i in range(5):
		var t0 := Time.get_ticks_usec()
		map_layer.call("toggle_map") # close
		map_layer.call("toggle_map") # reopen
		var dt_ms := (Time.get_ticks_usec() - t0) / 1000.0
		toggle_total_ms += dt_ms
		max_toggle_ms = maxf(max_toggle_ms, dt_ms * 0.5)
	var avg_toggle_ms := toggle_total_ms / 10.0
	var after_mesh: Variant = full_map.get("_areas_mesh")
	var after_mesh_id := (after_mesh as Object).get_instance_id() if after_mesh is Object else -1
	_check(after_mesh_id == orig_mesh_id, "Toggling M map 5x preserves exact _areas_mesh instance (zero rebuilds)")
	_check(avg_toggle_ms < 10.0, "Fast map toggle (<10 ms avg; avg=%.3f ms, max=%.3f ms)" % [avg_toggle_ms, max_toggle_ms])

	# Pump 30 redraw frames while paused
	for _f in range(30):
		full_map.queue_redraw()
		await process_frame

	# 2. Immediate Paused Click / Right-Click / Zoom / Pan Responsiveness
	_check(paused and bool(map_layer.call("is_map_open")), "Still paused with map open before input tests")
	var click_world := Vector2(-1600.0, 400.0)
	var click_screen: Vector2 = full_map.call("_to_screen", click_world)

	var lmb_down := InputEventMouseButton.new()
	lmb_down.button_index = MOUSE_BUTTON_LEFT
	lmb_down.pressed = true
	lmb_down.position = click_screen
	full_map.call("_gui_input", lmb_down)

	var lmb_up := InputEventMouseButton.new()
	lmb_up.button_index = MOUSE_BUTTON_LEFT
	lmb_up.pressed = false
	lmb_up.position = click_screen
	full_map.call("_gui_input", lmb_up)

	var paused_route: PackedVector2Array = full_map.get("gps_route")
	_check(
		bool(full_map.get("has_waypoint")) and bool(full_map.get("gps_active")) and paused_route.size() >= 2,
		"Left-click while paused immediately sets waypoint & GPS route (has_wp=%s active=%s pts=%d)" % [
			str(full_map.get("has_waypoint")), str(full_map.get("gps_active")), paused_route.size()
		]
	)

	var rmb := InputEventMouseButton.new()
	rmb.button_index = MOUSE_BUTTON_RIGHT
	rmb.pressed = true
	rmb.position = click_screen
	full_map.call("_gui_input", rmb)
	_check(
		not bool(full_map.get("has_waypoint")) and not bool(full_map.get("gps_active")),
		"Right-click while paused immediately clears waypoint & GPS route"
	)

	# Wheel zoom up/down across 0.65..24.0
	for _w in range(28):
		var wu := InputEventMouseButton.new()
		wu.button_index = MOUSE_BUTTON_WHEEL_UP
		wu.pressed = true
		wu.position = full_map.size * 0.5
		full_map.call("_gui_input", wu)
	var zoom_hi := float(full_map.get("_zoom"))
	for _w in range(40):
		var wd := InputEventMouseButton.new()
		wd.button_index = MOUSE_BUTTON_WHEEL_DOWN
		wd.pressed = true
		wd.position = full_map.size * 0.5
		full_map.call("_gui_input", wd)
	var zoom_lo := float(full_map.get("_zoom"))
	_check(zoom_hi >= 23.9 and zoom_hi <= 24.01 and zoom_lo >= 0.64 and zoom_lo <= 0.66,
		"Zoom spans 0.65..24.0 cleanly while paused (lo=%.3f, hi=%.3f)" % [zoom_lo, zoom_hi])

	# Left-drag pan while paused (must pan and NOT drop waypoint)
	full_map.call("reset_camera")
	var drag_start := full_map.size * 0.5
	var drag_down := InputEventMouseButton.new()
	drag_down.button_index = MOUSE_BUTTON_LEFT
	drag_down.pressed = true
	drag_down.position = drag_start
	full_map.call("_gui_input", drag_down)

	var drag_move := InputEventMouseMotion.new()
	drag_move.position = drag_start + Vector2(85.0, -55.0)
	drag_move.relative = Vector2(85.0, -55.0)
	full_map.call("_gui_input", drag_move)

	var drag_up := InputEventMouseButton.new()
	drag_up.button_index = MOUSE_BUTTON_LEFT
	drag_up.pressed = false
	drag_up.position = drag_start + Vector2(85.0, -55.0)
	full_map.call("_gui_input", drag_up)

	var pan_after: Vector2 = full_map.get("_pan")
	_check(pan_after.length() > 10.0 and not bool(full_map.get("has_waypoint")),
		"Left-drag pans map while paused without dropping waypoint (pan=%s)" % [pan_after])

	# Close map, teleport to River Hub and back while toggling map cleanly
	map_layer.call("toggle_map")
	await _wait_physics(4)
	map_layer.teleport_requested.emit(RIVER_HUB_XZ, 520.0)
	await _wait_physics(8)
	map_layer.call("toggle_map")
	await _wait_process(4)
	map_layer.call("toggle_map")
	await _wait_physics(4)
	map_layer.teleport_requested.emit(GULF_PORT_ORIGIN, 0.0)
	await _wait_physics(12)
	map_layer.call("toggle_map")
	await _wait_process(4)
	map_layer.call("toggle_map")
	await _wait_physics(4)

	# 3. Wider Road-Ahead Minimap & Camera-Direction Rotation
	var foot_scale := float(mini.get("minimap_scale"))
	_check(foot_scale <= 0.6 and absf(foot_scale - 0.45) < 0.02, "On-foot minimap_scale == 0.45 (got %.3f)" % foot_scale)

	# Driving scale check via real Pickup Truck boarding
	player.set("developer_input_locked", false)
	var scripted := ScriptedIntentSource.new()
	player.call("set_intent_source", scripted)
	var persistent: Array = tm.get("persistent_vehicles") if tm != null else []
	var pickup: Node3D = persistent[0] as Node3D if not persistent.is_empty() else null
	var drive_scale := -1.0
	if pickup != null and is_instance_valid(pickup):
		var side_pos := pickup.global_position + Vector3(0.0, 0.0, -2.2)
		side_pos.y = float(level.call("ground_height_local", Vector2(side_pos.x, side_pos.z))) + 0.08
		player.global_position = side_pos
		player.velocity = Vector3.ZERO
		player.call("reset_physics_interpolation")
		await _wait_physics(10)
		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(8)
		_check(bool(boarding.call("is_driving")), "Boarded pickup for driving minimap_scale check")
		drive_scale = float(mini.get("minimap_scale"))
		_check(absf(drive_scale - 0.30) < 0.02 and drive_scale < foot_scale,
			"Driving minimap_scale == 0.30 < on-foot (got %.3f)" % drive_scale)
		# Exit back on foot
		await _wait_physics(25)
		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(10)
	else:
		_check(false, "Found parked pickup for driving minimap_scale check")

	# Flying scale check
	level.call("_toggle_flight")
	await _wait_physics(6)
	var fly_scale := float(mini.get("minimap_scale"))
	_check(absf(fly_scale - 0.14) < 0.02 and fly_scale < drive_scale,
		"Flying minimap_scale == 0.14 < driving (got %.3f)" % fly_scale)
	level.call("_toggle_flight")
	await _wait_physics(8)

	# Camera-direction rotation (rotate camera yaw without turning avatar)
	var avatar_rot_before: float = float(player.avatar.rotation.y)
	player.camera_rig.apply_look_delta(Vector2(PI * 0.5, 0.0), 1.0)
	player.camera_rig.step(0.0)
	await _wait_physics(12)
	mini.call("snap_orientation")

	var cam_fwd: Vector3 = -player.camera.global_basis.z
	var expected_hdg := Vector2(cam_fwd.x, cam_fwd.z).normalized()
	var actual_hdg: Vector2 = player.call("get_map_heading")
	var expected_rot := wrapf(-PI * 0.5 - expected_hdg.angle(), -PI, PI)
	var actual_rot := float(mini.call("get_view_rotation"))
	var rot_err := absf(angle_difference(actual_rot, expected_rot))
	_check(absf(float(player.avatar.rotation.y) - avatar_rot_before) < 0.05,
		"Avatar yaw stayed unchanged while camera rotated (before=%.3f after=%.3f)" % [avatar_rot_before, float(player.avatar.rotation.y)])
	_check(actual_hdg.distance_to(expected_hdg) < 0.05,
		"player.get_map_heading() matches -camera.global_basis.z XZ (actual=%s expected=%s)" % [actual_hdg, expected_hdg])
	_check(rot_err < 0.15,
		"_mini.get_view_rotation() matches user camera direction (actual=%.3f expected=%.3f err=%.4f)" % [actual_rot, expected_rot, rot_err])

	level.queue_free()
	await process_frame
	print("GULF_PORT_MAP_PERF_SMOKE | full_scale=%.5f avg_toggle=%.3fms zoom=%.2f..%.2f scales=%.2f/%.2f/%.2f cam_rot_err=%.4f | failures=%d" % [
		full_scale, avg_toggle_ms, zoom_lo, zoom_hi, foot_scale, drive_scale, fly_scale, rot_err, _failures
	])
	quit(0 if _failures == 0 else 1)
