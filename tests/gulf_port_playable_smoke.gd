extends SceneTree
## End-to-end headless verification smoke suite for Playable 3D Gulf Port (`res://world/gulf_port/gulf_port.tscn`).
## Verifies cached startup, grounded spawn & shoulder walk-on, Pickup Truck boarding/driving/input-isolation,
## TrafficManager & PedestrianManager spawning, EnterableBuilding ShaderMaterial UV2 GI + FitOut + InteractiveDoor,
## NavGraph/GpsRouter pathfinding, and regional teleport floating-origin rebasing & return.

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


func _wait_ticks(count: int) -> void:
	for _i in count:
		await physics_frame


func _run() -> void:
	# 1. Fast cached JSON startup
	var t0 := Time.get_ticks_usec()
	var scene_res := load("res://world/gulf_port/gulf_port.tscn") as PackedScene
	_check(scene_res != null, "gulf_port.tscn loads as PackedScene")
	if scene_res == null:
		quit(1)
		return
	var level := scene_res.instantiate() as Node3D
	root.add_child(level)
	var boot_ms := (Time.get_ticks_usec() - t0) / 1000.0
	await _wait_ticks(35)

	_check(bool(level.get("_ready_to_play")), "Gulf Port finished startup cleanly")
	_check(boot_ms < 20000.0, "Fast cached JSON startup (<20s, actual=%.1f ms)" % boot_ms)
	var layout: Dictionary = level.get("_layout")
	_check((layout.get("nodes", []) as Array).size() == 1750 and (layout.get("edges", []) as Array).size() == 2012 and (layout.get("blocks", []) as Array).size() == 262,
		"Loaded pre-baked Gulf Port layout (nodes=%d edges=%d blocks=%d)" % [
			(layout.get("nodes", []) as Array).size(),
			(layout.get("edges", []) as Array).size(),
			(layout.get("blocks", []) as Array).size(),
		])

	var player: CharacterBody3D = level.get_node("Player") as CharacterBody3D
	var district: Node3D = level.get_node("GulfPortDistrict") as Node3D
	var roads: Node3D = level.get("_roads") as Node3D
	var buildings: Node3D = level.get("_buildings") as Node3D
	var tm: Node = level.get("_traffic_manager") as Node
	var pm: Node = level.get("_pedestrian_manager") as Node
	var boarding: Node = level.get("_vehicle_boarding") as Node
	var map_layer: CanvasLayer = level.get("_map_layer") as CanvasLayer

	_check(player != null and district != null and roads != null and buildings != null, "Core scene nodes exist")
	_check(tm != null and pm != null and boarding != null and map_layer != null, "Gameplay managers & map wired")

	# 2. Grounded spawn + lateral walk across BOTH road shoulders (max_step < 0.25 m)
	_check(not bool(player.get("developer_flying")), "Player spawns on foot (developer_flying == false)")
	_check(player.is_on_floor(), "Player is_on_floor() at spawn after physics settle (pos=%s)" % [player.global_position])
	var spawn_pos := player.global_position

	# Unlock input for headless verification and attach scripted intent source
	player.set("developer_input_locked", false)
	var scripted := ScriptedIntentSource.new()
	player.call("set_intent_source", scripted)

	# Walk laterally across Z=0 boulevard from south verge (z=+11.5) to north verge (z=-11.5)
	var walk_x := 36.0
	var start_z := 11.5
	var end_z := -11.5
	var start_y := float(level.call("ground_height_local", Vector2(walk_x, start_z))) + 0.08
	player.global_position = Vector3(walk_x, start_y, start_z)
	player.velocity = Vector3.ZERO
	player.call("reset_physics_interpolation")
	await _wait_ticks(15)
	_check(player.is_on_floor(), "Player grounded on south road verge before cross-walk")

	# Face north (-Z -> camera_yaw = 0.0) and walk forward across both shoulders + road crown
	player.camera_yaw.rotation.y = 0.0
	player.camera_rig.set_look_angles(0.0, -0.1)
	var prev_y := player.global_position.y
	var max_step := 0.0
	var floor_ticks := 0
	var total_walk_ticks := 0
	scripted.next_intent.move = Vector2(0.0, -1.0)
	scripted.next_intent.sprint = true
	for _t in range(420):
		await physics_frame
		total_walk_ticks += 1
		var dy := absf(player.global_position.y - prev_y)
		max_step = maxf(max_step, dy)
		prev_y = player.global_position.y
		if player.is_on_floor():
			floor_ticks += 1
		if player.global_position.z <= end_z:
			break
	scripted.next_intent.move = Vector2.ZERO
	scripted.next_intent.sprint = false
	await _wait_ticks(8)

	_check(player.global_position.z <= -9.5, "Player walked cleanly across both shoulders & road (final_z=%.2f)" % player.global_position.z)
	_check(max_step < 0.25, "Smooth shoulder/crown crossing with no cliff jump (max_step=%.4fm)" % max_step)
	_check(floor_ticks > total_walk_ticks * 0.8, "Player stayed grounded during crossing (%d/%d ticks)" % [floor_ticks, total_walk_ticks])

	# 3. Parked Pickup Truck within 20 m: board -> drive -> exit -> zero input mirroring
	var persistent: Array = tm.get("persistent_vehicles") if tm != null else []
	var pickup: Node3D = null
	var pickup_dist := INF
	for v in persistent:
		if v is Node3D and is_instance_valid(v):
			var d := (v as Node3D).global_position.distance_to(spawn_pos)
			if d < pickup_dist:
				pickup_dist = d
				pickup = v as Node3D
	_check(pickup != null and pickup_dist < 20.0, "Parked Pickup Truck exists within 20m of spawn (dist=%.2fm)" % pickup_dist)

	var driven_dist := 0.0
	var pickup_drift := 0.0
	if pickup != null:
		# Stand next to pickup on road-facing side (away from buildings) so E targets pickup
		var side_pos := pickup.global_position + Vector3(0.0, 0.0, -2.2)
		side_pos.y = float(level.call("ground_height_local", Vector2(side_pos.x, side_pos.z))) + 0.08
		player.global_position = side_pos
		player.velocity = Vector3.ZERO
		player.call("reset_physics_interpolation")
		await _wait_ticks(10)

		var nearby: Dictionary = boarding.call("get_nearby_vehicle")
		_check(not nearby.is_empty() and nearby.get("target") == pickup, "VehicleBoarding detects nearby Pickup Truck")

		# Board with E
		scripted.next_intent.interact = true
		await _wait_ticks(3)
		scripted.next_intent.interact = false
		await _wait_ticks(8)
		_check(bool(boarding.call("is_driving")) and boarding.call("get_active_vehicle") == pickup,
			"Player boards Pickup Truck via E")

		# Align cleanly on boulevard centerline and drive forward
		var road_start := Vector3(45.0, float(level.call("ground_height_local", Vector2(45.0, 0.0))) + 0.35, 0.0)
		pickup.global_position = road_start
		pickup.global_rotation = Vector3(0.0, PI * 0.5, 0.0)
		pickup.set("linear_velocity", Vector3.ZERO)
		pickup.set("angular_velocity", Vector3.ZERO)
		await _wait_ticks(6)

		scripted.next_intent.move = Vector2(0.0, -1.0)
		await _wait_ticks(110)
		scripted.next_intent.move = Vector2.ZERO
		await _wait_ticks(10)
		driven_dist = pickup.global_position.distance_to(road_start)
		_check(driven_dist > 8.0, "Pickup Truck accelerates and drives along road (dist=%.2fm)" % driven_dist)

		# Exit with E
		await _wait_ticks(25)
		scripted.next_intent.interact = true
		await _wait_ticks(3)
		scripted.next_intent.interact = false
		await _wait_ticks(15)
		_check(not bool(boarding.call("is_driving")) and not bool(player.get("is_driving")),
			"Player exits Pickup Truck cleanly via E")

		# Allow parking brake to finish stopping residual driving momentum before walk isolation test
		for _b in range(90):
			var vel: Vector3 = pickup.get("linear_velocity")
			if vel.length() < 0.03:
				break
			await physics_frame

		# Walk forward for 30 ticks; exited pickup must stay parked (zero input mirroring)
		var pickup_parked := pickup.global_position
		var walk_start := player.global_position
		scripted.next_intent.move = Vector2(0.0, -1.0)
		await _wait_ticks(30)
		scripted.next_intent.move = Vector2.ZERO
		await _wait_ticks(4)
		pickup_drift = pickup.global_position.distance_to(pickup_parked)
		var player_walked := player.global_position.distance_to(walk_start)
		_check(player_walked > 0.5, "Player walks normally after exiting pickup (walked=%.2fm)" % player_walked)
		_check(pickup_drift < 0.05 and is_zero_approx(float(pickup.get("engine_force"))) and not bool(pickup.get("controls_enabled")),
			"Exited pickup ignores player walking input (drift=%.4fm, engine_force=%.2f, controls=%s)" % [
				pickup_drift, float(pickup.get("engine_force")), str(pickup.get("controls_enabled"))
			])

	# 4. Active NPC traffic cars & pedestrians
	var active_cars: Array = tm.get("active_cars") if tm != null else []
	var active_peds: Array = pm.get("active_peds") if pm != null else []
	_check(active_cars.size() > 0, "TrafficManager spawns active NPC traffic cars (active=%d)" % active_cars.size())
	_check(active_peds.size() > 0, "PedestrianManager spawns pedestrians on Gulf Port streets (peds=%d)" % active_peds.size())

	# 5. GulfPortBuildings: ShaderMaterial UV2 GI audit, FitOut streaming, and InteractiveDoor toggle
	var lot_count := int(buildings.get("lot_count"))
	var active_enterables := int(buildings.get("active_enterable_count"))
	_check(lot_count > 500, "GulfPortBuildings populated skyline lots (lot_count=%d)" % lot_count)
	_check(active_enterables >= 8, "GulfPortBuildings streamed nearby EnterableBuildings (active=%d)" % active_enterables)

	# 5a. Exact 0-road-overlap audit across EVERY placed lot in GulfPortBuildings._lots
	var all_lots: Array = buildings.get("_lots")
	var kit_plans: Dictionary = buildings.get("_kit_plans")
	var road_overlaps := 0
	for lot_var in all_lots:
		var lot: Dictionary = lot_var
		var center: Vector2 = lot["center"]
		var rot_y := float(lot["rot_y"])
		var kw := float(lot["kit_w"])
		var kd := float(lot["kit_d"])
		var kit_id := str(lot["kit_id"])
		var veranda := float((kit_plans.get(kit_id, {}) as Dictionary).get("veranda", 0.0))
		var obb_center := center + Vector2(0.0, veranda * 0.5).rotated(-rot_y)
		var half_size := Vector2(kw * 0.5, kd * 0.5 + veranda * 0.5)
		if bool(roads.call("is_rect_on_road", obb_center, half_size, rot_y, 1.5)):
			road_overlaps += 1
			if road_overlaps <= 5:
				printerr("ROAD_OVERLAP_LOT: id=%s kit=%s center=%s rot=%.3f half=%s" % [
					str(lot["id"]), kit_id, str(obb_center), rot_y, str(half_size)
				])
	_check(road_overlaps == 0, "0 buildings overlap any Gulf Port road/shoulder (checked=%d, overlaps=%d)" % [all_lots.size(), road_overlaps])

	var shader_mat_count := 0
	var bad_std_emissive := 0
	var fitout_count := 0
	var sample_door: Node3D = null

	for child in buildings.get_children():
		if not (child is Node3D) or not child.has_method("set_gi_exposure"):
			continue
		if child.get("_fitout_loaded") == true or child.get_node_or_null("FitOut") != null:
			fitout_count += 1
		var stack: Array[Node] = [child]
		while not stack.is_empty():
			var cur: Node = stack.pop_back()
			if sample_door == null and cur is Node3D and cur.has_method("toggle") and cur.has_method("prompt_label"):
				sample_door = cur as Node3D
			if cur is MeshInstance3D:
				var mi := cur as MeshInstance3D
				if mi.mesh != null:
					for s_idx in range(mi.mesh.get_surface_count()):
						var mat: Material = mi.get_active_material(s_idx)
						if mat is ShaderMaterial:
							var sm := mat as ShaderMaterial
							if sm.get_shader_parameter("ao_tex") != null or sm.get_shader_parameter("gi_tex") != null:
								shader_mat_count += 1
						elif mat is StandardMaterial3D:
							var std := mat as StandardMaterial3D
							var is_opaque := std.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and std.albedo_color.a >= 0.999
							if is_opaque and std.emission_texture != null:
								bad_std_emissive += 1
			for c in cur.get_children():
				stack.append(c)

	_check(shader_mat_count > 0, "Active EnterableBuildings carry converted GI/AO ShaderMaterials (count=%d)" % shader_mat_count)
	_check(bad_std_emissive == 0, "ZERO StandardMaterial3Ds remain with emission_texture != null (found=%d)" % bad_std_emissive)
	_check(fitout_count > 0, "Proximity-streamed FitOuts loaded near spawn (fitouts=%d)" % fitout_count)

	if sample_door != null:
		var door_pos := sample_door.global_position
		var found_door: Node3D = buildings.call("find_nearest_door", door_pos + Vector3(0.0, 0.2, 0.0), 2.4) as Node3D
		_check(found_door != null, "buildings.find_nearest_door() locates active InteractiveDoor")
		var before_prompt := String(sample_door.call("prompt_label"))
		sample_door.call("toggle", door_pos + Vector3(1.0, 0.0, 0.0))
		await _wait_ticks(4)
		var after_prompt := String(sample_door.call("prompt_label"))
		_check(after_prompt != before_prompt, "InteractiveDoor toggles state cleanly ('%s' -> '%s')" % [before_prompt, after_prompt])
	else:
		_check(false, "Found at least one InteractiveDoor on active FitOut building")

	# 6. GulfPortMap NavGraph + GpsRouter + Regional Teleport & Floating-Origin Rebase
	var nav_graph: RefCounted = map_layer.call("get_nav_graph")
	var gps: RefCounted = map_layer.call("get_gps_router")
	var nav_nodes := (nav_graph.get("nodes") as Array).size() if nav_graph != null else 0
	var nav_edges := (nav_graph.get("edges") as Array).size() if nav_graph != null else 0
	_check(nav_nodes > 20 and nav_edges > 20, "GulfPortMap built non-empty NavGraph (nodes=%d edges=%d)" % [nav_nodes, nav_edges])

	var gps_route_len := 0
	if gps != null:
		gps.call("set_destination", Vector2(-1400.0, 350.0))
		gps.call("update", Vector2(36.0, 10.2), Vector2.UP)
		var route: PackedVector2Array = gps.get("active_route")
		gps_route_len = route.size()
		_check(bool(gps.get("active")) and gps_route_len >= 2, "GpsRouter finds valid road path across Gulf Port (pts=%d)" % gps_route_len)

	# Teleport to River Hub (inland settlement) -> verify _origin rebases & district shifts
	map_layer.teleport_requested.emit(RIVER_HUB_XZ, 520.0)
	await _wait_ticks(12)
	var origin_river: Vector2 = level.get("_origin")
	var expected_dist_pos_river := Vector3(GULF_PORT_ORIGIN.x - origin_river.x, 0.0, GULF_PORT_ORIGIN.y - origin_river.y)
	_check(origin_river.distance_to(RIVER_HUB_XZ) <= 6000.0, "Teleport to River Hub rebased _origin cleanly (origin=%s)" % [origin_river])
	_check(district.position.distance_to(expected_dist_pos_river) < 0.1, "GulfPortDistrict shifted accurately on rebase (pos=%s expected=%s)" % [district.position, expected_dist_pos_river])
	_check(bool(player.get("developer_flying")), "Regional fly teleport switches player to survey flight")

	# Return to Gulf Port Core -> verify alignment & ground landing restored
	map_layer.teleport_requested.emit(GULF_PORT_ORIGIN, 0.0)
	await _wait_ticks(20)
	var origin_back: Vector2 = level.get("_origin")
	var expected_dist_pos_back := Vector3(GULF_PORT_ORIGIN.x - origin_back.x, 0.0, GULF_PORT_ORIGIN.y - origin_back.y)
	_check(origin_back.distance_to(GULF_PORT_ORIGIN) <= 6000.0, "Return to Gulf Port Core restored _origin near Gulf Port (origin=%s)" % [origin_back])
	_check(district.position.distance_to(expected_dist_pos_back) < 0.1, "GulfPortDistrict realigned on return (pos=%s expected=%s)" % [district.position, expected_dist_pos_back])
	_check(not bool(player.get("developer_flying")), "Return to Gulf Port Core restored ground mode")
	var back_local := Vector2(player.global_position.x - district.position.x, player.global_position.z - district.position.z)
	var back_ground := float(level.call("ground_height_local", back_local))
	_check(player.is_on_floor() or absf(player.global_position.y - back_ground) < 0.6,
		"Player landed cleanly on Gulf Port street after return (y=%.2f ground=%.2f on_floor=%s)" % [
			player.global_position.y, back_ground, str(player.is_on_floor())
		])

	level.queue_free()
	await process_frame
	print("GULF_PORT_PLAYABLE_SMOKE | boot=%.0fms max_step=%.3fm driven=%.1fm drift=%.4fm cars=%d peds=%d lots=%d active_bldg=%d shader_mats=%d fitouts=%d nav=%d/%d gps_pts=%d | failures=%d" % [
		boot_ms, max_step, driven_dist, pickup_drift, active_cars.size(), active_peds.size(),
		lot_count, active_enterables, shader_mat_count, fitout_count, nav_nodes, nav_edges, gps_route_len, _failures
	])
	quit(0 if _failures == 0 else 1)
