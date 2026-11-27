extends SceneTree

const ControlIntentScript = preload("res://control/control_intent.gd")
const SmartCameraRigScript = preload("res://addons/smart_camera/smart_camera_rig.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")

var _errors := 0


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


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var level: Node3D = (load("res://world/ban_klang.tscn") as PackedScene).instantiate() as Node3D
	root.add_child(level)
	await _wait_ticks(45)

	var player: CharacterBody3D = level.get_node("Player")
	var region: Node3D = level.get_node("Region")
	var map_layer: CanvasLayer = level.get_node("WorldMap")
	var interaction_lbl: Label = level.get_node("HUD/Margin/Guide/Stack/Interaction")
	var location_lbl: Label = level.get_node("HUD/Margin/Guide/Stack/Location")
	var tm: Node = level.traffic_manager
	var pm: Node = level.pedestrian_manager
	var boarding: Node = level.vehicle_boarding
	var yard_pickup: Node3D = level.freight_yard_pickup

	_check(tm != null and pm != null and boarding != null, "TrafficManager, PedestrianManager, and VehicleBoarding wired into ban_klang")
	_check(yard_pickup != null and is_instance_valid(yard_pickup), "Guaranteed Freight Yard pickup truck spawned on apron")
	_check(tm.active_cars.size() > 0 or tm.parked_cars.size() > 0,
		"Map-wide traffic spawned around Freight District (active=%d, parked=%d)" % [tm.active_cars.size(), tm.parked_cars.size()])
	_check(pm.active_peds.size() > 0, "Ambient pedestrians spawned around Freight District (peds=%d)" % pm.active_peds.size())

	# Attach scripted intent source so we drive the whole steal -> drive -> exit -> re-enter loop via ControlIntent
	var scripted := ScriptedIntentSource.new()
	player.set_intent_source(scripted)

	# 0. Verify Freight Yard parked pickup truck is enterable with 'E  Drive ...' prompt,
	#    board -> drive -> exit -> hold W for 30 ticks and assert ZERO input mirroring (< 0.05 m drift, engine_force == 0.0)
	if yard_pickup != null and is_instance_valid(yard_pickup):
		var weather := level.get_node("Weather")
		var pickup_lights := yard_pickup.get_node("VehicleLights") as Node3D
		weather.day_night.paused = true
		weather.set_time_of_day(0.0)
		await _wait_ticks(15)
		_check(not tm.active_cars.is_empty() and tm.active_cars.all(func(car) -> bool: return car.lights.visible),
			"moving NPCs use running lights at midnight")
		await _press_lights_key()
		_check(not pickup_lights.visible, "L leaves a parked pickup off while on foot")
		var pickup_side := yard_pickup.global_position + Vector3(0.0, 0.0, 2.1)
		pickup_side.y = maxf(float(region.ground_height(Vector2(pickup_side.x, pickup_side.z))), 0.06) + 0.05
		player.global_position = pickup_side
		player.reset_physics_interpolation()
		await _wait_ticks(6)
		var pickup_nearby: Dictionary = boarding.get_nearby_vehicle()
		_check(not pickup_nearby.is_empty() and pickup_nearby.get("target") == yard_pickup,
			"Freight Yard pickup truck detected within 4.5m")
		_check(interaction_lbl.text.begins_with("E  Drive ") and interaction_lbl.text.to_lower().contains("pickup"),
			"HUD displays 'E  Drive Pickup...' for Freight Yard pickup (got '%s')" % interaction_lbl.text)

		# Board pickup via E, drive briefly, then exit
		scripted.next_intent.interact = true
		await _wait_ticks(3)
		scripted.next_intent.interact = false
		await _wait_ticks(6)
		_check(boarding.is_driving() and boarding.get_active_vehicle() == yard_pickup,
			"Player boards Freight Yard pickup truck with E")
		_check(pickup_lights.visible, "boarding at midnight turns on the pickup lights")
		_check(interaction_lbl.text.contains("L Lights"), "driving HUD exposes the L binding")
		await _press_lights_key()
		await _wait_ticks(15)
		_check(not pickup_lights.visible, "manual off stays off across automatic lighting updates")
		await _press_lights_key()
		_check(pickup_lights.visible, "pressing L again restores the lights")

		await _wait_ticks(22) # clear exit cooldown
		scripted.next_intent.interact = true
		await _wait_ticks(3)
		scripted.next_intent.interact = false
		await _wait_ticks(15)
		_check(not boarding.is_driving(), "Player exits Freight Yard pickup truck cleanly")
		_check(not pickup_lights.visible, "exiting turns off the running lights")
		weather.set_time_of_day(12.0)
		weather.field.mode = WeatherField.Mode.STORM
		await _wait_ticks(15)
		_check(tm.active_cars.all(func(car) -> bool: return car.lights.visible),
			"moving NPCs use running lights in heavy rain at noon")
		weather.field.mode = WeatherField.Mode.CLEAR
		await _wait_ticks(15)
		_check(tm.active_cars.all(func(car) -> bool: return not car.lights.visible),
			"moving NPCs turn off running lights in clear daylight")
		weather.field.mode = WeatherField.Mode.LOCAL
		weather.set_time_of_day(9.5)
		weather.day_night.paused = false

		# Regression check: hold W (move_forward) for 30 ticks; player walks away, exited pickup moves < 0.05 m & engine_force == 0
		var pickup_parked_pos: Vector3 = yard_pickup.global_position
		var player_walk_start: Vector3 = player.global_position
		scripted.next_intent.move = Vector2(0.0, -1.0)
		await _wait_ticks(30)
		scripted.next_intent.move = Vector2.ZERO
		await _wait_ticks(4)
		var pickup_drift := yard_pickup.global_position.distance_to(pickup_parked_pos)
		var player_walked_yard := player.global_position.distance_to(player_walk_start)
		_check(player_walked_yard > 0.5, "Player walks normally after exiting pickup (walked=%.2fm)" % player_walked_yard)
		_check(pickup_drift < 0.05 and is_zero_approx(float(yard_pickup.engine_force)),
			"Exited pickup ignores player walking input (drift=%.4fm, engine_force=%.2f)" % [pickup_drift, float(yard_pickup.engine_force)])

	# 1. Stand right beside a live NPC traffic car and verify steal prompt
	var target_npc: Variant = tm.active_cars[0] if not tm.active_cars.is_empty() else tm.parked_cars[0]
	var npc_body: Node3D = target_npc.body
	var side_spot := npc_body.global_position + npc_body.global_basis.x * 2.2
	side_spot.y = region.ground_height(Vector2(side_spot.x, side_spot.z)) + 0.1
	player.global_position = side_spot
	player.reset_physics_interpolation()
	await _wait_ticks(6)

	var nearby: Dictionary = boarding.get_nearby_vehicle()
	_check(not nearby.is_empty(), "VehicleBoarding detects nearby NPC car within 4.5m")
	_check(interaction_lbl.text.begins_with("E  Steal ") or interaction_lbl.text.begins_with("E  Drive "),
		"HUD displays steal/drive prompt (got '%s')" % interaction_lbl.text)

	# 2. Press E (interact) to steal the NPC car -> promoted to live DrivableCar
	scripted.next_intent.interact = true
	await _wait_ticks(3)
	scripted.next_intent.interact = false
	await _wait_ticks(5)

	var stolen_car: Node3D = boarding.get_active_vehicle()
	_check(boarding.is_driving() and player.is_driving and stolen_car != null,
		"Pressing E steals NPC car and promotes it to live DrivableCar")
	_check(not player.avatar.visible, "Player avatar hidden while driving")
	_check(player.camera.current and not stolen_car.cam.current,
		"SmartCameraRig retains active Camera3D during vehicle handoff")
	_check(interaction_lbl.text.begins_with("E  Exit "),
		"HUD switches to exit/drive prompt while driving (got '%s')" % interaction_lbl.text)

	# 3. Verify F5 camera mode cycling still works while driving
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(5)
	_check(player.camera_rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_FRONT,
		"F5 cycles camera mode to 3P-Front while driving")
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(5)
	_check(player.camera_rig.mode == SmartCameraRigScript.Mode.FIRST_PERSON,
		"F5 cycles camera mode to 1P cabin view while driving")
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(5)
	_check(player.camera_rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_BACK,
		"F5 cycles camera mode back to 3P-Back chase while driving")

	# 4. Drive the stolen car forward along Market Road via ControlIntent
	# Place cleanly on open Market Road pointing west (-X) toward Old Town / Downtown for deterministic driving check
	var road_start := Vector3(-45.0, region.ground_height(Vector2(-45.0, 19.0)) + 0.35, 19.0)
	stolen_car.global_position = road_start
	stolen_car.global_rotation = Vector3(0.0, -PI * 0.5, 0.0) # +Z points -X (west along Market Road)
	stolen_car.linear_velocity = Vector3.ZERO
	stolen_car.angular_velocity = Vector3.ZERO
	await _wait_ticks(6)

	scripted.next_intent.move = Vector2(0.0, -1.0) # W = throttle forward
	await _wait_ticks(150) # 2.5 seconds driving west across Freight -> Old Town boundary (x < -100)
	scripted.next_intent.move = Vector2.ZERO
	await _wait_ticks(10)

	var driven_dist := stolen_car.global_position.distance_to(road_start)
	_check(driven_dist > 14.0, "Stolen DrivableCar accelerates and drives via ControlIntent (dist=%.1fm)" % driven_dist)
	_check(player.global_position.distance_to(stolen_car.global_position) < 0.5,
		"Player tracks driven car position for Region/Weather/Map streaming")

	# Drive across into Old Town / Downtown to verify tile streaming, GPS, and district HUD follow seamlessly
	var downtown_road := Vector3(-210.0, region.ground_height(Vector2(-210.0, 19.0)) + 0.35, 19.0)
	stolen_car.global_position = downtown_road
	stolen_car.linear_velocity = Vector3.ZERO
	stolen_car.angular_velocity = Vector3.ZERO
	await _wait_ticks(15)
	await process_frame
	await process_frame

	_check(region.active_cells.has(region.cell_id(Vector2(-210.0, 19.0))),
		"Region collision tile streaming follows driven car into Downtown")
	_check(location_lbl.text.contains("DOWNTOWN"),
		"District HUD updates while driving across districts (got '%s')" % location_lbl.text)
	_check(map_layer._mini.player_position.distance_to(Vector2(stolen_car.global_position.x, stolen_car.global_position.z)) < 2.0,
		"WorldMap/minimap tracks driven car seamlessly")
	var gps_router = map_layer.get_gps_router()
	_check(gps_router != null and gps_router.active, "GTA GPS stays active while driving")

	# 5. Press E to exit cleanly onto the street
	await _wait_ticks(25) # ensure exit cooldown cleared
	scripted.next_intent.interact = true
	await _wait_ticks(3)
	scripted.next_intent.interact = false
	await _wait_ticks(10)

	_check(not boarding.is_driving() and not player.is_driving, "Pressing E exits stolen car cleanly")
	_check(player.avatar.visible, "Player avatar restored on exit")
	var exit_ground: float = float(region.ground_height(Vector2(player.global_position.x, player.global_position.z)))
	_check(absf(player.global_position.y - exit_ground) < 1.2,
		"Player lands safely on street ground on exit (y=%.2f, ground=%.2f)" % [player.global_position.y, exit_ground])
	_check(player.global_position.distance_to(stolen_car.global_position) < 5.0,
		"Player exits adjacent to stolen car (dist=%.2fm)" % player.global_position.distance_to(stolen_car.global_position))
	_check(tm.persistent_vehicles.has(stolen_car) and not stolen_car.is_occupied,
		"Exited stolen car stays parked in persistent_vehicles and unoccupied")

	# 5b. Verify exited stolen car also has controls disabled and engine_force == 0 while player walks
	scripted.next_intent.move = Vector2(0.0, -1.0)
	await _wait_ticks(30)
	scripted.next_intent.move = Vector2.ZERO
	await _wait_ticks(4)
	_check(not bool(stolen_car.controls_enabled) and is_zero_approx(float(stolen_car.engine_force)),
		"Exited stolen car has controls_enabled=false and engine_force=0 (engine_force=%.2f)" % float(stolen_car.engine_force))

	# 6. Walk back beside parked stolen car and verify it can be re-entered with E
	var reenter_spot := stolen_car.global_position + stolen_car.global_basis.x * 2.2
	reenter_spot.y = float(region.ground_height(Vector2(reenter_spot.x, reenter_spot.z))) + 0.1
	player.global_position = reenter_spot
	player.reset_physics_interpolation()
	await _wait_ticks(25)
	var reenter_info: Dictionary = boarding.get_nearby_vehicle()
	_check(not reenter_info.is_empty() and reenter_info.get("target") == stolen_car,
		"Parked stolen car remains discoverable for re-entry")
	_check(interaction_lbl.text.begins_with("E  Drive "),
		"HUD shows 'E  Drive ...' for parked unoccupied car (got '%s')" % interaction_lbl.text)

	scripted.next_intent.interact = true
	await _wait_ticks(3)
	scripted.next_intent.interact = false
	await _wait_ticks(6)
	_check(boarding.is_driving() and boarding.get_active_vehicle() == stolen_car,
		"Player successfully re-enters parked stolen car with E")

	level.queue_free()
	await process_frame
	print("Boarding world smoke failures: ", _errors)
	quit(int(_errors > 0))


func _press_lights_key() -> void:
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = KEY_L
		event.pressed = pressed
		Input.parse_input_event(event)
		await process_frame


func _wait_ticks(count: int) -> void:
	for i in count:
		await physics_frame


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
