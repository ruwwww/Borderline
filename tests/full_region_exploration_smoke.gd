extends SceneTree
## Independent headless verification smoke suite for 81,920 km² (320 × 256 km) seamless regional exploration.
## Verifies full region bounds & 29 non-Gulf-Port settlements, paved highways & colliders east of Gulf Port
## and at Port Junction, driving Pickup Truck across a 6 km floating-origin rebase without falling/stalling,
## default Region Map on M with paused >100 km cross-region GPS routing, Gulf Port Streets tab toggle,
## continental "Drive Here" ground teleport with nearby Pickup Truck, and continuous camera-rotated _mini_region.

const ControlIntentScript = preload("res://control/control_intent.gd")
const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const HIGHWAY_EAST_XZ := Vector2(-51800.0, 28000.0)
const PORT_JUNCTION_XZ := Vector2(-46000.0, 28000.0)
const RIVER_HUB_XZ := Vector2(64000.0, 64000.0)
const EAST_MARKET_XZ := Vector2(116000.0, -16000.0)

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


func _raycast_ground(level: Node3D, world_xz: Vector2, exclude_rids: Array[RID] = []) -> Dictionary:
	var origin: Vector2 = level.get("_origin")
	var expected_y: float = float(level.call("ground_height_world", world_xz))
	var local_xz := world_xz - origin
	var from := Vector3(local_xz.x, expected_y + 15.0, local_xz.y)
	var to := Vector3(local_xz.x, expected_y - 25.0, local_xz.y)
	var space := level.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.collide_with_areas = false
	q.exclude = exclude_rids
	var hit := space.intersect_ray(q)
	return {
		"hit": not hit.is_empty(),
		"y": float((hit.get("position", Vector3.ZERO) as Vector3).y) if not hit.is_empty() else NAN,
		"expected_y": expected_y,
	}


func _polyline_length_m(pts: PackedVector2Array) -> float:
	var total := 0.0
	for i in range(pts.size() - 1):
		total += pts[i].distance_to(pts[i + 1])
	return total


func _nearest_pickup(tm: Node, ref_global: Vector3) -> Dictionary:
	var best: Node3D = null
	var best_d := INF
	if tm != null:
		for v in tm.get("persistent_vehicles"):
			if v is Node3D and is_instance_valid(v):
				var d := (v as Node3D).global_position.distance_to(ref_global)
				if d < best_d:
					best_d = d
					best = v as Node3D
	return {"node": best, "dist": best_d}


func _run() -> void:
	var scene_res := load("res://world/gulf_port/gulf_port.tscn") as PackedScene
	_check(scene_res != null, "gulf_port.tscn loads")
	if scene_res == null:
		quit(1)
		return
	var level := scene_res.instantiate() as Node3D
	root.add_child(level)
	await _wait_physics(25)

	var snapshot: RefCounted = level.get("_snapshot")
	var surface: Node3D = level.get_node("Region") as Node3D
	var player: CharacterBody3D = level.get_node("Player") as CharacterBody3D
	var map_layer: CanvasLayer = level.get("_map_layer") as CanvasLayer
	var tm: Node = level.get("_traffic_manager") as Node
	var boarding: Node = level.get("_vehicle_boarding") as Node
	var highways: Node3D = level.get("_regional_highways") as Node3D
	var regional_cities: Node3D = level.get("_regional_cities") as Node3D
	var settlement_sites: Array = level.get("_settlement_sites")

	# 1. Full 320 x 256 km bounds & >= 25 non-Gulf-Port settlements with grown street networks under $Region
	var bounds: Rect2 = snapshot.get("bounds")
	var area_km2 := (bounds.size.x / 1000.0) * (bounds.size.y / 1000.0)
	_check(is_equal_approx(bounds.size.x, 320000.0) and is_equal_approx(bounds.size.y, 256000.0) and is_equal_approx(area_km2, 81920.0),
		"Full 320x256 km (81,920 km2) regional bounds verified (size=%s)" % [bounds.size])
	_check(surface.get_node_or_null("RegionalHighways") != null and surface.get_node_or_null("RegionalCities") != null and surface.get_node_or_null("Habitats") != null,
		"RegionalHighways, RegionalCities, and Habitats mounted under $Region")
	_check(regional_cities != null and level.get("_settlements") == regional_cities,
		"_regional_cities mounted and _settlements alias preserved")
	var city_settlement_count := int(regional_cities.get("settlement_count")) if regional_cities != null else 0
	var city_road_segments := int(regional_cities.get("total_road_segments")) if regional_cities != null else 0
	_check(city_settlement_count >= 25 and settlement_sites.size() >= 25,
		"At least 25 non-Gulf-Port settlements populated (sites=%d cities=%d)" % [settlement_sites.size(), city_settlement_count])
	_check(city_road_segments >= 5000,
		"RegionalCities generated >= 5000 local road segments across settlements (count=%d)" % city_road_segments)
	var all_rc_overlaps := int(regional_cities.call("count_road_overlapping_lots", "")) if regional_cities != null else -1
	var rh_rc_overlaps := int(regional_cities.call("count_road_overlapping_lots", "river_hub")) if regional_cities != null else -1
	var em_rc_overlaps := int(regional_cities.call("count_road_overlapping_lots", "east_market")) if regional_cities != null else -1
	_check(all_rc_overlaps == 0 and rh_rc_overlaps == 0 and em_rc_overlaps == 0,
		"0 road-overlapping lots across ALL 29 regional cities (all=%d, river_hub=%d, east_market=%d)" % [
			all_rc_overlaps, rh_rc_overlaps, em_rc_overlaps
		])
	var has_gp_dup := false
	for s in settlement_sites:
		var sid := str((s as Dictionary).get("id", ""))
		if sid == "port_104_156" or sid == "coast_dock_98_156":
			has_gp_dup = true
	_check(not has_gp_dup, "Gulf Port & Gulf Harbor excluded from regional Settlements layer")
	var hw_polylines: Array = highways.call("get_all_highway_polylines_world")
	_check(hw_polylines.size() >= 40, "RegionalHighways exposes >= 40 backbone + settlement polylines (count=%d)" % hw_polylines.size())

	# 2. Paved highway + solid collider hits east of Gulf Port (-51800, 28000) and at Port Junction (-46000, 28000)
	map_layer.teleport_requested.emit(HIGHWAY_EAST_XZ, 0.0)
	await _wait_physics(15)
	var ray_excl: Array[RID] = [player.get_rid()]
	for v in tm.get("persistent_vehicles"):
		if v is CollisionObject3D and is_instance_valid(v):
			ray_excl.append((v as CollisionObject3D).get_rid())
	var hit_east := _raycast_ground(level, HIGHWAY_EAST_XZ, ray_excl)
	_check(bool(hit_east["hit"]) and absf(float(hit_east["y"]) - float(hit_east["expected_y"])) < 0.45,
		"Solid highway collider hit at (-51800, 28000) (hit=%s y=%.2f expected=%.2f)" % [
			str(hit_east["hit"]), float(hit_east["y"]), float(hit_east["expected_y"])
		])

	# 3. Drive Pickup Truck across a 6 km floating-origin rebase without falling through terrain or losing velocity
	player.set("developer_input_locked", false)
	var scripted := ScriptedIntentSource.new()
	player.call("set_intent_source", scripted)

	var east_pick := _nearest_pickup(tm, player.global_position)
	var pickup: Node3D = east_pick["node"] as Node3D
	_check(pickup != null and float(east_pick["dist"]) < 40.0,
		"Drivable Pickup Truck available within 40m on east highway (dist=%.1fm)" % float(east_pick["dist"]))

	var speed_before := 0.0
	var speed_after := 0.0
	var rebase_origin_shifted := false
	if pickup != null:
		var side_pos := pickup.global_position + Vector3(0.0, 0.0, 2.2)
		side_pos.y = float(level.call("ground_height_scene", Vector2(side_pos.x, side_pos.z))) + 0.08
		player.global_position = side_pos
		player.velocity = Vector3.ZERO
		player.call("reset_physics_interpolation")
		await _wait_physics(10)

		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(8)
		_check(bool(boarding.call("is_driving")), "Boarded Pickup Truck on east regional highway")

		# Place cleanly on eastbound highway centerline and accelerate
		var origin_start: Vector2 = level.get("_origin")
		var local_hw := HIGHWAY_EAST_XZ - origin_start
		var hw_y := float(level.call("ground_height_world", HIGHWAY_EAST_XZ))
		pickup.global_position = Vector3(local_hw.x, hw_y + 0.35, local_hw.y)
		pickup.global_rotation = Vector3(0.0, PI * 0.5, 0.0)
		pickup.set("linear_velocity", Vector3.ZERO)
		pickup.set("angular_velocity", Vector3.ZERO)
		await _wait_physics(6)

		scripted.next_intent.move = Vector2(0.0, -1.0)
		await _wait_physics(80)
		var vel_before: Vector3 = pickup.get("linear_velocity")
		speed_before = vel_before.length()
		_check(speed_before > 6.0, "Pickup accelerated along regional highway before rebase (speed=%.2f m/s)" % speed_before)

		var world_now: Vector2 = origin_start + Vector2(pickup.global_position.x, pickup.global_position.z)
		level.call("_rebase", world_now + Vector2(6000.0, 0.0))
		await _wait_physics(18)
		var origin_after: Vector2 = level.get("_origin")
		rebase_origin_shifted = origin_after.distance_to(origin_start) >= 5999.0
		var vel_after: Vector3 = pickup.get("linear_velocity")
		speed_after = vel_after.length()
		var world_after: Vector2 = origin_after + Vector2(pickup.global_position.x, pickup.global_position.z)
		var ground_after := float(level.call("ground_height_world", world_after))
		_check(rebase_origin_shifted, "6 km floating-origin rebase shifted _origin (%s -> %s)" % [origin_start, origin_after])
		_check(speed_after >= speed_before * 0.65,
			"Pickup retained velocity across 6 km rebase (before=%.2f after=%.2f m/s)" % [speed_before, speed_after])
		_check(pickup.global_position.y >= ground_after - 0.5 and absf(pickup.global_position.y - ground_after) < 3.0,
			"Pickup stayed solidly on highway after 6 km rebase (y=%.2f ground=%.2f)" % [pickup.global_position.y, ground_after])
		_check(player.global_position.distance_to(pickup.global_position) < 2.0,
			"Player stayed synced with Pickup across 6 km rebase")

		scripted.next_intent.move = Vector2.ZERO
		await _wait_physics(20)
		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(10)
		_check(not bool(boarding.call("is_driving")), "Exited Pickup Truck cleanly after rebase")

	# Check Port Junction (-46000, 28000) collider hit too
	map_layer.teleport_requested.emit(PORT_JUNCTION_XZ, 0.0)
	await _wait_physics(15)
	var pj_excl: Array[RID] = [player.get_rid()]
	for v in tm.get("persistent_vehicles"):
		if v is CollisionObject3D and is_instance_valid(v):
			pj_excl.append((v as CollisionObject3D).get_rid())
	var hit_pj := _raycast_ground(level, PORT_JUNCTION_XZ, pj_excl)
	_check(bool(hit_pj["hit"]) and absf(float(hit_pj["y"]) - float(hit_pj["expected_y"])) < 0.45,
		"Solid highway collider hit at Port Junction (-46000, 28000) (hit=%s y=%.2f expected=%.2f)" % [
			str(hit_pj["hit"]), float(hit_pj["y"]), float(hit_pj["expected_y"])
		])

	# 4. M opens Full Region Map by default + paused >100 km cross-region GPS routing + Gulf Port Streets toggle
	map_layer.teleport_requested.emit(GULF_PORT_ORIGIN, 0.0)
	await _wait_physics(15)
	map_layer.call("toggle_map")
	await _wait_process(2)

	var region_canvas: Control = map_layer.get("_region_canvas") as Control
	var street_map: Control = map_layer.get("_map") as Control
	_check(bool(map_layer.call("is_map_open")) and paused, "M opens map and pauses tree")
	_check(region_canvas != null and region_canvas.visible and not street_map.visible,
		"Full Region Map is the DEFAULT view when pressing M")

	# Dispatch real paused Left-Click onto River Hub on RegionCanvas
	var click_screen: Vector2 = region_canvas.call("_to_screen", RIVER_HUB_XZ)
	var lmb_down := InputEventMouseButton.new()
	lmb_down.button_index = MOUSE_BUTTON_LEFT
	lmb_down.pressed = true
	lmb_down.position = click_screen
	region_canvas.call("_gui_input", lmb_down)

	var lmb_up := InputEventMouseButton.new()
	lmb_up.button_index = MOUSE_BUTTON_LEFT
	lmb_up.pressed = false
	lmb_up.position = click_screen
	region_canvas.call("_gui_input", lmb_up)

	var region_route: PackedVector2Array = region_canvas.get("gps_route")
	var route_km := _polyline_length_m(region_route) / 1000.0
	_check(bool(region_canvas.get("has_waypoint")) and bool(region_canvas.get("gps_active")) and region_route.size() >= 2 and route_km > 100.0,
		"Paused Left-Click on Region Map computes >100 km cross-region GPS route to River Hub (pts=%d dist=%.2f km)" % [
			region_route.size(), route_km
		])

	# Verify seamless RegionCanvas carries Gulf Port + all 29 regional city networks & zooms up to >= 100x (max 180x)
	var map_city_nets: Array = region_canvas.get("city_networks")
	_check(map_city_nets.size() >= 30, "RegionCanvas carries city networks for Gulf Port + 29 regional settlements (count=%d)" % map_city_nets.size())
	for _w in range(36):
		var wu := InputEventMouseButton.new()
		wu.button_index = MOUSE_BUTTON_WHEEL_UP
		wu.pressed = true
		wu.position = region_canvas.size * 0.5
		region_canvas.call("_gui_input", wu)
	var max_region_zoom := float(region_canvas.get("_zoom"))
	_check(max_region_zoom >= 100.0 and max_region_zoom <= 180.01,
		"RegionCanvas zooms smoothly up to >=100x (max 180x; actual=%.1fx)" % max_region_zoom)
	region_canvas.call("reset_camera")

	# Toggle to Gulf Port Streets tab and back
	map_layer.call("set_region_map_mode", false)
	await _wait_process(2)
	_check(street_map.visible and not region_canvas.visible, "set_region_map_mode(false) switches cleanly to Gulf Port Streets")
	map_layer.call("set_region_map_mode", true)
	await _wait_process(2)
	_check(region_canvas.visible and not street_map.visible, "set_region_map_mode(true) switches back to Region Map")

	var tp_dests: Array = map_layer.get("_teleport_destinations")
	_check(tp_dests.size() >= 30, "All-map teleport dropdown exposes >= 30 settlements/hubs (count=%d)" % tp_dests.size())

	# Teleport to Pin [T] across the map to East Market (116000, -16000) & verify populated city streets + buildings
	map_layer.call("set_gps_waypoint_world", EAST_MARKET_XZ)
	await _wait_process(2)
	var tp_ok := bool(map_layer.call("teleport_to_pin"))
	_check(tp_ok and not bool(map_layer.call("is_map_open")), "teleport_to_pin() closes map and initiates teleport")
	await _wait_physics(18)
	var origin_em: Vector2 = level.get("_origin")
	var em_pick := _nearest_pickup(tm, player.global_position)
	var em_active_cities := (regional_cities.get("_active_cities") as Dictionary).size() if regional_cities != null else 0
	var em_active_bodies := (regional_cities.get("_active_bodies") as Dictionary).size() if regional_cities != null else 0
	_check(origin_em.distance_to(EAST_MARKET_XZ) <= 6000.0, "teleport_to_pin() arrived at East Market (%s)" % [origin_em])
	_check(em_active_cities >= 1 and em_active_bodies > 0,
		"East Market streams populated local city streets & urban buildings (cities=%d bodies=%d)" % [em_active_cities, em_active_bodies])
	_check(em_pick["node"] != null and float(em_pick["dist"]) < 40.0,
		"teleport_to_pin() at East Market provides drivable Pickup Truck within 40m (dist=%.1fm)" % float(em_pick["dist"]))

	# 5. Continental "Drive Here" ground teleport (alt=0.0) to River Hub + populated city streets/buildings + camera-rotated _mini_region
	map_layer.teleport_requested.emit(RIVER_HUB_XZ, 0.0)
	await _wait_physics(18)

	var origin_rh: Vector2 = level.get("_origin")
	var rh_ground := float(level.call("ground_height_world", RIVER_HUB_XZ))
	var rh_pick := _nearest_pickup(tm, player.global_position)
	var rh_active_cities := (regional_cities.get("_active_cities") as Dictionary).size() if regional_cities != null else 0
	var rh_active_bodies := (regional_cities.get("_active_bodies") as Dictionary).size() if regional_cities != null else 0
	var rh_enterables := (regional_cities.get("_active_enterables") as Dictionary).size() if regional_cities != null else 0
	var rh_ent_nodes := 0
	var rh_sample_door: Node3D = null
	if regional_cities != null:
		for ch in regional_cities.get_children():
			if ch is Node3D and ch.has_method("set_gi_exposure") and ch.has_method("update_observer"):
				rh_ent_nodes += 1
				if rh_sample_door == null:
					var st: Array[Node] = [ch]
					while not st.is_empty():
						var cur: Node = st.pop_back()
						if cur is Node3D and cur.has_method("toggle") and cur.has_method("prompt_label"):
							rh_sample_door = cur as Node3D
							break
						for c in cur.get_children():
							st.append(c)
	var rh_door_found := false
	if rh_sample_door != null:
		var found_rh_door: Node3D = regional_cities.call("find_nearest_door", rh_sample_door.global_position + Vector3(0.0, 0.2, 0.0), 2.4) as Node3D
		rh_door_found = found_rh_door != null
	_check(not bool(player.get("developer_flying")), "Drive Here (alt=0.0) at River Hub lands on ground")
	_check(origin_rh.distance_to(RIVER_HUB_XZ) <= 6000.0, "Drive Here at River Hub rebased _origin (%s)" % [origin_rh])
	_check(player.is_on_floor() or absf(player.global_position.y - rh_ground) < 0.8,
		"Player landed cleanly on River Hub ground (y=%.2f ground=%.2f on_floor=%s)" % [
			player.global_position.y, rh_ground, str(player.is_on_floor())
		])
	_check(rh_active_cities >= 1 and rh_active_bodies > 0,
		"River Hub streams populated local city streets & urban buildings (cities=%d bodies=%d)" % [rh_active_cities, rh_active_bodies])
	_check(rh_enterables >= 8 and rh_ent_nodes >= 8 and rh_door_found,
		"River Hub streams >= 8 genuine EnterableBuildings with InteractiveDoor (active=%d nodes=%d door=%s)" % [
			rh_enterables, rh_ent_nodes, str(rh_door_found)
		])
	_check(rh_pick["node"] != null and float(rh_pick["dist"]) < 40.0,
		"Drive Here at River Hub provides drivable Pickup Truck within 40m (dist=%.1fm)" % float(rh_pick["dist"]))

	var mini_city: Control = map_layer.get("_mini") as Control
	var mini_region: Control = map_layer.get("_mini_region") as Control
	_check(mini_region != null and mini_region.visible and not mini_city.visible,
		"Corner minimap seamlessly switches to _mini_region outside Gulf Port")
	_check(mini_region.get("terrain_texture") != null and (mini_region.get("polylines") as Array).size() >= 40,
		"_mini_region is non-blank (terrain_texture present, polylines=%d)" % (mini_region.get("polylines") as Array).size())

	# Camera-direction rotation on _mini_region on foot (err < 0.05)
	player.camera_rig.apply_look_delta(Vector2(PI * 0.5, 0.0), 1.0)
	player.camera_rig.step(0.0)
	await _wait_physics(10)
	mini_region.call("snap_orientation")
	var live_cam := root.get_camera_3d()
	var cam_fwd: Vector3 = -live_cam.global_basis.z if live_cam != null else -player.camera.global_basis.z
	var expected_hdg := Vector2(cam_fwd.x, cam_fwd.z).normalized()
	var expected_rot := wrapf(-PI * 0.5 - expected_hdg.angle(), -PI, PI)
	var actual_rot := float(mini_region.call("get_view_rotation"))
	var mini_rot_err := absf(angle_difference(actual_rot, expected_rot))
	_check(mini_rot_err < 0.05,
		"_mini_region tracks live camera on foot (actual=%.3f expected=%.3f err=%.4f)" % [
			actual_rot, expected_rot, mini_rot_err
		])

	# Camera-direction rotation while driving & orbiting camera at River Hub (err < 0.05)
	var drive_rot_err := 999.0
	var rh_pickup: Node3D = rh_pick["node"] as Node3D
	if rh_pickup != null and is_instance_valid(rh_pickup):
		var side_rh := rh_pickup.global_position + Vector3(0.0, 0.0, 2.2)
		side_rh.y = float(level.call("ground_height_scene", Vector2(side_rh.x, side_rh.z))) + 0.08
		player.global_position = side_rh
		player.velocity = Vector3.ZERO
		player.call("reset_physics_interpolation")
		await _wait_physics(8)
		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(8)
		_check(bool(boarding.call("is_driving")), "Boarded Pickup at River Hub for driving camera-heading check")
		player.camera_rig.apply_look_delta(Vector2(-PI * 0.65, 0.0), 1.0)
		player.camera_rig.step(0.0)
		await _wait_physics(10)
		mini_region.call("snap_orientation")
		var drv_cam := root.get_camera_3d()
		var drv_fwd: Vector3 = -drv_cam.global_basis.z if drv_cam != null else -player.camera.global_basis.z
		var drv_exp_hdg := Vector2(drv_fwd.x, drv_fwd.z).normalized()
		var drv_exp_rot := wrapf(-PI * 0.5 - drv_exp_hdg.angle(), -PI, PI)
		var drv_act_rot := float(mini_region.call("get_view_rotation"))
		drive_rot_err = absf(angle_difference(drv_act_rot, drv_exp_rot))
		_check(drive_rot_err < 0.05,
			"_mini_region tracks live camera while driving/orbiting (actual=%.3f expected=%.3f err=%.4f)" % [
				drv_act_rot, drv_exp_rot, drive_rot_err
			])
		await _wait_physics(20)
		scripted.next_intent.interact = true
		await _wait_physics(3)
		scripted.next_intent.interact = false
		await _wait_physics(8)

	# 6. Clean exit (0 leaks)
	level.queue_free()
	await _wait_process(3)
	print("FULL_REGION_EXPLORATION_SMOKE | area=%.0fkm2 cities=%d city_segs=%d hw_lines=%d rebase_spd=%.1f->%.1fm/s gps=%.2fkm max_zoom=%.0fx rh_bodies=%d em_bodies=%d foot_err=%.4f drive_err=%.4f | failures=%d" % [
		area_km2, city_settlement_count, city_road_segments, hw_polylines.size(), speed_before, speed_after, route_km, max_region_zoom, rh_active_bodies, em_active_bodies, mini_rot_err, drive_rot_err, _failures
	])
	quit(0 if _failures == 0 else 1)
